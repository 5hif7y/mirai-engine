#include "native.slang"
//! per surface program mesh
// Raster extensions write the shared surface layout and clear the triangle ID.
// It reports the levels it samples of each texture (texture_feedback in scene.slang).
#define MIRAI_TEXTURE_FEEDBACK
#define MIRAI_EXTERNAL_SURFACE
#include "gbuffer_output.slang"

[shader("fragment")]
Stage_Output main(Raster_Input input, float4 pixel_position : SV_Position, bool front_facing : SV_IsFrontFace) {
    input = raster_facing(input, front_facing);
    if ((input.in_flags & RASTER_FLAG_FADING) != 0u && fade_pixel_left(uint2(pixel_position.xy), float(input.in_flags >> RASTER_FADE_SHIFT) / 65535.0)) discard;
    Fragment f = fragment_evaluate(input);
    // Blended surfaces are drawn after the scene is lit; the holes of a masked one show what is behind.
    if (!material_covers(f.material, f.values.alpha)) discard;
    return gbuffer_output(input, f);
}
