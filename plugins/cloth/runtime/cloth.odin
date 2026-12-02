package cloth

import "core:math/linalg"
import "core:mem"
import "core:slice"
import "mirai:core"
import erender "mirai:engine/render"
import escene "mirai:engine/scene"
import volume "mirai:engine/volume"
import "mirai:host"
import "mirai:std/base"
import mm "mirai:std/math"

// Composable GPU XPBD cloth plugin: attaches onto any static or skinned mesh's
// Pose_Slot via erender.posed_acquire_deform (Deform_Stack) with GPU recompute
// tangents enabled. Simulates stretch, cross-edge bending, geodesic tethers,
// wind drag and lift, gravity, fluid drag/buoyancy, world inertia, teleport
// reset, the drive toward the animated pose, its backstop, and GPU
// bone-attached sphere/capsule colliders read directly from skin_joints.
// The cloth is the topology of level 0 of its mesh: its pose stays there.

CLOTH_CAPACITY :: 32
CLOTH_COLLIDERS_MAX :: 16
CLOTH_FLUID_MAX :: 8
CLOTH_MAX_PARTICLES :: 32768
CLOTH_MAX_CONSTRAINTS :: 131072
CLOTH_MAX_VERTICES :: 65536
CLOTH_MAX_PROXY_TRIS :: 65536

Cloth_Weight_Mode :: enum u8 {
	Auto_Top,       // pins top band along pin_axis; remaining vertices simulate freely
	Vertex_Color_R, // mesh vertex color red channel (0 = pinned, >0 = free/max_distance weight)
	Vertex_Color_A, // mesh vertex color alpha channel
}

Cloth_Collider_Kind :: enum u32 {
	Sphere  = 0,
	Capsule = 1,
}

Cloth_Collider :: struct {
	point_a:  [3]f32, // sphere center or capsule start, in the space of its bone (of the entity when bone < 0)
	radius:   f32,    // metres
	point_b:  [3]f32, // capsule end (unused for sphere)
	bone:     i32,    // joint of the mesh of the entity that carries it; < 0: none
	kind:     Cloth_Collider_Kind,
	friction: f32,    // [0..1] tangential velocity damping on contact
}

// 48 bytes matching cloth_common.slang Cloth_Collider.
@(private)
Gpu_Cloth_Collider :: struct {
	point_a:    [3]f32, // in the space of the entity; of a bone, where the mesh has it at bind
	radius:     f32,
	point_b:    [3]f32,
	bone:       i32,
	kind:       u32,
	friction:   f32,
	pad0, pad1: u32,
}
#assert(size_of(Gpu_Cloth_Collider) == 48)

@(component, description = "Simulates this entity's mesh as GPU XPBD cloth on top of its static or skinned pose.")
Cloth :: struct {
	weight_mode:        Cloth_Weight_Mode,
	substeps:           u8 `mirai:"min=1,max=16"`,
	pin_axis:           [3]f32,
	pin_band:           f32 `mirai:"min=0,max=1"`,
	max_distance:       f32 `mirai:"min=0,unit=m"`,
	stretch_compliance: f32 `mirai:"min=0"`,
	bend_compliance:    f32 `mirai:"min=0"`,
	tether_scale:       f32 `mirai:"min=0"`,
	damping:            f32 `mirai:"min=0"`,
	wind_drag:          f32 `mirai:"min=0"`,
	fluid_drag:         f32 `mirai:"min=0"`,
	fluid_buoyancy:     f32 `mirai:"min=0,max=2"`,
	gravity_scale:      f32,
	inertia_scale:      f32 `mirai:"min=0,max=1"`,
	teleport_distance:  f32 `mirai:"min=0,unit=m"`, // a move of the entity past it in one frame starts the cloth again; 0: none does
	collision_margin:   f32 `mirai:"min=0,unit=m"`,
	wind_lift:          f32 `mirai:"min=0"`,        // 1/s: how much of the air that slides along the cloth turns it across the flow
	anim_drive:         f32 `mirai:"min=0"`,        // 1/s: how fast its free vertices are drawn to the animated pose; 0: not at all
	backstop_radius:    f32 `mirai:"min=0,unit=m"`, // sphere behind the animated surface the cloth stays out of; 0: none
	backstop_distance:  f32 `mirai:"min=0,unit=m"`, // from the animated surface to that sphere, along its normal inward
	proxy:              base.Asset_Id,              // optional low-resolution simulation proxy .mesh; zero simulates the entity's own mesh
}

CLOTH_DEFAULT :: Cloth{
	weight_mode        = .Auto_Top,
	substeps           = 4,
	pin_axis           = {0, 1, 0},
	pin_band           = 0.08,
	max_distance       = 0,
	stretch_compliance = 0.0001,
	bend_compliance    = 0.01,
	tether_scale       = 1.05,
	damping            = 0.5,
	wind_drag          = 1.5,
	fluid_drag         = 8.0,
	fluid_buoyancy     = 0.65,
	gravity_scale      = 1.0,
	inertia_scale      = 0.85,
	teleport_distance  = 2.0,
	collision_margin   = 0.01,
	wind_lift          = 0.5,
}

@(component, description = "Sphere and capsule colliders (static or bone-attached on GPU) for a Cloth entity.")
Cloth_Colliders :: struct {
	items: [CLOTH_COLLIDERS_MAX]Cloth_Collider,
	count: u32,
}

@(private)
Gpu_Fluid_Region :: struct {
	inv_row0:   [4]f32,
	inv_row1:   [4]f32,
	inv_row2:   [4]f32,
	extents:    [4]f32,
	origin_y:   [4]f32,
	kind:       u32,
	dry:        u32,
	pad0, pad1: u32,
}
#assert(size_of(Gpu_Fluid_Region) == 96)

@(private)
Gpu_Fluid_Env :: struct {
	count:            u32,
	pad0, pad1, pad2: u32,
	regions:          [CLOTH_FLUID_MAX]Gpu_Fluid_Region,
}
#assert(size_of(Gpu_Fluid_Env) == 16 + CLOTH_FLUID_MAX * 96)

@(private)
Gpu_Predict_Params :: struct {
	particle_base:  u32,
	particle_count: u32,
	input_word:     u32,
	flags:          u32,
	sub_dt:         f32,
	substep_frac:   f32,
	damping:        f32,
	wind_drag:      f32,
	fluid_drag:     f32,
	fluid_buoyancy: f32,
	inertia_scale:  f32,
	time:           f32,
	normal_word:    u32,
	wind_lift:      f32,
	anim_drive:     f32,
	pad0:           u32,
	gravity_local:  [4]f32,
	wind_local:     [4]f32,
	world_row0:     [4]f32,
	world_row1:     [4]f32,
	world_row2:     [4]f32,
	prev_to_curr0:  [4]f32,
	prev_to_curr1:  [4]f32,
	prev_to_curr2:  [4]f32,
}
#assert(size_of(Gpu_Predict_Params) == 192)

@(private)
Gpu_Solve_Params :: struct {
	particle_base:    u32,
	constraint_first: u32,
	constraint_count: u32,
	alpha:            f32,
}
#assert(size_of(Gpu_Solve_Params) == 16)

