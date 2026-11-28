package rhi

import "base:intrinsics"
import "base:runtime"
import "core:os"
import "core:slice"
import "core:sync"
import "core:time"
import "mirai:std/base"
import "mirai:std/serial"

// The compiled pipelines of a device kept across runs: one driver blob per
// pipeline, under a key of what the pipeline compiles. Every process that names
// the same file shares it (the editor and the players of an engine checkout
// all of its projects), so a write keeps the pipelines used last, those of this
// run first, while they fit in the limit: pipelines of shaders that changed and
// of projects no longer played age out by bytes. The file belongs to one device
// and driver; that of another is discarded whole, as is a file whose layout does
// not read back exactly.
//
// A driver puts in the blob of each pipeline what all of them share (NVIDIA a
// dictionary of megabytes), so blobs are kept as chunks cut by their content,
// each stored once: the same bytes give the same chunks wherever they sit. A
// chunk read from the file is checked against its hash when a pipeline first
// takes it, not when the file is read, which would hash a hundred megabytes
// before the device is made; a pipeline with a chunk that does not check is
// dropped and compiled again.
//
// The file is written while the run adds to it, so a run that crashes, is
// killed or loses its device keeps what it compiled; each write takes in what
// another process wrote there meanwhile. The procedures take Pipeline_Store.lock
// themselves; a write holds it only to lay out the file, never while it copies
// the bytes or writes them, so the threads that compile go on meanwhile.
PIPELINE_STORE_MAGIC :: u32(0x5350_494d) // "MIPS"
PIPELINE_STORE_VERSION :: u32(3)
PIPELINE_STORE_BYTES :: 256 << 20    // the most a store file holds, and the chunks a run adds in memory
PIPELINE_STORE_READ_BYTES :: 1 << 30 // the largest file read: one past the limit, written with a larger one, is cut to it on the next write
PIPELINE_STORE_SAVE_SHARE :: 8       // the file is written once the compiling it would keep took this many times its last write
PIPELINE_CHUNK_MIN :: 2 << 10
PIPELINE_CHUNK_MAX :: 64 << 10
PIPELINE_CHUNK_BITS :: 13            // a cut after PIPELINE_CHUNK_MIN has 1 chance in 2^13 per byte

// What a driver blob is valid for: the device, its driver, and the cache UUID
// the driver gives its blobs.
Pipeline_Device :: struct {
	vendor, device, driver: u32,
	uuid:                   [16]u8,
}

Pipeline_Chunk :: struct {
	id:       [2]u64, // base.hash128 of data
	data:     []u8,   // nil once no entry holds it
	refs:     int,    // entries that hold it
	owned:    bool,   // data was allocated for it; else it points into Pipeline_Store.file
	verified: bool,   // data hashes to id: a chunk of the file is checked when an entry first takes it
}

Pipeline_Entry :: struct {
	key:    u64,
	chunks: []u32, // indices into Pipeline_Store.chunks, in the order of the blob
	size:   int,   // bytes of the blob
	last:   i64,   // when a run last used it, in Unix nanoseconds, as the file says
	used:   u64,   // when this run used it, counted in uses of the store; 0 = not used
}

Pipeline_Store :: struct {
	device:    Pipeline_Device,
	limit:     int, // the most bytes of the file, and of the chunks this run adds
	file:      []u8,
	chunks:    [dynamic]Pipeline_Chunk,
	by_id:     base.Hash_Map(u32), // id[0] of a chunk that holds data -> its index
	entries:   [dynamic]Pipeline_Entry,
	owned:     int, // bytes of the chunks this run added
	unsaved:   time.Duration, // what the driver took to compile the pipelines added since the file was written
	save_cost: time.Duration, // what the last write of the file took; before one, what reading it took
	uses:      u64,
	gear:      [256]u64, // the value of each byte in the rolling hash that cuts chunks
	lock:      sync.Mutex, // pipelines are created on several threads
	saving:    bool,       // a thread writes the file; another that would skips
	writing:   bool,       // a write copies the bytes of chunks outside the lock: those released wait in retired
	retired:   [dynamic][]u8,
	stamp:     [2]i64,     // modification time and size of the file as this store last read or wrote it
	allocator: runtime.Allocator,
}

