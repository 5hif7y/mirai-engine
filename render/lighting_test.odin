package mirai_render

import "core:testing"
import "mirai:rhi"

@(test)
glass_points_and_probe_hits_read_light_lists_and_keep_shadow_rays :: proc(t: ^testing.T) {
	for id in ([]Shader_Id{.Glass_Points_Comp, .Glass_Points_Hw_Comp, .Ddgi_Light_Comp, .Ddgi_Light_Hw_Comp}) {
		code := &SHADERS[id]
		reads: bit_set[0 ..< rhi.MAX_BINDING_SLOTS; u64]
		for b in code.bindings {
			if b.kind != .Texture_Table {reads += {int(b.slot)}}
		}
		testing.expectf(t, SLOT_LIGHT_LISTS in reads, "%s reads the shadowless list", code.name)
		testing.expect(t, SLOT_LIGHT_TREE in reads && SLOT_LIGHTS in reads)
		testing.expect(t, SLOT_TLAS in reads || SLOT_TLAS_NODES in reads)
		testing.expect(t, SLOT_PROBES in reads)
		if id == .Glass_Points_Comp || id == .Glass_Points_Hw_Comp {
			testing.expectf(t, SLOT_LAYERS in reads && SLOT_PASS5 not_in reads,
				"%s reads the layers without the per-pixel sun atlas", code.name)
		}
		testing.expect(t, rhi.pipeline_bindings(code) <= rhi.MAX_PIPELINE_BINDINGS)
	}
}

@(test)
lighting_visibility_reads_the_scene_and_writes_requested_attributes :: proc(t: ^testing.T) {
	testing.expect(t, rhi.pipeline_bindings(&SHADERS[.Vis_Bin_Comp]) <= rhi.MAX_PIPELINE_BINDINGS)
	{
		id := Shader_Id.Vis_Shade_Comp
		code := &SHADERS[id]
		testing.expect(t, len(code.constants) <= rhi.MAX_SHADER_CONSTANTS)
		writes, reads: bit_set[0 ..< rhi.MAX_BINDING_SLOTS; u64]
		for b in code.bindings {
			#partial switch b.kind {
			case .Storage_Texture: writes += {int(b.slot)}
			case .Sampled_Texture: reads += {int(b.slot)}
			case .Accel: testing.expectf(t, false, "%s traces no rays", code.name)
			}
		}
		testing.expect(t, rhi.pipeline_bindings(code) <= rhi.MAX_PIPELINE_BINDINGS)
		// Vertex hooks add the moved stream.
		testing.expect(t, rhi.pipeline_bindings(code) + 1 <= rhi.MAX_PIPELINE_BINDINGS)
		testing.expectf(t, SLOT_PASS2 in writes && SLOT_TLAS_REFS in writes, "%s writes marks and scatter", code.name)
		testing.expect(t, SLOT_PASS5 in writes)
		testing.expect(t, SLOT_PASS9 in reads && SLOT_MOTION in writes && SLOT_BLAS_NODES in writes)
		testing.expectf(t, SLOT_DIRECT_BLOCKERS in reads && SLOT_GLASS_DEPTH in reads, "%s reads both contact pairs", code.name)
		testing.expectf(t, SLOT_PASS7 in reads && SLOT_PASS8 in reads, "%s reads light points and the sun atlas", code.name)
	}
}