@(private)
Gpu_Collide_Params :: struct {
	particle_base:     u32,
	particle_count:    u32,
	collider_count:    u32,
	joint_first:       u32,
	joint_count:       u32,
	flags:             u32,
	sub_dt:            f32,
	substep_frac:      f32,
	collision_margin:  f32,
	reference_word:    u32,
	backstop_radius:   f32,
	backstop_distance: f32,
}
#assert(size_of(Gpu_Collide_Params) == 48)

@(private)
Gpu_Writeback_Params :: struct {
	particle_base:   u32,
	vertex_map_base: u32,
	written_word:    u32,
	vertex_count:    u32,
}
#assert(size_of(Gpu_Writeback_Params) == 16)

@(private)
Gpu_Proxy_Transfer_Params :: struct {
	particle_base: u32,
	tri_base:      u32,
	bind_base:     u32,
	written_word:  u32,
	vertex_count:  u32,
	pad0, pad1, pad2: u32,
}
#assert(size_of(Gpu_Proxy_Transfer_Params) == 32)

@(private)
Cloth_Range :: struct {
	first, count: u32,
}

@(private)
Cloth_Pool_Alloc :: struct {
	capacity: u32,
	free:     [CLOTH_CAPACITY * 2]Cloth_Range,
	count:    int,
	inited:   bool,
}

@(private)
cloth_pool_init :: proc(p: ^Cloth_Pool_Alloc, capacity: u32) {
	if p.inited {return}
	p.capacity = capacity
	p.free[0] = {0, capacity}
	p.count = 1
	p.inited = true
}

@(private)
cloth_pool_take :: proc(p: ^Cloth_Pool_Alloc, count: u32) -> (first: u32, ok: bool) {
	if count == 0 {return 0, true}
	for i in 0 ..< p.count {
		r := &p.free[i]
		if r.count < count {continue}
		first = r.first
		r.first += count
		r.count -= count
		if r.count == 0 {
			for j := i; j + 1 < p.count; j += 1 {p.free[j] = p.free[j + 1]}
			p.count -= 1
		}
		return first, true
	}
	return 0, false
}

@(private)
cloth_pool_release :: proc(p: ^Cloth_Pool_Alloc, first, count: u32) {
	if count == 0 {return}
	// Insert sorted by first and coalesce adjacent ranges.
	at := 0
	for at < p.count && p.free[at].first < first {at += 1}
	if at > 0 && p.free[at - 1].first + p.free[at - 1].count == first {
		p.free[at - 1].count += count
		if at < p.count && p.free[at - 1].first + p.free[at - 1].count == p.free[at].first {
			p.free[at - 1].count += p.free[at].count
			for j := at; j + 1 < p.count; j += 1 {p.free[j] = p.free[j + 1]}
			p.count -= 1
		}
		return
	}
	if at < p.count && first + count == p.free[at].first {
		p.free[at].first = first
		p.free[at].count += count
		return
	}
	if p.count >= len(p.free) {return}
	for j := p.count; j > at; j -= 1 {p.free[j] = p.free[j - 1]}
	p.free[at] = {first, count}
	p.count += 1
}

@(private)
Cloth_Instance :: struct {
	entity:             core.Entity,
	source:             erender.Mesh_Handle,
	proxy:              base.Asset_Id,
	proxy_source:       erender.Mesh_Handle,
	has_proxy:          bool,
	pose:               erender.Pose_Handle,
	topology:           Cloth_Topology,
	proxy_tris:         []Gpu_Cloth_Proxy_Tri,
	proxy_binds:        []Gpu_Cloth_Proxy_Bind,
	binds:              []mm.Mat4, // erender.mesh_joint_binds of its mesh, in the allocator of the state
	particle_first:     u32,
	constraint_first:   u32,
	vertex_map_first:   u32,
	proxy_tri_first:    u32,
	proxy_bind_first:   u32,
	rest_min, rest_max: [3]f32,
	prev_world:         matrix[4, 4]f32,
	has_prev_world:     bool,
	// Cached config for detecting topology rebuilds
	weight_mode:        Cloth_Weight_Mode,
	pin_axis:           [3]f32,
	pin_band:           f32,
	max_distance:       f32,
	tether_scale:       f32,
	weights_version:    u32,
	// Per-frame solver data (copied on CPU before .Geometry pass, zero allocs)
	cfg:                Cloth,
	world_mat:          matrix[4, 4]f32,
	prev_to_curr:       matrix[4, 4]f32,
	gravity_local:      [3]f32,
	wind_local:         [4]f32,
	joint_first:        u32,
	joint_count:        u32,
	colliders:          [CLOTH_COLLIDERS_MAX]Gpu_Cloth_Collider,
	collider_count:     u32,
	dt:                 f32,
	time:               f32,
	reset:              bool,
	uploaded:           bool,
	idle:               bool, // not simulated this frame: its entity has no object space
	seen:               u64,
	valid:              bool,
	// It could not be made of what its cached config says: nothing of it is held, and it is tried
	// again when that changes or another cloth gives room back (released).
	failed:             bool,
	released:           u32,
}

@(private)
Weight_Override :: struct {
	entity:  core.Entity,
	weights: []f32,
	version: u32,
}

@(storage, host, by_world, shared)
Cloth_Gpu :: struct {
	world:               u64,
	slots:               [CLOTH_CAPACITY]Cloth_Instance,
	overrides:           [CLOTH_CAPACITY]Weight_Override,
	particle_alloc:      Cloth_Pool_Alloc,
	constraint_alloc:    Cloth_Pool_Alloc,
	vertex_map_alloc:    Cloth_Pool_Alloc,
	proxy_tri_alloc:     Cloth_Pool_Alloc,
	proxy_bind_alloc:    Cloth_Pool_Alloc,
	fluid_env:           Gpu_Fluid_Env,
	pipe_predict:        erender.Pipeline,
	pipe_solve:          erender.Pipeline,
	pipe_collide:        erender.Pipeline,
	pipe_writeback:      erender.Pipeline,
	pipe_proxy_transfer: erender.Pipeline,
	allocator:           mem.Allocator,
	active_count:        int,
	frame:               u64,
	released:            u32, // cloths that gave their room in the pools back
}

@(private)
CLOTH_PARTICLES_BUF :: erender.Buffer_Desc{
	name = "cloth_particles",
	size = u64(CLOTH_MAX_PARTICLES) * size_of(Gpu_Cloth_Particle),
}
@(private)
CLOTH_CONSTRAINTS_BUF :: erender.Buffer_Desc{
	name = "cloth_constraints",
	size = u64(CLOTH_MAX_CONSTRAINTS) * size_of(Gpu_Cloth_Constraint),
}
@(private)
CLOTH_VERTEX_MAP_BUF :: erender.Buffer_Desc{
	name = "cloth_vertex_map",
	size = u64(CLOTH_MAX_VERTICES) * size_of(u32),
}
@(private)
CLOTH_PROXY_TRIS_BUF :: erender.Buffer_Desc{
	name = "cloth_proxy_tris",
	size = u64(CLOTH_MAX_PROXY_TRIS) * size_of(Gpu_Cloth_Proxy_Tri),
}
@(private)
CLOTH_PROXY_BINDS_BUF :: erender.Buffer_Desc{
	name = "cloth_proxy_binds",
	size = u64(CLOTH_MAX_VERTICES) * size_of(Gpu_Cloth_Proxy_Bind),
}

