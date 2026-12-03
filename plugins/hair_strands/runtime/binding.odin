package hair_strands

import "core:math"
import "core:math/linalg"
import "core:mem"
import "mirai:std/geom"

// Pure CPU barycentric triangle binding for GPU hair strands:
// - Binds arbitrary authored guide polylines to the nearest scalp triangle by
//   exact closest-point-on-triangle projection, storing (primitive_id, bary_u,
//   bary_v, normal_offset) and per-point rest offsets in the triangle's local
//   orthonormal (T, B, N) frame.
// - Procedurally generates area-weighted hair/fur strands across scalp triangles
//   matching a growth hemisphere when no custom guide curves are supplied.
// - Builds the procedural quad-strip ribbon mesh geometry and decodes its
//   cluster-reordered Pose_Slot vertex map cleanly.

HAIR_MAX_POINTS_PER_STRAND :: 32
HAIR_MAX_RENDER_STRANDS :: 32768
HAIR_MAX_RENDER_PER_GUIDE :: 16
HAIR_MAX_RIBBON_VERTS :: 2 * HAIR_MAX_RENDER_STRANDS * HAIR_MAX_POINTS_PER_STRAND

Gpu_Hair_Root :: struct {
	primitive:     u32, // (cluster_ordinal << PRIMITIVE_TRIANGLE_BITS) | local_triangle
	bary_u:        f32, // barycentric weight for corner B (A = 1 - u - v)
	bary_v:        f32, // barycentric weight for corner C
	normal_offset: f32, // signed offset along live triangle normal (m)
	point_first:   u32,
	point_count:   u32,
	root_width:    f32,
	tip_width:     f32,
}
#assert(size_of(Gpu_Hair_Root) == 32)

Gpu_Hair_Point :: struct {
	pos_seg_len:   [4]f32, // xyz = position (object space), w = rest segment length from k-1
	vel_bend_len:  [4]f32, // xyz = velocity (object space), w = rest 2-hop bend length from k-2
	rest_local:    [4]f32, // xyz = rest offset in scalp triangle TBN frame, w = stiffness weight [0..1]
	prev_root:     [4]f32, // xyz on point 0: previous frame root position
}
#assert(size_of(Gpu_Hair_Point) == 64)

// Per-render-strand binding to its own scalp triangle (so child strands spread
// smoothly across neighboring scalp triangles independent of tessellation).
// Tangential offset components spiral along the strand; z varies its length.
Gpu_Hair_Render_Strand :: struct {
	guide0, guide1:    u32,
	primitive:         u32,
	weight0:           f32,
	bary_u, bary_v:    f32,
	normal_offset:     f32,
	pad0:              u32,
	rest_local_offset: [3]f32,
	pad1:              u32,
}
#assert(size_of(Gpu_Hair_Render_Strand) == 48)

hair_render_count :: proc "contextless" (guides: int, points, per_guide: u32) -> (u32, bool) {
	if guides <= 0 || guides > HAIR_MAX_ROOTS || points < 2 || points > HAIR_MAX_POINTS_PER_STRAND ||
	   per_guide == 0 || per_guide > HAIR_MAX_RENDER_PER_GUIDE {return 0, false}
	render_count := u32(guides) * per_guide
	return render_count, render_count <= HAIR_MAX_RENDER_STRANDS &&
		render_count * points * 2 <= HAIR_MAX_RIBBON_VERTS && guides * int(points) <= HAIR_MAX_POINTS
}

Hair_Groom_Data :: struct {
	allocator:         mem.Allocator,
	roots:             []Gpu_Hair_Root,
	points:            []Gpu_Hair_Point,
	points_per_strand: u32,
}

// The longest strand of a groom at rest, root to tip, in metres: no point of one gets farther
// from its root. Before the points of its roots are offset into a pool.
hair_groom_reach :: proc(g: Hair_Groom_Data) -> (reach: f32) {
	for root in g.roots {
		if u64(root.point_first) + u64(root.point_count) > u64(len(g.points)) {continue}
		length := abs(root.normal_offset)
		for point in g.points[root.point_first:][:root.point_count] {length += point.pos_seg_len.w}
		reach = max(reach, length)
	}
	return
}

hair_groom_destroy :: proc(g: ^Hair_Groom_Data) {
	if g == nil {return}
	if g.allocator.procedure != nil {
		delete(g.roots, g.allocator)
		delete(g.points, g.allocator)
	}
	g^ = {}
}

