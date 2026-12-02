package cloth

import "core:math"
import "core:math/linalg"
import "core:mem"

// How the vertices the entity draws follow the cloth: each is bound to a point of a triangle of
// it and an offset in the frame the cloth has there, which the normals of its particles make
// smooth across triangles. A vertex whose triangle has no free particle is not bound: it keeps
// the pose its skin gives it.

// 24 bytes matching cloth_common.slang Cloth_Bind.
Gpu_Cloth_Bind :: struct {
	tri:    u32,    // of the cloth; CLOTH_INVALID: the vertex keeps the pose it has
	bary_u: f32,    // the weight of p1
	bary_v: f32,    // the weight of p2
	offset: [3]f32, // metres from that point along the tangent, the bitangent and the normal there
}
#assert(size_of(Gpu_Cloth_Bind) == 24)

// The point of a triangle of the cloth at (u, v) and the frame there: the normal its particles
// give, the tangent along its first edge and the bitangent across. As
// cloth_transfer.comp.slang.
cloth_bind_frame :: proc "contextless" (p0, p1, p2, n0, n1, n2: [3]f32, u, v: f32) -> (point, tangent, bitangent, normal: [3]f32) {
	w := 1 - u - v
	point = p0 * w + p1 * u + p2 * v
	normal = n0 * w + n1 * u + n2 * v
	if !(linalg.dot(normal, normal) > 1e-12) {normal = linalg.cross(p1 - p0, p2 - p0)}
	normal = normal / math.sqrt(linalg.dot(normal, normal)) if linalg.dot(normal, normal) > 1e-24 else [3]f32{0, 1, 0}
	edge := p1 - p0
	tangent = edge - normal * linalg.dot(normal, edge)
	if !(linalg.dot(tangent, tangent) > 1e-16) {
		edge = p2 - p0
		tangent = edge - normal * linalg.dot(normal, edge)
	}
	if !(linalg.dot(tangent, tangent) > 1e-16) {
		tangent = linalg.cross(normal, [3]f32{1, 0, 0} if abs(normal.x) < 0.9 else [3]f32{0, 1, 0})
	}
	tangent /= math.sqrt(linalg.dot(tangent, tangent))
	bitangent = linalg.cross(normal, tangent)
	return
}

// Where a bound vertex is for a triangle of the cloth at p0, p1, p2 with the normals n0, n1, n2.
// As cloth_transfer.comp.slang.
cloth_bind_eval :: proc "contextless" (p0, p1, p2, n0, n1, n2: [3]f32, b: Gpu_Cloth_Bind) -> [3]f32 {
	if b.offset == 0 {return p0 * (1 - b.bary_u - b.bary_v) + p1 * b.bary_u + p2 * b.bary_v}
	point, tangent, bitangent, normal := cloth_bind_frame(p0, p1, p2, n0, n1, n2, b.bary_u, b.bary_v)
	return point + tangent * b.offset.x + bitangent * b.offset.y + normal * b.offset.z
}

