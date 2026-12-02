package cloth

import "core:fmt"
import "core:math/linalg"
import "core:mem"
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
Cloth_Test_World :: struct {
	using world: Test_World,
	cloths:      core.Table(Cloth),
	colliders:   core.Table(Cloth_Colliders),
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
build_cloth_sheet_mesh :: proc(a: ^host.Assets, cells: int, horizontal: bool, y_offset: f32 = 0) -> (id: base.Asset_Id, ok: bool) {
	side := cells + 1
	positions := make([][3]f32, side * side, context.temp_allocator)
	normals := make([][3]f32, side * side, context.temp_allocator)
	uvs := make([][2]f32, side * side, context.temp_allocator)
	indices := make([]u32, cells * cells * 6, context.temp_allocator)
	for r in 0 ..< side {
		for c in 0 ..< side {
			idx := r * side + c
			u := f32(c) / f32(cells)
			v := f32(r) / f32(cells)
			if horizontal {
				// Horizontal flag in XZ plane at y = 1.0 + y_offset, pinned along x = -0.5.
				positions[idx] = {u - 0.5, 1.0 + y_offset, v - 0.5}
				normals[idx] = {0, 1, 0}
			} else {
				// Hanging curtain in XY plane at z = 0, pinned along top y = 1.0 + y_offset.
				positions[idx] = {u - 0.5, 1.0 + y_offset - v, 0}
				normals[idx] = {0, 0, 1}
			}
			uvs[idx] = {u, v}
		}
	}
	for r in 0 ..< cells {
		for c in 0 ..< cells {
			i := u32(r * side + c)
			q := [6]u32{i, i + u32(side), i + 1, i + 1, i + u32(side), i + u32(side) + 1}
			copy(indices[(r * cells + c) * 6:][:6], q[:])
		}
	}
	return host.assets_mesh_generate(a, geom.Mesh{
		positions = positions,
		normals   = normals,
		uvs       = uvs,
		indices   = indices,
	}, options = {no_lods = true, label = "cloth sheet"})
}

// Proving test 1: pinned vertices stay locked, cloth drapes under gravity,
// responds to Wind volume, and outputs valid recomputed normals & tangents.
@(test)
gpu_cloth_drapes_under_gravity_responds_to_wind_and_recomputes_tangents :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	root, _ := filepath.clean(ROOT, context.temp_allocator)
	loaded, problem := gpu.shader_assets_load(fmt.tprintf("%s/.mirai/test-shaders/cloth", root))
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
	folder := base.test_folder(t, "cloth-gravity-wind")
	if folder == "" || !testing.expect(t, host.assets_init(&assets, {root = folder, renderer = renderer})) {return}
	defer host.assets_destroy(&assets)
	app := host.App{allocator = context.allocator, renderer = renderer, assets = &assets, device = device}
	gpu.scene_world(renderer, 1)

	w: Cloth_Test_World
	if !test_world_init(t, &w) {return}
	defer test_world_destroy(&w)
	state: Cloth_Gpu
	poses: erender.Posed_Meshes
	id := core.World_Id{index = 1}
	defer erender.posed_free(&poses)
	defer cloth_release(&state, renderer, &poses, id)

	// Horizontal sheet pinned along X = -0.5 (pin_axis = {-1, 0, 0}) so it drapes down under gravity!
	sheet_id, sheet_ok := build_cloth_sheet_mesh(&assets, 6, true)
	if !testing.expect(t, sheet_ok) {return}
	e := core.create(&w.entities)
	core.add(&w.meshes, e, erender.Mesh_Renderer{mesh = sheet_id, shadows = true})
	core.add(&w.worlds, e, core.World_Transform{transform = mm.TRANSFORM_IDENTITY, previous = mm.TRANSFORM_IDENTITY})
	cfg := CLOTH_DEFAULT
	cfg.pin_axis = {-1, 0, 0}
	cfg.pin_band = 0.05
	cfg.wind_drag = 2.0
	core.add(&w.cloths, e, cfg)

	// Add a Wind volume blowing along +Z (Wind blows along entity forward -Z, so rotate 180 deg around Y).
	wind_e := core.create(&w.entities)
	core.add(&w.worlds, wind_e, core.World_Transform{
		transform = {rotation = mm.quat_axis_angle({0, 1, 0}, 3.14159265), scale = {1, 1, 1}},
		previous  = mm.TRANSFORM_IDENTITY,
	})
	core.add(&w.winds, wind_e, volume.Wind{speed = 10.0, gusts = 0, zone = volume.ZONE_DEFAULT})
	test_world_settle(&w)

	camera := gpu.Camera{position = {0, 2, 4}, forward = linalg.normalize([3]f32{0, -0.3, -1}), up = {0, 1, 0}, fov_y = 60, near = 0.05, far = 100, exposure = gpu.UNIT_EXPOSURE}
	sim_time := core.Time{playing = true, dt = 1.0 / 60.0}
	sim_frame := core.Frame_Time{dt = 1.0 / 60.0}
	problems := new(core.Problems, context.temp_allocator)
	source := host.assets_mesh(&assets, sheet_id).handle

	for step in 0 ..< 24 {
		sim_time.seconds = f64(step) / 60.0
		cloth_render(
			&state, core.read(&w.cloths), core.read(&w.colliders), core.read(&w.meshes),
			core.read(&w.worlds), core.read(&w.parents), core.read(&w.hidden),
			core.read(&w.winds), core.read(&w.gravities), core.read(&w.volumes),
			core.read(&w.sections), core.read(&w.splines),
			{}, {}, &app, sim_time, sim_frame, id, &poses, problems,
		)
		if step == 0 {
			if !testing.expect(t, state.slots[0].valid && state.slots[0].pose != 0) {return}
			testing.expect(t, erender.pose_recompute_tangents(renderer, state.slots[0].pose), "cloth opts into GPU recompute tangents")
			testing.expect(t, gpu.scene_update(renderer, 0, {{object_id = u64(e), mesh = source, pose = state.slots[0].pose, transform = gpu.Mat4(1), tint = {1, 1, 1}}}, true), renderer.error)
		}
		if !testing.expect(t, gpu.renderer_frame(renderer, {camera = camera}), renderer.error) {return}
	}
	rhi.device_wait_idle(device)
	testing.expect_value(t, problems.count, 0)

	pose := state.slots[0].pose
	slot := renderer.scene.poses[base.handle_index(base.Handle(pose))]
	actual := make([]gpu.Gpu_Posed_Vertex, slot.vertices_posed, context.temp_allocator)
	if !testing.expect(t, rhi.buffer_read_slice(device, renderer.scene.vertex_buffer, u64(slot.posed_word) * 4, actual)) {return}

	rest_pos := make([dynamic][3]f32, context.temp_allocator)
	rest_idx := make([dynamic]u32, context.temp_allocator)
	testing.expect(t, erender.pose_topology(renderer, pose, &rest_pos, nil, &rest_idx))

	max_pin_err := f32(0)
	max_drop_y := f32(0)
	max_wind_z := f32(-1e9)
	tilted_normals := 0
	for v, i in actual {
		rp := rest_pos[i]
		if rp.x <= -0.49 {
			// Pinned edge must stay locked to rest pose.
			max_pin_err = max(max_pin_err, linalg.length(v.position - rp))
		} else if rp.x >= 0.49 {
			// Free trailing edge must drape downward (-Y) AND blow along +Z (wind).
			max_drop_y = max(max_drop_y, rp.y - v.position.y)
			max_wind_z = max(max_wind_z, v.position.z - rp.z)
		}
		n := mm.normal_unpack(v.normal)
		tg, sg := mm.tangent_unpack(v.tangent)
		testing.expect(t, abs(linalg.length(n) - 1.0) < 1e-2 && abs(linalg.length(tg) - 1.0) < 1e-2, "unit normal & tangent")
		testing.expect(t, abs(linalg.dot(n, tg)) < 1e-2 && (sg == 1 || sg == -1), "orthonormal tangent frame")
		if n.y < 0.95 {tilted_normals += 1}
	}
	testing.expectf(t, max_pin_err < 1e-4, "pinned vertices drifted %.6f m", max_pin_err)
	testing.expectf(t, max_drop_y > 0.15, "cloth should drape under gravity (drop_y=%.4f m)", max_drop_y)
	testing.expectf(t, max_wind_z > 0.08, "cloth should sway under +Z wind (wind_z=%.4f m)", max_wind_z)
	testing.expectf(t, tilted_normals > 0, "recomputed normals should reflect draped curvature (tilted=%d)", tilted_normals)
	testing.expectf(t, rhi.device_validation_errors(device) == 0, "validation: %s", rhi.device_validation_message(device))
}