// Orthonormal frame (T, B, N) matching hair_sim.comp.slang triangle_frame().
hair_triangle_frame :: proc "contextless" (a, b, c: [3]f32) -> (T, B, N: [3]f32) {
	ab := b - a
	ac := c - a
	fn := linalg.cross(ab, ac)
	fn2 := linalg.dot(fn, fn)
	N = fn / math.sqrt(fn2) if fn2 > 1e-20 else {0, 1, 0}
	ab2 := linalg.dot(ab, ab)
	if ab2 > 1e-20 {
		t0 := ab / math.sqrt(ab2)
		t0 = t0 - N * linalg.dot(N, t0)
		t2 := linalg.dot(t0, t0)
		T = t0 / math.sqrt(t2) if t2 > 1e-20 else {1, 0, 0}
		B = linalg.cross(N, T)
	} else {
		// Duff orthonormal fallback matching common.slang make_basis.
		s := f32(1) if N.z >= 0 else f32(-1)
		k := -1.0 / (s + N.z)
		xy := N.x * N.y * k
		T = {1.0 + s * N.x * N.x * k, s * xy, -s * N.x}
		B = {xy, s + N.y * N.y * k, -N.y}
	}
	return
}

// Exact closest point on triangle (a, b, c) to query point p (Ericson Voronoi regions).
// Returns closest point q and barycentric coordinates (u, v) for corners (b, c) with w = 1 - u - v.
hair_closest_point_on_triangle :: proc "contextless" (p, a, b, c: [3]f32) -> (q: [3]f32, u, v: f32) {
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
	q = a + ab * u + ac * v
	return
}

// Reconstructs a bound root and control point position on a (possibly deformed) scalp triangle.
hair_eval_bound_point :: proc "contextless" (a, b, c: [3]f32, root: Gpu_Hair_Root, local_offset: [3]f32) -> [3]f32 {
	T, B, N := hair_triangle_frame(a, b, c)
	w := max(f32(0), 1.0 - root.bary_u - root.bary_v)
	live_root := a * w + b * root.bary_u + c * root.bary_v + N * root.normal_offset
	return live_root + T * local_offset.x + B * local_offset.y + N * local_offset.z
}

// Binds explicit guide strand polylines (each of length `points_per_strand`, packed
// contiguously in `guide_points`) onto the nearest scalp mesh triangle.
hair_bind_guides :: proc(
	scalp_positions: [][3]f32,
	scalp_indices: []u32,
	scalp_primitives: []u32,
	guide_points: [][3]f32,
	points_per_strand: u32,
	root_width: f32,
	tip_width: f32,
	allocator := context.allocator,
) -> (groom: Hair_Groom_Data, ok: bool) {
	tri_count := len(scalp_indices) / 3
	if !hair_scalp_valid(scalp_positions, scalp_indices, scalp_primitives) {return {}, false}
	if points_per_strand < 2 || points_per_strand > HAIR_MAX_POINTS_PER_STRAND {return {}, false}
	if len(guide_points) == 0 || len(guide_points) % int(points_per_strand) != 0 {return {}, false}

	strand_count := len(guide_points) / int(points_per_strand)
	if _, fits := hair_render_count(strand_count, points_per_strand, 1); !fits {return {}, false}
	for p in guide_points {if !hair_position_valid(p) {return {}, false}}
	roots, r_err := make([]Gpu_Hair_Root, strand_count, allocator)
	if r_err != nil {return {}, false}
	pts, p_err := make([]Gpu_Hair_Point, len(guide_points), allocator)
	if p_err != nil {
		delete(roots, allocator)
		return {}, false
	}

	for s in 0 ..< strand_count {
		base_idx := s * int(points_per_strand)
		r_pos := guide_points[base_idx]

		best_d2 := max(f32)
		best_tri := -1
		best_q := [3]f32{}
		best_u, best_v := f32(0), f32(0)

		for t in 0 ..< tri_count {
			a := scalp_positions[scalp_indices[t * 3 + 0]]
			b := scalp_positions[scalp_indices[t * 3 + 1]]
			c := scalp_positions[scalp_indices[t * 3 + 2]]
			if linalg.length2(linalg.cross(b - a, c - a)) <= 1e-20 {continue}
			q, u, v := hair_closest_point_on_triangle(r_pos, a, b, c)
			diff := r_pos - q
			d2 := linalg.dot(diff, diff)
			if d2 < best_d2 {
				best_d2 = d2
				best_tri = t
				best_q = q
				best_u = u
				best_v = v
			}
		}

		if best_tri < 0 {
			delete(pts, allocator)
			delete(roots, allocator)
			return {}, false
		}
		a := scalp_positions[scalp_indices[best_tri * 3 + 0]]
		b := scalp_positions[scalp_indices[best_tri * 3 + 1]]
		c := scalp_positions[scalp_indices[best_tri * 3 + 2]]
		T, B, N := hair_triangle_frame(a, b, c)
		norm_off := linalg.dot(r_pos - best_q, N)
		anchor := best_q + N * norm_off

		roots[s] = Gpu_Hair_Root{
			primitive     = scalp_primitives[best_tri],
			bary_u        = best_u,
			bary_v        = best_v,
			normal_offset = norm_off,
			point_first   = u32(base_idx),
			point_count   = points_per_strand,
			root_width    = max(root_width, 1e-4),
			tip_width     = max(tip_width, 1e-4),
		}

		for k in 0 ..< int(points_per_strand) {
			pk := guide_points[base_idx + k]
			delta := pk - anchor
			local_off := [3]f32{linalg.dot(delta, T), linalg.dot(delta, B), linalg.dot(delta, N)}
			seg_l := linalg.length(pk - guide_points[base_idx + k - 1]) if k >= 1 else 0
			bend_l := linalg.length(pk - guide_points[base_idx + k - 2]) if k >= 2 else 0
			// Taper rest-shape stiffness from 1.0 near root to 0.25 at tip for natural motion.
			frac := f32(k) / f32(points_per_strand - 1)
			stiff := 1.0 - 0.75 * frac
			pts[base_idx + k] = Gpu_Hair_Point{
				pos_seg_len   = {pk.x, pk.y, pk.z, seg_l},
				vel_bend_len  = {0, 0, 0, bend_l},
				rest_local    = {local_off.x, local_off.y, local_off.z, stiff},
				prev_root     = {anchor.x, anchor.y, anchor.z, 0} if k == 0 else {},
			}
		}
	}

	return Hair_Groom_Data{
		allocator         = allocator,
		roots             = roots,
		points            = pts,
		points_per_strand = points_per_strand,
	}, true
}

