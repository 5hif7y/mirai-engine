// Lighting has one material contract. Raster extensions supply the same fields
// as a visibility program, including surfaces with no triangle identifier.
#define MIRAI_NO_SHADOW_RAYS
#define SUN_SHADOW_SLOT SLOT_PASS8
#define MIRAI_RECT_LOBES
#ifdef MIRAI_IMPORT
#define MIRAI_VIS_LIT false
#define MIRAI_MATERIAL_NO_LAYERS false
#define MIRAI_NO_LOCAL_LIGHTS false
#else
#define MIRAI_NO_LOCAL_LIGHTS MIRAI_VIS_DIRECTIONAL
#endif
#include "light_lists.slang"
#include "shadow_maps.slang"
#include "gbuffer.slang"
#include <extension_hooks.slang>
#include "pixel.slang"
#include "probe_light.slang"
struct Params_Block {
    uint program, quiet, programs, scale;
    uint sampled, gathered, contact, samples;
    float sun_radius;
    uint scatter, direct, meter;
    uint export_normal, marks, decals, view;
    uint detailed;
};
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS6, 0)]] Texture2D<float4> g_depth : register(MIRAI_REGISTER(t, SLOT_PASS6), space0);
[[vk::binding(SLOT_PASS2, 0)]] [[vk::image_format("r8")]]
RWTexture2D<float> out_marks : register(MIRAI_REGISTER(u, SLOT_PASS2), space0);
[[vk::binding(SLOT_PASS5, 0)]] [[vk::image_format("rgba16f")]]
RWTexture2D<float4> image_out : register(MIRAI_REGISTER(u, SLOT_PASS5), space0);
[[vk::binding(SLOT_BLAS_TRIANGLES, 0)]] [[vk::image_format("rgba16f")]]
RWTexture2D<float4> direct_out : register(MIRAI_REGISTER(u, SLOT_BLAS_TRIANGLES), space0);
// Three slices carry irradiance and distance, diffusion radii and reflected weight.
[[vk::binding(SLOT_TLAS_REFS, 0)]] [[vk::image_format("rgba16f")]]
RWTexture2DArray<float4> scatter : register(MIRAI_REGISTER(u, SLOT_TLAS_REFS), space0);
#ifdef MIRAI_IMPORT
[[vk::binding(SLOT_BLAS_NODES, 0)]] Texture2D<float2> g_motion : register(MIRAI_REGISTER(t, SLOT_BLAS_NODES), space0);
#else
[[vk::binding(SLOT_BLAS_NODES, 0)]] [[vk::image_format("r32ui")]]
RWTexture2D<uint> normal_out : register(MIRAI_REGISTER(u, SLOT_BLAS_NODES), space0);
[[vk::binding(SLOT_DETAILS, 0)]] [[vk::image_format("rg16f")]]
RWTexture2D<float2> motion_out : register(MIRAI_REGISTER(u, SLOT_DETAILS), space0);
#endif
#include "vis_light.slang"
#include "compose.slang"

float4 visibility_background(int2 p) {
    if (params.marks != 0u) out_marks[p] = 0.0;
    if (params.scatter != 0u) scatter[int3(p, 0)] = float4(0.0, 0.0, 0.0, -1.0);
#ifndef MIRAI_IMPORT
    if (params.export_normal != 0u) normal_out[p] = 0u;
    if ((frame.flags & FRAME_FLAG_MOTION) != 0u) motion_out[p] = 0.0;
#endif
    if (params.direct == 1u) direct_out[p] = 0.0;
    return float4(compose_background(p, (float2(p) + 0.5) * frame.inv_resolution), 1.0);
}

// The HDR alpha carries the gray-card correction for the histogram. A
// transparent replacement with alpha one meters its own displayed luminance.
float4 metered_color(float3 color, Gbuffer_Pixel g) {
    if (params.meter == 0u) return float4(color, 1.0);
    float reflectance = (g.layers.bits & MATERIAL_LAYER_UNLIT) != 0u ? 0.0 : luminance(lerp(g.base_color, g.f0, g.metallic));
    float emitted = luminance(g.emission - gbuffer_relative_emission(g));
    float lit = max(luminance(color - g.emission), 0.0);
    float gray = 0.18 * (emitted + (reflectance >= 0.01 ? lit / reflectance : 0.0));
    return float4(color, clamp(gray / max(luminance(color), 1e-10), 0.0, 18.0));
}

