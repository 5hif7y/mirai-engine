#include "native.slang"
// unlayered: while no instance with layers or a thin diffuse transmission is in
// sight (gbuffer.slang).
//! constant unlayered MIRAI_GBUFFER_NO_LAYERS
// unscattered: while no instance with a subsurface is in sight (subsurface.comp).
//! constant unscattered MIRAI_NO_SUBSURFACE
// Final HDR composition: the direct light, the light around each pixel
// (indirect_compose) and its emission. The irradiance comes from the probe
// volume, darkened by its contact occlusion, or from the reference of the
// indirect light while it is on; the specular lobe takes the probe volume
// around its dominant direction. contact.comp leaves both lights of the
// probe volume at each point of the direct light, and the irradiance on the
// other side of what lets light through and the light around the coat, which
// a pixel takes from the 2x2 points around it on its surface as the direct
// light takes its own; without it each pixel reads the probe volume here. Under an atmosphere, the image shown takes the air
// between the eye and each pixel (its aerial perspective, aerial.slang).
// A pixel with a subsurface shows the share of its diffuse light its base
// does not spread, and leaves the light a white Lambert reflector there takes
// to subsurface.comp, which spreads it and adds what it reflects of it.
#define GBUFFER_ALBEDO SLOT_PASS0
#define GBUFFER_NORMAL SLOT_PASS1
#define GBUFFER_EMISSION SLOT_PASS2
#include "gbuffer.slang"
#include "grid.slang"
#include "pixel.slang"
#include "probe_light.slang"
#include "aerial.slang"
#include "direct_samples.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1

