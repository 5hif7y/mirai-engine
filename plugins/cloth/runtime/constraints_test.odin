package cloth

import "core:math/linalg"
import "core:testing"
import mm "mirai:std/math"

@(private = "file")
make_grid_with_seam :: proc(cells: int) -> (positions: [dynamic][3]f32, indices: [dynamic]u32) {
	// Split grid horizontally at z == cells/2 with duplicated vertices along the
	// seam row to simulate a multi-cluster mesh boundary.
	side := cells + 1
	half := cells / 2
	// Top half rows 0..half
	for r in 0 ..= half {
		for c in 0 ..< side {
			x := f32(c) / f32(cells) - 0.5
			y := 1.0 - f32(r) / f32(cells)
			append(&positions, [3]f32{x, y, 0})
		}
	}
	for r in 0 ..< half {
		for c in 0 ..< cells {
			a := u32(r * side + c)
			append(&indices, a, a + u32(side), a + 1, a + 1, a + u32(side), a + u32(side) + 1)
		}
	}
	// Bottom half rows half..cells with separate duplicated vertex indices for row `half`.
	base := u32(len(positions))
	for r in half ..= cells {
		for c in 0 ..< side {
			x := f32(c) / f32(cells) - 0.5
			y := 1.0 - f32(r) / f32(cells)
			append(&positions, [3]f32{x, y, 0})
		}
	}
	for r in 0 ..< (cells - half) {
		for c in 0 ..< cells {
			a := base + u32(r * side + c)
			append(&indices, a, a + u32(side), a + 1, a + 1, a + u32(side), a + u32(side) + 1)
		}
	}
	return
}

@(test)
cloth_welds_duplicate_cluster_vertices_and_colors_constraints :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	positions, indices := make_grid_with_seam(4)
	defer delete(positions)
	defer delete(indices)

	// 5x5 unique positions = 25, plus 5 duplicated seam vertices = 30 render vertices.
	testing.expect_value(t, len(positions), 30)

	weights, w_ok := cloth_compute_weights(positions[:], nil, .Auto_Top, {0, 1, 0}, 0.05, context.temp_allocator)
	if !testing.expect(t, w_ok) {return}

	topo, ok := cloth_build_topology(positions[:], indices[:], weights, 0.5, 1.05)
	if !testing.expect(t, ok) {return}
	defer cloth_topology_destroy(&topo)

	// Seam welded cleanly into exactly 25 physical particles (5 pinned top row, 20 free).
	testing.expect_value(t, len(topo.particles), 25)
	testing.expect_value(t, topo.pinned_count, u32(5))
	testing.expect_value(t, topo.free_count, u32(20))
	testing.expect_value(t, len(topo.vertex_to_particle), 30)

	// Every stretch and bend constraint must have positive rest length and at least one free endpoint.
	stretch_total := u32(0)
	for b in topo.stretch_batches {
		stretch_total += b.count
		seen := make(map[u32]struct{}, int(b.count) * 2, context.temp_allocator)
		for c in topo.constraints[b.first:][:b.count] {
			testing.expect(t, c.rest_len > 0)
			testing.expect(t, topo.particles[c.a].pos_inv_mass.w > 0 || topo.particles[c.b].pos_inv_mass.w > 0)
			testing.expect(t, !(c.a in seen) && !(c.b in seen), "graph-colored stretch batch must be conflict-free")
			seen[c.a] = {}
			seen[c.b] = {}
		}
	}
	// 4x4 grid has 4*5 horizontal + 4*5 vertical + 16 diagonals = 56 edges; top 4 horizontal are pinned-pinned => 52 active stretch edges.
	testing.expect_value(t, stretch_total, u32(52))

	bend_total := u32(0)
	for b in topo.bend_batches {
		bend_total += b.count
		seen := make(map[u32]struct{}, int(b.count) * 2, context.temp_allocator)
		for c in topo.constraints[b.first:][:b.count] {
			testing.expect(t, c.rest_len > 0)
			testing.expect(t, topo.particles[c.a].pos_inv_mass.w > 0 || topo.particles[c.b].pos_inv_mass.w > 0)
			testing.expect(t, !(c.a in seen) && !(c.b in seen), "graph-colored bend batch must be conflict-free")
			seen[c.a] = {}
			seen[c.b] = {}
		}
	}
	testing.expectf(t, bend_total > 0, "expected cross-edge bending constraints, got %d", bend_total)

	// Verify geodesic tether anchors and lengths for every free particle (including across the welded seam).
	for pt in topo.particles {
		if pt.pos_inv_mass.w <= 0 {continue}
		anchor := transmute(u32)pt.curr_ref_anchor.w
		testing.expect(t, anchor != CLOTH_INVALID && int(anchor) < len(topo.particles), "free particle has pinned tether anchor")
		testing.expect(t, topo.particles[anchor].pos_inv_mass.w == 0, "tether anchor must be pinned")
		expected_dy := (1.0 - pt.pos_inv_mass.y) * 1.05
		testing.expectf(t, abs(pt.vel_tether_len.w - expected_dy) < 1e-4, "tether length %.4f != expected %.4f", pt.vel_tether_len.w, expected_dy)
		testing.expectf(t, abs(pt.prev_pos_max_dist.w - 0.5) < 1e-5, "max_distance %.4f != 0.5", pt.prev_pos_max_dist.w)
	}
}

