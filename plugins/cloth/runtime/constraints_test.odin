package cloth

import "core:math"
import "core:math/linalg"
import "core:testing"
import "mirai:asset"
import mm "mirai:std/math"

// A square sheet of `size` metres in the XY plane hanging from y = 0, with a seam of repeated
// vertices across its middle as the clusters of a mesh leave one.
@(private = "file")
seamed_sheet :: proc(cells: int, size: f32) -> (positions: [dynamic][3]f32, indices: [dynamic]u32) {
	positions = make([dynamic][3]f32, context.temp_allocator)
	indices = make([dynamic]u32, context.temp_allocator)
	side := cells + 1
	half := cells / 2
	for part in ([2][2]int{{0, half}, {half, cells}}) {
		base := u32(len(positions))
		for r in part[0] ..= part[1] {
			for c in 0 ..< side {
				append(&positions, [3]f32{(f32(c) / f32(cells) - 0.5) * size, -f32(r) / f32(cells) * size, 0})
			}
		}
		for r in 0 ..< part[1] - part[0] {
			for c in 0 ..< cells {
				a := base + u32(r * side + c)
				append(&indices, a, a + u32(side), a + 1, a + 1, a + u32(side), a + u32(side) + 1)
			}
		}
	}
	return
}

@(private = "file")
sheet_topology :: proc(t: ^testing.T, cells: int, size: f32, pin_band: f32) -> (topo: Cloth_Topology, ok: bool) {
	positions, indices := seamed_sheet(cells, size)
	maps, mapped := cloth_compute_maps(positions[:], nil, .Auto_Top, {0, 1, 0}, pin_band, context.temp_allocator)
	if !testing.expect(t, mapped) {return}
	topo, ok = cloth_build_topology({positions = positions[:], indices = indices[:], maps = maps})
	testing.expect(t, ok)
	return
}

@(test)
cloth_welds_the_seams_of_a_mesh_and_colors_constraints_no_two_of_a_batch_share_a_particle :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	positions, _ := seamed_sheet(4, 1)
	testing.expect_value(t, len(positions), 30)
	topo, ok := sheet_topology(t, 4, 1, 0.05)
	if !ok {return}
	defer cloth_topology_destroy(&topo)

	testing.expect_value(t, len(topo.rest), 25)
	testing.expect_value(t, topo.pinned_count, u32(5))
	testing.expect_value(t, topo.free_count, u32(20))
	testing.expect_value(t, len(topo.vertex_to_particle), 30)
	testing.expect_value(t, len(topo.tris), 32)
	testing.expect_value(t, len(topo.corners), 96)

	counts: [Cloth_Constraint_Kind]u32
	for kind in Cloth_Constraint_Kind {
		for batch in (topo.stretch_batches if kind == .Stretch else topo.bend_batches) {
			counts[kind] += batch.count
			seen := make(map[u32]struct {}, int(batch.count) * 4, context.temp_allocator)
			for c in topo.constraints[batch.first:][:batch.count] {
				for p in ([4]u32{c.a, c.b, c.c, c.d}) {
					if p == CLOTH_INVALID {continue}
					testing.expectf(t, !(p in seen), "a %v batch moves particle %d twice", kind, p)
					seen[p] = {}
				}
				testing.expect(t, c.scale > 0 && (kind == .Bend || c.rest > 0))
				testing.expect(t, (kind == .Bend) == (c.c != CLOTH_INVALID))
			}
		}
	}
	// 20 + 20 sides and 16 diagonals, less the 4 between pinned particles; a hinge on each of the
	// 56 - 16 edges two triangles share.
	testing.expect_value(t, counts[.Stretch], u32(52))
	testing.expect_value(t, counts[.Bend], u32(40))
	testing.expect_value(t, int(counts[.Stretch] + counts[.Bend]), len(topo.constraints))

	for r, i in topo.rest {
		corners := topo.corners[r.corner_first:][:r.corner_count]
		testing.expect(t, len(corners) >= 1 && len(corners) <= 6)
		for corner in corners {testing.expect(t, int(corner.b) != i && int(corner.c) != i)}
		testing.expect(t, abs(r.normal_tether.z) > 0.999, "the normal of a flat sheet is not across it")
		if r.pos_inv_area.w == 0 {
			testing.expect(t, r.maps.x == 0 && r.tether_anchor == CLOTH_INVALID)
			continue
		}
		// The tether of a particle is the way along the cloth to the pinned row, across the seam too.
		testing.expect(t, int(r.tether_anchor) < len(topo.rest) && topo.rest[r.tether_anchor].pos_inv_area.w == 0)
		testing.expectf(t, abs(r.normal_tether.w - -r.pos_inv_area.y) < 1e-4, "tether %.4f of a particle %.4f under the pinned row", r.normal_tether.w, -r.pos_inv_area.y)
		testing.expect_value(t, r.maps, [4]f32{1, 1, 1, 1})
	}
}

