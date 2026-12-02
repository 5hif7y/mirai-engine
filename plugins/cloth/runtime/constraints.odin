package cloth

import "base:intrinsics"
import "core:math"
import "core:math/linalg"
import "core:mem"

// Pure CPU cloth topology extraction: welds coincident mesh positions across
// cluster/UV seams into unique simulation particles, extracts stretch (edge)
// and bending (cross-edge isometric) constraints, computes multi-source
// geodesic tether anchors to the nearest pinned particle, and graph-colors
// constraints into race-free parallel GPU batches.

CLOTH_INVALID :: max(u32)
CLOTH_MAX_COLORS :: 64

Gpu_Cloth_Particle :: struct {
	pos_inv_mass:      [4]f32, // xyz = position, w = inv_mass (0 = pinned)
	prev_pos_max_dist: [4]f32, // xyz = prev_pos, w = max_distance (0 = unconstrained)
	vel_tether_len:    [4]f32, // xyz = velocity, w = max tether length (0 = off)
	prev_ref_vert:     [4]f32, // xyz = prev_ref, w = transmute(f32)ref_vertex_index
	curr_ref_anchor:   [4]f32, // xyz = curr_ref, w = transmute(f32)tether_anchor_particle
}
#assert(size_of(Gpu_Cloth_Particle) == 80)

Gpu_Cloth_Constraint :: struct {
	a:        u32,
	b:        u32,
	rest_len: f32,
	pad:      u32,
}
#assert(size_of(Gpu_Cloth_Constraint) == 16)

Constraint_Batch :: struct {
	first: u32,
	count: u32,
}

Cloth_Topology :: struct {
	allocator:          mem.Allocator,
	particles:          []Gpu_Cloth_Particle,
	constraints:        []Gpu_Cloth_Constraint, // stretch batches followed by bend batches
	vertex_to_particle: []u32,
	stretch_batches:    []Constraint_Batch,
	bend_batches:       []Constraint_Batch,
	pinned_count:       u32,
	free_count:         u32,
}

cloth_topology_destroy :: proc(t: ^Cloth_Topology) {
	if t == nil {return}
	a := t.allocator
	if a.procedure != nil {
		delete(t.particles, a)
		delete(t.constraints, a)
		delete(t.vertex_to_particle, a)
		delete(t.stretch_batches, a)
		delete(t.bend_batches, a)
	}
	t^ = {}
}

// Computes per-vertex simulation weights from the configured Cloth_Weight_Mode.
// Returns weight in [0..1] per vertex (0 = pinned to reference/skinned pose, >0 = free).
cloth_compute_weights :: proc(
	positions: [][3]f32,
	colors: []u32,
	mode: Cloth_Weight_Mode,
	pin_axis: [3]f32,
	pin_band: f32,
	allocator := context.allocator,
) -> (weights: []f32, ok: bool) {
	n := len(positions)
	if n == 0 {return nil, false}
	err: mem.Allocator_Error
	weights, err = make([]f32, n, allocator)
	if err != nil {return nil, false}
	switch mode {
	case .Auto_Top:
		axis := pin_axis
		len_a := linalg.length(axis)
		axis = axis / len_a if len_a > 1e-6 else {0, 1, 0}
		lo, hi := max(f32), -max(f32)
		for p in positions {
			d := linalg.dot(p, axis)
			lo = min(lo, d)
			hi = max(hi, d)
		}
		extent := max(hi - lo, 1e-5)
		band := clamp(pin_band, 0, 1)
		cutoff := hi - extent * band
		for p, i in positions {
			d := linalg.dot(p, axis)
			weights[i] = 0 if d >= cutoff - 1e-5 else 1
		}
	case .Vertex_Color_R:
		for i in 0 ..< n {
			c := colors[i] if i < len(colors) else u32(0xffffffff)
			weights[i] = f32(c & 0xff) / 255.0
		}
	case .Vertex_Color_A:
		for i in 0 ..< n {
			c := colors[i] if i < len(colors) else u32(0xffffffff)
			weights[i] = f32((c >> 24) & 0xff) / 255.0
		}
	}
	return weights, true
}

