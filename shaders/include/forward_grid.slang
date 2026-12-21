#include "direct_grid.slang"

// Shadowed lights of a forward fragment: brightest up to min(budget, FORWARD_LIGHTS)
// from the world light_grid cell, capped at DIRECT_FEW cell entries so coarse cells never
// trigger an unbounded per-fragment scan.
#define FORWARD_LIGHTS 8u
static uint given_lights[FORWARD_LIGHTS];

uint point_light_cut(float3 position, float3 normal, uint budget, uint share) {
    budget = min(budget, FORWARD_LIGHTS);
    if (budget == 0u || frame.light_cells.w == 0u) return 0u;
    uint4 row = direct_cell(position);
    uint total = row.y + row.z;
    if (total == 0u) return 0u;
    uint limit = min(total, DIRECT_FEW);
    // When a coarse cell exceeds DIRECT_FEW entries, scan the edged `apart`
    // lights (at row.x + row.y .. row.x + row.y + row.z) before the table so
    // directional spots/rects crossing the cell are never dropped.
    uint apart = total > DIRECT_FEW ? min(row.z, limit) : 0u;
    float weights[FORWARD_LIGHTS];
    uint count = 0u;
    float worst = FLT_MAX;
    uint worst_at = 0u;
    [loop]
    for (uint i = 0u; i < limit; i++) {
        uint slot = i < apart ? (row.y + i) : (i - apart);
        uint light = light_grid[row.x + slot].x;
        float w = light_weight(light_grid[frame.light_cells.w + LIGHT_WEIGHT_ROWS * light],
            light_grid[frame.light_cells.w + LIGHT_WEIGHT_ROWS * light + 1u], position, normal);
        if (!(w > 0.0)) continue;
        if (count < budget) {
            given_lights[count] = light;
            weights[count] = w;
            if (w < worst) { worst = w; worst_at = count; }
            count++;
        } else if (w > worst) {
            given_lights[worst_at] = light;
            weights[worst_at] = w;
            worst = weights[0];
            worst_at = 0u;
            [loop]
            for (uint j = 1u; j < count; j++) {
                if (weights[j] < worst) { worst = weights[j]; worst_at = j; }
            }
        }
    }
    return count;
}

uint point_light_item(uint i) {
    return given_lights[i];
}