// Proving test 2: cloth composes on the SAME Pose_Handle as a skinned rig,
// pinned vertices track moving skin bones, and free particles collide with a
// bone-attached capsule transformed directly on GPU from skin_bones_buffer.
@(test)
gpu_cloth_composes_with_skin_and_collides_with_bone_capsule :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	root, _ := filepath.clean(ROOT, context.temp_allocator)
	loaded, problem := gpu.shader_assets_load(fmt.tprintf("%s/.mirai/test-shaders/cloth", root))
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
	folder := base.test_folder(t, "cloth-skin-collider")
	if folder == "" || !testing.expect(t, host.assets_init(&assets, {root = folder, renderer = renderer})) {return}
	defer host.assets_destroy(&assets)
	app := host.App{allocator = context.allocator, renderer = renderer, assets = &assets, device = device}
	gpu.scene_world(renderer, 1)

	w: Cloth_Test_World
	if !test_world_init(t, &w) {return}
	defer test_world_destroy(&w)
	state: Cloth_Gpu
	poses: erender.Posed_Meshes
	id := core.World_Id{index = 1}
	defer erender.posed_free(&poses)
	defer cloth_release(&state, renderer, &poses, id)

	// Hanging curtain in XY plane at z = 0, top row y = 1.0 pinned.
	sheet_id, sheet_ok := build_cloth_sheet_mesh(&assets, 6, false)
	if !testing.expect(t, sheet_ok) {return}
	mesh_entry := host.assets_mesh(&assets, sheet_id)
	source := mesh_entry.handle

	e := core.create(&w.entities)
	core.add(&w.meshes, e, erender.Mesh_Renderer{mesh = sheet_id, shadows = true})
	core.add(&w.worlds, e, core.World_Transform{transform = mm.TRANSFORM_IDENTITY, previous = mm.TRANSFORM_IDENTITY})
	cfg := CLOTH_DEFAULT
	cfg.pin_axis = {0, 1, 0}
	cfg.pin_band = 0.05
	cfg.tether_scale = 1.15
	cfg.collision_margin = 0.01
	core.add(&w.cloths, e, cfg)

	// Attach a bone-driven horizontal capsule on Joint 1 (centered at bone origin, radius 0.25m).
	cols := Cloth_Colliders{count = 1}
	cols.items[0] = Cloth_Collider{
		point_a  = {-0.4, 0.45, 0},
		point_b  = {0.4, 0.45, 0},
		radius   = 0.25,
		bone     = 1,
		kind     = .Capsule,
		friction = 0.1,
	}
	core.add(&w.colliders, e, cols)
	test_world_settle(&w)

	// Skin all cloth vertices to Joint 0; Joint 1 carries the capsule collider.
	infs := make([]erender.Skin_Influence, mesh_entry.vertex_count, context.temp_allocator)
	for &inf in infs {inf.joints[0] = 0; inf.weights[0] = 255}
	skin_pose, skin_ok := erender.posed_acquire_skin(&poses, renderer, e, source, infs, 2)
	if !testing.expect(t, skin_ok && skin_pose != 0) {return}
	defer erender.posed_release_skin(&poses, renderer, e, skin_pose)

	camera := gpu.Camera{position = {0, 0.5, 3}, forward = {0, 0, -1}, up = {0, 1, 0}, fov_y = 60, near = 0.05, far = 100, exposure = gpu.UNIT_EXPOSURE}
	sim_time := core.Time{playing = true, dt = 1.0 / 60.0}
	sim_frame := core.Frame_Time{dt = 1.0 / 60.0}
	problems := new(core.Problems, context.temp_allocator)
	mesh_count_before := len(renderer.scene.meshes)

	for step in 0 ..< 16 {
		sim_time.seconds = f64(step) / 60.0
		// Joint 0 shifts pinned cloth +0.3m along +X; Joint 1 pushes the capsule from z=-0.35 to z=+0.15!
		t_frac := f32(step) / 15.0
		j0 := gpu.Mat4(1)
		j0[0, 3] = 0.3 * t_frac
		j1 := gpu.Mat4(1)
		j1[0, 3] = 0.3 * t_frac
		j1[2, 3] = -0.35 + 0.50 * t_frac // ends at z = +0.15, pushing cloth out to z >= 0.15 + 0.25 + 0.01 = 0.41!
		palette := [2]gpu.Mat4{j0, j1}
		testing.expect(t, erender.skin_update(renderer, skin_pose, palette[:], step == 0))

		cloth_render(
			&state, core.read(&w.cloths), core.read(&w.colliders), core.read(&w.meshes),
			core.read(&w.worlds), core.read(&w.parents), core.read(&w.hidden),
			core.read(&w.winds), core.read(&w.gravities), core.read(&w.volumes),
			core.read(&w.sections), core.read(&w.splines),
			{}, {}, &app, sim_time, sim_frame, id, &poses, problems,
		)
		if step == 0 {
			if !testing.expect(t, state.slots[0].valid && state.slots[0].pose == skin_pose, "cloth and skin share ONE Pose_Handle") {return}
			testing.expect_value(t, len(renderer.scene.meshes), mesh_count_before)
			testing.expect(t, gpu.scene_update(renderer, 0, {{object_id = u64(e), mesh = source, pose = skin_pose, transform = gpu.Mat4(1), tint = {1, 1, 1}}}, true), renderer.error)
		}
		if !testing.expect(t, gpu.renderer_frame(renderer, {camera = camera}), renderer.error) {return}
	}
	rhi.device_wait_idle(device)
	testing.expect_value(t, problems.count, 0)

	slot := renderer.scene.poses[base.handle_index(base.Handle(skin_pose))]
	actual := make([]gpu.Gpu_Posed_Vertex, slot.vertices_posed, context.temp_allocator)
	if !testing.expect(t, rhi.buffer_read_slice(device, renderer.scene.vertex_buffer, u64(slot.posed_word) * 4, actual)) {return}

	rest_pos := make([dynamic][3]f32, context.temp_allocator)
	rest_idx := make([dynamic]u32, context.temp_allocator)
	testing.expect(t, erender.pose_topology(renderer, skin_pose, &rest_pos, nil, &rest_idx))

	// Final bone-attached capsule segment in object space: A = (-0.1, 0.45, 0.15), B = (0.7, 0.45, 0.15), R = 0.26m.
	cap_a := [3]f32{-0.1, 0.45, 0.15}
	cap_b := [3]f32{0.7, 0.45, 0.15}
	cap_r := f32(0.25 + cfg.collision_margin)
	max_pin_err := f32(0)
	max_pushed_z := f32(-1e9)
	min_cap_dist := f32(1e9)

	for v, i in actual {
		rp := rest_pos[i]
		if rp.y >= 0.99 {
			expected := rp + [3]f32{0.3, 0, 0}
			max_pin_err = max(max_pin_err, linalg.length(v.position - expected))
		} else {
			max_pushed_z = max(max_pushed_z, v.position.z)
			ab := cap_b - cap_a
			u := clamp(linalg.dot(v.position - cap_a, ab) / linalg.dot(ab, ab), 0, 1)
			closest := cap_a + ab * u
			min_cap_dist = min(min_cap_dist, linalg.length(v.position - closest))
		}
	}
	testing.expectf(t, max_pin_err < 1e-4, "pinned vertices must follow skinned Joint 0 (+0.3 X), err=%.6f", max_pin_err)
	testing.expectf(t, max_pushed_z > 0.35, "bone-attached capsule must push cloth forward along +Z (max_z=%.4f)", max_pushed_z)
	testing.expectf(t, min_cap_dist >= cap_r - 5e-3, "no free cloth particle penetrates bone capsule (min_dist=%.4f vs r=%.4f)", min_cap_dist, cap_r)
	testing.expectf(t, rhi.device_validation_errors(device) == 0, "validation: %s", rhi.device_validation_message(device))
}

