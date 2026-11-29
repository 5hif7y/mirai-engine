#include "native.slang"
// Which level of the sun each point of the direct light of a view reads
// (render.sun_levels_pass), as direct_maps.comp reads it: the level its pixel
// takes (sun_pick), the next one where it blends past half way into it, and
// of that level the map that holds it whole (shadow_map_held), its own or a
// coarser one; or rays where none does. For the inspection of the levels
// (Debug_View.Sun_Levels) and the count of the points that read another
// level than where they lay the frame before, found through the previous
// camera: a point that changes level shows its shadow from another map.
#define GBUFFER_NORMAL SLOT_PASS0
#include "lighting.slang"
#include "gbuffer.slang"
#include "pixel.slang"
#include "direct_samples.slang"
#include "shadow_maps.slang"
#include "cull_stats.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1

// scale: the pixels across a point.
struct Params_Block { uint scale; };
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<float4> g_depth : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
// What each point reads (SUN_LEVEL_*), this frame and the frame before.
[[vk::binding(SLOT_PASS2, 0)]] [[vk::image_format("r16f")]] RWTexture2D<float> out_levels : register(MIRAI_REGISTER(u, SLOT_PASS2), space0);
[[vk::binding(SLOT_PASS3, 0)]] Texture2D<float> levels_before : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);
[[vk::binding(SLOT_PASS4, 0)]] RWStructuredBuffer<Stats_Block> stats : register(MIRAI_REGISTER(u, SLOT_PASS4), space0);

// No point of the sun; rays tell; else SUN_LEVEL_FIRST + the level read, and
// SUN_LEVEL_COARSER where that is coarser than the point's own.
#define SUN_LEVEL_NONE 0u
#define SUN_LEVEL_RAYS 1u
#define SUN_LEVEL_FIRST 2u
#define SUN_LEVEL_COARSER 64u

uint sun_level_read(float3 position, float3 normal, float across, float3 swayed) {
    if (!(direct_sun_weight(position, normal) > 0.0)) return SUN_LEVEL_NONE;
    Sun_Pick pick;
    if (!sun_pick(position, across, pick, swayed)) return SUN_LEVEL_RAYS;
    uint own = pick.level + (pick.blend > 0.5 ? 1u : 0u);
    Shadow_Map m = sun_level(own);
    if (!shadow_map_held(m, position, swayed)) return SUN_LEVEL_RAYS;
    return SUN_LEVEL_FIRST + m.rect.x + (m.rect.x != own ? SUN_LEVEL_COARSER : 0u);
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 dispatch_id : SV_DispatchThreadID) {
    int scale = int(max(params.scale, 1u));
    int2 p = int2(dispatch_id.xy);
    int2 size = direct_points(scale);
    if (any(p >= size)) return;
    int2 source = p * scale;
    float depth = g_depth.Load(int3(source, 0)).r;
    uint level = SUN_LEVEL_NONE;
    float3 position = float3(0.0);
    if (!depth_empty(depth)) {
        Pixel pixel = pixel_at(source, (float2(source) + 0.5) * frame.inv_resolution, depth);
        position = pixel.position;
        level = sun_level_read(pixel.position, gbuffer_normal(source), frame.footprint.x + frame.footprint.y * depth_distance(depth), pixel_rest(source, depth));
    }
    out_levels[p] = float(level);
    // Where it lay the frame before, by the camera of that frame.
    bool changed = false, counted = level != SUN_LEVEL_NONE;
    if (counted) {
        float4 clip = view_clip_previous(position);
        float2 uv = clip.xy / max(clip.w, 1e-6) * float2(0.5, -0.5) + 0.5;
        int2 at = int2(floor(uv * float2(size)));
        uint before = clip.w > 0.0 && all(at >= 0) && all(at < size) ? uint(levels_before.Load(int3(at, 0)) + 0.5) : SUN_LEVEL_NONE;
        counted = before != SUN_LEVEL_NONE;
        changed = counted && before != level;
    }
    uint points = WaveActiveCountBits(counted), moved = WaveActiveCountBits(changed);
    if (WaveIsFirstLane()) {
        if (points != 0u) InterlockedAdd(stats[0].sun_levels[1], points);
        if (moved != 0u) InterlockedAdd(stats[0].sun_levels[0], moved);
    }
}