// Binds the vertices of the mesh a cloth is made of: each to its own particle, and none where
// that one is pinned.
cloth_bind_direct :: proc(topo: ^Cloth_Topology, allocator := context.allocator) -> (binds: []Gpu_Cloth_Bind, ok: bool) {
	n := len(topo.vertex_to_particle)
	if n == 0 || len(topo.tris) == 0 {return nil, false}
	err: mem.Allocator_Error
	if binds, err = make([]Gpu_Cloth_Bind, n, allocator); err != nil {return nil, false}
	// Any triangle around a particle holds it at one of its corners.
	held := make([]Gpu_Cloth_Bind, len(topo.rest), context.temp_allocator)
	for &h in held {h.tri = CLOTH_INVALID}
	for tri, ti in topo.tris {
		if held[tri.p0].tri == CLOTH_INVALID {held[tri.p0] = {tri = u32(ti)}}
		if held[tri.p1].tri == CLOTH_INVALID {held[tri.p1] = {tri = u32(ti), bary_u = 1}}
		if held[tri.p2].tri == CLOTH_INVALID {held[tri.p2] = {tri = u32(ti), bary_v = 1}}
	}
	for particle, vi in topo.vertex_to_particle {
		binds[vi] = held[particle] if topo.rest[particle].pos_inv_area.w > 0 else Gpu_Cloth_Bind{tri = CLOTH_INVALID}
	}
	return binds, true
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

// Binds the vertices of the mesh an entity draws to the cloth of its proxy: each to the nearest
// point of it at bind. One farther than bind_distance from it (0: none is), or nearest a triangle
// whose particles are all pinned, is not bound.
cloth_bind_proxy :: proc(
	topo: ^Cloth_Topology,
	render_positions: [][3]f32,
	bind_distance: f32,
	allocator := context.allocator,
) -> (binds: []Gpu_Cloth_Bind, ok: bool) {
	n_render := len(render_positions)
	n_tris := len(topo.tris)
	if n_render == 0 || n_tris == 0 {return nil, false}

	Tri_Pre :: struct {
		a, b, c:    [3]f32,
		bmin, bmax: [3]f32,
		fixed:      bool, // no particle of it is free
	}
	pre := make([]Tri_Pre, n_tris, context.temp_allocator)
	gmin := [3]f32{max(f32), max(f32), max(f32)}
	gmax := [3]f32{-max(f32), -max(f32), -max(f32)}
	for tri, i in topo.tris {
		r0, r1, r2 := topo.rest[tri.p0], topo.rest[tri.p1], topo.rest[tri.p2]
		a, b, c := r0.pos_inv_area.xyz, r1.pos_inv_area.xyz, r2.pos_inv_area.xyz
		pre[i] = {
			a     = a,
			b     = b,
			c     = c,
			bmin  = linalg.min(a, linalg.min(b, c)),
			bmax  = linalg.max(a, linalg.max(b, c)),
			fixed = !(r0.pos_inv_area.w > 0 || r1.pos_inv_area.w > 0 || r2.pos_inv_area.w > 0),
		}
		gmin = linalg.min(gmin, pre[i].bmin)
		gmax = linalg.max(gmax, pre[i].bmax)
	}

	err: mem.Allocator_Error
	if binds, err = make([]Gpu_Cloth_Bind, n_render, allocator); err != nil {return nil, false}

	// Uniform spatial grid over the triangles for exact nearest-triangle queries.
	use_grid := n_tris > 64
	grid_n := clamp(int(math.cbrt(f64(n_tris))), 2, 16) if use_grid else 1
	cell_size := [3]f32 {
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
			lo, hi: [3]int
			for axis in 0 ..< 3 {
				lo[axis] = clamp(int(math.floor((tp.bmin[axis] - gmin[axis]) / cell_size[axis])), 0, grid_n - 1)
				hi[axis] = clamp(int(math.floor((tp.bmax[axis] - gmin[axis]) / cell_size[axis])), 0, grid_n - 1)
			}
			for z in lo.z ..= hi.z {
				for y in lo.y ..= hi.y {
					for x in lo.x ..= hi.x {
						cidx := (z * grid_n + y) * grid_n + x
						if cells[cidx] == nil {cells[cidx] = make([dynamic]u32, 0, 4, context.temp_allocator)}
						append(&cells[cidx], u32(ti))
					}
				}
			}
		}
	}

	Nearest :: struct {
		d2:   f32,
		tri:  u32,
		q:    [3]f32,
		u, v: f32,
	}
	eval_tri :: proc(p: [3]f32, tp: Tri_Pre, ti: u32, best: ^Nearest) {
		box_d := p - linalg.clamp(p, tp.bmin, tp.bmax)
		if linalg.dot(box_d, box_d) > best.d2 {return}
		q, u, v := closest_point_on_triangle(p, tp.a, tp.b, tp.c)
		d := p - q
		if d2 := linalg.dot(d, d); d2 < best.d2 {best^ = {d2, ti, q, u, v}}
	}

	for p, vi in render_positions {
		best := Nearest{d2 = max(f32)}
		if !use_grid {
			for tp, ti in pre {eval_tri(p, tp, u32(ti), &best)}
		} else {
			cur_stamp := u32(vi + 1)
			cc: [3]int
			for axis in 0 ..< 3 {cc[axis] = clamp(int(math.floor((p[axis] - gmin[axis]) / cell_size[axis])), 0, grid_n - 1)}
			for r in 0 ..< grid_n {
				if r > 0 {
					// Nothing in the shells left is nearer than the nearest face of this one.
					shell_d := max(f32)
					for a in 0 ..< 3 {
						if cc[a] - r >= 0 {shell_d = min(shell_d, max(p[a] - (gmin[a] + f32(cc[a] - r + 1) * cell_size[a]), 0))}
						if cc[a] + r < grid_n {shell_d = min(shell_d, max((gmin[a] + f32(cc[a] + r) * cell_size[a]) - p[a], 0))}
					}
					if shell_d == max(f32) || best.d2 <= shell_d * shell_d {break}
				}
				for z in max(cc.z - r, 0) ..= min(cc.z + r, grid_n - 1) {
					for y in max(cc.y - r, 0) ..= min(cc.y + r, grid_n - 1) {
						for x in max(cc.x - r, 0) ..= min(cc.x + r, grid_n - 1) {
							if r > 0 && abs(x - cc.x) < r && abs(y - cc.y) < r && abs(z - cc.z) < r {continue}
							for ti in cells[(z * grid_n + y) * grid_n + x] {
								if stamp[ti] == cur_stamp {continue}
								stamp[ti] = cur_stamp
								eval_tri(p, pre[ti], ti, &best)
							}
						}
					}
				}
			}
		}

		binds[vi].tri = CLOTH_INVALID
		if best.d2 == max(f32) || pre[best.tri].fixed {continue}
		if bind_distance > 0 && best.d2 > bind_distance * bind_distance {continue}
		tri := topo.tris[best.tri]
		tp := pre[best.tri]
		_, tangent, bitangent, normal := cloth_bind_frame(
			tp.a, tp.b, tp.c,
			topo.rest[tri.p0].normal_tether.xyz, topo.rest[tri.p1].normal_tether.xyz, topo.rest[tri.p2].normal_tether.xyz,
			best.u, best.v,
		)
		d := p - best.q
		offset := [3]f32{linalg.dot(d, tangent), linalg.dot(d, bitangent), linalg.dot(d, normal)}
		for &o in offset {
			if abs(o) < 1e-7 {o = 0}
		}
		binds[vi] = {tri = best.tri, bary_u = best.u, bary_v = best.v, offset = offset}
	}
	return binds, true
}
