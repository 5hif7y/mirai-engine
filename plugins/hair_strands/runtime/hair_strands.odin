package hair_strands

import "core:math/linalg"
import "core:mem"
import "mirai:core"
import erender "mirai:engine/render"
import escene "mirai:engine/scene"
import volume "mirai:engine/volume"
import "mirai:host"
import "mirai:std/base"
import mm "mirai:std/math"

// Barycentric triangle-anchored GPU hair/fur strands plugin:
// - Binds strand roots directly to live scalp mesh triangles (static, skinned,
//   morphed, or deformed Pose_Slot) read on GPU via mesh_triangle_positions_posed.
// - Simulates XPBD strands (root lock, stretch, bend, rest-shape restoration,
//   gravity, wind, damping, and GPU bone-attached capsule collisions via
//   erender.pass_skin_bones_bind) in a single register-resident compute pass.
// - Writes live 3D ribbon strips directly into a Pose_Slot submitted via
//   erender.instance_add so hair participates natively in Mirai's unified
//   deferred visibility, shadows, GI, reflections, and ray tracing pipeline
//   with zero custom forward hacks and zero direct render/rhi imports.

HAIR_CAPACITY :: 32
HAIR_COLLIDERS_MAX :: 16
HAIR_MAX_ROOTS :: 8192
HAIR_MAX_POINTS :: 65536
HAIR_MAX_RIBBON_VERTS :: 131072

Hair_Collider_Kind :: enum u32 {
	Sphere  = 0,
	Capsule = 1,
}

// 48 bytes matching hair_common.slang Hair_Collider.
Hair_Collider :: struct {
	point_a:    [3]f32, // bone-local (or object-local when bone < 0) sphere center or capsule start
	radius:     f32,    // metres
	point_b:    [3]f32, // capsule end (unused for sphere)
	bone:       i32,    // joint index in scalp's skinned Pose_Slot; < 0 for object-space static collider
	kind:       u32,    // 0 = sphere, 1 = capsule
	friction:   f32,
	pad0, pad1: u32,
}
#assert(size_of(Hair_Collider) == 48)

@(component, description = "Real-time GPU hair or fur strands anchored barycentrically to a static or skinned scalp mesh.")
Hair_Strands :: struct {
	scalp:              core.Entity,                        // scalp entity; NONE uses this entity itself
	material:           base.Asset_Id,                      // optional hair material asset
	tint:               [3]f32,                             // hair albedo tint
	shadows:            bool,                               // whether strands cast shadows
	strand_count:       u16 `mirai:"min=1,max=4096"`,       // procedural strand count (ignored when guides are set)
	points_per_strand:  u8 `mirai:"min=2,max=32"`,          // control points per strand (default 8)
	substeps:           u8 `mirai:"min=1,max=16"`,           // XPBD substeps per frame (default 4)
	strand_length:      f32 `mirai:"min=0.01,unit=m"`,      // procedural strand length (default 0.35m)
	root_width:         f32 `mirai:"min=0.0005,unit=m"`,    // ribbon width at root (default 0.008m)
	tip_width:          f32 `mirai:"min=0.0002,unit=m"`,    // ribbon width at tip (default 0.002m)
	growth_axis:        [3]f32,                             // procedural scalp hemisphere axis (default {0, 1, 0})
	growth_min_dot:     f32 `mirai:"min=-1,max=1"`,         // min dot(face_normal, growth_axis) (default 0.25)
	stretch_compliance: f32 `mirai:"min=0"`,                // XPBD stretch compliance (0 = inextensible)
	bend_compliance:    f32 `mirai:"min=0"`,                // XPBD 2-hop bend compliance (default 0.02)
	rest_stiffness:     f32 `mirai:"min=0,max=1"`,          // restoration toward live scalp rest curve (default 0.15)
	damping:            f32 `mirai:"min=0"`,                // velocity damping (1/s, default 1.2)
	wind_drag:          f32 `mirai:"min=0"`,                // aerodynamic wind coupling (default 2.0)
	gravity_scale:      f32,                                // multiplier on world gravity (default 1.0)
	inertia_scale:      f32 `mirai:"min=0,max=1"`,          // world-motion inertia (default 0.85)
	teleport_distance:  f32 `mirai:"min=0,unit=m"`,         // snap reset threshold (default 2.0m)
	collision_margin:   f32 `mirai:"min=0,unit=m"`,         // collider offset margin (default 0.005m)
	seed:               u32,                                // deterministic procedural seed
}

