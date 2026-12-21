#include "native.slang"
//! per surface program =opaque
//! specialize
// Lit views need neither debug outputs nor subsurface diffusion.
// Simple rows allow coat and unlit. Simple programs also have plain vertex inputs.
//! constant lit MIRAI_VIS_LIT
//! constant simple MIRAI_VIS_SIMPLE
//! constant unshadowed MIRAI_VIS_UNSHADOWED
//! constant directional MIRAI_VIS_DIRECTIONAL
//! constant decals MIRAI_DECALS
//! constant listed MIRAI_VIS_LISTED
//! constant dry MIRAI_DRY_VIEW
//! constant unlayered MIRAI_MATERIAL_NO_LAYERS
// Two bits cover all four modes. Only the sampled mode reads direct points.
#define MIRAI_VIS_UNSAMPLED (MIRAI_VIS_DIRECTIONAL || MIRAI_VIS_LISTED)
#define MIRAI_NO_LOCAL_LIGHTS (MIRAI_VIS_DIRECTIONAL && !MIRAI_VIS_LISTED)
#define MIRAI_LIGHTS_COMPACT (MIRAI_VIS_DIRECTIONAL && MIRAI_VIS_LISTED)
// Each lane shades one pixel. The cook omits this stage for programs
// which need neighboring lanes to take derivatives.
#define MIRAI_INDEPENDENT_PIXELS
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1
#define MIRAI_VIS_SHADE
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
        image_out[pixel] = visibility_background(int2(pixel));
        return;
    }
#endif
    Raster_Input input;
    Fragment f = visibility_surface(own, float2(pixel) + 0.5, true, input);
    image_out[pixel] = visibility_light(f, input, int2(pixel));
}
