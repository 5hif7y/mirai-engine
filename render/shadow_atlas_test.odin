package mirai_render

import "core:math"
import "core:math/linalg"
import "core:testing"
import "mirai:render/abi"
import mm "mirai:std/math"

@(test)
shadow_rounds_hold_across_readbacks_after_a_spike :: proc(t: ^testing.T) {
	r := new(Renderer)
	defer free(r)
	s := &r.scene
	s.cull_capacity[.Raster_Vertices], s.cull_capacity[.Raster_Triangles] = 100, 50
	for c in ([]struct {frame: u64, need: [2]u32, rounds: u32}{
		{0, {100, 50}, 1},
		{1, {300, 0}, abi.RASTER_ROUNDS},
		{2, {100, 50}, abi.RASTER_ROUNDS},
		{2, {}, abi.RASTER_ROUNDS},
		{5, {25, 20}, abi.RASTER_ROUNDS},
		{6, {100, 50}, 1},
		{7, {0, 51}, abi.RASTER_ROUNDS},
		{9, {101, 0}, abi.RASTER_ROUNDS},
		{13, {}, abi.RASTER_ROUNDS},
		{14, {}, 1},
		{15, {300, 150}, abi.RASTER_ROUNDS},
	}) {
		r.frame = c.frame
		shadow_atlas_feedback(r, c.need)
		testing.expect_value(t, shadow_atlas_rounds(r), c.rounds)
	}
	testing.expect_value(t, s.raster_shadow_wanted, [2]u32{300, 150})
	renderer_capacity_marks_set(r, {})
	testing.expect(t, s.raster_shadow_wanted == {} && shadow_atlas_rounds(r) == 1)
}

// The levels of the sun, as the frame plans them around an eye.
@(private = "file")
levels_around :: proc(toward, eye, origin: Vec3, far: f32 = 0, distance: f32 = 0) -> (maps: [SHADOW_SUN_LEVELS]Gpu_Shadow_Map, levels: int) {
	levels = shadow_sun_levels(maps[:], toward, eye, origin, far, distance, {-4000, -50, -4000}, {4000, 300, 4000}, true)
	return
}

