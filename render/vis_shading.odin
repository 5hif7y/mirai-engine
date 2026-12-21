package mirai_render

import "mirai:asset"
import "mirai:rhi"

@(private)
Visibility_Lists :: struct {visible, moved: rhi.Buffer}

@(private)
VISIBILITY_BIN_CAPACITY :: POINTS_PROGRAM_CAPACITY + 2

@(private)
Visibility_Shading :: struct {
	list, args: rhi.Buffer,
	stages: Program_Computes,
	nested: [NESTED_VIEW_CAPACITY]Visibility_Lists,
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
	p.motion = .Motion in uses ||
	           r.settings.taa && .Resolve in p.plan.stages || p.inspection.mode == .Motion
	p.export_normal = .Normal in uses || postprocess_reads_normal(p) ||
	                  debug_view_pass_needed(p.inspection.mode)
	s := &r.scene
	if s.active_opaque_count == 0 {return}
	for program in renderer_programs(r) {
		if program.domain != .Surface || !program_bit_has(&s.active_opaque_programs, program.id) {continue}
		program_compute(r, &r.visibility_shading.stages, program, "vis_shade")
	}
}

@(private)
visibility_shade_prepare :: proc(p: ^Pass) -> bool {
	r, t := p.r, p.t
	if r.scene.active_opaque_count == 0 && !nested_requested(r) && .Layers not_in p.surface_needs {
		return true
	}
	capacity :: VISIBILITY_BIN_CAPACITY
	work := &r.visibility_shading
	pixels := u64(t.full_width) * u64(t.full_height)
	return visibility_buffer(r, &work.args, capacity * 9 * size_of(u32), "visibility dispatches", true) &&
	       visibility_buffer(r, &work.list, (pixels + capacity * 5) * size_of(u32), "visibility by program")
}

@(private)
visibility_bins :: proc(p: ^Pass, modes: ^Visibility_Modes, view: u32, moved: bool) {
	r, cmd, t := p.r, p.cmd, p.t
	s, w := &r.scene, &r.visibility_shading
	rhi.cmd_timestamp(cmd, "surface bins")
	details, detailed := r.dummy_buffer, false
	if modes.ready != {} && view == 0 {details, detailed = program_details(r, cmd)}
	rhi.cmd_fill_buffer(cmd, w.list, 0, u64(modes.count) * 8, 0)
	rhi.cmd_bind_pipeline(cmd, r.pipelines[.Vis_Bin])
	rhi.cmd_bind_buffer(cmd, SLOT_PASS2, details if detailed else r.dummy_buffer)
	rhi.cmd_bind_texture(cmd, SLOT_PASS3, t.opaque_depth)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS4, w.list)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS6, w.args)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS7, s.cull_state_buffer)
	Params :: struct {
		ready: [POINTS_PROGRAM_WORDS]u64,
		detailed, programs, mode, capacity, view, rows, check_ready, layer_word: u32,
	}
	params := Params{
		ready = modes.ready,
		check_ready = u32(s.active_opaque_count == 0 || modes.ready != s.active_opaque_programs),
		layer_word = u32(offset_of(Gpu_Material, layers) / size_of(u32)),
		detailed = u32(detailed), programs = modes.count, rows = modes.programs,
		capacity = visibility_moved_capacity(p) if moved else 0, view = view,
	}
	for mode in u32(0) ..< 3 {
		params.mode = mode
		set_params(cmd, &params)
		if mode == 1 {rhi.cmd_dispatch(cmd, 1)} else {rhi.cmd_dispatch(cmd, groups(t.width, 8), groups(t.height, 8))}
	}
}

// gbuffer_position_stride stores the previous position with motion enabled.
@(private)
visibility_moved_capacity :: proc(p: ^Pass) -> u32 {
	return MOVED_POSITION_WORDS / 6 if p.motion else MOVED_POSITION_WORDS / 3
}

// A normal-only dispatch serves readers before Composite without lighting the view twice.
@(private)
Visibility_Output :: enum u32 {Color, Color_Normal, Normal_Roughness, Normal_Flags}

