#include "native.slang"
// The tiles of DIRECT_TILE pixels a side of a view for the batches of
// direct_filter.comp, a thread a tile: layered where a pixel of it has
// material layers or a thin diffuse transmission (gbuffer.slang), else
// simple, each list growing from an end of the regions of direct_tiles.
#define GBUFFER_NORMAL SLOT_PASS0
#include "gbuffer.slang"
#include "pixel.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1

// tiles: across and down the view.
struct Params_Block { uint2 tiles; uint pad0; uint pad1; };
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<float4> g_depth : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS4, 0)]] RWStructuredBuffer<uint> filter_tiles : register(MIRAI_REGISTER(u, SLOT_PASS4), space0);

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (any(id.xy >= params.tiles)) return;
    const uint tile = uint(DIRECT_TILE);
    int2 corner = int2(id.xy * tile);
    int2 size = int2(frame.resolution);
    uint bits = 0u;
    for (uint k = 0u; k < tile * tile; k++) {
        int2 p = corner + int2(int(k % tile), int(k / tile));
        if (any(p >= size) || depth_empty(g_depth.Load(int3(p, 0)).r)) continue;
        bits |= gbuffer_bits_unpack(gbuffer_normal_texel(p));
    }
    // Empty tiles still clear both outputs in the simple pass.
    bool layered = (bits & (GBUFFER_TRANSMISSION_THIN | MATERIAL_LAYERS_HELD)) != 0u;
    uint entry;
    InterlockedAdd(filter_tiles[layered ? DIRECT_TILES_LAYERED : DIRECT_TILES_SIMPLE], 1u, entry);
    if (layered) entry = params.tiles.x * params.tiles.y - 1u - entry;
    filter_tiles[DIRECT_TILES_HEADER + entry] = id.x | (id.y << 16u);
}
