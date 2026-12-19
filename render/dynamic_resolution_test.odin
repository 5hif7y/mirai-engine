package mirai_render

import "core:fmt"
import "core:testing"

// Frames that cost what their pixels cost (base_ms at all of the targets)
// settle on the scale that meets the budget, within the least of the preset,
// and never past the budget once settled.
@(test)
the_dynamic_scale_settles_on_what_meets_the_budget :: proc(t: ^testing.T) {
	Case :: struct {
		name:              string,
		base_ms, budget:   f32, // what a frame of all of the targets takes, and the budget
		least, start:      f32,
		settled_lo, settled_hi: f32,
	}
	cases := []Case {
		{"no budget draws all", 40, 0, 0.5, 0.6, 1, 1},
		{"a least of 1 draws all", 40, 10, 1, 0.6, 1, 1},
		{"room to spare keeps all", 5, 10, 0.5, 1, 1, 1},
		{"twice the budget falls to its square root", 20, 10, 0.5, 1, 0.66, 0.72},
		{"far past the budget stops at the least", 100, 10, 0.6, 1, 0.6, 0.6},
		{"a lighter scene rises back", 9.5, 10, 0.5, 0.6, 0.94, 1},
		{"a least under the floor takes the floor", 1000, 10, 0.05, 1, DYNAMIC_LEAST_MIN, DYNAMIC_LEAST_MIN},
	}
	for c in cases {
		d := Dynamic_Resolution{scale = c.start}
		for _ in 0 ..< 600 {
			scale := d.scale if d.scale > 0 else 1
			d = dynamic_resolution_next(d, c.base_ms * scale * scale, c.budget, c.least)
			testing.expectf(t, d.scale >= clamp(c.least, DYNAMIC_LEAST_MIN, 1) - 1e-6 || c.budget == 0, "%s: %v under the least", c.name, d.scale)
			testing.expectf(t, d.scale <= 1, "%s: %v past all", c.name, d.scale)
		}
		testing.expectf(t, d.scale >= c.settled_lo - 1e-4 && d.scale <= c.settled_hi + 1e-4, "%s: settled at %v", c.name, d.scale)
		if c.budget > 0 && c.settled_lo > max(c.least, DYNAMIC_LEAST_MIN) {
			testing.expectf(t, c.base_ms * d.scale * d.scale <= c.budget * 1.001, "%s: %v ms over %v", c.name, c.base_ms * d.scale * d.scale, c.budget)
		}
	}
}

// A frame of no measure (none reported yet, or a broken one) keeps the
// scale, a frame past the budget waits for the frames that report the last
// change, and a change too small to see waits.
@(test)
the_dynamic_scale_holds_without_a_measure_or_a_report :: proc(t: ^testing.T) {
	Case :: struct {
		name:   string,
		d:      Dynamic_Resolution,
		gpu_ms: f32,
		scale:  f32,
	}
	nan := f32(0)
	nan = nan / nan
	cases := []Case {
		{"no measure", {scale = 0.7, gpu_ms = 12, held = 100}, 0, 0.7},
		{"a broken measure", {scale = 0.7, gpu_ms = 12, held = 100}, nan, 0.7},
		{"just changed", {scale = 0.7, gpu_ms = 20, held = 0}, 20, 0.7},
		{"reported", {scale = 0.7, gpu_ms = 20, held = DYNAMIC_FALL_FRAMES}, 20, 0.7 * DYNAMIC_FALL_MOST},
		{"under the step", {scale = 0.7, gpu_ms = 10.1, held = 100}, 10.1, 0.7},
		{"rising waits longer", {scale = 0.7, gpu_ms = 4, held = DYNAMIC_FALL_FRAMES}, 4, 0.7},
		{"rising", {scale = 0.7, gpu_ms = 4, held = DYNAMIC_RISE_FRAMES}, 4, 0.7 * DYNAMIC_RISE_MOST},
	}
	for c in cases {
		next := dynamic_resolution_next(c.d, c.gpu_ms, 10, 0.5)
		testing.expectf(t, abs(next.scale - c.scale) < 1e-5, "%s: %v, not %v", c.name, next.scale, c.scale)
	}
}

