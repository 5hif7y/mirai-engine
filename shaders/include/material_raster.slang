// Shared raster material sampling and specular antialiasing, also used by UI previews.
#ifndef MIRAI_MATERIAL_RASTER_SLANG
#define MIRAI_MATERIAL_RASTER_SLANG
#define MATERIAL_RASTER
#include "scene.slang"

// Compute uses the triangle gradients. Fragment programs evaluate whole quads.
float specular_antialiasing(float3 n, float roughness) {
#ifdef MIRAI_INDEPENDENT_PIXELS
    float3 dx = material_normal_gradients[0], dy = material_normal_gradients[1];
#else
    float3 dx = ddx(n);
    float3 dy = ddy(n);
#endif
    return roughness_widened(roughness, 0.25 * (dot(dx, dx) + dot(dy, dy)));
}

#endif
