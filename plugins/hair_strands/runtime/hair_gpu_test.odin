package hair_strands

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "mirai:asset"
import "core:path/filepath"
import "core:testing"
import "mirai:core"
import erender "mirai:engine/render"
import escene "mirai:engine/scene"
import volume "mirai:engine/volume"
import "mirai:host"
import gpu "mirai:render"
import "mirai:rhi"
import "mirai:rhi/shared_device"
import "mirai:std/base"
import "mirai:std/geom"
import mm "mirai:std/math"

@(private = "file")
ROOT :: #directory + "/../../.."

@(private)
@(test_world)
Hair_Test_World :: struct {
	using world: Test_World,
	strands:     core.Table(Hair_Strands),
	colliders:   core.Table(Hair_Colliders),
	meshes:      core.Table(erender.Mesh_Renderer),
	worlds:      core.Table(core.World_Transform),
	parents:     core.Table(core.Parent),
	hidden:      core.Table(erender.Hidden),
	winds:       core.Table(volume.Wind),
	gravities:   core.Table(volume.Gravity),
	volumes:     core.Table(volume.Volume),
	sections:    core.Table(escene.Scene_Reference),
	splines:     core.Table(volume.Spline),
}

@(private = "file")
build_scalp_patch_mesh :: proc(a: ^host.Assets) -> (id: base.Asset_Id, ok: bool) {
	// Horizontal scalp patch in XZ at y = 1.0 facing +Y.
	positions := [4][3]f32{
		{-0.5, 1.0, -0.5},
		{-0.5, 1.0, 0.5},
		{0.5, 1.0, -0.5},
		{0.5, 1.0, 0.5},
	}
	normals := [4][3]f32{{0, 1, 0}, {0, 1, 0}, {0, 1, 0}, {0, 1, 0}}
	uvs := [4][2]f32{{0, 0}, {0, 1}, {1, 0}, {1, 1}}
	// Winding so cross(b-a, c-a) = +Y.
	indices := [6]u32{0, 1, 2, 2, 1, 3}
	return host.assets_mesh_generate(a, geom.Mesh{
		positions = positions[:],
		normals   = normals[:],
		uvs       = uvs[:],
		indices   = indices[:],
	}, options = {no_lods = true, label = "scalp patch"})
}

@(private = "file")
is_finite_vec3 :: proc(v: [3]f32) -> bool {
	return !math.is_nan(v.x) && !math.is_inf(v.x) && !math.is_nan(v.y) && !math.is_inf(v.y) && !math.is_nan(v.z) && !math.is_inf(v.z)
}