@(test)
visibility_rows_split_only_mixed_classes_without_programs :: proc(t: ^testing.T) {
	r := new(Renderer)
	defer free(r)
	r.allocator = context.allocator
	scene_init(r)
	defer scene_destroy(r)
	vertices, indices := edit_grid(2, 1)
	defer delete(vertices)
	defer delete(indices)
	mesh, ok := edit_add(r, vertices[:], indices[:], {1, 1})
	if !testing.expect(t, ok) {return}
	plain, unlit, coat := DEFAULT_MATERIAL, DEFAULT_MATERIAL, DEFAULT_MATERIAL
	stylized, leaf := DEFAULT_MATERIAL, DEFAULT_MATERIAL
	unlit.unlit, coat.coat.weight, stylized.stylized.enabled = true, 1, true
	leaf.diffuse_transmission.weight = 1
	if !testing.expect(t, materials_set(r, {plain, unlit, coat, stylized, leaf}), r.error) {return}
	Case :: struct {
		a, b: Material_Handle,
		count: u32,
		base: rhi.Shader_Constants,
		simple, full: bool,
	}
	mask := rhi.Shader_Constants{VIS_SHADE_COMP_UNLAYERED, VIS_SHADE_COMP_SIMPLE}
	for c in ([]Case{
		{1, 2, 0, {VIS_SHADE_COMP_UNLAYERED}, false, false},
		{3, 4, 0, {VIS_SHADE_COMP_SIMPLE}, false, false},
		{5, 5, 0, {}, false, false},
		{1, 3, 2, {VIS_SHADE_COMP_UNLAYERED}, true, false},
		{2, 5, 3, {VIS_SHADE_COMP_UNLAYERED}, false, true},
		{4, 5, 3, {VIS_SHADE_COMP_UNLAYERED}, true, true},
	}) {
		instances := []Instance_Desc{
			{object_id = 1, mesh = mesh, transform = 1, material = c.a},
			{object_id = 2, mesh = mesh, transform = 1, material = c.b},
		}
		if !testing.expect(t, scene_given(r, instances, nil, {}, {}), r.error) {return}
		scene_active_programs_update(&r.scene)
		p := Pass{r = r, surface_needs = surface_needs(&r.scene, nil)}
		modes := visibility_modes(&p)
		testing.expectf(t, modes.count == c.count, "rows %v, %v used %d bins", c.a, c.b, modes.count)
		testing.expect_value(t, visibility_flags(&p, &modes, 0, 0) & mask, c.base)
		if modes.count == 0 {continue}
		testing.expect_value(t, modes.layers[1] != {}, c.simple)
		testing.expect_value(t, modes.layers[2] != {}, c.full)
		if c.simple {
			flags := visibility_flags(&p, &modes, 1, 0)
			testing.expect(t, flags & mask == {VIS_SHADE_COMP_SIMPLE})
		}
		if c.full {testing.expect(t, visibility_flags(&p, &modes, 2, 0) & mask == {})}
	}

	// Coat and fuzz on the same override need only the full row dispatch.
	fuzzy := coat
	fuzzy.fuzz.weight = 1
	instances := []Instance_Desc{
		{object_id = 1, mesh = mesh, transform = 1, material = 1},
		{object_id = 2, mesh = mesh, transform = 1, material = 1},
	}
	instance_material_values_hold(r, &instances[1].material_values, 1, plain, fuzzy)
	if !testing.expect(t, scene_given(r, instances, nil, {}, {}), r.error) {return}
	r.points.programs = POINTS_PROGRAM_CAPACITY
	p := Pass{r = r, nested_count = 1, surface_needs = surface_needs(&r.scene, nil)}
	modes := visibility_modes(&p)
	testing.expect_value(t, modes.count, u32(POINTS_PROGRAM_CAPACITY + 2))
	testing.expect(t, modes.layers[POINTS_PROGRAM_CAPACITY] == {})
	testing.expect(t, modes.layers[POINTS_PROGRAM_CAPACITY + 1] == {.Coat, .Fuzz})
	testing.expect(t, visibility_flags(&p, &modes, POINTS_PROGRAM_CAPACITY + 1, 1) & mask == {})
}