// Builds welded XPBD particles, graph-colored stretch and cross-edge bending
// constraints, and multi-source geodesic tether anchors from a triangle mesh.
// `weights[v] == 0` pins vertex v; `weights[v] > 0` marks it free (when
// `max_distance > 0`, backstop radius is `weights[v] * max_distance`).
cloth_build_topology :: proc(
	positions: [][3]f32,
	indices: []u32,
	weights: []f32,
	max_distance: f32,
	tether_scale: f32,
	allocator := context.allocator,
) -> (topo: Cloth_Topology, ok: bool) {
	n_verts := len(positions)
	if n_verts == 0 || len(indices) < 3 || len(indices) % 3 != 0 || len(weights) != n_verts {
		return {}, false
	}

	topo.allocator = allocator
	success := false
	defer if !success {cloth_topology_destroy(&topo)}

	// 1. Weld coincident positions across cluster and UV seams into unique particles.
	v2p, v2p_err := make([]u32, n_verts, allocator)
	if v2p_err != nil {return {}, false}
	topo.vertex_to_particle = v2p

	Pos_Key :: [3]i32
	pos_map := make(map[Pos_Key]u32, n_verts, context.temp_allocator)
	p_pos := make([dynamic][3]f32, 0, n_verts, context.temp_allocator)
	p_ref := make([dynamic]u32, 0, n_verts, context.temp_allocator)
	p_pin := make([dynamic]bool, 0, n_verts, context.temp_allocator)
	p_max := make([dynamic]f32, 0, n_verts, context.temp_allocator)

	for pos, vi in positions {
		key := Pos_Key{
			i32(math.round(pos.x * 1e4)),
			i32(math.round(pos.y * 1e4)),
			i32(math.round(pos.z * 1e4)),
		}
		w := weights[vi]
		pinned := !(w > 0)
		md := w * max_distance if (!pinned && max_distance > 0) else 0
		pi, exists := pos_map[key]
		if !exists {
			pi = u32(len(p_pos))
			pos_map[key] = pi
			append(&p_pos, pos)
			append(&p_ref, u32(vi))
			append(&p_pin, pinned)
			append(&p_max, md)
		} else {
			if pinned {
				p_pin[pi] = true
				p_max[pi] = 0
			} else if !p_pin[pi] && md > 0 {
				p_max[pi] = md if p_max[pi] == 0 else min(p_max[pi], md)
			}
		}
		v2p[vi] = pi
	}

	n_particles := len(p_pos)
	if n_particles == 0 {return {}, false}

	// 2. Extract unique stretch edges and opposite-vertex pairs for cross-edge bending.
	Edge_Key :: struct {a, b: u32}
	Edge_Info :: struct {
		opp0:  u32,
		opp1:  u32,
		count: u8,
	}
	edge_map := make(map[Edge_Key]Edge_Info, len(indices), context.temp_allocator)
	raw_stretch := make([dynamic]Gpu_Cloth_Constraint, 0, len(indices), context.temp_allocator)
	raw_bend := make([dynamic]Gpu_Cloth_Constraint, 0, len(indices) / 2, context.temp_allocator)

	// Adjacency list for geodesic tether Dijkstra.
	Adj_Edge :: struct {to: u32, length: f32}
	adj := make([][dynamic]Adj_Edge, n_particles, context.temp_allocator)
	for &list in adj {list = make([dynamic]Adj_Edge, 0, 6, context.temp_allocator)}

	for t := 0; t + 2 < len(indices); t += 3 {
		i0, i1, i2 := indices[t], indices[t + 1], indices[t + 2]
		if int(i0) >= n_verts || int(i1) >= n_verts || int(i2) >= n_verts {continue}
		a, b, c := v2p[i0], v2p[i1], v2p[i2]
		if a == b || b == c || c == a {continue}
		tri_edges := [3][3]u32{{a, b, c}, {b, c, a}, {c, a, b}}
		for e in tri_edges {
			u, v, opp := min(e[0], e[1]), max(e[0], e[1]), e[2]
			key := Edge_Key{u, v}
			info, found := edge_map[key]
			if !found {
				info = {opp0 = opp, opp1 = CLOTH_INVALID, count = 1}
				edge_map[key] = info
				rest_len := linalg.length(p_pos[v] - p_pos[u])
				if rest_len > 1e-6 {
					append(&adj[u], Adj_Edge{to = v, length = rest_len})
					append(&adj[v], Adj_Edge{to = u, length = rest_len})
					if !p_pin[u] || !p_pin[v] {
						append(&raw_stretch, Gpu_Cloth_Constraint{a = u, b = v, rest_len = rest_len})
					}
				}
			} else if info.count == 1 && info.opp0 != opp {
				info.opp1 = opp
				info.count = 2
				edge_map[key] = info
				c0, c1 := min(info.opp0, opp), max(info.opp0, opp)
				if !p_pin[c0] || !p_pin[c1] {
					bend_len := linalg.length(p_pos[c1] - p_pos[c0])
					if bend_len > 1e-6 {
						append(&raw_bend, Gpu_Cloth_Constraint{a = c0, b = c1, rest_len = bend_len})
					}
				}
			}
		}
	}

	// Deduplicate bending edges (two diagonals can coincide on non-manifold meshes).
	bend_seen := make(map[Edge_Key]struct{}, len(raw_bend), context.temp_allocator)
	unique_bend := make([dynamic]Gpu_Cloth_Constraint, 0, len(raw_bend), context.temp_allocator)
	for bc in raw_bend {
		k := Edge_Key{bc.a, bc.b}
		if k in edge_map || k in bend_seen {continue}
		bend_seen[k] = {}
		append(&unique_bend, bc)
	}

	// 3. Multi-source Dijkstra from all pinned particles for geodesic tether lengths.
	tether_dist := make([]f32, n_particles, context.temp_allocator)
	tether_anchor := make([]u32, n_particles, context.temp_allocator)
	for i in 0 ..< n_particles {
		if p_pin[i] {
			tether_dist[i] = 0
			tether_anchor[i] = u32(i)
		} else {
			tether_dist[i] = max(f32)
			tether_anchor[i] = CLOTH_INVALID
		}
	}
	if tether_scale > 0 {
		Heap_Item :: struct {node: u32, dist: f32}
		heap := make([dynamic]Heap_Item, 0, n_particles * 2, context.temp_allocator)
		heap_push :: proc(h: ^[dynamic]Heap_Item, item: Heap_Item) {
			append(h, item)
			i := len(h) - 1
			for i > 0 {
				parent := (i - 1) / 2
				if h[parent].dist <= h[i].dist {break}
				h[parent], h[i] = h[i], h[parent]
				i = parent
			}
		}
		heap_pop :: proc(h: ^[dynamic]Heap_Item) -> Heap_Item {
			top := h[0]
			last := pop(h)
			if len(h) > 0 {
				h[0] = last
				i := 0
				for {
					l, r := 2 * i + 1, 2 * i + 2
					best := i
					if l < len(h) && h[l].dist < h[best].dist {best = l}
					if r < len(h) && h[r].dist < h[best].dist {best = r}
					if best == i {break}
					h[i], h[best] = h[best], h[i]
					i = best
				}
			}
			return top
		}
		for i in 0 ..< n_particles {
			if p_pin[i] {heap_push(&heap, {u32(i), 0})}
		}
		for len(heap) > 0 {
			cur := heap_pop(&heap)
			if cur.dist > tether_dist[cur.node] {continue}
			anc := tether_anchor[cur.node]
			for e in adj[cur.node] {
				nd := cur.dist + e.length
				if nd < tether_dist[e.to] {
					tether_dist[e.to] = nd
					tether_anchor[e.to] = anc
					heap_push(&heap, {e.to, nd})
				}
			}
		}
	}

	// 4. Graph-color stretch and bending constraints into race-free parallel batches.
	colored_stretch, stretch_batches, s_ok := color_constraints(raw_stretch[:], n_particles, 0, allocator)
	if !s_ok {return {}, false}
	defer delete(colored_stretch, context.temp_allocator)

	colored_bend, bend_batches, b_ok := color_constraints(unique_bend[:], n_particles, u32(len(colored_stretch)), allocator)
	if !b_ok {
		delete(stretch_batches, allocator)
		return {}, false
	}
	defer delete(colored_bend, context.temp_allocator)

	total_constraints := len(colored_stretch) + len(colored_bend)
	all_constraints, c_err := make([]Gpu_Cloth_Constraint, total_constraints, allocator)
	if c_err != nil {
		delete(stretch_batches, allocator)
		delete(bend_batches, allocator)
		return {}, false
	}
	copy(all_constraints[:len(colored_stretch)], colored_stretch)
	copy(all_constraints[len(colored_stretch):], colored_bend)

	particles, p_err := make([]Gpu_Cloth_Particle, n_particles, allocator)
	if p_err != nil {
		delete(all_constraints, allocator)
		delete(stretch_batches, allocator)
		delete(bend_batches, allocator)
		return {}, false
	}
	pinned_count, free_count: u32
	for i in 0 ..< n_particles {
		pos := p_pos[i]
		inv_mass := f32(0) if p_pin[i] else f32(1)
		if p_pin[i] {pinned_count += 1} else {free_count += 1}
		t_anc := tether_anchor[i] if (!p_pin[i] && tether_scale > 0 && tether_dist[i] < max(f32)) else CLOTH_INVALID
		t_len := tether_dist[i] * tether_scale if t_anc != CLOTH_INVALID else 0
		particles[i] = Gpu_Cloth_Particle{
			pos_inv_mass      = {pos.x, pos.y, pos.z, inv_mass},
			prev_pos_max_dist = {pos.x, pos.y, pos.z, p_max[i]},
			vel_tether_len    = {0, 0, 0, t_len},
			prev_ref_vert     = {pos.x, pos.y, pos.z, transmute(f32)p_ref[i]},
			curr_ref_anchor   = {pos.x, pos.y, pos.z, transmute(f32)t_anc},
		}
	}

	topo.particles = particles
	topo.constraints = all_constraints
	topo.stretch_batches = stretch_batches
	topo.bend_batches = bend_batches
	topo.pinned_count = pinned_count
	topo.free_count = free_count
	success = true
	return topo, true
}

