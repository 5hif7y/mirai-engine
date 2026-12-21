#include "native.slang"
// What the lens does to the whole image, in one pass: the radial distortion
// (each place of the image shows what the lens bends to it, scaled so that
// the image still fills the view), with red farther from the center than
// green and blue nearer by the chromatic aberration; the bloom over it, the
// mean of every level, taken by its share; and the natural falloff towards
// the corners, cos^4 of the angle off the axis, by the vignette.
#include "lens.slang"

[[vk::binding(SLOT_PASS0, 0)]] Texture2D<float4> image : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> result : register(MIRAI_REGISTER(u, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] Texture2D<float4> bloom : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    int2 p = int2(id.xy);
    if (any(p >= int2(lens.image.xy))) return;
    float2 uv = (float2(p) + 0.5) * lens.image.zw;
    float4 color = image.Load(int3(p, 0));
    result[p] = lens_color(image, bloom, color, uv, lens.effects, lens.optics);
}