HAIR_STRANDS_DEFAULT :: Hair_Strands{
	tint               = {0.18, 0.12, 0.08},
	shadows            = true,
	strand_count       = 128,
	points_per_strand  = 8,
	substeps           = 4,
	strand_length      = 0.35,
	root_width         = 0.008,
	tip_width          = 0.002,
	growth_axis        = {0, 1, 0},
	growth_min_dot     = 0.25,
	stretch_compliance = 0.0001,
	bend_compliance    = 0.02,
	rest_stiffness     = 0.15,
	damping            = 1.2,
	wind_drag          = 2.0,
	gravity_scale      = 1.0,
	inertia_scale      = 0.85,
	teleport_distance  = 2.0,
	collision_margin   = 0.005,
	seed               = 1,
}

@(component, description = "Sphere and capsule colliders (static or bone-attached on GPU) for a Hair_Strands entity.")
Hair_Colliders :: struct {
	items: [HAIR_COLLIDERS_MAX]Hair_Collider,
	count: u32,
}

@(private)
Gpu_Hair_Sim_Params :: struct {
	root_first:         u32,
	strand_count:       u32,
	scalp_mesh:         u32,
	scalp_pose_slot:    u32,
	substeps:           u32,
	collider_count:     u32,
	joint_first:        u32,
	joint_count:        u32,
	flags:              u32,
	dt:                 f32,
	damping:            f32,
	stretch_compliance: f32,
	bend_compliance:    f32,
	rest_stiffness:     f32,
	wind_drag:          f32,
	inertia_scale:      f32,
	collision_margin:   f32,
	time:               f32,
	pad0, pad1:         u32,
	gravity_local:      [4]f32,
	wind_local:         [4]f32,
	prev_to_curr0:      [4]f32,
	prev_to_curr1:      [4]f32,
	prev_to_curr2:      [4]f32,
}
#assert(size_of(Gpu_Hair_Sim_Params) == 160)

@(private)
Gpu_Hair_Ribbon_Params :: struct {
	root_first:       u32,
	vertex_map_first: u32,
	written_word:     u32,
	vertex_count:     u32,
}
#assert(size_of(Gpu_Hair_Ribbon_Params) == 16)

@(private)
Hair_Range :: struct {
	first, count: u32,
}

@(private)
Hair_Pool_Alloc :: struct {
	capacity: u32,
	free:     [HAIR_CAPACITY * 2]Hair_Range,
	count:    int,
	inited:   bool,
}

@(private)
hair_pool_init :: proc(p: ^Hair_Pool_Alloc, capacity: u32) {
	if p.inited {return}
	p.capacity = capacity
	p.free[0] = {0, capacity}
	p.count = 1
	p.inited = true
}