[[vk::binding(SLOT_PASS3, 0)]] Texture2D<float4> g_depth : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);
[[vk::binding(SLOT_PASS4, 0)]] Texture2D<float4> direct_light : register(MIRAI_REGISTER(t, SLOT_PASS4), space0);
// gathered: 1 when the light of the probe volume of each point is in indirect_input;
// scattered: 1 when direct_filter.comp left in scatter the direct light of the subsurfaces;
// scale: the pixels across a point of indirect_input.
struct Params_Block { uint gathered; uint scattered; uint scale; uint pad; };
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
// With params.gathered, the light of the probe volume around the normal by its
// contact occlusion and around the specular lobe at each point, packed (contact.comp);
// rgb with FRAME_FLAG_GI_GIVEN: the diffuse indirect light a custom pass of the pipeline gives.
[[vk::binding(SLOT_PASS5, 0)]] Texture2D<float4> indirect_input : register(MIRAI_REGISTER(t, SLOT_PASS5), space0);
// With params.gathered, x: the irradiance on the other side of what lets light
// through and y: the light around the coat at each point, packed (contact.comp).
[[vk::binding(SLOT_PASS9, 0)]] Texture2D<float4> back_input : register(MIRAI_REGISTER(t, SLOT_PASS9), space0);
// rgb: of a pixel with a subsurface, the light a white Lambert reflector there
// takes, of the lights in, then with the light around, as the air keeps it; a:
// its distance, below 0 for every other pixel.
[[vk::binding(SLOT_PASS6, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> scatter : register(MIRAI_REGISTER(u, SLOT_PASS6), space0);
[[vk::binding(SLOT_PASS7, 0)]] Texture2D<float4> g_motion : register(MIRAI_REGISTER(t, SLOT_PASS7), space0);
[[vk::binding(SLOT_PASS8, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> out_display : register(MIRAI_REGISTER(u, SLOT_PASS8), space0);

// The light of the probe volume of pixel p, at `position` with normal `n`, of
// linear depth `depth`, from the points of contact.comp around it: those of
// the 2x2 on its surface bilinearly, else the nearest on its side of the
// opening of a nested view, as direct_filter.comp takes its points. A pixel
// of a point takes that point whole.
void contact_gathered(int2 p, float3 position, float3 n, float depth, bool layered, inout Indirect light) {
    int scale = int(max(params.scale, 1u));
    int2 nearest = p;
    float3 irradiance = float3(0.0), specular = float3(0.0), back = float3(0.0), coat = float3(0.0);
    float weight = 0.0;
    if (scale > 1) {
        int2 points = direct_points(scale);
        float4 normal = float4(n, frame.footprint.x + frame.footprint.y * depth_distance(depth));
        float2 at = float2(p) / float(scale);
        int2 low = int2(floor(at));
        float2 f = at - float2(low);
        float best = -1.0;
        nearest = int2(-1);
        [unroll]
        for (uint i = 0u; i < 4u; i++) {
            int2 o = int2(int(i & 1u), int(i >> 1u));
            int2 q = clamp(low + o, int2(0), points - 1);
            int2 source = q * scale;
            float tap_depth = g_depth.Load(int3(source, 0)).r;
            if (depth_empty(tap_depth)) continue;
            // Across the opening of a nested view only where no point on its side is.
            if (!depth_same_side(tap_depth, depth)) {
                if (best < 0.0) nearest = q;
                continue;
            }
            float w = (o.x != 0 ? f.x : 1.0 - f.x) * (o.y != 0 ? f.y : 1.0 - f.y) + 1e-4;
            if (w > best) {
                best = w;
                nearest = q;
            }
            Pixel tap = pixel_at(source, (float2(source) + 0.5) * frame.inv_resolution, tap_depth);
            if (!direct_surface(position, normal, tap.position, gbuffer_normal(source), float(scale))) continue;
            float2 around = indirect_input.Load(int3(q, 0)).xy;
            irradiance += light_unpack(around.x) * w;
            specular += light_unpack(around.y) * w;
            if (layered) {
                float2 behind = back_input.Load(int3(q, 0)).xy;
                back += light_unpack(behind.x) * w;
                coat += light_unpack(behind.y) * w;
            }
            weight += w;
        }
    }
    if (weight > 0.0) {
        irradiance /= weight;
        specular /= weight;
        back /= weight;
        coat /= weight;
    } else if (nearest.x >= 0) {
        float2 around = indirect_input.Load(int3(nearest, 0)).xy;
        irradiance = light_unpack(around.x);
        specular = light_unpack(around.y);
        if (layered) {
            float2 behind = back_input.Load(int3(nearest, 0)).xy;
            back = light_unpack(behind.x);
            coat = light_unpack(behind.y);
        }
    }
    light.irradiance = irradiance;
    light.radiance = specular;
    if (layered) {
        light.back_irradiance = back;
        light.coat_radiance = coat;
    }
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 dispatch_id : SV_DispatchThreadID) {
    int2 p = int2(dispatch_id.xy);
    if (any(((p) >= (int2(frame.resolution))))) return;
    float2 uv = (float2(p) + 0.5) * frame.inv_resolution;
    float depth = g_depth.Load(int3(p, 0)).r;
    if (depth_empty(depth)) {
        float3 sky_dir = view_direction(uv);
        bool nested = false;
#ifdef MIRAI_NESTED_VIEWS
        // Nothing was drawn in a pixel of a nested view: its sky is the one that view looks at.
        uint view = pixel_view(p);
        if (view != 0u) {
            sky_dir = transform_vector(frame.nested[view - 1u].to_world, sky_dir);
            nested = true;
        }
#endif
        float4 sky = float4(sky_shown(sky_dir), 1.0);
        // The editor's reference grid goes behind transparency.
        float3 backdrop = nested ? sky.rgb : ground_grid_background(sky.rgb, uv);
        out_display[p] = float4(backdrop, 1.0);
        if (!MIRAI_NO_SUBSURFACE) scatter[p] = float4(0.0, 0.0, 0.0, -1.0);
        return;
    }
    Pixel pixel = pixel_at(p, uv, depth);
    Gbuffer_Pixel g = gbuffer_read(p);
    Shading s = gbuffer_shading(g, pixel);
    bool scatters = !MIRAI_NO_SUBSURFACE && (g.layers.bits & MATERIAL_LAYER_SUBSURFACE) != 0u;
    float3 diffuse = s.diffuse;
    if (scatters) s.diffuse *= mhalf(1.0 - g.layers.subsurface);
    float3 direct = direct_light.Load(int3(p, 0)).rgb;
    // The view of the probes reads them here, in the one read of the pass.
    bool probes = frame.debug_view == DEBUG_PROBES;
    bool given = !probes && (frame.flags & (FRAME_FLAG_GI | FRAME_FLAG_GI_GIVEN)) == (FRAME_FLAG_GI | FRAME_FLAG_GI_GIVEN);
    bool gathered = !probes && params.gathered != 0u;
    uint wants = probes ? INDIRECT_DIFFUSE | INDIRECT_NO_BACK : gathered ? INDIRECT_NO_BACK : (s.coat > 0.0 ? INDIRECT_COAT : 0u) | INDIRECT_SPECULAR | (given ? 0u : INDIRECT_DIFFUSE);
    Indirect light = indirect_lobes(s.position, s.normal, s.view, s, wants, g.occlusion);
    if (given) light.irradiance = indirect_input.Load(int3(p, 0)).rgb * frame.indirect;
    if (gathered) {
        contact_gathered(p, pixel.position, g.normal, depth, !MIRAI_GBUFFER_NO_LAYERS, light);
        if (s.coat <= 0.0) light.coat_radiance = float3(0.0);
    }
    float3 indirect = light.irradiance;
    float3 color = finite_or_zero(direct + indirect_compose(s, light) + g.emission);
    Air_Between air = air_between(uv, pixel.distance);
    color = color * air.kept + air.sent;
    if (!MIRAI_NO_SUBSURFACE) {
        float3 lit = scatters && params.scattered != 0u ? scatter[p].rgb : float3(0.0);
        float3 around = light.irradiance * occlusion_bounced(diffuse, light.occlusion);
        scatter[p] = scatters ? float4(finite_or_zero(lit + around) * air.kept, pixel.distance) : float4(0.0, 0.0, 0.0, -1.0);
    }
    switch (frame.debug_view) {
    case DEBUG_ALBEDO: color = g.base_color; break;
    case DEBUG_NORMAL: color = s.normal * 0.5 + 0.5; break;
    case DEBUG_DIRECT: color = direct; break;
    case DEBUG_INDIRECT: color = indirect; break;
    case DEBUG_PROBES: color = light.irradiance; break;
    case DEBUG_MOTION: color = float3(abs(g_motion.Load(int3(p, 0)).rg) * 50.0, 0.0); break;
    case DEBUG_DEPTH: color = float3(1.0 / (1.0 + depth_distance(depth) * 0.1)); break;
    case DEBUG_ROUGHNESS: color = float3(g.roughness); break;
    case DEBUG_METALLIC: color = float3(g.metallic); break;
    case DEBUG_EMISSION: color = g.emission; break;
    case DEBUG_UNLIT: color = g.base_color + g.emission; break;
    case DEBUG_LIGHTING: color = finite_or_zero(direct + indirect_compose(s, light)); break;
    default: break;
    }
    out_display[p] = float4(color, 1.0);
}
