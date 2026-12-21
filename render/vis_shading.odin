package mirai_render

import "mirai:rhi"

@(private)
NORMAL_UNWRITTEN :: 0x800 // outside the range of gbuffer_normal_pack

@(private)
Visibility_Shading :: struct {
	list, args: rhi.Buffer,
	capacity: u32,
	stages: Program_Computes,
}

// Specializations are shared with the pipeline key catalog. The general program
// shades its bin while a cheaper version with the same result is compiling.
@(private)
visibility_specialized :: proc(r: ^Renderer, id: u32, flags: rhi.Shader_Constants) -> rhi.Pipeline {
	generic := r.visibility_shading.stages.pipelines[id]
	if flags == {} {return generic}
	target := pipeline_slot(r, .Vis_Shade, .Any, flags)
	if target == nil {return generic}
	entry, found := program_graphics_entry(r, target, id)
	if entry == nil {return generic}
	if !found {
		code := r.visibility_shading.stages.codes[id]
		entry^ = {target = target, program = id, code = code}
		desc := rhi.Compute_Pipeline_Desc{shader = code, constants = flags, name = code.name}
		if !pipeline_make(r, &entry.pipeline, compute = desc, spare = true) {entry^ = {}}
	}
	return entry.pipeline if entry.pipeline != 0 else generic
}

// Only a consumer of the whole attachment set or a child overwriting the
// cluster list needs every material exported. Quads use the import bin alone.
@(private)
visibility_plan :: proc(p: ^Pass) {
	r := p.r
	uses := p.plan.custom_uses + r.node_uses
	if p.inspection.record != nil {
		for use in p.inspection.uses[:clamp(p.inspection.use_count, 0, RENDER_USE_CAPACITY)] {
			uses += {use.resource}
		}
	}
	p.surface_inputs = p.plan.early_surface || r.early_surface || .Nested in p.plan.stages && nested_requested(r) ||
	                   r.frame_layout.instance_ids && (.Instance in uses || stage_asked(r, .Gbuffer)) ||
	                   r.resolve_counted ||
	                   .Albedo in uses || .Emission in uses || .Reflectance in uses ||
	                   .Composite not_in p.plan.stages
	p.export_normal = !p.surface_inputs && (.Normal in uses || postprocess_reads_normal(p) ||
	                                        debug_view_pass_needed(p.inspection.mode))
	s := &r.scene
	if p.surface_inputs || s.active_opaque_count == 0 {return}
	for program in renderer_programs(r) {
		if program.domain != .Surface || !program_bit_has(&s.active_opaque_programs, program.id) {continue}
		if program.derivatives || program_compute(r, &r.visibility_shading.stages, program, "vis_shade") == 0 {
			program_bit_set(&p.raster_programs, program.id)
		}
	}
}

@(private)
raster_materials :: proc "contextless" (p: ^Pass) -> bool {
	return p.surface_inputs || p.decals || .Subsurface in p.gbuffer || p.raster_programs != {}
}

@(private)
visibility_shade_prepare :: proc(p: ^Pass) -> bool {
	r, t := p.r, p.t
	if !raster_materials(p) && r.scene.active_opaque_count == 0 && !stage_asked(r, .Gbuffer) {return true}
	// One extra bin for surfaces without a cluster, independent of the scene program limit.
	capacity :: POINTS_PROGRAM_CAPACITY + 1
	work := &r.visibility_shading
	if work.args == 0 {
		work.args = rhi.buffer_create(r.device, {size = capacity * 9 * size_of(u32), usage = {.Storage, .Indirect}, name = "visibility dispatches"})
		if work.args == 0 {set_error(r, "visibility dispatches: %s", rhi.device_error(r.device)); return false}
	}
	pixels := t.full_width * t.full_height
	if pixels > work.capacity {
		size := (u64(pixels) + capacity * 5) * size_of(u32)
		list := rhi.buffer_create(r.device, {size = size, usage = {.Storage}, name = "visibility by program"})
		if list == 0 {set_error(r, "visibility by program: %s", rhi.device_error(r.device)); return false}
		if work.list != 0 {rhi.buffer_destroy(r.device, work.list)}
		work.list, work.capacity = list, pixels
	}
	return true
}

