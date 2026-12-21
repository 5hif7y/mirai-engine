#ifndef MIRAI_GBUFFER_OUTPUT_SLANG
#define MIRAI_GBUFFER_OUTPUT_SLANG
#define MIRAI_DEFER_RELATIVE_EMISSION
#include "raster.slang"
#include "gbuffer.slang"

#include "gbuffer_targets.slang"

Stage_Output gbuffer_output(Raster_Input input, Fragment f) {
    Stage_Output output;
    Material_Layers layers = f.values.layers;
    uint bits = layers.bits | (f.values.emission_relative ? GBUFFER_EMISSION_RELATIVE : 0u);
    output.g_layers = gbuffer_layers_pack(layers);
    output.g_specular = specular_pack(f.values.f0, f.values.f90);
    output.g_albedo = float4(clamp(f.values.base_color, 0.0, 1.0), f.values.metallic);
    output.g_normal = gbuffer_normal_pack(f.normal, bits);
    output.g_emission = gbuffer_emission_pack(f.values.emission);
    output.g_details = float2(f.values.roughness, f.values.occlusion);
    // Screen-space offset to the previous frame in UV units (y down).
    output.g_motion = 0.0;
    if ((frame.flags & FRAME_FLAG_MOTION) != 0u)
        output.g_motion = (input.in_prev_clip.xy / input.in_prev_clip.w - input.in_clip.xy / input.in_clip.w) * float2(0.5, -0.5);
#ifdef MIRAI_EXTERNAL_SURFACE
    output.g_instance = 0u;
#else
    output.g_instance = input.in_instance == INVALID ? 0u : input.in_instance + 1u;
#endif
    return output;
}

#endif