// Optional per-vertex simulation weight override (0 = pinned, >0 = free/max_distance scale).
// Copies `weights` using the state allocator; pass nil to clear an override.
cloth_weights_set :: proc(state: ^Cloth_Gpu, e: core.Entity, weights: []f32, allocator := context.allocator) -> bool {
	if state == nil || e == core.NONE {return false}
	if state.allocator.procedure == nil {state.allocator = allocator}
	at := -1
	for &ov, i in state.overrides {
		if ov.entity == e {at = i; break}
		if ov.entity == core.NONE && at < 0 {at = i}
	}
	if at < 0 {return false}
	ov := &state.overrides[at]
	if ov.weights != nil {delete(ov.weights, state.allocator); ov.weights = nil}
	if len(weights) == 0 {
		ov.entity = core.NONE
		ov.version += 1
		return true
	}
	buf, err := make([]f32, len(weights), state.allocator)
	if err != nil {return false}
	copy(buf, weights)
	ov.entity = e
	ov.weights = buf
	ov.version += 1
	return true
}

@(private)
weight_override_find :: proc(state: ^Cloth_Gpu, e: core.Entity) -> ([]f32, u32) {
	for ov in state.overrides {
		if ov.entity == e {return ov.weights, ov.version}
	}
	return nil, 0
}

@(private)
rows_3x4 :: proc "contextless" (m: matrix[4, 4]f32) -> (r0, r1, r2: [4]f32) {
	r0 = {m[0, 0], m[0, 1], m[0, 2], m[0, 3]}
	r1 = {m[1, 0], m[1, 1], m[1, 2], m[1, 3]}
	r2 = {m[2, 0], m[2, 1], m[2, 2], m[2, 3]}
	return
}

@(private)
xform_vec_inv :: proc "contextless" (inv: matrix[4, 4]f32, v: [3]f32) -> [3]f32 {
	return {
		inv[0, 0] * v.x + inv[0, 1] * v.y + inv[0, 2] * v.z,
		inv[1, 0] * v.x + inv[1, 1] * v.y + inv[1, 2] * v.z,
		inv[2, 0] * v.x + inv[2, 1] * v.y + inv[2, 2] * v.z,
	}
}

// A float of a component as the solver takes it: within its range, or `fallback` where it is not
// a number.
@(private)
sane :: proc "contextless" (v, low, high, fallback: f32) -> f32 {
	return clamp(v, low, high) if abs(v) <= max(f32) else fallback
}

// A Cloth as the solver takes it: every value within the range its field declares.
@(private)
cloth_sane :: proc "contextless" (c: Cloth) -> Cloth {
	d := CLOTH_DEFAULT
	s := c
	s.substeps = clamp(c.substeps, 1, 16)
	for a in 0 ..< 3 {s.pin_axis[a] = sane(c.pin_axis[a], -1, 1, d.pin_axis[a])}
	s.pin_band = sane(c.pin_band, 0, 1, d.pin_band)
	s.max_distance = sane(c.max_distance, 0, 1e6, d.max_distance)
	s.stretch_compliance = sane(c.stretch_compliance, 0, 1e6, d.stretch_compliance)
	s.bend_compliance = sane(c.bend_compliance, 0, 1e6, d.bend_compliance)
	s.tether_scale = sane(c.tether_scale, 0, 1e3, d.tether_scale)
	s.damping = sane(c.damping, 0, 1e3, d.damping)
	s.wind_drag = sane(c.wind_drag, 0, 1e3, d.wind_drag)
	s.fluid_drag = sane(c.fluid_drag, 0, 1e3, d.fluid_drag)
	s.fluid_buoyancy = sane(c.fluid_buoyancy, 0, 2, d.fluid_buoyancy)
	s.gravity_scale = sane(c.gravity_scale, -1e3, 1e3, d.gravity_scale)
	s.inertia_scale = sane(c.inertia_scale, 0, 1, d.inertia_scale)
	s.teleport_distance = sane(c.teleport_distance, 0, max(f32), d.teleport_distance)
	s.collision_margin = sane(c.collision_margin, 0, 1e3, d.collision_margin)
	s.wind_lift = sane(c.wind_lift, 0, 1e3, d.wind_lift)
	s.anim_drive = sane(c.anim_drive, 0, 1e6, d.anim_drive)
	s.backstop_radius = sane(c.backstop_radius, 0, 1e6, d.backstop_radius)
	s.backstop_distance = sane(c.backstop_distance, 0, 1e6, d.backstop_distance)
	return s
}

// The inverse of the world matrix of a cloth; false for one that has none (a scale of zero) or is
// not numbers: there is no object space to simulate in.
@(private)
world_inverse :: proc "contextless" (world: mm.Mat4) -> (inverse: mm.Mat4, ok: bool) {
	if !(abs(linalg.determinant(world)) > 1e-12) {return}
	inverse = linalg.inverse(world)
	for v in linalg.matrix_flatten(inverse) {
		if !(abs(v) <= max(f32)) {return {}, false}
	}
	return inverse, true
}

// A collider as the solver takes it; false for one that is not numbers. The palette of a skin
// moves points of the mesh at bind (it is joint * inverse_bind), so the points given in the space
// of a bone go there first, through the bind of its joint: binds, of erender.mesh_joint_binds. A
// joint past them is bound at the identity.
@(private)
cloth_collider_row :: proc "contextless" (c: Cloth_Collider, binds: []mm.Mat4) -> (row: Gpu_Cloth_Collider, ok: bool) {
	for a in 0 ..< 3 {
		if !(abs(c.point_a[a]) <= max(f32)) || !(abs(c.point_b[a]) <= max(f32)) {return}
	}
	if !(c.radius >= 0 && c.radius <= max(f32)) {return}
	row = {
		point_a  = c.point_a,
		radius   = c.radius,
		point_b  = c.point_b,
		bone     = max(c.bone, -1),
		kind     = 1 if c.kind == .Capsule else 0,
		friction = sane(c.friction, 0, 1, 0),
	}
	if c.bone >= 0 && int(c.bone) < len(binds) {
		bind := binds[c.bone]
		row.point_a = (bind * [4]f32{c.point_a.x, c.point_a.y, c.point_a.z, 1}).xyz
		row.point_b = (bind * [4]f32{c.point_b.x, c.point_b.y, c.point_b.z, 1}).xyz
	}
	return row, true
}

@(private)
gravity_at_point :: proc(gravities: ^core.Table(volume.Gravity, .Read), zones: volume.Where, point: [3]f32) -> [3]f32 {
	if gravities == nil || core.count(gravities) == 0 {return volume.GRAVITY_WORLD}
	Ctx :: struct {
		gravities: ^core.Table(volume.Gravity, .Read),
		worlds:    ^core.Table(core.World_Transform, .Read),
		point:     [3]f32,
	}
	of :: proc(c: Ctx, row: i32) -> [3]f32 {
		pose, placed := core.get(c.worlds, core.entity_at(c.gravities, int(row)))
		if !placed {pose.transform = mm.TRANSFORM_IDENTITY}
		return volume.gravity_of(core.at(c.gravities, int(row)), pose.transform, c.point)
	}
	return volume.combine(volume.gather(zones, gravities, point), volume.GRAVITY_WORLD, Ctx{gravities, zones.worlds, point}, of, volume.mix_linear)
}