@(private = "file")
STORE_HEADER :: 48
@(private = "file")
CHUNK_HEADER :: 24
@(private = "file")
ENTRY_HEADER :: 20

pipeline_store_init :: proc(s: ^Pipeline_Store, device: Pipeline_Device, limit := PIPELINE_STORE_BYTES, allocator := context.allocator) {
	s^ = {device = device, limit = limit, allocator = allocator}
	s.chunks.allocator = allocator
	s.entries.allocator = allocator
	s.retired.allocator = allocator
	for &g, i in s.gear {g = base.hash_u64(u64(i) + 1)}
}

pipeline_store_destroy :: proc(s: ^Pipeline_Store) {
	pipeline_store_clear(s)
	delete(s.retired)
	delete(s.file, s.allocator)
	s^ = {}
}

@(private = "file")
pipeline_store_clear :: proc(s: ^Pipeline_Store) {
	for c in s.chunks {if c.owned {delete(c.data, s.allocator)}}
	for e in s.entries {delete(e.chunks, s.allocator)}
	for r in s.retired {delete(r, s.allocator)}
	clear(&s.retired)
	delete(s.chunks)
	delete(s.entries)
	base.hash_map_destroy(&s.by_id)
	s.chunks, s.entries, s.owned, s.unsaved, s.save_cost = {}, {}, 0, 0, 0
	s.chunks.allocator = s.allocator
	s.entries.allocator = s.allocator
}

// Reads the store of path, after removing what processes that ended left of
// their writes. A file that is missing, of another device or version, or whose
// layout does not read back exactly leaves the store empty: the next save
// replaces it. Says which of those it found.
pipeline_store_load :: proc(s: ^Pipeline_Store, path: string) -> Pipeline_Store_State {
	serial.file_remove_stale(path)
	start := time.tick_now()
	stamp := pipeline_file_stamp(path, s.allocator)
	data, error := serial.file_read(path, s.allocator, limit = PIPELINE_STORE_READ_BYTES)
	sync.guard(&s.lock)
	s.stamp = stamp
	if error != .None || data == nil {return .Missing if stamp == {} else .Unreadable}
	state := pipeline_store_decode(s, data)
	if state != .Read {delete(data, s.allocator)}
	s.save_cost = time.tick_since(start)
	return state
}

@(private = "file")
pipeline_file_stamp :: proc(path: string, allocator: runtime.Allocator) -> [2]i64 {
	info, error := os.stat(path, allocator)
	if error != nil {return {}}
	defer os.file_info_delete(info, allocator)
	return {time.to_unix_nanoseconds(info.modification_time), info.size}
}

// Takes data as the file of the store when it is valid for its device.
@(private = "file")
pipeline_store_decode :: proc(s: ^Pipeline_Store, data: []u8) -> Pipeline_Store_State {
	if len(data) < STORE_HEADER {return .Unreadable}
	if store_read_u32(data, 0) != PIPELINE_STORE_MAGIC || store_read_u32(data, 4) != PIPELINE_STORE_VERSION {return .Unreadable}
	device := Pipeline_Device{vendor = store_read_u32(data, 8), device = store_read_u32(data, 12), driver = store_read_u32(data, 16)}
	copy(device.uuid[:], data[32:48])
	if device != s.device {return .Other_Device}
	chunk_count, entry_count := int(store_read_u32(data, 20)), int(store_read_u32(data, 24))
	if chunk_count > (len(data) - STORE_HEADER) / CHUNK_HEADER || entry_count > (len(data) - STORE_HEADER) / ENTRY_HEADER {return .Unreadable}
	pipeline_store_clear(s)
	if !pipeline_store_decode_into(s, data, chunk_count, entry_count) {pipeline_store_clear(s); return .Unreadable}
	delete(s.file, s.allocator)
	s.file = data
	return .Read
}