// What makes a sheet hang the same with 200 vertices as with 2,000: its particles weigh the area
// around them, so the whole weighs the same, and an edge and a hinge take the share of the
// surface that leaves the compliance of the fabric, in physical units, as it was given.
@(test)
cloth_mass_and_compliance_are_those_of_the_surface_whatever_the_size_of_its_triangles :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	Measured :: struct {area, side_scale, diagonal_scale, hinge_scale: f32}
	measured: [2]Measured
	for cells, at in ([2]int{8, 24}) {
		topo, ok := sheet_topology(t, cells, 2, 0)
		if !ok {return}
		defer cloth_topology_destroy(&topo)
		testing.expect_value(t, topo.pinned_count, u32(cells + 1))
		m := &measured[at]
		for r in topo.rest {
			// A pinned particle holds area too: that of its row is half a cell deep.
			if r.pos_inv_area.w > 0 {m.area += 1 / r.pos_inv_area.w}
		}
		m.area += 2 * (2 / f32(cells)) / 2
		h := 2 / f32(cells)
		sides, diagonals, hinges: int
		for batch in topo.stretch_batches {
			for c in topo.constraints[batch.first:][:batch.count] {
				a, b := topo.rest[c.a].pos_inv_area.xyz, topo.rest[c.b].pos_inv_area.xyz
				inside := abs(a.x) < 0.99 && abs(b.x) < 0.99 && a.y > -1.99 && b.y > -1.99 && a.y < -0.01 && b.y < -0.01
				if !inside {continue}
				if abs(c.rest - h) < 1e-4 {m.side_scale += c.scale; sides += 1} else {m.diagonal_scale += c.scale; diagonals += 1}
			}
		}
		for batch in topo.bend_batches {
			for c in topo.constraints[batch.first:][:batch.count] {
				a, b := topo.rest[c.a].pos_inv_area.xyz, topo.rest[c.b].pos_inv_area.xyz
				if abs(linalg.length(b - a) - h) > 1e-4 {continue}
				testing.expect(t, abs(c.rest) < 1e-4, "a hinge of a flat sheet is not flat at rest")
				m.hinge_scale += c.scale
				hinges += 1
			}
		}
		if !testing.expect(t, sides > 0 && diagonals > 0 && hinges > 0) {return}
		m.side_scale /= f32(sides)
		m.diagonal_scale /= f32(diagonals)
		m.hinge_scale /= f32(hinges)
	}
	for m in measured {
		testing.expectf(t, abs(m.area - 4) < 1e-3, "the particles of a sheet of 4 m^2 hold %.4f m^2", m.area)
		// A side between two triangles of half a cell each, a diagonal twice as long squared.
		testing.expectf(t, abs(m.side_scale - 1) < 1e-3, "side scale %.4f", m.side_scale)
		testing.expectf(t, abs(m.diagonal_scale - 2) < 1e-3, "diagonal scale %.4f", m.diagonal_scale)
		testing.expectf(t, abs(m.hinge_scale - 1) < 1e-3, "hinge scale %.4f", m.hinge_scale)
	}
}

