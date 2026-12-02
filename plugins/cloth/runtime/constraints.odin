package cloth

import "base:intrinsics"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "mirai:asset"

// The cloth of a triangle mesh, made once on the CPU: its vertices welded across cluster and UV
// seams into particles, with the mass of the area around each one, stretch constraints along its
// edges and dihedral bending constraints across them, both with the compliance their share of the
// surface gives them, geodesic tethers to the nearest pinned particle, and the batches no two
// constraints of which share a particle.

CLOTH_INVALID :: max(u32)
CLOTH_MAX_COLORS :: 64

// What the solver moves of a particle. Only the GPU writes it: a reset fills it from its
// Gpu_Cloth_Rest. 128 bytes matching cloth_common.slang Cloth_Particle.
Gpu_Cloth_Particle :: struct {
	pos_inv_mass: [4]f32, // xyz position in the space of the entity, w 1/kg (0: pinned)
	prev_pos:     [4]f32, // xyz where the substep started
	vel:          [4]f32, // xyz m/s
	prev_ref:     [4]f32, // xyz where the animated pose had it the frame before
	curr_ref:     [4]f32, // xyz where the animated pose has it
	ref_normal:   [4]f32, // xyz the normal of the animated pose
	normal:       [4]f32, // xyz the normal of the cloth around it
	aero:         [4]f32, // xyz m/s^2 the air gives it
}
#assert(size_of(Gpu_Cloth_Particle) == 128)

// What a particle is made of. 96 bytes matching cloth_common.slang Cloth_Rest.
Gpu_Cloth_Rest :: struct {
	pos_inv_area:  [4]f32, // xyz position at bind, w 1/m^2: over a third of the area of its triangles (0: pinned)
	normal_tether: [4]f32, // xyz normal at bind, w metres along the surface to its tether anchor (0: none)
	maps:          [4]f32, // max distance, backstop distance, backstop radius and animation drive, each [0..1] of the Cloth's
	tether_anchor: u32,    // particle; CLOTH_INVALID: none
	corner_first:  u32,    // of its Gpu_Cloth_Corner rows
	corner_count:  u32,
	pad0:          u32,
	influences:    asset.Skin_Vertex, // of the joints of the mesh the entity shows; no weight: it stays at bind
	pad1, pad2:    u32,
}
#assert(size_of(Gpu_Cloth_Rest) == 96)
#assert(size_of(asset.Skin_Vertex) == 24)

Cloth_Constraint_Kind :: enum u32 {
	Stretch = 0,
	Bend    = 1,
}

// 24 bytes matching cloth_common.slang Cloth_Constraint. Stretch: a and b are the ends of an edge,
// rest its length in metres and scale its length squared over the area of its triangles. Bend: a
// and b are the edge two triangles share, c and d the vertices across it, rest their dihedral
// angle in radians (cloth_dihedral) and scale the area of both over the length squared.
Gpu_Cloth_Constraint :: struct {
	a, b, c, d: u32,
	rest:       f32,
	scale:      f32, // what the compliance of the Cloth is multiplied by
}
#assert(size_of(Gpu_Cloth_Constraint) == 24)

// 16 bytes matching cloth_common.slang Cloth_Tri.
Gpu_Cloth_Tri :: struct {
	p0, p1, p2, pad: u32,
}
#assert(size_of(Gpu_Cloth_Tri) == 16)

// A triangle around a particle, as the two others of it in winding order. 8 bytes.
Gpu_Cloth_Corner :: struct {
	b, c: u32,
}
#assert(size_of(Gpu_Cloth_Corner) == 8)

Constraint_Batch :: struct {
	first: u32,
	count: u32,
}

// The mesh a cloth is made of: that of the entity, or its proxy.
Cloth_Sim_Mesh :: struct {
	positions: [][3]f32,
	indices:   []u32,
	maps:      [][4]f32,            // one a vertex (cloth_compute_maps)
	skin:      []asset.Skin_Vertex, // one a vertex, or none: the cloth stays at bind
}

