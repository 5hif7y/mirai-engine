#ifndef WATER_RIPPLE_SURFACE_SLANG
#define WATER_RIPPLE_SURFACE_SLANG
// The ripples the bodies make (physics.fluid_ripples) as surface programs read them: `map` the texture of their
// heights (in r, RIPPLE_CELLS a side, row by row from the lowest cell of their grid) and `corner` a 3 x 1
// texture of that lowest cell of the world (x and z as i32) and the metres of a cell (f32); 0xffffffff none.
// water.ripples_record writes both each frame.

static const int WATER_RIPPLE_SIDE = 64; // physics.RIPPLE_CELLS

// An i32 of four RGBA8 bytes (water.ripples_record writes the corner so).
int water_ripple_bytes(float4 v) {
    uint4 b = uint4(round(saturate(v) * 255.0));
    return asint(b.x | (b.y << 8u) | (b.z << 16u) | (b.w << 24u));
}

// A normal tilted by the slope of the ripples over `place` (x and z from the origin of the render, whose steps
// are `origin`), between the middles of their cells; as it is off their grid or without them.
float3 water_ripple_tilt(uint map, uint corner, int3 origin, float2 place, float3 n) {
    if (map == 0xffffffffu || corner == 0xffffffffu) return n;
    float cell = asfloat(water_ripple_bytes(mirai_sample_texture_level(corner, float2(5.0 / 6.0, 0.5), 0)));
    if (!(cell > 0)) return n;
    int2 low = int2(water_ripple_bytes(mirai_sample_texture_level(corner, float2(1.0 / 6.0, 0.5), 0)), water_ripple_bytes(mirai_sample_texture_level(corner, float2(0.5, 0.5), 0)));
    int3 whole;
    float3 part;
    origin_lattice(origin, float3(1.0 / cell), whole, part);
    float2 at = float2(whole.xz - low) + part.xz + place / cell;
    if (!(all(at > 1.0) && all(at < float(WATER_RIPPLE_SIDE) - 1.0))) return n;
    float side = float(WATER_RIPPLE_SIDE);
    float2 slope = float2(
        mirai_sample_texture_level(map, (at + float2(1, 0)) / side, 0).x - mirai_sample_texture_level(map, (at - float2(1, 0)) / side, 0).x,
        mirai_sample_texture_level(map, (at + float2(0, 1)) / side, 0).x - mirai_sample_texture_level(map, (at - float2(0, 1)) / side, 0).x) / (2.0 * cell);
    return normalize(float3(n.x - slope.x * n.y, n.y, n.z - slope.y * n.y));
}
#endif
