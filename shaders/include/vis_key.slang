// The row at a distance and the Surface program up close must make the same
// choice whether a depth test or a compute bin selects the program.
uint visibility_key(int2 at, uint id) {
    uint program = visible_program_id(visible[visibility_entry(id)].program);
    float detail = params.detailed != 0u && program != 0u ? program_details[program] : 0.0;
    if (detail > 0.0) {
        // The point of the pixel from the eye, which the matrices of the view take points from.
        float2 ndc = float2((float(at.x) + 0.5) * frame.inv_resolution.x * 2.0 - 1.0, 1.0 - (float(at.y) + 0.5) * frame.inv_resolution.y * 2.0);
        float4 from_eye = mul(frame.inv_view_proj, float4(ndc, depth.Load(int3(at, 0)), 1.0));
        float distance = dot(frame.camera_forward.xyz, from_eye.xyz / from_eye.w);
        float span = frame.footprint.x + frame.footprint.y * distance;
        if (fade_pixel_left(uint2(at), saturate(span / detail - 1.0))) program = 0u;
    }
    return program;
}