@(private = "file")
hair_hash :: proc "contextless" (v: u32) -> u32 {
	s := v * 747796405 + 2891336453
	w := ((s >> ((s >> 28) + 4)) ~ s) * 277803737
	return (w >> 22) ~ w
}

@(private = "file")
hair_rand01 :: proc "contextless" (seed: ^u32) -> f32 {
	seed^ = hair_hash(seed^)
	return f32(seed^ >> 8) * (1.0 / 16777216.0)
}

@(private)
hair_position_valid :: proc "contextless" (p: [3]f32) -> bool {
	return abs(p.x) <= max(f32) && abs(p.y) <= max(f32) && abs(p.z) <= max(f32)
}

@(private)
hair_scalp_valid :: proc "contextless" (positions: [][3]f32, indices, primitives: []u32) -> bool {
	if len(primitives) == 0 || len(indices) % 3 != 0 || len(indices) / 3 != len(primitives) {return false}
	for i in indices {if int(i) >= len(positions) {return false}}
	for p in positions {if !hair_position_valid(p) {return false}}
	return true
}

@(private)
Hair_Scalp_Height :: struct {
	axis: [3]f32,
	cut:  f32,
}

@(private)
hair_scalp_height :: proc "contextless" (positions: [][3]f32, axis: [3]f32, height: f32) -> Hair_Scalp_Height {
	n := [3]f32{0, 1, 0}
	if linalg.length2(axis) > 1e-12 {n = linalg.normalize(axis)}
	if !(height > 0) {return {n, -max(f32)}}
	lo, hi := max(f32), -max(f32)
	for p in positions {
		h := linalg.dot(p, n)
		lo, hi = min(lo, h), max(hi, h)
	}
	return {n, linalg.lerp(lo, hi, min(height, 1))}
}

@(private)
Hair_Scalp_Region :: struct {
	corners: [4][2]f32,
	areas:   [2]f32, // fractions of the original triangle area
}

// Clip against the height plane in barycentric space. The result is a fan of at most two triangles.
@(private)
hair_scalp_region :: proc "contextless" (a, b, c: [3]f32, height: Hair_Scalp_Height) -> (region: Hair_Scalp_Region) {
	bary := [3][2]f32{{}, {1, 0}, {0, 1}}
	h := [3]f32{linalg.dot(a, height.axis), linalg.dot(b, height.axis), linalg.dot(c, height.axis)}
	count := 0
	for i in 0 ..< 3 {
		j := (i + 1) % 3
		if h[i] >= height.cut {
			region.corners[count] = bary[i]
			count += 1
		}
		if (h[i] >= height.cut) != (h[j] >= height.cut) {
			f := (height.cut - h[i]) / (h[j] - h[i])
			region.corners[count] = linalg.lerp(bary[i], bary[j], f)
			count += 1
		}
	}
	for i in 0 ..< max(count - 2, 0) {
		u, v := region.corners[i + 1] - region.corners[0], region.corners[i + 2] - region.corners[0]
		region.areas[i] = abs(u.x * v.y - u.y * v.x)
	}
	return
}