@(test)
cloth_maps_come_from_the_vertex_colors_or_the_band_at_the_top :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	positions := [4][3]f32{{0, 1, 0}, {0, 0.5, 0}, {0, 0.02, 0}, {0, 0, 0}}
	// rgba8 with red in the low byte: max distance, backstop distance, backstop radius, drive.
	colors := [4]u32{0xff_ff_ff_00, 0x33_66_99_cc, 0xff_ff_ff_ff, 0x00_00_00_ff}
	maps, ok := cloth_compute_maps(positions[:], colors[:], .Vertex_Colors, {0, 1, 0}, 0.1, context.temp_allocator)
	if !testing.expect(t, ok) {return}
	testing.expect_value(t, maps[0], [4]f32{0, 1, 1, 1})
	for want, channel in ([4]f32{0xcc, 0x99, 0x66, 0x33}) {
		testing.expect(t, abs(maps[1][channel] - want / 255) < 1e-6)
	}
	testing.expect_value(t, maps[3], [4]f32{1, 0, 0, 0})

	// A mesh nobody painted, and one without colors, pin the band at the top of the axis.
	white := [4]u32{0xffffffff, 0xffffffff, 0xffffffff, 0xffffffff}
	for unpainted in ([2][]u32{white[:], nil}) {
		maps, ok = cloth_compute_maps(positions[:], unpainted, .Vertex_Colors, {0, 1, 0}, 0.1, context.temp_allocator)
		if !testing.expect(t, ok) {return}
		testing.expect_value(t, maps[0], [4]f32{0, 1, 1, 1})
		testing.expect_value(t, maps[1], [4]f32{1, 1, 1, 1})
	}
	maps, ok = cloth_compute_maps(positions[:], colors[:], .Auto_Top, {0, -1, 0}, 0.05, context.temp_allocator)
	testing.expect(t, ok && maps[0].x == 1 && maps[2].x == 0 && maps[3].x == 0, "Auto_Top does not pin the band at the top of its axis")
	_, ok = cloth_compute_maps(nil, nil, .Auto_Top, {0, 1, 0}, 0.1, context.temp_allocator)
	testing.expect(t, !ok)
}

// The hinge of two triangles: (c, a, b) and (d, b, a) about the edge a to b, d lifted by `angle`.
@(private = "file")
hinge :: proc(angle: f32) -> [4][3]f32 {
	return {{0, 0, 0}, {0, 0, 1}, {-1, 0, 0.4}, {math.cos(angle), math.sin(angle), 0.7}}
}

@(test)
cloth_dihedral_is_the_signed_fold_of_a_hinge_and_its_gradient :: proc(t: ^testing.T) {
	for want in ([7]f32{0, 0.3, -0.3, 1.2, -1.2, 2.8, -2.8}) {
		x := hinge(want)
		angle, grad, ok := cloth_dihedral(x[0], x[1], x[2], x[3])
		if !testing.expect(t, ok) {return}
		testing.expectf(t, abs(angle - want) < 1e-4, "a hinge folded by %.3f measures %.3f", want, angle)
		// Central differences, in f64 so the step does not drown in rounding.
		for p in 0 ..< 4 {
			for axis in 0 ..< 3 {
				h :: 1e-3
				hi, lo := x, x
				hi[p][axis] += h
				lo[p][axis] -= h
				a_hi, _, _ := cloth_dihedral(hi[0], hi[1], hi[2], hi[3])
				a_lo, _, _ := cloth_dihedral(lo[0], lo[1], lo[2], lo[3])
				slope := (a_hi - a_lo) / (2 * h)
				testing.expectf(t, abs(slope - grad[p][axis]) < 2e-3, "fold %.2f, vertex %d axis %d: gradient %.4f, measured %.4f", want, p, axis, grad[p][axis], slope)
			}
		}
		// A turn of the whole hinge and a move of it change no angle: the gradients cancel.
		sum: [3]f32
		for g in grad {sum += g}
		testing.expect(t, linalg.length(sum) < 1e-4)
	}
	_, _, ok := cloth_dihedral({0, 0, 0}, {0, 0, 1}, {0, 0, 2}, {1, 0, 0})
	testing.expect(t, !ok, "a triangle without area gave an angle")
}

