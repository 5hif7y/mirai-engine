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

// 16 bytes matching cloth_common.slang Cloth_Proxy_Tri.
Gpu_Cloth_Proxy_Tri :: struct {
	p0, p1, p2, pad: u32,
}
#assert(size_of(Gpu_Cloth_Proxy_Tri) == 16)

// 16 bytes matching cloth_common.slang Cloth_Proxy_Bind.
Gpu_Cloth_Proxy_Bind :: struct {
	tri:           u32,
	bary_u:        f32,
	bary_v:        f32,
	normal_offset: f32,
}
#assert(size_of(Gpu_Cloth_Proxy_Bind) == 16)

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

// Closest point on triangle (a, b, c) to p, returning (point, bary_u, bary_v)
// where point = a * (1 - u - v) + b * u + c * v.
@(private)
closest_point_on_triangle :: proc "contextless" (p, a, b, c: [3]f32) -> (q: [3]f32, u, v: f32) {
	ab := b - a
	ac := c - a
	ap := p - a
	d1 := linalg.dot(ab, ap)
	d2 := linalg.dot(ac, ap)
	if d1 <= 0 && d2 <= 0 {return a, 0, 0}

	bp := p - b
	d3 := linalg.dot(ab, bp)
	d4 := linalg.dot(ac, bp)
	if d3 >= 0 && d4 <= d3 {return b, 1, 0}

	vc := d1 * d4 - d3 * d2
	if vc <= 0 && d1 >= 0 && d3 <= 0 {
		s := d1 / (d1 - d3)
		return a + ab * s, s, 0
	}

	cp := p - c
	d5 := linalg.dot(ab, cp)
	d6 := linalg.dot(ac, cp)
	if d6 >= 0 && d5 <= d6 {return c, 0, 1}

	vb := d5 * d2 - d1 * d6
	if vb <= 0 && d2 >= 0 && d6 <= 0 {
		t := d2 / (d2 - d6)
		return a + ac * t, 0, t
	}

	va := d3 * d6 - d5 * d4
	if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
		t := (d4 - d3) / ((d4 - d3) + (d5 - d6))
		return b + (c - b) * t, 1 - t, t
	}

	denom := 1.0 / (va + vb + vc)
	u = vb * denom
	v = vc * denom
	return a + ab * u + ac * v, u, v
}

// Evaluates a proxy barycentric binding on triangle (p0, p1, p2) identically to
// cloth_proxy_transfer.comp.slang.
cloth_proxy_eval_point :: proc "contextless" (p0, p1, p2: [3]f32, b: Gpu_Cloth_Proxy_Bind) -> [3]f32 {
	w0 := 1 - b.bary_u - b.bary_v
	pos := p0 * w0 + p1 * b.bary_u + p2 * b.bary_v
	if b.normal_offset != 0 {
		fn := linalg.cross(p1 - p0, p2 - p0)
		fn2 := linalg.dot(fn, fn)
		if fn2 > 1e-20 {
			pos += (fn / math.sqrt(fn2)) * b.normal_offset
		}
	}
	return pos
}