@(private)
hair_scalp_sample :: proc "contextless" (region: Hair_Scalp_Region, rng: ^u32) -> [2]f32 {
	i := 1 if hair_rand01(rng) * (region.areas.x + region.areas.y) >= region.areas.x else 0
	r, t := math.sqrt(hair_rand01(rng)), hair_rand01(rng)
	return (1 - r) * region.corners[0] + r * linalg.lerp(region.corners[i + 1], region.corners[i + 2], t)
}

// Procedurally scatters `strand_count` roots area-weighted across scalp triangles
// whose face normal meets `dot(N, growth_axis) >= growth_min_dot`, and grows each
// strand outward along its triangle normal by `strand_length`.
hair_generate_procedural :: proc(
	scalp_positions: [][3]f32,
	scalp_indices: []u32,
	scalp_primitives: []u32,
	strand_count: u32,
	points_per_strand: u32,
	strand_length: f32,
	root_width: f32,
	tip_width: f32,
	growth_axis: [3]f32,
	growth_min_dot: f32,
	seed: u32 = 1,
	allocator := context.allocator,
	scalp_min_height: f32 = 0,
) -> (groom: Hair_Groom_Data, ok: bool) {
	if !hair_scalp_valid(scalp_positions, scalp_indices, scalp_primitives) {return {}, false}
	pps := clamp(points_per_strand, u32(2), HAIR_MAX_POINTS_PER_STRAND)
	if _, fits := hair_render_count(int(strand_count), pps, 1); !fits {return {}, false}
	slen := max(strand_length, f32(0.01))
	height := hair_scalp_height(scalp_positions, growth_axis, scalp_min_height)
	tri_count := len(scalp_primitives)
	cdf, err := make([]f32, tri_count, context.temp_allocator)
	if err != nil {return {}, false}
	defer delete(cdf, context.temp_allocator)
	total_area := f32(0)
	for t in 0 ..< tri_count {
		a := scalp_positions[scalp_indices[t * 3 + 0]]
		b := scalp_positions[scalp_indices[t * 3 + 1]]
		c := scalp_positions[scalp_indices[t * 3 + 2]]
		fn := linalg.cross(b - a, c - a)
		area := 0.5 * linalg.length(fn)
		if area > 1e-8 && linalg.dot(fn, height.axis) >= 2 * area * growth_min_dot {
			region := hair_scalp_region(a, b, c, height)
			total_area += area * (region.areas.x + region.areas.y)
		}
		cdf[t] = total_area
	}
	if !(total_area > 1e-8 && total_area <= max(f32)) {return {}, false}

	n_strands := int(strand_count)
	n_points := n_strands * int(pps)
	roots, r_err := make([]Gpu_Hair_Root, n_strands, allocator)
	if r_err != nil {return {}, false}
	pts, p_err := make([]Gpu_Hair_Point, n_points, allocator)
	if p_err != nil {
		delete(roots, allocator)
		return {}, false
	}

	rng := seed if seed != 0 else u32(1)
	seg_len := slen / f32(pps - 1)

	for s in 0 ..< n_strands {
		// Stratified area pick so roots distribute evenly across the scalp.
		pick := min((f32(s) + hair_rand01(&rng)) / f32(n_strands), 0.99999994) * total_area
		lo, hi := 0, tri_count - 1
		for lo < hi {
			mid := (lo + hi) / 2
			if cdf[mid] <= pick {lo = mid + 1} else {hi = mid}
		}
		t := lo

		a := scalp_positions[scalp_indices[t * 3 + 0]]
		b := scalp_positions[scalp_indices[t * 3 + 1]]
		c := scalp_positions[scalp_indices[t * 3 + 2]]
		uv := hair_scalp_sample(hair_scalp_region(a, b, c, height), &rng)
		u, v := uv.x, uv.y
		_, _, N := hair_triangle_frame(a, b, c)
		root_p := a + (b-a) * u + (c-a) * v

		base_idx := s * int(pps)
		roots[s] = Gpu_Hair_Root{
			primitive     = scalp_primitives[t],
			bary_u        = u,
			bary_v        = v,
			normal_offset = 0,
			point_first   = u32(base_idx),
			point_count   = pps,
			root_width    = max(root_width, 1e-4),
			tip_width     = max(tip_width, 1e-4),
		}

		for k in 0 ..< int(pps) {
			dist_n := f32(k) * seg_len
			pk := root_p + N * dist_n
			frac := f32(k) / f32(pps - 1)
			stiff := 1.0 - 0.75 * frac
			pts[base_idx + k] = Gpu_Hair_Point{
				pos_seg_len   = {pk.x, pk.y, pk.z, seg_len if k >= 1 else 0},
				vel_bend_len  = {0, 0, 0, seg_len * 2 if k >= 2 else 0},
				rest_local    = {0, 0, dist_n, stiff},
				prev_root     = {root_p.x, root_p.y, root_p.z, 0} if k == 0 else {},
			}
		}
	}

	return Hair_Groom_Data{
		allocator         = allocator,
		roots             = roots,
		points            = pts,
		points_per_strand = pps,
	}, true
}

