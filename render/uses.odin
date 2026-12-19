package mirai_render

import "mirai:rhi"

// Core stages log their RHI accesses. Extension nodes use pass_resource instead.
USES_CHECKED :: ODIN_OPTIMIZATION_MODE == .Minimal || ODIN_OPTIMIZATION_MODE == .None

@(private)
uses_check_begin :: proc(p: ^Pass) {
	when USES_CHECKED {
		p.r.use_log.count, p.r.use_log.overflow = 0, false
		rhi.cmd_access_log(p.cmd, &p.r.use_log)
	}
}

@(private)
Use_Check :: struct {
	r:    ^Renderer,
	pass: ^Plan_Pass,
	ok:   bool,
}

// Visit the bindings directly. A full set of extension histories and glass layers
// must never truncate the set of targets checked.
@(private)
uses_check_end :: proc(p: ^Pass, pass: ^Plan_Pass) -> bool {
	when !USES_CHECKED {return true}
	rhi.cmd_access_log(p.cmd, nil)
	t, r := p.t, p.r
	if r.use_log.overflow {
		set_error(r, "stage %v exceeded the access log capacity of %d", pass.stage, rhi.ACCESS_LOG_CAPACITY)
		return false
	}
	check :: proc(c: ^Use_Check, handle: $T, resource: Render_Resource, owner := Render_Stage.Custom, previous := false) {
		if handle == 0 || !c.ok {return}
		log, pass := &c.r.use_log, c.pass
		for entry in log.entries[:log.count] {
			when T == rhi.Texture {
				if entry.texture != handle {continue}
			} else {
				if entry.buffer != handle {continue}
			}
			if resource == .None {
				if owner == pass.stage || (owner == .Geometry && pass.stage == .Nested) {return}
				set_error(c.r, "stage %v reaches a target of the %v stage", pass.stage, owner)
			} else {
				for use in pass.uses[:pass.use_count] {
					if use.resource == resource && use.previous == previous && (use.access == .Write || !entry.write) {return}
				}
				set_error(c.r, "stage %v %s %v%s, which it does not declare", pass.stage, "writes" if entry.write else "reads", resource, " of the frame before" if previous else "")
			}
			c.ok = false
			return
		}
	}
	c := Use_Check{r, pass, true}
	check(&c, t.depth, .Depth)
	check(&c, t.albedo, .Albedo)
	check(&c, t.normal, .Normal)
	check(&c, t.emission, .Emission)
	check(&c, t.motion, .Motion)
	check(&c, t.linear_depth, .Opaque_Depth)
	check(&c, t.surface, .Reflectance)
	check(&c, t.layers, .Reflectance)
	check(&c, t.instance, .Instance)
	check(&c, t.rest, .Motion)
	check(&c, t.views, .Depth)
	check(&c, t.nested_depth, .Depth)
	check(&c, t.hiz[p.current], .Hiz)
	check(&c, t.hiz[p.previous], .Hiz, previous = true)
	check(&c, t.highlight, .Highlight)
	check(&c, t.highlight_depth, .Highlight)
	check(&c, t.shadow_atlas.depth, .Shadow_Atlas)
	check(&c, t.direct, .Direct)
	check(&c, t.direct_points, .Direct)
	check(&c, t.subsurface[0], .Direct)
	check(&c, t.subsurface[1], .Direct)
	check(&c, t.direct_marks, .Change)
	check(&c, t.contact, .Gi)
	check(&c, t.contact_back, .Gi)
	check(&c, t.gi_given, .Gi)
	check(&c, t.display, .Display)
	check(&c, t.reactive, .Reactive)
	check(&c, t.taa[p.current], .Taa)
	check(&c, t.taa[p.previous], .Taa, previous = true)
	check(&c, t.ldr, .Ldr)
	check(&c, t.generated, .Generated)
	if r.ddgi.valid {
		check(&c, r.ddgi.probes, .Probes)
		check(&c, r.ddgi.irradiance, .Probes)
		check(&c, r.ddgi.distance, .Probes)
	}
	for layer, k in t.glass {
		check(&c, layer.depth, .Water_Depth if k == 0 else .Glass)
		for texture in ([]rhi.Texture{layer.albedo, layer.normal, layer.emission, layer.ids, layer.surface, layer.layers}) {check(&c, texture, .Glass)}
	}
	check(&c, t.glass_zbuffer, .Glass)
	check(&c, t.direct_tiles, .None, .Direct)
	if p.view != nil {
		check(&c, p.view.glass_dispatch, .Glass_Dispatch)
		check(&c, p.view.exposure, .Exposure)
		check(&c, p.view.exposure_histogram, .Meter)
		for b in p.view.exposure_readback {check(&c, b, .None, .Output)}
		check(&c, p.view.wide, .None, .Output)
		for layer in t.ui_layers {check(&c, layer, .None, .Output)}

		for &entry in p.view.extension_textures {
			if entry.resource == .None {continue}
			check(&c, entry.textures[p.current if entry.history else 0], entry.resource)
			if entry.history {check(&c, entry.textures[p.previous], entry.resource, previous = true)}
		}
	}
	for desc, id in TRANSIENT_TARGETS {check(&c, transient_slot(t, id)^, .None, desc.stage)}
	check(&c, t.visibility, .None, .Geometry)
	check(&c, t.program_depth, .None, .Geometry)
	for texture in ([]rhi.Texture{t.scene_copy, t.glass_points, t.distortion, t.reactive_discard}) {check(&c, texture, .None, .Transparency)}
	for texture in ([]rhi.Texture{t.taa_frames[0], t.taa_frames[1]}) {check(&c, texture, .None, .Resolve)}
	for texture in ([]rhi.Texture{t.highlight_filtered, t.ui_blur[0], t.ui_blur[1]}) {check(&c, texture, .None, .Output)}
	return c.ok
}