// Proving test 3: a coarse proxy mesh draping under gravity smoothly deforms a
// higher-resolution render mesh bound to it via GPU barycentric transfer (with
// non-zero normal offset), valid recomputed normals/tangents, 0 steady-frame
// heap allocations, clean missing-proxy diagnostics, and 0 validation errors.
@(test)
gpu_cloth_proxy_mesh_drapes_dense_render_mesh_and_recomputes_tangents :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	root, _ := filepath.clean(ROOT, context.temp_allocator)
	loaded, problem := gpu.shader_assets_load(fmt.tprintf("%s/.mirai/test-shaders/cloth", root))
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
	folder := base.test_folder(t, "cloth-proxy-transfer")
	if folder == "" || !testing.expect(t, host.assets_init(&assets, {root = folder, renderer = renderer})) {return}
	defer host.assets_destroy(&assets)
	app := host.App{allocator = context.allocator, renderer = renderer, assets = &assets, device = device}
	gpu.scene_world(renderer, 1)

	w: Cloth_Test_World
	if !test_world_init(t, &w) {return}
	defer test_world_destroy(&w)
	state: Cloth_Gpu
	poses: erender.Posed_Meshes
	id := core.World_Id{index = 1}
	defer erender.posed_free(&poses)
	defer cloth_release(&state, renderer, &poses, id)

	// Coarse 3x3 proxy sheet (16 particles) driving a dense 10x10 render mesh (121 vertices) shifted +0.02m along +Y.
	proxy_id, proxy_ok := build_cloth_sheet_mesh(&assets, 3, true, 0.0)
	dense_id, dense_ok := build_cloth_sheet_mesh(&assets, 10, true, 0.02)
	if !testing.expect(t, proxy_ok && dense_ok) {return}

	e := core.create(&w.entities)
	core.add(&w.meshes, e, erender.Mesh_Renderer{mesh = dense_id, shadows = true})
	core.add(&w.worlds, e, core.World_Transform{transform = mm.TRANSFORM_IDENTITY, previous = mm.TRANSFORM_IDENTITY})
	cfg := CLOTH_DEFAULT
	cfg.pin_axis = {-1, 0, 0}
	cfg.pin_band = 0.05
	cfg.proxy = proxy_id
	core.add(&w.cloths, e, cfg)

	// Second entity with an unresolvable proxy ID must report cloth.proxy cleanly without crashing.
	bad_e := core.create(&w.entities)
	core.add(&w.meshes, bad_e, erender.Mesh_Renderer{mesh = dense_id, shadows = true})
	core.add(&w.worlds, bad_e, core.World_Transform{transform = mm.TRANSFORM_IDENTITY, previous = mm.TRANSFORM_IDENTITY})
	bad_cfg := cfg
	bad_cfg.proxy = base.Asset_Id{0xdeadbeef, 1}
	core.add(&w.cloths, bad_e, bad_cfg)
	test_world_settle(&w)

	camera := gpu.Camera{position = {0, 2, 4}, forward = linalg.normalize([3]f32{0, -0.3, -1}), up = {0, 1, 0}, fov_y = 60, near = 0.05, far = 100, exposure = gpu.UNIT_EXPOSURE}
	sim_time := core.Time{playing = true, dt = 1.0 / 60.0}
	sim_frame := core.Frame_Time{dt = 1.0 / 60.0}
	problems := new(core.Problems, context.temp_allocator)
	dense_entry := host.assets_mesh(&assets, dense_id)
	source := dense_entry.handle

	proxy_slot: ^Cloth_Instance
	for step in 0 ..< 24 {
		sim_time.seconds = f64(step) / 60.0
		cloth_render(
			&state, core.read(&w.cloths), core.read(&w.colliders), core.read(&w.meshes),
			core.read(&w.worlds), core.read(&w.parents), core.read(&w.hidden),
			core.read(&w.winds), core.read(&w.gravities), core.read(&w.volumes),
			core.read(&w.sections), core.read(&w.splines),
			{}, {}, &app, sim_time, sim_frame, id, &poses, problems,
		)
		if step == 0 {
			for &s in state.slots {
				if s.valid && s.entity == e {proxy_slot = &s; break}
			}
			if !testing.expectf(t, proxy_slot != nil && !proxy_slot.failed && proxy_slot.has_proxy && proxy_slot.pose != 0, "proxy slot invalid (problems=%d)", problems.count) {return}
			testing.expect_value(t, len(proxy_slot.topology.particles), 16)
			testing.expect_value(t, len(proxy_slot.proxy_binds), int(renderer.scene.meshes[source].vertex_count))
			testing.expect(t, len(proxy_slot.proxy_binds) >= 121, "dense render mesh has at least 121 vertices")
			testing.expect(t, erender.pose_recompute_tangents(renderer, proxy_slot.pose), "proxy cloth opts into GPU recompute tangents")
			testing.expect(t, core.problem_find(problems, bad_e, "cloth.proxy") != nil, "missing proxy asset must report a cloth.proxy diagnostic")
			testing.expect(t, gpu.scene_update(renderer, 0, {{object_id = u64(e), mesh = source, pose = proxy_slot.pose, transform = gpu.Mat4(1), tint = {1, 1, 1}}}, true), renderer.error)
		}
		if !testing.expect(t, gpu.renderer_frame(renderer, {camera = camera}), renderer.error) {return}
	}

	// Verify steady-frame zero heap allocations in cloth_render + cloth_record.
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	{
		context.allocator = mem.tracking_allocator(&tracker)
		for step in 24 ..< 28 {
			sim_time.seconds = f64(step) / 60.0
			cloth_render(
				&state, core.read(&w.cloths), core.read(&w.colliders), core.read(&w.meshes),
				core.read(&w.worlds), core.read(&w.parents), core.read(&w.hidden),
				core.read(&w.winds), core.read(&w.gravities), core.read(&w.volumes),
				core.read(&w.sections), core.read(&w.splines),
				{}, {}, &app, sim_time, sim_frame, id, &poses, problems,
			)
			if !testing.expect(t, gpu.renderer_frame(renderer, {camera = camera}), renderer.error) {return}
		}
	}
	testing.expect_value(t, tracker.total_allocation_count, 0)

	rhi.device_wait_idle(device)
	pose := proxy_slot.pose
	slot := renderer.scene.poses[base.handle_index(base.Handle(pose))]
	actual := make([]gpu.Gpu_Posed_Vertex, slot.vertices_posed, context.temp_allocator)
	if !testing.expect(t, rhi.buffer_read_slice(device, renderer.scene.vertex_buffer, u64(slot.posed_word) * 4, actual)) {return}

	rest_pos := make([dynamic][3]f32, context.temp_allocator)
	rest_idx := make([dynamic]u32, context.temp_allocator)
	testing.expect(t, erender.pose_topology(renderer, pose, &rest_pos, nil, &rest_idx))

	max_pin_err := f32(0)
	max_drop_y := f32(0)
	tilted_normals := 0
	for v, i in actual {
		rp := rest_pos[i]
		if rp.x <= -0.49 {
			// Pinned edge preserves rest position AND +0.02m normal offset cleanly.
			max_pin_err = max(max_pin_err, linalg.length(v.position - rp))
		} else if rp.x >= 0.49 {
			max_drop_y = max(max_drop_y, rp.y - v.position.y)
		}
		n := mm.normal_unpack(v.normal)
		tg, sg := mm.tangent_unpack(v.tangent)
		testing.expect(t, abs(linalg.length(n) - 1.0) < 1e-2 && abs(linalg.length(tg) - 1.0) < 1e-2, "unit normal & tangent")
		testing.expect(t, abs(linalg.dot(n, tg)) < 1e-2 && (sg == 1 || sg == -1), "orthonormal tangent frame")
		if n.y < 0.95 {tilted_normals += 1}
	}
	testing.expectf(t, max_pin_err < 0.03, "pinned dense edge drifted %.6f m", max_pin_err)
	testing.expectf(t, max_drop_y > 0.15, "dense render mesh should drape smoothly with coarse proxy (drop_y=%.4f m)", max_drop_y)
	testing.expectf(t, tilted_normals > 0, "recomputed normals on dense mesh should reflect draped curvature (tilted=%d)", tilted_normals)
	testing.expectf(t, rhi.device_validation_errors(device) == 0, "validation: %s", rhi.device_validation_message(device))
}

