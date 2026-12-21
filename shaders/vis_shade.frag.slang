#include "native.slang"
//! per surface program =opaque
//! specialize
#define MIRAI_QUAD_PROGRAM
#define MIRAI_VIS_SHADE
#define MIRAI_VIS_LIT false
#define MIRAI_VIS_DIRECTIONAL false
#define MIRAI_MATERIAL_NO_LAYERS false
#define MIRAI_SIMPLE_INPUTS false
#define MIRAI_DECALS (params.decals != 0u)
#include "vis_surface.slang"

[shader("fragment")]
float4 main(float4 pixel : SV_Position) : SV_Target0 {
    Raster_Input input;
    Fragment f = visibility_fragment(pixel.xy, input);
    return visibility_light(f, input, int2(pixel.xy));
}
