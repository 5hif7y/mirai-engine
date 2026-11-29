package mirai_render

import "mirai:rhi"

// Which level of the sun each point of the direct light of a view read this
// frame (sun_levels.comp), into one of its two targets of the levels, against
// what the other holds from the frame before: the points that read another
// level than where they lay then (Stats.sun_levels), and what
// Debug_View.Sun_Levels shows.
@(private)
sun_levels_pass :: proc(p: ^Pass, scale: u32, points: [2]u32) -> bool {
	r, cmd, t := p.r, p.cmd, p.t
	for &texture in t.sun_levels {
		if !target(r, cmd, &texture, points.x, points.y, .R16_Float, {.Storage, .Sampled, .Color_Target}, "sun levels", clear = true) {return false}
	}
	t.sun_levels_now ~= 1
	rhi.cmd_timestamp(cmd, "sun levels")
	Params :: struct {scale: u32}
	params := Params{scale = scale}
	rhi.cmd_bind_pipeline(cmd, r.pipelines[.Sun_Levels])
	set_params(cmd, &params)
	rhi.cmd_bind_texture(cmd, SLOT_PASS0, t.normal)
	rhi.cmd_bind_texture(cmd, SLOT_PASS1, t.linear_depth)
	rhi.cmd_bind_texture(cmd, SLOT_PASS2, t.sun_levels[t.sun_levels_now])
	rhi.cmd_bind_texture(cmd, SLOT_PASS3, t.sun_levels[t.sun_levels_now ~ 1])
	rhi.cmd_bind_buffer(cmd, SLOT_PASS4, r.stats_buffer)
	rhi.cmd_bind_texture(cmd, SLOT_SHADOW_TABLE, t.shadow_raster.table)
	rhi.cmd_dispatch(cmd, groups(points.x, 8), groups(points.y, 8))
	return true
}
