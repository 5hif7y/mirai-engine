#include "native.slang"
//! per surface program =opaque
//! specialize
// Early and explicit material readers use the raster extension layout.
#define MIRAI_SIMPLE_INPUTS false
#define MIRAI_DECALS (params.decals != 0u)
#include "vis_surface.slang"

[shader("fragment")]
Stage_Output main(float4 pixel : SV_Position) {
#ifndef MIRAI_HAS_SURFACE_PROGRAM
    // A portal can replace a parent surface with sky, including its motion.
    int2 p = int2(pixel.xy);
    if (params.view != 0u && pixel_view(p) == params.view && visibility.Load(int3(p, 0)) == 0u)
        return (Stage_Output)0;
#endif
    Raster_Input input;
    Fragment f;
    if (!visibility_fragment(pixel.xy, input, f)) {
        discard;
        return (Stage_Output)0;
    }
    return gbuffer_output(input, f);
}