// Shadowless lamps stay in the grid. GI, glass and extension nodes need
// ray structures independently of the transient direct sampling targets.
@(test)
lighting_allocates_only_for_active_consumers :: proc(t: ^testing.T) {
	r := new(Renderer)
	defer free(r)
	if !testing.expect(t, pipelines_init(r), r.error) {return}
	_, plan := view_plan(r, 0, true)
	targets := Targets{full_width = 800, full_height = 600}
	p := Pass{r = r, t = &targets, plan = plan, draw = true}
	defer delete(r.scene.light_tree)
	defer delete(r.scene.translucent)
	leaf := Gpu_Light_Node{flags = GPU_LIGHT_NODE_LEAF | 1 << GPU_LIGHT_NODE_COUNT_SHIFT}
	append(&r.scene.light_tree, LIGHT_NODE_NONE, leaf)
	append(&r.scene.translucent, Translucent{additive = true, forward = true})
	r.scene.sun.enabled = true
	r.settings.contact_occlusion = true
	check :: proc(t: ^testing.T, p: ^Pass, points, rays: bool, loc := #caller_location) {
		key := transient_key(p)
		for target in ([]Transient_Target{.Direct_Samples, .Direct_Sun, .Direct_Points, .Direct_Blockers}) {
			active := points && (target != .Direct_Blockers || !p.r.hardware_rt)
			testing.expectf(t, (key.lives[target].first >= 0) == active, "%v backed", target, loc = loc)
		}
		testing.expect_value(t, frame_rays_needed(p.r, {camera = p.camera}), rays, loc = loc)
	}
	check(t, &p, false, false)
	r.settings.sun_shadows = true
	// Sun filtering stays in visibility shading for every perspective quality.
	for samples in ([3]u32{1, 7, 15}) {
		r.settings.direct_samples = samples
		check(t, &p, false, false)
	}
	p.camera.projection = .Orthographic
	check(t, &p, true, true)
	p.camera.projection = .Perspective
	r.settings.detail_rays = true
	check(t, &p, false, false)
	// The frame builds one ray scene even when this camera misses the leaves.
	defer delete(r.scene.writers)
	append(&r.scene.writers, Surface_Writer{needs = {.Layers, .Transmission}})
	check(t, &p, false, true)
	p.surface_needs = {.Layers, .Transmission}
	check(t, &p, true, true)
	r.hardware_rt = true
	check(t, &p, true, true)
	p.surface_needs = {}
	r.frame_layout.nested = true
	r.node_uses = {.Nested_Views}
	check(t, &p, true, true)
	r.node_uses = {}
	r.hardware_rt = false
	r.settings.detail_rays = false
	r.scene.sun.shadowless = true
	check(t, &p, false, false)
	r.scene.light_tree[0] = leaf
	check(t, &p, true, true)
	r.scene.light_tree[0] = LIGHT_NODE_NONE
	r.frame_layout.light_hooks = true
	check(t, &p, true, true)
	r.frame_layout.light_hooks = false
	r.node_uses = {.Ray_Scene}
	check(t, &p, false, true)
	r.node_uses = {}
	r.settings.gi_enabled, p.use_gi = true, true
	check(t, &p, false, true)
	testing.expect(t, transient_key(&p).lives[.Contact].first >= 0)
	r.settings.gi_enabled, p.use_gi = false, false
	r.scene.translucent[0].glass = true
	check(t, &p, false, true)
	r.scene.translucent[0].glass = false
	check(t, &p, false, false)
}

