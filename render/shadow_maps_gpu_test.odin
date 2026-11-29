package mirai_render

import "core:math"
import "core:testing"
import "mirai:render/abi"
import "mirai:rhi"

// Looking low over a wide ground towards its far edge, the far points take
// the coarsest level of the sun, which no coarser one stands for: the pages
// around those they read are drawn too, for their taps, so in a frame that
// draws every page asked for no point is short of a page that holds it whole
// (abi.SHADOW_COUNT_SHORT), and none traces for want of one.
@(test)
render_the_coarsest_level_of_the_sun_holds_its_points_whole :: proc(t: ^testing.T) {
	f: Fixture
	settings := DEFAULT_SETTINGS
	settings.probe_budget = 4096
	settings.probe_rays = 64
	settings.probe_grid, settings.probe_cascades = 8, 2
	settings.probe_spacing = 1.5
	settings.gi_enabled = false
	settings.taa = false
	if !fixture_init(t, &f, 192, 128, settings) {return}
	defer fixture_destroy(&f)
	r := f.renderer
	// Every page asked for fits a frame.
	r.main.targets.shadow_raster.budget = SHADOW_FRAME_UNITS_MOST
	SIDE :: f32(300)
	up := Vec3{0, 1, 0}
	vertices := [4]Mesh_Vertex{
		{position = {-SIDE, 0, -SIDE}, normal = up, color = {0.8, 0.8, 0.8}},
		{position = {SIDE, 0, -SIDE}, normal = up, color = {0.8, 0.8, 0.8}},
		{position = {SIDE, 0, SIDE}, normal = up, color = {0.8, 0.8, 0.8}},
		{position = {-SIDE, 0, SIDE}, normal = up, color = {0.8, 0.8, 0.8}},
	}
	ground, added := mesh_add(r, vertices[:], []u32{0, 2, 1, 0, 3, 2})
	if !testing.expect(t, added) {return}
	sun := Sun_Desc{direction = {0.4, 1, 0.3}, color = {1, 1, 1}, illuminance = 1.2 * math.PI, enabled = true}
	testing.expect(t, scene_given(r, {{object_id = 1, mesh = ground, transform = 1, tint = {1, 1, 1}}}, nil, sun, {sky = {0, 0, 0}}))
	camera := Camera{position = {0, 3, 0}, forward = {0, -0.12, -1}, up = up, fov_y = 60, near = 0.05, far = 2 * SIDE, exposure = UNIT_EXPOSURE}
	for _ in 0 ..< 4 {testing.expect(t, renderer_frame(r, {camera = camera}), r.error)}
	// Every page let go of and asked for again, in one frame.
	b := &r.main.targets.shadow_raster
	b.forget = true
	testing.expect(t, renderer_frame(r, {camera = camera}), r.error)
	rhi.device_wait_idle(r.device)
	counts: [abi.SHADOW_COUNT_SHORT + 1]u32
	if !testing.expect(t, rhi.buffer_read_slice(r.device, b.pages, u64(abi.SHADOW_WORDS_COUNTS) * 4, counts[:])) {return}
	levels := 0
	for h in b.held[:SHADOW_SUN_LEVELS] {if h.m.rect.z != 0 {levels += 1}}
	testing.expectf(t, levels > 1 && counts[abi.SHADOW_COUNT_COMPOSED] > 0, "the view reads %d levels of the sun, %d pages composed", levels, counts[abi.SHADOW_COUNT_COMPOSED])
	testing.expectf(t, counts[abi.SHADOW_COUNT_LEFT] == 0 && counts[abi.SHADOW_COUNT_WAITING] == 0, "every page asked for is drawn: %d left out, %d waiting", counts[abi.SHADOW_COUNT_LEFT], counts[abi.SHADOW_COUNT_WAITING])
	testing.expectf(t, counts[abi.SHADOW_COUNT_SHORT] == 0, "%d pages its points read hold none of them whole", counts[abi.SHADOW_COUNT_SHORT])
	testing.expectf(t, rhi.device_validation_errors(f.device) == 0, "validation reported %d errors; last: %s", rhi.device_validation_errors(f.device), rhi.device_validation_message(f.device))
}