// What a view draws of its targets at a scale: whole pixels, at least 8 and at
// most all of them, and the share the shaders read (Gpu_Frame.screen.xy).
@(test)
the_drawn_share_of_the_targets_is_whole_pixels_within_them :: proc(t: ^testing.T) {
	Case :: struct {
		full:  [2]u32,
		scale: f32,
		drawn: [2]u32,
	}
	cases := []Case {
		{{1920, 1080}, 1, {1920, 1080}},
		{{1920, 1080}, 0.5, {960, 540}},
		{{1477, 831}, 0.65, {960, 540}},
		{{1920, 1080}, 2, {1920, 1080}},
		{{12, 10}, 0.25, {8, 8}},
		{{6, 4}, 0.25, {6, 4}},
		{{0, 0}, 0.5, {0, 0}},
	}
	for c in cases {
		targets := Targets{full_width = c.full.x, full_height = c.full.y}
		views_draw_share(&targets, c.scale)
		name := fmt.tprintf("%v at %v", c.full, c.scale)
		testing.expectf(t, targets.width == c.drawn.x && targets.height == c.drawn.y, "%s: %vx%v", name, targets.width, targets.height)
		if c.full.x > 0 {
			share := target_share(&targets)
			testing.expectf(t, share.x == f32(c.drawn.x) / f32(c.full.x) && share.y == f32(c.drawn.y) / f32(c.full.y), "%s: share %v", name, share)
		}
	}
}

// Captures keep the controller but draw the whole target. A viewport and
// split views use their own span, even when smaller than the drawable.
@(test)
window_stats_report_the_pixels_drawn_of_the_targets :: proc(t: ^testing.T) {
	r := new(Renderer)
	defer free(r)
	r.window_width, r.window_height = 1280, 720
	r.settings = DEFAULT_SETTINGS
	r.settings.resolution, r.settings.render_scale = 0, 0.67
	r.settings.frame_budget_ms, r.settings.dynamic_least = 15, 0.6
	r.dynamic_resolution.scale = 0.6
	r.main.targets = {output_width = 1280, output_height = 720, full_width = 857, full_height = 482}
	for c in ([]struct {tiles: int, span, full, drawn: [2]u32}{
		{0, {1280, 720}, {857, 482}, {514, 289}},
		{1, {900, 570}, {603, 382}, {362, 229}},
		{2, {900, 570}, {603, 382}, {362, 229}},
		{2, {1280, 720}, {857, 482}, {514, 289}},
	}) {
		r.view_count, r.views_span = c.tiles, c.span
		for &view in r.views[:c.tiles] {
			width := c.span.x / u32(c.tiles)
			view.targets = {
				output_width = width, output_height = c.span.y,
				full_width = render_extent(width, window_render_scale(r, f32(c.span.y))),
				full_height = c.full.y,
			}
		}
		for offscreen in ([3]bool{false, true, false}) {
			dynamic_resolution_apply(r, {offscreen = offscreen})
			rendered, shown := renderer_window_views(r)
			want := c.full if offscreen else c.drawn
			testing.expectf(t, shown == c.span && rendered == want,
				"%d tiles of %v, capture %v, drew %v, expected %v", c.tiles, shown, offscreen, rendered, want)
		}
	}
}

// The window follows the budget only while the image is resolved in time; a
// capture and a stretched image draw all of their targets.
@(test)
dynamic_resolution_is_off_for_captures_and_without_a_temporal_resolve :: proc(t: ^testing.T) {
	Case :: struct {
		name:      string,
		taa:       bool,
		budget:    f32,
		least:     f32,
		offscreen: bool,
		active:    bool,
	}
	cases := []Case {
		{"window", true, 15, 0.6, false, true},
		{"capture", true, 15, 0.6, true, false},
		{"no temporal resolve", false, 15, 0.6, false, false},
		{"no budget", true, 0, 0.6, false, false},
		{"a least of 1", true, 15, 1, false, false},
	}
	r := new(Renderer)
	defer free(r)
	for c in cases {
		r.settings.taa, r.settings.frame_budget_ms, r.settings.dynamic_least = c.taa, c.budget, c.least
		testing.expectf(t, dynamic_resolution_active(r, {offscreen = c.offscreen}) == c.active, "%s", c.name)
	}
}