@(private = "file")
pipeline_store_decode_into :: proc(s: ^Pipeline_Store, data: []u8, chunk_count, entry_count: int) -> bool {
	if reserve(&s.chunks, chunk_count) != nil || reserve(&s.entries, entry_count) != nil {return false}
	if !base.hash_map_init(&s.by_id, max(chunk_count, 1), s.allocator) {return false}
	at := STORE_HEADER
	for _ in 0 ..< chunk_count {
		if len(data) - at < CHUNK_HEADER {return false}
		id := [2]u64{store_read_u64(data, at), store_read_u64(data, at + 8)}
		size := int(store_read_u32(data, at + 16))
		at += CHUNK_HEADER
		if size == 0 || size > PIPELINE_CHUNK_MAX || size > len(data) - at {return false}
		chunk := data[at:][:size]
		at += size
		if base.hash_map_contains(&s.by_id, id[0]) || !base.hash_map_set(&s.by_id, id[0], u32(len(s.chunks))) {return false}
		append(&s.chunks, Pipeline_Chunk{id = id, data = chunk})
	}
	for _ in 0 ..< entry_count {
		if len(data) - at < ENTRY_HEADER {return false}
		key, last, count := store_read_u64(data, at), i64(store_read_u64(data, at + 8)), int(store_read_u32(data, at + 16))
		at += ENTRY_HEADER
		if count == 0 || count > (len(data) - at) / 4 || pipeline_store_index(s, key) >= 0 {return false}
		chunks, error := make([]u32, count, s.allocator)
		if error != nil {return false}
		size := 0
		for &c in chunks {
			c = store_read_u32(data, at)
			at += 4
			if int(c) >= len(s.chunks) {delete(chunks, s.allocator); return false}
			size += len(s.chunks[c].data)
		}
		for c in chunks {s.chunks[c].refs += 1}
		append(&s.entries, Pipeline_Entry{key = key, chunks = chunks, size = size, last = last})
	}
	if at != len(data) {return false}
	for c in s.chunks {if c.refs == 0 {return false}}
	return true
}

@(private = "file")
pipeline_store_index :: proc(s: ^Pipeline_Store, key: u64) -> int {
	for e, i in s.entries {if e.key == key {return i}}
	return -1
}

// A copy of the blob of key, in allocator, marked as used by this run; nil
// without one, without memory, or when a chunk of it read from the file does
// not match its hash: then the entry is dropped and the pipeline compiles again.
pipeline_store_find :: proc(s: ^Pipeline_Store, key: u64, allocator := context.allocator) -> []u8 {
	sync.guard(&s.lock)
	return pipeline_store_take(s, key, allocator)
}

@(private = "file")
pipeline_store_take :: proc(s: ^Pipeline_Store, key: u64, allocator: runtime.Allocator) -> []u8 {
	i := pipeline_store_index(s, key)
	if i < 0 {return nil}
	for c in s.entries[i].chunks {
		chunk := &s.chunks[c]
		if chunk.verified {continue}
		if base.hash128(chunk.data) != chunk.id {
			// The entries that share it fail when they are taken; a blob put with
			// the bytes it should have makes a chunk of its own.
			if found, exists := base.hash_map_get(&s.by_id, chunk.id[0]); exists && found == c {base.hash_map_remove(&s.by_id, chunk.id[0])}
			pipeline_store_drop(s, i)
			return nil
		}
		chunk.verified = true
	}
	e := &s.entries[i]
	blob, error := make([]u8, e.size, allocator)
	if error != nil {return nil}
	at := 0
	for c in e.chunks {at += copy(blob[at:], s.chunks[c].data)}
	s.uses += 1
	e.used = s.uses
	return blob
}

