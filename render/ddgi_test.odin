package mirai_render

import "core:testing"
import "mirai:asset"
import "mirai:render/abi"

@(test)
renderer_gi_settling_reports_active_warm_or_urgent_probe_work :: proc(t: ^testing.T) {
	Case :: struct {
		name:     string,
		gi:       bool,
		valid:    bool,
		clear:    bool,
		warm:     bool,
		spread:   u32,
		moved:    bool,
		budget:   u32,
		traced:   u32,
		expected: bool,
	}
	cases := [?]Case{
		{name = "gi off", gi = false, warm = true, expected = false},
		{name = "uninitialized volume", gi = true, valid = false, expected = true},
		{name = "needs clear", gi = true, valid = true, clear = true, expected = true},
		{name = "world restarted", gi = true, valid = true, warm = true, expected = true},
		{name = "warm spread remaining", gi = true, valid = true, spread = 4, budget = 512, expected = true},
		{name = "cascades scrolled", gi = true, valid = true, moved = true, budget = 512, expected = true},
		{name = "urgent probes filling budget", gi = true, valid = true, budget = 512, traced = 256, expected = true},
		{name = "settled below half budget", gi = true, valid = true, budget = 512, traced = 64, expected = false},
		{name = "settled zero traced", gi = true, valid = true, budget = 512, traced = 0, expected = false},
	}
	testing.expect_value(t, renderer_gi_settling(nil), false)
	for c in cases {
		r := new(Renderer)
		defer free(r)
		r.settings.gi_enabled = c.gi
		r.ddgi.valid = c.valid
		r.ddgi.needs_clear = c.clear
		r.gi_warm = c.warm
		r.gi_warm_spread = c.spread
		r.ddgi.moved = c.moved
		r.ddgi.budget = c.budget
		r.stats.probes_traced = c.traced
		testing.expectf(t, renderer_gi_settling(r) == c.expected, "%s: got %v, want %v", c.name, renderer_gi_settling(r), c.expected)
	}
}

@(test)
points_scope_tracks_only_active_opaque_and_gi_programs :: proc(t: ^testing.T) {
	r := new(Renderer)
	defer free(r)
	r.points.capacity = 64
	r.programs.loaded = true
	programs := [3]Program{
		{id = 1, domain = .Surface, gi = false},
		{id = 2, domain = .Surface, gi = true},
		{id = 3, domain = .Surface, gi = true},
	}
	r.programs.programs = programs[:]

	// Rows: 0=default, 1=non-GI opaque, 2=GI opaque, 3=GI blended, 4=GI uninstantiated.
	s := &r.scene
	s.materials = make([dynamic]Gpu_Material_Row, 0, 5, context.temp_allocator)
	append(&s.materials,
		Gpu_Material_Row{},
		Gpu_Material_Row{shared = {program_id = 1}},
		Gpu_Material_Row{shared = {program_id = 2}, volume = {flags = abi.MATERIAL_PROGRAM_GI}},
		Gpu_Material_Row{shared = {program_id = 3, alpha_mode = u32(asset.Alpha_Mode.Blend)}, volume = {flags = abi.MATERIAL_PROGRAM_GI}},
		Gpu_Material_Row{shared = {program_id = 3}, volume = {flags = abi.MATERIAL_PROGRAM_GI}},
	)
	s.meshes = make([dynamic]Mesh_Record, 0, 1, context.temp_allocator)
	append(&s.meshes, Mesh_Record{slot_word = 0, slot_count = 1})
	s.indices = make([dynamic]u32, 0, 1, context.temp_allocator)
	append(&s.indices, 0)

	s.instances = make([dynamic]Gpu_Instance, 0, 4, context.temp_allocator)
	// No active opaque programmed instances (only default, hidden, and blended).
	append(&s.instances,
		Gpu_Instance{meta = {0, 0, 0, 0}, material_values = GPU_NONE},
		Gpu_Instance{meta = {0, 2, 0, INSTANCE_FLAG_HIDDEN}, material_values = GPU_NONE},
		Gpu_Instance{meta = {0, 3, 0, INSTANCE_FLAG_BLENDED}, material_values = GPU_NONE},
	)
	s.programmed_rows = 4
	s.active_programs_dirty = true
	scene_active_programs_update(s)
	testing.expect_value(t, s.active_opaque_count, u32(0))
	testing.expect_value(t, s.active_gi_count, u32(0))
	testing.expect_value(t, points_needed(r, .All), false)
	testing.expect_value(t, points_needed(r, .Gi), false)

	// Adding an active opaque non-GI program enables .All but keeps .Gi at 0.
	append(&s.instances, Gpu_Instance{meta = {0, 1, 0, 0}, material_values = GPU_NONE})
	s.active_programs_dirty = true
	scene_active_programs_update(s)
	testing.expect_value(t, s.active_opaque_count, u32(1))
	testing.expect_value(t, s.active_gi_count, u32(0))
	testing.expect_value(t, points_needed(r, .All), true)
	testing.expect_value(t, points_needed(r, .Gi), false)

	// Unhiding the GI opaque instance enables .Gi with count 1 (ignoring uninstantiated/blended program 3).
	s.instances[1].meta.w = 0
	s.active_programs_dirty = true
	scene_active_programs_update(s)
	testing.expect_value(t, s.active_opaque_count, u32(2))
	testing.expect_value(t, s.active_gi_count, u32(1))
	testing.expect(t, program_bit_has(&s.active_gi_programs, 2))
	testing.expect(t, !program_bit_has(&s.active_gi_programs, 1))
	testing.expect(t, !program_bit_has(&s.active_gi_programs, 3))
	testing.expect_value(t, points_needed(r, .Gi), true)

	// Mask scoped to instance 3 (non-GI program 1) matches only program 1.
	mask := instance_opaque_program_mask(s, 3)
	testing.expect_value(t, program_mask_count(&mask), u32(1))
	testing.expect(t, program_bit_has(&mask, 1))
	testing.expect_value(t, points_needed(r, .Mask, &mask), true)
	empty_mask := instance_opaque_program_mask(s, 0)
	testing.expect_value(t, points_needed(r, .Mask, &empty_mask), false)
}