@(test)
cloth_weight_modes_vertex_color_r_and_a :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	positions := [3][3]f32{{0, 1, 0}, {0, 0.5, 0}, {0, 0, 0}}
	// RGBA8 packed little-endian: R in bits 0..7, A in bits 24..31.
	colors := [3]u32{
		0x00_00_00_00, // R=0, A=0 -> pinned in both modes
		0x80_00_00_ff, // R=255, A=128
		0xff_00_00_00, // R=0, A=255
	}
	wr, ok_r := cloth_compute_weights(positions[:], colors[:], .Vertex_Color_R, {0, 1, 0}, 0.1, context.temp_allocator)
	if !testing.expect(t, ok_r) {return}
	testing.expect_value(t, wr[0], f32(0))
	testing.expect(t, abs(wr[1] - 1.0) < 1e-4)
	testing.expect_value(t, wr[2], f32(0))

	wa, ok_a := cloth_compute_weights(positions[:], colors[:], .Vertex_Color_A, {0, 1, 0}, 0.1, context.temp_allocator)
	if !testing.expect(t, ok_a) {return}
	testing.expect_value(t, wa[0], f32(0))
	testing.expect(t, abs(wa[1] - f32(128) / 255.0) < 1e-4)
	testing.expect(t, abs(wa[2] - 1.0) < 1e-4)
}

@(test)
cloth_pool_allocator_coalesces_freed_ranges :: proc(t: ^testing.T) {
	p: Cloth_Pool_Alloc
	cloth_pool_init(&p, 100)
	a, ok_a := cloth_pool_take(&p, 30)
	b, ok_b := cloth_pool_take(&p, 40)
	c, ok_c := cloth_pool_take(&p, 30)
	testing.expect(t, ok_a && ok_b && ok_c && a == 0 && b == 30 && c == 70)
	_, ok_full := cloth_pool_take(&p, 1)
	testing.expect(t, !ok_full)
	cloth_pool_release(&p, a, 30)
	cloth_pool_release(&p, c, 30)
	cloth_pool_release(&p, b, 40)
	testing.expect_value(t, p.count, 1)
	testing.expect_value(t, p.free[0], Cloth_Range{0, 100})
	// Check helper vector math sanity too.
	all, ok_all := cloth_pool_take(&p, 100)
	testing.expect(t, ok_all && all == 0 && linalg.length([3]f32{3, 4, 0}) == 5)
}

