#include "native.slang"
// The light of what is under the water (water.under_record), at each pixel
// in a fluid, under its surface: its direct light by what the water lets
// through of a beam on its way down from the surface (along the sun under the
// water; without it, straight up), changed by the caustic pattern where the
// light of the sun that reaches it crossed the surface; the rest of its light
// by what the water lets through of diffuse light; and the light of the sun
// the water scattered on the way, which comes down around the beam and
// lights what is in its shadow too. Before the fog.
#define WATER_STAGE
#include "scene.slang"
#include "water.slang"
#include "depth.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1

[[vk::binding(SLOT_PASS0, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> image : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2DArray<float> pattern : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] Texture2D<float4> linear_depth : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_PASS3, 0)]] Texture2D<float4> direct : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);
[[vk::binding(SLOT_PASS5, 0)]] Texture2D<float4> albedo : register(MIRAI_REGISTER(t, SLOT_PASS5), space0);
// The heights of the ripples the bodies make on the body that has them (Water_Body.ripples), row by row from
// the lowest cell of their grid; one value for none.
[[vk::binding(SLOT_PASS6, 0)]] StructuredBuffer<float> ripples : register(MIRAI_REGISTER(t, SLOT_PASS6), space0);

float ripple_cell(int2 c) {
    if (any(c < 0) || any(c >= int(WATER_RIPPLE_CELLS))) return 0.0;
    return ripples[c.y * WATER_RIPPLE_CELLS + c.x];
}

// The ripples at xz in cells of their grid, between the middles of the cells as the physics takes them.
float ripple_height(float2 at) {
    at -= 0.5;
    int2 i0 = int2(floor(at));
    float2 f = at - float2(i0);
    return lerp(lerp(ripple_cell(i0), ripple_cell(i0 + int2(1, 0)), f.x), lerp(ripple_cell(i0 + int2(0, 1)), ripple_cell(i0 + int2(1, 1)), f.x), f.y);
}

// Where the sun crosses ripples, their slope tilts the normal there, and the light they bend gathers and
// spreads as the caustics do (§7.2.1): with the sun nearly overhead a slope s of the surface sends the light
// aside by (1 - 1/n) s under times as deep, so a patch maps to one of area det(I - (1 - 1/n) under H), H
// the matrix of the second derivatives of the ripples. Its inverse multiplies the pattern of the waves,
// whose scale the ripples' cells are well under; up to WATER_RIPPLE_FOCUS, which the disc of the sun and the
// cells keep any focus under. 1 without ripples, or with WATER_LIGHT_UNRIPPLED.
static const float WATER_RIPPLE_FOCUS = 6.0;
float ripple_light(Water_Body b, float2 crossed, float under, float ior, inout float3 normal) {
    if (!(b.ripples.x > 0.5) || !(b.ripples.y > 0.0) || (water.flags & WATER_LIGHT_UNRIPPLED) != 0u) return 1.0;
    float cell = b.ripples.y;
    float2 at = (crossed - b.ripples.zw) / cell;
    float h = ripple_height(at);
    float east = ripple_height(at + float2(1, 0)), west = ripple_height(at - float2(1, 0));
    float north = ripple_height(at + float2(0, 1)), south = ripple_height(at - float2(0, 1));
    float2 slope = float2(east - west, north - south) / (2.0 * cell);
    float3 tilted = float3(normal.x - slope.x * normal.y, normal.y, normal.z - slope.y * normal.y);
    normal = normalize(tilted);
    float hxx = (east - 2.0 * h + west) / (cell * cell);
    float hzz = (north - 2.0 * h + south) / (cell * cell);
    float hxz = (ripple_height(at + float2(1, 1)) - ripple_height(at + float2(1, -1)) - ripple_height(at + float2(-1, 1)) + ripple_height(at - float2(1, 1))) / (4.0 * cell * cell);
    float bend = (1.0 - 1.0 / ior) * under;
    float area = abs((1.0 - bend * hxx) * (1.0 - bend * hzz) - bend * bend * hxz * hxz);
    return min(1.0 / max(area, 1e-3), WATER_RIPPLE_FOCUS);
}

// The pattern of a plane at a point in texels, repeating, between its four nearest.
float pattern_at(float2 texel, uint plane) {
    float2 at = texel - 0.5;
    int2 base = int2(floor(at));
    float2 f = at - floor(at);
    int n = int(water.texels);
    float a = pattern.Load(int4(((base % n) + n) % n, int(plane), 0));
    float b = pattern.Load(int4((((base + int2(1, 0)) % n) + n) % n, int(plane), 0));
    float c = pattern.Load(int4((((base + int2(0, 1)) % n) + n) % n, int(plane), 0));
    float d = pattern.Load(int4((((base + int2(1, 1)) % n) + n) % n, int(plane), 0));
    return lerp(lerp(a, b, f.x), lerp(c, d, f.x), f.y);
}

// What keeps the repeats of the pattern from lining up: a second reading of it
// turned by the angle of a 3-4-5 triangle, which shares its grid every
// WATER_CAUSTIC_TURNS repeats so that origin_wrap stays exact, chosen against
// the first in patches narrower than a repeat. The patches have their own
// period, far beyond what a view takes in.
static const float WATER_CAUSTIC_TURNS = 5.0;
static const float WATER_CAUSTIC_PATCHES = 280.0;