@(private)
fluid_env_build :: proc(world: core.World_Read, queries: core.Ref(core.World_Queries)) -> (env: Gpu_Fluid_Env) {
	q := core.world_query_read(world, queries)
	if q.fluids == nil {return}
	regions: [CLOTH_FLUID_MAX * 2]core.World_Fluid_Region
	total, _ := q.fluids(q.user, regions[:])
	count := min(total, len(regions))
	if count == 0 {return}
	// Ascending priority: higher priority overwrites lower priority in shader loop.
	slice.sort_by(regions[:count], proc(a, b: core.World_Fluid_Region) -> bool {
		return a.priority < b.priority
	})
	start := max(count - CLOTH_FLUID_MAX, 0)
	n := u32(0)
	for reg in regions[start:count] {
		dst := &env.regions[n]
		dst.dry = 1 if reg.dry else 0
		if reg.plane {
			dst.kind = 0
			dst.origin_y = {reg.position.x, reg.position.y, reg.position.z, reg.position.y}
		} else {
			dst.kind = 1
			rot := reg.rotation if reg.rotation != 0 else quaternion(w = 1, x = 0, y = 0, z = 0)
			mat := mm.transform_matrix({position = reg.position, rotation = rot, scale = {1, 1, 1}})
			inv := linalg.inverse(mat)
			dst.inv_row0, dst.inv_row1, dst.inv_row2 = rows_3x4(inv)
			dst.extents = {reg.extents.x, reg.extents.y, reg.extents.z, 0}
			dst.origin_y = {reg.position.x, reg.position.y, reg.position.z, reg.position.y}
		}
		n += 1
	}
	env.count = n
	return
}

@(private)
cloth_slot_drop :: proc(state: ^Cloth_Gpu, renderer: ^erender.Renderer, poses: ^erender.Posed_Meshes, slot: ^Cloth_Instance) {
	if !slot.valid {return}
	if !slot.failed {
		cloth_pool_release(&state.particle_alloc, slot.particle_first, u32(len(slot.topology.particles)))
		cloth_pool_release(&state.constraint_alloc, slot.constraint_first, u32(len(slot.topology.constraints)))
		if slot.has_proxy {
			cloth_pool_release(&state.proxy_tri_alloc, slot.proxy_tri_first, u32(len(slot.proxy_tris)))
			cloth_pool_release(&state.proxy_bind_alloc, slot.proxy_bind_first, u32(len(slot.proxy_binds)))
			delete(slot.proxy_tris, state.allocator)
			delete(slot.proxy_binds, state.allocator)
		} else {
			cloth_pool_release(&state.vertex_map_alloc, slot.vertex_map_first, u32(len(slot.topology.vertex_to_particle)))
		}
		cloth_topology_destroy(&slot.topology)
		erender.posed_release_deform(poses, renderer, slot.entity, slot.pose)
		if slot.binds != nil {delete(slot.binds, state.allocator)}
		state.released += 1
	}
	slot^ = {}
}

// Keeps the slot of a cloth that could not be made with what it was to be made of, so its topology
// is not built again every frame.
@(private)
cloth_slot_fail :: proc(state: ^Cloth_Gpu, slot: ^Cloth_Instance, e: core.Entity, source: erender.Mesh_Handle, proxy_source: erender.Mesh_Handle, cfg: Cloth, weights_version: u32) {
	slot^ = {
		entity          = e,
		source          = source,
		proxy           = cfg.proxy,
		proxy_source    = proxy_source,
		weight_mode     = cfg.weight_mode,
		pin_axis        = cfg.pin_axis,
		pin_band        = cfg.pin_band,
		max_distance    = cfg.max_distance,
		tether_scale    = cfg.tether_scale,
		weights_version = weights_version,
		seen            = state.frame,
		valid           = true,
		failed          = true,
		released        = state.released,
	}
}

// Allocates pool slices and commits a proxy-driven cloth slot (either explicit
// `cfg.proxy` or an automatically extracted single-sheet thin-shell proxy).
// Releases `topo`, `proxy_tris`, `proxy_binds`, and `pose` on pool exhaustion.
@(private)
cloth_slot_commit_proxy :: proc(
	state: ^Cloth_Gpu,
	app: ^host.App,
	poses: ^erender.Posed_Meshes,
	problems: ^core.Problems,
	slot: ^Cloth_Instance,
	e: core.Entity,
	source: erender.Mesh_Handle,
	mesh_asset: base.Asset_Id,
	proxy_source: erender.Mesh_Handle,
	pose: erender.Pose_Handle,
	topo: ^Cloth_Topology,
	proxy_tris: []Gpu_Cloth_Proxy_Tri,
	proxy_binds: []Gpu_Cloth_Proxy_Bind,
	rest_min, rest_max: [3]f32,
	cfg: Cloth,
	ov_ver: u32,
) -> bool {
	p_first, p_ok := cloth_pool_take(&state.particle_alloc, u32(len(topo.particles)))
	c_first, c_ok := cloth_pool_take(&state.constraint_alloc, u32(len(topo.constraints)))
	pt_first, pt_ok := cloth_pool_take(&state.proxy_tri_alloc, u32(len(proxy_tris)))
	pb_first, pb_ok := cloth_pool_take(&state.proxy_bind_alloc, u32(len(proxy_binds)))
	if !p_ok || !c_ok || !pt_ok || !pb_ok {
		if p_ok {cloth_pool_release(&state.particle_alloc, p_first, u32(len(topo.particles)))}
		if c_ok {cloth_pool_release(&state.constraint_alloc, c_first, u32(len(topo.constraints)))}
		if pt_ok {cloth_pool_release(&state.proxy_tri_alloc, pt_first, u32(len(proxy_tris)))}
		if pb_ok {cloth_pool_release(&state.proxy_bind_alloc, pb_first, u32(len(proxy_binds)))}
		core.report(problems, e, "cloth.pool", "the cloths of a world hold %d particles, %d constraints, %d proxy triangles and %d vertices at most, and its %d, %d, %d and %d do not fit: simplify its mesh or remove the Cloth of another entity", CLOTH_MAX_PARTICLES, CLOTH_MAX_CONSTRAINTS, CLOTH_MAX_PROXY_TRIS, CLOTH_MAX_VERTICES, len(topo.particles), len(topo.constraints), len(proxy_tris), len(proxy_binds))
		delete(proxy_tris, state.allocator)
		delete(proxy_binds, state.allocator)
		cloth_topology_destroy(topo)
		erender.posed_release_deform(poses, app.renderer, e, pose)
		cloth_slot_fail(state, slot, e, source, proxy_source, cfg, ov_ver)
		return false
	}
	slot^ = {
		entity           = e,
		source           = source,
		proxy            = cfg.proxy,
		proxy_source     = proxy_source,
		has_proxy        = true,
		pose             = pose,
		topology         = topo^,
		proxy_tris       = proxy_tris,
		proxy_binds      = proxy_binds,
		binds            = erender.mesh_joint_binds(app.assets, mesh_asset, state.allocator),
		particle_first   = p_first,
		constraint_first = c_first,
		proxy_tri_first  = pt_first,
		proxy_bind_first = pb_first,
		rest_min         = rest_min,
		rest_max         = rest_max,
		weight_mode      = cfg.weight_mode,
		pin_axis         = cfg.pin_axis,
		pin_band         = cfg.pin_band,
		max_distance     = cfg.max_distance,
		tether_scale     = cfg.tether_scale,
		weights_version  = ov_ver,
		reset            = true,
		uploaded         = false,
		valid            = true,
	}
	return true
}