// Binds every vertex of a dense render mesh to its nearest non-degenerate
// triangle of a coarse proxy simulation mesh (tri, bary_u, bary_v, normal_offset),
// and rebinds each proxy particle's reference vertex index to its nearest render
// mesh vertex so wind lift, backstop, and skinned anim_drive read valid Pose_Slot
// entries.
cloth_bind_proxy :: proc(
	particles: []Gpu_Cloth_Particle,
	proxy_v2p: []u32,
	proxy_indices: []u32,
	render_positions: [][3]f32,
	allocator := context.allocator,
) -> (tris: []Gpu_Cloth_Proxy_Tri, binds: []Gpu_Cloth_Proxy_Bind, ok: bool) {
	n_particles := len(particles)
	n_render := len(render_positions)
	if n_particles == 0 || n_render == 0 || len(proxy_indices) < 3 || len(proxy_indices) % 3 != 0 {
		return nil, nil, false
	}

	Tri_Pre :: struct {
		p0, p1, p2: u32,
		a, b, c:    [3]f32,
		ab, ac:     [3]f32,
		n:          [3]f32,
		d00, d01, d11, det: f32,
		bmin, bmax: [3]f32,
	}

	pre := make([dynamic]Tri_Pre, 0, len(proxy_indices) / 3, context.temp_allocator)
	gmin := [3]f32{max(f32), max(f32), max(f32)}
	gmax := [3]f32{-max(f32), -max(f32), -max(f32)}
	for t := 0; t + 2 < len(proxy_indices); t += 3 {
		i0, i1, i2 := proxy_indices[t], proxy_indices[t + 1], proxy_indices[t + 2]
		if int(i0) >= len(proxy_v2p) || int(i1) >= len(proxy_v2p) || int(i2) >= len(proxy_v2p) {continue}
		p0, p1, p2 := proxy_v2p[i0], proxy_v2p[i1], proxy_v2p[i2]
		if p0 == p1 || p1 == p2 || p2 == p0 {continue}
		a := particles[p0].pos_inv_mass.xyz
		b := particles[p1].pos_inv_mass.xyz
		c := particles[p2].pos_inv_mass.xyz
		ab := b - a
		ac := c - a
		fn := linalg.cross(ab, ac)
		fn2 := linalg.dot(fn, fn)
		if !(fn2 > 1e-18) {continue}
		n := fn / math.sqrt(fn2)
		d00 := linalg.dot(ab, ab)
		d01 := linalg.dot(ab, ac)
		d11 := linalg.dot(ac, ac)
		det := d00 * d11 - d01 * d01
		bmin := linalg.min(a, linalg.min(b, c))
		bmax := linalg.max(a, linalg.max(b, c))
		gmin = linalg.min(gmin, bmin)
		gmax = linalg.max(gmax, bmax)
		append(&pre, Tri_Pre{
			p0 = p0, p1 = p1, p2 = p2,
			a = a, b = b, c = c,
			ab = ab, ac = ac, n = n,
			d00 = d00, d01 = d01, d11 = d11, det = det,
			bmin = bmin, bmax = bmax,
		})
	}
	n_tris := len(pre)
	if n_tris == 0 {return nil, nil, false}

	t_err, b_err: mem.Allocator_Error
	tris, t_err = make([]Gpu_Cloth_Proxy_Tri, n_tris, allocator)
	binds, b_err = make([]Gpu_Cloth_Proxy_Bind, n_render, allocator)
	if t_err != nil || b_err != nil {
		delete(tris, allocator)
		delete(binds, allocator)
		return nil, nil, false
	}
	for tp, i in pre {
		tris[i] = {p0 = tp.p0, p1 = tp.p1, p2 = tp.p2}
	}

	// Uniform spatial grid over proxy triangles for sub-millisecond exact nearest-triangle queries.
	use_grid := n_tris > 64
	grid_n := clamp(int(math.cbrt(f64(n_tris))), 2, 16) if use_grid else 1
	cell_size := [3]f32{
		max((gmax.x - gmin.x) / f32(grid_n), 1e-4),
		max((gmax.y - gmin.y) / f32(grid_n), 1e-4),
		max((gmax.z - gmin.z) / f32(grid_n), 1e-4),
	}
	cells: [][dynamic]u32
	stamp: []u32
	if use_grid {
		cells = make([][dynamic]u32, grid_n * grid_n * grid_n, context.temp_allocator)
		stamp = make([]u32, n_tris, context.temp_allocator)
		for tp, ti in pre {
			x0 := clamp(int(math.floor((tp.bmin.x - gmin.x) / cell_size.x)), 0, grid_n - 1)
			y0 := clamp(int(math.floor((tp.bmin.y - gmin.y) / cell_size.y)), 0, grid_n - 1)
			z0 := clamp(int(math.floor((tp.bmin.z - gmin.z) / cell_size.z)), 0, grid_n - 1)
			x1 := clamp(int(math.floor((tp.bmax.x - gmin.x) / cell_size.x)), 0, grid_n - 1)
			y1 := clamp(int(math.floor((tp.bmax.y - gmin.y) / cell_size.y)), 0, grid_n - 1)
			z1 := clamp(int(math.floor((tp.bmax.z - gmin.z) / cell_size.z)), 0, grid_n - 1)
			for z in z0 ..= z1 {
				for y in y0 ..= y1 {
					for x in x0 ..= x1 {
						cidx := (z * grid_n + y) * grid_n + x
						if len(cells[cidx]) == 0 {cells[cidx] = make([dynamic]u32, 0, 4, context.temp_allocator)}
						append(&cells[cidx], u32(ti))
					}
				}
			}
		}
	}

	// Track nearest render vertex per proxy particle while scanning render vertices.
	p_best_d2 := make([]f32, n_particles, context.temp_allocator)
	p_best_rv := make([]u32, n_particles, context.temp_allocator)
	for i in 0 ..< n_particles {p_best_d2[i] = max(f32)}

	eval_tri :: proc(p: [3]f32, tp: Tri_Pre, ti: u32, best_d2: ^f32, best_tri: ^u32, best_q: ^[3]f32, best_u, best_v: ^f32) {
		clamped := linalg.clamp(p, tp.bmin, tp.bmax)
		box_d := p - clamped
		if linalg.dot(box_d, box_d) > best_d2^ {return}
		q, u, v := closest_point_on_triangle(p, tp.a, tp.b, tp.c)
		d := p - q
		d2 := linalg.dot(d, d)
		if d2 < best_d2^ {
			best_d2^ = d2
			best_tri^ = ti
			best_q^ = q
			best_u^ = u
			best_v^ = v
		}
	}

	for p, vi in render_positions {
		best_d2 := max(f32)
		best_tri := u32(0)
		best_q := [3]f32{}
		best_u, best_v: f32

		if !use_grid {
			for tp, ti in pre {
				eval_tri(p, tp, u32(ti), &best_d2, &best_tri, &best_q, &best_u, &best_v)
			}
		} else {
			cur_stamp := u32(vi + 1)
			cx := clamp(int(math.floor((p.x - gmin.x) / cell_size.x)), 0, grid_n - 1)
			cy := clamp(int(math.floor((p.y - gmin.y) / cell_size.y)), 0, grid_n - 1)
			cz := clamp(int(math.floor((p.z - gmin.z) / cell_size.z)), 0, grid_n - 1)
			for r in 0 ..< grid_n {
				if r > 0 {
					shell_d := max(f32)
					cc := [3]int{cx, cy, cz}
					for a in 0 ..< 3 {
						if cc[a] - r >= 0 {
							d_lo := max(p[a] - (gmin[a] + f32(cc[a] - r + 1) * cell_size[a]), 0)
							shell_d = min(shell_d, d_lo)
						}
						if cc[a] + r < grid_n {
							d_hi := max((gmin[a] + f32(cc[a] + r) * cell_size[a]) - p[a], 0)
							shell_d = min(shell_d, d_hi)
						}
					}
					if shell_d == max(f32) || best_d2 <= shell_d * shell_d {break}
				}
				x0, x1 := max(cx - r, 0), min(cx + r, grid_n - 1)
				y0, y1 := max(cy - r, 0), min(cy + r, grid_n - 1)
				z0, z1 := max(cz - r, 0), min(cz + r, grid_n - 1)
				for z in z0 ..= z1 {
					for y in y0 ..= y1 {
						for x in x0 ..= x1 {
							if r > 0 && abs(x - cx) < r && abs(y - cy) < r && abs(z - cz) < r {continue}
							cidx := (z * grid_n + y) * grid_n + x
							for ti in cells[cidx] {
								if stamp[ti] == cur_stamp {continue}
								stamp[ti] = cur_stamp
								eval_tri(p, pre[ti], ti, &best_d2, &best_tri, &best_q, &best_u, &best_v)
							}
						}
					}
				}
			}
		}

		tp := pre[best_tri]
		// Prefer plane-projected barycentrics when within 0.5 triangle width of the edge so
		// small curved overhangs reproduce exact rest positions; fall back to clamped closest point.
		u_out, v_out := best_u, best_v
		h_out := linalg.dot(p - best_q, tp.n)
		if tp.det > 1e-18 {
			h_plane := linalg.dot(p - tp.a, tp.n)
			ap_plane := (p - tp.a) - tp.n * h_plane
			d20 := linalg.dot(ap_plane, tp.ab)
			d21 := linalg.dot(ap_plane, tp.ac)
			u_p := (tp.d11 * d20 - tp.d01 * d21) / tp.det
			v_p := (tp.d00 * d21 - tp.d01 * d20) / tp.det
			if u_p >= -0.5 && v_p >= -0.5 && u_p + v_p <= 1.5 {
				u_out, v_out, h_out = u_p, v_p, h_plane
			}
		}
		if abs(h_out) < 1e-7 {h_out = 0}
		binds[vi] = Gpu_Cloth_Proxy_Bind{
			tri           = best_tri,
			bary_u        = u_out,
			bary_v        = v_out,
			normal_offset = h_out,
		}

		// Seed nearest render vertex for the 3 particles of the winning triangle.
		for pi in ([3]u32{tp.p0, tp.p1, tp.p2}) {
			dp := p - particles[pi].pos_inv_mass.xyz
			d2 := linalg.dot(dp, dp)
			if d2 < p_best_d2[pi] {
				p_best_d2[pi] = d2
				p_best_rv[pi] = u32(vi)
			}
		}
	}

	// Ensure every proxy particle has a valid nearest render vertex even if a proxy triangle was unused.
	for i in 0 ..< n_particles {
		if p_best_d2[i] == max(f32) {
			pp := particles[i].pos_inv_mass.xyz
			best := max(f32)
			best_rv := u32(0)
			for rp, vi in render_positions {
				dp := rp - pp
				d2 := linalg.dot(dp, dp)
				if d2 < best {best = d2; best_rv = u32(vi)}
			}
			p_best_rv[i] = best_rv
		}
		particles[i].prev_ref_vert.w = transmute(f32)p_best_rv[i]
	}

	return tris, binds, true
}