@(private = "file")
Hair_Point_Grid :: struct {
	heads:     map[[3]i32]int,
	next:      []int,
	origin:    [3]f32,
	cell_size: f32,
	inv_cell:  f32,
}

@(private = "file")
hair_grid_cell :: proc "contextless" (p, origin: [3]f32, inv_cell: f32) -> [3]i32 {
	d := (p - origin) * inv_cell
	return {i32(math.floor(d.x)), i32(math.floor(d.y)), i32(math.floor(d.z))}
}

@(private = "file")
hair_point_grid_build :: proc(pts: [][3]f32, allocator := context.temp_allocator) -> (grid: Hair_Point_Grid, ok: bool) {
	n := len(pts)
	if n == 0 {return {}, true}
	lo, hi := [3]f32{max(f32), max(f32), max(f32)}, [3]f32{-max(f32), -max(f32), -max(f32)}
	for p in pts {lo = linalg.min(lo, p); hi = linalg.max(hi, p)}
	ext := hi - lo
	diag := linalg.length(ext)
	area_est := max(ext.x * ext.y + ext.y * ext.z + ext.z * ext.x, diag * diag * 0.1)
	cell := max(math.sqrt(area_est / f32(n)) * 1.5, diag * 0.005, f32(1e-4))
	heads, h_err := make(map[[3]i32]int, n, allocator)
	next, n_err := make([]int, n, allocator)
	if h_err != nil || n_err != nil {return {}, false}
	inv := 1.0 / cell
	for p, i in pts {
		c := hair_grid_cell(p, lo, inv)
		prev, found := heads[c]
		next[i] = prev if found else -1
		heads[c] = i
	}
	return Hair_Point_Grid{heads = heads, next = next, origin = lo, cell_size = cell, inv_cell = inv}, true
}

@(private = "file")
hair_point_grid_nearest_other :: proc(grid: ^Hair_Point_Grid, pts: [][3]f32, idx: int) -> (neighbor: int, best_d2: f32) {
	n := len(pts)
	if n <= 1 {return idx, 0}
	q := pts[idx]
	c0 := hair_grid_cell(q, grid.origin, grid.inv_cell)
	neighbor = -1
	best_d2 = max(f32)
	MAX_RING :: 8
	for ring in i32(0) ..= MAX_RING {
		for dz in -ring ..= ring {
			for dy in -ring ..= ring {
				for dx in -ring ..= ring {
					if max(abs(dx), max(abs(dy), abs(dz))) != ring {continue}
					cell := c0 + {dx, dy, dz}
					head, found := grid.heads[cell]
					if !found {continue}
					for j := head; j >= 0; j = grid.next[j] {
						if j == idx {continue}
						d := linalg.length2(pts[j] - q)
						if d < best_d2 {neighbor, best_d2 = j, d}
					}
				}
			}
		}
		// Any point in shell >= ring+1 is at distance >= ring * cell_size from q inside c0.
		bound := f32(ring) * grid.cell_size
		if neighbor >= 0 && best_d2 <= bound * bound {return neighbor, best_d2}
	}
	// Rare outlier further than MAX_RING cells from all other guides: exact fallback.
	for p, j in pts {
		if j == idx {continue}
		d := linalg.length2(p - q)
		if d < best_d2 {neighbor, best_d2 = j, d}
	}
	if neighbor < 0 {return idx, 0}
	return neighbor, best_d2
}

