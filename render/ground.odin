package mirai_render

import "core:math"
import "mirai:render/abi"
import "mirai:rhi"

// The color of the ground (mirai_ground_color of mirai_material.slang): what
// stands on a terrain (grass, a path, a rock) reads the base color of the
// ground under it with one sample, instead of evaluating the material of the
// terrain again. A chunk of terrain is registered with the instance that draws
// it and the square of the world it covers (ground_chunk_set); the renderer
// bakes it once, and again when its revision changes: a point per sample of
// the chunk, found by a ray straight up from under the instance, evaluated by
// the stage of its program (points.odin) with the footprint of a sample, its
// base color kept in the texture of the slot of the chunk, with its levels.
// Where the ray meets no ground (a hole, past the edge of the mesh) the texel
// covers nothing and what reads it takes its own fallback.
//
// The chunks are those of one regular grid, each GROUND_TEXELS samples a side
// that share the samples of their edges with their neighbors: the texel of a
// sample is centered on it, so two chunks hold the same along the edge they
// share and a read never leaves its chunk. A table of GROUND_TABLE chunks a
// side names the texture of each baked chunk; a place of the world finds its
// chunk by arithmetic. A chunk covers every height, or a slab of them (a chunk
// of a cave, with others over and under it), and the slabs are of one height
// too: the table has a layer for the chunks of every height and one for each
// of GROUND_SLABS slabs, from the lowest. A place reads its slab, then the one
// under it, which what stands on that ground reaches out of, then the chunk of
// every height. The slots, the table and the texels of a bake are made when
// the first chunk is registered; a frame with nothing to bake records nothing.

GROUND_TEXELS :: abi.GROUND_TEXELS
GROUND_TABLE :: abi.GROUND_TABLE
GROUND_SLABS :: abi.GROUND_SLABS
@(private) GROUND_TABLE_ROWS :: GROUND_TABLE * (1 + GROUND_SLABS)
@(private) GROUND_EVERY :: min(i32) // the slab of the cell of a chunk of every height
GROUND_MIPS :: 5
GROUND_CHUNKS_MAX :: 64 // the most Settings.ground_chunks asks for
@(private) GROUND_LEVEL_TEXELS :: GROUND_TEXELS * GROUND_TEXELS * 341 / 256 // of the GROUND_MIPS levels of a chunk
GROUND_CHUNK_BYTES :: GROUND_LEVEL_TEXELS * 4 // GPU memory of a slot

// Where what a chunk covers starts, which tells it from the others of its world.
Ground_Place :: struct {
	low:    [3]f32, // of its first sample, in the world; y: the bottom of its slab, 0 for every height
	height: f32,    // metres up from there; 0: every height
}

Ground_Chunk :: struct {
	using place: Ground_Place,
	instance:    u32, // of the scene, by its descriptor: what draws the chunk, which the rays of its bake meet
	size:        f32, // metres from its first sample to its last, along x and along z
	revision:    u64, // another when what the chunk shows changed: it is baked again
}

@(private)
Ground_Slot :: struct {
	chunk:   Ground_Chunk,
	cell:    [3]i32, // of the chunk on the grid; y: its slab, or GROUND_EVERY
	used:    bool,
	stale:   bool, // its texture does not hold what the chunk shows now
	baked:   bool, // its texture holds a bake of the chunk: the table names it
	handle:  Texture_Handle,
	texture: rhi.Texture,
}

Ground :: struct {
	slots:        [GROUND_CHUNKS_MAX]Ground_Slot,
	made:         int,     // slots with a texture
	world:        u64,     // the world the chunks are of (scene_world)
	origin:       [3]f32,  // where the chunk of cell 0 starts, in the world
	size:         f32,     // of every chunk
	height:       f32,     // of every slab; 0 before the first
	low:          [3]i32,  // the cell of the first chunk of the table, and its first slab
	table:        rhi.Texture,
	table_handle: Texture_Handle,
	table_stale:  bool, // the table does not name the baked chunks
	staging:      rhi.Buffer, // the texels of the levels of a bake, a word each, level after level
}

