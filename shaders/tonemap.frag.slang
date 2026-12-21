#include "native.slang"
#include "tonemap.slang"

[[vk::binding(SLOT_PASS0, 0)]] Texture2D<float4> hdr_color : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);

[shader("fragment")]
Stage_Output main(Stage_Input input, float4 pixel_position : SV_Position) {
    float3 hdr = hdr_color.SampleLevel(linear_sampler, input.in_uv, 0.0).rgb;
    return tonemap(input, pixel_position, hdr);
}