// What the length across a hinge cannot hold and its angle does. A patch made folded one way and
// pushed through to the other has that length as it was made, so a spring across it is at rest
// inside out: the angle is as far from rest as it can be, and brings it back. And a flat sheet
// lifted a little barely changes that length (with the square of the lift) while its angle
// changes with the lift itself, so it resists from the first.
@(test)
cloth_bending_brings_back_a_patch_pushed_inside_out_and_holds_a_flat_sheet_from_the_first :: proc(t: ^testing.T) {
	made := hinge(0.7)
	rest, _, _ := cloth_dihedral(made[0], made[1], made[2], made[3])
	across := linalg.length(made[3] - made[2])
	x := hinge(-0.7)
	inverted, _, _ := cloth_dihedral(x[0], x[1], x[2], x[3])
	testing.expect(t, abs(inverted + rest) < 1e-4)
	// Mirrored through the plane of the first triangle, the length across is the same...
	mirrored := made
	mirrored[3].y = -mirrored[3].y
	testing.expect(t, abs(linalg.length(mirrored[3] - mirrored[2]) - across) < 1e-5)
	// ...and the angle unfolds it, with nothing else holding the patch.
	w := [4]f32{1, 1, 1, 1}
	for _ in 0 ..< 40 {cloth_bend_project(&x, w, rest, 0)}
	angle, _, _ := cloth_dihedral(x[0], x[1], x[2], x[3])
	testing.expectf(t, abs(angle - rest) < 1e-3, "a patch made folded by %.3f and pushed to %.3f came back to %.3f", rest, inverted, angle)
	for edge in ([5][2]int{{0, 1}, {0, 2}, {1, 2}, {0, 3}, {1, 3}}) {
		was := linalg.length(made[edge[1]] - made[edge[0]])
		now := linalg.length(x[edge[1]] - x[edge[0]])
		testing.expectf(t, abs(now - was) < 0.25 * was, "unfolding stretched the edge %v from %.3f to %.3f", edge, was, now)
	}
	// A compliance leaves a share of the fold at each step: softer, less.
	stiff, soft := hinge(-0.7), hinge(-0.7)
	cloth_bend_project(&stiff, w, rest, 0.5)
	cloth_bend_project(&soft, w, rest, 50)
	a_stiff, _, _ := cloth_dihedral(stiff[0], stiff[1], stiff[2], stiff[3])
	a_soft, _, _ := cloth_dihedral(soft[0], soft[1], soft[2], soft[3])
	testing.expect(t, a_stiff > a_soft && a_soft > inverted, "a softer hinge unfolded more")

	flat := hinge(0)
	flat_across := linalg.length(flat[3] - flat[2])
	lifts := [2]f32{1e-2, 1e-3}
	folds, lengths, pulls: [2]f32
	for lift, i in lifts {
		lifted := flat
		lifted[3].y += lift
		folds[i], _, _ = cloth_dihedral(lifted[0], lifted[1], lifted[2], lifted[3])
		lengths[i] = abs(linalg.length(lifted[3] - lifted[2]) - flat_across)
		cloth_bend_project(&lifted, w, 0, 1)
		left, _, _ := cloth_dihedral(lifted[0], lifted[1], lifted[2], lifted[3])
		pulls[i] = folds[i] - left
	}
	testing.expectf(t, abs(folds[0] / folds[1] - 10) < 0.05, "a lift ten times smaller folds the hinge %.2f times less", folds[0] / folds[1])
	testing.expectf(t, lengths[0] / max(lengths[1], 1e-12) > 50, "a lift ten times smaller changes the length across %.1f times less", lengths[0] / max(lengths[1], 1e-12))
	testing.expectf(t, pulls[1] > 0 && abs(pulls[0] / pulls[1] - 10) < 0.5, "a lift ten times smaller is unfolded %.2f times less", pulls[0] / pulls[1])
}

@(test)
cloth_stretch_projection_shares_the_correction_by_inverse_mass :: proc(t: ^testing.T) {
	a, b := [3]f32{0, 0, 0}, [3]f32{2, 0, 0}
	cloth_stretch_project(&a, &b, 1, 3, 1, 0)
	testing.expect(t, abs(a.x - 0.25) < 1e-6 && abs(b.x - 1.25) < 1e-6)
	a, b = {0, 0, 0}, {2, 0, 0}
	cloth_stretch_project(&a, &b, 0, 1, 1, 0)
	testing.expect(t, a.x == 0 && abs(b.x - 1) < 1e-6, "a pinned particle moved")
	a, b = {0, 0, 0}, {2, 0, 0}
	cloth_stretch_project(&a, &b, 1, 1, 1, 2)
	testing.expect(t, abs(b.x - a.x - 1.5) < 1e-6, "a compliance as large as the inverse masses does not leave half the stretch")
	cloth_stretch_project(&a, &b, 0, 0, 1, 0)
	testing.expect(t, abs(b.x - a.x - 1.5) < 1e-6)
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
	all, ok_all := cloth_pool_take(&p, 100)
	testing.expect(t, ok_all && all == 0)
}

