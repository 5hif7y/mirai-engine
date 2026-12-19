package mirai_render

import "mirai:render/abi"
import "mirai:rhi"

// The lists of the lights that cast no shadows (shaders/include/light_lists.slang):
// what the walks of their tree visit for the points of a cell, decided once
// for the cell, which each point then sums with no walk. The cells of a view
// are the tiles of its screen, LIGHT_LIST_TILE pixels a side, listed again
// each frame from the depths and the normals of their pixels
// (shaders/light_lists.comp.slang): a tile whose depths lie far apart is two
// cells, its near points and its far ones. A list is a block of
// Targets.light_lists, that many texels across and LIGHT_LIST_ROWS down, a
// word each: the near lists of the tiles, then their far lists, then a row of
// texels for each row of tiles with the depth each splits at.
//
// What a list holds does not depend on where its cell comes from: a list of a
// cell of the grid of the lights (light_grid.odin) takes the same fill over
// the box of its points and the same sum. Without Scene_State.tile_lists the
// views list no tile: their pixels take the lists of the cells of the grid,
// and the pass only sorts the tiles for direct_filter.comp.
LIGHT_LIST_TILE :: abi.LIGHT_LIST_TILE
LIGHT_LIST_ROWS :: abi.LIGHT_LIST_WORDS / LIGHT_LIST_TILE
#assert(LIGHT_LIST_ROWS * LIGHT_LIST_TILE == abi.LIGHT_LIST_WORDS)

// What the lists of a view held (Gpu_Cull_Stats.lists).
Light_List_Stats :: struct {
	cells:   u32, // with a point
	entries: u32, // of all their lists
	walked:  u32, // cells with more to list than a list holds, whose points walk the tree
	longest: u32, // the entries of the longest list
}

// Whether a frame has lights the lists hold: those without shadows of the
// scene, or those extensions write on the GPU (frame_dynamic_lights).
@(private)
lights_listed :: proc "contextless" (f: Gpu_Frame) -> bool {return f.shadowless_lights != 0 || f.dynamic_lights.x != 0}

// Lists the tiles of the view, after its G-buffer, and returns the lists for
// the pass that sums them; while no light is without shadows, none: no pass
// reads a list then. Without tile lists, those of the grid, and the pass
// runs only to sort the tiles (classify). False without memory for them.
@(private)
light_lists_record :: proc(p: ^Pass, classify: bool) -> (lists: rhi.Texture, ok: bool) {
	r, cmd, t := p.r, p.cmd, p.t
	if !lights_listed(p.frame) {return r.dummy_uint, true}
	tiled := r.scene.tile_lists
	lists = t.light_lists
	if !tiled {
		lists = r.scene.light_grid_lists if r.scene.light_grid.words > 0 else r.dummy_uint
		if !classify {return lists, true}
	}
	tiles := [2]u32{groups(t.width, LIGHT_LIST_TILE), groups(t.height, LIGHT_LIST_TILE)}
	if tiled {
		target(r, cmd, &t.light_lists, tiles.x * LIGHT_LIST_TILE, tiles.y * (2 * LIGHT_LIST_ROWS + 1), .R32_Uint, {.Sampled, .Storage}, "light lists", shared = true) or_return
		lists = t.light_lists
	}
	Params :: struct {tiles: [2]u32, classify, pad: u32}
	params := Params{tiles = tiles, classify = u32(classify)}
	rhi.cmd_timestamp(cmd, "light lists" if tiled else "direct classify")
	rhi.cmd_bind_pipeline(cmd, r.pipelines[.Light_Lists])
	set_params(cmd, &params)
	rhi.cmd_bind_texture(cmd, SLOT_PASS0, t.normal)
	rhi.cmd_bind_texture(cmd, SLOT_PASS1, t.linear_depth)
	if tiled {
		rhi.cmd_bind_texture(cmd, SLOT_PASS2, t.light_lists)
		rhi.cmd_bind_buffer(cmd, SLOT_PASS3, r.stats_buffer, atomic = true)
	}
	rhi.cmd_bind_buffer(cmd, SLOT_PASS4, t.direct_tiles)
	rhi.cmd_dispatch(cmd, groups(tiles.x, 8), groups(tiles.y, 8))
	return lists, true
}