@(test)
visibility_bins_keep_only_their_own_layers_and_direct_samples :: proc(t: ^testing.T) {
	r := new(Renderer)
	defer free(r)
	r.allocator = context.allocator
	r.programs = {loaded = true, programs = {
		{id = 1, domain = .Surface},
		{id = 2, domain = .Surface, standard = true},
		{id = 3, domain = .Surface, layers = {.Diffuse_Transmission}},
		{id = 4, domain = .Surface, standard = true},
	}}
	scene_init(r)
	defer scene_destroy(r)
	r.points.programs = 5
	for id in 1 ..< 5 {r.visibility_shading.stages.pipelines[id] = 1}
	vertices, indices := edit_grid(2, 1)
	defer delete(vertices)
	defer delete(indices)
	mesh, ok := edit_add(r, vertices[:], indices[:], {0, 1})
	if !testing.expect(t, ok) {return}
	plain, coat, leaf, extra := DEFAULT_MATERIAL, DEFAULT_MATERIAL, DEFAULT_MATERIAL, DEFAULT_MATERIAL
	plain.program_id, coat.program_id, leaf.program_id, extra.program_id = 1, 2, 3, 4
	coat.coat.weight = 1
	unused := plain
	unused.fuzz.weight = 1
	if !testing.expect(t, materials_set(r, {plain, coat, leaf, extra, unused}), r.error) {return}
	fuzzy := extra
	fuzzy.fuzz.weight = 1
	instances := []Instance_Desc{
		{object_id = 1, mesh = mesh, transform = 1},
		{object_id = 2, mesh = mesh, transform = 1, material = 3},
		{object_id = 3, mesh = mesh, transform = 1, material = 4},
	}
	instance_material_values_hold(r, &instances[2].material_values, 4, extra, fuzzy)
	if !testing.expect(t, scene_given(r, instances, nil, {enabled = true}, {}), r.error) {return}
	_, err := batch_set(r, 0, 0, {mesh = mesh, material = 2, tint = 1},
	                    {batch_instance({}, 1, {1, 1, 1})})
	if !testing.expect_value(t, err, "") {return}
	batches_build(r)
	scene_active_programs_update(&r.scene)
	r.settings.sun_shadows, r.settings.detail_rays = true, true
	targets := Targets{direct_points = 1}
	p := Pass{r = r, t = &targets, maps = true, direct_points = true, surface_needs = surface_needs(&r.scene, nil)}
	modes := visibility_modes(&p)
	testing.expect_value(t, modes.count, r.points.programs)
	testing.expect(t, modes.layers[4] == {.Fuzz})
	Case :: struct {id: u32, unlayered, simple: bool}
	for c in ([]Case{{0, true, false}, {1, true, true}, {2, false, true},
	                {3, false, true}, {4, false, false}}) {
		flags := visibility_flags(&p, &modes, c.id, 0)
		testing.expectf(t, (VIS_SHADE_COMP_UNLAYERED in flags) == c.unlayered &&
		                   (VIS_SHADE_COMP_SIMPLE in flags) == c.simple &&
		                   VIS_SHADE_COMP_DIRECTIONAL in flags,
		                "program %d has flags %v", c.id, flags)
	}
	testing.expect(t, VIS_SHADE_COMP_DIRECTIONAL not_in visibility_flags(&p, &modes, 1, 1))
	p.frame.shadowless_lights = 1
	modes = visibility_modes(&p)
	testing.expect(t, VIS_SHADE_COMP_LISTED in visibility_flags(&p, &modes, 1, 0))
	testing.expect(t, VIS_SHADE_COMP_LISTED in visibility_flags(&p, &modes, 3, 0))
	testing.expect(t, VIS_SHADE_COMP_LISTED not_in visibility_flags(&p, &modes, 3, 1))
	p.camera.projection = .Orthographic
	testing.expect(t, visibility_modes(&p).unsampled == {})
	p.camera.projection = .Perspective
	r.frame_layout.light_hooks = true
	modes = visibility_modes(&p)
	testing.expect(t, modes.unsampled == {})
	testing.expect(t, VIS_SHADE_COMP_UNSHADOWED not_in visibility_flags(&p, &modes, 3, 0))
	r.frame_layout.light_hooks, p.maps = false, false
	testing.expect(t, visibility_modes(&p).unsampled == {})

	// A fading coat and an uncompiled leaf each reach the row shader.
	r.programs.programs[1].detail = 1
	modes = visibility_modes(&p)
	simple, full := r.points.programs, r.points.programs + 1
	mask := rhi.Shader_Constants{VIS_SHADE_COMP_UNLAYERED, VIS_SHADE_COMP_SIMPLE}
	testing.expect_value(t, modes.count, simple + 1)
	testing.expect(t, modes.layers[simple] == {.Coat} && program_bit_has(&modes.ready, 2))
	testing.expect(t, visibility_flags(&p, &modes, 0, 0) & mask == {VIS_SHADE_COMP_UNLAYERED})
	testing.expect(t, visibility_flags(&p, &modes, simple, 0) & mask == {VIS_SHADE_COMP_SIMPLE})
	r.visibility_shading.stages.pipelines[3] = 0
	modes = visibility_modes(&p)
	testing.expect_value(t, modes.count, full + 1)
	testing.expect(t, !program_bit_has(&modes.ready, 3))
	testing.expect(t, modes.layers[full] == {.Diffuse_Transmission})
	testing.expect(t, visibility_flags(&p, &modes, full, 0) & mask == {})
	testing.expect(t, visibility_flags(&p, &modes, 0, 0) & mask == {VIS_SHADE_COMP_UNLAYERED})
	// An override adds fuzz to a plain row while its program is pending.
	r.visibility_shading.stages.pipelines[4] = 0
	modes = visibility_modes(&p)
	testing.expect(t, modes.layers[full] == {.Diffuse_Transmission, .Fuzz})
	p.motion = true
	testing.expect_value(t, visibility_moved_capacity(&p), u32(MOVED_POSITION_WORDS / 6))
	r.scene.visible_moved, p.nested_count = 1, 1
	testing.expect(t, VIS_SHADE_COMP_SIMPLE not_in visibility_flags(&p, &modes, 1, 0))
	r.scene.visible_moved = 0
}

