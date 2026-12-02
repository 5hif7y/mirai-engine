package hair_strands

import "core:math/linalg"
import "core:testing"
import mm "mirai:std/math"

@(test)
hair_barycentric_binding_and_deformed_frame_reconstruction :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// Two-triangle scalp patch in XZ plane at y = 1.0.
	positions := [4][3]f32{
		{-1, 1, -1},
		{1, 1, -1},
		{1, 1, 1},
		{-1, 1, 1},
	}
	indices := [6]u32{0, 2, 1, 0, 3, 2}
	primitives := [2]u32{(0 << 7) | 0, (0 << 7) | 1}

	// Guide strand of 4 points starting 0.02m above interior of triangle 0, going up & angled +X.
	guides := [4][3]f32{
		{0.25, 1.02, -0.25},
		{0.35, 1.12, -0.25},
		{0.45, 1.22, -0.25},
		{0.55, 1.32, -0.25},
	}

	groom, ok := hair_bind_guides(positions[:], indices[:], primitives[:], guides[:], 4, 0.008, 0.002)
	if !testing.expect(t, ok) {return}
	defer hair_groom_destroy(&groom)

	testing.expect_value(t, len(groom.roots), 1)
	testing.expect_value(t, len(groom.points), 4)
	r := groom.roots[0]
	testing.expect_value(t, r.primitive, primitives[0])
	testing.expect(t, r.bary_u >= 0 && r.bary_v >= 0 && r.bary_u + r.bary_v <= 1.0001)
	testing.expectf(t, abs(r.normal_offset - 0.02) < 1e-4, "normal_offset=%.5f", r.normal_offset)

	// Reconstruct rest points from triangle 0: must match original guide positions exactly.
	a, b, c := positions[0], positions[2], positions[1]
	for k in 0 ..< 4 {
		rebuilt := hair_eval_bound_point(a, b, c, r, groom.points[k].rest_local.xyz)
		testing.expectf(t, linalg.length(rebuilt - guides[k]) < 1e-5, "rest rebuild %d err=%.6f", k, linalg.length(rebuilt - guides[k]))
	}

	// Rigidly rotate + translate the scalp triangle and verify bound frame follows exactly!
	xform := mm.transform_matrix({
		position = {2.5, -1.0, 0.75},
		rotation = mm.quat_axis_angle({0, 0, 1}, 0.7),
		scale    = {1, 1, 1},
	})
	xform_pt :: proc(m: mm.Mat4, p: [3]f32) -> [3]f32 {return (m * [4]f32{p.x, p.y, p.z, 1}).xyz}
	a1, b1, c1 := xform_pt(xform, a), xform_pt(xform, b), xform_pt(xform, c)
	for k in 0 ..< 4 {
		expected := xform_pt(xform, guides[k])
		actual := hair_eval_bound_point(a1, b1, c1, r, groom.points[k].rest_local.xyz)
		testing.expectf(t, linalg.length(actual - expected) < 1e-4, "deformed rebuild %d err=%.6f", k, linalg.length(actual - expected))
	}
}

@(test)
hair_procedural_generation_filters_scalp_hemisphere :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// Two triangles: tri 0 faces +Y (top scalp), tri 1 faces -Y (bottom).
	positions := [6][3]f32{
		{0, 1, 0}, {0, 1, 1}, {1, 1, 0}, // tri 0: cross((0,0,1), (1,0,0)) = (0,+1,0)
		{0, 0, 0}, {1, 0, 0}, {0, 0, 1}, // tri 1: cross((1,0,0), (0,0,1)) = (0,-1,0)
	}
	indices := [6]u32{0, 1, 2, 3, 4, 5}
	primitives := [2]u32{10, 20}

	groom, ok := hair_generate_procedural(positions[:], indices[:], primitives[:], 32, 6, 0.30, 0.008, 0.002, {0, 1, 0}, 0.5, 42)
	if !testing.expect(t, ok) {return}
	defer hair_groom_destroy(&groom)

	testing.expect_value(t, len(groom.roots), 32)
	testing.expect_value(t, len(groom.points), 32 * 6)
	for r in groom.roots {
		testing.expect_value(t, r.primitive, u32(10))
		testing.expect(t, r.bary_u >= 0 && r.bary_v >= 0 && r.bary_u + r.bary_v <= 1.0001)
		testing.expect_value(t, r.point_count, u32(6))
		p0 := groom.points[r.point_first]
		p_last := groom.points[r.point_first + 5]
		testing.expectf(t, abs(p0.pos_seg_len.y - 1.0) < 1e-5, "root on top face y=%.4f", p0.pos_seg_len.y)
		testing.expectf(t, abs((p_last.pos_seg_len.y - p0.pos_seg_len.y) - 0.30) < 1e-4, "strand length %.4f != 0.30", p_last.pos_seg_len.y - p0.pos_seg_len.y)
	}
}

