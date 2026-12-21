#include "native.slang"
#include "tonemap.slang"
#include "lens_color.slang"
[[vk::binding(SLOT_PASS0, 0)]] Texture2D<float4> image : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS4, 0)]] Texture2D<float4> bloom : register(MIRAI_REGISTER(t, SLOT_PASS4), space0);

[shader("fragment")]
Stage_Output main(Stage_Input input, float4 pixel_position : SV_Position) {
    float4 color = image.Load(int3(int2(pixel_position.xy), 0));
    color = lens_color(image, bloom, color, input.in_uv, params.post[0], params.post[1]);
    return tonemap(input, pixel_position, color.rgb);
}
