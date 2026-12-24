// The weight of a volume at a point, as engine/volume weight: what the
// shaders that combine values by zone (wind, fog) share.
#ifndef VOLUME_SLANG
#define VOLUME_SLANG
#include <shared_constants.slang>
import base;
#include "shape_interval.slang"

// volume.Gpu_Volume.
struct Gpu_Volume {
    float4 to_local[3]; // rows: from the world to the volume, turned and moved, not scaled; of an outline, to the middle of its box
    float4 shape;       // xyz half its size along each axis, metres (of an outline, of its box; none of a plane); w its blend
    uint4 kind;         // x SHAPE_*; y 1 when it adds; of an outline z its first point, w how many
};

// A place, a way and the stretch of a ray in the space of a volume (shape_interval.slang), an outline by its box.
float3 volume_local(Gpu_Volume v, float3 p) { return transform_point(v.to_local, p); }
float2 volume_interval(Gpu_Volume v, float3 origin, float3 direction) {
    return shape_interval(v.kind.x, volume_local(v, origin), transform_vector(v.to_local, direction), v.shape.xyz);
}
// The weight of a point `depth` metres inside the border of a volume.
float volume_fade(Gpu_Volume v, float depth) {
    if (depth < 0.0) return 0.0;
    return v.shape.w > 0.0 ? min(depth / v.shape.w, 1.0) : 1.0;
}

// Where the points of the outlines a shader weighs are: x and z from the middle of the box of each.
interface IVolume_Outlines {
    float2 outline_point(uint i);
};

// volume.Gpu_Outlines: those points, two to a row.
struct Gpu_Outlines : IVolume_Outlines {
    uint4 count;
    float4 rows[VOLUME_OUTLINE_POINTS / 2];
    float2 outline_point(uint i) { float4 r = rows[i >> 1]; return (i & 1u) != 0u ? r.zw : r.xy; }
};

// How far inside the loop of an outline a place of the middle of its box is, as mm.loop_depth: below 0 outside.
float volume_loop_depth<O : IVolume_Outlines>(Gpu_Volume v, float2 p, O outlines) {
    uint first = v.kind.z, count = v.kind.w;
    bool inside = false;
    float nearest = 1e30;
    float2 a = outlines.outline_point(first + count - 1u);
    for (uint i = 0u; i < count; i++) {
        float2 b = outlines.outline_point(first + i);
        if ((a.y > p.y) != (b.y > p.y) && p.x < a.x + (b.x - a.x) * (p.y - a.y) / (b.y - a.y)) inside = !inside;
        float2 d = b - a;
        float2 off = p - a - d * saturate(dot(p - a, d) / max(dot(d, d), 1e-30));
        nearest = min(nearest, dot(off, off));
        a = b;
    }
    return inside ? sqrt(nearest) : -sqrt(nearest);
}

// 1 inside, going to 0 over its blend before its border, 0 outside: the one weight every shader that
// combines values by zone takes, as engine/volume weight. An outline is its box first: the loop is looked
// at only inside it.
float volume_weight<O : IVolume_Outlines>(Gpu_Volume v, float3 p, O outlines) {
    if (v.kind.x == SHAPE_UNBOUNDED) return 1.0;
    float3 local = volume_local(v, p);
    float depth = shape_depth(v.kind.x, local, v.shape.xyz);
    if (v.kind.x == SHAPE_OUTLINE && depth >= 0.0) depth = min(volume_loop_depth(v, local.xz, outlines), v.shape.y - abs(local.y));
    return volume_fade(v, depth);
}
// The same of a volume that is no outline.
float volume_weight(Gpu_Volume v, float3 p) {
    return v.kind.x == SHAPE_UNBOUNDED ? 1.0 : volume_fade(v, shape_depth(v.kind.x, volume_local(v, p), v.shape.xyz));
}

// value after a volume of weight w whose own value is by: replaced by it, or added.
float4 volume_mix(float4 value, float4 by, float w, Gpu_Volume v) {
    return v.kind.y != 0u ? value + by * w : lerp(value, by, w);
}

// volume.Gpu_Wind: every wind of the world in the order they apply.
struct Gpu_Wind {
    uint4 count;
    Gpu_Volume volumes[WIND_VOLUMES];
    float4 values[WIND_VOLUMES]; // xyz its velocity, m/s; w its gusts, cycles per second
    Gpu_Outlines outlines;
};

// The wind at a point: xyz its velocity, w its gusts.
float4 wind_at(Gpu_Wind wind, float3 p) {
    float4 value = float4(0.0);
    for (uint i = 0u; i < min(wind.count.x, WIND_VOLUMES); i++) {
        float w = volume_weight(wind.volumes[i], p, wind.outlines);
        if (w > 0.0) value = volume_mix(value, wind.values[i], w, wind.volumes[i]);
    }
    return value;
}

#endif