@(private = "file")
build_closed_thin_slab_mesh :: proc(a: ^host.Assets, cells: int, half_thickness: f32) -> (id: base.Asset_Id, ok: bool) {
	side := cells + 1
	n_sheet := side * side
	positions := make([][3]f32, n_sheet * 2, context.temp_allocator)
	normals := make([][3]f32, n_sheet * 2, context.temp_allocator)
	uvs := make([][2]f32, n_sheet * 2, context.temp_allocator)
	for r in 0 ..< side {
		for c in 0 ..< side {
			idx := r * side + c
			u := f32(c) / f32(cells)
			v := f32(r) / f32(cells)
			// Outer sheet at z = +half_thickness (+Z normal)
			positions[idx] = {u - 0.5, 1.0 - v, half_thickness}
			normals[idx] = {0, 0, 1}
			uvs[idx] = {u, v}
			// Inner lining at z = -half_thickness (-Z normal)
			positions[n_sheet + idx] = {u - 0.5, 1.0 - v, -half_thickness}
			normals[n_sheet + idx] = {0, 0, -1}
			uvs[n_sheet + idx] = {u, v}
		}
	}
	indices := make([dynamic]u32, 0, cells * cells * 12 + cells * 24, context.temp_allocator)
	inner_base := u32(n_sheet)
	for r in 0 ..< cells {
		for c in 0 ..< cells {
			i := u32(r * side + c)
			append(&indices, i, i + u32(side), i + 1, i + 1, i + u32(side), i + u32(side) + 1)
			b := inner_base + i
			append(&indices, b, b + 1, b + u32(side), b + 1, b + u32(side) + 1, b + u32(side))
		}
	}
	stitch := proc(idx: ^[dynamic]u32, o0, o1, i0, i1: u32) {
		append(idx, o0, o1, i0, o1, i1, i0)
	}
	for c in 0 ..< cells {
		o0, o1 := u32(c), u32(c + 1)
		stitch(&indices, o0, o1, inner_base + o0, inner_base + o1)
		bo0, bo1 := u32(cells * side + c), u32(cells * side + c + 1)
		stitch(&indices, bo1, bo0, inner_base + bo1, inner_base + bo0)
	}
	for r in 0 ..< cells {
		o0, o1 := u32(r * side), u32((r + 1) * side)
		stitch(&indices, o1, o0, inner_base + o1, inner_base + o0)
		ro0, ro1 := u32(r * side + cells), u32((r + 1) * side + cells)
		stitch(&indices, ro0, ro1, inner_base + ro0, inner_base + ro1)
	}
	return host.assets_mesh_generate(a, geom.Mesh{
		positions = positions,
		normals   = normals,
		uvs       = uvs,
		indices   = indices[:],
	}, options = {no_lods = true, label = "thin double-sided cloth slab"})
}

