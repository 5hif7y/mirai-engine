package mirai_render

import "mirai:rhi"

// The bytes the passes of the views of the last frame read and write, as the
// pipeline of each view declares them (stage_contract, and the uses of its
// custom passes): each resource a pass uses read or written once, whole,
// at the size, format and mips of what the view holds now. It is analytic:
// the same on any GPU, and computed only when asked. It leaves out what
// the stages use without declaring it (their own targets in between: the
// visibility buffer, the targets of the direct light, of contact occlusion,
// of glass and of the PostProcess stack), the scene (vertices, instances,
// clusters, materials and their textures, the BVH, the shadow maps, the
// light lists), reads of a texel more than once and overdraw, what caches
// and compression of the GPU save, and that a pass may do less than it
// declares (Nested without nested views, Lit without Lit passes, a stage
// that reads a part of a target).
Pass_Traffic :: struct {
	name:          string, // the stage as its zone names it (STAGE_ZONES), or the custom pass; valid while the pipeline is
	stage:         Render_Stage,
	read, written: u64,
}

// What the views of the last frame read and write by pass, summed over the
// views by name, into out; count: the passes, views: the views counted.
renderer_traffic :: proc(r: ^Renderer, out: []Pass_Traffic) -> (count, views: int) {
	frame := r.frame - 1 // the frame drawn last: drawing one ends it with r.frame past it
	add :: proc(r: ^Renderer, view: ^View_State, out: []Pass_Traffic, count: ^int) {
		plan := plan_find(r, view.pipeline)
		if plan == nil {return}
		at := int((view.frames + 1) % 2) // the copy of the histories the last frame wrote
		gi := view.targets.gi_given if plan.gi_given else view.targets.contact
		zones := STAGE_ZONES
		for index in plan.order[:plan.order_count] {
			pass := &plan.passes[index]
			name := zones[pass.stage] if pass.stage != .Custom else string(pass.name[:pass.name_size])
			read, written := pass_traffic(r, view, plan, pass, at, gi)
			place := -1
			for &kept, i in out[:count^] {if kept.name == name && kept.stage == pass.stage {place = i; break}}
			if place < 0 {
				if count^ >= len(out) {continue}
				place = count^
				out[place] = {name = name, stage = pass.stage}
				count^ += 1
			}
			out[place].read += read
			out[place].written += written
		}
	}
	if r.main.last_frame == frame && r.main.pipeline != 0 {add(r, &r.main, out, &count); views += 1}
	for &view in r.views[:r.view_count] {
		if view.last_frame == frame && view.pipeline != 0 {add(r, &view, out, &count); views += 1}
	}
	for &view in r.texture_views {
		if view.last_frame == frame && view.pipeline != 0 && view.texture != 0 {add(r, &view, out, &count); views += 1}
	}
	return
}

// The bytes a pass of a view reads and writes by what it declares.
@(private)
pass_traffic :: proc(r: ^Renderer, view: ^View_State, plan: ^Render_Plan, pass: ^Plan_Pass, at: int, gi: rhi.Texture) -> (read, written: u64) {
	for use in pass.uses[:pass.use_count] {
		texture, buffer := view_resource(r, view, plan, use.resource, 1 - at if use.previous else at, gi)
		bytes: u64
		if texture != 0 {bytes = rhi.texture_desc_bytes(rhi.texture_desc(r.device, texture))} else if buffer != 0 {bytes = rhi.buffer_size(r.device, buffer)}
		if use.access == .Read {read += bytes} else {written += bytes}
	}
	return
}
