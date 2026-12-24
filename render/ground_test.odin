package mirai_render

import "core:testing"

// The chunks of the color of the ground are those of one regular grid, each in
// a slot by its cell: one off the grid is refused and says why, one past the
// slots is refused without an error, a revision that changes marks its chunk
// to be baked again and keeps what it shows, and another world starts over.
// Chunks of a slab of heights take a slot each over one square, beside that of
// every height, and are of slabs of one height on one lattice.
@(test)
ground_chunks_take_a_slot_by_their_cell_of_one_grid :: proc(t: ^testing.T) {
	r := new(Renderer);defer free(r)
	r.allocator = context.allocator
	r.settings.ground_chunks = 3
	g := &r.ground
	Step :: struct {
		world:    u64,
		place:    Ground_Place,
		size:     f32,
		revision: u64,
		remove:   bool,
		ok:       bool,
		error:    bool,
		used:     int,    // slots taken after it
		cell:     [3]i32, // of the chunk, when it is taken
		stale:    bool,   // whether its slot waits for a bake after it
	}
	steps := []Step {
		{place = {low = {100, 0, -50}}, size = 114.75, revision = 1, ok = true, used = 1, cell = {0, GROUND_EVERY, 0}, stale = true},
		{place = {low = {214.75, 0, -50}}, size = 114.75, revision = 1, ok = true, used = 2, cell = {1, GROUND_EVERY, 0}, stale = true},
		{place = {low = {100, 0, -164.75}}, size = 114.75, revision = 1, ok = true, used = 3, cell = {0, GROUND_EVERY, -1}, stale = true},
		// Baked since (below): the same revision leaves it, another asks for it again.
		{place = {low = {100, 0, -50}}, size = 114.75, revision = 1, ok = true, used = 3, cell = {0, GROUND_EVERY, 0}, stale = false},
		{place = {low = {100, 0, -50}}, size = 114.75, revision = 2, ok = true, used = 3, cell = {0, GROUND_EVERY, 0}, stale = true},
		// No slot is left.
		{place = {low = {329.5, 0, -50}}, size = 114.75, revision = 1, used = 3},
		// Off the grid: between two cells, and of another size.
		{place = {low = {150, 0, -50}}, size = 114.75, revision = 1, error = true, used = 3},
		{place = {low = {100, 0, -50}}, size = 57, revision = 1, error = true, used = 3},
		{place = {low = {100, 0, -50}}, size = 0, revision = 1, error = true, used = 3},
		{place = {low = {214.75, 0, -50}}, remove = true, ok = true, used = 2},
		{place = {low = {214.75, 0, -50}}, remove = true, used = 2},
		{place = {low = {329.5, 0, -50}}, size = 114.75, revision = 1, ok = true, used = 3, cell = {2, GROUND_EVERY, 0}, stale = true},
		// Another world: its grid is its own.
		{world = 7, place = {low = {3, 0, 3}}, size = 10, revision = 1, ok = true, used = 1, cell = {0, GROUND_EVERY, 0}, stale = true},
		{world = 7, place = {low = {-17, 0, 23}}, size = 10, revision = 1, ok = true, used = 2, cell = {-2, GROUND_EVERY, 2}, stale = true},
		// The floor and the ceiling of a cave over one square, and the ground of every height over it.
		{world = 9, place = {low = {0, -24, 0}, height = 8}, size = 16, revision = 1, ok = true, used = 1, cell = {0, 0, 0}, stale = true},
		{world = 9, place = {low = {0, -16, 0}, height = 8}, size = 16, revision = 1, ok = true, used = 2, cell = {0, 1, 0}, stale = true},
		{world = 9, place = {low = {0, 0, 0}}, size = 16, revision = 1, ok = true, used = 3, cell = {0, GROUND_EVERY, 0}, stale = true},
		{world = 9, place = {low = {0, -16, 0}, height = 8}, size = 16, revision = 2, ok = true, used = 3, cell = {0, 1, 0}, stale = true},
		// Between two slabs, and of another height.
		{world = 9, place = {low = {0, -20, 0}, height = 8}, size = 16, revision = 1, error = true, used = 3},
		{world = 9, place = {low = {0, -16, 0}, height = 16}, size = 16, revision = 1, error = true, used = 3},
		{world = 9, place = {low = {0, -16, 0}, height = 8}, remove = true, ok = true, used = 2},
		{world = 9, place = {low = {0, -16, 0}, height = 8}, remove = true, used = 2},
	}
	for step, i in steps {
		r.error = ""
		if i == 3 {for &slot in g.slots {slot.stale, slot.baked = false, slot.used}}
		ok := ground_chunk_remove(r, step.world, step.place) if step.remove else ground_chunk_set(r, step.world, {place = step.place, instance = u32(i), size = step.size, revision = step.revision})
		testing.expectf(t, ok == step.ok, "step %d: %v", i, ok)
		testing.expectf(t, (r.error != "") == step.error, "step %d: error %q", i, r.error)
		used := 0
		found: ^Ground_Slot
		for &slot in g.slots {
			if !slot.used {continue}
			used += 1
			if cell, on_grid := ground_cell(g, step.place); on_grid && cell == slot.cell {found = &slot}
		}
		testing.expectf(t, used == step.used, "step %d: %d slots taken", i, used)
		if step.remove || !step.ok {continue}
		if !testing.expectf(t, found != nil, "step %d: its chunk has a slot", i) {continue}
		testing.expectf(t, found.cell == step.cell && found.stale == step.stale && found.chunk.instance == u32(i), "step %d: %v", i, found^)
		// What it showed stays until it is baked again.
		if i == 4 {testing.expect(t, found.baked)}
	}
}

