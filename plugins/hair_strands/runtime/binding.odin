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
	prev_root_dir: [4]f32, // k==0: previous frame root pos; k>0: live scalp tangent the ribbon lies across
}
#assert(size_of(Gpu_Hair_Point) == 64)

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
	if tri_count == 0 || len(scalp_primitives) != tri_count {return {}, false}
	if points_per_strand < 2 || points_per_strand > HAIR_MAX_POINTS_PER_STRAND {return {}, false}
	if len(guide_points) == 0 || len(guide_points) % int(points_per_strand) != 0 {return {}, false}

	strand_count := len(guide_points) / int(points_per_strand)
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
		best_tri := 0
		best_q := [3]f32{}
		best_u, best_v := f32(0), f32(0)

		for t in 0 ..< tri_count {
			a := scalp_positions[scalp_indices[t * 3 + 0]]
			b := scalp_positions[scalp_indices[t * 3 + 1]]
			c := scalp_positions[scalp_indices[t * 3 + 2]]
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
				prev_root_dir = {anchor.x, anchor.y, anchor.z, 0} if k == 0 else {T.x, T.y, T.z, 0},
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
) -> (groom: Hair_Groom_Data, ok: bool) {
	tri_count := len(scalp_indices) / 3
	if tri_count == 0 || len(scalp_primitives) != tri_count || strand_count == 0 {return {}, false}
	pps := clamp(points_per_strand, u32(2), HAIR_MAX_POINTS_PER_STRAND)
	slen := max(strand_length, f32(0.01))

	axis := growth_axis
	alen := linalg.length(axis)
	axis = axis / alen if alen > 1e-6 else {0, 1, 0}

	// Build CDF of eligible triangle areas (fall back to all triangles if none pass filter).
	cdf := make([]f32, tri_count, context.temp_allocator)
	total_area := f32(0)
	for pass in 0 ..< 2 {
		total_area = 0
		for t in 0 ..< tri_count {
			a := scalp_positions[scalp_indices[t * 3 + 0]]
			b := scalp_positions[scalp_indices[t * 3 + 1]]
			c := scalp_positions[scalp_indices[t * 3 + 2]]
			fn := linalg.cross(b - a, c - a)
			area := 0.5 * linalg.length(fn)
			if area > 1e-8 {
				n := fn / (2.0 * area)
				if pass == 1 || linalg.dot(n, axis) >= growth_min_dot {
					total_area += area
				}
			}
			cdf[t] = total_area
		}
		if total_area > 1e-8 {break}
	}
	if total_area <= 1e-8 {return {}, false}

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
		pick := (f32(s) + hair_rand01(&rng)) / f32(n_strands) * total_area
		lo, hi := 0, tri_count - 1
		for lo < hi {
			mid := (lo + hi) / 2
			if cdf[mid] < pick {lo = mid + 1} else {hi = mid}
		}
		t := lo

		// Uniform barycentric sample on triangle t.
		r1 := math.sqrt(hair_rand01(&rng))
		r2 := hair_rand01(&rng)
		u := r1 * (1.0 - r2)
		v := r1 * r2
		w := 1.0 - u - v

		a := scalp_positions[scalp_indices[t * 3 + 0]]
		b := scalp_positions[scalp_indices[t * 3 + 1]]
		c := scalp_positions[scalp_indices[t * 3 + 2]]
		T, _, N := hair_triangle_frame(a, b, c)
		root_p := a * w + b * u + c * v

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
				prev_root_dir = {root_p.x, root_p.y, root_p.z, 0} if k == 0 else {T.x, T.y, T.z, 0},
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

// Builds a quad-strip ribbon mesh geometry for `strand_count` strands x `points_per_strand`
// control points. Encodes each vertex's exact (strand, point, side) in unique placeholder
// coordinates so cluster reordering can be decoded back with 100% accuracy into vertex_map.
hair_build_ribbon_geometry :: proc(
	strand_count: u32,
	points_per_strand: u32,
	allocator := context.temp_allocator,
) -> (mesh: geom.Mesh, ok: bool) {
	if strand_count == 0 || points_per_strand < 2 || strand_count > 4096 || points_per_strand > HAIR_MAX_POINTS_PER_STRAND {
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
	if p_err != nil || n_err != nil || u_err != nil || i_err != nil {return {}, false}

	for s in u32(0) ..< strand_count {
		v_base := int(s) * v_per_strand
		i_base := int(s) * t_per_strand * 3
		gx := f32(s % 64) * 0.01
		gy := f32(s / 64) * 0.01
		for k in u32(0) ..< points_per_strand {
			v_uv := f32(k) / f32(points_per_strand - 1)
			for side in u32(0) ..< 2 {
				vi := v_base + int(k) * 2 + int(side)
				positions[vi] = {gx, gy, f32(k * 2 + side) * 0.01}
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
				indices[ti + 1] = c
				indices[ti + 2] = b
				indices[ti + 3] = b
				indices[ti + 4] = c
				indices[ti + 5] = d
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

// Decodes cluster-reordered ribbon rest positions back into packed
// `(strand_idx << 16) | (point_idx << 1) | side` indices for hair_ribbon.comp.slang.
hair_decode_ribbon_vertex_map :: proc(
	positions: [][3]f32,
	strand_count: u32,
	points_per_strand: u32,
	allocator := context.allocator,
) -> (vmap: []u32, ok: bool) {
	if len(positions) == 0 {return nil, false}
	err: mem.Allocator_Error
	vmap, err = make([]u32, len(positions), allocator)
	if err != nil {return nil, false}
	for p, i in positions {
		sx := u32(max(i32(math.round(p.x / 0.01)), 0))
		sy := u32(max(i32(math.round(p.y / 0.01)), 0))
		ps := u32(max(i32(math.round(p.z / 0.01)), 0))
		strand := min(sy * 64 + sx, strand_count - 1)
		point := min(ps >> 1, points_per_strand - 1)
		side := ps & 1
		vmap[i] = (strand << 16) | (point << 1) | side
	}
	return vmap, true
}
