package hair_fiber

import "core:fmt"
import "core:math/linalg"
import "core:mem"
import "core:path/filepath"
import "core:testing"
import "mirai:asset"
import erender "mirai:engine/render"
import "mirai:host"
import gpu "mirai:render"
import "mirai:rhi"
import "mirai:rhi/shared_device"
import "mirai:std/base"
import "mirai:std/geom"

@(private = "file")
ROOT :: #directory + "/../../.."
@(private = "file")
HAIR_SURFACE_PROGRAM :: "Hair_Fiber"

// The test reads back the normal and the layer flags after the frame.
@(private = "file")
hair_normal_reader :: proc(t: ^testing.T, renderer: ^gpu.Renderer) {
	read :: proc(s: ^erender.Pass, user: rawptr) {
		testing.expect((^testing.T)(user), s.pass.t.normal != 0)
	}
	testing.expect(t, erender.frame_node(renderer, {
		stage = .Lit, name = "hair normal", uses = {{resource = .Normal}}, record = read, user = t,
	}), renderer.error)
}

// Hair_Fiber on authored cards: the base lobe leans from root to tip down v, or along u with
// along_u, on a card whose uvs are mirrored and on a mirrored instance as on a plain one, and a
// masked material is shaded by the program as an opaque one is.
@(test)
gpu_hair_fiber_leans_its_lobes_from_root_to_tip_on_cards :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	root, _ := filepath.clean(ROOT, context.temp_allocator)
	loaded, problem := gpu.shader_assets_load(fmt.tprintf("%s/.mirai/test-shaders/hair_fiber", root))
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
	folder := base.test_folder(t, "hair-cards")
	if folder == "" || !testing.expect(t, host.assets_init(&assets, {root = folder, renderer = renderer})) {return}
	defer host.assets_destroy(&assets)
	gpu.scene_world(renderer, 1)

	// A card that faces +Z: v runs down it, and u towards +X, or towards -X with mirrored uvs.
	cards: [2]gpu.Mesh_Handle
	for &card, mirrored in cards {
		positions := [4][3]f32{{-0.5, 0.5, 0}, {-0.5, -0.5, 0}, {0.5, 0.5, 0}, {0.5, -0.5, 0}}
		normals := [4][3]f32{{0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}}
		uvs := [4][2]f32{{0, 0}, {0, 1}, {1, 0}, {1, 1}}
		if mirrored == 1 {for &uv in uvs {uv.x = 1 - uv.x}}
		indices := [6]u32{0, 1, 2, 2, 1, 3}
		id, made := host.assets_mesh_generate(&assets, geom.Mesh{positions = positions[:], normals = normals[:], uvs = uvs[:], indices = indices[:]}, options = {no_lods = true, label = "hair card"})
		if !testing.expect(t, made) {return}
		card = host.assets_mesh(&assets, id).handle
	}

	program := erender.program_find(&assets, HAIR_SURFACE_PROGRAM, .Surface)
	if !testing.expect(t, program != nil) {return}
	axis, shift := erender.program_parameter(program, "along_u"), erender.program_parameter(program, "lobe_shift")
	if !testing.expect(t, axis != nil && shift != nil) {return}
	cases := []struct {
		name:                                    string,
		along_u, mirrored_uvs, mirrored_instance, masked: bool,
		along:                                            [3]f32, // from root to tip, in the world
	}{
		{"v", false, false, false, false, {0, -1, 0}},
		{"v with mirrored uvs", false, true, false, false, {0, -1, 0}},
		{"v on a mirrored instance", false, false, true, false, {0, -1, 0}},
		{"v of a masked material", false, false, false, true, {0, -1, 0}},
		{"u", true, false, false, false, {1, 0, 0}},
		{"u with mirrored uvs", true, true, false, false, {-1, 0, 0}},
		{"u on a mirrored instance", true, false, true, false, {-1, 0, 0}},
		{"u of a masked material", true, false, false, true, {1, 0, 0}},
	}
	camera := gpu.Camera{position = {0, 0, 2}, forward = {0, 0, -1}, up = {0, 1, 0}, fov_y = 30, near = 0.05, far = 100, exposure = gpu.UNIT_EXPOSURE}
	texels := make([]u32, renderer.targets.width * renderer.targets.height, context.temp_allocator)
	layers := transmute(u32)(asset.Material_Layers{.Coat, .Anisotropy, .Diffuse_Transmission})
	for c, i in cases {
		desc := host.assets_material_values(&assets, 0)
		desc.two_sided = true
		if c.masked {desc.alpha_mode, desc.alpha_cutoff = .Mask, 0.5}
		desc.program_id = program.id
		desc.custom_params = erender.program_defaults(program)
		base.text_set(desc.program[:], HAIR_SURFACE_PROGRAM)
		set := erender.program_parameter_set(&desc.custom_params, axis, {f64(u8(c.along_u)), 0, 0, 0})
		set &&= erender.program_parameter_set(&desc.custom_params, shift, {0.4, 0, 0, 0})
		row, derived := host.assets_material_derive(&assets, desc)
		if !testing.expectf(t, set && derived, "%s: its material", c.name) {continue}
		host.assets_commit(&assets)
		transform := gpu.Mat4(1)
		if c.mirrored_instance {transform[0, 0] = -1}
		testing.expect(t, gpu.scene_update(renderer, 0, {
			{object_id = u64(i + 1), mesh = cards[int(c.mirrored_uvs)], transform = transform, tint = {1, 1, 1}, material = erender.Material_Handle(row)},
		}, true), renderer.error)
		for _ in 0 ..< 2 {
			hair_normal_reader(t, renderer)
			if !testing.expect(t, gpu.renderer_frame(renderer, {camera = camera}), renderer.error) {return}
		}
		rhi.device_wait_idle(device)
		if !testing.expect(t, rhi.texture_read(device, renderer.targets.normal, mem.slice_data_cast([]u8, texels))) {return}
		texel := texels[(renderer.targets.height / 2) * renderer.targets.width + renderer.targets.width / 2]
		normal, present := gpu.gbuffer_normal_decode(texel)
		// normalize(n + 1.5 tan(0.4) along): 0.536 along the fiber and 0.844 towards the eye.
		lean := linalg.dot(normal, c.along)
		testing.expectf(t, present & layers == layers && abs(lean - 0.536) < 0.03 && abs(normal.z - 0.844) < 0.03,
			"%s: the base lobe leans %v from root to tip, with normal %v and layers %x", c.name, lean, normal, present)
	}
	testing.expectf(t, rhi.device_validation_errors(device) == 0, "validation: %s", rhi.device_validation_message(device))
}