@(test)
hair_ribbon_geometry_and_vertex_map_roundtrip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	STRANDS :: u32(96)
	PPS :: u32(8)
	mesh, ok := hair_build_ribbon_geometry(STRANDS, PPS, context.temp_allocator)
	if !testing.expect(t, ok) {return}
	testing.expect_value(t, len(mesh.positions), int(STRANDS * PPS * 2))
	testing.expect_value(t, len(mesh.indices), int(STRANDS * (PPS - 1) * 6))

	// Reverse positions to simulate cluster reordering, then verify exact decode!
	shuffled := make([][3]f32, len(mesh.positions), context.temp_allocator)
	for p, i in mesh.positions {shuffled[len(mesh.positions) - 1 - i] = p}

	vmap, vm_ok := hair_decode_ribbon_vertex_map(shuffled, STRANDS, PPS)
	if !testing.expect(t, vm_ok) {return}
	defer delete(vmap)

	for packed, i in vmap {
		orig := len(mesh.positions) - 1 - i
		expected_s := u32(orig / int(PPS * 2))
		rem := u32(orig % int(PPS * 2))
		expected_p := rem / 2
		expected_side := rem % 2
		testing.expect_value(t, packed >> 16, expected_s)
		testing.expect_value(t, (packed >> 1) & 0x7FFF, expected_p)
		testing.expect_value(t, packed & 1, expected_side)
	}
}

// A collider given in the space of a bone lands where the bone is, whatever the bind of its
// joint: the row the solver takes went through that bind, and the palette of the skin, which is
// joint * inverse_bind, takes it from there. One of no bone stays where it was given, one that
// is not numbers is refused, and its friction is within what the solver takes.
@(test)
hair_bone_colliders_follow_a_bone_whose_bind_is_not_the_identity :: proc(t: ^testing.T) {
	bind := linalg.matrix4_translate_f32({0.4, 1.3, -0.2}) * linalg.matrix4_rotate_f32(0.9, linalg.normalize([3]f32{1, 2, -1})) * linalg.matrix4_scale_f32({1.25, 1.25, 1.25})
	binds := [2]mm.Mat4{mm.MAT4_IDENTITY, bind}
	// The bone this frame, in the space of the mesh, and the row of the palette of its joint.
	joint := linalg.matrix4_translate_f32({-2, 0.5, 3}) * linalg.matrix4_rotate_f32(-1.7, linalg.normalize([3]f32{0.3, 1, 0.2}))
	palette := joint * linalg.inverse(bind)
	given := Hair_Collider{point_a = {0.1, 0.2, -0.3}, point_b = {-0.4, 0.5, 0.6}, radius = 0.25, bone = 1, kind = .Capsule, friction = 7}
	row, ok := hair_collider_row(given, binds[:])
	if !testing.expect(t, ok) {return}
	at :: proc(m: mm.Mat4, p: [3]f32) -> [3]f32 {return (m * [4]f32{p.x, p.y, p.z, 1}).xyz}
	testing.expect(t, linalg.length(at(palette, row.point_a) - at(joint, given.point_a)) < 1e-5, "the start of the capsule is not where its bone has it")
	testing.expect(t, linalg.length(at(palette, row.point_b) - at(joint, given.point_b)) < 1e-5, "the end of the capsule is not where its bone has it")
	testing.expect(t, row.bone == 1 && row.kind == 1 && row.radius == 0.25 && row.friction == 1)

	free := given
	free.bone = -7
	row, ok = hair_collider_row(free, binds[:])
	testing.expect(t, ok && row.bone == -1 && row.point_a == given.point_a && row.point_b == given.point_b, "a collider of no bone moved")
	// A joint the mesh has no bind of is bound at the identity.
	past := given
	past.bone = 2
	row, ok = hair_collider_row(past, binds[:])
	testing.expect(t, ok && row.bone == 2 && row.point_a == given.point_a)
	nan := transmute(f32)u32(0x7fc00000)
	for hostile in ([3]Hair_Collider{{point_a = {nan, 0, 0}}, {point_b = {0, max(f32) * 2, 0}}, {radius = -1}}) {
		_, taken := hair_collider_row(hostile, binds[:])
		testing.expect(t, !taken, "a collider that is not numbers was taken")
	}
	bad := given
	bad.friction = nan
	row, ok = hair_collider_row(bad, binds[:])
	testing.expect(t, ok && row.friction == 0)
}