@(private)
hair_render_bindings :: proc(
	groom: Hair_Groom_Data, per_guide, seed: u32,
	positions: [][3]f32, indices, primitives: []u32, height: Hair_Scalp_Height,
	allocator: mem.Allocator,
) -> (bindings: []Gpu_Hair_Render_Strand, spread: f32, ok: bool) {
	count, fits := hair_render_count(len(groom.roots), groom.points_per_strand, per_guide)
	if !fits {return}
	if per_guide > 1 && !hair_scalp_valid(positions, indices, primitives) {return}
	rows, err := make([]Gpu_Hair_Render_Strand, count, allocator)
	if err != nil {return}
	defer if !ok {delete(rows, allocator)}
	if per_guide == 1 {
		for root, guide in groom.roots {
			rows[guide] = {
				guide0        = u32(guide),
				guide1        = u32(guide),
				primitive     = root.primitive,
				weight0       = 1,
				bary_u        = root.bary_u,
				bary_v        = root.bary_v,
				normal_offset = root.normal_offset,
			}
		}
		return rows, 0, true
	}

	scratch := context.temp_allocator
	tri_count := len(primitives)
	triangles, t_err := make(map[u32]int, tri_count, scratch)
	if t_err != nil {return}
	for primitive, i in primitives {triangles[primitive] = i}

	// Build spatial grid over guide roots for O(N) nearest-guide lookup.
	guide_pos, gp_err := make([][3]f32, len(groom.roots), scratch)
	if gp_err != nil {return}
	for root, g in groom.roots {guide_pos[g] = groom.points[root.point_first].pos_seg_len.xyz}
	guide_grid, gg_ok := hair_point_grid_build(guide_pos, scratch)
	if !gg_ok {return}

	// Precompute eligible scalp triangles and bin them into a spatial grid so
	// child strands distribute smoothly across the local scalp neighborhood
	// independent of scalp tessellation.
	Scalp_Tri :: struct {
		tri_idx: int,
		normal:  [3]f32,
		area:    f32,
		region:  Hair_Scalp_Region,
	}
	scalp_tris, st_err := make([]Scalp_Tri, tri_count, scratch)
	tri_valid, tv_err := make([]bool, tri_count, scratch)
	tri_stamp, ts_err := make([]u32, tri_count, scratch)
	if st_err != nil || tv_err != nil || ts_err != nil {return}

	smin, smax := [3]f32{max(f32), max(f32), max(f32)}, [3]f32{-max(f32), -max(f32), -max(f32)}
	for p in positions {smin = linalg.min(smin, p); smax = linalg.max(smax, p)}
	scalp_diag := linalg.length(smax - smin)
	tri_cell := max(scalp_diag / 24.0, guide_grid.cell_size, f32(1e-4))
	tri_inv := 1.0 / tri_cell
	tri_max_cell := hair_grid_cell(smax, smin, tri_inv)

	Tri_Entry :: struct {tri: int, next: int}
	tri_heads, th_err := make(map[[3]i32]int, tri_count, scratch)
	tri_entries := make([dynamic]Tri_Entry, 0, tri_count * 2, scratch)
	if th_err != nil {return}

	for t in 0 ..< tri_count {
		a := positions[indices[3 * t]]
		b := positions[indices[3 * t + 1]]
		c := positions[indices[3 * t + 2]]
		fn := linalg.cross(b - a, c - a)
		area := 0.5 * linalg.length(fn)
		if area <= 1e-8 {continue}
		region := hair_scalp_region(a, b, c, height)
		clipped := area * (region.areas.x + region.areas.y)
		if clipped <= 1e-10 {continue}
		scalp_tris[t] = {tri_idx = t, normal = fn / (2 * area), area = clipped, region = region}
		tri_valid[t] = true
		tmin := linalg.min(a, linalg.min(b, c))
		tmax := linalg.max(a, linalg.max(b, c))
		c0 := hair_grid_cell(tmin, smin, tri_inv)
		c1 := hair_grid_cell(tmax, smin, tri_inv)
		for cz in c0.z ..= c1.z {
			for cy in c0.y ..= c1.y {
				for cx in c0.x ..= c1.x {
					cell := [3]i32{cx, cy, cz}
					prev, found := tri_heads[cell]
					idx := len(tri_entries)
					if _, a_err := append(&tri_entries, Tri_Entry{tri = t, next = prev if found else -1}); a_err != nil {return}
					tri_heads[cell] = idx
				}
			}
		}
	}

	local_cands := make([dynamic]int, 0, 64, scratch)
	stamp := u32(0)

	for root, guide in groom.roots {
		at := u32(guide) * per_guide
		rows[at] = {
			guide0        = u32(guide),
			guide1        = u32(guide),
			primitive     = root.primitive,
			weight0       = 1,
			bary_u        = root.bary_u,
			bary_v        = root.bary_v,
			normal_offset = root.normal_offset,
		}
		guide_tri, found := triangles[root.primitive]
		if !found {return}
		ga := positions[indices[3 * guide_tri]]
		gb := positions[indices[3 * guide_tri + 1]]
		gc := positions[indices[3 * guide_tri + 2]]
		guide_t, guide_b, guide_n := hair_triangle_frame(ga, gb, gc)
		guide_region := scalp_tris[guide_tri].region if tri_valid[guide_tri] else hair_scalp_region(ga, gb, gc, height)

		root_p := guide_pos[guide]
		neighbor, nearest := hair_point_grid_nearest_other(&guide_grid, guide_pos, guide)
		other := groom.roots[neighbor]
		length, rest_difference := f32(0), f32(0)
		for point, k in groom.points[root.point_first:][:root.point_count] {
			length += point.pos_seg_len.w
			neighbor_rest := groom.points[other.point_first + u32(k)].rest_local.xyz
			rest_difference = max(rest_difference, linalg.length(point.rest_local.xyz - neighbor_rest))
		}
		root_extra := max(abs(root.normal_offset) - abs(other.normal_offset), 0)
		radius := clamp(0.65 * math.sqrt(nearest), 0.025 * length, 0.2 * length) if (neighbor != guide && nearest > 0) else 0.08 * length
		radius = min(radius, max(scalp_diag, f32(1e-3)))
		radius2 := radius * radius

		// Gather eligible scalp triangles in the local neighborhood around root_p.
		clear(&local_cands)
		stamp += 1
		if tri_valid[guide_tri] {
			tri_stamp[guide_tri] = stamp
			append(&local_cands, guide_tri)
		}
		q0 := linalg.max(hair_grid_cell(root_p - radius, smin, tri_inv), [3]i32{0, 0, 0})
		q1 := linalg.min(hair_grid_cell(root_p + radius, smin, tri_inv), tri_max_cell)
		for cz in q0.z ..= q1.z {
			for cy in q0.y ..= q1.y {
				for cx in q0.x ..= q1.x {
					head, has_cell := tri_heads[{cx, cy, cz}]
					if !has_cell {continue}
					for e := head; e >= 0; e = tri_entries[e].next {
						t := tri_entries[e].tri
						if tri_stamp[t] == stamp {continue}
						tri_stamp[t] = stamp
						st := scalp_tris[t]
						if linalg.dot(st.normal, guide_n) < 0.25 {continue}
						ta := positions[indices[3 * t]]
						tb := positions[indices[3 * t + 1]]
						tc := positions[indices[3 * t + 2]]
						p_near, _, _ := hair_closest_point_on_triangle(root_p, ta, tb, tc)
						if linalg.length2(p_near - root_p) > radius2 {continue}
						append(&local_cands, t)
					}
				}
			}
		}

		root_uv := [2]f32{root.bary_u, root.bary_v}
		rng := hair_hash(seed ~ u32(guide))
		for i in 1 ..< per_guide {
			chosen_tri := guide_tri
			uv: [2]f32
			placed := false
			if len(local_cands) > 0 {
				// Sample uniformly on the tangent-plane disk around root_p and project
				// onto the nearest local neighborhood scalp triangle so coverage is
				// uniform and independent of scalp tessellation.
				theta := 2 * math.PI * hair_rand01(&rng)
				dist_r := radius * math.sqrt(0.04 + 0.96 * hair_rand01(&rng))
				target := root_p + (guide_t * math.cos(theta) + guide_b * math.sin(theta)) * dist_r
				best_d2 := max(f32)
				best_tri := -1
				best_q := [3]f32{}
				best_u, best_v := f32(0), f32(0)
				for t in local_cands {
					ta := positions[indices[3 * t]]
					tb := positions[indices[3 * t + 1]]
					tc := positions[indices[3 * t + 2]]
					q, bu, bv := hair_closest_point_on_triangle(target, ta, tb, tc)
					d2 := linalg.length2(target - q)
					if d2 < best_d2 {
						best_d2 = d2
						best_tri = t
						best_q = q
						best_u, best_v = bu, bv
					}
				}
				if best_tri >= 0 && linalg.dot(best_q, height.axis) >= height.cut - 1e-6 &&
				   linalg.length2(best_q - root_p) > 1e-12 {
					chosen_tri = best_tri
					uv = {best_u, best_v}
					placed = true
				}
			}
			if !placed {
				sample_uv := hair_scalp_sample(guide_region, &rng)
				delta := sample_uv - root_uv
				dist := linalg.length((gb - ga) * delta.x + (gc - ga) * delta.y)
				uv = root_uv + delta * min(1, radius / max(dist, 1e-6))
				chosen_tri = guide_tri
			}

			angle := 2 * math.PI * hair_rand01(&rng)
			curl := (0.05 + 0.2 * hair_rand01(&rng)) * radius
			offset := [3]f32{math.cos(angle) * curl, math.sin(angle) * curl, (hair_rand01(&rng) - 0.5) * radius}
			weight := 0.65 + 0.3 * hair_rand01(&rng)
			normal_off := linalg.lerp(other.normal_offset, root.normal_offset, weight)
			rows[at + i] = {
				guide0            = u32(guide),
				guide1            = u32(neighbor),
				primitive         = primitives[chosen_tri],
				weight0           = weight,
				bary_u            = uv.x,
				bary_v            = uv.y,
				normal_offset     = normal_off,
				rest_local_offset = offset,
			}
			spread = max(spread, root_extra + (1 - weight) * rest_difference + 2 * curl + abs(offset.z))
		}
	}
	return rows, spread, true
}

