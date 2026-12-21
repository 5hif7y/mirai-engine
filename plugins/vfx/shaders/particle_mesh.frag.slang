#include "native.slang"
//! per surface program mesh
//! variant motion FORWARD_MOTION=1
//! variant normal FORWARD_NORMAL=1
//! variant motion_normal FORWARD_MOTION=1 FORWARD_NORMAL=1
#define MIRAI_TEXTURE_FEEDBACK
#include "forward_opaque.slang"
#include "raster.slang"

[shader("fragment")]
Forward_Output main(Raster_Input input, float4 pixel : SV_Position, bool front : SV_IsFrontFace) {
    input = raster_facing(input, front);
    Fragment f = fragment_evaluate(input);
    if (!material_covers(f.material, f.values.alpha)) discard;
    float2 motion = float2(0.0);
#ifdef FORWARD_MOTION
    motion = visibility_motion(input.in_clip, input.in_prev_clip);
#endif
    return forward_opaque(surface_pixel(f.values, f.normal), pixel.xy,
                          input.in_world, input.in_world, motion);
}