// Proving test 4: a closed double-sided thin cape slab with NO explicit Cloth.proxy
// automatically extracts the outer single sheet (~50% fewer particles), drapes under
// gravity + wind against a sphere collider, and preserves strictly positive signed
// thickness on 100% of opposing outer/inner vertex pairs (zero poke-through!), with
// 0 steady-frame heap allocations and 0 Vulkan validation errors.
@(test)
gpu_cloth_auto_thin_shell_prevents_inner_lining_poke_through :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	root, _ := filepath.clean(ROOT, context.temp_allocator)
	loaded, problem := gpu.shader_assets_load(fmt.tprintf("%s/.mirai/test-shaders/cloth", root))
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
	folder := base.test_folder(t, "cloth-thin-shell")
	if folder == "" || !testing.expect(t, host.assets_init(&assets, {root = folder, renderer = renderer})) {return}
	defer host.assets_destroy(&assets)
	app := host.App{allocator = context.allocator, renderer = renderer, assets = &assets, device = device}
	gpu.scene_world(renderer, 1)

	w: Cloth_Test_World
	if !test_world_init(t, &w) {return}
	defer test_world_destroy(&w)
	state: Cloth_Gpu
	poses: erender.Posed_Meshes
	id := core.World_Id{index = 1}
	defer erender.posed_free(&poses)
	defer cloth_release(&state, renderer, &poses, id)

	cells :: 6
	side :: cells + 1
	slab_id, slab_ok := build_closed_thin_slab_mesh(&assets, cells, 0.002)
	if !testing.expect(t, slab_ok) {return}
	e := core.create(&w.entities)
	core.add(&w.meshes, e, erender.Mesh_Renderer{mesh = slab_id, shadows = true})
	core.add(&w.worlds, e, core.World_Transform{transform = mm.TRANSFORM_IDENTITY, previous = mm.TRANSFORM_IDENTITY})
	cfg := CLOTH_DEFAULT
	cfg.pin_axis = {0, 1, 0}
	cfg.pin_band = 0.05
	cfg.wind_drag = 2.0
	cfg.collision_margin = 0.01
	// cfg.proxy is intentionally empty ({}) to exercise automatic thin-shell extraction!
	core.add(&w.cloths, e, cfg)

	// Sphere collider pressing from behind (-Z) into the hanging double-sided slab.
	cols := Cloth_Colliders{count = 1}
	cols.items[0] = Cloth_Collider{
		point_a  = {0, 0.45, -0.05},
		radius   = 0.22,
		bone     = -1,
		kind     = .Sphere,
		friction = 0.1,
	}
	core.add(&w.colliders, e, cols)

	// Wind blowing along +Z to billow the slab outward and over the sphere.
	wind_e := core.create(&w.entities)
	core.add(&w.worlds, wind_e, core.World_Transform{
		transform = {rotation = mm.quat_axis_angle({0, 1, 0}, 3.14159265), scale = {1, 1, 1}},
		previous  = mm.TRANSFORM_IDENTITY,
	})
	core.add(&w.winds, wind_e, volume.Wind{speed = 8.0, gusts = 0, zone = volume.ZONE_DEFAULT})
	test_world_settle(&w)

	camera := gpu.Camera{position = {0, 0.6, 3}, forward = {0, 0, -1}, up = {0, 1, 0}, fov_y = 60, near = 0.05, far = 100, exposure = gpu.UNIT_EXPOSURE}
	sim_time := core.Time{playing = true, dt = 1.0 / 60.0}
	sim_frame := core.Frame_Time{dt = 1.0 / 60.0}
	problems := new(core.Problems, context.temp_allocator)
	source := host.assets_mesh(&assets, slab_id).handle

	for step in 0 ..< 24 {
		sim_time.seconds = f64(step) / 60.0
		cloth_render(
			&state, core.read(&w.cloths), core.read(&w.colliders), core.read(&w.meshes),
			core.read(&w.worlds), core.read(&w.parents), core.read(&w.hidden),
			core.read(&w.winds), core.read(&w.gravities), core.read(&w.volumes),
			core.read(&w.sections), core.read(&w.splines),
			{}, {}, &app, sim_time, sim_frame, id, &poses, problems,
		)
		if step == 0 {
			if !testing.expect(t, state.slots[0].valid && !state.slots[0].failed && state.slots[0].has_proxy && state.slots[0].pose != 0, "auto thin-shell proxy must activate") {return}
			testing.expect_value(t, len(state.slots[0].topology.particles), side * side)
			testing.expect(t, erender.pose_recompute_tangents(renderer, state.slots[0].pose))
			testing.expect(t, gpu.scene_update(renderer, 0, {{object_id = u64(e), mesh = source, pose = state.slots[0].pose, transform = gpu.Mat4(1), tint = {1, 1, 1}}}, true), renderer.error)
		}
		if !testing.expect(t, gpu.renderer_frame(renderer, {camera = camera}), renderer.error) {return}
	}

	// Verify 0 steady-frame heap allocations on auto thin-shell proxy path.
	tracker: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracker, context.allocator)
	defer mem.tracking_allocator_destroy(&tracker)
	{
		context.allocator = mem.tracking_allocator(&tracker)
		for step in 24 ..< 28 {
			sim_time.seconds = f64(step) / 60.0
			cloth_render(
				&state, core.read(&w.cloths), core.read(&w.colliders), core.read(&w.meshes),
				core.read(&w.worlds), core.read(&w.parents), core.read(&w.hidden),
				core.read(&w.winds), core.read(&w.gravities), core.read(&w.volumes),
				core.read(&w.sections), core.read(&w.splines),
				{}, {}, &app, sim_time, sim_frame, id, &poses, problems,
			)
			if !testing.expect(t, gpu.renderer_frame(renderer, {camera = camera}), renderer.error) {return}
		}
	}
	testing.expect_value(t, tracker.total_allocation_count, 0)

	rhi.device_wait_idle(device)
	testing.expect_value(t, problems.count, 0)

	pose := state.slots[0].pose
	slot := renderer.scene.poses[base.handle_index(base.Handle(pose))]
	actual := make([]gpu.Gpu_Posed_Vertex, slot.vertices_posed, context.temp_allocator)
	if !testing.expect(t, rhi.buffer_read_slice(device, renderer.scene.vertex_buffer, u64(slot.posed_word) * 4, actual)) {return}

	rest_pos := make([dynamic][3]f32, context.temp_allocator)
	rest_idx := make([dynamic]u32, context.temp_allocator)
	testing.expect(t, erender.pose_topology(renderer, pose, &rest_pos, nil, &rest_idx))

	// Match every outer vertex (rest z > 0) with its opposing inner vertex (same rest x,y, z < 0).
	XY_Key :: [2]i32
	outer_at := make(map[XY_Key]int, side * side, context.temp_allocator)
	inner_at := make(map[XY_Key]int, side * side, context.temp_allocator)
	max_deflect_z := f32(0)
	for rp, i in rest_pos {
		key := XY_Key{i32(rp.x * 1e4 + (0.5 if rp.x >= 0 else -0.5)), i32(rp.y * 1e4 + (0.5 if rp.y >= 0 else -0.5))}
		if rp.z > 0 {
			outer_at[key] = i
			max_deflect_z = max(max_deflect_z, actual[i].position.z - rp.z)
		} else {
			inner_at[key] = i
		}
	}

	testing.expect_value(t, len(outer_at), side * side)
	testing.expect_value(t, len(inner_at), side * side)
	testing.expectf(t, max_deflect_z > 0.15, "slab should deflect outward over sphere & wind (max_z=%.4f m)", max_deflect_z)

	checked_pairs := 0
	min_signed_thickness := max(f32)
	for key, oi in outer_at {
		ii, has_in := inner_at[key]
		if !testing.expect(t, has_in) {continue}
		out_p := actual[oi].position
		in_p := actual[ii].position
		out_n := mm.normal_unpack(actual[oi].normal)
		signed_t := linalg.dot(out_p - in_p, out_n)
		min_signed_thickness = min(min_signed_thickness, signed_t)
		testing.expectf(t, signed_t > 0, "pair %v poked through: signed thickness %.6f m", key, signed_t)
		checked_pairs += 1
	}
	testing.expect_value(t, checked_pairs, side * side)
	testing.expectf(t, min_signed_thickness > 0.001, "expected positive thickness >= 1mm everywhere, got %.6f m", min_signed_thickness)
	testing.expectf(t, rhi.device_validation_errors(device) == 0, "validation: %s", rhi.device_validation_message(device))
}
