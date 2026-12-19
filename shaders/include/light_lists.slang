// Shadowless lights of each world cell. A header per cell names the first
// word of a count followed by light indices. Empty and overflowing cells
// share the two special counts at the start of the texture.
#ifndef MIRAI_LIGHT_LISTS_SLANG
#define MIRAI_LIGHT_LISTS_SLANG
#include "lighting.slang"

#define LIGHT_LIST_WALK 0xFFFFFFFFu
#define LIGHT_GRID_LIST_EMPTY 0u
#define LIGHT_GRID_LIST_WALK 1u

// The texel of word `at` of the lists.
int2 light_grid_texel(uint at) { return int2(int(at % LIGHT_GRID_LIST_WIDTH), int(at / LIGHT_GRID_LIST_WIDTH)); }

#ifndef LIGHT_LISTS_WRITTEN
[[vk::binding(SLOT_LIGHT_LISTS, 0)]] Texture2D<uint> light_lists : register(MIRAI_REGISTER(t, SLOT_LIGHT_LISTS), space0);

uint light_grid_word(uint at) { return light_lists.Load(int3(light_grid_texel(at), 0)); }

// The first word of the list of the cell of the grid of the lights that holds
// a point, of a grid whose first cell has its lowest corner at origin.xyz,
// origin.w metres a side and size cells along each axis; outside it, or
// without it, the empty list.
uint grid_lights(float3 position, float4 origin, uint3 size) {
    if (any(size == 0u) || !(origin.w > 0.0)) return LIGHT_GRID_LIST_EMPTY;
    float3 at = floor((position - origin.xyz) / origin.w);
    if (!all(at >= 0.0 && at < float3(size))) return LIGHT_GRID_LIST_EMPTY;
    uint3 c = uint3(at);
    return light_grid_word(LIGHT_GRID_LIST_HEADERS + c.x + size.x * (c.y + size.y * c.z));
}

// Each light is considered once. Cells without room for every light
// use the bounded walk, never a truncated prefix.
float3 light_list_lighting(Shading s, float known, uint first, uint share) {
    if (frame.shadowless_lights == 0u) return float3(0.0);
    uint count = light_grid_word(first);
    if (count >= LIGHT_LIST_WORDS) return shadowless_tree_lighting(s, known, share);
    float3 result = float3(0.0);
    [loop]
    for (uint i = 0u; i < count; i++) {
        uint id = light_grid_word(first + 1u + i);
        result += lamp_lighting(lights[id], s, share);
    }
    return result;
}

// The lights without shadows at a point: those of the scene from the list
// that starts at word `first` (grid_lights), and those the GPU wrote from
// their own grid (dynamic_lights_lighting).
float3 grid_lights_lighting(Shading s, float known, uint first, uint share = LIGHT_SHARE_ALL) {
    return dynamic_lights_lighting(s, share) + light_list_lighting(s, known, first, share);
}
#endif
#endif
