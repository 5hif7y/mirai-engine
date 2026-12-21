package mirai_render

import "mirai:asset"
import "mirai:rhi"

@(private)
Visibility_Lists :: struct {visible, moved: rhi.Buffer}

@(private)
Visibility_Shading :: struct {
	list, args: rhi.Buffer,
	stages: Program_Computes,
	nested: [NESTED_VIEW_CAPACITY]Visibility_Lists,
	material_epoch: u64,
	wide_layers: bool,
}

@(private)
visibility_buffer :: proc(r: ^Renderer, dst: ^rhi.Buffer, size: u64, name: string, indirect := false) -> bool {
	if dst^ != 0 && rhi.buffer_size(r.device, dst^) >= size {return true}
	usage := rhi.Buffer_Usage{.Storage, .Indirect} if indirect else {.Storage}
	next := rhi.buffer_create(r.device, {size = size, usage = usage, name = name})
	if next == 0 {set_error(r, "%s: %s", name, rhi.device_error(r.device)); return false}
	if dst^ != 0 {rhi.buffer_destroy(r.device, dst^)}
	dst^ = next
	return true
}

// Specializations are shared with the pipeline key catalog. The general program
// shades its bin while a cheaper version with the same result is compiling.
@(private)
visibility_specialized :: proc(r: ^Renderer, id: u32, flags: rhi.Shader_Constants) -> rhi.Pipeline {
	generic := r.visibility_shading.stages.pipelines[id]
	if flags == {} || generic == 0 {return generic}
	target := pipeline_slot(r, .Vis_Shade, .Any, flags)
	if target == nil {return generic}
	entry, found := program_graphics_entry(r, target, id)
	if entry == nil {return generic}
	if !found {
		code := r.visibility_shading.stages.codes[id]
		entry^ = {target = target, program = id, code = code}
		desc := rhi.Compute_Pipeline_Desc{shader = code, constants = flags, name = code.name}
		decals := VIS_SHADE_COMP_DECALS in flags
		if !pipeline_make(r, &entry.pipeline, compute = desc, spare = !decals, now = decals) {entry^ = {}}
	}
	return entry.pipeline if entry.pipeline != 0 else generic
}

@(private)
visibility_plan :: proc(p: ^Pass) {
	r := p.r
	uses := p.plan.custom_uses + r.node_uses
	if p.inspection.record != nil {
		for use in p.inspection.uses[:clamp(p.inspection.use_count, 0, RENDER_USE_CAPACITY)] {
			uses += {use.resource}
		}
	}
	p.surface_inputs = p.plan.early_surface || r.early_surface ||
	                   r.frame_layout.instance_ids && .Instance in uses ||
	                   .Albedo in uses || .Emission in uses || .Reflectance in uses
	p.motion = p.surface_inputs || stage_asked(r, .Gbuffer) || .Motion in uses ||
	           r.settings.taa && .Resolve in p.plan.stages || p.inspection.mode == .Motion
	p.export_normal = !p.surface_inputs && (.Normal in uses || postprocess_reads_normal(p) ||
	                                        debug_view_pass_needed(p.inspection.mode))
	s := &r.scene
	if p.surface_inputs || s.active_opaque_count == 0 {return}
	for program in renderer_programs(r) {
		if program.domain != .Surface || !program_bit_has(&s.active_opaque_programs, program.id) {continue}
		if program.derivatives {
			p.quad_programs = true
		} else {
			program_compute(r, &r.visibility_shading.stages, program, "vis_shade")
		}
	}
}

@(private)
visibility_shade_prepare :: proc(p: ^Pass) -> bool {
	r, t := p.r, p.t
	if r.scene.active_opaque_count == 0 && !stage_asked(r, .Gbuffer) && !nested_requested(r) {return true}
	// One extra bin for surfaces without a cluster, independent of the scene program limit.
	capacity :: POINTS_PROGRAM_CAPACITY + 1
	work := &r.visibility_shading
	pixels := u64(t.full_width) * u64(t.full_height)
	return visibility_buffer(r, &work.args, capacity * 9 * size_of(u32), "visibility dispatches", true) &&
	       visibility_buffer(r, &work.list, (pixels + capacity * 5) * size_of(u32), "visibility by program")
}

