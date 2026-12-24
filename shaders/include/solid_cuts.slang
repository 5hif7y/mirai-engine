#ifndef MIRAI_SOLID_CUTS
#define MIRAI_SOLID_CUTS
#include "shape_interval.slang"

// render.Solid_Cuts. Each dry room by the box it fills some of.
struct Solid_Cuts {
    uint count; uint pad0; uint pad1; uint pad2;
    float4 boxes[8][3];
    float4 rooms[8]; // x what it fills of its box (MEDIA_*), y the height its air starts at; zw 0
};

bool solid_cut_contains(Solid_Cuts cuts, float3 p) {
    for (uint i = 0u; i < cuts.count; i++)
        if (p.y >= cuts.rooms[i].y && boxed_holds(cuts.rooms[i].x, cuts.boxes[i], p)) return true;
    return false;
}

// Metres to the first wall along a ray starting inside the box.
float glass_box_exit(float3 origin, float3 direction, float3 low, float3 high) {
    return max(box_interval(origin - 0.5 * (low + high), direction, 0.5 * (high - low)).y, 0.0);
}

Ray_Gap solid_gap(Solid_Cuts cuts, float3 origin, float3 direction, float start, float end) {
    Ray_Gap gap = (Ray_Gap)0;
    for (uint i = 0u; i < cuts.count; i++) {
        float2 span = boxed_interval(cuts.rooms[i].x, cuts.boxes[i], origin, direction);
        gap_add(gap, interval_above(span, cuts.rooms[i].y, origin.y, direction.y), start, end);
    }
    return gap;
}
#endif