// A level of the sun is a square twice as wide as the one before, around the
// eye, placed on a texel of its own: an eye that moves by less than a texel
// of a level leaves it where it is, or moves it by one whole texel, and by
// its texels the level holds the same places of the world from any origin
// the frame draws from. Its depths hold the scene, as far as the camera sees.
@(test)
the_levels_of_the_sun_lie_on_texels_of_the_world_around_the_eye :: proc(t: ^testing.T) {
	toward := Vec3{0.4, 1, 0.3}
	cases := []struct {
		name:        string,
		eye, origin: Vec3,
	}{
		{"at the origin", {0.013, 2, 0.017}, {}},
		{"a step away", {0.513, 2.2, -0.317}, {}},
		{"far from the origin", {1234.5, 40, -987.25}, {}},
		{"from another origin", {210.5, 40, 36.75}, {1024, 0, -1024}},
	}
	for c in cases {
		maps, levels := levels_around(toward, c.eye, c.origin)
		if !testing.expectf(t, levels == SHADOW_SUN_LEVELS, "%s: %d levels reach the scene", c.name, levels) {continue}
		for m, k in maps[:levels] {
			radius := SHADOW_SUN_FIRST * f32(u32(1) << u32(k))
			texel := 2 * radius / f32(abi.SHADOW_SUN_SIDE)
			testing.expectf(t, abs((m.span.z - m.span.x) - 2 * radius) < 1e-3 * radius && abs((m.span.w - m.span.y) - 2 * radius) < 1e-3 * radius, "%s, level %d: %v wide, not %v", c.name, k, m.span.z - m.span.x, 2 * radius)
			// Its corner on a texel of the world: the origin and the corner, on the axes of the light.
			for axis, i in ([2]Vec3{m.right, m.up}) {
				at := f64(linalg.dot(c.origin, axis)) + f64(linalg.dot(m.origin, axis)) + f64(m.span[i])
				steps := at / f64(texel)
				testing.expectf(t, abs(steps - math.round(steps)) < 0.02, "%s, level %d: its corner lies %v texels of the world along axis %d", c.name, k, steps, i)
			}
			// The eye within half a texel of its middle, and a sphere of its radius within its depths.
			local := Vec3{linalg.dot(c.eye - m.origin, m.right), linalg.dot(c.eye - m.origin, m.up), linalg.dot(c.eye - m.origin, m.forward)}
			middle := Vec2{0.5 * (m.span.x + m.span.z), 0.5 * (m.span.y + m.span.w)}
			testing.expectf(t, abs(local.x - middle.x) <= 0.51 * texel && abs(local.y - middle.y) <= 0.51 * texel, "%s, level %d: the eye lies %v from its middle, a texel is %v", c.name, k, local.xy - middle, texel)
			for i in 0 ..< 8 {
				corner := Vec3{4000 if i & 1 != 0 else -4000, 300 if i & 2 != 0 else -50, 4000 if i & 4 != 0 else -4000}
				z := linalg.dot(corner - m.origin, m.forward)
				testing.expectf(t, m.near < z && z < m.far, "%s, level %d: its depths %v to %v hold the corner of the scene at %v", c.name, k, m.near, m.far, z)
			}
			testing.expectf(t, m.rect.z == abi.SHADOW_SUN_SIDE && m.rect.x + m.rect.z <= abi.SHADOW_ATLAS && m.rect.y + m.rect.z <= abi.SHADOW_ATLAS_HEIGHT, "%s, level %d: its square of the atlas %v", c.name, k, m.rect)
		}
	}
	// The same eye in the world from two origins: the same places in the same texels.
	a, _ := levels_around(toward, {210.5, 40, 36.75}, {1024, 0, -1024})
	b, _ := levels_around(toward, {1234.5, 40, -987.25}, {})
	for m, k in a {
		n := b[k]
		shift := Vec3{1024, 0, -1024}
		corner_a := m.origin + m.right * m.span.x + m.up * m.span.y + shift
		corner_b := n.origin + n.right * n.span.x + n.up * n.span.y
		across := corner_a - corner_b
		across -= m.forward * linalg.dot(across, m.forward)
		testing.expectf(t, linalg.length(across) < 2e-3, "level %d: its corner lies %v apart from two origins", k, across)
	}
	// An eye that creeps: each level moves by whole texels of its own, never by less.
	still, _ := levels_around(toward, {0.013, 2, 0.017}, {})
	for step in 1 ..= 40 {
		crept, _ := levels_around(toward, Vec3{0.013, 2, 0.017} + Vec3{0.0031, 0, 0.0017} * f32(step), {})
		for m, k in crept {
			texel := 2 * SHADOW_SUN_FIRST * f32(u32(1) << u32(k)) / f32(abi.SHADOW_SUN_SIDE)
			moved := (m.span.xy - still[k].span.xy) / texel
			testing.expectf(t, abs(moved.x - math.round(moved.x)) < 0.02 && abs(moved.y - math.round(moved.y)) < 0.02, "step %d, level %d: it moved %v texels", step, k, moved)
		}
	}
	// A scene no farther than a level reaches takes no level past it.
	near: [SHADOW_SUN_LEVELS]Gpu_Shadow_Map
	count := shadow_sun_levels(near[:], toward, {0, 2, 0}, {}, 3000, 0, {-20, 0, -20}, {20, 6, 20}, true)
	testing.expectf(t, count >= 3 && count < SHADOW_SUN_LEVELS && SHADOW_SUN_FIRST * f32(u32(1) << u32(count - 1)) >= 20, "a scene 20 m around takes %d levels", count)
	// Nor does a view whose sun casts no farther: the last level holds that distance.
	for distance in ([]f32{64, 128, 256, 1024}) {
		capped, _ := levels_around(toward, {0.013, 2, 0.017}, {}, distance = distance)
		taken := 0
		for m in capped {if m.rect.z != 0 {taken += 1}}
		last := SHADOW_SUN_FIRST * f32(u32(1) << u32(max(taken, 1) - 1))
		testing.expectf(t, taken > 0 && last >= distance && last < 2 * distance, "a sun that casts %v m takes %d levels, the last %v m", distance, taken, last)
	}
}

@(test)
only_sun_levels_occupy_the_shadow_atlas :: proc(t: ^testing.T) {
	testing.expect_value(t, abi.SHADOW_ATLAS * abi.SHADOW_ATLAS_HEIGHT * 4, u32(48 << 20))
	testing.expect_value(t, abi.SHADOW_ATLAS * abi.SHADOW_ATLAS_HEIGHT, abi.SHADOW_SUN_MAPS * abi.SHADOW_SUN_SIDE * abi.SHADOW_SUN_SIDE)
}

