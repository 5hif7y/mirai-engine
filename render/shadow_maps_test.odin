package mirai_render

import "core:testing"

// A level of the sun that moved by whole pages within its square keeps those
// that stay in it. One that moved past its square or by a step along the
// light keeps its pages but lets go of every one as if each came in, to be
// drawn into the cache once, not whole into the atlas and again into the
// cache the frame after; only a sun that turned lets go of the level whole.
@(test)
a_level_of_the_sun_that_moves_far_draws_its_pages_into_the_cache :: proc(t: ^testing.T) {
	m := Gpu_Shadow_Map{origin = {0, 4, 0}, right = {1, 0, 0}, up = {0, 0, -1}, forward = {0, -1, 0}, near = -3, far = 16, kind = SHADOW_MAP_ORTHOGRAPHIC, skip = -3, span = {-4, -4, 4, 4}, rect = {2, 0, SHADOW_MAP_SIDE, max(u32)}}
	held := Shadow_Held{m = m, grid = {10, -4, 2}}
	page := (m.span.z - m.span.x) / SHADOW_MAP_PAGES
	// The level wanted after the eye moved by pages across the light and by steps along it.
	moved :: proc(m: Gpu_Shadow_Map, grid: [3]i32, page: f32, across: [2]i32, along: i32) -> Shadow_Want {
		w := Shadow_Want{m = m, weight = 1, grid = grid + {across.x, across.y, along}}
		w.m.span += {f32(across.x), f32(across.y), f32(across.x), f32(across.y)} * page
		w.m.rect.y = u32(w.grid.x) % SHADOW_MAP_PAGES
		w.m.origin += w.m.forward * f32(along) * 4
		w.m.near -= f32(along) * 4
		w.m.skip = w.m.near
		return w
	}
	turned := moved(m, held.grid, page, {1, 0}, 0)
	turned.m.forward, turned.m.up = {0.1, -0.995, 0}, {0, 0, -1}
	cases := []struct {
		name:  string,
		want:  Shadow_Want,
		shift: [2]i32,
		kept:  bool,
	}{
		{"still", moved(m, held.grid, page, {}, 0), {}, true},
		{"a few pages across", moved(m, held.grid, page, {3, -2}, 0), {3, -2}, true},
		{"past its square", moved(m, held.grid, page, {SHADOW_MAP_PAGES + 5, 1}, 0), {SHADOW_MAP_PAGES, 0}, true},
		{"back past its square", moved(m, held.grid, page, {0, -SHADOW_MAP_PAGES}, 0), {SHADOW_MAP_PAGES, 0}, true},
		{"a step along the light", moved(m, held.grid, page, {1, 0}, 1), {SHADOW_MAP_PAGES, 0}, true},
		{"the sun turned", turned, {SHADOW_MAP_PAGES, 0}, false},
	}
	for c in cases {
		shift, kept := shadow_level_moved(held, c.want)
		testing.expectf(t, shift == c.shift && kept == c.kept, "%s: shift %v and kept %v, not %v and %v", c.name, shift, kept, c.shift, c.kept)
	}
}
