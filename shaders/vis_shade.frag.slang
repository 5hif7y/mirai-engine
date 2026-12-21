#include "native.slang"
//! per surface program =opaque
//! specialize
//! constant lit MIRAI_VIS_LIT
//! constant unshadowed MIRAI_VIS_UNSHADOWED
//! constant directional MIRAI_VIS_DIRECTIONAL
//! constant decals MIRAI_DECALS
//! constant listed MIRAI_VIS_LISTED
//! constant dry MIRAI_DRY_VIEW
//! constant unlayered MIRAI_MATERIAL_NO_LAYERS
#define MIRAI_QUAD_PROGRAM
#define MIRAI_VIS_SHADE
#define MIRAI_SIMPLE_INPUTS false
#include "vis_surface.slang"

[shader("fragment")]
float4 main(float4 pixel : SV_Position) : SV_Target0 {
    Raster_Input input;
    Fragment f;
    if (!visibility_fragment(pixel.xy, input, f)) {
        discard;
        return float4(0.0);
    }
    return visibility_light(f, input, int2(pixel.xy));
}