float4 illuminate(int2 p, Pixel pixel, Gbuffer_Pixel g, float depth, float2 motion) {
    float2 uv = (float2(p) + 0.5) * frame.inv_resolution;
    if ((g.layers.bits & MATERIAL_LAYER_UNLIT) != 0u && frame.debug_view == 0u) {
        if (params.marks != 0u) out_marks[p] = 0.0;
        if (params.direct == 1u) direct_out[p] = 0.0;
        if (params.scatter != 0u) scatter[int3(p, 0)] = float4(0.0, 0.0, 0.0, -1.0);
        Air_Between empty_air;
        return metered_color(compose_air(uv, pixel, finite_or_zero(g.emission), empty_air), g);
    }
    Shading s = gbuffer_shading(g, pixel);
    bool scatters = params.scatter != 0u && (g.layers.bits & MATERIAL_LAYER_SUBSURFACE) != 0u;
    float3 diffuse = s.diffuse;
    if (scatters) s.diffuse *= mhalf(1.0 - g.layers.subsurface);
    bool gathered = params.gathered != 0u;
    Light_Points points = light_points(p, pixel.position, g, depth, int(params.scale), gathered);
    float3 lambert;
    float visible = 0.0;
    float3 direct;
    if (params.direct == 2u) {
        direct = direct_out[p].rgb;
        lambert = float3(0.0);
    } else {
        direct = vis_direct(p, pixel, depth, s, points, scatters, lambert, visible);
        if (params.direct == 1u) direct_out[p] = float4(direct, visible);
    }
    if (params.marks != 0u) out_marks[p] = points.changed ? 1.0 : 0.0;
    Indirect light = compose_indirect(p, depth, g, s, gathered, points.around, frame.debug_view == DEBUG_PROBES);
    Air_Between air;
    float3 color = compose_surface(uv, pixel, g, s, direct, light, air);
    if (params.scatter != 0u) {
        float4 point = float4(0.0, 0.0, 0.0, -1.0);
        if (scatters) {
            float3 around = light.irradiance * occlusion_bounced(diffuse, light.occlusion);
            point = float4(finite_or_zero(lambert + around) * air.kept, pixel.distance);
            float3 radius = g.layers.subsurface_radius * saturate(g.layers.subsurface_color);
            scatter[int3(p, 1)] = float4(radius, max(radius.x, max(radius.y, radius.z)));
            scatter[int3(p, 2)] = float4(g.layers.subsurface * diffuse * subsurface_kept(s), 0.0);
        }
        scatter[int3(p, 0)] = point;
    }
    if (!MIRAI_VIS_LIT) switch (frame.debug_view) {
    case DEBUG_ALBEDO: color = g.base_color; break;
    case DEBUG_NORMAL: color = s.normal * 0.5 + 0.5; break;
    case DEBUG_DIRECT: color = direct; break;
    case DEBUG_INDIRECT:
    case DEBUG_PROBES: color = light.irradiance; break;
    case DEBUG_MOTION: color = float3(abs(motion) * 50.0, 0.0); break;
    case DEBUG_SHADOWS: color = float3(frame.sun_direction.w > 0.5 ? visible : points.local.y); break;
    case DEBUG_DEPTH: color = float3(1.0 / (1.0 + depth_distance(depth) * 0.1)); break;
    case DEBUG_ROUGHNESS: color = float3(g.roughness); break;
    case DEBUG_METALLIC: color = float3(g.metallic); break;
    case DEBUG_EMISSION: color = g.emission; break;
    case DEBUG_UNLIT: color = g.base_color + g.emission; break;
    case DEBUG_LIGHTING: color = finite_or_zero(direct + indirect_compose(s, light)); break;
    default: break;
    }
    return metered_color(color, g);
}

#ifndef MIRAI_IMPORT
float4 visibility_light(Fragment f, Raster_Input input, int2 p) {
    float2 motion = 0.0;
    if ((frame.flags & FRAME_FLAG_MOTION) != 0u) {
        float4 now = input.in_clip, before = input.in_prev_clip;
        motion = (before.xy / before.w - now.xy / now.w) * float2(0.5, -0.5);
        motion_out[p] = motion;
    }
    Pixel pixel;
    pixel.position = input.in_world;
    pixel.view = -f.to_camera;
    pixel.distance = eye_distance(input.in_world);
    Gbuffer_Pixel g;
    g.base_color = saturate(f.values.base_color);
    g.metallic = f.values.metallic;
    g.normal = f.normal;
    g.roughness = f.values.roughness;
    g.f0 = f.values.f0;
    g.f90 = f.values.f90;
    g.emission = f.values.emission;
    g.occlusion = f.values.occlusion;
    g.bits = f.values.layers.bits | (f.values.emission_relative ? GBUFFER_EMISSION_RELATIVE : 0u);
    g.layers = f.values.layers;
    if (MIRAI_MATERIAL_NO_LAYERS) {
        g.layers = (Material_Layers)0;
        g.layers.bits = f.values.layers.bits & MATERIAL_LAYER_UNLIT;
    }
    if (params.export_normal != 0u) normal_out[p] = gbuffer_normal_pack(g.normal, g.bits);
    return illuminate(p, pixel, g, opaque_depth_at(g_depth, p), motion);
}
#endif