// The cell of the grid a chunk is in; false off the grid.
@(private)
ground_cell :: proc "contextless" (g: ^Ground, place: Ground_Place) -> (cell: [3]i32, ok: bool) {
	at := (place.low - g.origin) / [3]f32{g.size, g.height, g.size}
	if place.height == 0 {at.y = 0}
	for axis in 0 ..< 3 {
		if !(abs(at[axis]) < 1e6) {return}
		cell[axis] = i32(math.round(at[axis]))
		if abs(at[axis] - f32(cell[axis])) >= 0.01 {return}
	}
	if place.height == 0 {cell.y = GROUND_EVERY}
	return cell, place.height == 0 || place.height == g.height
}

// Registers a chunk of the ground of a world, or changes the one registered
// where it is: it is baked in a frame after, and again when its revision is
// another. The chunks of another world go. False with an error for a chunk
// off the grid of those registered, and without one when the slots
// (Settings.ground_chunks) are taken: what reads the color there takes its
// fallback.
ground_chunk_set :: proc(r: ^Renderer, world: u64, chunk: Ground_Chunk) -> bool {
	g := &r.ground
	if world != g.world {
		for &slot in g.slots {slot.used, slot.baked = false, false}
		g.world, g.table_stale = world, true
	}
	held, slabs := false, false
	for slot in g.slots {held, slabs = held || slot.used, slabs || slot.used && slot.chunk.height > 0}
	if !held && chunk.size > 0 {g.origin.xz, g.size = chunk.low.xz, chunk.size}
	if !slabs && chunk.height > 0 {g.origin.y, g.height = chunk.low.y, chunk.height}
	cell, on_grid := ground_cell(g, chunk)
	if !on_grid || chunk.size != g.size {
		set_error(r, "ground color: the chunk at %v, %v m across and %v m high (0: every height), is off the grid of the chunks registered (%v m across and %v m high, from %v); register the chunks of one regular grid", chunk.low, chunk.size, chunk.height, g.size, g.height, g.origin)
		return false
	}
	free: ^Ground_Slot
	for &slot in g.slots[:min(int(r.settings.ground_chunks), GROUND_CHUNKS_MAX)] {
		if slot.used && slot.cell == cell {
			slot.stale ||= slot.chunk.revision != chunk.revision
			slot.chunk = chunk
			return true
		}
		if !slot.used && free == nil {free = &slot}
	}
	if free == nil {return false}
	free.chunk, free.cell, free.used, free.stale, free.baked = chunk, cell, true, true, false
	return true
}

// Lets go of the chunk of a world at a place; false without one.
ground_chunk_remove :: proc(r: ^Renderer, world: u64, place: Ground_Place) -> bool {
	g := &r.ground
	cell, on_grid := ground_cell(g, place)
	if world != g.world || !on_grid {return false}
	for &slot in g.slots {
		if !slot.used || slot.cell != cell {continue}
		slot.used, slot.baked, g.table_stale = false, false, true
		return true
	}
	return false
}

// Every chunk is baked again: what its programs give changed.
@(private)
ground_stale :: proc "contextless" (r: ^Renderer) {
	for &slot in r.ground.slots {slot.stale = true}
}

// Between frames, once a chunk is registered: the slots the settings ask for,
// the table and the texels of a bake. Without memory for them the chunks
// without a slot are not baked, and the error says so.
@(private)
ground_prepare :: proc(r: ^Renderer) {
	g := &r.ground
	wanted := 0
	for slot in g.slots {
		if slot.used {wanted = min(int(r.settings.ground_chunks), GROUND_CHUNKS_MAX)}
	}
	if wanted <= g.made {return}
	if g.staging == 0 {
		g.staging = rhi.buffer_create(r.device, {size = GROUND_LEVEL_TEXELS * size_of(u32), usage = {.Storage, .Transfer_Src}, name = "ground color bake"})
		if g.staging == 0 {
			set_error(r, "ground color: %s", rhi.device_error(r.device))
			return
		}
	}
	if g.table == 0 {
		g.table, g.table_handle = written_texture(r, GROUND_TABLE, GROUND_TABLE_ROWS, 1, .RGBA8_Unorm, "ground color table")
		if g.table == 0 {return}
	}
	for g.made < wanted {
		slot := &g.slots[g.made]
		slot.texture, slot.handle = written_texture(r, GROUND_TEXELS, GROUND_TEXELS, GROUND_MIPS, .RGBA8_Srgb, "ground color")
		if slot.texture == 0 {return}
		g.made += 1
	}
}