float pattern_varied(float2 crossed, uint plane) {
    // Of a spectral ocean: one repeat of its cascade, where that cascade is (its origin in repeats), as drawn.
    if (water.caustic_body >= 0) {
        float4 cascade = bodies[water.caustic_body].waves[water.caustic_cascade];
        return pattern_at((cascade.yz + crossed / water.caustic_side) * float(water.texels), plane);
    }
    float2 place = crossed + origin_wrap(frame.origin.xyz, float3(WATER_DETAIL_SIZE * WATER_CAUSTIC_TURNS)).xz;
    float2 texel = place / WATER_DETAIL_SIZE * float(water.texels);
    float a = pattern_at(texel, plane);
    float b = pattern_at(float2(0.6 * texel.x - 0.8 * texel.y, 0.8 * texel.x + 0.6 * texel.y), plane);
    float2 far = (crossed + origin_wrap(frame.origin.xyz, float3(WATER_CAUSTIC_PATCHES)).xz) * (6.2831853 / WATER_CAUSTIC_PATCHES);
    float patches = sin(21.0 * far.x + 9.0 * far.y) + sin(-8.0 * far.x + 20.0 * far.y);
    return lerp(a, b, smoothstep(-0.6, 0.6, patches));
}

// The pattern at a depth under the surface: between the planes around it, by the logarithm of the depth (the
// planes are twice as deep each); over the first, from 1 at the surface, which gathers nothing yet; under
// the last, the last.
float pattern_deep(float2 crossed, float under) {
    float first = WATER_CAUSTIC_DEPTHS[0];
    if (under <= first) return lerp(1.0, pattern_varied(crossed, 0u), saturate(under / first));
    float at = min(log2(under / first), float(WATER_CAUSTIC_PLANES - 1u));
    uint low = min(uint(at), WATER_CAUSTIC_PLANES - 2u);
    return lerp(pattern_varied(crossed, low), pattern_varied(crossed, low + 1u), saturate(at - float(low)));
}

// Of the light of the sun that meets the surface where its normal is `normal`, the share it lets in: 1 - R,
// R the Fresnel reflectance of the sun's angle to it from air into the water (Tessendorf eq. 61-62); as on a
// still surface with WATER_SUN_FLAT, all of it with WATER_SUN_WHOLE. Here, not in water.slang, which surface
// programs include before brdf.slang.
float water_sun_entering(float ior, float3 normal) {
    if ((water.flags & WATER_SUN_WHOLE) != 0u) return 1.0;
    float3 n = (water.flags & WATER_SUN_FLAT) != 0u ? float3(0.0, 1.0, 0.0) : normal;
    return 1.0 - fresnel_dielectric(dot(frame.sun_direction.xyz, n), ior);
}

// Of the light that comes evenly from the sky over the surface, the share it lets in
// (fresnel_diffuse_transmittance, Tessendorf eq. 61-62); all of it with WATER_SKY_WHOLE. The probes do not
// see the surface (their rays skip glass): what they give under the water came through it whole.
float water_sky_entering(float ior) {
    if ((water.flags & WATER_SKY_WHOLE) != 0u) return 1.0;
    return fresnel_diffuse_transmittance(ior);
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    int2 p = int2(id.xy);
    if (any(p >= int2(frame.resolution))) return;
    float depth = linear_depth.Load(int3(p, 0)).r;
    if (depth_empty(depth) || depth_nested(depth)) return;
    float2 uv = (float2(p) + 0.5) * frame.inv_resolution;
    float3 position = position_from_depth(uv, depth_distance(depth));
    int at = water_at(position);
    if (at < 0) return;
    Water_Body b = bodies[at];
    bool sun = frame.sun_direction.w > 0.5;
    float3 toward = sun ? -water_sun_under(b.look.z) : float3(0.0, 1.0, 0.0);
    float under;
    float3 normal;
    float2 crossed = water_crossed(b, position, toward, under, normal);
    if (!(under > 0.0)) return;
    float rippled = sun ? ripple_light(b, crossed, under, b.look.z, normal) : 1.0;
    float3 through = water_through(b, position, toward, under, b.absorption.xyz);
    // What the surface lets in of the sun: of the direct light and of what the water scatters of it.
    float entering = sun ? water_sun_entering(b.look.z, normal) : 1.0;
    float3 around = water_diffuse_through(b, position, under);
    float4 color = image[p];
    float3 lit = direct.Load(int3(p, 0)).rgb;
    float3 rest = color.rgb - lit;
    if (sun && b.look.x > 0.0) {
        float gathered, strength;
        if ((water.flags & WATER_CAUSTICS_ONE_PLANE) != 0u) {
            // One plane 6 m down, sharp a little under the surface and softer deep down (to compare).
            gathered = pattern_varied(crossed, 2u);
            strength = b.look.x * saturate(under / 0.5) * exp(-under / 12.0);
        } else {
            // The planes of its depth: the light focuses and spreads again as it goes down (§7.2.1).
            gathered = pattern_deep(crossed, under);
            strength = b.look.x;
        }
        lit *= 1.0 + (gathered * rippled - 1.0) * strength;
    }
    // What the water scattered ahead of the sun that came down to the depth,
    // on a horizontal surface: all that diffuse light lets through, but the beam.
    float3 scattered = float3(0.0);
    if (sun) {
        float4 a = albedo.Load(int3(p, 0));
        float3 down = sun_light(position) * max(frame.sun_direction.y, 0.0) * max(around - through, 0.0);
        scattered = a.rgb * (1.0 - a.a) * down;
    }
    // The rest of its light came from the probes, the sky through the surface: what the surface lets in of it.
    float sky = water_sky_entering(b.look.z);
    image[p] = float4(max(lit * through * entering + rest * around * sky + scattered * entering, 0.0), color.a);
}