@(private)
visibility_parameters :: proc(p: ^Pass, id, programs, view: u32, output: Visibility_Output) {
	r, t := p.r, p.t
	Params :: struct {
		program, quiet, count, scale: u32,
		sampled, gathered, contact, samples: u32,
		sun_radius: f32,
		scatter, direct, meter: u32,
		output, marks, decals, view: u32,
	}
	feedback := id if id < r.points.programs else 0
	values := Params{
		program = id, quiet = u32(!textures_feedback_turn(r, feedback)), count = programs,
		scale = transient_scale(r), sampled = u32(p.direct_points),
		gathered = u32(p.gathered), contact = u32(r.settings.contact_shadows),
		samples = clamp(r.settings.direct_samples, 1, DIRECT_SAMPLES_MAX),
		sun_radius = r.settings.sun_radius,
		scatter = u32(.Subsurface in p.surface_needs), direct = 2 if .Direct not_in p.plan.stages else u32(t.direct != 0),
		meter = u32(exposure_of_camera(r, p.camera).mode == .Auto),
		decals = decal_count(p, view), view = view,
		output = u32(output), marks = u32(t.direct_marks != 0),
	}
	set_params(p.cmd, &values)
}

@(private)
decal_count :: proc(p: ^Pass, view: u32) -> u32 {
	return 1 + u32(p.decal_emission) if p.decals && view == 0 else 0
}

@(private)
Visibility_Modes :: struct {
	programs: u32, // First appended row bin, after the sky and Surface program ids.
	count: u32, // Total bins, or zero for a direct dispatch.
	ready: [POINTS_PROGRAM_WORDS]u64,
	layers: [VISIBILITY_BIN_CAPACITY]asset.Material_Layers,
	common, unsampled: rhi.Shader_Constants,
}

// Opaque instances outside the writer lists have only unlayered rows.
@(private)
visibility_plain_rows :: proc(s: ^Scene_State) -> bool {
	outside := len(s.instances) - s.hidden_count - len(s.writers)
	if outside > len(s.translucent) {return true}
	if outside > 0 {
		for &inst, i in s.instances {
			if s.instance_lists[i][.Writers] == 0 &&
			   inst.meta.w & (INSTANCE_FLAG_HIDDEN | INSTANCE_FLAG_BLENDED) == 0 {return true}
		}
	}
	b := &s.batch
	if len(b.rows) > len(b.writers) {
		for index, i in b.drawn {
			flags := b.rows[i].meta.w
			if b.records[index].needs == {} && flags & INSTANCE_FLAG_BLENDED == 0 &&
			   flags >> INSTANCE_LAYERS_SHIFT != 0 {return true}
		}
	}
	return false
}

// Resolve the same slots and overrides as instance_alpha. Each GPU row
// already includes the program's declared layers, even while it compiles.
@(private)
visibility_layers :: proc(p: ^Pass, modes: ^Visibility_Modes) {
	r, s := p.r, &p.r.scene
	modes.programs = max(1, r.points.programs)
	if s.active_opaque_count != 0 || p.nested_count != 0 {modes.count = modes.programs}
	fading: [POINTS_PROGRAM_WORDS]u64
	if s.active_opaque_count != 0 {
		for &program in renderer_programs(r) {
			id := program.id
			if program.domain != .Surface || !program_bit_has(&s.active_opaque_programs, id) {continue}
			if r.visibility_shading.stages.pipelines[id] == 0 {continue}
			program_bit_set(&modes.ready, id)
			if program.detail > 0 {program_bit_set(&fading, id)}
			modes.layers[id] += program.layers
		}
	}
	if .Layers not_in p.surface_needs {return}
	collect :: proc(
		s: ^Scene_State, modes: ^Visibility_Modes, inst: ^Gpu_Instance,
		fading: ^[POINTS_PROGRAM_WORDS]u64,
	) -> (plain: bool) {
		mesh := &s.meshes[inst.meta.x & INSTANCE_MESH_MASK]
		palette := instance_slots(s, inst.material_values)
		for packed in s.indices[mesh.slot_word:][:mesh.slot_count] {
			row := instance_row(packed, inst.meta.y, palette)
			if int(row) >= len(s.materials) {continue}
			m := instance_material(s, inst.material_values, row)
			if alpha_apart(m.alpha_mode) {continue}
			layers := transmute(asset.Material_Layers)m.layers - {.Unlit}
			id := m.program_id
			if id < modes.programs && program_bit_has(&modes.ready, id) {
				modes.layers[id] += layers
				if !program_bit_has(fading, id) {continue}
			}
			if layers == {} {plain = true; continue}
			full := layers - {.Coat, .Stylized} != {}
			modes.layers[modes.programs + u32(full)] += layers
		}
		return
	}
	plain := modes.count != 0 // The sky already needs bin zero when binning.
	for w in s.writers {
		if !plain || .Layers in w.needs {
			plain = collect(s, modes, &s.instances[w.instance], &fading) || plain
		}
	}
	for w in s.batch.writers {
		if !plain || .Layers in w.needs {
			plain = collect(s, modes, &s.batch.rows[w.instance], &fading) || plain
		}
	}
	simple, full := modes.layers[modes.programs], modes.layers[modes.programs + 1]
	if !plain && (simple == {} || full == {}) && !visibility_plain_rows(s) {
		modes.layers[0] = simple + full
	} else if full != {} {
		modes.count = modes.programs + 2
	} else if simple != {} {
		modes.count = modes.programs + 1
	}
}

