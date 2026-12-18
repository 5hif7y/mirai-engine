#include "native.slang"
// The grid of the lights extensions write (dynamic_lights_lighting of
// lighting.slang), in one group, over that of the frame before last: each light
// counts the buckets of its cells, a prefix sum gives each bucket its first
// entry, each light writes its entries, and the first word of the texture turns
// to it, so the grid that was of this frame is that of the frame before.
#define MIRAI_NO_SHADOW_RAYS
#include "scene.slang"
[[vk::binding(SLOT_PASS0, 0)]] [[vk::image_format("r32ui")]] RWTexture2D<uint> out_grid : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
#define DYNAMIC_LIGHTS_WRITTEN
#include "lighting.slang"
#define MIRAI_GROUP_X 256
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1
// The lights of a thread: k, k + MIRAI_GROUP_X and so on.
#define GRID_LIGHTS (DYNAMIC_LIGHTS_MAX / MIRAI_GROUP_X)

// Two buckets a word, 16 bits each: how many entries, then where the next goes.
groupshared uint grid_buckets[DYNAMIC_LIGHT_BUCKETS / 2u];
groupshared uint grid_sums[MIRAI_GROUP_X];
groupshared uint grid_levels;

// The buckets of the cells of a sphere, each once, and its level.
uint sphere_buckets(float4 sphere, out uint level, out uint buckets[DYNAMIC_LIGHT_CELLS]) {
    level = dynamic_light_level(sphere.w);
    int3 low, high;
    dynamic_light_cells(sphere, level, low, high);
    uint count = 0u;
    for (int z = low.z; z <= high.z; z++) {
        for (int y = low.y; y <= high.y; y++) {
            for (int x = low.x; x <= high.x; x++) {
                uint bucket = dynamic_bucket(int3(x, y, z), level);
                bool again = false;
                for (uint i = 0u; i < count; i++) again = again || buckets[i] == bucket;
                if (!again) buckets[count++] = bucket;
            }
        }
    }
    return count;
}

// The grid of `count` spheres in `half`, those of the thread in `spheres`.
void grid_build(uint t, uint half, uint count, float4 spheres[GRID_LIGHTS]) {
    for (uint w = t; w < DYNAMIC_LIGHT_BUCKETS / 2u; w += MIRAI_GROUP_X) grid_buckets[w] = 0u;
    if (t == 0u) grid_levels = 0u;
    GroupMemoryBarrierWithGroupSync();
    for (uint j = 0u; j < GRID_LIGHTS; j++) {
        uint k = t + j * MIRAI_GROUP_X;
        if (k >= count) break;
        uint level;
        uint buckets[DYNAMIC_LIGHT_CELLS];
        uint cells = sphere_buckets(spheres[j], level, buckets);
        for (uint i = 0u; i < cells; i++) InterlockedAdd(grid_buckets[buckets[i] >> 1u], 1u << ((buckets[i] & 1u) * 16u));
        InterlockedOr(grid_levels, 1u << level);
        for (uint c = 0u; c < 4u; c++) out_grid[dynamic_grid_texel(DYNAMIC_GRID_SPHERES + 4u * k + c, half)] = asuint(spheres[j][c]);
    }
    GroupMemoryBarrierWithGroupSync();
    // The first entry of each bucket: the sum of those before it.
    const uint RUN = DYNAMIC_LIGHT_BUCKETS / 2u / MIRAI_GROUP_X;
    uint sum = 0u;
    for (uint i = 0u; i < RUN; i++) {
        uint pair = grid_buckets[t * RUN + i];
        sum += (pair & 0xFFFFu) + (pair >> 16u);
    }
    grid_sums[t] = sum;
    GroupMemoryBarrierWithGroupSync();
    for (uint step = 1u; step < MIRAI_GROUP_X; step <<= 1u) {
        uint less = t >= step ? grid_sums[t - step] : 0u;
        GroupMemoryBarrierWithGroupSync();
        grid_sums[t] += less;
        GroupMemoryBarrierWithGroupSync();
    }
    uint first = grid_sums[t] - sum;
    for (uint i = 0u; i < RUN; i++) {
        uint w = t * RUN + i;
        uint pair = grid_buckets[w], even = pair & 0xFFFFu, odd = pair >> 16u;
        out_grid[dynamic_grid_texel(2u * w, half)] = first | (even << 16u);
        out_grid[dynamic_grid_texel(2u * w + 1u, half)] = (first + even) | (odd << 16u);
        grid_buckets[w] = first | ((first + even) << 16u);
        first += even + odd;
    }
    GroupMemoryBarrierWithGroupSync();
    for (uint j = 0u; j < GRID_LIGHTS; j++) {
        uint k = t + j * MIRAI_GROUP_X;
        if (k >= count) break;
        uint level;
        uint buckets[DYNAMIC_LIGHT_CELLS];
        uint cells = sphere_buckets(spheres[j], level, buckets);
        for (uint i = 0u; i < cells; i++) {
            uint shift = (buckets[i] & 1u) * 16u, pair;
            InterlockedAdd(grid_buckets[buckets[i] >> 1u], 1u << shift, pair);
            out_grid[dynamic_grid_texel(DYNAMIC_GRID_ENTRIES + ((pair >> shift) & 0xFFFFu), half)] = k | (level << DYNAMIC_ENTRY_LEVEL);
        }
    }
    if (t == 0u) {
        out_grid[dynamic_grid_texel(DYNAMIC_GRID_LEVELS, half)] = grid_levels;
        out_grid[dynamic_grid_texel(DYNAMIC_GRID_COUNT, half)] = count;
    }
    GroupMemoryBarrierWithGroupSync();
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 local : SV_GroupThreadID) {
    uint t = local.x;
    uint half = dynamic_grid_half(true);
    uint count = dynamic_light_count();
    float4 spheres[GRID_LIGHTS];
    for (uint j = 0u; j < GRID_LIGHTS; j++) {
        uint k = t + j * MIRAI_GROUP_X;
        spheres[j] = k < count ? dynamic_light(k).position_range : float4(0.0);
    }
    grid_build(t, half, count, spheres);
    if (t == 0u) out_grid[int2(0, 0)] = half;
}