// Builds a quad-strip ribbon mesh geometry for `strand_count` strands x `points_per_strand`
// control points. Vertex `orig = strand * (points_per_strand * 2) + k * 2 + side`
// maps losslessly back after cluster cooking via the exact `origins` u32 slice.
hair_build_ribbon_geometry :: proc(
	strand_count: u32,
	points_per_strand: u32,
	allocator := context.temp_allocator,
) -> (mesh: geom.Mesh, ok: bool) {
	if strand_count == 0 || points_per_strand < 2 || strand_count > HAIR_MAX_RENDER_STRANDS || points_per_strand > HAIR_MAX_POINTS_PER_STRAND {
		return {}, false
	}
	v_per_strand := int(points_per_strand) * 2
	t_per_strand := int(points_per_strand - 1) * 2
	total_v := int(strand_count) * v_per_strand
	total_i := int(strand_count) * t_per_strand * 3

	positions, p_err := make([][3]f32, total_v, allocator)
	normals, n_err := make([][3]f32, total_v, allocator)
	uvs, u_err := make([][2]f32, total_v, allocator)
	indices, i_err := make([]u32, total_i, allocator)
	if p_err != nil || n_err != nil || u_err != nil || i_err != nil {
		delete(positions, allocator)
		delete(normals, allocator)
		delete(uvs, allocator)
		delete(indices, allocator)
		return {}, false
	}

	for s in u32(0) ..< strand_count {
		v_base := int(s) * v_per_strand
		i_base := int(s) * t_per_strand * 3
		sx := f32(s % 256) * 0.01
		sy := f32(s / 256) * 0.01
		for k in u32(0) ..< points_per_strand {
			v_uv := f32(k) / f32(points_per_strand - 1)
			for side in u32(0) ..< 2 {
				vi := v_base + int(k) * 2 + int(side)
				positions[vi] = {sx + f32(side) * 0.002, sy, f32(k) * 0.01}
				normals[vi] = {0, 1, 0}
				uvs[vi] = {f32(side), v_uv}
			}
			if k + 1 < points_per_strand {
				a := u32(v_base + int(k) * 2)
				b := a + 1
				c := a + 2
				d := a + 3
				ti := i_base + int(k) * 6
				indices[ti + 0] = a
				indices[ti + 1] = b
				indices[ti + 2] = c
				indices[ti + 3] = b
				indices[ti + 4] = d
				indices[ti + 5] = c
			}
		}
	}
	return geom.Mesh{
		positions = positions,
		normals   = normals,
		uvs       = uvs,
		indices   = indices,
	}, true
}