// Walking under a low sun steps the levels near the eye along the light: a
// level keeps its depths and its pages then, so the frame of a step draws in
// the cache no more than one that only moves across, and what the maps hold
// after the walk is what they hold drawn anew.
@(test)
render_a_level_of_the_sun_keeps_its_pages_as_the_eye_steps_along_the_light :: proc(t: ^testing.T) {
	f: Fixture
	settings := DEFAULT_SETTINGS
	settings.probe_budget = 4096
	settings.probe_rays = 64
	settings.probe_grid, settings.probe_cascades = 8, 2
	settings.probe_spacing = 1.5
	settings.gi_enabled = false
	settings.taa = false
	if !fixture_init(t, &f, 960, 600, settings) {return}
	defer fixture_destroy(&f)
	r := f.renderer
	b := &r.main.targets.shadow_raster
	// Every page asked for fits a frame.
	b.budget = SHADOW_FRAME_UNITS_MOST
	SIDE :: f32(200)
	up := Vec3{0, 1, 0}
	ground_vertices := [4]Mesh_Vertex{
		{position = {-SIDE, 0, -SIDE}, normal = up, color = {0.8, 0.8, 0.8}},
		{position = {SIDE, 0, -SIDE}, normal = up, color = {0.8, 0.8, 0.8}},
		{position = {SIDE, 0, SIDE}, normal = up, color = {0.8, 0.8, 0.8}},
		{position = {-SIDE, 0, SIDE}, normal = up, color = {0.8, 0.8, 0.8}},
	}
	ground, added := mesh_add(r, ground_vertices[:], []u32{0, 2, 1, 0, 3, 2})
	if !testing.expect(t, added) {return}
	// A post: two crossed upright quads 0.15 m wide and 1.2 m tall, which the
	// maps draw both faces of.
	W, H :: f32(0.075), f32(1.2)
	post_vertices := [8]Mesh_Vertex{
		{position = {-W, 0, 0}, normal = {0, 0, 1}, color = {0.5, 0.5, 0.5}},
		{position = {W, 0, 0}, normal = {0, 0, 1}, color = {0.5, 0.5, 0.5}},
		{position = {W, H, 0}, normal = {0, 0, 1}, color = {0.5, 0.5, 0.5}},
		{position = {-W, H, 0}, normal = {0, 0, 1}, color = {0.5, 0.5, 0.5}},
		{position = {0, 0, -W}, normal = {1, 0, 0}, color = {0.5, 0.5, 0.5}},
		{position = {0, 0, W}, normal = {1, 0, 0}, color = {0.5, 0.5, 0.5}},
		{position = {0, H, W}, normal = {1, 0, 0}, color = {0.5, 0.5, 0.5}},
		{position = {0, H, -W}, normal = {1, 0, 0}, color = {0.5, 0.5, 0.5}},
	}
	post, post_added := mesh_add(r, post_vertices[:], []u32{0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7})
	if !testing.expect(t, post_added) {return}
	instances: [41]Instance_Desc
	instances[0] = {object_id = 1, mesh = ground, transform = 1, tint = {1, 1, 1}}
	for k in 1 ..< len(instances) {
		place := Mat4(1)
		place[0, 3], place[2, 3] = f32(k) * 1.5 - 4, f32(k % 3) * 0.9 - 0.4
		instances[k] = {object_id = u64(k + 1), mesh = post, transform = place, tint = {1, 1, 1}}
	}
	// Towards the sun along x: a step along the light is nearly one of the eye.
	sun := Sun_Desc{direction = {1, 0.35, 0.2}, color = {1, 1, 1}, illuminance = 1.2 * math.PI, enabled = true}
	testing.expect(t, scene_given(r, instances[:], nil, sun, {sky = {0, 0, 0}}))
	camera := Camera{position = {0, 0.35, -1}, forward = {1, -1.2, 0.6}, up = up, fov_y = 60, near = 0.05, far = 100, exposure = UNIT_EXPOSURE}
	for _ in 0 ..< 4 {testing.expect(t, renderer_frame(r, {camera = camera}), r.error)}
	// Of a slot: the pages of the pool it holds, and those of them the cache
	// drew in the last frame.
	slot_pages :: proc(t: ^testing.T, r: ^Renderer, slot: int) -> (held, drawn: int) {
		pages := r.main.targets.shadow_raster.pages
		owners: [abi.SHADOW_POOL_PAGES]u32
		mask: [abi.SHADOW_MASK_WORDS]u32
		testing.expect(t, rhi.buffer_read_slice(r.device, pages, u64(abi.SHADOW_WORDS_OWNER) * 4, owners[:]))
		testing.expect(t, rhi.buffer_read_slice(r.device, pages, u64(abi.SHADOW_WORDS_DRAWN + u32(slot) * abi.SHADOW_MASK_WORDS) * 4, mask[:]))
		for owner in owners {
			if owner == 0 || int(owner - 1) / int(abi.SHADOW_SLOT_ENTRIES) != slot {continue}
			held += 1
			entry := (owner - 1) % abi.SHADOW_SLOT_ENTRIES
			if mask[entry / 32] & (1 << (entry % 32)) != 0 {drawn += 1}
		}
		return
	}
	grid: [SHADOW_SUN_LEVELS]i32
	for h, k in b.held[:SHADOW_SUN_LEVELS] {grid[k] = h.grid.z}
	steps := 0
	for _ in 0 ..< 80 {
		camera.position.x += 0.25
		testing.expect(t, renderer_frame(r, {camera = camera}), r.error)
		rhi.device_wait_idle(r.device)
		for h, k in b.held[:SHADOW_SUN_LEVELS] {
			if h.m.rect.z != 0 && h.grid.z != grid[k] {
				held, drawn := slot_pages(t, r, k)
				// A level that holds a few pages, of which a step draws again only those that came in across.
				if held >= 8 {
					steps += 1
					testing.expectf(t, 2 * drawn <= held, "level %d stepped along the light and drew %d of its %d pages again", k, drawn, held)
				}
			}
			grid[k] = h.grid.z
		}
	}
	testing.expectf(t, steps > 0, "the walk steps a level that holds pages along the light")
	// Both pictures still, so that what the frames before hold is the same.
	for _ in 0 ..< 3 {testing.expect(t, renderer_frame(r, {camera = camera}), r.error)}
	rhi.device_wait_idle(r.device)
	walked, _, _, walked_ok := renderer_capture(r)
	defer delete(walked)
	b.forget = true
	for _ in 0 ..< 4 {testing.expect(t, renderer_frame(r, {camera = camera}), r.error)}
	rhi.device_wait_idle(r.device)
	whole, _, _, whole_ok := renderer_capture(r)
	defer delete(whole)
	if !testing.expect(t, walked_ok && whole_ok && len(walked) == len(whole) && len(walked) > 0, r.error) {return}
	differ := 0
	for v, i in walked {if abs(int(v) - int(whole[i])) > 2 {differ += 1}}
	testing.expectf(t, differ * 1000 <= len(walked), "%d of %d values differ from the maps drawn anew", differ, len(walked))
	testing.expectf(t, rhi.device_validation_errors(f.device) == 0, "validation reported %d errors; last: %s", rhi.device_validation_errors(f.device), rhi.device_validation_message(f.device))
}
