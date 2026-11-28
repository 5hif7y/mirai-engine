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
