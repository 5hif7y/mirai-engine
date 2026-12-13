//! mirai needs nested_views
#include "native.slang"
#include "nested_face.slang"

[shader("fragment")]
Nested_Face_Output main(float4 pixel : SV_Position) {
    return nested_face_output(frame.camera_position.xyz + frame.camera_forward.xyz * 0.1, 1u);
}
