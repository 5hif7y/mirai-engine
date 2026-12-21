// The targets of the G-buffer a surface writes, from its evaluated material:
// vis_resolve.frag once per pixel of the visibility target, gbuffer.frag for
// each fragment an extension draws.
#ifndef MIRAI_GBUFFER_OUTPUT_SLANG
#define MIRAI_GBUFFER_OUTPUT_SLANG
#define MIRAI_DEFER_RELATIVE_EMISSION
#include "raster.slang"
#include "gbuffer.slang"

#include "gbuffer_targets.slang"

Stage_Output gbuffer_output(Raster_Input input, Fragment f) {
    Stage_Output output;
    Material_Layers layers = f.values.layers;
    // material_specular gives f90 = metallic where the dielectric reflects nothing.
    uint bits = (layers.bits & MATERIAL_LAYER_UNLIT) | (f.values.emission_relative ? GBUFFER_EMISSION_RELATIVE : 0u) |
        (f.values.f90 <= f.values.metallic ? GBUFFER_SPECULAR_NONE : 0u);
#ifdef MIRAI_GBUFFER_LAYERS
    bits |= layers.bits;
    output.g_layers = gbuffer_layers_pack(layers);
#endif
#ifndef MIRAI_GBUFFER_PLAIN
    output.g_specular = specular_pack(f.values.f0, f.values.f90);
#ifndef MIRAI_GBUFFER_LAYERS
    // Without the layers target a diffuse transmission is the one layer in
    // sight, and its surface reflects what its albedo and metallic give or
    // nothing (GBUFFER_SPECULAR_NONE, render.instance_alpha): it takes the
    // place of the reflectance.
    if ((layers.bits & MATERIAL_LAYER_DIFFUSE_TRANSMISSION) != 0u) {
        bits |= MATERIAL_LAYER_DIFFUSE_TRANSMISSION | GBUFFER_TRANSMISSION_THIN;
        output.g_specular = gbuffer_thin_pack(layers);
    }
#endif
#endif
    output.g_albedo = float4(clamp(f.values.base_color, 0.0, 1.0), f.values.metallic);
    output.g_normal = gbuffer_normal_pack(f.normal, bits);
    output.g_emission = gbuffer_emission_pack(f.values.emission);
    output.g_details = float2(f.values.roughness, f.values.occlusion);
    // Screen-space offset to the previous frame in UV units (y down).
#ifndef MIRAI_STILL
    float2 current = input.in_clip.xy / input.in_clip.w;
    float2 previous = input.in_prev_clip.xy / input.in_prev_clip.w;
    output.g_motion = (previous - current) * float2(0.5, -0.5);
#endif
#ifdef MIRAI_EXTERNAL_SURFACE
    output.g_instance = 0u;
#elif defined(MIRAI_INSTANCE_IDS)
    output.g_instance = input.in_instance == INVALID ? 0u : input.in_instance + 1u;
#endif
    return output;
}

#endif