// A collider given in the space of a bone lands where the bone is, whatever the bind of its
// joint: the row the solver takes went through that bind, and the palette of the skin, which is
// joint * inverse_bind, takes it from there. One of no bone stays where it was given, one that
// is not numbers is refused, and its friction is within what the solver takes.
@(test)
cloth_bone_colliders_follow_a_bone_whose_bind_is_not_the_identity :: proc(t: ^testing.T) {
	bind := linalg.matrix4_translate_f32({0.4, 1.3, -0.2}) * linalg.matrix4_rotate_f32(0.9, linalg.normalize([3]f32{1, 2, -1})) * linalg.matrix4_scale_f32({1.25, 1.25, 1.25})
	binds := [2]mm.Mat4{mm.MAT4_IDENTITY, bind}
	// The bone this frame, in the space of the mesh, and the row of the palette of its joint.
	joint := linalg.matrix4_translate_f32({-2, 0.5, 3}) * linalg.matrix4_rotate_f32(-1.7, linalg.normalize([3]f32{0.3, 1, 0.2}))
	palette := joint * linalg.inverse(bind)
	given := Cloth_Collider{point_a = {0.1, 0.2, -0.3}, point_b = {-0.4, 0.5, 0.6}, radius = 0.25, bone = 1, kind = .Capsule, friction = 7}
	row, ok := cloth_collider_row(given, binds[:])
	if !testing.expect(t, ok) {return}
	at :: proc(m: mm.Mat4, p: [3]f32) -> [3]f32 {return (m * [4]f32{p.x, p.y, p.z, 1}).xyz}
	testing.expect(t, linalg.length(at(palette, row.point_a) - at(joint, given.point_a)) < 1e-5, "the start of the capsule is not where its bone has it")
	testing.expect(t, linalg.length(at(palette, row.point_b) - at(joint, given.point_b)) < 1e-5, "the end of the capsule is not where its bone has it")
	testing.expect(t, row.bone == 1 && row.kind == 1 && row.radius == 0.25 && row.friction == 1)

	free := given
	free.bone = -7
	row, ok = cloth_collider_row(free, binds[:])
	testing.expect(t, ok && row.bone == -1 && row.point_a == given.point_a && row.point_b == given.point_b, "a collider of no bone moved")
	// A joint the mesh has no bind of is bound at the identity.
	past := given
	past.bone = 2
	row, ok = cloth_collider_row(past, binds[:])
	testing.expect(t, ok && row.bone == 2 && row.point_a == given.point_a)
	nan := transmute(f32)u32(0x7fc00000)
	for hostile in ([3]Cloth_Collider{{point_a = {nan, 0, 0}}, {point_b = {0, max(f32) * 2, 0}}, {radius = -1}}) {
		_, taken := cloth_collider_row(hostile, binds[:])
		testing.expect(t, !taken, "a collider that is not numbers was taken")
	}
	bad := given
	bad.friction = nan
	row, ok = cloth_collider_row(bad, binds[:])
	testing.expect(t, ok && row.friction == 0)
}

