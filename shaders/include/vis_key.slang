// Pending and distance-faded programs shade the same row as vis_surface.
uint visibility_key(int2 at, uint id) {
    uint word = visible[visibility_entry(id)].program;
    uint program = visible_program_id(word);
    if (params.check_ready != 0u && program != 0u) {
        uint ready = params.ready[program >> 7u][(program >> 5u) & 3u];
        if ((ready & (1u << (program & 31u))) == 0u) program = 0u;
    }
    float detail = params.detailed != 0u && program != 0u ? program_details[program] : 0.0;
    if (detail > 0.0) {
        float distance = abs(opaque_depth_at(g_depth, at));
        float span = frame.footprint.x + frame.footprint.y * distance;
        if (fade_pixel_left(uint2(at), saturate(span / detail - 1.0))) program = 0u;
    }
    if (program != 0u || params.rows == params.bins) return program;
    // The cull left the class of the row, overrides included (visible_program_word).
    uint layers = visible_layers(word);
    return layers == VISIBLE_LAYERS_NONE ? 0u : params.rows + layers - VISIBLE_LAYERS_SIMPLE;
}
