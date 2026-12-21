#include "native.slang"
// The third pass of the direct light of a view (direct_samples.slang): the
// part of the light of the local lights, and of the sun, that reached each
// point, over the window of up to 7x7 points around it on its surface. Each
// point holds one place of a 3x3 pattern of the lights and one of a 5x5 of
// the places across a light (direct_samples.comp). The kernel is a box of 3
// over a box of the penumbra, 1 to 5 points wide: whatever its width it
// weighs the nine places of the lights alike, and at 5 the 25 across a light
// too, so that a penumbra is the mean of 25 shadows with no noise in it, and
// no weight by how alike the parts are, which would keep it. Where the shadow
// touches its caster it narrows to 3 points. It runs across and then down,
// and not where the whole tile is lit or dark. The light of the local lights
// with nothing in the way is the mean of a window of 3x3 where some light
// takes a sample at some of its places only, and the point's own elsewhere,
// which holds it whole: the mean of a highlight across a floor seen at a
// grazing angle, whose points stand metres apart, is not its light.
#include "pixel.slang"
#include "direct_samples.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1

#include "direct_receivers.slang"
// What direct_samples.comp left at each point (out_samples there), and the
// part of the sun that reached it, below 0 where it gives none.
[[vk::binding(SLOT_PASS4, 0)]] Texture2D<float4> samples_in : register(MIRAI_REGISTER(t, SLOT_PASS4), space0);
[[vk::binding(SLOT_PASS5, 0)]] Texture2D<float> sun_in : register(MIRAI_REGISTER(t, SLOT_PASS5), space0);
// Open luminance, filtered sun visibility, shadow change and local visibility.
[[vk::binding(SLOT_PASS6, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> out_points : register(MIRAI_REGISTER(u, SLOT_PASS6), space0);

// The points a group holds: its own and three to each side.
#define FILTER_APRON 3
#define FILTER_TILE (MIRAI_GROUP_X + 2 * FILTER_APRON)
#define FILTER_ROWS (MIRAI_GROUP_X * FILTER_TILE)
groupshared float4 filter_points[FILTER_TILE * FILTER_TILE];  // w 1 for a surface, 2 for one a nested view drew
groupshared float4 filter_normals[FILTER_TILE * FILTER_TILE]; // w the width of a point there, metres
groupshared float4 filter_samples[FILTER_TILE * FILTER_TILE]; // x open luminance, y the part of it that got there, z that of the sun, w flags and penumbra
// What the pass across gives the columns of the group, for the pass down.
groupshared float4 rows_light[FILTER_ROWS];
groupshared float2 rows_soft[FILTER_ROWS];
// 1 and 2: some point has local light stopped, and some has it lit; 4 and 8: the sun.
groupshared uint filter_mixed;

// The points the box of the penumbra widens by for each point of its width.
#define FILTER_WIDEN 0.5

// The normal direct_samples.comp packed (receiver_normal).
float3 filter_normal(float packed) {
    uint bits = asuint(packed);
    uint code = (((bits & 0x7FFFFFFFu) - 0x38800000u) >> 13u) + (bits >> 31u) * 30720u;
    return oct_decode(float2(uint2(code % 247u, code / 247u)) * (2.0 / 246.0) - 1.0);
}

// Whether a tap `apart` points away lies on the surface of the center: not
// across the opening of a nested view (w), however alike.
bool filter_same(int center, int tap, float apart) {
    if (filter_points[tap].w < 0.5 || filter_points[tap].w != filter_points[center].w) return false;
    return direct_surface(filter_points[center].xyz, filter_normals[center], filter_points[tap].xyz, filter_normals[tap].xyz, apart);
}

// One pass of the kernel over the surface of the point `center` of the tile:
// across its row of points or, down, over the rows the pass across gave,
// `row` that of the center. light: x the local light that got there, y all of
// it with nothing in the way, z the part of the sun, w the weight of it. soft:
// the widths of the penumbrae by the light they hide, and that light.
void filter_pass(bool down, int center, int row, out float4 light, out float2 soft) {
    // The box of 3 over the middle point of the other box, over the two
    // points beside it, and over the two past those.
    float4 inner = float4(0.0), middle = float4(0.0), outer = float4(0.0);
    soft = float2(0.0);
    for (int k = -FILTER_APRON; k <= FILTER_APRON; k++) {
        int tap = center + k * (down ? FILTER_TILE : 1);
        int apart = abs(k);
        if (k == 0 ? filter_points[center].w < 0.5 : !filter_same(center, tap, float(apart))) continue;
        float4 v;
        float2 s;
        if (down) {
            v = rows_light[row + k * MIRAI_GROUP_X];
            s = rows_soft[row + k * MIRAI_GROUP_X];
        } else {
            float4 t = filter_samples[tap];
            bool sunlight = t.z >= 0.0;
            v = float4(t.x * t.y, t.x, sunlight ? float2(t.z, 1.0) : float2(0.0));
            s = float2(t.w - 16.0 * floor(t.w / 16.0), 1.0) * (1.0 - (sunlight ? min(t.y, t.z) : t.y));
        }
        if (apart <= 1) inner += v;
        if (apart <= 2) middle += apart == 0 ? 2.0 * v : v;
        if (apart >= 1) outer += v;
        soft += float(min(4 - apart, 3)) * s;
    }
    float width = clamp(1.0 + FILTER_WIDEN * soft.x / max(soft.y, 1e-6), 1.0, 5.0);
    // Whole rows weigh 1 whatever their width.
    light = (inner + saturate(0.5 * width - 0.5) * middle + saturate(0.5 * width - 1.5) * outer) / (3.0 * width);
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 group : SV_GroupID, uint3 local : SV_GroupThreadID, uint index : SV_GroupIndex) {
    int scale = int(max(params.scale, 1u));
    int2 size = direct_points(scale);
    int2 tile = int2(group.xy);
    int2 corner = tile * int2(MIRAI_GROUP_X, MIRAI_GROUP_Y) - FILTER_APRON;
    if (index == 0u) filter_mixed = 0u;
    GroupMemoryBarrierWithGroupSync();
    uint mixed = 0u;
    for (uint i = index; i < uint(FILTER_TILE * FILTER_TILE); i += uint(MIRAI_GROUP_X * MIRAI_GROUP_Y)) {
        int2 q = corner + int2(int(i % uint(FILTER_TILE)), int(i / uint(FILTER_TILE)));
        float4 point = float4(0.0), normal = float4(0.0), texel = float4(0.0, 1.0, -1.0, 0.0);
        if (all(q >= 0) && all(q < size)) {
            int2 source = q * scale;
            float depth = opaque_depth_at(g_depth, source);
            if (!depth_empty(depth)) {
                point = float4(pixel_at(source, (float2(source) + 0.5) * frame.inv_resolution, depth).position, depth_nested(depth) ? 2.0 : 1.0);
                float4 receiver = samples_in.Load(int3(q, 0));
                normal = float4(filter_normal(receiver.w), float(scale) * (frame.footprint.x + frame.footprint.y * depth_distance(depth)));
                texel = float4(receiver.xy, sun_in.Load(int3(q, 0)), receiver.z);
                if (texel.x > 0.0) mixed |= (texel.y < 0.999 ? 1u : 0u) | (texel.y > 0.001 ? 2u : 0u);
                if (texel.z >= 0.0) mixed |= (texel.z < 0.999 ? 4u : 0u) | (texel.z > 0.001 ? 8u : 0u);
            }
        }
        filter_points[i] = point;
        filter_normals[i] = normal;
        filter_samples[i] = texel;
    }
    if (mixed != 0u) InterlockedOr(filter_mixed, mixed);
    GroupMemoryBarrierWithGroupSync();
    bool shadowed = (filter_mixed & 3u) == 3u || (filter_mixed & 12u) == 12u;
    for (uint i = index; shadowed && i < uint(FILTER_ROWS); i += uint(MIRAI_GROUP_X * MIRAI_GROUP_Y)) {
        int2 at = int2(int(i % uint(MIRAI_GROUP_X)) + FILTER_APRON, int(i / uint(MIRAI_GROUP_X)));
        float4 light;
        float2 soft;
        filter_pass(false, at.x + at.y * FILTER_TILE, 0, light, soft);
        rows_light[i] = light;
        rows_soft[i] = soft;
    }
    GroupMemoryBarrierWithGroupSync();
    int2 p = tile * int2(MIRAI_GROUP_X, MIRAI_GROUP_Y) + int2(local.xy);
    if (any(p >= size)) return;
    int2 at = int2(local.xy) + FILTER_APRON;
    int center = at.x + at.y * FILTER_TILE;
    if (filter_points[center].w < 0.5) {
        out_points[p] = float4(0.0, -1.0, 0.0, -1.0);
        return;
    }
    float4 own = filter_samples[center];
    uint flags = uint(own.w / 16.0);
    // The light with nothing in the way over the window of the pattern.
    float open = own.x;
    if ((flags & 2u) != 0u) {
        float taps = 1.0;
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                int tap = (at.x + x) + (at.y + y) * FILTER_TILE;
                if ((x == 0 && y == 0) || !filter_same(center, tap, float(max(abs(x), abs(y))))) continue;
                open += filter_samples[tap].x;
                taps += 1.0;
            }
        }
        open /= taps;
    }
    float part = own.y, sun = own.z;
    if (shadowed) {
        float4 light;
        float2 soft;
        filter_pass(true, center, int(local.x) + at.y * MIRAI_GROUP_X, light, soft);
        if (light.y > 0.0) part = light.x / light.y;
        if (sun >= 0.0) sun = light.z / light.w;
    }
    out_points[p] = float4(open, sun, (flags & 1u) != 0u ? 1.0 : 0.0, part);
}
