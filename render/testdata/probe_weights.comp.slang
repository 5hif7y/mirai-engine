#include "native.slang"
#include "scene.slang"
#define MIRAI_GROUP_X 1
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Params { float4 weights; };
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> image : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);

[shader("compute")]
[numthreads(1, 1, 1)]
void main(uint3 id : SV_DispatchThreadID) {
    float w = params.weights[id.x];
    float open = params.weights.w;
    float4 seen = float4(0.25, 0.5, 0.75, 1.0) * w;
    image[id.xy] = probe_weighted_root(float4(1.0), seen, 1.0, w, open);
}