@(private)
visibility_bins :: proc(p: ^Pass, programs: u32) {
	r, cmd, t := p.r, p.cmd, p.t
	s, w := &r.scene, &r.visibility_shading
	rhi.cmd_timestamp(cmd, "surface bins")
	details, detailed := program_details(r, cmd)
	detailed &&= s.programmed_rows > 0
	rhi.cmd_fill_buffer(cmd, w.list, 0, u64(programs) * 8, 0)
	rhi.cmd_bind_pipeline(cmd, r.pipelines[.Vis_Bin])
	rhi.cmd_bind_buffer(cmd, SLOT_PASS2, details if detailed else r.dummy_buffer)
	rhi.cmd_bind_texture(cmd, SLOT_PASS3, t.depth if detailed || p.external_drawn else r.dummy_texture)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS4, w.list)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS6, w.args)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS7, s.cull_state_buffer)
	rhi.cmd_bind_texture(cmd, SLOT_PASS5, t.normal if raster_materials(p) else r.dummy_uint)
	scatter := .Subsurface in p.gbuffer
	rhi.cmd_bind_texture(cmd, SLOT_PASS8, t.subsurface[0] if scatter else r.dummy_texture)
	Params :: struct {
		detailed, programs, mode, capacity: u32,
		external, unwritten, scatter: u32,
	}
	params := Params{detailed = u32(detailed), programs = programs,
	                 capacity = MOVED_POSITION_WORDS / 3 if s.visible_moved != 0 else 0,
	                 external = u32(p.external_drawn), scatter = u32(scatter),
	                 unwritten = NORMAL_UNWRITTEN if raster_materials(p) else 0}
	for mode in u32(0) ..< 3 {
		params.mode = mode
		set_params(cmd, &params)
		if mode == 1 {rhi.cmd_dispatch(cmd, 1)} else {rhi.cmd_dispatch(cmd, groups(t.width, 8), groups(t.height, 8))}
	}
}

@(private)
visibility_parameters :: proc(p: ^Pass, id, programs: u32) {
	r, t := p.r, p.t
	Params :: struct {
		program, quiet, count, scale: u32,
		sampled, gathered, contact, samples: u32,
		sun_radius: f32,
		scatter, direct, meter: u32,
		export_normal, marks: u32,
	}
	values := Params{
		program = id, quiet = u32(!textures_feedback_turn(r, id)), count = programs,
		scale = transient_scale(r), sampled = u32(t.direct_points != 0),
		gathered = u32(p.gathered), contact = u32(r.settings.contact_shadows),
		samples = clamp(r.settings.direct_samples, 1, DIRECT_SAMPLES_MAX),
		sun_radius = max(r.settings.sun_radius, SUN_RADIUS),
		scatter = u32(.Subsurface in p.gbuffer), direct = 2 if .Direct not_in p.plan.stages else u32(t.direct != 0),
		meter = u32(exposure_of_camera(r, p.camera).mode == .Auto),
		export_normal = u32(p.export_normal), marks = u32(t.direct_marks != 0),
	}
	set_params(p.cmd, &values)
}