@(private)
visibility_bins :: proc(p: ^Pass, programs, view: u32, moved: bool) {
	r, cmd, t := p.r, p.cmd, p.t
	s, w := &r.scene, &r.visibility_shading
	rhi.cmd_timestamp(cmd, "surface bins")
	details, detailed := program_details(r, cmd)
	detailed &&= s.programmed_rows > 0 && view == 0
	rhi.cmd_fill_buffer(cmd, w.list, 0, u64(programs) * 8, 0)
	rhi.cmd_bind_pipeline(cmd, r.pipelines[.Vis_Bin])
	rhi.cmd_bind_buffer(cmd, SLOT_PASS2, details if detailed else r.dummy_buffer)
	rhi.cmd_bind_texture(cmd, SLOT_PASS3, t.opaque_depth)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS4, w.list)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS6, w.args)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS7, s.cull_state_buffer)
	Params :: struct {detailed, programs, mode, capacity, external, view: u32}
	params := Params{detailed = u32(detailed), programs = programs,
	                 capacity = MOVED_POSITION_WORDS / 3 if moved else 0,
	                 external = u32(p.external_drawn && view == 0), view = view}
	for mode in u32(0) ..< 3 {
		params.mode = mode
		set_params(cmd, &params)
		if mode == 1 {rhi.cmd_dispatch(cmd, 1)} else {rhi.cmd_dispatch(cmd, groups(t.width, 8), groups(t.height, 8))}
	}
}

@(private)
visibility_parameters :: proc(p: ^Pass, id, programs, view: u32) {
	r, t := p.r, p.t
	Params :: struct {
		program, quiet, count, scale: u32,
		sampled, gathered, contact, samples: u32,
		sun_radius: f32,
		scatter, direct, meter: u32,
		export_normal, marks, decals, view, detailed: u32,
	}
	values := Params{
		program = id, quiet = u32(!textures_feedback_turn(r, id)), count = programs,
		scale = transient_scale(r), sampled = u32(t.direct_points != 0),
		gathered = u32(p.gathered), contact = u32(r.settings.contact_shadows),
		samples = clamp(r.settings.direct_samples, 1, DIRECT_SAMPLES_MAX),
		sun_radius = r.settings.sun_radius,
		scatter = u32(.Subsurface in p.surface_needs), direct = 2 if .Direct not_in p.plan.stages else u32(t.direct != 0),
		meter = u32(exposure_of_camera(r, p.camera).mode == .Auto),
		decals = decal_count(p, view), view = view, detailed = u32(view == 0 && r.programs.detailed),
		export_normal = u32(p.export_normal), marks = u32(t.direct_marks != 0),
	}
	set_params(p.cmd, &values)
}

@(private)
decal_count :: proc(p: ^Pass, view: u32) -> u32 {
	return 1 + u32(p.decal_emission) if p.decals && view == 0 else 0
}

// Only an explicit material reader needs the export. Otherwise only programs
// taking screen derivatives draw, directly over the compute result.
@(private)
visibility_fragments :: proc(p: ^Pass, view: u32, flags: rhi.Shader_Constants = {}) {
	r, cmd, t := p.r, p.cmd, p.t
	details, detailed := program_details(r, cmd)
	id := Pipeline_Id.Vis_Quad
	pass := rhi.Render_Pass_Desc{color_count = 1, name = "visibility quads", area = {t.width, t.height}}
	pass.colors[0] = {texture = t.display, load = .Load, store = .Store}
	if p.surface_inputs {
		id = .Vis_Export
		if view != 0 {rhi.cmd_bind_texture(cmd, SLOT_VIEWS, t.views)}
		pass = surface_pass(p, "surface export", .Clear if view == 0 else .Load)
		rhi.cmd_bind_buffer(cmd, SLOT_PASS0, or_dummy(r, r.scene.visible_buffer))
		rhi.cmd_bind_texture(cmd, SLOT_PASS1, t.visibility)
		rhi.cmd_bind_buffer(cmd, SLOT_PASS4, or_dummy(r, r.scene.visible_moved))
		rhi.cmd_bind_texture(cmd, SLOT_PASS6, t.depth)
		rhi.cmd_bind_texture(cmd, SLOT_PASS9, t.decals if p.decals else r.dummy_decals)
		textures_feedback_bind(r, cmd)
	}
	rhi.cmd_bind_buffer(cmd, SLOT_PASS3, or_dummy(r, details))
	rhi.cmd_begin_render_pass(cmd, &pass)
	defer rhi.cmd_end_render_pass(cmd)
	if !p.draw {return}
	base := &r.pipelines[id]
	target := base
	if flags != {} {
		if slot := pipeline_slot(r, .Vis_Quad, .Any, flags); slot != nil {target = slot}
	}
	draw :: proc(p: ^Pass, pipeline: rhi.Pipeline, program, view: u32, detailed: bool) {
		rhi.cmd_bind_pipeline(p.cmd, pipeline)
		if p.surface_inputs {
			params := [5]u32{program, u32(!textures_feedback_turn(p.r, program)), decal_count(p, view), view, u32(detailed && view == 0)}
			set_params(p.cmd, &params)
		} else {
			visibility_parameters(p, program, 0, view)
		}
		rhi.cmd_draw(p.cmd, 3)
	}
	if p.surface_inputs {draw(p, base^, 0, view, detailed)}
	for program in renderer_programs(r) {
		if program.domain != .Surface || !p.surface_inputs && !program.derivatives {continue}
		if !program_bit_has(&r.scene.active_opaque_programs, program.id) {continue}
		// The generic program can stand in only when it won't drop a decal.
		pipe: rhi.Pipeline
		if VIS_SHADE_FRAG_DECALS in flags {
			pipe = program_graphics(r, target, program.id, now = true)
			if pipe == 0 {pipe = program_graphics(r, base, program.id)}
		} else {
			pipe = program_spared(r, base, target, program.id)
		}
		draw(p, pipe, program.id, view, detailed)
	}
}