// The length of the chunk data starts with: where the rolling hash of the last
// 64 bytes has its top PIPELINE_CHUNK_BITS clear, between PIPELINE_CHUNK_MIN
// and PIPELINE_CHUNK_MAX.
pipeline_chunk_length :: proc(gear: ^[256]u64, data: []u8) -> int {
	end := min(len(data), PIPELINE_CHUNK_MAX)
	if end <= PIPELINE_CHUNK_MIN {return end}
	h: u64
	for i in max(PIPELINE_CHUNK_MIN - 64, 0) ..< end {
		h = h << 1 + gear[data[i]]
		if i + 1 >= PIPELINE_CHUNK_MIN && h >> (64 - PIPELINE_CHUNK_BITS) == 0 {return i + 1}
	}
	return end
}

// Keeps a copy of data, the blob of this run for key. Past the limit the
// pipelines this run used longest ago go first; a blob that does not fit at all
// is not kept. took: what the driver took to compile it. due: what was added
// since the file was written took long enough to call for pipeline_store_save,
// so a process that ends without device_destroy loses little compiling.
pipeline_store_put :: proc(s: ^Pipeline_Store, key: u64, data: []u8, took: time.Duration = 0) -> (due: bool) {
	return pipeline_store_insert(s, key, data, 0, took)
}

@(private = "file")
Pipeline_Cut :: struct {
	length: int,
	id:     [2]u64,
}

// pipeline_store_put of a blob with last: 0 for one of this run, else when the
// run of another process used it, which leaves an entry this run has as it is.
// Cutting and hashing run before the lock: they read only data and the gear.
@(private = "file")
pipeline_store_insert :: proc(s: ^Pipeline_Store, key: u64, data: []u8, last: i64, took: time.Duration) -> (due: bool) {
	if len(data) == 0 || len(data) > s.limit {return}
	cuts := make([dynamic]Pipeline_Cut, s.allocator)
	defer delete(cuts)
	for at := 0; at < len(data); {
		length := pipeline_chunk_length(&s.gear, data[at:])
		if _, error := append(&cuts, Pipeline_Cut{length, base.hash128(data[at:][:length])}); error != nil {return}
		at += length
	}
	sync.guard(&s.lock)
	if i := pipeline_store_index(s, key); i >= 0 {
		if last != 0 {return}
		pipeline_store_drop(s, i)
	}
	if last != 0 && s.owned + len(data) > s.limit {return}
	for s.owned + len(data) > s.limit {
		oldest := -1
		for e, i in s.entries {
			if !pipeline_store_owns(s, e) {continue}
			if oldest < 0 {oldest = i; continue}
			best := s.entries[oldest]
			if (e.used == 0) != (best.used == 0) {
				if e.used == 0 {oldest = i}
			} else if e.used == 0 {
				if e.last < best.last {oldest = i}
			} else if e.used < best.used {
				oldest = i
			}
		}
		if oldest < 0 {break}
		pipeline_store_drop(s, oldest)
	}
	chunks, error := make([]u32, len(cuts), s.allocator)
	if error != nil {return}
	at := 0
	for cut, n in cuts {
		index, ok := pipeline_store_chunk(s, data[at:][:cut.length], cut.id)
		if !ok {
			for taken in chunks[:n] {pipeline_store_release(s, taken)}
			delete(chunks, s.allocator)
			return
		}
		chunks[n] = index
		at += cut.length
	}
	used: u64
	if last == 0 {s.uses += 1; used = s.uses}
	if _, append_error := append(&s.entries, Pipeline_Entry{key = key, chunks = chunks, size = len(data), last = last, used = used}); append_error != nil {
		for c in chunks {pipeline_store_release(s, c)}
		delete(chunks, s.allocator)
		return
	}
	s.unsaved += took
	return s.unsaved > s.save_cost * PIPELINE_STORE_SAVE_SHARE
}

@(private = "file")
pipeline_store_owns :: proc(s: ^Pipeline_Store, e: Pipeline_Entry) -> bool {
	for c in e.chunks {if s.chunks[c].owned {return true}}
	return false
}