@(private)
hair_pool_take :: proc(p: ^Hair_Pool_Alloc, count: u32) -> (first: u32, ok: bool) {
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
hair_pool_release :: proc(p: ^Hair_Pool_Alloc, first, count: u32) {
	if count == 0 {return}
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
Hair_Guide_Override :: struct {
	entity:            core.Entity,
	points:            [][3]f32,
	points_per_strand: u32,
	version:           u32,
}

@(private)
Hair_Instance :: struct {
	entity:               core.Entity,
	scalp_entity:         core.Entity,
	scalp_mesh:           erender.Mesh_Handle,
	ribbon_asset:         base.Asset_Id,
	ribbon_mesh:          erender.Mesh_Handle,
	ribbon_pose:          erender.Pose_Handle,
	groom:                Hair_Groom_Data,
	ribbon_vmap:          []u32,
	root_first:           u32,
	point_first:          u32,
	vmap_first:           u32,
	scalp_min, scalp_max: [3]f32,
	prev_world:           matrix[4, 4]f32,
	has_prev_world:       bool,
	// Cached build keys
	strand_count:         u16,
	points_per_strand:    u8,
	strand_length:        f32,
	root_width:           f32,
	tip_width:            f32,
	growth_axis:          [3]f32,
	growth_min_dot:       f32,
	seed:                 u32,
	guide_version:        u32,
	// Per-frame solver state
	cfg:                  Hair_Strands,
	scalp_pose_slot:      u32,
	joint_first:          u32,
	joint_count:          u32,
	prev_to_curr:         matrix[4, 4]f32,
	gravity_local:        [3]f32,
	wind_local:           [4]f32,
	colliders:            [HAIR_COLLIDERS_MAX]Hair_Collider,
	collider_count:       u32,
	dt:                   f32,
	time:                 f32,
	reset:                bool,
	uploaded:             bool,
	seen:                 u64,
	valid:                bool,
}

@(storage, host, by_world)
Hair_Strands_Gpu :: struct {
	world:        u64,
	slots:        [HAIR_CAPACITY]Hair_Instance,
	guides:       [HAIR_CAPACITY]Hair_Guide_Override,
	root_alloc:   Hair_Pool_Alloc,
	point_alloc:  Hair_Pool_Alloc,
	vmap_alloc:   Hair_Pool_Alloc,
	pipe_sim:     erender.Pipeline,
	pipe_ribbon:  erender.Pipeline,
	allocator:    mem.Allocator,
	active_count: int,
	frame:        u64,
}

@(private)
HAIR_ROOTS_BUF :: erender.Buffer_Desc{
	name = "hair_roots",
	size = u64(HAIR_MAX_ROOTS) * size_of(Gpu_Hair_Root),
}
@(private)
HAIR_POINTS_BUF :: erender.Buffer_Desc{
	name = "hair_points",
	size = u64(HAIR_MAX_POINTS) * size_of(Gpu_Hair_Point),
}
@(private)
HAIR_VMAP_BUF :: erender.Buffer_Desc{
	name = "hair_ribbon_vmap",
	size = u64(HAIR_MAX_RIBBON_VERTS) * size_of(u32),
}

// Supplies explicit guide strand polylines (packed contiguously, `points_per_strand`
// points per strand) for an entity with Hair_Strands. Pass nil to revert to procedural.
hair_strands_set_guides :: proc(
	state: ^Hair_Strands_Gpu,
	e: core.Entity,
	points: [][3]f32,
	points_per_strand: u32,
	allocator := context.allocator,
) -> bool {
	if state == nil || e == core.NONE {return false}
	if state.allocator.procedure == nil {state.allocator = allocator}
	at := -1
	for &g, i in state.guides {
		if g.entity == e {at = i; break}
		if g.entity == core.NONE && at < 0 {at = i}
	}
	if at < 0 {return false}
	g := &state.guides[at]
	if g.points != nil {delete(g.points, state.allocator); g.points = nil}
	if len(points) == 0 {
		g.entity = core.NONE
		g.points_per_strand = 0
		g.version += 1
		return true
	}
	if points_per_strand < 2 || points_per_strand > HAIR_MAX_POINTS_PER_STRAND || len(points) % int(points_per_strand) != 0 {
		return false
	}
	buf, err := make([][3]f32, len(points), state.allocator)
	if err != nil {return false}
	copy(buf, points)
	g.entity = e
	g.points = buf
	g.points_per_strand = points_per_strand
	g.version += 1
	return true
}

// Returns the live posed ribbon Pose_Handle of a Hair_Strands entity (0 if inactive).
hair_strands_ribbon_pose :: proc(state: ^Hair_Strands_Gpu, e: core.Entity) -> erender.Pose_Handle {
	if state == nil {return 0}
	for s in state.slots {
		if s.valid && s.entity == e {return s.ribbon_pose}
	}
	return 0
}

// Returns the generated ribbon Mesh_Handle of a Hair_Strands entity (0 if inactive).
hair_strands_ribbon_mesh :: proc(state: ^Hair_Strands_Gpu, e: core.Entity) -> erender.Mesh_Handle {
	if state == nil {return 0}
	for s in state.slots {
		if s.valid && s.entity == e {return s.ribbon_mesh}
	}
	return 0
}

@(private)
guide_override_find :: proc(state: ^Hair_Strands_Gpu, e: core.Entity) -> (points: [][3]f32, pps: u32, version: u32) {
	for g in state.guides {
		if g.entity == e {return g.points, g.points_per_strand, g.version}
	}
	return nil, 0, 0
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
hair_slot_drop :: proc(state: ^Hair_Strands_Gpu, renderer: ^erender.Renderer, assets: ^host.Assets, slot: ^Hair_Instance) {
	if !slot.valid {return}
	hair_pool_release(&state.root_alloc, slot.root_first, u32(len(slot.groom.roots)))
	hair_pool_release(&state.point_alloc, slot.point_first, u32(len(slot.groom.points)))
	hair_pool_release(&state.vmap_alloc, slot.vmap_first, u32(len(slot.ribbon_vmap)))
	if slot.ribbon_pose != 0 {erender.pose_remove(renderer, slot.ribbon_pose)}
	if assets != nil && slot.ribbon_asset != {} {host.assets_mesh_release(assets, slot.ribbon_asset)}
	if slot.ribbon_vmap != nil && state.allocator.procedure != nil {delete(slot.ribbon_vmap, state.allocator)}
	hair_groom_destroy(&slot.groom)
	slot^ = {}
}

@(step = "render", loops = "game editor", before = "render_sync")
hair_strands_render :: proc(
	state: ^Hair_Strands_Gpu,
	strands_tbl: ^core.Table(Hair_Strands, .Read),
	colliders_tbl: ^core.Table(Hair_Colliders, .Read),
	meshes: ^core.Table(erender.Mesh_Renderer, .Read),
	worlds: ^core.Table(core.World_Transform, .Read),
	parents: ^core.Table(core.Parent, .Read),
	hidden: ^core.Table(erender.Hidden, .Read),
	winds: ^core.Table(volume.Wind, .Read),
	gravities: ^core.Table(volume.Gravity, .Read),
	volumes: ^core.Table(volume.Volume, .Read),
	sections: ^core.Table(escene.Scene_Reference, .Read),
	splines: ^core.Table(volume.Spline, .Read),
	app: ^host.App,
	extras: ^host.Frame_Extras,
	time: core.Time,
	frame: core.Frame_Time,
	id: core.World_Id,
	poses: ^erender.Posed_Meshes,
) {
	if state == nil || app == nil || app.renderer == nil || app.assets == nil {return}
	if state.allocator.procedure == nil {state.allocator = app.allocator if app.allocator.procedure != nil else context.allocator}
	hair_pool_init(&state.root_alloc, HAIR_MAX_ROOTS)
	hair_pool_init(&state.point_alloc, HAIR_MAX_POINTS)
	hair_pool_init(&state.vmap_alloc, HAIR_MAX_RIBBON_VERTS)

	state.world = erender.world_key(id)
	state.frame += 1
	state.active_count = 0

	if strands_tbl != nil && core.count(strands_tbl) > 0 {
		state.pipe_sim = erender.stage_pipeline(app.renderer, {stage = .Geometry, shader = "hair_sim", name = "hair sim"})
		state.pipe_ribbon = erender.stage_pipeline(app.renderer, {stage = .Geometry, shader = "hair_ribbon", name = "hair ribbon"})
		if state.pipe_sim == 0 || state.pipe_ribbon == 0 {return}

		zones := volume.Where{volumes = volumes, worlds = worlds, parents = parents, sections = sections, splines = splines}
		seconds := f32(time.seconds) + frame.alpha * time.dt if time.playing else f32(app.seconds)
		dt := clamp(frame.dt if frame.dt > 0 else (time.dt if time.dt > 0 else f32(1.0 / 60.0)), f32(1e-4), f32(1.0 / 20.0))

		for row in 0 ..< core.count(strands_tbl) {
			e := core.entity_at(strands_tbl, row)
			cfg := core.at(strands_tbl, row)
			if erender.is_hidden(hidden, parents, e) {continue}
			scalp_e := cfg.scalp if cfg.scalp != core.NONE else e
			scalp_static, has_scalp_mesh := core.get(meshes, scalp_e)
			scalp_wt, has_scalp_world := core.get(worlds, scalp_e)
			if !has_scalp_mesh || !has_scalp_world {continue}
			scalp_mesh, known := erender.mesh_handle(app.assets, scalp_static)
			if !known {continue}

			at := -1
			for &s, i in state.slots {
				if s.valid && s.entity == e {at = i; break}
				if !s.valid && at < 0 {at = i}
			}
			if at < 0 {continue}
			slot := &state.slots[at]

			guide_pts, guide_pps, guide_ver := guide_override_find(state, e)
			rebuild := slot.valid && (
				slot.scalp_entity != scalp_e ||
				slot.scalp_mesh != scalp_mesh ||
				slot.strand_count != cfg.strand_count ||
				slot.points_per_strand != cfg.points_per_strand ||
				slot.strand_length != cfg.strand_length ||
				slot.root_width != cfg.root_width ||
				slot.tip_width != cfg.tip_width ||
				slot.growth_axis != cfg.growth_axis ||
				slot.growth_min_dot != cfg.growth_min_dot ||
				slot.seed != cfg.seed ||
				slot.guide_version != guide_ver)
			if rebuild {
				hair_slot_drop(state, app.renderer, app.assets, slot)
			}

			if !slot.valid {
				scalp_min, scalp_max, bounded := erender.mesh_bounds(app.renderer, scalp_mesh)
				if !bounded {continue}
				s_pos := make([dynamic][3]f32, context.temp_allocator)
				s_idx := make([dynamic]u32, context.temp_allocator)
				s_prim := make([dynamic]u32, context.temp_allocator)
				if !erender.mesh_level0_primitives(app.renderer, scalp_mesh, &s_pos, nil, &s_idx, &s_prim) {continue}

				groom: Hair_Groom_Data
				g_ok: bool
				if len(guide_pts) > 0 {
					groom, g_ok = hair_bind_guides(s_pos[:], s_idx[:], s_prim[:], guide_pts, guide_pps, cfg.root_width, cfg.tip_width, state.allocator)
				} else {
					sc := max(u32(cfg.strand_count), u32(1))
					pps := u32(cfg.points_per_strand) if cfg.points_per_strand >= 2 else u32(8)
					g_len := cfg.strand_length if cfg.strand_length > 0 else f32(0.35)
					groom, g_ok = hair_generate_procedural(s_pos[:], s_idx[:], s_prim[:], sc, pps, g_len, cfg.root_width, cfg.tip_width, cfg.growth_axis, cfg.growth_min_dot, cfg.seed, state.allocator)
				}
				if !g_ok {continue}

				ribbon_geom, rg_ok := hair_build_ribbon_geometry(u32(len(groom.roots)), groom.points_per_strand, context.temp_allocator)
				if !rg_ok {
					hair_groom_destroy(&groom)
					continue
				}
				ribbon_asset, ra_ok := host.assets_mesh_generate(app.assets, ribbon_geom, options = {no_lods = true, label = "hair strands ribbon"})
				if !ra_ok {
					hair_groom_destroy(&groom)
					continue
				}
				ribbon_entry := host.assets_mesh(app.assets, ribbon_asset)
				if ribbon_entry == nil || ribbon_entry.handle == host.ASSETS_MESH_NONE {
					host.assets_mesh_release(app.assets, ribbon_asset)
					hair_groom_destroy(&groom)
					continue
				}
				ribbon_mesh := ribbon_entry.handle
				ribbon_pose, rp_ok := erender.deformable_create(app.renderer, ribbon_mesh)
				if !rp_ok {
					host.assets_mesh_release(app.assets, ribbon_asset)
					hair_groom_destroy(&groom)
					continue
				}

				r_pos := make([dynamic][3]f32, context.temp_allocator)
				r_idx := make([dynamic]u32, context.temp_allocator)
				if !erender.pose_topology(app.renderer, ribbon_pose, &r_pos, nil, &r_idx) {
					erender.pose_remove(app.renderer, ribbon_pose)
					host.assets_mesh_release(app.assets, ribbon_asset)
					hair_groom_destroy(&groom)
					continue
				}
				vmap, vm_ok := hair_decode_ribbon_vertex_map(r_pos[:], u32(len(groom.roots)), groom.points_per_strand, state.allocator)
				if !vm_ok {
					erender.pose_remove(app.renderer, ribbon_pose)
					host.assets_mesh_release(app.assets, ribbon_asset)
					hair_groom_destroy(&groom)
					continue
				}

				r_first, r_ok := hair_pool_take(&state.root_alloc, u32(len(groom.roots)))
				p_first, p_ok := hair_pool_take(&state.point_alloc, u32(len(groom.points)))
				v_first, v_ok := hair_pool_take(&state.vmap_alloc, u32(len(vmap)))
				if !r_ok || !p_ok || !v_ok {
					if r_ok {hair_pool_release(&state.root_alloc, r_first, u32(len(groom.roots)))}
					if p_ok {hair_pool_release(&state.point_alloc, p_first, u32(len(groom.points)))}
					if v_ok {hair_pool_release(&state.vmap_alloc, v_first, u32(len(vmap)))}
					delete(vmap, state.allocator)
					erender.pose_remove(app.renderer, ribbon_pose)
					host.assets_mesh_release(app.assets, ribbon_asset)
					hair_groom_destroy(&groom)
					continue
				}

				// Offset each root's point_first by the global pool offset so GPU shaders index directly.
				for &rt in groom.roots {rt.point_first += p_first}

				slot^ = {
					entity            = e,
					scalp_entity      = scalp_e,
					scalp_mesh        = scalp_mesh,
					ribbon_asset      = ribbon_asset,
					ribbon_mesh       = ribbon_mesh,
					ribbon_pose       = ribbon_pose,
					groom             = groom,
					ribbon_vmap       = vmap,
					root_first        = r_first,
					point_first       = p_first,
					vmap_first        = v_first,
					scalp_min         = scalp_min,
					scalp_max         = scalp_max,
					strand_count      = cfg.strand_count,
					points_per_strand = cfg.points_per_strand,
					strand_length     = cfg.strand_length,
					root_width        = cfg.root_width,
					tip_width         = cfg.tip_width,
					growth_axis       = cfg.growth_axis,
					growth_min_dot    = cfg.growth_min_dot,
					seed              = cfg.seed,
					guide_version     = guide_ver,
					reset             = true,
					uploaded          = false,
					valid             = true,
				}
			}

			slot.seen = state.frame
			slot.cfg = cfg
			slot.dt = dt
			slot.time = seconds

			// Live scalp Pose_Slot header word (GPU_NONE for static scalp; valid word for skinned/morphed scalp).
			scalp_pose := erender.posed_pose(poses, scalp_e)
			slot.scalp_pose_slot = erender.pose_header_word(app.renderer, scalp_pose)
			j_first, j_count, has_bones := erender.skin_bones_range(app.renderer, scalp_pose)
			slot.joint_first = j_first if has_bones else 0
			slot.joint_count = j_count if has_bones else 0

			world_mat := mm.transform_matrix(scalp_wt.transform)
			world_inv := linalg.inverse(world_mat)
			if !slot.has_prev_world {
				slot.prev_world = world_mat
				slot.has_prev_world = true
				slot.prev_to_curr = mm.Mat4(1)
				slot.reset = true
			} else {
				prev_pos := [3]f32{slot.prev_world[0, 3], slot.prev_world[1, 3], slot.prev_world[2, 3]}
				curr_pos := [3]f32{world_mat[0, 3], world_mat[1, 3], world_mat[2, 3]}
				jump := linalg.length(curr_pos - prev_pos)
				tp := cfg.teleport_distance if cfg.teleport_distance > 0 else f32(2.0)
				if jump > tp {
					slot.reset = true
					slot.prev_to_curr = mm.Mat4(1)
				} else {
					slot.prev_to_curr = world_inv * slot.prev_world
				}
				slot.prev_world = world_mat
			}

			center_local := 0.5 * (slot.scalp_min + slot.scalp_max)
			center_world := (world_mat * [4]f32{center_local.x, center_local.y, center_local.z, 1}).xyz
			g_world := gravity_at_point(gravities, zones, center_world) * cfg.gravity_scale
			w_world := volume.wind_at(winds, zones, center_world)
			slot.gravity_local = xform_vec_inv(world_inv, g_world)
			w_local := xform_vec_inv(world_inv, w_world.xyz)
			slot.wind_local = {w_local.x, w_local.y, w_local.z, w_world.w}

			slot.collider_count = 0
			if colliders_tbl != nil {
				if cols, has_cols := core.get(colliders_tbl, e); has_cols {
					n_cols := min(cols.count, HAIR_COLLIDERS_MAX)
					for ci in 0 ..< n_cols {slot.colliders[ci] = cols.items[ci]}
					slot.collider_count = n_cols
				}
			}

			pad := max(cfg.strand_length, f32(0.35)) + 0.25
			erender.deformable_update(app.renderer, slot.ribbon_pose, slot.scalp_min - pad, slot.scalp_max + pad, pad)

			// Submit the posed ribbon mesh into Mirai's unified scene pipeline via Frame_Extras.
			if extras != nil {
				mat_handle := erender.Material_Handle(0)
				if cfg.material != {} {
					if mat := host.assets_material(app.assets, cfg.material); mat != nil {
						mat_handle = erender.Material_Handle(mat.row)
					}
				}
				erender.instance_add(extras, erender.Instance_Desc{
					object_id  = u64(e),
					mesh       = slot.ribbon_mesh,
					pose       = slot.ribbon_pose,
					transform  = world_mat,
					material   = mat_handle,
					tint       = cfg.tint,
					shadowless = !cfg.shadows,
				})
			}
			state.active_count += 1
		}
	}

	for &slot in state.slots {
		if slot.valid && slot.seen != state.frame {
			hair_slot_drop(state, app.renderer, app.assets, &slot)
		}
	}
	if state.active_count > 0 {
		erender.frame_pass(app.renderer, .Geometry, hair_strands_record, state)
	}
}

@(private)
hair_strands_record :: proc(pass: ^erender.Pass, user: rawptr) {
	state := cast(^Hair_Strands_Gpu)user
	if pass.world != state.world || state.active_count == 0 {return}
	if !erender.pass_vertices_begin(pass, "hair_strands") {return}

	r_ok, r_made := erender.pass_buffer(pass, 0, HAIR_ROOTS_BUF)
	p_ok, p_made := erender.pass_buffer(pass, 1, HAIR_POINTS_BUF)
	v_ok, v_made := erender.pass_buffer(pass, 2, HAIR_VMAP_BUF)
	if !r_ok || !p_ok || !v_ok {return}
	reupload_all := r_made || p_made || v_made

	for &slot in state.slots {
		if !slot.valid {continue}
		if !slot.uploaded || reupload_all {
			if len(slot.groom.roots) > 0 {
				erender.pass_buffer_write(pass, HAIR_ROOTS_BUF, u64(slot.root_first) * size_of(Gpu_Hair_Root), raw_data(slot.groom.roots), len(slot.groom.roots) * size_of(Gpu_Hair_Root))
			}
			if len(slot.groom.points) > 0 {
				erender.pass_buffer_write(pass, HAIR_POINTS_BUF, u64(slot.point_first) * size_of(Gpu_Hair_Point), raw_data(slot.groom.points), len(slot.groom.points) * size_of(Gpu_Hair_Point))
			}
			if len(slot.ribbon_vmap) > 0 {
				erender.pass_buffer_write(pass, HAIR_VMAP_BUF, u64(slot.vmap_first) * size_of(u32), raw_data(slot.ribbon_vmap), len(slot.ribbon_vmap) * size_of(u32))
			}
			slot.uploaded = true
			slot.reset = true
		}
	}

	dummy_collider := Hair_Collider{bone = -1}

	for &slot in state.slots {
		if !slot.valid {continue}
		written, _, count, _, known := erender.pass_deformable(pass, slot.ribbon_pose)
		if !known || count == 0 {continue}
		strand_count := u32(len(slot.groom.roots))
		if strand_count == 0 {continue}

		col_ptr := rawptr(&slot.colliders[0]) if slot.collider_count > 0 else rawptr(&dummy_collider)
		col_bytes := int(max(slot.collider_count, 1)) * size_of(Hair_Collider)
		col_rows, col_ok := erender.pass_rows_upload(pass, col_ptr, col_bytes)
		if !col_ok {continue}

		substeps := u32(clamp(int(slot.cfg.substeps), 1, 16))
		if slot.cfg.substeps == 0 {substeps = 4}
		p0, p1, p2 := rows_3x4(slot.prev_to_curr)

		// 1. Register-resident GPU XPBD hair simulation pass (reads live scalp Pose_Slot + skin_joints).
		erender.pass_pipeline(pass, state.pipe_sim)
		erender.pass_buffer(pass, 0, HAIR_ROOTS_BUF)
		erender.pass_buffer(pass, 1, HAIR_POINTS_BUF)
		erender.pass_rows(pass, 2, col_rows)
		bones_bound := erender.pass_skin_bones_bind(pass, 3)
		sim := Gpu_Hair_Sim_Params{
			root_first         = slot.root_first,
			strand_count       = strand_count,
			scalp_mesh         = u32(slot.scalp_mesh),
			scalp_pose_slot    = slot.scalp_pose_slot,
			substeps           = substeps,
			collider_count     = slot.collider_count,
			joint_first        = slot.joint_first,
			joint_count        = slot.joint_count if bones_bound else 0,
			flags              = 1 if slot.reset else 0,
			dt                 = slot.dt,
			damping            = slot.cfg.damping,
			stretch_compliance = slot.cfg.stretch_compliance,
			bend_compliance    = slot.cfg.bend_compliance,
			rest_stiffness     = slot.cfg.rest_stiffness,
			wind_drag          = slot.cfg.wind_drag,
			inertia_scale      = slot.cfg.inertia_scale,
			collision_margin   = slot.cfg.collision_margin,
			time               = slot.time,
			gravity_local      = {slot.gravity_local.x, slot.gravity_local.y, slot.gravity_local.z, 0},
			wind_local         = slot.wind_local,
			prev_to_curr0      = p0,
			prev_to_curr1      = p1,
			prev_to_curr2      = p2,
		}
		if erender.pass_params(pass, &sim, size_of(Gpu_Hair_Sim_Params)) {
			erender.pass_dispatch(pass, (strand_count + 63) / 64)
		}
		slot.reset = false

		// 2. Write posed 3D ribbon strip vertices directly into the ribbon's Pose_Slot.
		erender.pass_pipeline(pass, state.pipe_ribbon)
		erender.pass_buffer(pass, 0, HAIR_ROOTS_BUF)
		erender.pass_buffer(pass, 1, HAIR_POINTS_BUF)
		erender.pass_buffer(pass, 2, HAIR_VMAP_BUF)
		rb := Gpu_Hair_Ribbon_Params{
			root_first       = slot.root_first,
			vertex_map_first = slot.vmap_first,
			written_word     = written,
			vertex_count     = min(count, u32(len(slot.ribbon_vmap))),
		}
		if erender.pass_params(pass, &rb, size_of(Gpu_Hair_Ribbon_Params)) {
			erender.pass_dispatch(pass, (rb.vertex_count + 63) / 64)
		}
	}
}

@(step = "release")
hair_strands_release :: proc(state: ^Hair_Strands_Gpu, renderer: ^erender.Renderer, assets: ^host.Assets, id: core.World_Id) {
	if state == nil {return}
	for &slot in state.slots {
		if slot.valid {hair_slot_drop(state, renderer, assets, &slot)}
	}
	for &g in state.guides {
		if g.points != nil && state.allocator.procedure != nil {
			delete(g.points, state.allocator)
		}
		g = {}
	}
	erender.buffer_release(renderer, id, HAIR_ROOTS_BUF.name)
	erender.buffer_release(renderer, id, HAIR_POINTS_BUF.name)
	erender.buffer_release(renderer, id, HAIR_VMAP_BUF.name)
	state.active_count = 0
}