@(test)
forward_blends_need_rays_only_for_reaching_lights_or_an_unmapped_sun :: proc(t: ^testing.T) {
	leaf := Gpu_Light_Node{power_reach = {1, 1, 1, 5}, flags = GPU_LIGHT_NODE_LEAF | 1 << GPU_LIGHT_NODE_COUNT_SHIFT}
	near := mm.Aabb{{4, -1, -1}, {6, 1, 1}}
	far := mm.Aabb{{6, -1, -1}, {8, 1, 1}}
	away := leaf
	away.center_radius.x = 20
	root := Gpu_Light_Node{power_reach = {2, 2, 2, 25}, flags = 2 << GPU_LIGHT_NODE_COUNT_SHIFT}
	outside := mm.Frustum{}
	outside.planes[.Left] = {{1, 0, 0}, -5.5}
	testing.expect(t, !shadowed_lights_reach({leaf}, outside, &near))
	for &c in ([]struct {tree: []Gpu_Light_Node, box: mm.Aabb, sun: f32, levels: u32, skip: bool}{
		{nil, near, 0, 0, true},
		{{LIGHT_NODE_NONE, leaf}, near, SUN_UNSHADOWED, 0, true},
		{{away, leaf}, near, 1, 0, false},
		{{away, leaf}, near, 1, 4, true},
		{{root, away, leaf}, near, 1, 4, false},
		{{root, away, leaf}, far, 1, 4, true},
		{{leaf}, near, 0, 0, false},
	}) {
		local := shadowed_lights_reach(c.tree, {}, &c.box)
		testing.expect_value(t, translucent_no_rays(local, c.sun, c.levels), c.skip)
	}
}

@(test)
forward_program_variants_keep_their_tracer_and_shadow_constants :: proc(t: ^testing.T) {
	r := new(Renderer)
	defer free(r)
	for rays in ([2]Pipeline_Rays{.Software, .Hardware}) {
		target := pipeline_slot(r, .Translucent, rays, {TRANSLUCENT_FRAG_NO_RAYS})
		desc, ok := pipeline_desc_of(r, target)
		testing.expect(t, ok)
		shader := Shader_Id.Translucent_Hw_Frag if rays == .Hardware else .Translucent_Frag
		testing.expect(t, desc.fragment == &r.shader_codes[shader])
		testing.expect(t, TRANSLUCENT_FRAG_NO_RAYS in desc.fragment_constants)
	}
}

@(test)
the_extruded_view_retains_offscreen_casters_only_along_the_sun :: proc(t: ^testing.T) {
	box := [6]Vec4{{1,0,0,1}, {-1,0,0,1}, {0,1,0,1}, {0,-1,0,1}, {0,0,1,1}, {0,0,-1,1}}
	for c in ([]struct {sun, point: Vec3, casts: bool}{
		{{1,1,0}, {0,0,0}, true},
		{{1,1,0}, {30,30,0}, true},
		{{1,1,0}, {30,28,0}, true},
		{{1,1,0}, {30,27,0}, false},
		{{1,1,0}, {-2,-2,0}, false},
		{{0,0,-1}, {0,0,-50}, true},
		{{0,0,-1}, {2,0,-50}, false},
		{{1,-1,1}, {20,-20,20}, true},
		{{1,-1,1}, {20,-20,4}, false},
	}) {
		planes: [12]Vec4
		count := shadow_caster_planes(box, c.sun, &planes)
		inside := true
		for p in planes[:count] {inside &&= linalg.dot(p.xyz, c.point) + p.w >= -1e-5}
		testing.expectf(t, inside == c.casts, "caster %v with %d planes", c, count)
	}
}

@(test)
sun_levels_have_ordered_depth_even_outside_the_camera_interval :: proc(t: ^testing.T) {
	maps: [SHADOW_SUN_LEVELS]Gpu_Shadow_Map
	for z in ([]f32{-100, -5, 0, 5, 100}) {
		n := shadow_sun_levels(maps[:], {0,0,1}, {}, {}, 10, 0, {-1,-1,z}, {1,1,z+1}, true)
		for m in maps[:n] {testing.expect(t, m.near < m.far && m.near >= -10 && m.far <= 10)}
	}
}

@(test)
a_raster_round_holds_its_share_of_the_whole_draw :: proc(t: ^testing.T) {
	for c in ([]struct {need, share: u32}{
		{0, 0}, {1, 1}, {3, 1}, {4, 2}, {12_000_000, 4_000_000}, {max(u32), CULL_MARK_MAX},
	}) {
		testing.expect_value(t, raster_round_share(c.need), c.share)
	}
}
