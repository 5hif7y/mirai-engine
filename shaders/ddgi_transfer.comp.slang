#include "native.slang"
// When a second focus arrives or leaves, preserve the tiles of the continuing
// focus. Atlas dimensions and the first row of the gloss tiles can both change.
#include "common.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1

struct Params_Block {
    uint first, count, old_width, new_width;
    uint old_gloss, new_gloss, tile, dst_first;
};
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] Texture2D<float4> light : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<float4> kept : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] Texture2D<float2> distances : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_PASS3, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> new_light : register(MIRAI_REGISTER(u, SLOT_PASS3), space0);
[[vk::binding(SLOT_PASS4, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> new_kept : register(MIRAI_REGISTER(u, SLOT_PASS4), space0);
[[vk::binding(SLOT_PASS5, 0)]] [[vk::image_format("rg16f")]] RWTexture2D<float2> new_distances : register(MIRAI_REGISTER(u, SLOT_PASS5), space0);

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    uint2 tile_xy = id.xy / DISTANCE_TILE;
    uint index = tile_xy.y * params.new_width + tile_xy.x;
    if (tile_xy.x >= params.new_width || index >= params.count) return;
    uint src_index = index + params.first;
    uint dst_index = index + params.dst_first;
    uint2 src = uint2(src_index % params.old_width, src_index / params.old_width);
    uint2 dst = uint2(dst_index % params.new_width, dst_index / params.new_width);
    uint2 p = id.xy % DISTANCE_TILE;
    new_distances[dst * DISTANCE_TILE + p] = distances.Load(int3(src * DISTANCE_TILE + p, 0));
    if (all(p < params.tile)) {
        uint2 from = src * params.tile + p;
        uint2 to = dst * params.tile + p;
        new_light[to] = light.Load(int3(from, 0));
        new_kept[to] = kept.Load(int3(from, 0));
    }
    if (all(p < PROBE_GLOSS_TILE)) {
        uint2 from = src * PROBE_GLOSS_TILE + p + uint2(0, params.old_gloss);
        uint2 to = dst * PROBE_GLOSS_TILE + p + uint2(0, params.new_gloss);
        new_light[to] = light.Load(int3(from, 0));
    }
}