// Greedy edge coloring: partitions constraints into contiguous batches where no
// particle appears twice in the same batch, enabling atomic-free GPU XPBD solves.
@(private)
color_constraints :: proc(
	input: []Gpu_Cloth_Constraint,
	particle_count: int,
	base_offset: u32,
	batch_allocator: mem.Allocator,
) -> (ordered: []Gpu_Cloth_Constraint, batches: []Constraint_Batch, ok: bool) {
	if len(input) == 0 {return nil, nil, true}
	used := make([]u64, particle_count, context.temp_allocator)
	colors := make([]u32, len(input), context.temp_allocator)
	counts: [CLOTH_MAX_COLORS + 1]u32
	max_color: u32

	for c, i in input {
		busy := used[c.a] | used[c.b]
		avail := ~busy
		color: u32
		if avail != 0 {
			color = u32(intrinsics.count_trailing_zeros(avail))
			bit := u64(1) << color
			used[c.a] |= bit
			used[c.b] |= bit
		} else {
			// Rare >64-valence overflow: isolate into trailing single-item batches.
			color = CLOTH_MAX_COLORS
		}
		colors[i] = color
		counts[color] += 1
		if color < CLOTH_MAX_COLORS && color + 1 > max_color {max_color = color + 1}
	}

	num_batches := int(max_color) + int(counts[CLOTH_MAX_COLORS])
	ordered_err: mem.Allocator_Error
	ordered, ordered_err = make([]Gpu_Cloth_Constraint, len(input), context.temp_allocator)
	if ordered_err != nil {return nil, nil, false}
	batch_err: mem.Allocator_Error
	batches, batch_err = make([]Constraint_Batch, num_batches, batch_allocator)
	if batch_err != nil {return nil, nil, false}

	offsets: [CLOTH_MAX_COLORS + 1]u32
	cursor: u32
	for c in 0 ..< int(max_color) {
		offsets[c] = cursor
		batches[c] = {first = base_offset + cursor, count = counts[c]}
		cursor += counts[c]
	}
	overflow_cursor := cursor
	overflow_batch := int(max_color)

	for c, i in input {
		col := colors[i]
		if col < CLOTH_MAX_COLORS {
			ordered[offsets[col]] = c
			offsets[col] += 1
		} else {
			ordered[overflow_cursor] = c
			batches[overflow_batch] = {first = base_offset + overflow_cursor, count = 1}
			overflow_cursor += 1
			overflow_batch += 1
		}
	}

	// Compact any empty color buckets (none in greedy coloring, kept safe).
	write_b := 0
	for b in batches {
		if b.count > 0 {
			batches[write_b] = b
			write_b += 1
		}
	}
	return ordered, batches[:write_b], true
}
