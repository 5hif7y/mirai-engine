package mirai_render

import "core:testing"

// Auto-exposure snaps instantaneously on frame 0, after an exposure_generation
// cut, and while GI probes are still warming up; steady-state frames adapt smoothly.
@(test)
exposure_snaps_on_frame_zero_cuts_and_gi_warmup :: proc(t: ^testing.T) {
	r := new(Renderer)
	defer free(r)
	v: View_State

	// Cold start (frame 0): snaps.
	testing.expect(t, exposure_should_snap(r, &v), "frame 0 snaps")

	// Steady state after first recorded pass: adapts smoothly.
	v.turn = 1
	v.exposure_adapted = {generation = v.exposure_generation, recorded = true}
	testing.expect(t, !exposure_should_snap(r, &v), "steady state adapts")

	// Camera cut increments exposure_generation, resets turn and ev100_known: snaps.
	v.ev100_known = true
	v.ev100 = 14
	view_camera_cut(&v)
	testing.expect(t, !v.ev100_known, "cut clears stale cached ev100")
	testing.expect(t, v.exposure_settling, "cut marks exposure settling until readback")
	testing.expect(t, exposure_should_snap(r, &v), "camera cut snaps")

	// Even if turn advanced before exposure_adapted matched the new generation, generation mismatch still snaps.
	v.turn = 2
	testing.expect(t, exposure_should_snap(r, &v), "generation mismatch snaps")
	v.exposure_adapted.generation = v.exposure_generation
	testing.expect(t, !exposure_should_snap(r, &v), "matching generation adapts again")

	// GI warm-up states snap while GI is enabled, then adapt once settled.
	r.settings.gi_enabled = true
	testing.expect(t, exposure_should_snap(r, &v), "uninitialized GI snaps")
	r.ddgi.valid = true
	r.ddgi.needs_clear = true
	testing.expect(t, exposure_should_snap(r, &v), "clearing GI snaps")
	r.ddgi.needs_clear = false
	r.gi_warm = true
	testing.expect(t, exposure_should_snap(r, &v), "gi_warm snaps")
	r.gi_warm = false
	r.gi_warm_spread = 3
	testing.expect(t, exposure_should_snap(r, &v), "gi_warm_spread snaps")
	r.gi_warm_spread = 0
	testing.expect(t, !exposure_should_snap(r, &v), "settled GI adapts")
}

// Per-view EV100 accessor returns each active view's EV100 independently.
@(test)
renderer_view_ev100_reports_each_active_view :: proc(t: ^testing.T) {
	_, ok_nil := renderer_view_ev100(nil, 0)
	testing.expect(t, !ok_nil)

	r := new(Renderer)
	defer free(r)
	r.stats.view_ev100 = {12.5, 4.25, 0, 0}
	r.stats.view_ev100_count = 2

	v0, ok0 := renderer_view_ev100(r, 0)
	v1, ok1 := renderer_view_ev100(r, 1)
	_, ok2 := renderer_view_ev100(r, 2)
	_, ok_neg := renderer_view_ev100(r, -1)
	testing.expect(t, ok0 && v0 == 12.5)
	testing.expect(t, ok1 && v1 == 4.25)
	testing.expect(t, !ok2 && !ok_neg)
}