// Maps exact cooked cluster vertex origin indices (`origins[cooked_v] = orig_v`)
// to packed `(strand_idx << 16) | (point_idx << 1) | side` words for
// hair_ribbon.comp.slang without any float rounding.
hair_ribbon_vertex_map :: proc(
	origins: []u32,
	strand_count: u32,
	points_per_strand: u32,
	allocator := context.allocator,
) -> (vmap: []u32, ok: bool) {
	if len(origins) == 0 || len(origins) > HAIR_MAX_RIBBON_VERTS ||
	   strand_count == 0 || strand_count > HAIR_MAX_RENDER_STRANDS ||
	   points_per_strand < 2 || points_per_strand > HAIR_MAX_POINTS_PER_STRAND {return nil, false}
	v_per_strand := points_per_strand * 2
	total_v := strand_count * v_per_strand
	err: mem.Allocator_Error
	vmap, err = make([]u32, len(origins), allocator)
	if err != nil {return nil, false}
	for orig, i in origins {
		if orig >= total_v {
			delete(vmap, allocator)
			return nil, false
		}
		strand := orig / v_per_strand
		rem := orig % v_per_strand
		point := rem / 2
		side := rem & 1
		vmap[i] = (strand << 16) | (point << 1) | side
	}
	return vmap, true
}