// The index of a chunk with those bytes, whose hash is id, held once more: the
// one the store has, or a copy. A chunk of the file with the same id is
// compared byte for byte, which checks it. Not ok without memory.
@(private = "file")
pipeline_store_chunk :: proc(s: ^Pipeline_Store, bytes: []u8, id: [2]u64) -> (index: u32, ok: bool) {
	if found, exists := base.hash_map_get(&s.by_id, id[0]); exists && s.chunks[found].id == id {
		chunk := &s.chunks[found]
		if chunk.verified || string(chunk.data) == string(bytes) {
			chunk.verified = true
			chunk.refs += 1
			return found, true
		}
		base.hash_map_remove(&s.by_id, id[0])
	}
	if s.by_id.keys == nil {
		if !base.hash_map_init(&s.by_id, 64, s.allocator) {return 0, false}
	} else if s.by_id.count >= s.by_id.capacity && !base.hash_map_grow(&s.by_id, 2 * s.by_id.capacity) {return 0, false}
	data, error := make([]u8, len(bytes), s.allocator)
	if error != nil {return 0, false}
	copy(data, bytes)
	index = u32(len(s.chunks))
	if _, append_error := append(&s.chunks, Pipeline_Chunk{id = id, data = data, refs = 1, owned = true, verified = true}); append_error != nil {
		delete(data, s.allocator)
		return 0, false
	}
	// Another chunk with the same id[0] keeps the slot: this one is only not shared.
	if !base.hash_map_contains(&s.by_id, id[0]) {base.hash_map_set(&s.by_id, id[0], index)}
	s.owned += len(data)
	return index, true
}

@(private = "file")
pipeline_store_release :: proc(s: ^Pipeline_Store, index: u32) {
	c := &s.chunks[index]
	c.refs -= 1
	if c.refs > 0 {return}
	if found, exists := base.hash_map_get(&s.by_id, c.id[0]); exists && found == index {base.hash_map_remove(&s.by_id, c.id[0])}
	if c.owned {
		s.owned -= len(c.data)
		// A write may be copying it; without memory to wait in retired it is left, never freed under the write.
		if !s.writing {delete(c.data, s.allocator)} else {append(&s.retired, c.data)}
	}
	c.data, c.owned = nil, false
}

@(private = "file")
pipeline_store_drop :: proc(s: ^Pipeline_Store, i: int) {
	e := s.entries[i]
	for c in e.chunks {pipeline_store_release(s, c)}
	delete(e.chunks, s.allocator)
	unordered_remove(&s.entries, i)
}

// What the next file holds, laid out under the lock in temporary memory: its
// chunks in file order, and its entries with the indices of those chunks and
// the time each was last used.
@(private = "file")
Pipeline_Layout :: struct {
	size:    int,
	chunks:  []Pipeline_Chunk,
	entries: []Pipeline_Entry,
}

