// What the display shows of exposed scene-linear Rec.709 (middle gray 0.18),
// encoded: Khronos PBR Neutral.
#ifndef MIRAI_DISPLAY_SLANG
#define MIRAI_DISPLAY_SLANG

float3 linear_to_srgb(float3 c) {
    return lerp(c * 12.92, 1.055 * pow(c, float3(1.0 / 2.4)) - 0.055, step(float3(0.0031308), c));
}

// Khronos PBR Neutral: the base color of a material comes out as it is up to
// its highlights, which roll off toward white.
float3 pbr_neutral(float3 color) {
    const float start = 0.8 - 0.04;
    const float desaturation = 0.15;
    float x = min(color.r, min(color.g, color.b));
    float offset = x < 0.08 ? x - 6.25 * x * x : 0.04;
    color -= offset;
    float peak = max(color.r, max(color.g, color.b));
    if (peak < start) return color;
    const float d = 1.0 - start;
    float new_peak = 1.0 - d * d / (peak + d - start);
    color *= new_peak / peak;
    float g = 1.0 - 1.0 / (desaturation * (peak - new_peak) + 1.0);
    return lerp(color, float3(new_peak, new_peak, new_peak), g);
}

// The encoded color of the display for an exposed scene-linear one.
float3 display_encode(float3 scene_linear) {
    return linear_to_srgb(saturate(pbr_neutral(max(scene_linear, 0.0))));
}

#endif