// Contact_Layers includes anisotropy. Check the table on edits and the separate
// rows of layered instances before restricting a view to coat and unlit.
@(private)
visibility_simple_layers :: proc(p: ^Pass) -> bool {
	if .Layers not_in p.surface_needs {return true}
	if .Contact_Layers not_in p.surface_needs ||
	   p.surface_needs & {.Transmission, .Subsurface} != {} {return false}
	wide :: proc "contextless" (row: ^Gpu_Material) -> bool {
		layers := transmute(asset.Material_Layers)row.layers
		return layers - {.Coat, .Unlit} != {} && !alpha_apart(row.alpha_mode)
	}
	s, w := &p.r.scene, &p.r.visibility_shading
	if w.material_epoch != s.material_epoch {
		w.material_epoch, w.wide_layers = s.material_epoch, false
		for &row in s.materials {
			if wide(&row.shared) {
				w.wide_layers = true
				break
			}
		}
	}
	if w.wide_layers {return false}
	// Batches select table rows by slot. Only instances can replace row values.
	for writer in s.writers {
		if .Layers not_in writer.needs {continue}
		values := s.instances[writer.instance].material_values
		if values == 0 {continue}
		rows := instance_block_rows(instance_material_values_block(s, values))
		for at := 0; at < len(rows); at += INSTANCE_ROW_WORDS {
			if wide(cast(^Gpu_Material)&rows[at + 1]) {return false}
		}
	}
	return true
}

@(private)
visibility_shade :: proc(p: ^Pass) {
	r, s := p.r, &p.r.scene
	defer bind_scene_table(p)
	simple := !p.surface_inputs && visibility_simple_layers(p)
	visibility_camera(p, 0, {s.visible_buffer, s.visible_moved}, simple)
	if p.surface_inputs {return}
	for constants, i in p.nested_constants[:p.nested_count] {
		rhi.cmd_bind_transient(p.cmd, SLOT_FRAME, constants)
		visibility_camera(p, u32(i + 1), r.visibility_shading.nested[i], simple)
	}
}

