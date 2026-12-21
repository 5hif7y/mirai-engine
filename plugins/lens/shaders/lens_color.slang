#ifndef MIRAI_LENS_COLOR
#define MIRAI_LENS_COLOR
#include "scene.slang"

// The bilinear 1:2:1 tent spans four texels per axis. At fraction f their weights
// are (1-f, 2-f, 1+f, f) / 4. Sample each pair at its weighted centre, also
// for odd mip sizes and when the lens bends the sampling position.
float3 lens_bloom_tent(Texture2D<float4> source, float2 uv) {
    float2 size = float2(texture_size(source, 0u));
    float2 at = uv * size - 0.5;
    float2 centre = floor(at) + 0.5;
    float2 f = frac(at);
    float2 left = 3.0 - 2.0 * f;
    float2 right = 1.0 + 2.0 * f;
    float2 lo = (centre - (1.0 - f) / left) / size;
    float2 hi = (centre + 1.0 + f / right) / size;
    float3 top = source.SampleLevel(linear_sampler, lo, 0.0).rgb * left.x
               + source.SampleLevel(linear_sampler, float2(hi.x, lo.y), 0.0).rgb * right.x;
    float3 bottom = source.SampleLevel(linear_sampler, float2(lo.x, hi.y), 0.0).rgb * left.x
                  + source.SampleLevel(linear_sampler, hi, 0.0).rgb * right.x;
    return (top * left.y + bottom * right.y) * (1.0 / 16.0);
}

// Where the lens takes what shows at uv from, for a color that bends by
// `bend` times as much as green.
float2 lens_bent(float2 uv, float4 optics, float4 effects, float bend) {
    float2 d = (uv - 0.5) * float2(optics.z, 1.0);
    float r2 = dot(d, d) / (0.25 * (optics.z * optics.z + 1.0));
    return 0.5 + (uv - 0.5) * (optics.w * bend * (1.0 + effects.w * r2));
}

float4 lens_color(Texture2D<float4> image, Texture2D<float4> bloom, float4 color, float2 uv, float4 effects, float4 optics) {
    float2 at = uv;
    if (effects.w != 0.0 || optics.x > 0.0) {
        at = lens_bent(uv, optics, effects, 1.0);
        color.rgb = image.SampleLevel(linear_sampler, at, 0.0).rgb;
        if (optics.x > 0.0) {
            color.r = image.SampleLevel(linear_sampler, lens_bent(uv, optics, effects, 1.0 + optics.x), 0.0).r;
            color.b = image.SampleLevel(linear_sampler, lens_bent(uv, optics, effects, 1.0 - optics.x), 0.0).b;
        }
    }
    if (effects.x > 0.0) {
        float3 spread = bloom.SampleLevel(linear_sampler, at, 0.0).rgb;
        color.rgb = lerp(color.rgb, spread / effects.y, effects.x);
    }
    if (effects.z > 0.0 && optics.y > 0.0) {
        float2 slope = (uv * 2.0 - 1.0) * float2(optics.y * optics.z, optics.y);
        float fall = 1.0 / (1.0 + dot(slope, slope));
        color.rgb *= lerp(1.0, fall * fall, effects.z);
    }
    return color;
}
#endif