@(private)
visibility_shade :: proc(p: ^Pass) {
	r, cmd, t := p.r, p.cmd, p.t
	s, w := &r.scene, &r.visibility_shading
	imported := p.external_drawn || raster_materials(p)
	binned := !p.surface_inputs && (s.active_opaque_count != 0 || imported)
	programs := max(1, r.points.programs) + u32(imported) if binned else 0
	if binned {
		rhi.cmd_bind_buffer(cmd, SLOT_PASS0, or_dummy(r, s.visible_buffer))
		rhi.cmd_bind_texture(cmd, SLOT_PASS1, t.visibility)
		visibility_bins(p, programs)
	}
	rhi.cmd_timestamp(cmd, "visibility lighting")
	rhi.cmd_bind_texture(cmd, SLOT_PASS2, t.direct_marks if t.direct_marks != 0 else r.dummy_marks)
	rhi.cmd_bind_texture(cmd, SLOT_PASS5, t.display)
	rhi.cmd_bind_texture(cmd, SLOT_PASS6, t.opaque_depth)
	rhi.cmd_bind_texture(cmd, SLOT_PASS7, texture_or_dummy(r, t.direct_points))
	rhi.cmd_bind_texture(cmd, SLOT_PASS8, t.shadow_atlas.depth if p.maps else r.dummy_texture)
	rhi.cmd_bind_texture(cmd, SLOT_PASS9, texture_or_dummy(r, t.direct_sun_points))
	rhi.cmd_bind_texture(cmd, SLOT_LIGHT_LISTS, light_grid_lists(r))
	rhi.cmd_bind_texture(cmd, SLOT_DIRECT_BLOCKERS, p.gi)
	rhi.cmd_bind_texture(cmd, SLOT_GLASS_DEPTH, t.contact_back if p.gathered && pass_contact_layers(p) else r.dummy_texture)
	rhi.cmd_bind_texture(cmd, SLOT_BLAS_TRIANGLES, texture_or_dummy(r, t.direct))
	defer bind_scene_table(p)
	if imported {
		rhi.cmd_bind_pipeline(cmd, r.pipelines[.Vis_Import])
		rhi.cmd_bind_texture(cmd, SLOT_PASS0, t.albedo)
		rhi.cmd_bind_texture(cmd, SLOT_PASS1, t.normal)
		rhi.cmd_bind_texture(cmd, SLOT_PASS3, t.emission)
		rhi.cmd_bind_texture(cmd, SLOT_PASS4, t.subsurface[0] if .Subsurface in p.gbuffer else r.dummy_texture)
		rhi.cmd_bind_texture(cmd, SLOT_BLAS_NODES, texture_or_dummy(r, t.motion))
		rhi.cmd_bind_buffer(cmd, SLOT_TLAS_NODES, w.list if binned else r.dummy_buffer)
		if !binned {
			visibility_parameters(p, 0, 0)
			rhi.cmd_dispatch(cmd, groups(t.width, 8), groups(t.height, 8))
			return
		}
		visibility_parameters(p, programs - 1, programs)
		rhi.cmd_dispatch_indirect(cmd, w.args, u64(programs - 1) * 3 * size_of(u32))
	}
	rhi.cmd_bind_buffer(cmd, SLOT_PASS0, or_dummy(r, s.visible_buffer))
	rhi.cmd_bind_texture(cmd, SLOT_PASS1, t.visibility)
	rhi.cmd_bind_texture(cmd, SLOT_BLAS_NODES, t.normal if p.export_normal else r.dummy_uint)
	rhi.cmd_bind_texture(cmd, SLOT_DETAILS, t.motion if p.motion else r.dummy_motion)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS3, w.list if binned else r.dummy_buffer)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS4, or_dummy(r, s.visible_moved))
	textures_feedback_bind(r, cmd)
	// The default program handles both unprogrammed geometry and the sky.
	// All constants remove work already guarded by the same view conditions.
	constants := rhi.Shader_Constants{}
	if p.frame.debug_view == 0 {constants += {VIS_SHADE_COMP_LIT}}
	if p.frame.media.counts.x == 0 {constants += {VIS_SHADE_COMP_DRY}}
	if !pass_lets_through(p) {constants += {VIS_SHADE_COMP_UNLAYERED}}
	if p.gathered {constants += {VIS_SHADE_COMP_GATHERED}}
	if !sun_maps_needed(r) {constants += {VIS_SHADE_COMP_UNSHADOWED}}
	if t.direct_points == 0 && !lights_listed(p.frame) {constants += {VIS_SHADE_COMP_DIRECTIONAL}}
	if compact_lights(&p.frame, len(s.lights), &s.light_grid) {constants += {VIS_SHADE_COMP_COMPACT}}
	base := pipeline_of(r, .Vis_Shade, constants, constants)^
	if !binned {
		rhi.cmd_bind_pipeline(cmd, base)
		visibility_parameters(p, 0, 0)
		rhi.cmd_dispatch(cmd, groups(t.width, 8), groups(t.height, 8))
		return
	}
	run :: proc(p: ^Pass, pipeline: rhi.Pipeline, id, count: u32, table: u32 = 0) {
		r, cmd := p.r, p.cmd
		rhi.cmd_bind_pipeline(cmd, pipeline)
		visibility_parameters(p, id, count)
		rhi.cmd_dispatch_indirect(cmd, r.visibility_shading.args, u64(table * count + id) * 3 * size_of(u32))
	}
	// Each dispatch owns disjoint pixels and updates feedback with atomics.
	rhi.cmd_independent_dispatches(cmd, true)
	defer rhi.cmd_independent_dispatches(cmd, false)
	run(p, base, 0, programs)
	for program in renderer_programs(r) {
		if program.domain != .Surface || program.id == 0 || program.id >= r.points.programs || !program_bit_has(&s.active_opaque_programs, program.id) {continue}
		pid := program.id
		if program_bit_has(&p.raster_programs, pid) {continue}
		flags := constants
		if !program_bit_has(&s.full_input_programs, pid) {flags += {VIS_SHADE_COMP_SIMPLE}}
		pipe := visibility_specialized(r, pid, flags)
		// If the moved vertex cache filled, the GPU selects the program
		// that can evaluate its vertex hook from the original positions.
		if s.visible_moved != 0 && VIS_SHADE_COMP_SIMPLE in flags && pipe != w.stages.pipelines[pid] {
			run(p, pipe, pid, programs, 1)
			run(p, w.stages.pipelines[pid], pid, programs, 2)
		} else {
			run(p, pipe, pid, programs)
		}
	}
}