@(test)
hair_scalp_height_clips_upward_faces_at_the_crown :: proc(t: ^testing.T) {
	// Two upward faces, one entirely below the cutoff and one crossing it.
	positions := [6][3]f32{{0, 0, 0}, {0, 0, 1}, {1, 0, 0}, {0, 0.3, 0}, {0, 1, 1}, {1, 1, 0}}
	indices := [6]u32{0, 1, 2, 3, 4, 5}
	primitives := [2]u32{21, 38}
	for cutoff in ([]f32{0, 0.55, 1}) {
		g, ok := hair_generate_procedural(positions[:], indices[:], primitives[:], 128, 4, 0.3,
			0.008, 0.002, {0, 1, 0}, 0.25, scalp_min_height = cutoff)
		if cutoff == 1 {
			testing.expect(t, !ok, "the upper edge has no area")
			continue
		}
		if !testing.expect(t, ok) {return}
		defer hair_groom_destroy(&g)
		saw_face := false
		for root in g.roots {
			saw_face |= root.primitive == primitives[0]
			testing.expect(t, g.points[root.point_first].pos_seg_len.y >= cutoff - 1e-6)
		}
		testing.expect_value(t, saw_face, cutoff == 0)
		if cutoff == 0 {continue}
		height := hair_scalp_height(positions[:], {0, 1, 0}, cutoff)
		rows, _, bound := hair_render_bindings(g, 4, 42, positions[:], indices[:], primitives[:], height, context.allocator)
		if !testing.expect(t, bound) {return}
		defer delete(rows)
		for r in rows {
			y := 0.3 + 0.7 * (r.bary_u + r.bary_v)
			testing.expect(t, y >= cutoff - 1e-6, "interpolated roots also stay above the cutoff")
		}
	}
}

@(test)
hair_render_bindings_keep_guides_and_spread_children_deterministically :: proc(t: ^testing.T) {
	positions := [3][3]f32{{}, {0, 0, 1}, {1, 0, 0}}
	indices := [3]u32{0, 1, 2}
	primitives := [1]u32{14}
	guides := [6][3]f32{{0.2, 0, 0.2}, {0.2, 0.3, 0.2}, {0.2, 0.6, 0.2},
		{0.1, 0, 0.3}, {0.2, 0.3, 0.4}, {0.3, 0.6, 0.5}}
	g, ok := hair_bind_guides(positions[:], indices[:], primitives[:], guides[:], 3, 0.008, 0.002)
	if !testing.expect(t, ok) {return}
	defer hair_groom_destroy(&g)
	height := hair_scalp_height(positions[:], {0, 1, 0}, 0)
	rows, spread, bound := hair_render_bindings(g, 8, 42, positions[:], indices[:], primitives[:], height, context.allocator)
	if !testing.expect(t, bound && len(rows) == 16 && spread > 0) {return}
	defer delete(rows)
	repeat, _, repeated := hair_render_bindings(g, 8, 42, positions[:], indices[:], primitives[:], height, context.allocator)
	if !testing.expect(t, repeated && len(repeat) == len(rows)) {return}
	defer delete(repeat)
	for row, i in rows {
		testing.expect_value(t, row, repeat[i])
		guide := u32(i / 8)
		root := g.roots[guide]
		testing.expect_value(t, row.guide0, guide)
		if i % 8 == 0 {
			testing.expect_value(t, row, Gpu_Hair_Render_Strand{guide, guide, 1, root.bary_u, root.bary_v, {}})
			continue
		}
		testing.expect_value(t, row.guide1, 1 - guide)
		testing.expect(t, row.weight0 > 0.5 && row.weight0 < 1)
		testing.expect(t, row.bary_u >= 0 && row.bary_v >= 0 && row.bary_u + row.bary_v <= 1)
		testing.expect(t, row.bary_u != root.bary_u || row.bary_v != root.bary_v)
		testing.expect(t, row.rest_local_offset != rows[i - 1].rest_local_offset)
	}
}

@(test)
hair_render_capacity_bounds_counts_and_reclaims_ranges :: proc(t: ^testing.T) {
	Case :: struct {guides: int, points, per_guide: u32, fits: bool}
	for c in ([]Case{{1024, 32, 16, true}, {2048, 32, 16, true}, {2049, 32, 16, false},
		{4096, 8, 8, true}, {4097, 8, 8, false}, {8193, 2, 1, false}, {1, 8, 17, false},
		{1, 8, max(u32), false}, {1, 1, 1, false}, {0, 4, 4, false}}) {
		count, fits := hair_render_count(c.guides, c.points, c.per_guide)
		testing.expect_value(t, fits, c.fits)
		if fits {testing.expect_value(t, count, u32(c.guides) * c.per_guide)}
	}
	mesh, ok := hair_build_ribbon_geometry(16384, 8)
	if !testing.expect(t, ok) {return}
	defer free_all(context.temp_allocator)
	vmap, decoded := hair_decode_ribbon_vertex_map(mesh.positions, 16384, 8)
	if !testing.expect(t, decoded) {return}
	defer delete(vmap)
	testing.expect_value(t, len(vmap), 262144)
	testing.expect_value(t, vmap[len(vmap) - 1], (16383 << 16) | (7 << 1) | 1)
	pool: Hair_Pool_Alloc
	hair_pool_init(&pool, HAIR_MAX_RENDER_STRANDS)
	a, a_ok := hair_pool_take(&pool, 16384)
	b, b_ok := hair_pool_take(&pool, 16384)
	_, overflow := hair_pool_take(&pool, 1)
	testing.expect(t, a_ok && b_ok && !overflow)
	hair_pool_release(&pool, a, 16384)
	hair_pool_release(&pool, b, 16384)
	first, whole := hair_pool_take(&pool, HAIR_MAX_RENDER_STRANDS)
	testing.expect(t, whole && first == 0)
}
