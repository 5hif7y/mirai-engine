#include "native.slang"
// The third pass of the direct light of a view (direct_samples.slang): what
// the samples of direct_samples.comp gave each point, over the window of 3x3
// of the pattern on its surface, which holds each place of it once. The light
// of the local lights with nothing in the way is the mean of the window where
// some light takes a sample at some of its places only, and the point's own
// elsewhere, which holds it whole: the mean of a highlight across a floor seen
// at a grazing angle, whose points stand metres apart, is not its light. The
// part of it that got there, and the part of the sun that did, are taken over
// the points of the window where they lie within the noise of the samples.
#include "pixel.slang"
#include "direct_samples.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1

#include "direct_receivers.slang"
// What direct_samples.comp left at each point: the light of the local lights
// and the part of it that got there; and the part of the sun that did, below 0
// where it gives none.
[[vk::binding(SLOT_PASS4, 0)]] Texture2D<float4> samples_in : register(MIRAI_REGISTER(t, SLOT_PASS4), space0);
[[vk::binding(SLOT_PASS5, 0)]] Texture2D<float> sun_in : register(MIRAI_REGISTER(t, SLOT_PASS5), space0);
// Open luminance, filtered sun visibility, shadow change and local visibility.
[[vk::binding(SLOT_PASS6, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> out_points : register(MIRAI_REGISTER(u, SLOT_PASS6), space0);

// The points a group holds, its own and three to each side for wide penumbrae.
#define FILTER_APRON 3
#define FILTER_TILE (MIRAI_GROUP_X + 2 * FILTER_APRON)
groupshared float4 filter_points[FILTER_TILE * FILTER_TILE];  // w 1 for a surface, 2 for one a nested view drew
groupshared float4 filter_normals[FILTER_TILE * FILTER_TILE]; // w the width of a point there, metres
groupshared float4 filter_samples[FILTER_TILE * FILTER_TILE];
groupshared float filter_suns[FILTER_TILE * FILTER_TILE];

// How far apart in deviations of their noise two parts may lie and still
// weigh alike, and the least deviation of a part, for the half floats.
#define FILTER_ALIKE 2.0
#define FILTER_LEAST 0.01

// Whether a tap `apart` points away lies on the surface of the center: not
// across the opening of a nested view (w), however alike.
bool filter_same(int center, int tap, float apart) {
    if (filter_points[tap].w < 0.5 || filter_points[tap].w != filter_points[center].w) return false;
    return direct_surface(filter_points[center].xyz, filter_normals[center], filter_points[tap].xyz, filter_normals[tap].xyz, apart);
}

// The variance of a part v that n samples found: the binomial of v taken a
// sample towards a half, so that a point whose samples all agree keeps some.
float filter_variance(float v, float n) {
    float guess = (v * n + 0.5) / (n + 1.0);
    return guess * (1.0 - guess) / n + FILTER_LEAST * FILTER_LEAST;
}

float filter_alike(float own, float own_variance, float v, float variance) {
    float apart = v - own;
    return exp(-apart * apart / (2.0 * FILTER_ALIKE * FILTER_ALIKE * (own_variance + variance)));
}

// Local visibility without the rare-sample and change flags.
float filter_part(int tap) {
    float a = filter_samples[tap].a;
    if (a >= 3.5) a -= 4.0;
    return a >= 1.5 ? a - 2.0 : a;
}

// Opposite taps take the smaller weight to keep a ramp's slope and a border's place.
// Return the weighted visibility and the sum of weights.
float2 filter_pair(float2 parts, bool2 same, float spatial, float own, float variance, float n) {
    bool2 found = bool2(same.x && parts.x >= 0.0, same.y && parts.y >= 0.0);
    float2 w = float2(
        found.x ? filter_alike(own, variance, parts.x, filter_variance(parts.x, n)) : 0.0,
        found.y ? filter_alike(own, variance, parts.y, filter_variance(parts.y, n)) : 0.0);
    if (all(found)) w = min(w.x, w.y);
    w *= spatial;
    return float2(dot(w, parts), w.x + w.y);
}

void filter_window(int center, bool local, float n, inout float part, inout float sun) {
    bool sunlight = sun >= 0.0;
    if (!local && !sunlight) return;
    float local_variance = filter_variance(part, n);
    float sun_variance = filter_variance(sun, n);
    // Weights [1, 2, 2, 2, 2, 2, 1] sum to 4 for each mod-3 residue, keeping
    // all nine stratified direct_place offsets equally weighted over 7x7.
    float2 locals = float2(part * 4.0, 4.0), suns = float2(sun * 4.0, 4.0);
    for (int y = 0; y <= FILTER_APRON; y++) {
        float wy = y == FILTER_APRON ? 1.0 : 2.0;
        for (int x = -FILTER_APRON; x <= FILTER_APRON; x++) {
            if (y == 0 && x <= 0) continue;
            float spatial = (abs(x) == FILTER_APRON ? 1.0 : 2.0) * wy;
            float apart = float(max(abs(x), y));
            int delta = x + y * FILTER_TILE;
            int ahead = center + delta, behind = center - delta;
            bool2 same = bool2(filter_same(center, ahead, apart),
                               filter_same(center, behind, apart));
            if (!any(same)) continue;
            if (local) {
                float2 parts = float2(filter_part(ahead), filter_part(behind));
                locals += filter_pair(parts, same, spatial, part, local_variance, n);
            }
            if (sunlight) {
                float2 parts = float2(filter_suns[ahead], filter_suns[behind]);
                suns += filter_pair(parts, same, spatial, sun, sun_variance, n);
            }
        }
    }
    if (local) part = locals.x / locals.y;
    if (sunlight) sun = suns.x / suns.y;
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 group : SV_GroupID, uint3 local : SV_GroupThreadID, uint index : SV_GroupIndex) {
    int scale = int(max(params.scale, 1u));
    int2 size = direct_points(scale);
    int2 tile = int2(group.xy);
    int2 corner = tile * int2(MIRAI_GROUP_X, MIRAI_GROUP_Y) - FILTER_APRON;
    for (uint i = index; i < uint(FILTER_TILE * FILTER_TILE); i += uint(MIRAI_GROUP_X * MIRAI_GROUP_Y)) {
        int2 q = corner + int2(int(i % uint(FILTER_TILE)), int(i / uint(FILTER_TILE)));
        float4 point = float4(0.0), normal = float4(0.0), texel = float4(0.0, 0.0, 0.0, 1.0);
        float sun = -1.0;
        if (all(q >= 0) && all(q < size)) {
            int2 source = q * scale;
            float depth = opaque_depth_at(g_depth, source);
            if (!depth_empty(depth)) {
                Pixel pixel = pixel_at(source, (float2(source) + 0.5) * frame.inv_resolution, depth);
                point = float4(pixel.position, depth_nested(depth) ? 2.0 : 1.0);
                uint row_id;
                normal = float4(vis_geometry_normal(source, depth, pixel, row_id), float(scale) * (frame.footprint.x + frame.footprint.y * depth_distance(depth)));
                texel = samples_in.Load(int3(q, 0));
                sun = sun_in.Load(int3(q, 0));
            }
        }
        filter_points[i] = point;
        filter_normals[i] = normal;
        filter_samples[i] = texel;
        filter_suns[i] = sun;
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
    // The light with nothing in the way over the window of the pattern.
    float3 open = filter_samples[center].rgb;
    float taps = 1.0;
    if (filter_samples[center].a >= 3.5) {
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                int tap = (at.x + x) + (at.y + y) * FILTER_TILE;
                if ((x == 0 && y == 0) || !filter_same(center, tap, float(max(abs(x), abs(y))))) continue;
                open += filter_samples[tap].rgb;
                taps += 1.0;
            }
        }
    }
    float encoded = filter_samples[center].a;
    bool marked = (encoded >= 3.5 ? encoded - 4.0 : encoded) >= 1.5;
    float light = luminance(finite_or_zero(open / taps));
    float part = filter_part(center);
    float sun = filter_suns[center];
    filter_window(center, light > 0.0, float(params.rays), part, sun);
    out_points[p] = float4(light, sun, marked ? 1.0 : 0.0, part);
}
