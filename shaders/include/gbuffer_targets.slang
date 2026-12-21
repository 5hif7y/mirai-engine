// The color order is shared by visibility shading and extension geometry.
// A still view omits the velocity attachment, including its output semantic.
#ifndef MIRAI_GBUFFER_TARGETS_SLANG
#define MIRAI_GBUFFER_TARGETS_SLANG
#define GBUFFER_TARGET(n, type, name) [[vk::location(n)]] type name : SV_Target##n;
struct Stage_Output {
    GBUFFER_TARGET(0, float4, g_albedo)
    GBUFFER_TARGET(1, uint, g_normal)
    GBUFFER_TARGET(2, float3, g_emission)
    GBUFFER_TARGET(3, float2, g_details)
#ifndef MIRAI_GBUFFER_PLAIN
    GBUFFER_TARGET(4, float4, g_specular)
#endif
#ifdef MIRAI_GBUFFER_LAYERS
    GBUFFER_TARGET(5, uint4, g_layers)
#endif
#if defined(MIRAI_INSTANCE_IDS) || defined(MIRAI_EXTERNAL_SURFACE)
    // The instance index plus one, or zero for geometry drawn by an extension.
#ifdef MIRAI_GBUFFER_LAYERS
    GBUFFER_TARGET(6, uint, g_instance)
#elif defined(MIRAI_GBUFFER_PLAIN)
    GBUFFER_TARGET(4, uint, g_instance)
#else
    GBUFFER_TARGET(5, uint, g_instance)
#endif
#define GBUFFER_VELOCITY(with_ids, without_ids) GBUFFER_TARGET(with_ids, float2, g_motion)
#else
#define GBUFFER_VELOCITY(with_ids, without_ids) GBUFFER_TARGET(without_ids, float2, g_motion)
#endif
#ifndef MIRAI_STILL
#ifdef MIRAI_GBUFFER_LAYERS
    GBUFFER_VELOCITY(7, 6)
#elif defined(MIRAI_GBUFFER_PLAIN)
    GBUFFER_VELOCITY(5, 4)
#else
    GBUFFER_VELOCITY(6, 5)
#endif
#endif
#ifdef MIRAI_GBUFFER_DEPTH
    float depth : SV_Depth;
#endif
};
#undef GBUFFER_TARGET
#undef GBUFFER_VELOCITY
#endif
