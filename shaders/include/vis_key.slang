// Fragment and compute shading use the same distance fade.
uint visibility_key(int2 at, uint id) {
    uint program = visible_program_id(visible[visibility_entry(id)].program);
    float detail = params.detailed != 0u && program != 0u ? program_details[program] : 0.0;
    if (detail > 0.0) {
        float distance = abs(opaque_depth_at(g_depth, at));
        float span = frame.footprint.x + frame.footprint.y * distance;
        if (fade_pixel_left(uint2(at), saturate(span / detail - 1.0))) program = 0u;
    }
    return program;
}
