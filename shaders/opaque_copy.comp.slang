#include "native.slang"
// Merge a nested camera's depth into the pixels its mask owns.
// Zero is sky in both cameras.
#include "common.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1

struct Params_Block { uint2 size; uint index; uint pad; };
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] Texture2D<float> main_depth : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<float> nested_depth : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] [[vk::image_format("r8ui")]] Texture2D<uint> views : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_PASS3, 0)]] [[vk::image_format("r32f")]] RWTexture2D<float> result : register(MIRAI_REGISTER(u, SLOT_PASS3), space0);

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (any(id.xy >= params.size)) return;
    int3 p = int3(id.xy, 0);
    if (params.index == 0u) {
        float depth = main_depth.Load(p);
        if (depth > nested_depth.Load(p)) result[id.xy] = depth;
    } else if (views.Load(p) == params.index) {
        result[id.xy] = -nested_depth.Load(p);
    } else if (params.index == 1u) {
        result[id.xy] = main_depth.Load(p);
    }
}
