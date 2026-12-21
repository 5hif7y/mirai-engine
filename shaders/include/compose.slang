#ifndef MIRAI_COMPOSE_SLANG
#define MIRAI_COMPOSE_SLANG
#include "grid.slang"
#include "aerial.slang"
#include "probe_light.slang"
#ifdef CONTACT_SLOT
#include "light_points.slang"
#endif

float3 compose_background(int2 p, float2 uv) {
    float3 direction = view_direction(uv);
#ifdef MIRAI_INDEPENDENT_PIXELS
    uint view = params.view;
#else
    uint view = pixel_view(p);
#ifdef MIRAI_NESTED_VIEWS
    if (view != 0u) direction = transform_vector(frame.nested[view - 1u].to_world, direction);
#endif
#endif
    // The editor's reference grid goes behind transparency.
    float3 sky = sky_shown(direction);
    return view == 0u ? ground_grid_background(sky, uv) : sky;
}

#ifdef CONTACT_SLOT
// The gather supplies the lobes with or without contact occlusion.
// Without a gather the view uses sky light or a custom diffuse input.
Indirect compose_indirect(int2 p, float depth, Gbuffer_Pixel g, Shading s, bool gathered, Indirect around, bool probes) {
    if (gathered) {
        around.occlusion = g.occlusion;
        if (s.coat <= 0.0) around.coat_radiance = float3(0.0);
        return around;
    }
#ifdef MIRAI_VIS_LIT
    if (MIRAI_VIS_LIT) return indirect_sky(s.position, s.normal, s, g.occlusion);
#endif
    bool given = !probes && (frame.flags & (FRAME_FLAG_GI | FRAME_FLAG_GI_GIVEN)) == (FRAME_FLAG_GI | FRAME_FLAG_GI_GIVEN);
    uint wants = probes ? INDIRECT_DIFFUSE | INDIRECT_NO_BACK
        : (s.coat > 0.0 ? INDIRECT_COAT : 0u) | INDIRECT_SPECULAR | (given ? 0u : INDIRECT_DIFFUSE);
    Indirect light = indirect_lobes(s.position - pixel_rest(p, depth), s.normal, s.view, s, wants, g.occlusion);
    if (given) light.irradiance = indirect_input.Load(int3(p, 0)).rgb * frame.indirect;
    return light;
}

#endif

float3 compose_air(float2 uv, Pixel pixel, float3 color, out Air_Between air) {
    air = air_between(uv, pixel.distance);
    return color * air.kept + air.sent;
}

float3 compose_surface(float2 uv, Pixel pixel, Gbuffer_Pixel g, Shading s, float3 direct, Indirect light, out Air_Between air) {
    float3 color = finite_or_zero(direct + indirect_compose(s, light) + g.emission);
    return compose_air(uv, pixel, color, air);
}
// The HDR alpha carries the gray-card correction for the histogram. A
// transparent replacement with alpha one meters its own displayed luminance.
float4 metered_color(float3 color, Gbuffer_Pixel g, float reflectance, bool meter) {
    if (!meter) return float4(color, 1.0);
    float emitted = luminance(g.emission - gbuffer_relative_emission(g));
    float lit = max(luminance(color - g.emission), 0.0);
    float gray = 0.18 * (emitted + (reflectance >= 0.01 ? lit / reflectance : 0.0));
    return float4(color, clamp(gray / max(luminance(color), 1e-10), 0.0, 18.0));
}

float4 surface_display(float3 color, Gbuffer_Pixel g, Shading s, float3 direct, Indirect light,
                       float visible, float depth, float2 motion, float reflectance, bool meter) {
    switch (frame.debug_view) {
    case DEBUG_ALBEDO: return float4(g.base_color, g.metallic);
    case DEBUG_NORMAL: return float4(s.normal * 0.5 + 0.5, s.roughness);
    case DEBUG_DIRECT: color = direct; break;
    case DEBUG_INDIRECT:
    case DEBUG_PROBES: color = light.irradiance; break;
    case DEBUG_MOTION: color = float3(abs(motion) * 50.0, 0.0); break;
    case DEBUG_SHADOWS: color = float3(visible); break;
    case DEBUG_DEPTH: color = float3(1.0 / (1.0 + depth_distance(depth) * 0.1)); break;
    case DEBUG_ROUGHNESS: color = float3(s.roughness); break;
    case DEBUG_METALLIC: color = float3(g.metallic); break;
    case DEBUG_SPECULAR: return float4(g.f0, g.f90);
    case DEBUG_EMISSION: color = g.emission; break;
    case DEBUG_UNLIT: color = g.base_color + g.emission; break;
    case DEBUG_LIGHTING: color = finite_or_zero(direct + indirect_compose(s, light)); break;
    default: break;
    }
    return metered_color(color, g, reflectance, meter);
}

float2 visibility_motion(float4 now, float4 before) {
    return (before.xy / before.w - now.xy / now.w) * float2(0.5, -0.5);
}

#endif
