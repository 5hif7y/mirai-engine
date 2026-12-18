#include "native.slang"
// The direct sun crosses the animated surface. Lamps and probe rays
// already followed their own paths through the medium (water_media.slang).
#define WATER_STAGE
#include "scene.slang"
#include "water.slang"
#define GBUFFER_ALBEDO SLOT_PASS5
#define GBUFFER_NORMAL SLOT_PASS7
#include "pixel.slang"
#include "gbuffer.slang"
#include "water_ripple_light.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1

[[vk::binding(SLOT_PASS0, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> image : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2DArray<float> pattern : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] Texture2D<float4> linear_depth : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_PASS3, 0)]] Texture2D<float4> direct : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);
// The pattern of a plane at a point in texels, repeating, between its four nearest.
float pattern_at(float2 texel, uint plane) {
    return pattern.SampleLevel(material_sampler, float3(texel / float(water.texels), float(plane)), 0.0);
}

// A second reading of the pattern turned against the first, chosen in patches (WATER_CAUSTIC_TURNS, in
// water.slang; fog_pattern.slang, which the shafts read it by too).
float pattern_varied(float2 texel, float choice, uint plane) {
    if (water.caustic_body >= 0) return pattern_at(texel, plane);
    float a = choice < 1.0 ? pattern_at(texel, plane) : 0.0;
    float b = choice > 0.0 ? pattern_at(sun_pattern_turn(texel), plane) : 0.0;
    return lerp(a, b, choice);
}

// The pattern at a depth under the surface: between the planes around it, by the logarithm of the depth (the
// planes are twice as deep each); over the first, from 1 at the surface, which gathers nothing yet; under
// the last, the last.
float pattern_deep(float2 crossed, float under) {
    // Both depth planes see the same patch and the same crossing.
    float2 texel;
    float choice = 0.0;
    if (water.caustic_body >= 0) {
        float4 cascade = bodies[water.caustic_body].waves[water.caustic_cascade];
        texel = (cascade.yz + crossed / water.caustic_side) * float(water.texels);
    } else {
        texel = water_detail_place(crossed, frame.origin.xyz) / WATER_DETAIL_SIZE * float(water.texels);
        choice = water_patch(crossed, frame.origin.xyz);
    }
    float first = WATER_CAUSTIC_DEPTHS[0];
    if (under <= first) return lerp(1.0, pattern_varied(texel, choice, 0u), saturate(under / first));
    if (under >= WATER_CAUSTIC_DEPTHS[WATER_CAUSTIC_PLANES - 1u])
        return pattern_varied(texel, choice, WATER_CAUSTIC_PLANES - 1u);
    float at = log2(under / first);
    uint low = min(uint(at), WATER_CAUSTIC_PLANES - 2u);
    return lerp(pattern_varied(texel, choice, low), pattern_varied(texel, choice, low + 1u), saturate(at - float(low)));
}

// Of the light of the sun that meets the surface where its normal is `normal`, the share it lets in: 1 - R,
// R the Fresnel reflectance of the sun's angle to it from air into the water (Tessendorf eq. 61-62). Here, not
// in water.slang, which surface programs include before brdf.slang.
float water_sun_entering(float ior, float3 normal) {
    return 1.0 - fresnel_dielectric(dot(frame.sun_direction.xyz, normal), ior);
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    int2 p = int2(id.xy);
    if (any(p >= int2(frame.resolution)) || frame.sun_direction.w < 0.5 || frame.sun_direction.y <= 0.0) return;
    float depth = linear_depth.Load(int3(p, 0)).r;
    if (depth_empty(depth) || depth_nested(depth)) return;
    float2 uv = (float2(p) + 0.5) * frame.inv_resolution;
    Pixel pixel = pixel_at(p, uv, depth);
    float3 position = pixel.position;
    float top;
    int at = water_at(position, top);
    if (at < 0) return;
    Water_Body b = bodies[at];
    float3 toward = -water_sun_under(b.look.z);
    float under;
    float3 normal;
    float2 crossed = water_crossed(b, position, toward, top, under, normal);
    if (!(under > 0.0)) return;
    normal = ripple_normal(b, crossed, normal);
    float3 through = water_through(b, position, toward, under, b.absorption.xyz);
    // What the surface lets in of the sun: of the direct light and of what the water scatters of it.
    float entering = water_sun_entering(b.look.z, normal);
    float3 around = water_diffuse_through(b, position, under);
    float4 color = image[p];
    float4 lamp = direct.Load(int3(p, 0));
    // Even in full shadow the water scatters sunlight onto the diffuse base.
    float3 sun = sun_light(position);
    float4 albedo;
    float3 sunlight = 0.0, lit = 0.0;
    if (lamp.a > 0.0 && any(lamp.rgb > 0.0)) {
        Gbuffer_Pixel surface = gbuffer_read(p);
        albedo = float4(surface.base_color, surface.metallic);
        Shading shading = gbuffer_shading(surface, pixel);
        if ((surface.layers.bits & MATERIAL_LAYER_SUBSURFACE) != 0u)
            shading.diffuse *= 1.0 - surface.layers.subsurface;
        sunlight = min(lamp.rgb, sun_radiance(shading, lamp.a, sun));
        lit = sunlight;
        if (b.look.x > 0.0 && any(sunlight > 0.0)) {
            float rippled = ripple_focus(b, crossed, under, b.look.z);
            float gathered = pattern_deep(crossed, under);
            lit *= 1.0 + (gathered * rippled - 1.0) * b.look.x;
        }
    } else {
        albedo = gbuffer_albedo(p);
    }
    // What the water scattered ahead of the sun that came down to the depth,
    // on a horizontal surface: all that diffuse light lets through, but the beam.
    float3 down = sun * frame.sun_direction.y * max(around - through, 0.0);
    float3 scattered = albedo.rgb * (1.0 - albedo.a) * down;
    image[p] = float4(max(color.rgb - sunlight + (lit * through + scattered) * entering, 0.0), color.a);
}
