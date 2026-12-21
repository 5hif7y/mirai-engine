#include "gbuffer.slang"
[[vk::binding(NORMAL_SLOT, 0)]] Texture2D<uint> screen_normals
    : register(MIRAI_REGISTER(t, NORMAL_SLOT), space0);
float3 screen_normal(int2 p) { return gbuffer_normal_unpack(screen_normals.Load(int3(p, 0))); }