@(private)
visibility_modes :: proc(p: ^Pass) -> (modes: Visibility_Modes) {
	r, s := p.r, &p.r.scene
	visibility_layers(p, &modes)
	if p.frame.debug_view == 0 && .Subsurface not_in p.surface_needs &&
	   (p.gathered || !p.use_gi) && p.frame.flags & FRAME_FLAG_GI_GIVEN == 0 {
		modes.common += {VIS_SHADE_COMP_LIT}
	}
	if p.frame.media.counts.x == 0 {modes.common += {VIS_SHADE_COMP_DRY}}
	// A mapped primary view can sample the sun independently of local lights.
	if !p.direct_points || p.maps && p.camera.projection == .Perspective &&
	   !direct_local_points_needed(r, p) {
		if lights_listed(p.frame) {modes.unsampled += {VIS_SHADE_COMP_LISTED}}
		if modes.unsampled == {} || compact_lights(&p.frame, len(s.lights), &s.light_grid) {
			modes.unsampled += {VIS_SHADE_COMP_DIRECTIONAL}
		}
	}
	return
}

@(private)
visibility_flags :: proc(
	p: ^Pass, modes: ^Visibility_Modes, id, view: u32,
) -> (flags: rhi.Shader_Constants) {
	layers := modes.layers[id] - {.Unlit}
	flags = modes.common
	if decal_count(p, view) != 0 {flags += {VIS_SHADE_COMP_DECALS}}
	if !p.direct_points || view == 0 {flags += modes.unsampled}
	// Eight constants fit. Directional and compact bins already exclude shapes,
	// so their last light bit can specialize away sun shadows instead.
	if VIS_SHADE_COMP_DIRECTIONAL in flags {
		if !sun_maps_needed(p.r) {flags += {VIS_SHADE_COMP_UNSHADOWED}}
	} else if !p.r.scene.light_grid.shaped && !p.r.frame_layout.light_hooks {
		flags += {VIS_SHADE_COMP_UNSHADOWED}
	}
	if layers == {} {flags += {VIS_SHADE_COMP_UNLAYERED}}
	// Row shaders restrict layers. Surface programs restrict vertex and row inputs.
	if id == 0 || id >= modes.programs {
		if layers != {} && layers - {.Coat, .Stylized} == {} {flags += {VIS_SHADE_COMP_SIMPLE}}
	} else if VIS_SHADE_COMP_DECALS not_in flags &&
	          !program_bit_has(&p.r.scene.full_input_programs, id) &&
	          (p.r.scene.visible_moved == 0 || p.nested_count == 0) {
		flags += {VIS_SHADE_COMP_SIMPLE}
	}
	return
}

@(private)
visibility_shade :: proc(p: ^Pass, mode := Visibility_Output.Color) {
	r, s := p.r, &p.r.scene
	defer bind_scene_table(p)
	output := Visibility_Output.Color_Normal if mode == .Color && p.export_normal else mode
	modes := visibility_modes(p)
	visibility_camera(p, 0, {s.visible_buffer, s.visible_moved}, &modes, output)
	for constants, i in p.nested_constants[:p.nested_count] {
		rhi.cmd_bind_transient(p.cmd, SLOT_FRAME, constants)
		visibility_camera(p, u32(i + 1), r.visibility_shading.nested[i], &modes, output)
	}
}