@(private)
ground_destroy :: proc(r: ^Renderer) {
	g := &r.ground
	for slot in g.slots[:g.made] {texture_remove(r, slot.handle)}
	if g.table != 0 {texture_remove(r, g.table_handle)}
	if g.staging != 0 {rhi.buffer_destroy(r.device, g.staging)}
	g^ = {}
}

// What a frame gives its shaders of the table (Gpu_Frame.ground, ground_slabs
// and ground_table): nothing while the world shown is not that of the chunks.
@(private)
ground_frame :: proc "contextless" (r: ^Renderer) -> (ground: [3]f32, slabs: Vec4, table: u32) {
	g := &r.ground
	if g.table == 0 || g.world != r.world_key {return}
	low: [3]f32
	for size, axis in ([3]f32{g.size, g.height, g.size}) {low[axis] = f32(f64(g.origin[axis]) + f64(g.low[axis]) * f64(size) - f64(r.origin[axis]))}
	if g.height > 0 {slabs = {low.y, 1 / g.height, 0, 0}}
	return {low.x, low.z, 1 / g.size}, slabs, texture_entry(int(g.table_handle) - 1)
}

// At the start of a frame, before its views: the table, when the baked chunks
// changed. It starts at the lowest cell of them; a chunk past its side has no
// entry.
@(private)
ground_table_record :: proc(r: ^Renderer, cmd: ^rhi.Command_List) -> bool {
	g := &r.ground
	if !g.table_stale || g.table == 0 {return true}
	t := rhi.frame_alloc(r.device, GROUND_TABLE * GROUND_TABLE_ROWS * 4, 16)
	if t.ptr == nil {
		set_error(r, "transient ring exhausted uploading the table of the color of the ground")
		return false
	}
	g.low = ground_table_fill(g, ([^][4]u8)(t.ptr)[:GROUND_TABLE * GROUND_TABLE_ROWS])
	rhi.cmd_copy_buffer_to_texture(cmd, t.buffer, t.offset, g.table)
	rhi.cmd_barrier_texture(cmd, g.table, .Shader_Read)
	g.table_stale = false
	return true
}

// The entries of the table, by chunk along x, then along z, then by layer, the
// one of every height and one for each slab: the place in the texture table of
// the texture of each baked chunk, in two bytes; 0 for none. low: the cell of
// its first chunk, and its first slab.
@(private)
ground_table_fill :: proc "contextless" (g: ^Ground, entries: [][4]u8) -> (low: [3]i32) {
	low = {max(i32), max(i32), max(i32)}
	for slot in g.slots[:g.made] {
		if !slot.used || !slot.baked {continue}
		low.x, low.z = min(low.x, slot.cell.x), min(low.z, slot.cell.z)
		if slot.cell.y != GROUND_EVERY {low.y = min(low.y, slot.cell.y)}
	}
	if low.y == max(i32) {low.y = 0}
	for &entry in entries {entry = {}}
	for slot in g.slots[:g.made] {
		if !slot.used || !slot.baked {continue}
		x, z, layer := slot.cell.x - low.x, slot.cell.z - low.z, i32(0)
		if slot.cell.y != GROUND_EVERY {layer = 1 + slot.cell.y - low.y}
		if x >= GROUND_TABLE || z >= GROUND_TABLE || layer > GROUND_SLABS {continue}
		index := texture_entry(int(slot.handle) - 1)
		entries[x + GROUND_TABLE * (z + GROUND_TABLE * layer)] = {u8(index), u8(index >> 8), 0, 0}
	}
	return
}