// A collider given in the space of a bone lands where the bone is, whatever the bind of its
// joint: the row the solver takes went through that bind, and the palette of the skin, which is
// joint * inverse_bind, takes it from there. One of no bone stays where it was given, one that
// is not numbers is refused, and its friction and the radius of its far end are what the solver
// takes.
@(test)
cloth_bone_colliders_follow_a_bone_whose_bind_is_not_the_identity :: proc(t: ^testing.T) {
	bind := linalg.matrix4_translate_f32({0.4, 1.3, -0.2}) * linalg.matrix4_rotate_f32(0.9, linalg.normalize([3]f32{1, 2, -1})) * linalg.matrix4_scale_f32({1.25, 1.25, 1.25})
	binds := [2]mm.Mat4{mm.MAT4_IDENTITY, bind}
	joint := linalg.matrix4_translate_f32({-2, 0.5, 3}) * linalg.matrix4_rotate_f32(-1.7, linalg.normalize([3]f32{0.3, 1, 0.2}))
	palette := joint * linalg.inverse(bind)
	given := Cloth_Collider{point_a = {0.1, 0.2, -0.3}, point_b = {-0.4, 0.5, 0.6}, radius = 0.25, radius_b = 0.1, bone = 1, kind = .Capsule, friction = 7}
	row, ok := cloth_collider_row(given, binds[:])
	if !testing.expect(t, ok) {return}
	at :: proc(m: mm.Mat4, p: [3]f32) -> [3]f32 {return (m * [4]f32{p.x, p.y, p.z, 1}).xyz}
	testing.expect(t, linalg.length(at(palette, row.point_a) - at(joint, given.point_a)) < 1e-5, "the start of the capsule is not where its bone has it")
	testing.expect(t, linalg.length(at(palette, row.point_b) - at(joint, given.point_b)) < 1e-5, "the end of the capsule is not where its bone has it")
	testing.expect(t, row.bone == 1 && row.kind == 1 && row.radius == 0.25 && row.radius_b == 0.1 && row.friction == 1)

	free := given
	free.bone = -7
	free.radius_b = 0
	row, ok = cloth_collider_row(free, binds[:])
	testing.expect(t, ok && row.bone == -1 && row.radius_b == 0 && row.point_a == given.point_a && row.point_b == given.point_b, "a collider of no bone moved")
	past := given
	past.bone = 2
	row, ok = cloth_collider_row(past, binds[:])
	testing.expect(t, ok && row.bone == 2 && row.point_a == given.point_a, "a joint the mesh has no bind of is not bound at the identity")
	nan := transmute(f32)u32(0x7fc00000)
	for hostile in ([5]Cloth_Collider{{point_a = {nan, 0, 0}}, {point_b = {0, max(f32) * 2, 0}}, {radius = -1}, {radius_b = -0.5}, {radius = 1, radius_b = nan}}) {
		_, taken := cloth_collider_row(hostile, binds[:])
		testing.expect(t, !taken, "a collider that is not numbers was taken")
	}
	bad := given
	bad.friction = nan
	row, ok = cloth_collider_row(bad, binds[:])
	testing.expect(t, ok && row.friction == 0)
}

