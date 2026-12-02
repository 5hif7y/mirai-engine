package hair_strands

import "core:fmt"
import "core:math"
import "core:math/linalg"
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
gpu_hair_roots_track_skinned_scalp_and_drape_with_wind :: proc(t: ^testing.T) {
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
	cfg.strand_count = 4
	cfg.points_per_strand = 6
	cfg.strand_length = 0.50
	cfg.root_width = 0.008
	cfg.tip_width = 0.002
	cfg.rest_stiffness = 0.05 // supple so gravity + wind clearly drape/sway tips
	cfg.wind_drag = 3.0
	core.add(&w.strands, e, cfg)

	// Explicit guide strand anchored right at the scalp center (0, 1.0, 0), initially sticking straight up +Y.
	guides: [6][3]f32
	for k in 0 ..< 6 {guides[k] = {0, 1.0 + f32(k) * 0.10, 0}}
	testing.expect(t, hair_strands_set_guides(&state, e, guides[:], 6))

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
			&app, &app.extras, sim_time, sim_frame, id, &poses, problems,
		)
		if step == 0 {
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

	vmap := state.slots[0].ribbon_vmap
	expected_root := [3]f32{0, 1.0, 0} + final_shift
	root_center := [3]f32{}
	root_hits := 0
	tip_center := [3]f32{}
	tip_hits := 0

	for v, i in actual {
		testing.expect(t, is_finite_vec3(v.position), "ribbon vertex position is finite")
		n := mm.normal_unpack(v.normal)
		tg, sg := mm.tangent_unpack(v.tangent)
		testing.expect(t, is_finite_vec3(n) && abs(linalg.length(n) - 1.0) < 1e-2, "valid unit normal")
		testing.expect(t, is_finite_vec3(tg) && abs(linalg.length(tg) - 1.0) < 1e-2 && (sg == 1 || sg == -1), "valid unit tangent")

		pt_idx := (vmap[i] >> 1) & 0x7FFF
		if pt_idx == 0 {
			root_center += v.position
			root_hits += 1
		} else if pt_idx == 5 {
			tip_center += v.position
			tip_hits += 1
		}
	}
	testing.expect(t, root_hits == 2 && tip_hits == 2)
	root_center /= f32(root_hits)
	tip_center /= f32(tip_hits)

	// Root center must track the live skinned scalp center (0, 1.0, 0) + final_shift accurately!
	root_err := linalg.length(root_center - expected_root)
	testing.expectf(t, root_err < 1e-3, "hair root failed to track skinned scalp: got %v expected %v (err=%.5f)", root_center, expected_root, root_err)
	// Tip must sway positively along +X (wind) and drop below its upright +0.50m height (gravity)!
	testing.expectf(t, tip_center.x > root_center.x + 0.15, "hair tip should blow along +X wind: tip=%v root=%v", tip_center, root_center)
	testing.expectf(t, tip_center.y < root_center.y + 0.45, "hair tip should drape under gravity: tip=%v root=%v", tip_center, root_center)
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
			&app, &app.extras, sim_time, sim_frame, id, &poses, problems,
		)
		if step == 0 {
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