@(test)
visibility_light_shapes_are_independent_of_list_overflow :: proc(t: ^testing.T) {
	r := new(Renderer)
	defer free(r)
	defer delete(r.scene.lights)
	p := Pass{r = r}
	p.frame.shadowless_lights = 1
	r.scene.sun.enabled = true
	Case :: struct {count: int, cone, half_length: f32, projected, compact, shaped: bool}
	for c in ([]Case{
		{2, 0.7, 0, false, true, false},
		{78, GPU_LIGHT_POINT, 0, false, false, false},
		{78, 0.7, 0, false, false, false},
		{2, 0.7, 0, true, false, true},
		{78, GPU_LIGHT_POINT, 1, false, false, true},
		{78, GPU_LIGHT_RECT, 1, false, false, true},
	}) {
		resize(&r.scene.lights, c.count)
		for &l in r.scene.lights {
			l = {position_range = {0, 0, 0, 2}, direction_cone = {0, 0, 0, GPU_LIGHT_POINT}}
		}
		last := &r.scene.lights[c.count - 1]
		last.direction_cone.w, last.size.y = c.cone, c.half_length
		if c.projected {last.size.w = transmute(f32)GPU_LIGHT_TEXTURE}
		r.scene.light_grid = light_grid_place(r.scene.lights[:], shadows = false)
		p.frame.light_nodes = 2 * u32(c.count)
		testing.expect_value(t, r.scene.light_grid.shaped, c.shaped)
		for maps in ([2]bool{false, true}) {
			r.settings.sun_shadows, p.maps, p.direct_points = maps, maps, maps
			modes := visibility_modes(&p)
			flags := visibility_flags(&p, &modes, 0, 0)
			testing.expect(t, VIS_SHADE_COMP_LISTED in flags)
			testing.expect_value(t, VIS_SHADE_COMP_DIRECTIONAL in flags, c.compact)
			fast := !maps if c.compact else !c.shaped
			testing.expect_value(t, VIS_SHADE_COMP_UNSHADOWED in flags, fast)
			if maps {
				nested := visibility_flags(&p, &modes, 0, 1)
				testing.expect_value(t, VIS_SHADE_COMP_UNSHADOWED in nested, !c.shaped)
			}
		}
	}
}

// Both reference stages trace even when the regular stages of the frame
// need no rays. A disabled view must not keep the ray structures live.
@(test)
reference_passes_request_rays_in_active_views :: proc(t: ^testing.T) {
	r := new(Renderer)
	defer free(r)
	if !testing.expect(t, pipelines_init(r), r.error) {return}
	gi: Reference_Gi
	for which in ([3]Reference_Set{{.Lights}, {.Gi}, {.Lights, .Gi}}) {
		handle := reference_pipeline(r, which, &gi)
		if !testing.expect(t, handle != 0) {continue}
		testing.expect(t, renderer_main_pipeline(r, handle) && frame_rays_needed(r, {}))
		testing.expect(t, renderer_main_pipeline(r, 0) && !frame_rays_needed(r, {}))
		views := [2]Frame_View{{}, {texture = 1, pipeline = handle}}
		testing.expect(t, frame_rays_needed(r, {views = views[:]}))
		views[1].disabled = true
		testing.expect(t, !frame_rays_needed(r, {views = views[:]}))
	}
}

@(test)
simulation_declares_normals_only_for_compiled_readers :: proc(t: ^testing.T) {
	r := new(Renderer)
	defer free(r)
	r.shader_assets.extensions = {
		{name = "emit.comp", bindings = {{slot = SLOT_PASS7, kind = .Sampled_Texture}}},
		{name = "emit_hw.comp", bindings = {{slot = SLOT_PASS8, kind = .Sampled_Texture}}},
		{name = "rough.comp", bindings = {{slot = SLOT_PASS8, kind = .Sampled_Texture}}},
	}
	testing.expect(t, !stage_compute_reads_normal(r, "emit", 8))
	r.hardware_rt = true
	testing.expect(t, stage_compute_reads_normal(r, "emit", 8))
	testing.expect(t, stage_compute_reads_normal(r, "rough", 8))
	testing.expect(t, !stage_compute_reads_normal(r, "emit", 10))
}