Cloth_Topology :: struct {
	allocator:          mem.Allocator,
	rest:               []Gpu_Cloth_Rest,
	constraints:        []Gpu_Cloth_Constraint, // stretch batches followed by bend batches
	tris:               []Gpu_Cloth_Tri,
	corners:            []Gpu_Cloth_Corner,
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
		delete(t.rest, a)
		delete(t.constraints, a)
		delete(t.tris, a)
		delete(t.corners, a)
		delete(t.vertex_to_particle, a)
		delete(t.stretch_batches, a)
		delete(t.bend_batches, a)
	}
	t^ = {}
}

// The maps of each vertex: how far it may go from the animated pose (0 pins it), how far behind
// that pose its backstop is and how wide, and how much the pose draws it, each as a share of what
// the Cloth says. Auto_Top pins the band at the top of pin_axis and leaves the rest whole;
// Vertex_Colors reads them from red, green, blue and alpha, and is Auto_Top for a mesh no vertex
// of which is painted.
cloth_compute_maps :: proc(
	positions: [][3]f32,
	colors: []u32,
	mode: Cloth_Weight_Mode,
	pin_axis: [3]f32,
	pin_band: f32,
	allocator := context.allocator,
) -> (maps: [][4]f32, ok: bool) {
	n := len(positions)
	if n == 0 {return nil, false}
	err: mem.Allocator_Error
	maps, err = make([][4]f32, n, allocator)
	if err != nil {return nil, false}
	painted := false
	if mode == .Vertex_Colors && len(colors) == n {
		for c in colors {
			if c != 0xffffffff {painted = true; break}
		}
	}
	if painted {
		for c, i in colors {
			maps[i] = {f32(c & 0xff), f32((c >> 8) & 0xff), f32((c >> 16) & 0xff), f32((c >> 24) & 0xff)} / 255
		}
		return maps, true
	}
	axis := pin_axis
	len_a := linalg.length(axis)
	axis = axis / len_a if len_a > 1e-6 else {0, 1, 0}
	lo, hi := max(f32), -max(f32)
	for p in positions {
		d := linalg.dot(p, axis)
		lo = min(lo, d)
		hi = max(hi, d)
	}
	cutoff := hi - max(hi - lo, 1e-5) * clamp(pin_band, 0, 1)
	for p, i in positions {
		maps[i] = {0 if linalg.dot(p, axis) >= cutoff - 1e-5 else 1, 1, 1, 1}
	}
	return maps, true
}

// The signed angle the two triangles of an edge fold by, 0 when they are flat: a to b is the
// edge, c the vertex across it of the triangle (c, a, b) and d that of the other. And how the
// angle changes with each of the four, in that order. False for a triangle without area.
// cloth_solve.comp.slang takes the same steps.
cloth_dihedral :: proc "contextless" (a, b, c, d: [3]f32) -> (angle: f32, grad: [4][3]f32, ok: bool) {
	e := b - a
	na := linalg.cross(a - c, b - c)
	nb := linalg.cross(b - d, a - d)
	e2 := linalg.dot(e, e)
	na2 := linalg.dot(na, na)
	nb2 := linalg.dot(nb, nb)
	if !(e2 > 1e-12 && na2 > 1e-16 && nb2 > 1e-16) {return}
	e_len := math.sqrt(e2)
	angle = math.atan2(linalg.dot(linalg.cross(na, nb), e) / e_len, linalg.dot(na, nb))
	gc := na * (-e_len / na2)
	gd := nb * (-e_len / nb2)
	grad[2] = gc
	grad[3] = gd
	grad[0] = gc * (-linalg.dot(b - c, e) / e2) + gd * (-linalg.dot(b - d, e) / e2)
	grad[1] = gc * (-linalg.dot(c - a, e) / e2) + gd * (-linalg.dot(d - a, e) / e2)
	return angle, grad, true
}

