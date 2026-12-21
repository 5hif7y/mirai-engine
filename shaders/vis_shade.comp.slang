#include "native.slang"
//! per surface program =opaque
//! specialize
// No pose, row override, normal map, anisotropy or far surface on any live use.
//! constant lit MIRAI_VIS_LIT
//! constant simple MIRAI_SIMPLE_INPUTS
//! constant unshadowed MIRAI_VIS_UNSHADOWED
//! constant directional MIRAI_VIS_DIRECTIONAL
//! constant gathered MIRAI_VIS_GATHERED
//! constant compact MIRAI_LIGHTS_COMPACT
//! constant dry MIRAI_DRY_VIEW
//! constant unlayered MIRAI_MATERIAL_NO_LAYERS
// Each lane shades one pixel. The cook omits this stage for programs
// which need neighboring lanes to take derivatives.
#define MIRAI_INDEPENDENT_PIXELS
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1
#define MIRAI_GBUFFER_LAYERS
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
    Instance inst;
    Resolve_Point s = resolve_point(own, float2(pixel) + 0.5, inst);
    Material m = resolve_material(s.input.in_material, inst.material_values, s.given);
    texture_feedback_quiet = params.quiet != 0u;
    image_out[pixel] = resolve_shade(inst, m, s, bool2(false, false), int2(pixel));
}
