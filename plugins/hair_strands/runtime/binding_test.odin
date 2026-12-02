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