// The entries this run used, the last used first, then those of earlier runs
// and of other processes, the last used first, while they fit in s.limit, each
// chunk once. Those this run used are written as used at now, a nanosecond
// apart in that order, so the next run keeps it.
@(private = "file")
pipeline_store_layout :: proc(s: ^Pipeline_Store, now: i64) -> (layout: Pipeline_Layout, ok: bool) {
	order, order_error := make([]Pipeline_Entry, len(s.entries), context.temp_allocator)
	// The index in the file of each chunk that goes in it, plus one; 0: it does not.
	placed, placed_error := make([]u32, len(s.chunks), context.temp_allocator)
	if order_error != nil || placed_error != nil {return}
	copy(order, s.entries[:])
	slice.sort_by(order, proc(a, b: Pipeline_Entry) -> bool {
		if (a.used != 0) != (b.used != 0) {return a.used != 0}
		return a.used > b.used if a.used != 0 else a.last > b.last
	})
	layout.size = STORE_HEADER
	chunk_count, kept := 0, 0
	for e in order {
		cost := ENTRY_HEADER + 4 * len(e.chunks)
		for c, n in e.chunks {
			if placed[c] != 0 || slice.contains(e.chunks[:n], c) {continue}
			cost += CHUNK_HEADER + len(s.chunks[c].data)
		}
		if cost > s.limit - layout.size {continue}
		for c in e.chunks {
			if placed[c] == 0 {chunk_count += 1; placed[c] = u32(chunk_count)}
		}
		layout.size += cost
		order[kept] = e
		kept += 1
	}
	chunks, chunks_error := make([]Pipeline_Chunk, chunk_count, context.temp_allocator)
	if chunks_error != nil {return}
	for p, c in placed {if p != 0 {chunks[p - 1] = s.chunks[c]}}
	layout.chunks, layout.entries = chunks, order[:kept]
	for &e, rank in layout.entries {
		indices, error := make([]u32, len(e.chunks), context.temp_allocator)
		if error != nil {return}
		for c, n in e.chunks {indices[n] = placed[c] - 1}
		e.chunks = indices
		if e.used != 0 {e.last = now - i64(rank)}
	}
	return layout, true
}

// The bytes of a layout, in allocator; nil when nothing goes in the file. Not
// ok without memory.
@(private = "file")
pipeline_store_encode :: proc(s: ^Pipeline_Store, layout: Pipeline_Layout, allocator: runtime.Allocator) -> (out: []u8, ok: bool) {
	if len(layout.entries) == 0 {return nil, true}
	error: runtime.Allocator_Error
	out, error = make([]u8, layout.size, allocator)
	if error != nil {return nil, false}
	store_write_u32(out, 0, PIPELINE_STORE_MAGIC)
	store_write_u32(out, 4, PIPELINE_STORE_VERSION)
	store_write_u32(out, 8, s.device.vendor)
	store_write_u32(out, 12, s.device.device)
	store_write_u32(out, 16, s.device.driver)
	store_write_u32(out, 20, u32(len(layout.chunks)))
	store_write_u32(out, 24, u32(len(layout.entries)))
	copy(out[32:48], s.device.uuid[:])
	at := STORE_HEADER
	for chunk in layout.chunks {
		store_write_u64(out, at, chunk.id[0])
		store_write_u64(out, at + 8, chunk.id[1])
		store_write_u32(out, at + 16, u32(len(chunk.data)))
		copy(out[at + CHUNK_HEADER:], chunk.data)
		at += CHUNK_HEADER + len(chunk.data)
	}
	for e in layout.entries {
		store_write_u64(out, at, e.key)
		store_write_u64(out, at + 8, u64(e.last))
		store_write_u32(out, at + 16, u32(len(e.chunks)))
		at += ENTRY_HEADER
		for c in e.chunks {store_write_u32(out, at, c); at += 4}
	}
	return out, true
}

// Replaces the file of path with the entries pipeline_store_layout keeps, in
// one rename; with nothing to keep it removes it. The entries another process
// wrote to the file since this store read or wrote it are taken in first, as
// of other runs, while this run's additions leave room. One save runs at a
// time, and one asked meanwhile is skipped: false.
pipeline_store_save :: proc(s: ^Pipeline_Store, path: string) -> bool {
	if _, first := sync.atomic_compare_exchange_strong(&s.saving, false, true); !first {return false}
	defer sync.atomic_store(&s.saving, false)
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	start := time.tick_now()
	if stamp := pipeline_file_stamp(path, s.allocator); stamp != s.stamp && stamp != {} {pipeline_store_merge(s, path)}
	sync.lock(&s.lock)
	layout, ok := pipeline_store_layout(s, time.to_unix_nanoseconds(time.now()))
	s.unsaved = 0
	s.writing = ok
	sync.unlock(&s.lock)
	data: []u8
	if ok {data, ok = pipeline_store_encode(s, layout, s.allocator)}
	defer delete(data, s.allocator)
	sync.lock(&s.lock)
	s.writing = false
	for r in s.retired {delete(r, s.allocator)}
	clear(&s.retired)
	sync.unlock(&s.lock)
	if !ok {return false}
	if data == nil {
		removed := os.remove(path) == nil || !os.exists(path)
		if removed {s.stamp = {}}
		return removed
	}
	if serial.file_write_atomic(path, data) != .None {return false}
	s.stamp = pipeline_file_stamp(path, s.allocator)
	sync.lock(&s.lock)
	s.save_cost = time.tick_since(start)
	sync.unlock(&s.lock)
	return true
}

