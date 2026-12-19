#include "native.slang"
// The caustic pattern of the frame (water.under_record), the sun pattern of
// the bodies of media (render.Media_Pattern): the light of the
// sun the waves of a surface gather and spread over planes at the depths
// WATER_CAUSTIC_DEPTHS under it, one a layer, as the area each part of the
// surface sends it to: what lands on a smaller one is brighter, I A constant
// along a bundle (Tessendorf §7.2.1), so the light focuses and spreads again
// with depth. One repeat
// of the waves across the texture, 1 where the surface is flat: of the small
// detail waves (WATER_DETAIL_SIZE), or of a cascade of a spectral ocean
// (water.caustic_side), whose slopes are those its surface draws. The sun is a disc: a point at a depth
// takes its light from crossings as far apart as the depth times the tangent of its angular radius in the
// water, so each plane is the mean over that disc (a centre and two rings of six), unless
// WATER_CAUSTICS_SHARP or the disc is within a texel, which the reading between texels already blurs. Under
// a spectral ocean the cascades finer than the pattern's bend the light too, at random: by refraction a
// slope s turns it by (1 - 1/n) s, so at a depth d they spread it over a gaussian of d (1 - 1/n) sqrt(S / 2)
// along each axis, S their mean square slope over both. The disc grows to twice that, in quadrature with
// the sun's, unless WATER_CAUSTICS_SHARP. Planes 0 to 3 go in the channels of
// one texture, plane 4 in the red of another.
#define WATER_STAGE
#include "scene.slang"
#include "water.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1
[[vk::binding(SLOT_PASS0, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> planes : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> deepest : register(MIRAI_REGISTER(u, SLOT_PASS1), space0);

// A texel measures its area across its edges, which its neighbours measure too: the group crosses each
// edge of its texels once a tap, the left ones of 9 columns by 8 rows, then the near ones of 8 by 9.
#define CAUSTIC_EDGES (2u * (MIRAI_GROUP_X + 1u) * MIRAI_GROUP_Y)
groupshared float3 centre_under[CAUSTIC_EDGES]; // the centre tap, the same at every depth
groupshared float3 ring_under[CAUSTIC_EDGES];

float2 caustic_slope(float2 xz) {
    if (water.caustic_body < 0) return water_detail_slope(xz, frame.time.x);
    return water_ocean_map(bodies[water.caustic_body], water.caustic_cascade, 1u, xz / water.caustic_side, 0.0).xy;
}

// The way the light that crosses the surface at xz goes under it.
float3 caustic_under(float2 xz, float3 sun) {
    float2 slope = caustic_slope(xz);
    float3 normal = normalize(float3(-slope.x, 1.0, -slope.y));
    return refract(-sun, normal, 1.0 / water.ior);
}

// Where it lands on the plane at a depth.
float2 landing(float2 xz, float3 under, float depth) {
    return xz + under.xz * (depth / max(-under.y, 0.2));
}

float2 caustic_edge(uint edge, uint2 first, float2 off, float step) {
    uint half_edges = CAUSTIC_EDGES / 2u;
    bool left = edge < half_edges;
    uint k = left ? edge : edge - half_edges;
    uint2 texel = first + (left ? uint2(k % (MIRAI_GROUP_X + 1u), k / (MIRAI_GROUP_X + 1u)) : uint2(k % MIRAI_GROUP_X, k / MIRAI_GROUP_X));
    return ((float2(texel) + 0.5) * step + off) - (left ? float2(0.5 * step, 0.0) : float2(0.0, 0.5 * step));
}

float caustic_focus(bool centre, uint2 local, uint2 first, float2 off, float step, float depth) {
    uint west = local.x + (MIRAI_GROUP_X + 1u) * local.y, south = CAUSTIC_EDGES / 2u + local.x + MIRAI_GROUP_X * local.y;
    uint east = west + 1u, north = south + MIRAI_GROUP_X;
    float3 w = centre ? centre_under[west] : ring_under[west], e = centre ? centre_under[east] : ring_under[east];
    float3 s = centre ? centre_under[south] : ring_under[south], n = centre ? centre_under[north] : ring_under[north];
    float2 dx = landing(caustic_edge(east, first, off, step), e, depth) - landing(caustic_edge(west, first, off, step), w, depth);
    float2 dz = landing(caustic_edge(north, first, off, step), n, depth) - landing(caustic_edge(south, first, off, step), s, depth);
    float area = abs(dx.x * dz.y - dx.y * dz.x) / (step * step);
    return clamp(1.0 / max(area, 1e-3), 0.0, 6.0);
}

// The pattern at a texel of a plane at a depth. Every texel takes the same taps.
float caustic_plane(uint2 local, uint2 first, uint lane, float step, float depth, float3 sun) {
    // The radius of the disc of the sun at this depth: its angular radius shrinks by the index going in.
    float way = depth / max(-water_sun_under(water.ior).y, 0.2);
    float radius = way * tan(water.sun_radius / water.ior);
    if (water.caustic_body >= 0) {
        float finer = 0.0;
        for (uint c = water.caustic_cascade + 1u; c < 4u; c++) finer += max(bodies[water.caustic_body].waves[c].w, 0.0);
        float spread = 2.0 * way * (1.0 - 1.0 / water.ior) * sqrt(0.5 * finer);
        radius = sqrt(radius * radius + spread * spread);
    }
    uint taps = (water.flags & WATER_CAUSTICS_SHARP) == 0u && radius > step ? 13u : 1u;
    float sum = caustic_focus(true, local, first, float2(0.0, 0.0), step, depth);
    for (uint t = 1u; t < taps; t++) {
        // Six at half the radius and six at the radius turned half a step from them.
        uint ring = (t - 1u) / 6u;
        float angle = (float((t - 1u) % 6u) + 0.5 * float(ring)) * 1.0471976;
        float2 off = float2(cos(angle), sin(angle)) * radius * (ring == 0u ? 0.5 : 1.0);
        GroupMemoryBarrierWithGroupSync();
        for (uint edge = lane; edge < CAUSTIC_EDGES; edge += MIRAI_GROUP_X * MIRAI_GROUP_Y) ring_under[edge] = caustic_under(caustic_edge(edge, first, off, step), sun);
        GroupMemoryBarrierWithGroupSync();
        sum += caustic_focus(false, local, first, off, step, depth);
    }
    return sum / float(taps);
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID, uint3 local : SV_GroupThreadID, uint3 group : SV_GroupID) {
    float3 sun = frame.sun_direction.w > 0.5 ? frame.sun_direction.xyz : float3(0.0, 1.0, 0.0);
    float step = (water.caustic_body < 0 ? WATER_DETAIL_SIZE : water.caustic_side) / float(water.texels);
    uint2 first = group.xy * uint2(MIRAI_GROUP_X, MIRAI_GROUP_Y);
    uint lane = local.x + MIRAI_GROUP_X * local.y;
    for (uint edge = lane; edge < CAUSTIC_EDGES; edge += MIRAI_GROUP_X * MIRAI_GROUP_Y) centre_under[edge] = caustic_under(caustic_edge(edge, first, float2(0.0, 0.0), step), sun);
    GroupMemoryBarrierWithGroupSync();
    float4 four;
    [loop] for (uint plane = 0u; plane < 4u; plane++) four[plane] = caustic_plane(local.xy, first, lane, step, WATER_CAUSTIC_DEPTHS[plane], sun);
    float last = caustic_plane(local.xy, first, lane, step, WATER_CAUSTIC_DEPTHS[4], sun);
    if (any(id.xy >= uint2(water.texels))) return;
    planes[id.xy] = four;
    deepest[id.xy] = float4(last, 0.0, 0.0, 1.0);
}