// The table names the texture of each baked chunk at its cell from the lowest
// one, and nothing for a chunk that waits for its bake or is past its side;
// the frame gives where its first chunk starts relative to the origin.
@(test)
the_table_of_the_ground_names_the_baked_chunks_from_the_lowest_cell :: proc(t: ^testing.T) {
	r := new(Renderer);defer free(r)
	r.allocator = context.allocator
	r.settings.ground_chunks = 8
	g := &r.ground
	places := []Ground_Place{{{0, 0, 0}, 0}, {{-20, 0, 10}, 0}, {{10, 0, -30}, 0}, {{10, 0, 0}, 0}, {{3090, 0, 0}, 0}, {{0, 6, 0}, 5}, {{0, -4, 0}, 5}, {{0, 41, 0}, 5}}
	for place, i in places {testing.expect(t, ground_chunk_set(r, 0, {place = place, instance = u32(i), size = 10, revision = 1}))}
	g.made = len(places)
	for &slot, i in g.slots[:g.made] {slot.handle, slot.baked = Texture_Handle(300 + i), i != 3}
	entries: [GROUND_TABLE * GROUND_TABLE_ROWS][4]u8
	g.low = ground_table_fill(g, entries[:])
	testing.expect_value(t, g.low, [3]i32{-2, -2, -3})
	named := 0
	for entry, at in entries {
		index := u32(entry[0]) | u32(entry[1]) << 8
		if index == 0 {continue}
		named += 1
		layer := i32(at / (GROUND_TABLE * GROUND_TABLE))
		cell := [3]i32{i32(at % GROUND_TABLE), layer - 1, i32(at / GROUND_TABLE % GROUND_TABLE)} + g.low
		if layer == 0 {cell.y = GROUND_EVERY}
		slot: ^Ground_Slot
		for &each in g.slots[:g.made] {if each.cell == cell {slot = &each}}
		testing.expectf(t, slot != nil && slot.baked && index == texture_entry(int(slot.handle) - 1), "entry %d names %d", at, index)
	}
	// The one that waits for its bake, the one 311 chunks away and the one nine slabs up have none.
	testing.expect_value(t, named, 5)
	_, _, none := ground_frame(r)
	testing.expect_value(t, none, 0)
	g.table, g.table_handle = 1, 9
	r.origin = {1024, 512, -2048}
	ground, slabs, table := ground_frame(r)
	testing.expect_value(t, ground, [3]f32{-20 - 1024, -30 + 2048, 0.1})
	testing.expect_value(t, slabs, Vec4{-4 - 512, 0.2, 0, 0})
	testing.expect_value(t, table, texture_entry(8))
	// Another world is shown: its ground has no color.
	r.world_key = 5
	_, _, table = ground_frame(r)
	testing.expect_value(t, table, 0)
}
