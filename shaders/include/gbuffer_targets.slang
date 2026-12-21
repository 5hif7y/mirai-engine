// One layout for raster extensions and explicit surface readers.
#ifndef MIRAI_GBUFFER_TARGETS_SLANG
#define MIRAI_GBUFFER_TARGETS_SLANG
#define GBUFFER_TARGET(n, type, name) [[vk::location(n)]] type name : SV_Target##n;
struct Stage_Output {
    GBUFFER_TARGET(0, float4, g_albedo)
    GBUFFER_TARGET(1, uint, g_normal)
    GBUFFER_TARGET(2, float3, g_emission)
    GBUFFER_TARGET(3, float2, g_details)
    GBUFFER_TARGET(4, float4, g_specular)
    GBUFFER_TARGET(5, uint4, g_layers)
    GBUFFER_TARGET(6, uint, g_instance)
    GBUFFER_TARGET(7, float2, g_motion)
#ifdef MIRAI_GBUFFER_DEPTH
    float depth : SV_Depth;
#endif
};
#undef GBUFFER_TARGET
#endif