@(test)
cloth_takes_every_value_of_a_component_within_its_range :: proc(t: ^testing.T) {
	nan := transmute(f32)u32(0x7fc00000)
	hostile := Cloth {
		weight_mode        = Cloth_Weight_Mode(200),
		substeps           = 0,
		pin_axis           = {nan, 2, -3},
		pin_band           = 4,
		density            = 0,
		stretch_compliance = -1,
		bend_compliance    = nan,
		tether_scale       = -2,
		damping            = max(f32) * 2,
		drag               = nan,
		lift               = -1,
		inertia_scale      = 9,
		teleport_distance  = -1,
		bind_distance      = nan,
	}
	s := cloth_sane(hostile)
	d := CLOTH_DEFAULT
	testing.expect(t, s.weight_mode == d.weight_mode && s.substeps == 1)
	testing.expect(t, s.pin_axis == [3]f32{d.pin_axis.x, 1, -1} && s.pin_band == 1)
	testing.expect(t, s.density == 0.01 && s.stretch_compliance == 0 && s.bend_compliance == d.bend_compliance)
	testing.expect(t, s.tether_scale == 0 && s.damping == d.damping && s.drag == d.drag && s.lift == 0)
	testing.expect(t, s.inertia_scale == 1 && s.teleport_distance == 0 && s.bind_distance == 0)
	testing.expect_value(t, cloth_sane(CLOTH_DEFAULT), CLOTH_DEFAULT)
}

// The joints of a proxy and of the mesh it clothes meet in the bones of their skeleton.
@(test)
cloth_proxy_influences_name_the_joints_of_the_mesh_by_their_bone :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	proxy_joints := [3]asset.Rig_Joint{{node = 7}, {node = 3}, {node = 9}}
	mesh_joints := [4]asset.Rig_Joint{{node = 1}, {node = 9}, {node = 7}, {node = 3}}
	skin: [2]asset.Skin_Vertex
	skin[0].joints, skin[0].weights = {0, 1, 2, 0, 0, 0, 0, 0}, {100, 100, 55, 0, 0, 0, 0, 0}
	skin[1].joints, skin[1].weights = {2, 200, 0, 0, 0, 0, 0, 0}, {255, 0, 0, 0, 0, 0, 0, 0}
	if !testing.expect(t, skin_remap(skin[:], proxy_joints[:], mesh_joints[:])) {return}
	testing.expect_value(t, skin[0].joints, [8]u16{2, 3, 1, 0, 0, 0, 0, 0})
	// An influence without weight names nothing.
	testing.expect_value(t, skin[1].joints, [8]u16{1, 200, 0, 0, 0, 0, 0, 0})

	same := skin
	testing.expect(t, skin_remap(same[:], mesh_joints[:], mesh_joints[:]) && same == skin, "the same joints renamed an influence")
	missing := [1]asset.Rig_Joint{{node = 42}}
	lone := [1]asset.Skin_Vertex{{weights = {255, 0, 0, 0, 0, 0, 0, 0}}}
	testing.expect(t, !skin_remap(lone[:], missing[:], mesh_joints[:]), "a joint the mesh has no bone of was taken")
	past := [1]asset.Skin_Vertex{{joints = {5, 0, 0, 0, 0, 0, 0, 0}, weights = {255, 0, 0, 0, 0, 0, 0, 0}}}
	testing.expect(t, !skin_remap(past[:], proxy_joints[:], mesh_joints[:]), "an influence past the joints of the proxy was taken")
}

// The vertices of the mesh a cloth is made of follow their own particle, and a pinned one keeps
// the pose its skin gives it.
@(test)
cloth_binds_the_vertices_of_its_own_mesh_to_their_particles :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	topo, ok := sheet_topology(t, 4, 1, 0.05)
	if !ok {return}
	defer cloth_topology_destroy(&topo)
	binds, bound := cloth_bind_direct(&topo)
	if !testing.expect(t, bound) {return}
	defer delete(binds)
	testing.expect_value(t, len(binds), 30)
	normals := make([][3]f32, len(topo.rest), context.temp_allocator)
	for r, i in topo.rest {normals[i] = r.normal_tether.xyz}
	for b, vi in binds {
		particle := topo.vertex_to_particle[vi]
		if topo.rest[particle].pos_inv_area.w == 0 {
			testing.expect_value(t, b.tri, CLOTH_INVALID)
			continue
		}
		if !testing.expect(t, int(b.tri) < len(topo.tris) && b.offset == 0) {continue}
		tri := topo.tris[b.tri]
		weights := [3]f32{1 - b.bary_u - b.bary_v, b.bary_u, b.bary_v}
		for p, k in ([3]u32{tri.p0, tri.p1, tri.p2}) {
			testing.expect_value(t, weights[k], f32(1) if p == particle else 0)
		}
	}
}