@(step = "render", loops = "game editor", before = "render_sync")
cloth_render :: proc(
	state: ^Cloth_Gpu,
	cloths: ^core.Table(Cloth, .Read),
	colliders_tbl: ^core.Table(Cloth_Colliders, .Read),
	meshes: ^core.Table(erender.Mesh_Renderer, .Read),
	worlds: ^core.Table(core.World_Transform, .Read),
	parents: ^core.Table(core.Parent, .Read),
	hidden: ^core.Table(erender.Hidden, .Read),
	winds: ^core.Table(volume.Wind, .Read),
	gravities: ^core.Table(volume.Gravity, .Read),
	volumes: ^core.Table(volume.Volume, .Read),
	sections: ^core.Table(escene.Scene_Reference, .Read),
	splines: ^core.Table(volume.Spline, .Read),
	world_read: core.World_Read,
	queries: core.Ref(core.World_Queries),
	app: ^host.App,
	time: core.Time,
	frame: core.Frame_Time,
	id: core.World_Id,
	poses: ^erender.Posed_Meshes,
	problems: ^core.Problems,
) {
	if state == nil || app == nil || app.renderer == nil || app.assets == nil {return}
	if state.allocator.procedure == nil {state.allocator = app.allocator if app.allocator.procedure != nil else context.allocator}
	cloth_pool_init(&state.particle_alloc, CLOTH_MAX_PARTICLES)
	cloth_pool_init(&state.constraint_alloc, CLOTH_MAX_CONSTRAINTS)
	cloth_pool_init(&state.vertex_map_alloc, CLOTH_MAX_VERTICES)
	cloth_pool_init(&state.proxy_tri_alloc, CLOTH_MAX_PROXY_TRIS)
	cloth_pool_init(&state.proxy_bind_alloc, CLOTH_MAX_VERTICES)

	state.world = erender.world_key(id)
	state.frame += 1
	state.active_count = 0

	if cloths != nil && core.count(cloths) > 0 {
		state.pipe_predict = erender.stage_pipeline(app.renderer, {stage = .Geometry, shader = "cloth_predict", name = "cloth predict"})
		state.pipe_solve = erender.stage_pipeline(app.renderer, {stage = .Geometry, shader = "cloth_solve", name = "cloth solve"})
		state.pipe_collide = erender.stage_pipeline(app.renderer, {stage = .Geometry, shader = "cloth_collide", name = "cloth collide"})
		state.pipe_writeback = erender.stage_pipeline(app.renderer, {stage = .Geometry, shader = "cloth_writeback", name = "cloth writeback"})
		state.pipe_proxy_transfer = erender.stage_pipeline(app.renderer, {stage = .Geometry, shader = "cloth_proxy_transfer", name = "cloth proxy transfer"})
		if state.pipe_predict == 0 || state.pipe_solve == 0 || state.pipe_collide == 0 || state.pipe_writeback == 0 || state.pipe_proxy_transfer == 0 {return}

		zones := volume.Where{volumes = volumes, worlds = worlds, parents = parents, sections = sections, splines = splines}
		state.fluid_env = fluid_env_build(world_read, queries)
		seconds := f32(time.seconds) + frame.alpha * time.dt if time.playing else f32(app.seconds)
		dt := clamp(frame.dt if frame.dt > 0 else (time.dt if time.dt > 0 else f32(1.0 / 60.0)), f32(1e-4), f32(1.0 / 20.0))

		for row in 0 ..< core.count(cloths) {
			e := core.entity_at(cloths, row)
			cfg := cloth_sane(core.at(cloths, row))
			static, has_mesh := core.get(meshes, e)
			wt, has_world := core.get(worlds, e)
			if !has_mesh || !has_world || erender.is_hidden(hidden, parents, e) {continue}
			source, known := erender.mesh_handle(app.assets, static)
			if !known {continue}

			at := -1
			for &s, i in state.slots {
				if s.valid && s.entity == e {at = i; break}
				if !s.valid && at < 0 {at = i}
			}
			if at < 0 {
				core.report(problems, e, "cloth.slots", "a world simulates %d cloths at most, so this one stays as its mesh: remove the Cloth of another entity", CLOTH_CAPACITY)
				continue
			}
			slot := &state.slots[at]

			use_proxy := cfg.proxy != {}
			proxy_source := host.ASSETS_MESH_NONE
			proxy_known := false
			if use_proxy {
				if proxy_entry := host.assets_mesh(app.assets, cfg.proxy); proxy_entry != nil && !proxy_entry.failed && proxy_entry.handle != host.ASSETS_MESH_NONE {
					proxy_source = proxy_entry.handle
					proxy_known = true
				}
			}

			ov_weights, ov_ver := weight_override_find(state, e)
			current_pose := erender.posed_pose(poses, e)
			topo_changed := slot.valid && (
				slot.source != source ||
				slot.proxy != cfg.proxy ||
				(use_proxy && slot.proxy_source != proxy_source) ||
				(!slot.failed && current_pose != 0 && current_pose != slot.pose) ||
				(slot.failed && slot.released != state.released) ||
				slot.weight_mode != cfg.weight_mode ||
				slot.pin_axis != cfg.pin_axis ||
				slot.pin_band != cfg.pin_band ||
				slot.max_distance != cfg.max_distance ||
				slot.tether_scale != cfg.tether_scale ||
				slot.weights_version != ov_ver)
			if topo_changed {
				cloth_slot_drop(state, app.renderer, poses, slot)
			}
			if slot.valid && slot.failed {
				slot.seen = state.frame
				continue
			}

			world_mat := mm.transform_matrix(wt.transform)
			world_inv, placed := world_inverse(world_mat)
			if !placed {
				core.report(problems, e, "cloth.transform", "its world transform has no inverse (a scale of zero, or a value that is not a number), so its cloth is not simulated: give it a scale other than zero")
				if slot.valid {
					slot.seen = state.frame
					slot.idle = true
				}
				continue
			}

			if !slot.valid {
				if use_proxy && !proxy_known {
					core.report(problems, e, "cloth.proxy", "its proxy mesh could not be loaded, so this cloth stays as its mesh: give it a valid .mesh asset or clear proxy")
					cloth_slot_fail(state, slot, e, source, host.ASSETS_MESH_NONE, cfg, ov_ver)
					continue
				}
				rest_min, rest_max, bounded := erender.mesh_bounds(app.renderer, source)
				if !bounded {continue}
				pose, acquired := erender.posed_acquire_deform(poses, app.renderer, e, source, recompute_tangents = true, level0_only = !use_proxy)
				if !acquired {continue}

				if use_proxy {
					proxy_pos := make([dynamic][3]f32, context.temp_allocator)
					proxy_colors := make([dynamic]u32, context.temp_allocator)
					proxy_idx := make([dynamic]u32, context.temp_allocator)
					proxy_prims := make([dynamic]u32, context.temp_allocator)
					if !erender.mesh_level0_primitives(app.renderer, proxy_source, &proxy_pos, nil, &proxy_idx, &proxy_prims, &proxy_colors) || len(proxy_pos) == 0 || len(proxy_idx) < 3 {
						erender.posed_release_deform(poses, app.renderer, e, pose)
						core.report(problems, e, "cloth.proxy", "its proxy mesh has no triangles (%d vertices, %d triangles), so this cloth stays as its mesh", len(proxy_pos), len(proxy_idx) / 3)
						cloth_slot_fail(state, slot, e, source, proxy_source, cfg, ov_ver)
						continue
					}
					render_pos := make([dynamic][3]f32, context.temp_allocator)
					render_idx := make([dynamic]u32, context.temp_allocator)
					if !erender.pose_topology(app.renderer, pose, &render_pos, nil, &render_idx) || len(render_pos) == 0 {
						erender.posed_release_deform(poses, app.renderer, e, pose)
						continue
					}
					weights := ov_weights
					if len(weights) != len(proxy_pos) {
						w_ok: bool
						weights, w_ok = cloth_compute_weights(proxy_pos[:], proxy_colors[:], cfg.weight_mode, cfg.pin_axis, cfg.pin_band, context.temp_allocator)
						if !w_ok {
							erender.posed_release_deform(poses, app.renderer, e, pose)
							continue
						}
					}
					topo, t_ok := cloth_build_topology(proxy_pos[:], proxy_idx[:], weights, cfg.max_distance, cfg.tether_scale, state.allocator)
					if !t_ok {
						erender.posed_release_deform(poses, app.renderer, e, pose)
						core.report(problems, e, "cloth.proxy", "no cloth could be made of its proxy mesh (%d vertices, %d triangles): it needs triangles with area, and memory for their constraints", len(proxy_pos), len(proxy_idx) / 3)
						cloth_slot_fail(state, slot, e, source, proxy_source, cfg, ov_ver)
						continue
					}
					proxy_tris, proxy_binds, bind_ok := cloth_bind_proxy(topo.particles, topo.vertex_to_particle, proxy_idx[:], render_pos[:], state.allocator)
					if !bind_ok {
						cloth_topology_destroy(&topo)
						erender.posed_release_deform(poses, app.renderer, e, pose)
						core.report(problems, e, "cloth.proxy", "its proxy mesh has no non-degenerate triangles to bind %d render vertices, so this cloth stays as its mesh", len(render_pos))
						cloth_slot_fail(state, slot, e, source, proxy_source, cfg, ov_ver)
						continue
					}
					if !cloth_slot_commit_proxy(state, app, poses, problems, slot, e, source, static.mesh, proxy_source, pose, &topo, proxy_tris, proxy_binds, rest_min, rest_max, cfg, ov_ver) {
						continue
					}
				} else {
					positions := make([dynamic][3]f32, context.temp_allocator)
					colors := make([dynamic]u32, context.temp_allocator)
					indices := make([dynamic]u32, context.temp_allocator)
					if !erender.pose_topology(app.renderer, pose, &positions, &colors, &indices) {
						erender.posed_release_deform(poses, app.renderer, e, pose)
						continue
					}
					weights := ov_weights
					if len(weights) != len(positions) {
						w_ok: bool
						weights, w_ok = cloth_compute_weights(positions[:], colors[:], cfg.weight_mode, cfg.pin_axis, cfg.pin_band, context.temp_allocator)
						if !w_ok {
							erender.posed_release_deform(poses, app.renderer, e, pose)
							continue
						}
					}

					// Automatically extract a single-sheet outer proxy for thin double-sided
					// garments so inner linings ride rigidly behind the outer face with zero
					// poke-through and ~50% fewer XPBD particles/constraints.
					auto_proxied := false
					if shell, is_thin := cloth_extract_thin_shell(positions[:], indices[:], allocator = context.temp_allocator); is_thin {
						if shell_weights, sw_ok := cloth_map_thin_shell_weights(positions[:], indices[:], weights, shell, context.temp_allocator); sw_ok {
							if topo, t_ok := cloth_build_topology(shell.positions, shell.indices, shell_weights, cfg.max_distance, cfg.tether_scale, state.allocator); t_ok {
								outer_ref := make([]u32, len(topo.particles), context.temp_allocator)
								for pt, pi in topo.particles {
									outer_ref[pi] = shell.src_verts[transmute(u32)pt.prev_ref_vert.w]
								}
								if proxy_tris, proxy_binds, bind_ok := cloth_bind_proxy(topo.particles, topo.vertex_to_particle, shell.indices, positions[:], state.allocator); bind_ok {
									for &pt, pi in topo.particles {
										pt.prev_ref_vert.w = transmute(f32)outer_ref[pi]
									}
									if !cloth_slot_commit_proxy(state, app, poses, problems, slot, e, source, static.mesh, host.ASSETS_MESH_NONE, pose, &topo, proxy_tris, proxy_binds, rest_min, rest_max, cfg, ov_ver) {
										continue
									}
									auto_proxied = true
								} else {
									cloth_topology_destroy(&topo)
								}
							}
						}
					}
					if auto_proxied {
						// Slot committed via automatic thin-shell proxy above.
					} else {
						topo, t_ok := cloth_build_topology(positions[:], indices[:], weights, cfg.max_distance, cfg.tether_scale, state.allocator)
						if !t_ok {
							erender.posed_release_deform(poses, app.renderer, e, pose)
							core.report(problems, e, "cloth.topology", "no cloth could be made of its mesh (%d vertices, %d triangles): it needs triangles with area, and memory for their constraints", len(positions), len(indices) / 3)
							cloth_slot_fail(state, slot, e, source, host.ASSETS_MESH_NONE, cfg, ov_ver)
							continue
						}
						p_first, p_ok := cloth_pool_take(&state.particle_alloc, u32(len(topo.particles)))
						c_first, c_ok := cloth_pool_take(&state.constraint_alloc, u32(len(topo.constraints)))
						v_first, v_ok := cloth_pool_take(&state.vertex_map_alloc, u32(len(topo.vertex_to_particle)))
						if !p_ok || !c_ok || !v_ok {
							if p_ok {cloth_pool_release(&state.particle_alloc, p_first, u32(len(topo.particles)))}
							if c_ok {cloth_pool_release(&state.constraint_alloc, c_first, u32(len(topo.constraints)))}
							if v_ok {cloth_pool_release(&state.vertex_map_alloc, v_first, u32(len(topo.vertex_to_particle)))}
							core.report(problems, e, "cloth.pool", "the cloths of a world hold %d particles, %d constraints and %d vertices at most, and its %d, %d and %d do not fit: simplify its mesh or remove the Cloth of another entity", CLOTH_MAX_PARTICLES, CLOTH_MAX_CONSTRAINTS, CLOTH_MAX_VERTICES, len(topo.particles), len(topo.constraints), len(topo.vertex_to_particle))
							cloth_topology_destroy(&topo)
							erender.posed_release_deform(poses, app.renderer, e, pose)
							cloth_slot_fail(state, slot, e, source, host.ASSETS_MESH_NONE, cfg, ov_ver)
							continue
						}
						slot^ = {
							entity           = e,
							source           = source,
							pose             = pose,
							topology         = topo,
							binds            = erender.mesh_joint_binds(app.assets, static.mesh, state.allocator),
							particle_first   = p_first,
							constraint_first = c_first,
							vertex_map_first = v_first,
							rest_min         = rest_min,
							rest_max         = rest_max,
							weight_mode      = cfg.weight_mode,
							pin_axis         = cfg.pin_axis,
							pin_band         = cfg.pin_band,
							max_distance     = cfg.max_distance,
							tether_scale     = cfg.tether_scale,
							weights_version  = ov_ver,
							reset            = true,
							uploaded         = false,
							valid            = true,
						}
					}
				}
			}

			slot.seen = state.frame
			slot.idle = false
			slot.cfg = cfg
			slot.dt = dt
			slot.time = seconds
			slot.world_mat = world_mat
			if !slot.has_prev_world {
				slot.prev_world = world_mat
				slot.has_prev_world = true
				slot.prev_to_curr = mm.Mat4(1)
				slot.reset = true
			} else {
				prev_pos := [3]f32{slot.prev_world[0, 3], slot.prev_world[1, 3], slot.prev_world[2, 3]}
				curr_pos := [3]f32{world_mat[0, 3], world_mat[1, 3], world_mat[2, 3]}
				jump := linalg.length(curr_pos - prev_pos)
				if cfg.teleport_distance > 0 && jump > cfg.teleport_distance {
					slot.reset = true
					slot.prev_to_curr = mm.Mat4(1)
				} else {
					slot.prev_to_curr = world_inv * slot.prev_world
				}
				slot.prev_world = world_mat
			}

			// Sample world gravity and wind at the cloth center and convert into object space.
			center_local := 0.5 * (slot.rest_min + slot.rest_max)
			center_world := (world_mat * [4]f32{center_local.x, center_local.y, center_local.z, 1}).xyz
			g_world := gravity_at_point(gravities, zones, center_world) * cfg.gravity_scale
			w_world := volume.wind_at(winds, zones, center_world)
			slot.gravity_local = xform_vec_inv(world_inv, g_world)
			w_local := xform_vec_inv(world_inv, w_world.xyz)
			slot.wind_local = {w_local.x, w_local.y, w_local.z, w_world.w}

			// Query persistent GPU bone range (zero CPU bone upload, zero animation dependency).
			j_first, j_count, has_bones := erender.skin_bones_range(app.renderer, slot.pose)
			slot.joint_first = j_first if has_bones else 0
			slot.joint_count = j_count if has_bones else 0

			slot.collider_count = 0
			if colliders_tbl != nil {
				if cols, has_cols := core.get(colliders_tbl, e); has_cols {
					for c in cols.items[:min(cols.count, CLOTH_COLLIDERS_MAX)] {
						row, sound := cloth_collider_row(c, slot.binds)
						if !sound {continue}
						slot.colliders[slot.collider_count] = row
						slot.collider_count += 1
					}
				}
			}

			// Expand conservative object-space AABB so cluster/frustum culling & GI stay tight.
			extent := linalg.length(slot.rest_max - slot.rest_min)
			reach := cfg.max_distance if cfg.max_distance > 0 else max(extent * 0.75, f32(0.5))
			erender.deformable_update(app.renderer, slot.pose, slot.rest_min - reach, slot.rest_max + reach, reach)
			state.active_count += 1
		}
	}

	for &slot in state.slots {
		if slot.valid && slot.seen != state.frame {
			cloth_slot_drop(state, app.renderer, poses, &slot)
		}
	}
	if state.active_count > 0 {
		erender.frame_pass(app.renderer, .Geometry, cloth_record, state)
	}
}