THIN_SHELL_MAX_THICKNESS :: f32(0.025) // metres: max separation between opposing thin-shell sheets
THIN_SHELL_OPPOSING_DOT :: f32(-0.5)   // opposing face normals must be > 120 deg apart
THIN_SHELL_SAME_SHEET_DOT :: f32(0.25) // adjacent triangles on one sheet must be < ~75.5 deg apart
THIN_SHELL_MIN_PAIRED_RATIO :: f32(0.45)
THIN_SHELL_MAX_ASPECT :: f32(0.15)     // avg thickness must stay well below overall mesh extent

Thin_Shell_Proxy :: struct {
	allocator: mem.Allocator,
	positions: [][3]f32,
	indices:   []u32,
	src_verts: []u32, // render-mesh vertex index for each compacted shell vertex
}

cloth_thin_shell_destroy :: proc(s: ^Thin_Shell_Proxy) {
	if s == nil {return}
	if s.allocator.procedure != nil {
		delete(s.positions, s.allocator)
		delete(s.indices, s.allocator)
		delete(s.src_verts, s.allocator)
	}
	s^ = {}
}

// Detects whether a render mesh is a thin double-sided shell (e.g. a closed cape
// or lined garment whose outer face and inner lining sit within `max_thickness`
// with opposing normals). When detected, partitions paired triangles into smooth
// connected patches, 2-colors opposing patches consistently per shell, picks the
// exterior-facing outer sheet, and returns a compacted single-sheet sub-mesh so
// XPBD simulates only the outer sheet while all render vertices ride via GPU
// barycentric proxy transfer. Returns ok=false for single-sided sheets and thick
// solid meshes.
cloth_extract_thin_shell :: proc(
	positions: [][3]f32,
	indices: []u32,
	max_thickness: f32 = THIN_SHELL_MAX_THICKNESS,
	allocator := context.allocator,
) -> (shell: Thin_Shell_Proxy, ok: bool) {
	n_verts := len(positions)
	if n_verts == 0 || len(indices) < 6 || len(indices) % 3 != 0 || !(max_thickness > 0 && max_thickness <= max(f32)) {
		return {}, false
	}

	// 1. Weld coincident render vertices across cluster/UV seams so triangle adjacency
	//    is manifold across cluster splits.
	Pos_Key :: [3]i32
	v2w := make([]u32, n_verts, context.temp_allocator)
	pos_map := make(map[Pos_Key]u32, n_verts, context.temp_allocator)
	w_pos := make([dynamic][3]f32, 0, n_verts, context.temp_allocator)
	for p, vi in positions {
		if !(abs(p.x) <= max(f32) && abs(p.y) <= max(f32) && abs(p.z) <= max(f32)) {
			return {}, false
		}
		key := Pos_Key{
			i32(math.round(p.x * 1e4)),
			i32(math.round(p.y * 1e4)),
			i32(math.round(p.z * 1e4)),
		}
		wi, exists := pos_map[key]
		if !exists {
			wi = u32(len(w_pos))
			pos_map[key] = wi
			append(&w_pos, p)
		}
		v2w[vi] = wi
	}
	n_welded := len(w_pos)
	if n_welded < 4 {return {}, false}

	// 2. Gather valid non-degenerate triangles with normals, centroids, areas, and bounds.
	Shell_Tri :: struct {
		orig:       [3]u32,
		w:          [3]u32,
		a, b, c:    [3]f32,
		n:          [3]f32,
		centroid:   [3]f32,
		area:       f32,
		bmin, bmax: [3]f32,
	}
	tris := make([dynamic]Shell_Tri, 0, len(indices) / 3, context.temp_allocator)
	gmin := [3]f32{max(f32), max(f32), max(f32)}
	gmax := [3]f32{-max(f32), -max(f32), -max(f32)}
	total_area := f32(0)

	for t := 0; t + 2 < len(indices); t += 3 {
		i0, i1, i2 := indices[t], indices[t + 1], indices[t + 2]
		if int(i0) >= n_verts || int(i1) >= n_verts || int(i2) >= n_verts {continue}
		w0, w1, w2 := v2w[i0], v2w[i1], v2w[i2]
		if w0 == w1 || w1 == w2 || w2 == w0 {continue}
		a, b, c := w_pos[w0], w_pos[w1], w_pos[w2]
		fn := linalg.cross(b - a, c - a)
		fn2 := linalg.dot(fn, fn)
		if !(fn2 > 1e-18 && fn2 <= max(f32)) {continue}
		len_fn := math.sqrt(fn2)
		area := 0.5 * len_fn
		bmin := linalg.min(a, linalg.min(b, c))
		bmax := linalg.max(a, linalg.max(b, c))
		gmin = linalg.min(gmin, bmin)
		gmax = linalg.max(gmax, bmax)
		total_area += area
		append(&tris, Shell_Tri{
			orig     = {i0, i1, i2},
			w        = {w0, w1, w2},
			a        = a,
			b        = b,
			c        = c,
			n        = fn / len_fn,
			centroid = (a + b + c) * (1.0 / 3.0),
			area     = area,
			bmin     = bmin,
			bmax     = bmax,
		})
	}
	n_tris := len(tris)
	if n_tris < 2 || !(total_area > 1e-8) {return {}, false}

	// 3. Spatial grid over triangles to find back-to-back opposing pairs within max_thickness.
	span := gmax - gmin
	max_extent := max(span.x, max(span.y, span.z))
	if !(max_extent > 1e-3) {return {}, false}

	grid_nx := clamp(int(math.ceil(span.x / max_thickness)), 1, 24)
	grid_ny := clamp(int(math.ceil(span.y / max_thickness)), 1, 24)
	grid_nz := clamp(int(math.ceil(span.z / max_thickness)), 1, 24)
	cell_size := [3]f32{
		max(span.x / f32(grid_nx), max_thickness),
		max(span.y / f32(grid_ny), max_thickness),
		max(span.z / f32(grid_nz), max_thickness),
	}
	cell_head := make([]u32, grid_nx * grid_ny * grid_nz, context.temp_allocator)
	for &h in cell_head {h = CLOTH_INVALID}
	cell_tri := make([dynamic]u32, 0, n_tris * 2, context.temp_allocator)
	cell_next := make([dynamic]u32, 0, n_tris * 2, context.temp_allocator)

	for tr, ti in tris {
		x0 := clamp(int(math.floor((tr.bmin.x - gmin.x) / cell_size.x)), 0, grid_nx - 1)
		y0 := clamp(int(math.floor((tr.bmin.y - gmin.y) / cell_size.y)), 0, grid_ny - 1)
		z0 := clamp(int(math.floor((tr.bmin.z - gmin.z) / cell_size.z)), 0, grid_nz - 1)
		x1 := clamp(int(math.floor((tr.bmax.x - gmin.x) / cell_size.x)), 0, grid_nx - 1)
		y1 := clamp(int(math.floor((tr.bmax.y - gmin.y) / cell_size.y)), 0, grid_ny - 1)
		z1 := clamp(int(math.floor((tr.bmax.z - gmin.z) / cell_size.z)), 0, grid_nz - 1)
		for z in z0 ..= z1 {
			for y in y0 ..= y1 {
				for x in x0 ..= x1 {
					cidx := (z * grid_ny + y) * grid_nx + x
					node := u32(len(cell_tri))
					append(&cell_tri, u32(ti))
					append(&cell_next, cell_head[cidx])
					cell_head[cidx] = node
				}
			}
		}
	}

	opp := make([]u32, n_tris, context.temp_allocator)
	for &o in opp {o = CLOTH_INVALID}
	stamp := make([]u32, n_tris, context.temp_allocator)
	max_t2 := max_thickness * max_thickness
	paired_count := 0
	paired_area := f32(0)
	weighted_thickness := f32(0)
	paired_centroid_sum := [3]f32{}

	for ta, ti in tris {
		cur_stamp := u32(ti + 1)
		best_opp := CLOTH_INVALID
		best_d2 := max_t2 + 1e-12
		x0 := clamp(int(math.floor((ta.centroid.x - max_thickness - gmin.x) / cell_size.x)), 0, grid_nx - 1)
		y0 := clamp(int(math.floor((ta.centroid.y - max_thickness - gmin.y) / cell_size.y)), 0, grid_ny - 1)
		z0 := clamp(int(math.floor((ta.centroid.z - max_thickness - gmin.z) / cell_size.z)), 0, grid_nz - 1)
		x1 := clamp(int(math.floor((ta.centroid.x + max_thickness - gmin.x) / cell_size.x)), 0, grid_nx - 1)
		y1 := clamp(int(math.floor((ta.centroid.y + max_thickness - gmin.y) / cell_size.y)), 0, grid_ny - 1)
		z1 := clamp(int(math.floor((ta.centroid.z + max_thickness - gmin.z) / cell_size.z)), 0, grid_nz - 1)
		for z in z0 ..= z1 {
			for y in y0 ..= y1 {
				for x in x0 ..= x1 {
					cidx := (z * grid_ny + y) * grid_nx + x
					for node := cell_head[cidx]; node != CLOTH_INVALID; node = cell_next[node] {
						tj := cell_tri[node]
						if int(tj) == ti || stamp[tj] == cur_stamp {continue}
						stamp[tj] = cur_stamp
						tb := tris[tj]
						if linalg.dot(ta.n, tb.n) >= THIN_SHELL_OPPOSING_DOT {continue}
						clamped := linalg.clamp(ta.centroid, tb.bmin, tb.bmax)
						box_d := ta.centroid - clamped
						if linalg.dot(box_d, box_d) > best_d2 {continue}
						q, _, _ := closest_point_on_triangle(ta.centroid, tb.a, tb.b, tb.c)
						delta := q - ta.centroid
						d2 := linalg.dot(delta, delta)
						if d2 > max_t2 || d2 >= best_d2 {continue}
						// Require back-to-back orientation & projection overlap: q sits behind ta
						// within 60 deg of -ta.n, and ta.centroid sits behind tb within 60 deg of -tb.n.
						if d2 > 1e-8 {
							dist := math.sqrt(d2)
							if linalg.dot(delta, ta.n) > -0.5 * dist {continue}
							if linalg.dot(delta, tb.n) < 0.5 * dist {continue}
						}
						best_d2 = d2
						best_opp = tj
					}
				}
			}
		}
		if best_opp != CLOTH_INVALID {
			opp[ti] = best_opp
			paired_count += 1
			paired_area += ta.area
			weighted_thickness += ta.area * math.sqrt(best_d2)
			paired_centroid_sum += ta.centroid * ta.area
		}
	}

	if paired_count < 2 || paired_area < total_area * THIN_SHELL_MIN_PAIRED_RATIO {
		return {}, false
	}
	avg_thickness := weighted_thickness / paired_area
	if avg_thickness > max_extent * THIN_SHELL_MAX_ASPECT {
		return {}, false
	}
	mesh_centroid := paired_centroid_sum / paired_area

	// 4. Build welded-edge adjacency across all valid triangles.
	Edge_Key :: struct {a, b: u32}
	edge_head := make(map[Edge_Key]u32, n_tris * 2, context.temp_allocator)
	he_tri := make([]u32, n_tris * 3, context.temp_allocator)
	he_next := make([]u32, n_tris * 3, context.temp_allocator)
	for tr, ti in tris {
		edges := [3][2]u32{{tr.w[0], tr.w[1]}, {tr.w[1], tr.w[2]}, {tr.w[2], tr.w[0]}}
		for e, ei in edges {
			k := Edge_Key{min(e[0], e[1]), max(e[0], e[1])}
			he := u32(ti * 3 + ei)
			prev, exists := edge_head[k]
			he_tri[he] = u32(ti)
			he_next[he] = prev if exists else CLOTH_INVALID
			edge_head[k] = he
		}
	}

	// 5. Partition paired triangles into consistent outer vs inner sheets via
	//    two-source angle-cost Dijkstra wavefronts (starting simultaneously from
	//    each largest unvisited paired triangle and its opposing partner). Expanding
	//    by dihedral smoothness keeps both wavefronts on their own flat/smooth sheet
	//    so they collide cleanly along smoothly beveled hems without ever wrapping
	//    from outer onto inner; the hard opposing-conflict check forbids putting any
	//    triangle and its opposing partner on the same side.
	Tri_Side :: enum u8 {Unpaired, Outer, Inner}
	tri_side := make([]Tri_Side, n_tris, context.temp_allocator)
	tri_comp := make([]u32, n_tris, context.temp_allocator)
	for &c in tri_comp {c = CLOTH_INVALID}
	tri_bit := make([]u8, n_tris, context.temp_allocator)

	// Sort paired triangle indices by descending area so seeds start in the smooth
	// interior of each sheet rather than on narrow beveled hem slivers.
	seed_order := make([dynamic]u32, 0, paired_count, context.temp_allocator)
	for ti in 0 ..< n_tris {
		if opp[ti] != CLOTH_INVALID {append(&seed_order, u32(ti))}
	}
	// Simple in-place heap/shell sort by descending triangle area (zero extra allocs).
	for gap := len(seed_order) / 2; gap > 0; gap /= 2 {
		for i := gap; i < len(seed_order); i += 1 {
			tmp := seed_order[i]
			tmp_a := tris[tmp].area
			j := i
			for j >= gap && tris[seed_order[j - gap]].area < tmp_a {
				seed_order[j] = seed_order[j - gap]
				j -= gap
			}
			seed_order[j] = tmp
		}
	}

	Wave_Node :: struct {
		tri:  u32,
		side: u8,
		cost: f32,
	}
	wave := make([dynamic]Wave_Node, 0, n_tris * 2, context.temp_allocator)
	wave_push :: proc(h: ^[dynamic]Wave_Node, item: Wave_Node) {
		append(h, item)
		i := len(h) - 1
		for i > 0 {
			parent := (i - 1) / 2
			if h[parent].cost <= h[i].cost {break}
			h[parent], h[i] = h[i], h[parent]
			i = parent
		}
	}
	wave_pop :: proc(h: ^[dynamic]Wave_Node) -> Wave_Node {
		top := h[0]
		last := pop(h)
		if len(h) > 0 {
			h[0] = last
			i := 0
			for {
				l, r := 2 * i + 1, 2 * i + 2
				best := i
				if l < len(h) && h[l].cost < h[best].cost {best = l}
				if r < len(h) && h[r].cost < h[best].cost {best = r}
				if best == i {break}
				h[i], h[best] = h[best], h[i]
				i = best
			}
		}
		return top
	}

	comp_tris := make([dynamic]u32, 0, n_tris, context.temp_allocator)
	comp_id := u32(0)

	for seed in seed_order {
		if tri_comp[seed] != CLOTH_INVALID {continue}
		op_seed := opp[seed]
		if op_seed == CLOTH_INVALID {continue}

		// If our opposing partner already belongs to a finalized component, adopt its opposite side.
		if tri_comp[op_seed] != CLOTH_INVALID {
			if tri_side[op_seed] == .Outer {
				tri_side[seed] = .Inner
				tri_comp[seed] = tri_comp[op_seed]
			} else if tri_side[op_seed] == .Inner {
				tri_side[seed] = .Outer
				tri_comp[seed] = tri_comp[op_seed]
			}
			continue
		}

		cid := comp_id
		comp_id += 1
		clear(&wave)
		clear(&comp_tris)
		wave_push(&wave, Wave_Node{tri = seed, side = 0, cost = 0})
		wave_push(&wave, Wave_Node{tri = op_seed, side = 1, cost = 0})

		for len(wave) > 0 {
			cur := wave_pop(&wave)
			ti := cur.tri
			if tri_comp[ti] != CLOTH_INVALID {continue}
			op := opp[ti]
			if op != CLOTH_INVALID && tri_comp[op] == cid && tri_bit[op] == cur.side {continue}

			tri_comp[ti] = cid
			tri_bit[ti] = cur.side
			append(&comp_tris, ti)

			tr := tris[ti]
			edges := [3][2]u32{{tr.w[0], tr.w[1]}, {tr.w[1], tr.w[2]}, {tr.w[2], tr.w[0]}}
			for e in edges {
				k := Edge_Key{min(e[0], e[1]), max(e[0], e[1])}
				for he := edge_head[k]; he != CLOTH_INVALID; he = he_next[he] {
					nb := he_tri[he]
					if nb == ti || opp[nb] == CLOTH_INVALID || tri_comp[nb] != CLOTH_INVALID {continue}
					if nb == op || ti == opp[nb] {continue}
					d := linalg.dot(tr.n, tris[nb].n)
					if d <= 0.1 {continue}
					wave_push(&wave, Wave_Node{tri = nb, side = cur.side, cost = cur.cost + (1.0 - min(d, 1.0)) + 1e-4})
				}
			}
			if op != CLOTH_INVALID && tri_comp[op] == CLOTH_INVALID {
				wave_push(&wave, Wave_Node{tri = op, side = 1 - cur.side, cost = cur.cost + 1.0})
			}
		}

		side_area: [2]f32
		side_tris: [2]u32
		side_outward: [2]f32
		side_normal: [2][3]f32
		comp_area := f32(0)
		comp_c_sum := [3]f32{}
		for ti in comp_tris {
			tr := tris[ti]
			s := int(tri_bit[ti])
			side_area[s] += tr.area
			side_tris[s] += 1
			side_outward[s] += tr.area * linalg.dot(tr.centroid - mesh_centroid, tr.n)
			side_normal[s] += tr.n * tr.area
			comp_area += tr.area
			comp_c_sum += tr.centroid * tr.area
		}
		if side_tris[0] == 0 || side_tris[1] == 0 {continue}

		comp_centroid := comp_c_sum / max(comp_area, 1e-8)
		side_local_outward: [2]f32
		for ti in comp_tris {
			tr := tris[ti]
			s := int(tri_bit[ti])
			side_local_outward[s] += tr.area * linalg.dot(tr.centroid - comp_centroid, tr.n)
		}

		outer_side := u8(0)
		if abs(side_outward[0] - side_outward[1]) > comp_area * 1e-3 {
			outer_side = 0 if side_outward[0] > side_outward[1] else 1
		} else if abs(side_local_outward[0] - side_local_outward[1]) > comp_area * 1e-3 {
			outer_side = 0 if side_local_outward[0] > side_local_outward[1] else 1
		} else if abs(side_area[0] - side_area[1]) > comp_area * 1e-4 {
			outer_side = 0 if side_area[0] > side_area[1] else 1
		} else if side_tris[0] != side_tris[1] {
			outer_side = 0 if side_tris[0] > side_tris[1] else 1
		} else {
			dn := side_normal[0] - side_normal[1]
			if abs(dn.z) > 1e-4 {
				outer_side = 0 if dn.z > 0 else 1
			} else if abs(dn.y) > 1e-4 {
				outer_side = 0 if dn.y > 0 else 1
			} else {
				outer_side = 0 if dn.x >= 0 else 1
			}
		}

		for ti in comp_tris {
			tri_side[ti] = .Outer if tri_bit[ti] == outer_side else .Inner
		}
	}

	// 6. Verify both sides carry meaningful area and heal any isolated unpaired gaps
	//    inside the outer sheet that never touch inner-only vertices.
	used_outer := make([]bool, n_welded, context.temp_allocator)
	used_inner := make([]bool, n_welded, context.temp_allocator)
	outer_area := f32(0)
	inner_area := f32(0)
	queue := make([dynamic]u32, 0, n_tris, context.temp_allocator)

	for tr, ti in tris {
		switch tri_side[ti] {
		case .Outer:
			outer_area += tr.area
			for w in tr.w {used_outer[w] = true}
			append(&queue, u32(ti))
		case .Inner:
			inner_area += tr.area
			for w in tr.w {used_inner[w] = true}
		case .Unpaired:
		}
	}
	if outer_area < total_area * 0.20 || inner_area < total_area * 0.20 {
		return {}, false
	}

	for head := 0; head < len(queue); head += 1 {
		cur := queue[head]
		tr := tris[cur]
		edges := [3][2]u32{{tr.w[0], tr.w[1]}, {tr.w[1], tr.w[2]}, {tr.w[2], tr.w[0]}}
		for e in edges {
			k := Edge_Key{min(e[0], e[1]), max(e[0], e[1])}
			for he := edge_head[k]; he != CLOTH_INVALID; he = he_next[he] {
				nb := he_tri[he]
				if tri_side[nb] != .Unpaired {continue}
				nt := tris[nb]
				if linalg.dot(tr.n, nt.n) <= THIN_SHELL_SAME_SHEET_DOT {continue}
				touches_inner_only := false
				for w in nt.w {
					if used_inner[w] && !used_outer[w] {touches_inner_only = true; break}
				}
				if touches_inner_only {continue}
				tri_side[nb] = .Outer
				for w in nt.w {used_outer[w] = true}
				append(&queue, nb)
			}
		}
	}

	// 8. Compact the outer-sheet triangles into a standalone single-sheet sub-mesh.
	orig_to_shell := make([]u32, n_verts, context.temp_allocator)
	for &m in orig_to_shell {m = CLOTH_INVALID}
	s_pos := make([dynamic][3]f32, 0, n_verts / 2, context.temp_allocator)
	s_src := make([dynamic]u32, 0, n_verts / 2, context.temp_allocator)
	s_idx := make([dynamic]u32, 0, len(queue) * 3, context.temp_allocator)

	for tr, ti in tris {
		if tri_side[ti] != .Outer {continue}
		for v in tr.orig {
			sv := orig_to_shell[v]
			if sv == CLOTH_INVALID {
				sv = u32(len(s_pos))
				orig_to_shell[v] = sv
				append(&s_pos, positions[v])
				append(&s_src, v)
			}
			append(&s_idx, sv)
		}
	}
	if len(s_pos) == 0 || len(s_idx) < 3 {return {}, false}

	out_pos, pos_err := make([][3]f32, len(s_pos), allocator)
	out_idx, idx_err := make([]u32, len(s_idx), allocator)
	out_src, src_err := make([]u32, len(s_src), allocator)
	if pos_err != nil || idx_err != nil || src_err != nil {
		delete(out_pos, allocator)
		delete(out_idx, allocator)
		delete(out_src, allocator)
		return {}, false
	}
	copy(out_pos, s_pos[:])
	copy(out_idx, s_idx[:])
	copy(out_src, s_src[:])
	return Thin_Shell_Proxy{
		allocator = allocator,
		positions = out_pos,
		indices   = out_idx,
		src_verts = out_src,
	}, true
}

