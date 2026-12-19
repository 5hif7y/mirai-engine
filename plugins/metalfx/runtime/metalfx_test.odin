package metalfx

import "core:testing"
import render "mirai:engine/render"

// The content scales a scaler is made with: output over the allocated input
// at the least, over the least share a frame draws at the most, within what
// the system takes; a frame drawn larger than it is shown has none.
@(test)
the_scaler_is_made_for_every_share_the_view_may_draw :: proc(t: ^testing.T) {
	Case :: struct {
		name:              string,
		frame:             Metalfx_Frame,
		smin, smax:        f32,
		least, most:       f32,
		ok:                bool,
	}
	cases := []Case {
		{"all drawn at 1:2", {input = {960, 540}, output = {1920, 1080}, content_min = 1}, 0, 0, 2, 2, true},
		{"dynamic down to 0.6", {input = {1280, 720}, output = {1920, 1080}, content_min = 0.6}, 0, 0, 1.5, 2.5, true},
		{"native size", {input = {1920, 1080}, output = {1920, 1080}, content_min = 1}, 0, 0, 1, 1, true},
		{"the system takes no less", {input = {1920, 1080}, output = {1920, 1080}, content_min = 1}, 1.2, 0, 1.2, 1.2, true},
		{"the system takes no more", {input = {1280, 720}, output = {1920, 1080}, content_min = 0.5}, 1, 2, 1.5, 2, true},
		{"past what the system takes", {input = {640, 360}, output = {1920, 1080}, content_min = 1}, 1, 2, 0, 0, false},
		{"drawn larger than shown", {input = {2560, 1440}, output = {1920, 1080}, content_min = 1}, 0, 0, 0, 0, false},
		{"no output", {input = {1280, 720}, content_min = 1}, 0, 0, 0, 0, false},
		{"a share of nothing takes the floor", {input = {1920, 1080}, output = {1920, 1080}, content_min = 0}, 0, 0, 1, 100, true},
	}
	for c in cases {
		least, most, ok := metalfx_content_scales(c.frame, c.smin, c.smax)
		testing.expectf(t, ok == c.ok, "%s: ok %v", c.name, ok)
		if !c.ok || !ok {continue}
		testing.expectf(t, abs(least - c.least) < 1e-4 && abs(most - c.most) < 1e-3, "%s: %v to %v", c.name, least, most)
	}
}

// A scaler serves the frames of the sizes it was made for and of no smaller
// share drawn; any other is made again.
@(test)
a_scaler_serves_only_the_sizes_it_was_made_for :: proc(t: ^testing.T) {
	made := Metalfx_Scaler{handle = rawptr(uintptr(1)), input = {1280, 720}, output = {1920, 1080}, content_min = 0.6}
	Case :: struct {
		name:   string,
		scaler: Metalfx_Scaler,
		frame:  Metalfx_Frame,
		fits:   bool,
	}
	cases := []Case {
		{"same sizes", made, {input = {1280, 720}, output = {1920, 1080}, content_min = 0.6}, true},
		{"a larger least share", made, {input = {1280, 720}, output = {1920, 1080}, content_min = 1}, true},
		{"a smaller least share", made, {input = {1280, 720}, output = {1920, 1080}, content_min = 0.5}, false},
		{"another input", made, {input = {960, 540}, output = {1920, 1080}, content_min = 0.6}, false},
		{"another output", made, {input = {1280, 720}, output = {2560, 1440}, content_min = 0.6}, false},
		{"none made", {}, {}, false},
	}
	for c in cases {
		testing.expectf(t, metalfx_fits(c.scaler, c.frame) == c.fits, "%s", c.name)
	}
}

// Where it runs, the pipeline is the standard one with the scaler in place
// of the Resolve stage: every other pass stays, and it writes the history the
// TAA would.
@(test)
the_metalfx_pipeline_replaces_only_the_resolve :: proc(t: ^testing.T) {
	state: Metalfx_Runtime
	desc := metalfx_pipeline(&state)
	standard := render.standard_pipeline_passes(.Full)
	testing.expect_value(t, len(desc.passes), len(standard))
	testing.expect_value(t, desc.jitter, render.Render_Jitter.Upscale)
	for pass, i in desc.passes {
		if standard[i].stage != .Resolve {
			testing.expectf(t, pass.stage == standard[i].stage, "pass %d is %v, not %v", i, pass.stage, standard[i].stage)
			continue
		}
		testing.expect_value(t, pass.stage, render.Render_Stage.Custom)
		testing.expect(t, pass.record != nil && pass.user == &state)
		writes := false
		for use in pass.uses {writes ||= use.resource == .Taa && use.access == .Write}
		testing.expect(t, writes, "the scaler writes the history")
	}
}
