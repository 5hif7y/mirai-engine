package mirai_render

import "core:math/linalg"
import "core:testing"

// A level of the sun that moved by whole pages within its square, at the
// depths it held, keeps those that stay in it, also one that stepped along
// the light within them. One that moved past its square or took other depths
// keeps its pages but lets go of every one as if each came in, to be drawn
// into the cache once, not whole into the atlas and again into the cache the
// frame after; only a sun that turned lets go of the level whole.
@(test)
a_level_of_the_sun_that_moves_far_draws_its_pages_into_the_cache :: proc(t: ^testing.T) {
	m := Gpu_Shadow_Map{origin = {0, 4, 0}, right = {1, 0, 0}, up = {0, 0, -1}, forward = {0, -1, 0}, near = -3, far = 16, kind = SHADOW_MAP_ORTHOGRAPHIC, skip = -3, span = {-4, -4, 4, 4}, rect = {2, 0, SHADOW_MAP_SIDE, max(u32)}}
	held := Shadow_Held{m = m, grid = {10, -4, 2}}
	page := (m.span.z - m.span.x) / SHADOW_MAP_PAGES
	// The level wanted after the eye moved by pages across the light and by
	// steps along it, and took depths that many steps away.
	moved :: proc(m: Gpu_Shadow_Map, grid: [3]i32, page: f32, across: [2]i32, along: i32, depths := i32(0)) -> Shadow_Want {
		w := Shadow_Want{m = m, weight = 1, grid = grid + {across.x, across.y, along}}
		w.m.span += {f32(across.x), f32(across.y), f32(across.x), f32(across.y)} * page
		w.m.rect.y = u32(w.grid.x) % SHADOW_MAP_PAGES
		w.m.origin += w.m.forward * f32(depths) * 4
		w.m.near -= f32(depths) * 4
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
		{"a step along the light within its depths", moved(m, held.grid, page, {1, 0}, 1), {1, 0}, true},
		{"other depths", moved(m, held.grid, page, {1, 0}, 1, 1), {SHADOW_MAP_PAGES, 0}, true},
		{"the sun turned", turned, {SHADOW_MAP_PAGES, 0}, false},
	}
	for c in cases {
		shift, kept := shadow_level_moved(held, c.want)
		testing.expectf(t, shift == c.shift && kept == c.kept, "%s: shift %v and kept %v, not %v and %v", c.name, shift, kept, c.shift, c.kept)
	}
}

// The eye stepping along the light keeps the depths of a level while they
// hold those it needs, so the map stays the same and its pages stay; once
// it steps past them the level takes them anew, around the eye.
@(test)
a_level_of_the_sun_keeps_its_depths_while_the_eye_steps_along_the_light :: proc(t: ^testing.T) {
	toward := Vec3{0.4, 1, 0.3}
	axis := -linalg.normalize(toward)
	low, high := Vec3{-50, -2, -50}, Vec3{50, 6, 50}
	held: [SHADOW_SLOTS]Shadow_Held
	eye := Vec3{0.013, 2, 0.017}
	plan :: proc(held: ^[SHADOW_SLOTS]Shadow_Held, toward, eye, low, high: Vec3) -> (wants: [SHADOW_SLOTS]Shadow_Want) {
		levels := shadow_sun_levels(&wants, toward, eye, {}, 3000, low, high, true, held[:SHADOW_SUN_LEVELS])
		for &h, k in held[:levels] {h = {m = wants[k].m, grid = wants[k].grid}}
		return
	}
	first := plan(&held, toward, eye, low, high)
	// Level 0, a metre wide: a step along the light is one of a metre.
	start := first[0]
	stepped, kept_step, taken := false, false, false
	for i in 1 ..= 12 {
		eye += axis * 0.75
		wants := plan(&held, toward, eye, low, high)
		w := wants[0]
		if w.grid.z != start.grid.z {stepped = true}
		shift, kept := shadow_level_moved({m = start.m, grid = start.grid}, w)
		if w.m.origin == start.m.origin && w.m.near == start.m.near && w.m.far == start.m.far {
			testing.expectf(t, kept && abs(shift.x) < SHADOW_MAP_PAGES && abs(shift.y) < SHADOW_MAP_PAGES, "step %d: the same depths keep the pages: shift %v", i, shift)
			kept_step ||= w.grid.z != start.grid.z
			continue
		}
		// Taken anew: they hold the eye's depths, past the slack each way.
		taken = true
		at := linalg.dot(eye - w.m.origin, axis)
		testing.expectf(t, w.m.near < at && at + SHADOW_SUN_FIRST < w.m.far, "step %d: the depths %v to %v hold the eye at %v", i, w.m.near, w.m.far, at)
		testing.expectf(t, w.m.forward == start.m.forward && w.m.right == start.m.right, "step %d: the sun did not turn", i)
		break
	}
	testing.expect(t, stepped && kept_step, "the eye stepped along the light at the depths held")
	testing.expect(t, taken, "the eye stepped past the depths of the level")
}

// The culls of a level of the sun find its casters for its square widened,
// and find them again only once it moves past that or takes other depths.
@(test)
a_level_of_the_sun_finds_its_casters_again_only_past_its_widened_square :: proc(t: ^testing.T) {
	m := Gpu_Shadow_Map{origin = {0, 4, 0}, right = {1, 0, 0}, up = {0, 0, -1}, forward = {0, -1, 0}, near = -3, far = 16, kind = SHADOW_MAP_ORTHOGRAPHIC, skip = -3, span = {-4, -4, 4, 4}, rect = {2, 0, SHADOW_MAP_SIDE, max(u32)}}
	found := shadow_reach_map(m)
	page := (m.span.z - m.span.x) / SHADOW_MAP_PAGES
	across :: proc(m: Gpu_Shadow_Map, pages, page: f32) -> Gpu_Shadow_Map {
		w := m
		w.span += {pages, 0, pages, 0} * page
		w.rect.y = u32(i32(pages)) % SHADOW_MAP_PAGES
		return w
	}
	deeper := m
	deeper.origin.y -= 4
	face := m
	face.kind, face.span = 0, {-1, -1, 1, 1}
	nudged := face
	nudged.span.x -= 0.01
	cases := []struct {
		name:  string,
		found: Gpu_Shadow_Map,
		m:     Gpu_Shadow_Map,
		holds: bool,
	}{
		{"the same", found, m, true},
		{"a page across", found, across(m, 1, page), true},
		{"within the widened square", found, across(m, f32(SHADOW_MAP_PAGES) * SHADOW_REACH_SLACK, page), true},
		{"past it", found, across(m, f32(SHADOW_MAP_PAGES) * SHADOW_REACH_SLACK + 1, page), false},
		{"other depths", found, deeper, false},
		{"a face of a light, the same", shadow_reach_map(face), face, true},
		{"a face of a light, changed", shadow_reach_map(face), nudged, false},
	}
	for c in cases {
		testing.expectf(t, shadow_reached_holds(c.found, c.m) == c.holds, "%s: holds %v", c.name, !c.holds)
	}
}