// Maps full-mesh simulation weights onto an extracted thin-shell proxy while
// preserving pin connectivity: any shell vertex that was reachable from a pinned
// vertex in the original mesh but became disconnected from all pinned vertices
// when inner/seam triangles were stripped (e.g. a small collar clasp or buckle)
// is pinned so it rides rigidly with the animated pose instead of falling free.
cloth_map_thin_shell_weights :: proc(
	full_positions: [][3]f32,
	full_indices: []u32,
	full_weights: []f32,
	shell: Thin_Shell_Proxy,
	allocator := context.allocator,
) -> (shell_weights: []f32, ok: bool) {
	n_full := len(full_positions)
	n_shell := len(shell.positions)
	if n_full == 0 || n_shell == 0 || len(full_weights) != n_full || len(shell.src_verts) != n_shell {
		return nil, false
	}
	err: mem.Allocator_Error
	shell_weights, err = make([]f32, n_shell, allocator)
	if err != nil {return nil, false}

	any_full_pin := false
	for w in full_weights {
		if !(w > 0) {any_full_pin = true; break}
	}
	for src_v, k in shell.src_verts {
		shell_weights[k] = full_weights[src_v] if int(src_v) < n_full else 0
	}
	if !any_full_pin {return shell_weights, true}

	// Weld full-mesh positions once so pin reachability crosses cluster/UV seams.
	Pos_Key :: [3]i32
	v2w := make([]u32, n_full, context.temp_allocator)
	pos_map := make(map[Pos_Key]u32, n_full, context.temp_allocator)
	n_welded := u32(0)
	for p, vi in full_positions {
		key := Pos_Key{
			i32(math.round(p.x * 1e4)),
			i32(math.round(p.y * 1e4)),
			i32(math.round(p.z * 1e4)),
		}
		wi, exists := pos_map[key]
		if !exists {
			wi = n_welded
			n_welded += 1
			pos_map[key] = wi
		}
		v2w[vi] = wi
	}

	bfs_reach :: proc(n_w: int, tri_w: []u32, seeds: []bool) -> []bool {
		head := make([]u32, n_w, context.temp_allocator)
		for &h in head {h = CLOTH_INVALID}
		edge_to := make([dynamic]u32, 0, len(tri_w) * 2, context.temp_allocator)
		edge_next := make([dynamic]u32, 0, len(tri_w) * 2, context.temp_allocator)
		add_e :: proc(head: []u32, to, next: ^[dynamic]u32, u, v: u32) {
			if u == v {return}
			idx := u32(len(to))
			append(to, v)
			append(next, head[u])
			head[u] = idx
		}
		for t := 0; t + 2 < len(tri_w); t += 3 {
			a, b, c := tri_w[t], tri_w[t + 1], tri_w[t + 2]
			add_e(head, &edge_to, &edge_next, a, b)
			add_e(head, &edge_to, &edge_next, b, a)
			add_e(head, &edge_to, &edge_next, b, c)
			add_e(head, &edge_to, &edge_next, c, b)
			add_e(head, &edge_to, &edge_next, c, a)
			add_e(head, &edge_to, &edge_next, a, c)
		}
		vis := make([]bool, n_w, context.temp_allocator)
		q := make([dynamic]u32, 0, n_w, context.temp_allocator)
		for is_seed, wi in seeds {
			if is_seed {vis[wi] = true; append(&q, u32(wi))}
		}
		for h := 0; h < len(q); h += 1 {
			u := q[h]
			for ei := head[u]; ei != CLOTH_INVALID; ei = edge_next[ei] {
				nb := edge_to[ei]
				if !vis[nb] {vis[nb] = true; append(&q, nb)}
			}
		}
		return vis
	}

	full_pin := make([]bool, n_welded, context.temp_allocator)
	for w, vi in full_weights {
		if !(w > 0) {full_pin[v2w[vi]] = true}
	}
	full_tri_w := make([dynamic]u32, 0, len(full_indices), context.temp_allocator)
	for t := 0; t + 2 < len(full_indices); t += 3 {
		i0, i1, i2 := full_indices[t], full_indices[t + 1], full_indices[t + 2]
		if int(i0) >= n_full || int(i1) >= n_full || int(i2) >= n_full {continue}
		append(&full_tri_w, v2w[i0], v2w[i1], v2w[i2])
	}
	orig_tethered := bfs_reach(int(n_welded), full_tri_w[:], full_pin)

	shell_pin := make([]bool, n_welded, context.temp_allocator)
	for w, k in shell_weights {
		if !(w > 0) {shell_pin[v2w[shell.src_verts[k]]] = true}
	}
	shell_tri_w := make([dynamic]u32, 0, len(shell.indices), context.temp_allocator)
	for t := 0; t + 2 < len(shell.indices); t += 3 {
		s0, s1, s2 := shell.indices[t], shell.indices[t + 1], shell.indices[t + 2]
		if int(s0) >= n_shell || int(s1) >= n_shell || int(s2) >= n_shell {continue}
		append(&shell_tri_w, v2w[shell.src_verts[s0]], v2w[shell.src_verts[s1]], v2w[shell.src_verts[s2]])
	}
	shell_tethered := bfs_reach(int(n_welded), shell_tri_w[:], shell_pin)

	for &w, k in shell_weights {
		wi := v2w[shell.src_verts[k]]
		if w > 0 && orig_tethered[wi] && !shell_tethered[wi] {
			w = 0
		}
	}
	return shell_weights, true
}