// Takes in the entries of the file of path that s does not have, in the order
// the file keeps them, while this run's additions leave room.
@(private = "file")
pipeline_store_merge :: proc(s: ^Pipeline_Store, path: string) {
	theirs: Pipeline_Store
	pipeline_store_init(&theirs, s.device, s.limit, s.allocator)
	defer pipeline_store_destroy(&theirs)
	if pipeline_store_load(&theirs, path) != .Read {return}
	order, error := slice.clone(theirs.entries[:], context.temp_allocator)
	if error != nil {return}
	for e in order {
		sync.lock(&s.lock)
		taken := pipeline_store_index(s, e.key) >= 0 || s.owned + e.size > s.limit
		sync.unlock(&s.lock)
		if taken {continue}
		blob := pipeline_store_take(&theirs, e.key, s.allocator)
		if blob == nil {continue}
		pipeline_store_insert(s, e.key, blob, max(e.last, 1), 0)
		delete(blob, s.allocator)
	}
}

// The keys of pipelines: what the driver compiles of them, never their names.
pipeline_key_compute :: proc(desc: Compute_Pipeline_Desc) -> u64 {
	constants := desc.constants
	return base.hash64(([^]u8)(&constants)[:size_of(constants)], base.hash64(shader_code_bytes(desc.shader^), u64(Shader_Stage.Compute) + 1))
}

pipeline_key_graphics :: proc(desc: Graphics_Pipeline_Desc) -> u64 {
	State :: struct #packed {
		formats:                    [MAX_COLOR_TARGETS]Format,
		blend:                      [MAX_COLOR_TARGETS]Blend_Mode,
		count:                      u8,
		depth_format:               Format,
		depth_test, depth_write:    bool,
		depth_compare:              Compare,
		cull:                       Cull_Mode,
		topology:                   Topology,
		constants:                  [2]Shader_Constants,
	}
	state := State{depth_format = desc.depth_format, depth_test = desc.depth_test, depth_write = desc.depth_write, cull = desc.cull, topology = desc.topology,
		constants = {desc.vertex_constants, desc.fragment_constants}}
	if desc.depth_test {state.depth_compare = desc.depth_compare}
	count := clamp(desc.color_count, 0, MAX_COLOR_TARGETS)
	state.count = u8(count)
	formats, blend := desc.color_formats, desc.blend
	copy(state.formats[:count], formats[:count])
	copy(state.blend[:count], blend[:count])
	key := base.hash64(shader_code_bytes(desc.vertex^))
	key = base.hash64(shader_code_bytes(desc.fragment^), key)
	return base.hash64(([^]u8)(&state)[:size_of(state)], key)
}

@(private)
store_read_u32 :: #force_inline proc "contextless" (data: []u8, at: int) -> u32 {return u32(intrinsics.unaligned_load((^u32le)(&data[at])))}
@(private)
store_read_u64 :: #force_inline proc "contextless" (data: []u8, at: int) -> u64 {return u64(intrinsics.unaligned_load((^u64le)(&data[at])))}
@(private)
store_write_u32 :: #force_inline proc "contextless" (data: []u8, at: int, value: u32) {intrinsics.unaligned_store((^u32le)(&data[at]), u32le(value))}
@(private)
store_write_u64 :: #force_inline proc "contextless" (data: []u8, at: int, value: u64) {intrinsics.unaligned_store((^u64le)(&data[at]), u64le(value))}
