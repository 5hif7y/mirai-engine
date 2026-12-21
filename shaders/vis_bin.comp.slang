#include "native.slang"
// A complete 8x8 tile of one program takes one entry. A mixed tile packs
// individual pixels into dense groups. Even at a seam the bound is one
// coordinate per pixel, and helper lanes never evaluate a material.
#define MIRAI_VIS_SHADE
#include "visibility.slang"
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1
struct Params_Block {
    uint detailed, programs, mode, capacity;
    uint external, unwritten, scatter;
};
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
// The visible clusters (cull_bins.comp).
[[vk::binding(SLOT_PASS0, 0)]] StructuredBuffer<Visible_Cluster> visible : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<uint> visibility : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
// The detail of each Surface program by its id, metres; 0: none (render.program_details).
[[vk::binding(SLOT_PASS2, 0)]] StructuredBuffer<float> program_details : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
// The reversed depth the raster of the visibility target left.
[[vk::binding(SLOT_PASS3, 0)]] Texture2D<float> depth : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);

#include "vis_key.slang"
[[vk::binding(SLOT_PASS4, 0)]] RWStructuredBuffer<uint> entries : register(MIRAI_REGISTER(u, SLOT_PASS4), space0);
[[vk::binding(SLOT_PASS5, 0)]] Texture2D<uint> normals : register(MIRAI_REGISTER(t, SLOT_PASS5), space0);
[[vk::binding(SLOT_PASS6, 0)]] RWStructuredBuffer<uint> commands : register(MIRAI_REGISTER(u, SLOT_PASS6), space0);

[[vk::binding(SLOT_PASS7, 0)]] StructuredBuffer<uint> cull_state : register(MIRAI_REGISTER(t, SLOT_PASS7), space0);

[[vk::binding(SLOT_PASS8, 0)]] [[vk::image_format("rgba16f")]]
RWTexture2D<float4> scatter : register(MIRAI_REGISTER(u, SLOT_PASS8), space0);

void dispatch_groups(uint p, uint groups) {
    commands[3u * p] = min(groups, 65535u);
    commands[3u * p + 1u] = max(1u, (groups + 65534u) / 65535u);
    commands[3u * p + 2u] = 1u;
}

groupshared uint first_key;
groupshared uint mixed;

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 group : SV_GroupID, uint local : SV_GroupIndex) {
    uint programs = params.programs;
    if (params.mode == 1u) {
        if (local != 0u) return;
        // Two histograms, two scatter cursors, then the base for each program.
        uint base = 5u * programs;
        bool cached = cull_state[CULL_MOVED_VERTICES] <= params.capacity;
        for (uint p = 0u; p < programs; ++p) {
            uint tiles = entries[p], pixels = entries[programs + p];
            entries[2u * programs + p] = base;
            entries[3u * programs + p] = base + tiles;
            entries[4u * programs + p] = base;
            base += tiles + pixels;
            uint groups = tiles + (pixels + 63u) / 64u;
            dispatch_groups(p, groups);
            if (params.capacity != 0u) {
                dispatch_groups(programs + p, cached ? groups : 0u);
                dispatch_groups(2u * programs + p, cached ? 0u : groups);
            }
        }
        return;
    }
    uint2 pixel = group.xy * 8u + uint2(local & 7u, local >> 3u);
    bool inside = all(pixel < uint2(frame.resolution));
    uint id = inside ? visibility.Load(int3(pixel, 0)) : 0u;
    uint key = !inside ? INVALID : id != 0u ? visibility_key(int2(pixel), id) : 0u;
    if (params.unwritten != 0u && id != 0u && normals.Load(int3(pixel, 0)) != params.unwritten)
        key = programs - 1u;
    // A raster extension won depth but has no cluster. Empty depth is still sky.
    if (params.external != 0u && inside && id == 0u && depth.Load(int3(pixel, 0)) > 0.0)
        key = programs - 1u;
    // The import writes its own scattering samples. Keep the separable
    // filter from reading the preceding shot at every other coordinate.
    if (params.scatter != 0u && params.mode == 2u && inside && key != programs - 1u)
        scatter[pixel] = float4(0.0, 0.0, 0.0, -1.0);
    // Keep all lanes active through the prefix. Even the first lane can
    // belong to the sky, or a program already counted.
    if (key >= programs) key = INVALID;
    if (local == 0u) {
        first_key = key;
        mixed = 0u;
    }
    GroupMemoryBarrierWithGroupSync();
    if (key != first_key) InterlockedOr(mixed, 1u);
    GroupMemoryBarrierWithGroupSync();
    uint cursor = params.mode == 0u ? 0u : 2u * programs;
    if (mixed == 0u) {
        if (local == 0u && key != INVALID) {
            uint at;
            InterlockedAdd(entries[cursor + key], 1u, at);
            if (params.mode != 0u) entries[at] = pixel.x | (pixel.y << 14u);
        }
        return;
    }
    for (;;) {
        uint lead = WaveActiveMin(key);
        if (lead == INVALID) break;
        bool mine = key == lead;
        uint count = WaveActiveCountBits(mine);
        uint start = 0u;
        if (WaveIsFirstLane())
            InterlockedAdd(entries[cursor + programs + lead], count, start);
        uint at = WaveReadLaneFirst(start) + WavePrefixCountBits(mine);
        if (mine && params.mode != 0u) entries[at] = pixel.x | (pixel.y << 14u);
        if (mine) key = INVALID;
    }
}