// Whether the stage of the points of every Surface program of the scene has
// its pipeline. While one is made its points read as the rows of their
// materials (points.odin), which a bake would keep: it waits.
@(private)
ground_programs_ready :: proc(r: ^Renderer) -> bool {
	m := &r.points
	for program in renderer_programs(r) {
		if program.domain != .Surface || program.id >= m.programs || !program_bit_has(&r.scene.active_opaque_programs, program.id) {continue}
		if points_pipeline(r, program) == 0 && m.codes[program.id] != nil {return false}
	}
	return true
}

// The slot whose chunk a frame bakes: one at most, the first that is stale and
// whose instance rays meet now, once the programs are ready.
@(private)
ground_bake_next :: proc(r: ^Renderer) -> ^Ground_Slot {
	g, s := &r.ground, &r.scene
	if g.world != r.world_key {return nil}
	for &slot in g.slots[:g.made] {
		if !slot.used || !slot.stale || int(slot.chunk.instance) >= len(s.instances) {continue}
		inst := &s.instances[slot.chunk.instance]
		mesh := inst.meta.x & INSTANCE_MESH_MASK
		if inst.meta.w & INSTANCE_FLAG_HIDDEN != 0 || mesh_pending(s, mesh) || inputs_queued(s, mesh) {continue}
		return &slot if ground_programs_ready(r) else nil
	}
	return nil
}

// With the first view of a frame, among what lights the world: the bake of
// one stale chunk (ground_bake.comp), its rays, the programs of what they
// found, its levels, and their texels into the texture of its slot.
@(private)
ground_bake :: proc(p: ^Pass) {
	r, cmd := p.r, p.cmd
	g := &r.ground
	slot := ground_bake_next(r)
	pipeline := pipeline_of(r, .Ground_Bake) if slot != nil else nil
	if pipeline == nil || pipeline^ == 0 {return}
	inst := &r.scene.instances[slot.chunk.instance]
	Params :: struct {resume, level, instance, pad0: u32, low: [2]f32, step, bottom, height: f32, pad1: [3]f32}
	params := Params {
		instance = slot.chunk.instance,
		low = {f32(f64(slot.chunk.low.x) - f64(r.origin.x)), f32(f64(slot.chunk.low.z) - f64(r.origin.z))},
		step = g.size / (GROUND_TEXELS - 1),
		bottom = inst.bounds_min.y - 1,
		height = inst.bounds_max.y - inst.bounds_min.y + 2,
	}
	rhi.cmd_timestamp(cmd, "ground color")
	mask := instance_opaque_program_mask(&r.scene, slot.chunk.instance)
	batch := points_begin(p, .Mask, &mask)
	rhi.cmd_bind_pipeline(cmd, pipeline^)
	set_params(cmd, &params)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS0, g.staging)
	points_bind(p)
	rhi.cmd_dispatch(cmd, groups(GROUND_TEXELS * GROUND_TEXELS, 32))
	points_rounds(p, batch, pipeline^, &params, 1, .Mask, &mask)
	for level in u32(1) ..< GROUND_MIPS {
		params.level = level
		set_params(cmd, &params)
		rhi.cmd_dispatch(cmd, groups((GROUND_TEXELS >> level) * (GROUND_TEXELS >> level), 32))
	}
	offset := u64(0)
	for level in u32(0) ..< GROUND_MIPS {
		rhi.cmd_copy_buffer_to_texture(cmd, g.staging, offset * size_of(u32), slot.texture, level)
		offset += u64(GROUND_TEXELS >> level) * u64(GROUND_TEXELS >> level)
	}
	rhi.cmd_barrier_texture(cmd, slot.texture, .Shader_Read)
	slot.stale = false
	if !slot.baked {slot.baked, g.table_stale = true, true}
}