// One XPBD step of a bend constraint on the four particles of its hinge (a, b, c, d), each with
// its inverse mass: alpha is its compliance over the substep squared. As cloth_solve.comp.slang.
cloth_bend_project :: proc "contextless" (x: ^[4][3]f32, w: [4]f32, rest, alpha: f32) {
	angle, grad, ok := cloth_dihedral(x[0], x[1], x[2], x[3])
	if !ok {return}
	// The short way round: a hinge folded past flat on the other side is not a turn away.
	c := angle - rest
	if c > math.PI {c -= math.TAU} else if c < -math.PI {c += math.TAU}
	denom := alpha
	for g, i in grad {denom += w[i] * linalg.dot(g, g)}
	if !(denom > 1e-12) {return}
	lambda := -c / denom
	for g, i in grad {x[i] += g * (w[i] * lambda)}
}

// One XPBD step of a stretch constraint between two particles. As cloth_solve.comp.slang.
cloth_stretch_project :: proc "contextless" (a, b: ^[3]f32, wa, wb, rest, alpha: f32) {
	delta := b^ - a^
	dist := linalg.length(delta)
	if !(wa + wb > 0) || dist <= 1e-6 {return}
	corr := (dist - rest) / (wa + wb + alpha)
	dir := delta / dist
	a^ += dir * (corr * wa)
	b^ -= dir * (corr * wb)
}

@(private)
Sim_Edge :: struct {
	a, b:  u32, // as the first triangle goes round it
	c, d:  u32, // the vertices across it of its first two triangles; CLOTH_INVALID: none
	area:  f32, // of those triangles
	count: u8,
}