@(test)
cloth_proxy_barycentric_binding_reconstructs_rest_and_deforms_smoothly :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	make_sheet :: proc(cells: int, y_offset: f32) -> (pos: [dynamic][3]f32, idx: [dynamic]u32) {
		side := cells + 1
		for r in 0 ..< side {
			for c in 0 ..< side {
				u := f32(c) / f32(cells)
				v := f32(r) / f32(cells)
				append(&pos, [3]f32{u - 0.5, 1.0 + y_offset, v - 0.5})
			}
		}
		for r in 0 ..< cells {
			for c in 0 ..< cells {
				a := u32(r * side + c)
				append(&idx, a, a + u32(side), a + 1, a + 1, a + u32(side), a + u32(side) + 1)
			}
		}
		return
	}

	// Test both direct path (2x2 = 8 tris <= 64) and uniform spatial grid path (7x7 = 98 tris > 64).
	for proxy_cells in ([2]int{2, 7}) {
		proxy_pos, proxy_idx := make_sheet(proxy_cells, 0)
		defer delete(proxy_pos); defer delete(proxy_idx)
		render_pos, render_idx := make_sheet(10, 0.03)
		defer delete(render_pos); defer delete(render_idx)
		// Add a slight overhang vertex + negative-side vertex to exercise plane projection & signed normal offset.
		append(&render_pos, [3]f32{0.52, 1.03, 0.0}, [3]f32{0.0, 0.98, 0.0})

		weights, w_ok := cloth_compute_weights(proxy_pos[:], nil, .Auto_Top, {-1, 0, 0}, 0.05, context.temp_allocator)
		if !testing.expect(t, w_ok) {return}
		topo, t_ok := cloth_build_topology(proxy_pos[:], proxy_idx[:], weights, 0, 1.05)
		if !testing.expect(t, t_ok) {return}
		defer cloth_topology_destroy(&topo)

		tris, binds, b_ok := cloth_bind_proxy(topo.particles, topo.vertex_to_particle, proxy_idx[:], render_pos[:])
		if !testing.expect(t, b_ok) {return}
		defer delete(tris); defer delete(binds)

		testing.expect_value(t, len(tris), proxy_cells * proxy_cells * 2)
		testing.expect_value(t, len(binds), len(render_pos))

		// Verify exact rest-pose reconstruction and signed normal offset for every render vertex.
		for rp, vi in render_pos {
			b := binds[vi]
			testing.expect(t, int(b.tri) < len(tris))
			tri := tris[b.tri]
			reconstructed := cloth_proxy_eval_point(
				topo.particles[tri.p0].pos_inv_mass.xyz,
				topo.particles[tri.p1].pos_inv_mass.xyz,
				topo.particles[tri.p2].pos_inv_mass.xyz,
				b,
			)
			testing.expectf(t, linalg.length(reconstructed - rp) < 1e-5, "proxy_cells=%d render vert %d rest err %.6f", proxy_cells, vi, linalg.length(reconstructed - rp))
		}
		// Last vertex was at y = 0.98 (-0.02 below proxy plane y = 1.0).
		testing.expectf(t, abs(binds[len(binds) - 1].normal_offset - (-0.02)) < 1e-5, "negative normal_offset mismatch: %.6f", binds[len(binds) - 1].normal_offset)

		// Verify every proxy particle's reference vertex index points into render_pos.
		for pt, pi in topo.particles {
			rv := transmute(u32)pt.prev_ref_vert.w
			testing.expectf(t, int(rv) < len(render_pos), "particle %d invalid ref_vert %d", pi, rv)
		}

		// Bend/rotate proxy particles rigidly around X = -0.5 by 45 deg downward and confirm render vertices follow cleanly.
		rot := mm.quat_axis_angle({0, 0, 1}, -0.78539816)
		pivot := [3]f32{-0.5, 1.0, 0.0}
		deformed_p := make([][3]f32, len(topo.particles), context.temp_allocator)
		for pt, pi in topo.particles {
			deformed_p[pi] = pivot + mm.quat_rotate(rot, pt.pos_inv_mass.xyz - pivot)
		}
		for rp, vi in render_pos {
			b := binds[vi]
			tri := tris[b.tri]
			got := cloth_proxy_eval_point(deformed_p[tri.p0], deformed_p[tri.p1], deformed_p[tri.p2], b)
			want := pivot + mm.quat_rotate(rot, rp - pivot)
			testing.expectf(t, linalg.length(got - want) < 1e-4, "proxy_cells=%d deformed vert %d mismatch: got %v want %v", proxy_cells, vi, got, want)
		}
	}

	// Degenerate / empty inputs are cleanly rejected.
	_, _, empty_ok := cloth_bind_proxy(nil, nil, nil, nil)
	testing.expect(t, !empty_ok)
}

@(private = "file")
make_closed_thin_slab :: proc(cells: int, half_thickness: f32) -> (positions: [dynamic][3]f32, indices: [dynamic]u32) {
	side := cells + 1
	// Outer sheet at z = +half_thickness (normal +Z)
	for r in 0 ..< side {
		for c in 0 ..< side {
			x := f32(c) / f32(cells) - 0.5
			y := 1.0 - f32(r) / f32(cells)
			append(&positions, [3]f32{x, y, half_thickness})
		}
	}
	// Inner sheet at z = -half_thickness (normal -Z)
	inner_base := u32(side * side)
	for r in 0 ..< side {
		for c in 0 ..< side {
			x := f32(c) / f32(cells) - 0.5
			y := 1.0 - f32(r) / f32(cells)
			append(&positions, [3]f32{x, y, -half_thickness})
		}
	}
	for r in 0 ..< cells {
		for c in 0 ..< cells {
			a := u32(r * side + c)
			// Outer (+Z normal): CCW in XY viewed from +Z
			append(&indices, a, a + u32(side), a + 1, a + 1, a + u32(side), a + u32(side) + 1)
			// Inner (-Z normal): opposite winding
			b := inner_base + a
			append(&indices, b, b + 1, b + u32(side), b + 1, b + u32(side) + 1, b + u32(side))
		}
	}
	// Stitch all 4 borders around the slab perimeter.
	stitch_quad :: proc(idx: ^[dynamic]u32, o0, o1, i0, i1: u32) {
		append(idx, o0, o1, i0, o1, i1, i0)
	}
	for c in 0 ..< cells {
		// Top border (r = 0, +Y normal)
		o0 := u32(c)
		o1 := u32(c + 1)
		stitch_quad(&indices, o0, o1, inner_base + o0, inner_base + o1)
		// Bottom border (r = cells, -Y normal)
		bo0 := u32(cells * side + c)
		bo1 := u32(cells * side + c + 1)
		stitch_quad(&indices, bo1, bo0, inner_base + bo1, inner_base + bo0)
	}
	for r in 0 ..< cells {
		// Left border (c = 0, -X normal)
		o0 := u32(r * side)
		o1 := u32((r + 1) * side)
		stitch_quad(&indices, o1, o0, inner_base + o1, inner_base + o0)
		// Right border (c = cells, +X normal)
		ro0 := u32(r * side + cells)
		ro1 := u32((r + 1) * side + cells)
		stitch_quad(&indices, ro0, ro1, inner_base + ro0, inner_base + ro1)
	}
	return
}

