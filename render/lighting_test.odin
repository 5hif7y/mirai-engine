package mirai_render

import "core:slice"
import "core:testing"
import "mirai:rhi"

@(test)
glass_points_read_light_lists_and_keep_shadow_rays :: proc(t: ^testing.T) {
	for code in ([2]^rhi.Shader_Code{&SHADERS[.Glass_Points_Comp], &SHADERS[.Glass_Points_Hw_Comp]}) {
		reads: bit_set[0 ..< rhi.MAX_BINDING_SLOTS; u64]
		for b in code.bindings {
			if b.kind != .Texture_Table {reads += {int(b.slot)}}
		}
		testing.expectf(t, SLOT_LIGHT_LISTS in reads && SLOT_PASS5 not_in reads,
			"%s reads the lists without the per-pixel sun atlas", code.name)
		testing.expect(t, SLOT_LIGHT_TREE in reads && SLOT_LIGHTS in reads)
		testing.expect(t, SLOT_TLAS in reads || SLOT_TLAS_NODES in reads)
		testing.expect(t, SLOT_PROBES in reads && SLOT_LAYERS in reads)
		testing.expect(t, rhi.pipeline_bindings(code) <= rhi.MAX_PIPELINE_BINDINGS)
	}
}

// The two filters use the same tile dispatch and specialization mask. The
// composed variant consumes emission and both contact pairs. Its only stores
// are the final image and the change mask.
@(test)
lighting_filters_share_dispatch_but_only_shade_reads_contact :: proc(t: ^testing.T) {
	filter, shade := &SHADERS[.Direct_Filter_Comp], &SHADERS[.Direct_Filter_Shade_Comp]
	testing.expect_value(t, shade.threadgroup, filter.threadgroup)
	testing.expect(t, slice.equal(shade.constants, filter.constants))
	for code in ([2]^rhi.Shader_Code{filter, shade}) {
		writes, reads: bit_set[0 ..< rhi.MAX_BINDING_SLOTS; u64]
		for b in code.bindings {
			#partial switch b.kind {
			case .Storage_Texture: writes += {int(b.slot)}
			case .Sampled_Texture: reads += {int(b.slot)}
			case .Accel: testing.expectf(t, false, "%s traces no rays", code.name)
			}
		}
		testing.expect(t, rhi.pipeline_bindings(code) <= rhi.MAX_PIPELINE_BINDINGS)
		if code == shade {
			testing.expect(t, writes == {SLOT_PASS2, SLOT_PASS5})
			testing.expect(t, SLOT_PASS6 in reads && SLOT_DIRECT_BLOCKERS in reads && SLOT_GLASS_DEPTH in reads)
		} else {
			testing.expect(t, writes == {SLOT_PASS2, SLOT_PASS5, SLOT_PASS6})
			testing.expect(t, SLOT_DIRECT_BLOCKERS not_in reads && SLOT_GLASS_DEPTH not_in reads)
		}
	}
}