// Builds the particles, constraints, tethers, triangles and batches of a cloth. A vertex whose
// max distance map is 0 is pinned.
cloth_build_topology :: proc(mesh: Cloth_Sim_Mesh, allocator := context.allocator) -> (topo: Cloth_Topology, ok: bool) {
	n_verts := len(mesh.positions)
	indices := mesh.indices
	if n_verts == 0 || len(indices) < 3 || len(indices) % 3 != 0 || len(mesh.maps) != n_verts {return}
	if len(mesh.skin) != 0 && len(mesh.skin) != n_verts {return}

	topo.allocator = allocator
	defer if !ok {cloth_topology_destroy(&topo)}

	// 1. Weld coincident positions across cluster and UV seams into unique particles.
	v2p, v2p_err := make([]u32, n_verts, allocator)
	if v2p_err != nil {return}
	topo.vertex_to_particle = v2p

	Pos_Key :: [3]i32
	pos_map := make(map[Pos_Key]u32, n_verts, context.temp_allocator)
	p_pos := make([dynamic][3]f32, 0, n_verts, context.temp_allocator)
	p_vert := make([dynamic]u32, 0, n_verts, context.temp_allocator)
	p_maps := make([dynamic][4]f32, 0, n_verts, context.temp_allocator)
	for pos, vi in mesh.positions {
		if !(abs(pos.x) <= 1e6 && abs(pos.y) <= 1e6 && abs(pos.z) <= 1e6) {return}
		key := Pos_Key{i32(math.round(pos.x * 1e4)), i32(math.round(pos.y * 1e4)), i32(math.round(pos.z * 1e4))}
		m := linalg.clamp(mesh.maps[vi], 0, 1)
		pi, exists := pos_map[key]
		if !exists {
			pi = u32(len(p_pos))
			pos_map[key] = pi
			append(&p_pos, pos)
			append(&p_vert, u32(vi))
			append(&p_maps, m)
		} else {
			// The vertices of a place agree on the tightest of what each says.
			p_maps[pi] = linalg.min(p_maps[pi], m)
		}
		v2p[vi] = pi
	}
	n_particles := len(p_pos)
	pinned :: proc(maps: [][4]f32, p: u32) -> bool {return !(maps[p].x > 0)}

	// 2. Its triangles with area, the area around each particle, and the edges between them.
	tris := make([dynamic]Gpu_Cloth_Tri, 0, len(indices) / 3, context.temp_allocator)
	area := make([]f32, n_particles, context.temp_allocator)
	corner_count := make([]u32, n_particles, context.temp_allocator)
	Edge_Key :: struct {a, b: u32}
	edge_at := make(map[Edge_Key]u32, len(indices), context.temp_allocator)
	edges := make([dynamic]Sim_Edge, 0, len(indices), context.temp_allocator)
	for t := 0; t + 2 < len(indices); t += 3 {
		i0, i1, i2 := indices[t], indices[t + 1], indices[t + 2]
		if int(i0) >= n_verts || int(i1) >= n_verts || int(i2) >= n_verts {continue}
		a, b, c := v2p[i0], v2p[i1], v2p[i2]
		if a == b || b == c || c == a {continue}
		tri_area := 0.5 * linalg.length(linalg.cross(p_pos[b] - p_pos[a], p_pos[c] - p_pos[a]))
		if !(tri_area > 1e-10) {continue}
		append(&tris, Gpu_Cloth_Tri{p0 = a, p1 = b, p2 = c})
		for corner in ([3][3]u32{{a, b, c}, {b, c, a}, {c, a, b}}) {
			area[corner[0]] += tri_area / 3
			corner_count[corner[0]] += 1
			key := Edge_Key{min(corner[0], corner[1]), max(corner[0], corner[1])}
			at, found := edge_at[key]
			if !found {
				edge_at[key] = u32(len(edges))
				append(&edges, Sim_Edge{a = corner[0], b = corner[1], c = corner[2], d = CLOTH_INVALID, area = tri_area, count = 1})
			} else if edge := &edges[at]; edge.count == 1 && edge.c != corner[2] {
				edge.d = corner[2]
				edge.area += tri_area
				edge.count = 2
			}
		}
	}
	if len(tris) == 0 {return}

	// 3. Stretch along every edge and bending across those two triangles share, each with the
	// share of the surface that makes a sheet as stiff whatever the size of its triangles: a
	// membrane of stiffness K gives an edge K * area / length^2, a plate of rigidity B gives a
	// hinge B * length^2 / area.
	Adj_Edge :: struct {to: u32, length: f32}
	adj := make([][dynamic]Adj_Edge, n_particles, context.temp_allocator)
	raw_stretch := make([dynamic]Gpu_Cloth_Constraint, 0, len(edges), context.temp_allocator)
	raw_bend := make([dynamic]Gpu_Cloth_Constraint, 0, len(edges), context.temp_allocator)
	for edge in edges {
		length := linalg.length(p_pos[edge.b] - p_pos[edge.a])
		if !(length > 1e-6) {continue}
		if adj[edge.a] == nil {adj[edge.a] = make([dynamic]Adj_Edge, 0, 6, context.temp_allocator)}
		if adj[edge.b] == nil {adj[edge.b] = make([dynamic]Adj_Edge, 0, 6, context.temp_allocator)}
		append(&adj[edge.a], Adj_Edge{to = edge.b, length = length})
		append(&adj[edge.b], Adj_Edge{to = edge.a, length = length})
		if !pinned(p_maps[:], edge.a) || !pinned(p_maps[:], edge.b) {
			append(&raw_stretch, Gpu_Cloth_Constraint{a = edge.a, b = edge.b, c = CLOTH_INVALID, d = CLOTH_INVALID, rest = length, scale = length * length / edge.area})
		}
		if edge.count != 2 || edge.d == edge.a || edge.d == edge.b {continue}
		if pinned(p_maps[:], edge.a) && pinned(p_maps[:], edge.b) && pinned(p_maps[:], edge.c) && pinned(p_maps[:], edge.d) {continue}
		if angle, _, flat := cloth_dihedral(p_pos[edge.a], p_pos[edge.b], p_pos[edge.c], p_pos[edge.d]); flat {
			append(&raw_bend, Gpu_Cloth_Constraint{a = edge.a, b = edge.b, c = edge.c, d = edge.d, rest = angle, scale = edge.area / (length * length)})
		}
	}

	// 4. Multi-source Dijkstra from all pinned particles for geodesic tether lengths.
	tether_dist := make([]f32, n_particles, context.temp_allocator)
	tether_anchor := make([]u32, n_particles, context.temp_allocator)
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
		if pinned(p_maps[:], u32(i)) {
			tether_anchor[i] = u32(i)
			heap_push(&heap, {u32(i), 0})
		} else {
			tether_dist[i] = max(f32)
			tether_anchor[i] = CLOTH_INVALID
		}
	}
	for len(heap) > 0 {
		cur := heap_pop(&heap)
		if cur.dist > tether_dist[cur.node] {continue}
		for e in adj[cur.node] {
			nd := cur.dist + e.length
			if nd < tether_dist[e.to] {
				tether_dist[e.to] = nd
				tether_anchor[e.to] = tether_anchor[cur.node]
				heap_push(&heap, {e.to, nd})
			}
		}
	}

	// 5. Graph-color stretch and bending constraints into race-free parallel batches.
	colored_stretch, stretch_batches, s_ok := color_constraints(raw_stretch[:], n_particles, 0, allocator)
	topo.stretch_batches = stretch_batches
	if !s_ok {return}
	colored_bend, bend_batches, b_ok := color_constraints(raw_bend[:], n_particles, u32(len(colored_stretch)), allocator)
	topo.bend_batches = bend_batches
	if !b_ok {return}

	err: mem.Allocator_Error
	if topo.constraints, err = make([]Gpu_Cloth_Constraint, len(colored_stretch) + len(colored_bend), allocator); err != nil {return}
	copy(topo.constraints, colored_stretch)
	copy(topo.constraints[len(colored_stretch):], colored_bend)
	if topo.tris, err = make([]Gpu_Cloth_Tri, len(tris), allocator); err != nil {return}
	copy(topo.tris, tris[:])

	// 6. The triangles around each particle, and its normal at bind: that of their areas, as
	// cloth_aero.comp.slang takes it of the live cloth.
	if topo.corners, err = make([]Gpu_Cloth_Corner, len(tris) * 3, allocator); err != nil {return}
	if topo.rest, err = make([]Gpu_Cloth_Rest, n_particles, allocator); err != nil {return}
	first := u32(0)
	for &r, i in topo.rest {
		r.corner_first = first
		first += corner_count[i]
	}
	normals := make([][3]f32, n_particles, context.temp_allocator)
	for tri in tris {
		for corner in ([3][3]u32{{tri.p0, tri.p1, tri.p2}, {tri.p1, tri.p2, tri.p0}, {tri.p2, tri.p0, tri.p1}}) {
			r := &topo.rest[corner[0]]
			topo.corners[r.corner_first + r.corner_count] = {b = corner[1], c = corner[2]}
			r.corner_count += 1
		}
		normal := linalg.cross(p_pos[tri.p1] - p_pos[tri.p0], p_pos[tri.p2] - p_pos[tri.p0])
		normals[tri.p0] += normal
		normals[tri.p1] += normal
		normals[tri.p2] += normal
	}
	for &r, i in topo.rest {
		pin := pinned(p_maps[:], u32(i)) || !(area[i] > 0)
		if pin {topo.pinned_count += 1} else {topo.free_count += 1}
		pos := p_pos[i]
		n2 := linalg.dot(normals[i], normals[i])
		normal := normals[i] / math.sqrt(n2) if n2 > 1e-20 else [3]f32{0, 1, 0}
		tethered := !pin && tether_anchor[i] != CLOTH_INVALID
		r.pos_inv_area = {pos.x, pos.y, pos.z, 0 if pin else 1 / area[i]}
		r.normal_tether = {normal.x, normal.y, normal.z, tether_dist[i] if tethered else 0}
		r.maps = p_maps[i]
		if pin {r.maps.x = 0}
		r.tether_anchor = tether_anchor[i] if tethered else CLOTH_INVALID
		if len(mesh.skin) > 0 {r.influences = mesh.skin[p_vert[i]]}
	}
	return topo, true
}

// Greedy coloring: partitions constraints into contiguous batches where no particle appears twice
// in the same batch, enabling atomic-free GPU XPBD solves. ordered is in the temporary allocator.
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
		if c.c != CLOTH_INVALID {busy |= used[c.c] | used[c.d]}
		avail := ~busy
		color: u32
		if avail != 0 {
			color = u32(intrinsics.count_trailing_zeros(avail))
			bit := u64(1) << color
			used[c.a] |= bit
			used[c.b] |= bit
			if c.c != CLOTH_INVALID {
				used[c.c] |= bit
				used[c.d] |= bit
			}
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
	return ordered, batches, true
}
