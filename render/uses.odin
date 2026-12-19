package mirai_render

import "mirai:rhi"

// Dev builds and tests check what each stage of the renderer reaches against
// what it declares (stage_contract), as pass_resource does for the nodes of
// extensions: the command list logs every texture its dispatches, draws,
// render passes and copies reach (rhi.Access_Log), and after the stage each
// one that stands for a resource of the view must be among its uses, written
// only if it declares it writes it. A target of the view another stage keeps
// for itself (the points of the direct light, the copy of the scene glass
// reads) is an error there too. The nodes of extensions bind through
// pass_resource alone, so their records are not logged. Shipped builds skip it.
USES_CHECKED :: ODIN_OPTIMIZATION_MODE == .Minimal || ODIN_OPTIMIZATION_MODE == .None

// What a texture of a view is to the check: a resource (and whether the
// copy of the frame before), the stage that keeps it to itself, or neither.
@(private)
Target_Use :: struct {
	texture:  rhi.Texture,
	resource: Render_Resource,
	previous: bool,
	owner:    Render_Stage, // Custom: none
}

@(private)
TARGET_USE_CAPACITY :: 96

// The textures of the view of a pass, by what they are to the check.
@(private)
targets_uses :: proc(p: ^Pass, uses: ^[TARGET_USE_CAPACITY]Target_Use) -> int {
	t, r := p.t, p.r
	n := 0
	add :: proc(uses: ^[TARGET_USE_CAPACITY]Target_Use, n: ^int, texture: rhi.Texture, resource: Render_Resource, owner := Render_Stage.Custom, previous := false) {
		if texture == 0 || n^ == TARGET_USE_CAPACITY {return}
		uses[n^] = {texture, resource, previous, owner}
		n^ += 1
	}
	add(uses, &n, t.depth, .Depth)
	add(uses, &n, t.albedo, .Albedo)
	add(uses, &n, t.normal, .Normal)
	add(uses, &n, t.emission, .Emission)
	add(uses, &n, t.motion, .Motion)
	add(uses, &n, t.linear_depth, .Opaque_Depth)
	add(uses, &n, t.surface, .Reflectance)
	add(uses, &n, t.layers, .Reflectance)
	add(uses, &n, t.instance, .Instance)
	add(uses, &n, t.rest, .Motion)
	add(uses, &n, t.views, .Depth)
	add(uses, &n, t.nested_depth, .Depth)
	add(uses, &n, t.hiz[p.current], .Hiz)
	add(uses, &n, t.hiz[p.previous], .Hiz, previous = true)
	add(uses, &n, t.highlight, .Highlight)
	add(uses, &n, t.highlight_depth, .Highlight)
	add(uses, &n, t.shadow_atlas.depth, .Shadow_Atlas)
	add(uses, &n, t.direct, .Direct)
	add(uses, &n, t.direct_points, .Direct)
	add(uses, &n, t.subsurface[0], .Direct)
	add(uses, &n, t.subsurface[1], .Direct)
	add(uses, &n, t.direct_marks, .Change)
	add(uses, &n, t.contact, .Gi)
	add(uses, &n, t.contact_back, .Gi)
	add(uses, &n, t.gi_given, .Gi)
	add(uses, &n, t.display, .Display)
	add(uses, &n, t.reactive, .Reactive)
	add(uses, &n, t.taa[p.current], .Taa)
	add(uses, &n, t.taa[p.previous], .Taa, previous = true)
	add(uses, &n, t.ldr, .Ldr)
	add(uses, &n, t.generated, .Generated)
	if r.ddgi.valid {
		add(uses, &n, r.ddgi.irradiance, .Probes)
		add(uses, &n, r.ddgi.distance, .Probes)
	}
	for layer, k in t.glass {
		add(uses, &n, layer.depth, .Water_Depth if k == 0 else .Glass)
		for texture in ([]rhi.Texture{layer.albedo, layer.normal, layer.emission, layer.ids, layer.surface, layer.layers}) {add(uses, &n, texture, .Glass)}
	}
	add(uses, &n, t.glass_zbuffer, .Glass)
	if p.view != nil {
		for &entry in p.view.extension_textures {
			if entry.resource == .None {continue}
			add(uses, &n, entry.textures[p.current if entry.history else 0], entry.resource)
			if entry.history {add(uses, &n, entry.textures[p.previous], entry.resource, previous = true)}
		}
	}
	// What one stage keeps to itself.
	for texture in ([]rhi.Texture{t.visibility, t.program_depth, t.decal_color, t.decal_normal, t.decal_surface, t.decal_emission}) {add(uses, &n, texture, .None, .Geometry)}
	for texture in ([]rhi.Texture{t.direct_blockers, t.direct_samples, t.direct_sun, t.direct_depth, t.direct_sun_points, t.direct_spread, t.light_lists}) {add(uses, &n, texture, .None, .Direct)}
	for texture in ([]rhi.Texture{t.contact_rays, t.contact_points[0], t.contact_points[1], t.contact_points[2], t.contact_points[3]}) {add(uses, &n, texture, .None, .Indirect)}
	for texture in ([]rhi.Texture{t.scene_copy, t.glass_points, t.distortion, t.reactive_discard}) {add(uses, &n, texture, .None, .Transparency)}
	for texture in ([]rhi.Texture{t.taa_frames[0], t.taa_frames[1]}) {add(uses, &n, texture, .None, .Resolve)}
	for texture in ([]rhi.Texture{t.post_hdr[0], t.post_hdr[1], t.post_ldr[0], t.post_ldr[1], t.highlight_filtered, t.ui_blur[0], t.ui_blur[1]}) {add(uses, &n, texture, .None, .Output)}
	return n
}

// Starts the log of what a stage of the view reaches.
@(private)
uses_check_begin :: proc(p: ^Pass) {
	when USES_CHECKED {
		p.r.use_log.count, p.r.use_log.overflow = 0, false
		rhi.cmd_access_log(p.cmd, &p.r.use_log)
	}
}

// Whether a stage of the view reached only what it declares; the error of
// the renderer names the first resource it did not.
@(private)
uses_check_end :: proc(p: ^Pass, pass: ^Plan_Pass) -> bool {
	when !USES_CHECKED {return true}
	rhi.cmd_access_log(p.cmd, nil)
	log := &p.r.use_log
	targets: [TARGET_USE_CAPACITY]Target_Use = ---
	count := targets_uses(p, &targets)
	for entry in log.entries[:log.count] {
		if entry.texture == 0 {continue}
		for target in targets[:count] {
			if target.texture != entry.texture {continue}
			if target.resource == .None {
				// Nested views draw their geometry into the targets of Geometry.
				if target.owner == pass.stage || (target.owner == .Geometry && pass.stage == .Nested) {break}
				set_error(p.r, "stage %v reaches a target of the %v stage", pass.stage, target.owner)
				return false
			}
			declared := false
			for use in pass.uses[:pass.use_count] {
				if use.resource == target.resource && use.previous == target.previous && (use.access == .Write || !entry.write) {declared = true; break}
			}
			if !declared {
				set_error(p.r, "stage %v %s %v%s, which it does not declare", pass.stage, "writes" if entry.write else "reads", target.resource, " of the frame before" if target.previous else "")
				return false
			}
			break
		}
	}
	return true
}
