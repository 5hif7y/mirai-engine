#include "native.slang"
//! per surface program =opaque
//! specialize
// Lit views need neither debug outputs nor subsurface diffusion.
//! constant lit MIRAI_VIS_LIT
//! constant unshadowed MIRAI_VIS_LIGHT_FAST
//! constant directional MIRAI_VIS_DIRECTIONAL
//! constant decals MIRAI_DECALS
//! constant listed MIRAI_VIS_LISTED
//! constant dry MIRAI_DRY_VIEW
//! constant unlayered MIRAI_MATERIAL_NO_LAYERS
// Coat and unlit only. Program bins also require simple vertex and row inputs.
//! constant simple MIRAI_VIS_SIMPLE
#define MIRAI_INDEPENDENT_PIXELS
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1
#define MIRAI_VIS_SHADE
#define MIRAI_TEXTURE_FEEDBACK
#define MATERIAL_GRADIENTS
#define MIRAI_BATCHES
// The local lights of a bin (render.Visibility_Lights). Directional: none, or
// with listed the few lamps of a scene without shadowed ones. Listed: each that
// reaches the pixel by itself. Neither: the walk of the tree, whose held groups
// (light_walk) cost every thread their private memory.
// Directional bins may still read the sun and temporal marks of the points.
#define MIRAI_VIS_UNSAMPLED MIRAI_VIS_DIRECTIONAL
#define MIRAI_NO_LOCAL_LIGHTS (MIRAI_VIS_DIRECTIONAL && !MIRAI_VIS_LISTED)
// In directional bins the third bit skips sun shadows. In the others it skips shapes.
#define MIRAI_VIS_UNSHADOWED (MIRAI_VIS_DIRECTIONAL && MIRAI_VIS_LIGHT_FAST)
#define MIRAI_LIGHTS_UNSHAPED (MIRAI_VIS_DIRECTIONAL || MIRAI_VIS_LIGHT_FAST)
#include "raster.slang"
#include "vis_lighting.slang"
#ifdef MIRAI_HAS_SURFACE_PROGRAM
#define MIRAI_SIMPLE_INPUTS MIRAI_VIS_SIMPLE
#else
#define MIRAI_SIMPLE_INPUTS false
#endif
#include "vis_surface.slang"

#define VIS_BIN_SLOT SLOT_PASS3
#include "vis_work.slang"
[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 group : SV_GroupID, uint lane : SV_GroupIndex) {
    uint2 pixel;
    if (!visibility_pixel(group, lane, pixel)) return;
    uint own = visibility.Load(int3(pixel, 0));
#ifndef MIRAI_HAS_SURFACE_PROGRAM
    if (own == 0u) {
        if (params.output >= 2u) { normal_out[pixel] = 0u; return; }
        image_out[pixel] = visibility_background(int2(pixel));
        return;
    }
#endif
    Raster_Input input;
    float3 plane;
    Fragment f = visibility_surface(own, float2(pixel) + 0.5, input, plane);
    if (params.output >= 2u) {
        // Visibility_Output: simulation reads roughness, other readers see material flags.
        uint flags = params.output == 2u ? gbuffer_unorm(f.values.roughness, 8u)
                                        : surface_pixel(f.values, f.normal).bits;
        normal_out[pixel] = gbuffer_normal_pack(f.normal, flags);
        return;
    }
    image_out[pixel] = visibility_light(f, input, plane, int2(pixel));
}