@(private)
visibility_camera :: proc(p: ^Pass, view: u32, lists: Visibility_Lists, simple: bool) {
	r, cmd, t := p.r, p.cmd, p.t
	s, w := &r.scene, &r.visibility_shading
	imported := p.surface_inputs || p.external_drawn && view == 0
	binned := !p.surface_inputs && (s.active_opaque_count != 0 || imported || p.nested_count != 0)
	programs := max(1, r.points.programs) + u32(imported) if binned else 0
	moved := view == 0 && lists.moved != 0
	if binned {
		rhi.cmd_bind_buffer(cmd, SLOT_PASS0, or_dummy(r, lists.visible))
		rhi.cmd_bind_texture(cmd, SLOT_PASS1, t.visibility)
		visibility_bins(p, programs, view, moved)
	}
	rhi.cmd_timestamp(cmd, "visibility lighting")
	rhi.cmd_bind_texture(cmd, SLOT_PASS2, t.direct_marks if t.direct_marks != 0 else r.dummy_marks)
	rhi.cmd_bind_texture(cmd, SLOT_PASS5, t.display)
	rhi.cmd_bind_texture(cmd, SLOT_PASS6, t.opaque_depth)
	rhi.cmd_bind_texture(cmd, SLOT_PASS7, texture_or_dummy(r, t.direct_points))
	rhi.cmd_bind_texture(cmd, SLOT_PASS8, t.shadow_atlas.depth if p.maps else r.dummy_texture)
	rhi.cmd_bind_texture(cmd, SLOT_TLAS_REFS, t.subsurface[0] if .Subsurface in p.surface_needs else r.dummy_scatter)
	rhi.cmd_bind_texture(cmd, SLOT_LIGHT_LISTS, light_grid_lists(r))
	rhi.cmd_bind_texture(cmd, SLOT_DIRECT_BLOCKERS, p.gi)
	rhi.cmd_bind_texture(cmd, SLOT_GLASS_DEPTH, t.contact_back if p.gathered && .Contact_Layers in p.surface_needs else r.dummy_texture)
	rhi.cmd_bind_texture(cmd, SLOT_BLAS_TRIANGLES, texture_or_dummy(r, t.direct))
	run :: proc(p: ^Pass, pipeline: rhi.Pipeline, id, count, view: u32, table: u32 = 0) {
		rhi.cmd_bind_pipeline(p.cmd, pipeline)
		visibility_parameters(p, id, count, view)
		if count == 0 {
			rhi.cmd_dispatch(p.cmd, groups(p.t.width, 8), groups(p.t.height, 8))
		} else {
			rhi.cmd_dispatch_indirect(p.cmd, p.r.visibility_shading.args, u64(table * count + id) * 3 * size_of(u32))
		}
	}
	if imported {
		rhi.cmd_bind_texture(cmd, SLOT_PASS0, t.albedo)
		rhi.cmd_bind_texture(cmd, SLOT_PASS1, t.normal)
		rhi.cmd_bind_texture(cmd, SLOT_PASS3, t.emission)
		rhi.cmd_bind_texture(cmd, SLOT_BLAS_NODES, texture_or_dummy(r, t.motion))
		rhi.cmd_bind_buffer(cmd, SLOT_TLAS_NODES, w.list if binned else r.dummy_buffer)
		run(p, r.pipelines[.Vis_Import], programs - 1 if binned else 0, programs, view)
		if !binned {return}
	}
	rhi.cmd_bind_buffer(cmd, SLOT_PASS0, or_dummy(r, lists.visible))
	rhi.cmd_bind_texture(cmd, SLOT_PASS1, t.visibility)
	rhi.cmd_bind_texture(cmd, SLOT_BLAS_NODES, t.normal if p.export_normal else r.dummy_uint)
	rhi.cmd_bind_texture(cmd, SLOT_DETAILS, t.motion if p.motion else r.dummy_motion)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS3, w.list if binned else r.dummy_buffer)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS4, or_dummy(r, lists.moved))
	rhi.cmd_bind_texture(cmd, SLOT_PASS9, t.decals if p.decals && view == 0 else r.dummy_decals)
	textures_feedback_bind(r, cmd)
	// The default program handles both unprogrammed geometry and the sky.
	// All constants remove work already guarded by the same view conditions.
	constants := rhi.Shader_Constants{}
	if p.frame.debug_view == 0 && .Subsurface not_in p.surface_needs &&
	   (p.gathered || !p.use_gi) && (p.frame.flags & FRAME_FLAG_GI_GIVEN == 0) {
		constants += {VIS_SHADE_COMP_LIT}
	}
	if p.frame.media.counts.x == 0 {constants += {VIS_SHADE_COMP_DRY}}
	if .Layers not_in p.surface_needs {constants += {VIS_SHADE_COMP_UNLAYERED}}
	if !sun_maps_needed(r) {constants += {VIS_SHADE_COMP_UNSHADOWED}}
	// Two bits select sampled, directional, listed or compact listed lighting.
	if t.direct_points == 0 {
		listed := lights_listed(p.frame)
		if listed {constants += {VIS_SHADE_COMP_LISTED}}
		if !listed || compact_lights(&p.frame, len(s.lights), &s.light_grid) {
			constants += {VIS_SHADE_COMP_DIRECTIONAL}
		}
	}
	applied := rhi.Shader_Constants{VIS_SHADE_COMP_DECALS} if decal_count(p, view) != 0 else {}
	rows := constants
	if simple && .Layers in p.surface_needs {rows += {VIS_SHADE_COMP_SIMPLE}}
	base := pipeline_of(r, .Vis_Shade, rows + applied, rows)^
	if !binned {run(p, base, 0, 0, view); return}
	// Each dispatch owns disjoint pixels and updates feedback with atomics.
	defer {if p.quad_programs {visibility_fragments(p, view, constants + applied)}}
	rhi.cmd_independent_dispatches(cmd, true)
	defer rhi.cmd_independent_dispatches(cmd, false)
	run(p, base, 0, programs, view)
	for program in renderer_programs(r) {
		if program.domain != .Surface || program.id == 0 || program.id >= r.points.programs || !program_bit_has(&s.active_opaque_programs, program.id) {continue}
		pid := program.id
		if program.derivatives {continue}
		flags := constants + applied
		if applied == {} && !program_bit_has(&s.full_input_programs, pid) {
			flags += {VIS_SHADE_COMP_SIMPLE}
		}
		pipe := visibility_specialized(r, pid, flags)
		if moved && VIS_SHADE_COMP_SIMPLE in flags && pipe != 0 && pipe != w.stages.pipelines[pid] {
			run(p, pipe, pid, programs, view, 1)
			run(p, w.stages.pipelines[pid], pid, programs, view, 2)
		} else {
			run(p, pipe if pipe != 0 else base, pid, programs, view)
		}
	}
}