// A mesh follows the cloth of a coarser proxy: every vertex comes back to where it was at rest,
// through its offset from the proxy too, it folds with the proxy without a step where two of its
// triangles meet, and the vertices by the pinned part of the proxy, and those too far from it,
// keep the pose they have.
@(test)
cloth_proxy_binds_reproduce_the_rest_fold_smoothly_and_leave_out_what_is_not_cloth :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	topo, ok := sheet_topology(t, 4, 1, 0.25)
	if !ok {return}
	defer cloth_topology_destroy(&topo)

	// A finer sheet 3 mm in front of the proxy, wavy, and a body 30 cm behind it.
	render := make([dynamic][3]f32, context.temp_allocator)
	fine :: 16
	for r in 0 ..= fine {
		for c in 0 ..= fine {
			x, y := f32(c) / fine - 0.5, -f32(r) / fine
			append(&render, [3]f32{x, y, 0.003 + 0.002 * math.sin(x * 40) * math.cos(y * 31)})
		}
	}
	sheet_count := len(render)
	for k in 0 ..< 20 {append(&render, [3]f32{f32(k) / 20 - 0.5, -0.6, -0.3})}

	binds, bound := cloth_bind_proxy(&topo, render[:], 0.1)
	if !testing.expect(t, bound) {return}
	defer delete(binds)
	testing.expect_value(t, len(binds), len(render))

	Posed :: struct {positions, normals: [][3]f32}
	pose :: proc(topo: ^Cloth_Topology, fold: f32) -> (p: Posed) {
		p.positions = make([][3]f32, len(topo.rest), context.temp_allocator)
		p.normals = make([][3]f32, len(topo.rest), context.temp_allocator)
		// The sheet rolled about the X axis: flat with no fold.
		for r, i in topo.rest {
			at := r.pos_inv_area.xyz
			if fold == 0 {p.positions[i] = at; continue}
			radius := 1 / fold
			p.positions[i] = {at.x, -radius * math.sin(-at.y * fold), radius * (1 - math.cos(-at.y * fold))}
		}
		for tri in topo.tris {
			normal := linalg.cross(p.positions[tri.p1] - p.positions[tri.p0], p.positions[tri.p2] - p.positions[tri.p0])
			p.normals[tri.p0] += normal
			p.normals[tri.p1] += normal
			p.normals[tri.p2] += normal
		}
		for &n in p.normals {n = linalg.normalize(n)}
		return
	}
	eval :: proc(topo: ^Cloth_Topology, p: Posed, b: Gpu_Cloth_Bind) -> [3]f32 {
		tri := topo.tris[b.tri]
		return cloth_bind_eval(p.positions[tri.p0], p.positions[tri.p1], p.positions[tri.p2], p.normals[tri.p0], p.normals[tri.p1], p.normals[tri.p2], b)
	}

	rest := pose(&topo, 0)
	followed, kept: int
	for b, vi in binds {
		at := render[vi]
		if vi >= sheet_count {
			testing.expectf(t, b.tri == CLOTH_INVALID, "a vertex 30 cm from the proxy follows it with a bind distance of 10 cm")
			continue
		}
		if b.tri == CLOTH_INVALID {
			// Its nearest triangle has no free particle: it is within the pinned quarter.
			testing.expectf(t, at.y > -0.25 - 1e-4, "a vertex at y %.3f, by free cloth, keeps its pose", at.y)
			kept += 1
			continue
		}
		followed += 1
		back := eval(&topo, rest, b)
		testing.expectf(t, linalg.length(back - at) < 1e-5, "vertex %d at %v comes back to %v at rest", vi, at, back)
	}
	testing.expect(t, kept > 0 && followed > kept, "the pinned quarter of the proxy does not leave its vertices out")

	// Folded, a vertex stays its 3 mm off the cloth, and neighbours stay neighbours across the
	// triangles of the proxy: no step opens between two rows of the mesh.
	folded := pose(&topo, 1.2)
	for r in 0 ..< fine {
		for c in 0 ..< fine {
			a, b := binds[r * (fine + 1) + c], binds[(r + 1) * (fine + 1) + c]
			if a.tri == CLOTH_INVALID || b.tri == CLOTH_INVALID {continue}
			pa, pb := eval(&topo, folded, a), eval(&topo, folded, b)
			apart := linalg.length(pb - pa)
			was := linalg.length(render[(r + 1) * (fine + 1) + c] - render[r * (fine + 1) + c])
			testing.expectf(t, abs(apart - was) < 0.15 * was, "rows %d and %d, %.4f apart at rest, are %.4f apart folded", r, r + 1, was, apart)
		}
	}

	// With no bind distance every vertex follows what is nearest it.
	all, all_bound := cloth_bind_proxy(&topo, render[:], 0)
	if !testing.expect(t, all_bound) {return}
	defer delete(all)
	for b in all[sheet_count:] {testing.expect(t, b.tri != CLOTH_INVALID)}
	_, none := cloth_bind_proxy(&topo, nil, 0)
	testing.expect(t, !none)
}