// Proving test 1: strand roots track a live skinned moving scalp triangle on GPU,
// strands drape under gravity and sway under wind, and produce valid finite ribbon
// vertices with 0 validation errors or leaks.
@(test)
gpu_dense_hair_tracks_skinned_scalp_and_wind_with_pixel_width :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	root, _ := filepath.clean(ROOT, context.temp_allocator)
	loaded, problem := gpu.shader_assets_load(fmt.tprintf("%s/.mirai/test-shaders/hair_strands", root))
	if !testing.expect(t, problem == "", problem) {return}
	device := shared_device.take_or_skip(t)
	if device == nil {
		gpu.shader_assets_destroy(&loaded)
		return
	}
	renderer := new(gpu.Renderer); defer free(renderer)
	settings := gpu.DEFAULT_SETTINGS
	settings.taa, settings.gi_enabled = false, false
	if !testing.expect(t, gpu.renderer_init(renderer, {device = device, width = 64, height = 48, settings = settings, shaders = &loaded}), renderer.error) {return}
	defer gpu.renderer_destroy(renderer)

	assets: host.Assets
	folder := base.test_folder(t, "hair-scalp-wind")
	if folder == "" || !testing.expect(t, host.assets_init(&assets, {root = folder, renderer = renderer})) {return}
	defer host.assets_destroy(&assets)
	app := host.App{allocator = context.allocator, renderer = renderer, assets = &assets, device = device}
	defer delete(app.extras.instances)
	gpu.scene_world(renderer, 1)

	w: Hair_Test_World
	if !test_world_init(t, &w) {return}
	defer test_world_destroy(&w)
	state: Hair_Strands_Gpu
	poses: erender.Posed_Meshes
	id := core.World_Id{index = 1}
	defer erender.posed_free(&poses)
	defer hair_strands_release(&state, renderer, &assets, id)

	scalp_id, scalp_ok := build_scalp_patch_mesh(&assets)
	if !testing.expect(t, scalp_ok) {return}
	scalp_entry := host.assets_mesh(&assets, scalp_id)
	scalp_mesh := scalp_entry.handle

	e := core.create(&w.entities)
	core.add(&w.meshes, e, erender.Mesh_Renderer{mesh = scalp_id, shadows = true})
	core.add(&w.worlds, e, core.World_Transform{transform = mm.TRANSFORM_IDENTITY, previous = mm.TRANSFORM_IDENTITY})
	cfg := HAIR_STRANDS_DEFAULT
	cfg.render_per_guide = 8
	cfg.points_per_strand = 6
	cfg.strand_length = 0.50
	cfg.root_width = 0.008
	cfg.tip_width = 0.002
	cfg.min_pixel_width = 0.75
	cfg.rest_stiffness = 0.05 // supple so gravity + wind clearly drape/sway tips
	cfg.wind_drag = 3.0
	core.add(&w.strands, e, cfg)

	GUIDES :: 2
	POINTS :: 6
	STRANDS :: GUIDES * 8
	base_root := [3]f32{-0.12, 1.0, -0.10}
	guides: [GUIDES][POINTS][3]f32
	for k in 0 ..< POINTS {
		guides[0][k] = base_root + {0, f32(k) * 0.10, 0}
		guides[1][k] = base_root + {0.38, f32(k) * 0.13, f32(k) * -0.035}
	}
	testing.expect(t, hair_strands_set_guides(&state, e, mem.slice_data_cast([][3]f32, guides[:]), POINTS))

	// Wind blowing along +X (rotate entity forward -Z by -90 deg around Y -> +X).
	wind_e := core.create(&w.entities)
	core.add(&w.worlds, wind_e, core.World_Transform{
		transform = {rotation = mm.quat_axis_angle({0, 1, 0}, -math.PI * 0.5), scale = {1, 1, 1}},
		previous  = mm.TRANSFORM_IDENTITY,
	})
	core.add(&w.winds, wind_e, volume.Wind{speed = 12.0, gusts = 0, zone = volume.ZONE_DEFAULT})
	test_world_settle(&w)

	// Skin the scalp mesh to Joint 0.
	infs := make([]erender.Skin_Influence, scalp_entry.vertex_count, context.temp_allocator)
	for &inf in infs {inf.joints[0] = 0; inf.weights[0] = 255}
	scalp_pose, skin_ok := erender.posed_acquire_skin(&poses, renderer, e, scalp_mesh, infs, 1)
	if !testing.expect(t, skin_ok && scalp_pose != 0) {return}
	defer erender.posed_release_skin(&poses, renderer, e, scalp_pose)

	camera := gpu.Camera{position = {0, 2, 4}, forward = linalg.normalize([3]f32{0, -0.3, -1}), up = {0, 1, 0}, fov_y = 60, near = 0.05, far = 100, exposure = gpu.UNIT_EXPOSURE}
	view := core.View{
		position = camera.position, rotation = mm.quat_look(camera.forward, camera.up),
		fov = math.PI / 3, size = {64, 48},
	}
	sim_time := core.Time{playing = true, dt = 1.0 / 60.0}
	sim_frame := core.Frame_Time{dt = 1.0 / 60.0}
	problems := new(core.Problems, context.temp_allocator)

	// Move Joint 0 smoothly to (+0.75 X, +0.40 Y, -0.25 Z) across 24 frames!
	final_shift := [3]f32{0.75, 0.40, -0.25}
	for step in 0 ..< 24 {
		sim_time.seconds = f64(step) / 60.0
		frac := f32(step) / 23.0
		j0 := gpu.Mat4(1)
		j0[0, 3] = final_shift.x * frac
		j0[1, 3] = final_shift.y * frac
		j0[2, 3] = final_shift.z * frac
		testing.expect(t, erender.skin_update(renderer, scalp_pose, {j0}, step == 0))

		clear(&app.extras.instances)
		hair_strands_render(
			&state, core.read(&w.strands), core.read(&w.colliders), core.read(&w.meshes),
			core.read(&w.worlds), core.read(&w.parents), core.read(&w.hidden),
			core.read(&w.winds), core.read(&w.gravities), core.read(&w.volumes),
			core.read(&w.sections), core.read(&w.splines),
			&app, &app.extras, sim_time, sim_frame, id, &poses, problems, view,
		)
		if step == 0 {
			host.assets_commit(&assets)
			rpose := hair_strands_ribbon_pose(&state, e)
			rmesh := hair_strands_ribbon_mesh(&state, e)
			if !testing.expect(t, rpose != 0 && rmesh != 0 && len(app.extras.instances) == 1) {return}
			testing.expect(t, gpu.scene_update(renderer, 0, {
				{object_id = u64(e), mesh = scalp_mesh, pose = scalp_pose, transform = gpu.Mat4(1), tint = {1, 1, 1}},
				app.extras.instances[0],
			}, true), renderer.error)
		}
		if !testing.expect(t, gpu.renderer_frame(renderer, {camera = camera}), renderer.error) {return}
	}
	rhi.device_wait_idle(device)
	testing.expect_value(t, problems.count, 0)

	rpose := hair_strands_ribbon_pose(&state, e)
	slot := renderer.scene.poses[base.handle_index(base.Handle(rpose))]
	actual := make([]gpu.Gpu_Posed_Vertex, slot.vertices_posed, context.temp_allocator)
	if !testing.expect(t, rhi.buffer_read_slice(device, renderer.scene.vertex_buffer, u64(slot.posed_word) * 4, actual)) {return}

	s := &state.slots[0]
	if !testing.expect(t, len(s.groom.roots) == GUIDES && len(s.render_strands) == STRANDS) {return}
	vertices: [STRANDS][POINTS][2]gpu.Gpu_Posed_Vertex
	seen: [STRANDS][POINTS][2]bool
	for v, i in actual {
		testing.expect(t, is_finite_vec3(v.position), "ribbon vertex position is finite")
		n := mm.normal_unpack(v.normal)
		tg, _ := mm.tangent_unpack(v.tangent)
		testing.expect(t, is_finite_vec3(n) && abs(linalg.length(n) - 1.0) < 1e-2)
		testing.expect(t, is_finite_vec3(tg) && abs(linalg.length(tg) - 1.0) < 1e-2)
		code := s.ribbon_vmap[i]
		strand, k, side := code >> 16, (code >> 1) & 0x7FFF, code & 1
		vertices[strand][k][side] = v
		seen[strand][k][side] = true
	}
	centers: [STRANDS][POINTS][3]f32
	for ribbon, strand in vertices {
		for pair, k in ribbon {
			testing.expect(t, seen[strand][k][0] && seen[strand][k][1])
			p := (pair[0].position + pair[1].position) * 0.5
			centers[strand][k] = p
			width := pair[1].position - pair[0].position
			to_eye := camera.position - p
			depth := -linalg.dot(to_eye, camera.forward)
			pixel_scale := 2 * math.tan(view.fov / 2) / view.size.y
			expected := 2 * cfg.min_pixel_width * depth * pixel_scale
			testing.expectf(t, abs(linalg.length(width) - expected) < 1e-4,
				"ribbon width %f, expected %f", linalg.length(width), expected)
			testing.expect(t, abs(linalg.dot(to_eye, width)) < 1e-4)
		}
	}

	root_center, tip_center := centers[0][0], centers[0][POINTS - 1]
	testing.expect(t, linalg.length(root_center - base_root - final_shift) < 1e-3)
	testing.expectf(t, tip_center.x > root_center.x + 0.15, "wind drape: %v", tip_center - root_center)
	testing.expectf(t, tip_center.y < root_center.y + 0.45, "gravity drape: %v", tip_center - root_center)

	positions := make([dynamic][3]f32, context.temp_allocator)
	indices := make([dynamic]u32, context.temp_allocator)
	primitives := make([dynamic]u32, context.temp_allocator)
	if !testing.expect(t, erender.mesh_level0_primitives(renderer, scalp_mesh, &positions, nil, &indices, &primitives)) {return}
	triangles: [GUIDES][3][3]f32
	for guide, strand in s.groom.roots {
		for primitive, t_idx in primitives {
			if primitive == guide.primitive {
				for j in 0 ..< 3 {triangles[strand][j] = positions[indices[t_idx * 3 + j]]}
				break
			}
		}
	}
	testing.expect(t, s.groom.roots[0].primitive != s.groom.roots[1].primitive)
	for binding, strand in s.render_strands {
		if binding.weight0 == 1 {continue}
		primary, secondary := triangles[binding.guide0], triangles[binding.guide1]
		a, b, c := primary[0], primary[1], primary[2]
		anchor := a + (b-a) * binding.bary_u + (c-a) * binding.bary_v + final_shift
		testing.expect(t, linalg.length(centers[strand][0] - anchor) < 1e-3)
		k := POINTS - 1
		d0 := centers[binding.guide0 * 8][k] - guides[binding.guide0][k] - final_shift
		d1 := centers[binding.guide1 * 8][k] - guides[binding.guide1][k] - final_shift
		t0, b0, n0 := hair_triangle_frame(a, b, c)
		t1, b1, n1 := hair_triangle_frame(secondary[0], secondary[1], secondary[2])
		d1_in_primary := t0 * linalg.dot(d1, t1) + b0 * linalg.dot(d1, b1) + n0 * linalg.dot(d1, n1)
		rest := anchor + guides[binding.guide0][k] - guides[binding.guide0][0]
		expected := rest + linalg.lerp(d1_in_primary, d0, binding.weight0) + n0 * binding.rest_local_offset.z
		testing.expectf(t, linalg.length(centers[strand][k] - expected) < 1e-3,
			"strand %d tip: %v, expected %v", strand, centers[strand][k], expected)
	}

	program := erender.program_find(&assets, HAIR_SURFACE_PROGRAM, .Surface)
	material := host.assets_material_values(&assets, u32(app.extras.instances[0].material))
	if !testing.expect(t, program != nil && material.program_id == program.id && material.two_sided) {return}
	texels := make([][4]f16, renderer.targets.width * renderer.targets.height, context.temp_allocator)
	if !testing.expect(t, rhi.texture_read(device, renderer.targets.normal, mem.slice_data_cast([]u8, texels))) {return}
	layers := transmute(u32)(asset.Material_Layers{.Coat, .Anisotropy, .Diffuse_Transmission})
	shaded := 0
	for texel in texels {
		_, _, present := gpu.gbuffer_normal_decode([4]f32{f32(texel.x), f32(texel.y), f32(texel.z), f32(texel.w)})
		if present & layers == layers {shaded += 1}
	}
	testing.expectf(t, shaded > 0, "Hair Fiber must write pixels with both lobes and transmission")
	testing.expectf(t, rhi.device_validation_errors(device) == 0, "validation: %s", rhi.device_validation_message(device))
}