@(private = "file")
make_solid_box :: proc(size: f32) -> (positions: [dynamic][3]f32, indices: [dynamic]u32) {
	h := size * 0.5
	verts := [8][3]f32{
		{-h, -h, -h}, {h, -h, -h}, {h, h, -h}, {-h, h, -h},
		{-h, -h, h}, {h, -h, h}, {h, h, h}, {-h, h, h},
	}
	for v in verts {append(&positions, v)}
	tris := [36]u32{
		4, 5, 6, 4, 6, 7, // +Z
		1, 0, 3, 1, 3, 2, // -Z
		5, 1, 2, 5, 2, 6, // +X
		0, 4, 7, 0, 7, 3, // -X
		7, 6, 2, 7, 2, 3, // +Y
		0, 1, 5, 0, 5, 4, // -Y
	}
	for idx in tris {append(&indices, idx)}
	return
}

@(test)
cloth_auto_thin_shell_extracts_outer_sheet_and_skips_single_sheets_and_solids :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	// 1. Closed double-sided thin cape slab (outer z = +0.002, inner z = -0.002, stitched borders).
	cells :: 6
	side :: cells + 1
	slab_pos, slab_idx := make_closed_thin_slab(cells, 0.002)
	defer delete(slab_pos); defer delete(slab_idx)

	shell, ok := cloth_extract_thin_shell(slab_pos[:], slab_idx[:])
	if !testing.expect(t, ok, "closed thin double-sided slab must activate thin-shell extraction") {return}
	defer cloth_thin_shell_destroy(&shell)

	// Strictly the outer sheet: cells*cells*2 triangles and (cells+1)^2 vertices, all at z = +0.002.
	testing.expect_value(t, len(shell.indices) / 3, cells * cells * 2)
	testing.expect_value(t, len(shell.positions), side * side)
	for p in shell.positions {
		testing.expectf(t, abs(p.z - 0.002) < 1e-5, "extracted outer vertex has z=%.5f, expected +0.002", p.z)
	}

	// Weights (Auto_Top) map cleanly onto the extracted outer sheet and preserve top pinned row.
	full_weights, w_ok := cloth_compute_weights(slab_pos[:], nil, .Auto_Top, {0, 1, 0}, 0.05, context.temp_allocator)
	if !testing.expect(t, w_ok) {return}
	shell_weights, sw_ok := cloth_map_thin_shell_weights(slab_pos[:], slab_idx[:], full_weights, shell, context.temp_allocator)
	if !testing.expect(t, sw_ok) {return}

	topo, t_ok := cloth_build_topology(shell.positions, shell.indices, shell_weights, 0, 1.05)
	if !testing.expect(t, t_ok) {return}
	defer cloth_topology_destroy(&topo)

	testing.expect_value(t, len(topo.particles), side * side)
	testing.expect_value(t, topo.pinned_count, u32(side))
	testing.expect_value(t, topo.free_count, u32(side * side - side))

	tris, binds, b_ok := cloth_bind_proxy(topo.particles, topo.vertex_to_particle, shell.indices, slab_pos[:])
	if !testing.expect(t, b_ok) {return}
	defer delete(tris); defer delete(binds)

	testing.expect_value(t, len(tris), cells * cells * 2)
	testing.expect_value(t, len(binds), len(slab_pos))

	// Outer vertices bind with normal_offset == 0; inner vertices bind with normal_offset ≈ -0.004.
	for rp, vi in slab_pos {
		b := binds[vi]
		tri := tris[b.tri]
		got := cloth_proxy_eval_point(
			topo.particles[tri.p0].pos_inv_mass.xyz,
			topo.particles[tri.p1].pos_inv_mass.xyz,
			topo.particles[tri.p2].pos_inv_mass.xyz,
			b,
		)
		testing.expectf(t, linalg.length(got - rp) < 1e-5, "render vert %d rest reconstruction error %.6f", vi, linalg.length(got - rp))
		if rp.z > 0 {
			testing.expectf(t, abs(b.normal_offset) < 1e-6, "outer vert %d expected normal_offset 0, got %.6f", vi, b.normal_offset)
		} else {
			testing.expectf(t, abs(b.normal_offset - (-0.004)) < 1e-5, "inner vert %d expected normal_offset -0.004, got %.6f", vi, b.normal_offset)
		}
	}

	// 2. Curved double-sided cape (half-cylinder shell r_out=0.252, r_in=0.248) must pick convex outer sheet consistently.
	curved_pos := make([dynamic][3]f32, context.temp_allocator)
	curved_idx := make([dynamic]u32, context.temp_allocator)
	for r in 0 ..< side {
		for c in 0 ..< side {
			ang := -1.2 + 2.4 * f32(c) / f32(cells)
			y := 1.0 - f32(r) / f32(cells)
			append(&curved_pos, [3]f32{0.252 * linalg.sin(ang), y, 0.252 * linalg.cos(ang)})
		}
	}
	c_inner := u32(side * side)
	for r in 0 ..< side {
		for c in 0 ..< side {
			ang := -1.2 + 2.4 * f32(c) / f32(cells)
			y := 1.0 - f32(r) / f32(cells)
			append(&curved_pos, [3]f32{0.248 * linalg.sin(ang), y, 0.248 * linalg.cos(ang)})
		}
	}
	for r in 0 ..< cells {
		for c in 0 ..< cells {
			a := u32(r * side + c)
			append(&curved_idx, a, a + u32(side), a + 1, a + 1, a + u32(side), a + u32(side) + 1)
			b := c_inner + a
			append(&curved_idx, b, b + 1, b + u32(side), b + 1, b + u32(side) + 1, b + u32(side))
		}
	}
	curved_shell, curved_ok := cloth_extract_thin_shell(curved_pos[:], curved_idx[:])
	if testing.expect(t, curved_ok, "curved double-sided cape must activate thin-shell extraction") {
		defer cloth_thin_shell_destroy(&curved_shell)
		testing.expect_value(t, len(curved_shell.indices) / 3, cells * cells * 2)
		for p in curved_shell.positions {
			rad := linalg.length([2]f32{p.x, p.z})
			testing.expectf(t, abs(rad - 0.252) < 1e-4, "curved outer vertex radius %.5f != 0.252", rad)
		}
	}

	// 3. Smoothly rounded/beveled hem closed thin shell (3-segment bevel around perimeter,
	//    every dihedral <= 60 deg) must still split cleanly into outer vs inner without wrapping!
	bevel_pos := make([dynamic][3]f32, context.temp_allocator)
	bevel_idx := make([dynamic]u32, context.temp_allocator)
	// Build a closed extruded thin sheet with a 3-step rounded semicircle along the left/right edges.
	profile_n :: 16
	rows :: 5
	for r in 0 ..= rows {
		y := 1.0 - f32(r) / f32(rows)
		// Outer flat face: x from -0.4 to +0.4 at z = +0.003 (6 steps)
		for k in 0 ..< 6 {
			x := -0.4 + 0.8 * f32(k) / 5.0
			append(&bevel_pos, [3]f32{x, y, 0.003})
		}
		// Right semicircular bevel (3 intermediate steps from +Z through +X to -Z)
		append(&bevel_pos, [3]f32{0.402, y, 0.002})
		append(&bevel_pos, [3]f32{0.403, y, 0.000})
		append(&bevel_pos, [3]f32{0.402, y, -0.002})
		// Inner flat face: x from +0.4 to -0.4 at z = -0.003 (6 steps)
		for k in 0 ..< 6 {
			x := 0.4 - 0.8 * f32(k) / 5.0
			append(&bevel_pos, [3]f32{x, y, -0.003})
		}
		// Left semicircular bevel (1 mid-step at -X, wait: 3 steps for full symmetry!)
		append(&bevel_pos, [3]f32{-0.402, y, -0.002})
		append(&bevel_pos, [3]f32{-0.403, y, 0.000})
		append(&bevel_pos, [3]f32{-0.402, y, 0.002})
	}
	ring :: 18
	for r in 0 ..< rows {
		for k in 0 ..< ring {
			kn := (k + 1) % ring
			a := u32(r * ring + k)
			b := u32(r * ring + kn)
			c := u32((r + 1) * ring + k)
			d := u32((r + 1) * ring + kn)
			append(&bevel_idx, a, c, b, b, c, d)
		}
	}
	bevel_shell, bevel_ok := cloth_extract_thin_shell(bevel_pos[:], bevel_idx[:])
	if testing.expect(t, bevel_ok, "smoothly beveled closed thin shell must activate thin-shell extraction") {
		defer cloth_thin_shell_destroy(&bevel_shell)
		// Should extract roughly half the triangles (~outer sheet, never wrapping onto inner flat z=-0.003).
		testing.expect(t, len(bevel_shell.indices) / 3 < len(bevel_idx) / 3, "bevel shell must drop inner sheet")
		for p in bevel_shell.positions {
			if abs(p.x) < 0.39 {
				testing.expectf(t, p.z > 0, "bevel shell wrapped onto inner flat face at %v", p)
			}
		}
	}

	// 4. Single-sided quad grid must NOT trigger auto thin-shell proxy.
	single_pos, single_idx := make_grid_with_seam(4)
	defer delete(single_pos); defer delete(single_idx)
	_, single_ok := cloth_extract_thin_shell(single_pos[:], single_idx[:])
	testing.expect(t, !single_ok, "single-sided sheet must not trigger thin-shell proxy")

	// 4. Thick solid 3D boxes (both large 0.2m and tiny 0.02m cube) must NOT trigger auto thin-shell proxy.
	for sz in ([2]f32{0.2, 0.02}) {
		box_pos, box_idx := make_solid_box(sz)
		defer delete(box_pos); defer delete(box_idx)
		_, box_ok := cloth_extract_thin_shell(box_pos[:], box_idx[:])
		testing.expectf(t, !box_ok, "solid box (size=%.3fm) must not trigger thin-shell proxy", sz)
	}

	// 6. Pin-connectivity preservation: if extracting a shell severs a small free ornament
	//    from a pinned band it was connected to in the full mesh, cloth_map_thin_shell_weights
	//    pins that severed island so it cannot fall freely under gravity.
	pin_full_pos := [6][3]f32{
		{0, 1, 0}, {1, 1, 0}, {0.5, 0.6, 0},
		{0, 0.3, 0}, {1, 0.3, 0}, {0.5, 0.0, 0},
	}
	pin_full_idx := [9]u32{
		0, 1, 2, // top pinned triangle
		2, 3, 4, // bridge triangle (removed from shell)
		3, 4, 5, // lower ornament triangle (kept in shell, now disconnected from top pin)
	}
	pin_full_w := [6]f32{0, 0, 1, 1, 1, 1}
	severed_shell := Thin_Shell_Proxy{
		positions = pin_full_pos[:],
		indices   = []u32{0, 1, 2, 3, 4, 5},
		src_verts = []u32{0, 1, 2, 3, 4, 5},
	}
	mapped_w, map_ok := cloth_map_thin_shell_weights(pin_full_pos[:], pin_full_idx[:], pin_full_w[:], severed_shell, context.temp_allocator)
	if testing.expect(t, map_ok) {
		testing.expect_value(t, mapped_w[0], f32(0))
		testing.expect_value(t, mapped_w[1], f32(0))
		testing.expect_value(t, mapped_w[2], f32(1)) // still connected to top pin -> stays free
		testing.expect_value(t, mapped_w[3], f32(0)) // severed from top pin -> auto-pinned!
		testing.expect_value(t, mapped_w[4], f32(0))
		testing.expect_value(t, mapped_w[5], f32(0))
	}

	// 7. Degenerate / hostile inputs are cleanly rejected.
	_, empty_thin := cloth_extract_thin_shell(nil, nil)
	testing.expect(t, !empty_thin)
	nan := transmute(f32)u32(0x7fc00000)
	bad_pos := slab_pos[:]
	saved := bad_pos[0]
	bad_pos[0].x = nan
	_, nan_ok := cloth_extract_thin_shell(bad_pos, slab_idx[:])
	bad_pos[0] = saved
	testing.expect(t, !nan_ok, "NaN positions must be rejected")
}
