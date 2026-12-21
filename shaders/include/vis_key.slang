// Pending and distance-faded programs shade the same row as vis_surface.
uint visibility_key(int2 at, uint id) {
    Visible_Cluster v = visible[visibility_entry(id)];
    uint program = visible_program_id(v.program);
    if (params.check_ready != 0u && program != 0u) {
        uint word = params.ready[program >> 7u][(program >> 5u) & 3u];
        if ((word & (1u << (program & 31u))) == 0u) program = 0u;
    }
    float detail = params.detailed != 0u && program != 0u ? program_details[program] : 0.0;
    if (detail > 0.0) {
        float distance = abs(opaque_depth_at(g_depth, at));
        float span = frame.footprint.x + frame.footprint.y * distance;
        if (fade_pixel_left(uint2(at), saturate(span / detail - 1.0))) program = 0u;
    }
    if (program != 0u || params.rows == params.programs) return program;
    uint offset = v.program >> VISIBLE_OVERRIDE_SHIFT;
    uint layers;
    if (offset == 0u) {
        layers = materials[v.material].shared.layers;
    } else {
        // Only the layer word of the override is needed, even for a batch.
        uint block = instance_batched(v.instance) ? batch_row(batch_of(v.instance)).material_values
                                                   : instances[v.instance].material_values;
        layers = indices[block + offset + params.layer_word];
    }
    layers &= ~MATERIAL_LAYER_UNLIT;
    if (layers == 0u) return 0u;
    return params.rows + uint((layers & ~(MATERIAL_LAYER_COAT | MATERIAL_LAYER_STYLIZED)) != 0u);
}
