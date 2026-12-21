// Per-point dispatches share the same receiver inputs and ray budget.
struct Params_Block {
    uint samples;
    float sun_radius;
    uint scale;
    uint rays;
    uint traced;
    uint geometry;
    uint pad0;
    uint pad1;
};
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<float4> g_depth : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
#define VIS_ID_SLOT SLOT_PASS0
#define VIS_CLUSTERS_SLOT SLOT_PASS8
#define VIS_IDS_VALID (params.geometry != 0u)
#include "vis_geometry.slang"