// Proving test 2: hair strands collide cleanly with a bone-attached capsule
// transformed directly on GPU from skin_bones_buffer.
@(test)
gpu_hair_strands_collide_with_bone_capsule :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	root, _ := filepath.clean(ROOT, context.temp_allocator)
	loaded, problem := gpu.shader_assets_load(fmt.tprintf("%s/.mirai/test-shaders/hair_strands", root))
	if !testing.expect(t, problem == "", problem) {return}
	device := shared_device.take_or_skip(t)
	if device == nil {
		gpu.shader_assets_destroy(&loaded)
		return
	}
	renderer := new(gpu.Renderer); defer free(renderer)
	settings := gpu.DEFAULT_SETTINGS
	settings.taa, settings.gi_enabled = false, false
	if !testing.expect(t, gpu.renderer_init(renderer, {device = device, width = 64, height = 48, settings = settings, shaders = &loaded}), renderer.error) {return}
	defer gpu.renderer_destroy(renderer)

	assets: host.Assets
	folder := base.test_folder(t, "hair-bone-capsule")
	if folder == "" || !testing.expect(t, host.assets_init(&assets, {root = folder, renderer = renderer})) {return}
	defer host.assets_destroy(&assets)
	app := host.App{allocator = context.allocator, renderer = renderer, assets = &assets, device = device}
	defer delete(app.extras.instances)
	gpu.scene_world(renderer, 1)

	w: Hair_Test_World
	if !test_world_init(t, &w) {return}
	defer test_world_destroy(&w)
	state: Hair_Strands_Gpu
	poses: erender.Posed_Meshes
	id := core.World_Id{index = 1}
	defer erender.posed_free(&poses)
	defer hair_strands_release(&state, renderer, &assets, id)

	scalp_id, scalp_ok := build_scalp_patch_mesh(&assets)
	if !testing.expect(t, scalp_ok) {return}
	scalp_entry := host.assets_mesh(&assets, scalp_id)
	scalp_mesh := scalp_entry.handle

	e := core.create(&w.entities)
	core.add(&w.meshes, e, erender.Mesh_Renderer{mesh = scalp_id, shadows = true})
	core.add(&w.worlds, e, core.World_Transform{transform = mm.TRANSFORM_IDENTITY, previous = mm.TRANSFORM_IDENTITY})
	cfg := HAIR_STRANDS_DEFAULT
	cfg.points_per_strand = 6
	cfg.rest_stiffness = 0.0
	cfg.collision_margin = 0.01
	core.add(&w.strands, e, cfg)

	// Hanging strand starting at (0, 1.0, 0) going straight down -Y to y = 0.25!
	guides: [6][3]f32
	for k in 0 ..< 6 {guides[k] = {0, 1.0 - f32(k) * 0.15, 0}}
	testing.expect(t, hair_strands_set_guides(&state, e, guides[:], 6))

	// Horizontal capsule on Joint 1 (radius 0.20m) positioned at y = 0.55 directly in front of the strand.
	cols := Hair_Colliders{count = 1}
	cols.items[0] = Hair_Collider{
		point_a = {-0.3, 0.55, 0},
		point_b = {0.3, 0.55, 0},
		radius  = 0.20,
		bone    = 1,
		kind    = .Capsule,
	}
	core.add(&w.colliders, e, cols)
	test_world_settle(&w)

	infs := make([]erender.Skin_Influence, scalp_entry.vertex_count, context.temp_allocator)
	for &inf in infs {inf.joints[0] = 0; inf.weights[0] = 255}
	scalp_pose, skin_ok := erender.posed_acquire_skin(&poses, renderer, e, scalp_mesh, infs, 2)
	if !testing.expect(t, skin_ok && scalp_pose != 0) {return}
	defer erender.posed_release_skin(&poses, renderer, e, scalp_pose)

	camera := gpu.Camera{position = {0, 1, 3}, forward = {0, 0, -1}, up = {0, 1, 0}, fov_y = 60, near = 0.05, far = 100, exposure = gpu.UNIT_EXPOSURE}
	sim_time := core.Time{playing = true, dt = 1.0 / 60.0}
	sim_frame := core.Frame_Time{dt = 1.0 / 60.0}
	problems := new(core.Problems, context.temp_allocator)

	for step in 0 ..< 16 {
		sim_time.seconds = f64(step) / 60.0
		frac := f32(step) / 15.0
		j0 := gpu.Mat4(1)
		j1 := gpu.Mat4(1)
		// Sweep Joint 1's capsule from z = -0.35 to z = +0.10, pushing strand forward along +Z!
		j1[2, 3] = -0.35 + 0.45 * frac
		palette := [2]gpu.Mat4{j0, j1}
		testing.expect(t, erender.skin_update(renderer, scalp_pose, palette[:], step == 0))

		clear(&app.extras.instances)
		hair_strands_render(
			&state, core.read(&w.strands), core.read(&w.colliders), core.read(&w.meshes),
			core.read(&w.worlds), core.read(&w.parents), core.read(&w.hidden),
			core.read(&w.winds), core.read(&w.gravities), core.read(&w.volumes),
			core.read(&w.sections), core.read(&w.splines),
			&app, &app.extras, sim_time, sim_frame, id, &poses, problems, {},
		)
		if step == 0 {
			host.assets_commit(&assets)
			testing.expect(t, gpu.scene_update(renderer, 0, {
				{object_id = u64(e), mesh = scalp_mesh, pose = scalp_pose, transform = gpu.Mat4(1), tint = {1, 1, 1}},
				app.extras.instances[0],
			}, true), renderer.error)
		}
		if !testing.expect(t, gpu.renderer_frame(renderer, {camera = camera}), renderer.error) {return}
	}
	rhi.device_wait_idle(device)
	testing.expect_value(t, problems.count, 0)

	rpose := hair_strands_ribbon_pose(&state, e)
	slot := renderer.scene.poses[base.handle_index(base.Handle(rpose))]
	actual := make([]gpu.Gpu_Posed_Vertex, slot.vertices_posed, context.temp_allocator)
	if !testing.expect(t, rhi.buffer_read_slice(device, renderer.scene.vertex_buffer, u64(slot.posed_word) * 4, actual)) {return}

	// Verify middle/lower strand points were pushed along +Z outside the capsule (center z = +0.10, R = 0.21m).
	vmap := state.slots[0].ribbon_vmap
	pt_centers: [6][3]f32
	pt_counts: [6]int
	for v, i in actual {
		testing.expect(t, is_finite_vec3(v.position), "finite ribbon position")
		k := (vmap[i] >> 1) & 0x7FFF
		pt_centers[k] += v.position
		pt_counts[k] += 1
	}
	max_z := f32(-1e9)
	cap_a := [3]f32{-0.3, 0.55, 0.10}
	cap_b := [3]f32{0.3, 0.55, 0.10}
	cap_r := f32(0.20 + cfg.collision_margin)
	min_dist := f32(1e9)
	for k in 1 ..< 6 {
		p := pt_centers[k] / f32(pt_counts[k])
		max_z = max(max_z, p.z)
		ab := cap_b - cap_a
		u := clamp(linalg.dot(p - cap_a, ab) / linalg.dot(ab, ab), 0, 1)
		closest := cap_a + ab * u
		min_dist = min(min_dist, linalg.length(p - closest))
	}
	testing.expectf(t, max_z > 0.25, "bone-attached capsule must push strand forward along +Z (max_z=%.4f)", max_z)
	testing.expectf(t, min_dist >= cap_r - 0.02, "strand points stay outside bone capsule (min_dist=%.4f vs r=%.4f)", min_dist, cap_r)
	testing.expectf(t, rhi.device_validation_errors(device) == 0, "validation: %s", rhi.device_validation_message(device))
}
