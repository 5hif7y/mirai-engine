#include "native.slang"
// A level of the bloom is its level of the chain down with the one below it,
// wider, added through a tent of 3x3 of its texels: the first level ends with
// every level added. The chain down stays as it is for the passes after.
// Amortize the one-texel border of the last upsample.
#define LENS_TILE 16
#include "lens.slang"

[[vk::binding(SLOT_PASS0, 0)]] Texture2D<float4> chain : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> level : register(MIRAI_REGISTER(u, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] Texture2D<float4> down : register(MIRAI_REGISTER(t, SLOT_PASS2), space0); // this level of the chain down

float3 lens_up(int2 p) {
    float2 uv = (float2(p) + 0.5) * lens.target.zw;
    return down.Load(int3(p, 0)).rgb + lens_bloom_tent(chain, uv);
}

// Apply the final 1:2:1 tent at the texels the lens will interpolate.
// The one-texel border lets adjacent groups finish without another pass.
#define PITCH (MIRAI_GROUP_X + 2)
groupshared float3 spread[PITCH * (MIRAI_GROUP_Y + 2)];

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID, uint3 local : SV_GroupThreadID, uint lane : SV_GroupIndex) {
    int2 p = int2(id.xy);
    int2 size = int2(lens.target.xy);
    if (lens.level.x != 0u) {
        if (all(p < size)) level[p] = float4(lens_up(p), 1.0);
        return;
    }
    int2 first = p - int2(local.xy) - 1;
    for (uint i = lane; i < PITCH * (MIRAI_GROUP_Y + 2); i += MIRAI_GROUP_X * MIRAI_GROUP_Y) {
        int2 at = first + int2(i % PITCH, i / PITCH);
        spread[i] = lens_up(clamp(at, int2(0), size - 1));
    }
    GroupMemoryBarrierWithGroupSync();
    if (any(p >= size)) return;
    uint c = (local.y + 1) * PITCH + local.x + 1;
    float3 sum = spread[c] * 4.0;
    sum += (spread[c - 1] + spread[c + 1] + spread[c - PITCH] + spread[c + PITCH]) * 2.0;
    sum += spread[c - PITCH - 1] + spread[c - PITCH + 1] + spread[c + PITCH - 1] + spread[c + PITCH + 1];
    level[p] = float4(sum * (1.0 / 16.0), 1.0);
}
