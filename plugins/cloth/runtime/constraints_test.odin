package cloth

import "core:math/linalg"
import "core:testing"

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