@(private)
visibility_camera :: proc(p: ^Pass, view: u32, lists: Visibility_Lists, modes: ^Visibility_Modes, output: Visibility_Output) {
	r, cmd, t := p.r, p.cmd, p.t
	w := &r.visibility_shading
	count := modes.count
	binned := count != 0
	moved := view == 0 && lists.moved != 0
	if binned {
		rhi.cmd_bind_buffer(cmd, SLOT_PASS0, or_dummy(r, lists.visible))
		rhi.cmd_bind_texture(cmd, SLOT_PASS1, t.visibility)
		visibility_bins(p, modes, view, moved)
	}
	lighting := output == .Color || output == .Color_Normal
	rhi.cmd_timestamp(cmd, "visibility lighting" if lighting else "visibility normals")
	rhi.cmd_bind_texture(cmd, SLOT_PASS2, t.direct_marks if lighting && t.direct_marks != 0 else r.dummy_marks)
	rhi.cmd_bind_texture(cmd, SLOT_PASS5, t.display if lighting else r.dummy_output)
	rhi.cmd_bind_texture(cmd, SLOT_PASS6, t.opaque_depth)
	rhi.cmd_bind_texture(cmd, SLOT_PASS7, texture_or_dummy(r, t.direct_points) if lighting && p.direct_points else r.dummy_texture)
	rhi.cmd_bind_texture(cmd, SLOT_PASS8, t.shadow_atlas.depth if p.maps else r.dummy_texture)
	rhi.cmd_bind_texture(cmd, SLOT_TLAS_REFS, t.subsurface[0] if lighting && .Subsurface in p.surface_needs else r.dummy_scatter)
	rhi.cmd_bind_texture(cmd, SLOT_LIGHT_LISTS, light_grid_lists(r))
	rhi.cmd_bind_texture(cmd, SLOT_DIRECT_BLOCKERS, texture_or_dummy(r, p.gi) if lighting else r.dummy_texture)
	rhi.cmd_bind_texture(cmd, SLOT_GLASS_DEPTH, t.contact_back if lighting && p.gathered && .Contact_Layers in p.surface_needs else r.dummy_texture)
	rhi.cmd_bind_texture(cmd, SLOT_BLAS_TRIANGLES, t.direct if lighting && t.direct != 0 else r.dummy_direct)
	run :: proc(p: ^Pass, pipeline: rhi.Pipeline, id, count, view: u32, output: Visibility_Output, table: u32 = 0) {
		rhi.cmd_bind_pipeline(p.cmd, pipeline)
		visibility_parameters(p, id, count, view, output)
		if count == 0 {
			rhi.cmd_dispatch(p.cmd, groups(p.t.width, 8), groups(p.t.height, 8))
		} else {
			rhi.cmd_dispatch_indirect(p.cmd, p.r.visibility_shading.args, u64(table * count + id) * 3 * size_of(u32))
		}
	}
	rhi.cmd_bind_buffer(cmd, SLOT_PASS0, or_dummy(r, lists.visible))
	rhi.cmd_bind_texture(cmd, SLOT_PASS1, t.visibility)
	rhi.cmd_bind_texture(cmd, SLOT_BLAS_NODES, t.normal if p.export_normal else r.dummy_uint)
	rhi.cmd_bind_texture(cmd, SLOT_MOTION, t.motion if lighting && p.motion else r.dummy_motion)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS3, w.list if binned else r.dummy_buffer)
	rhi.cmd_bind_buffer(cmd, SLOT_PASS4, or_dummy(r, lists.moved))
	rhi.cmd_bind_texture(cmd, SLOT_PASS9, t.decals if p.decals && view == 0 else r.dummy_decals)
	textures_feedback_bind(r, cmd)
	rows :: proc(p: ^Pass, modes: ^Visibility_Modes, id, view: u32, output: Visibility_Output) {
		flags := visibility_flags(p, modes, id, view)
		pipe := pipeline_of(p.r, .Vis_Shade, flags, flags - {VIS_SHADE_COMP_DECALS})^
		run(p, pipe, id, modes.count, view, output)
	}
	if !binned {rows(p, modes, 0, view, output); return}
	// Each dispatch owns disjoint pixels and updates feedback with atomics.
	rhi.cmd_independent_dispatches(cmd, true)
	defer rhi.cmd_independent_dispatches(cmd, false)
	rows(p, modes, 0, view, output)
	for id in modes.programs ..< count {
		if modes.layers[id] != {} {rows(p, modes, id, view, output)}
	}
	if modes.ready == {} {return}
	for program in renderer_programs(r) {
		pid := program.id
		if program.domain != .Surface || pid >= modes.programs ||
		   !program_bit_has(&modes.ready, pid) {continue}
		flags := visibility_flags(p, modes, pid, view)
		pipe := visibility_specialized(r, pid, flags)
		if moved && VIS_SHADE_COMP_SIMPLE in flags && pipe != w.stages.pipelines[pid] {
			full := visibility_specialized(r, pid, flags - {VIS_SHADE_COMP_SIMPLE})
			run(p, pipe, pid, count, view, output, 1)
			run(p, full, pid, count, view, output, 2)
		} else {
			run(p, pipe, pid, count, view, output)
		}
	}
}