@(test)
cloth_refuses_a_mesh_no_cloth_can_be_made_of :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	positions := [3][3]f32{{0, 0, 0}, {1, 0, 0}, {0, 1, 0}}
	maps := [3][4]f32{{0, 1, 1, 1}, {1, 1, 1, 1}, {1, 1, 1, 1}}
	nan := transmute(f32)u32(0x7fc00000)
	Case :: struct {positions: [][3]f32, indices: []u32, maps: [][4]f32, skin: []asset.Skin_Vertex}
	line := [3][3]f32{{0, 0, 0}, {1, 0, 0}, {2, 0, 0}}
	off := [3][3]f32{{0, 0, 0}, {nan, 0, 0}, {0, 1, 0}}
	one_skin: [1]asset.Skin_Vertex
	for c in ([]Case{
		{nil, {0, 1, 2}, nil, nil},
		{positions[:], {0, 1}, maps[:], nil},
		{positions[:], {0, 1, 2}, maps[:2], nil},
		{positions[:], {0, 1, 2}, maps[:], one_skin[:]},
		{line[:], {0, 1, 2}, maps[:], nil},
		{off[:], {0, 1, 2}, maps[:], nil},
		{positions[:], {0, 1, 7}, maps[:], nil},
	}) {
		topo, ok := cloth_build_topology({positions = c.positions, indices = c.indices, maps = c.maps, skin = c.skin})
		testing.expect(t, !ok && topo.rest == nil, "a mesh no cloth can be made of gave one")
	}
	topo, ok := cloth_build_topology({positions = positions[:], indices = {0, 1, 2}, maps = maps[:]})
	if !testing.expect(t, ok) {return}
	defer cloth_topology_destroy(&topo)
	testing.expect(t, topo.pinned_count == 1 && topo.free_count == 2 && len(topo.bend_batches) == 0)
}

@(test)
cloth_step_timing_scales_substeps_on_slow_frames :: proc(t: ^testing.T) {
	nan := transmute(f32)u32(0x7fc00000)
	inf := transmute(f32)u32(0x7f800000)
	Case :: struct {
		frame_dt, time_dt: f32,
		base:              u8,
		want_dt:           f32,
		want_substeps:     u32,
	}
	for c in ([]Case{
		{1.0 / 60.0, 0, 6, 1.0 / 60.0, 6},
		{1.0 / 20.0, 0, 6, 0.05, 6},
		{0.1, 0, 6, 0.1, 12},
		{0.25, 0, 4, 0.1, 8},
		{0, 1.0 / 60.0, 4, 1.0 / 60.0, 4},
		{nan, 0, 4, 1.0 / 60.0, 4},
		{inf, -1, 0, 1.0 / 60.0, 1},
	}) {
		dt, substeps := cloth_step_timing(c.frame_dt, c.time_dt, c.base)
		testing.expectf(t, abs(dt - c.want_dt) < 1e-6 && substeps == c.want_substeps, "frame_dt=%v time_dt=%v base=%d -> dt=%v substeps=%d", c.frame_dt, c.time_dt, c.base, dt, substeps)
		testing.expect(t, dt / f32(substeps) <= 0.05 / f32(max(u32(c.base), 1)) + 1e-6, "sub_dt exceeded 1/(20*base)")
	}
}