@(private)
cloth_record :: proc(pass: ^erender.Pass, user: rawptr) {
	state := cast(^Cloth_Gpu)user
	if pass.world != state.world || state.active_count == 0 {return}
	if !erender.pass_vertices_begin(pass, "cloth") {return}

	p_ok, p_made := erender.pass_buffer(pass, 0, CLOTH_PARTICLES_BUF)
	c_ok, c_made := erender.pass_buffer(pass, 1, CLOTH_CONSTRAINTS_BUF)
	v_ok, v_made := erender.pass_buffer(pass, 2, CLOTH_VERTEX_MAP_BUF)
	if !p_ok || !c_ok || !v_ok {return}
	any_proxy := false
	for &slot in state.slots {
		if slot.valid && !slot.failed && slot.has_proxy {any_proxy = true; break}
	}
	pt_made, pb_made: bool
	if any_proxy {
		pt_ok, pb_ok: bool
		pt_ok, pt_made = erender.pass_buffer(pass, 1, CLOTH_PROXY_TRIS_BUF)
		pb_ok, pb_made = erender.pass_buffer(pass, 2, CLOTH_PROXY_BINDS_BUF)
		if !pt_ok || !pb_ok {return}
	}
	reupload_all := p_made || c_made || v_made || pt_made || pb_made

	// Upload newly created cloth topologies into persistent world GPU buffers.
	for &slot in state.slots {
		if !slot.valid || slot.failed {continue}
		if !slot.uploaded || reupload_all {
			if len(slot.topology.particles) > 0 {
				erender.pass_buffer_write(pass, CLOTH_PARTICLES_BUF, u64(slot.particle_first) * size_of(Gpu_Cloth_Particle), raw_data(slot.topology.particles), len(slot.topology.particles) * size_of(Gpu_Cloth_Particle))
			}
			if len(slot.topology.constraints) > 0 {
				erender.pass_buffer_write(pass, CLOTH_CONSTRAINTS_BUF, u64(slot.constraint_first) * size_of(Gpu_Cloth_Constraint), raw_data(slot.topology.constraints), len(slot.topology.constraints) * size_of(Gpu_Cloth_Constraint))
			}
			if slot.has_proxy {
				if len(slot.proxy_tris) > 0 {
					erender.pass_buffer_write(pass, CLOTH_PROXY_TRIS_BUF, u64(slot.proxy_tri_first) * size_of(Gpu_Cloth_Proxy_Tri), raw_data(slot.proxy_tris), len(slot.proxy_tris) * size_of(Gpu_Cloth_Proxy_Tri))
				}
				if len(slot.proxy_binds) > 0 {
					erender.pass_buffer_write(pass, CLOTH_PROXY_BINDS_BUF, u64(slot.proxy_bind_first) * size_of(Gpu_Cloth_Proxy_Bind), raw_data(slot.proxy_binds), len(slot.proxy_binds) * size_of(Gpu_Cloth_Proxy_Bind))
				}
			} else if len(slot.topology.vertex_to_particle) > 0 {
				erender.pass_buffer_write(pass, CLOTH_VERTEX_MAP_BUF, u64(slot.vertex_map_first) * size_of(u32), raw_data(slot.topology.vertex_to_particle), len(slot.topology.vertex_to_particle) * size_of(u32))
			}
			slot.uploaded = true
			slot.reset = true
		}
	}

	fluid_rows, fluid_ok := erender.pass_rows_upload(pass, &state.fluid_env, size_of(Gpu_Fluid_Env))
	if !fluid_ok {return}
	dummy_collider := Gpu_Cloth_Collider{bone = -1}

	for &slot in state.slots {
		if !slot.valid || slot.failed || slot.idle {continue}
		written, input, count, _, known := erender.pass_deformable(pass, slot.pose)
		if !known || count == 0 {continue}
		n_particles := u32(len(slot.topology.particles))
		if n_particles == 0 {continue}

		substeps := u32(slot.cfg.substeps)
		sub_dt := slot.dt / f32(substeps)
		inv_dt2 := 1.0 / max(sub_dt * sub_dt, f32(1e-8))
		w0, w1, w2 := rows_3x4(slot.world_mat)
		p0, p1, p2 := rows_3x4(slot.prev_to_curr)

		col_ptr := rawptr(&slot.colliders[0]) if slot.collider_count > 0 else rawptr(&dummy_collider)
		col_bytes := int(max(slot.collider_count, 1)) * size_of(Gpu_Cloth_Collider)
		col_rows, col_ok := erender.pass_rows_upload(pass, col_ptr, col_bytes)
		if !col_ok {continue}

		p_groups := (n_particles + 63) / 64

		// Run substeps (if reset, substep 0 initializes particles to live reference pose).
		step_count := u32(1) if slot.reset else substeps
		static_proxy_ref := slot.has_proxy && input != written
		for s in u32(0) ..< step_count {
			frac := f32(s + 1) / f32(step_count)
			flags := u32(0)
			if slot.reset {flags |= 1}
			if s == 0 {flags |= 2}
			if static_proxy_ref {flags |= 4}

			// 1. Predict pass
			erender.pass_pipeline(pass, state.pipe_predict)
			erender.pass_buffer(pass, 0, CLOTH_PARTICLES_BUF)
			erender.pass_rows(pass, 1, fluid_rows)
			pred := Gpu_Predict_Params{
				particle_base  = slot.particle_first,
				particle_count = n_particles,
				input_word     = input,
				flags          = flags,
				sub_dt         = sub_dt,
				substep_frac   = frac,
				damping        = slot.cfg.damping,
				wind_drag      = slot.cfg.wind_drag,
				fluid_drag     = slot.cfg.fluid_drag,
				fluid_buoyancy = slot.cfg.fluid_buoyancy,
				inertia_scale  = slot.cfg.inertia_scale,
				time           = slot.time,
				normal_word    = written,
				wind_lift      = slot.cfg.wind_lift,
				anim_drive     = slot.cfg.anim_drive,
				gravity_local  = {slot.gravity_local.x, slot.gravity_local.y, slot.gravity_local.z, 0},
				wind_local     = slot.wind_local,
				world_row0     = w0,
				world_row1     = w1,
				world_row2     = w2,
				prev_to_curr0  = p0,
				prev_to_curr1  = p1,
				prev_to_curr2  = p2,
			}
			if erender.pass_params(pass, &pred, size_of(Gpu_Predict_Params)) {
				erender.pass_dispatch(pass, p_groups)
			}

			if !slot.reset {
				// 2. Graph-colored XPBD stretch & bending constraint batches
				if len(slot.topology.stretch_batches) > 0 || len(slot.topology.bend_batches) > 0 {
					erender.pass_pipeline(pass, state.pipe_solve)
					erender.pass_buffer(pass, 0, CLOTH_PARTICLES_BUF)
					erender.pass_buffer(pass, 1, CLOTH_CONSTRAINTS_BUF)
					stretch_alpha := max(slot.cfg.stretch_compliance, 0) * inv_dt2
					for batch in slot.topology.stretch_batches {
						sp := Gpu_Solve_Params{
							particle_base    = slot.particle_first,
							constraint_first = slot.constraint_first + batch.first,
							constraint_count = batch.count,
							alpha            = stretch_alpha,
						}
						if erender.pass_params(pass, &sp, size_of(Gpu_Solve_Params)) {
							erender.pass_dispatch(pass, (batch.count + 63) / 64)
						}
					}
					bend_alpha := max(slot.cfg.bend_compliance, 0) * inv_dt2
					for batch in slot.topology.bend_batches {
						sp := Gpu_Solve_Params{
							particle_base    = slot.particle_first,
							constraint_first = slot.constraint_first + batch.first,
							constraint_count = batch.count,
							alpha            = bend_alpha,
						}
						if erender.pass_params(pass, &sp, size_of(Gpu_Solve_Params)) {
							erender.pass_dispatch(pass, (batch.count + 63) / 64)
						}
					}
				}

				// 3. Tether, max-distance backstop, GPU bone-attached colliders & velocity update
				erender.pass_pipeline(pass, state.pipe_collide)
				erender.pass_buffer(pass, 0, CLOTH_PARTICLES_BUF)
				erender.pass_rows(pass, 1, col_rows)
				bones_bound := erender.pass_skin_bones_bind(pass, 2)
				cp := Gpu_Collide_Params{
					particle_base     = slot.particle_first,
					particle_count    = n_particles,
					collider_count    = slot.collider_count,
					joint_first       = slot.joint_first,
					joint_count       = slot.joint_count if bones_bound else 0,
					flags             = 1 if s + 1 == step_count else 0,
					sub_dt            = sub_dt,
					substep_frac      = frac,
					collision_margin  = slot.cfg.collision_margin,
					reference_word    = input,
					backstop_radius   = slot.cfg.backstop_radius,
					backstop_distance = slot.cfg.backstop_distance,
				}
				if erender.pass_params(pass, &cp, size_of(Gpu_Collide_Params)) {
					erender.pass_dispatch(pass, p_groups)
				}
			}
		}
		slot.reset = false

		// 4. Write deformed positions back to Pose_Slot (recompute_tangents updates N/T next).
		if slot.has_proxy {
			erender.pass_pipeline(pass, state.pipe_proxy_transfer)
			erender.pass_buffer(pass, 0, CLOTH_PARTICLES_BUF)
			erender.pass_buffer(pass, 1, CLOTH_PROXY_TRIS_BUF)
			erender.pass_buffer(pass, 2, CLOTH_PROXY_BINDS_BUF)
			pt := Gpu_Proxy_Transfer_Params{
				particle_base = slot.particle_first,
				tri_base      = slot.proxy_tri_first,
				bind_base     = slot.proxy_bind_first,
				written_word  = written,
				vertex_count  = min(count, u32(len(slot.proxy_binds))),
			}
			if erender.pass_params(pass, &pt, size_of(Gpu_Proxy_Transfer_Params)) {
				erender.pass_dispatch(pass, (pt.vertex_count + 63) / 64)
			}
		} else {
			erender.pass_pipeline(pass, state.pipe_writeback)
			erender.pass_buffer(pass, 0, CLOTH_PARTICLES_BUF)
			erender.pass_buffer(pass, 1, CLOTH_VERTEX_MAP_BUF)
			wb := Gpu_Writeback_Params{
				particle_base   = slot.particle_first,
				vertex_map_base = slot.vertex_map_first,
				written_word    = written,
				vertex_count    = min(count, u32(len(slot.topology.vertex_to_particle))),
			}
			if erender.pass_params(pass, &wb, size_of(Gpu_Writeback_Params)) {
				erender.pass_dispatch(pass, (wb.vertex_count + 63) / 64)
			}
		}
	}
}

@(step = "release")
cloth_release :: proc(state: ^Cloth_Gpu, renderer: ^erender.Renderer, poses: ^erender.Posed_Meshes, id: core.World_Id) {
	if state == nil {return}
	for &slot in state.slots {
		if slot.valid {cloth_slot_drop(state, renderer, poses, &slot)}
	}
	for &ov in state.overrides {
		if ov.weights != nil && state.allocator.procedure != nil {
			delete(ov.weights, state.allocator)
		}
		ov = {}
	}
	erender.buffer_release(renderer, id, CLOTH_PARTICLES_BUF.name)
	erender.buffer_release(renderer, id, CLOTH_CONSTRAINTS_BUF.name)
	erender.buffer_release(renderer, id, CLOTH_VERTEX_MAP_BUF.name)
	erender.buffer_release(renderer, id, CLOTH_PROXY_TRIS_BUF.name)
	erender.buffer_release(renderer, id, CLOTH_PROXY_BINDS_BUF.name)
	state.active_count = 0
}
