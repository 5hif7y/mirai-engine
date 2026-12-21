// Surface information for lighting points before any material program runs.
// A neighbour of the same triangle gives its exact plane from raster depth.
// Across a triangle edge prefer the nearest depth on this side of the opening.
#ifndef MIRAI_VIS_GEOMETRY_SLANG
#define MIRAI_VIS_GEOMETRY_SLANG
#include "pixel.slang"
#ifdef VIS_ID_SLOT
#include "visibility.slang"
[[vk::binding(VIS_ID_SLOT, 0)]] Texture2D<uint> vis_ids : register(MIRAI_REGISTER(t, VIS_ID_SLOT), space0);
[[vk::binding(VIS_CLUSTERS_SLOT, 0)]] StructuredBuffer<Visible_Cluster> vis_clusters : register(MIRAI_REGISTER(t, VIS_CLUSTERS_SLOT), space0);
#endif

uint vis_geometry_id(int2 p) {
#ifdef VIS_ID_SLOT
    if (VIS_IDS_VALID) return vis_ids.Load(int3(p, 0));
#endif
    return 0u;
}

uint vis_geometry_row(uint id) {
#ifdef VIS_CLUSTERS_SLOT
    if (id != 0u) return vis_clusters[visibility_entry(id)].material;
#endif
    return INVALID;
}

uint vis_geometry_material(int2 p) {
    return vis_geometry_row(vis_geometry_id(p));
}

// Both the eye origin and ray vary linearly with screen coordinates. Keep the
// centre ray and the per-pixel increments fixed across all taps of a point.
struct Vis_Geometry_Steps {
    float3 ray;
    float3 eye_dx, eye_dy;
    float3 ray_dx, ray_dy;
};

Vis_Geometry_Steps vis_geometry_steps(int2 p) {
    Vis_Geometry_Steps steps;
    steps.ray = view_ray((float2(p) + 0.5) * frame.inv_resolution);
    steps.eye_dx = frame.eye_du.xyz * frame.inv_resolution.x;
    steps.eye_dy = frame.eye_dv.xyz * frame.inv_resolution.y;
    steps.ray_dx = frame.ray_du.xyz * frame.inv_resolution.x;
    steps.ray_dy = frame.ray_dv.xyz * frame.inv_resolution.y;
    return steps;
}

// Subtract before projecting to keep small offsets accurate far from the origin.
float3 vis_geometry_offset(int2 p, float depth, float3 position, int2 tap, float d, int2 eye,
                           Vis_Geometry_Steps steps) {
#ifdef MIRAI_NESTED_VIEWS
    if (depth_nested(depth)) {
        return pixel_at(eye, (float2(tap) + 0.5) * frame.inv_resolution, d).position - position;
    }
#endif
    float2 offset = float2(tap - p);
    return steps.ray * (d - depth)
        + (steps.eye_dx + steps.ray_dx * d) * offset.x
        + (steps.eye_dy + steps.ray_dy * d) * offset.y;
}

float3 vis_geometry_offset(int2 p, float depth, float3 position, int2 tap, float d, int2 eye) {
    return vis_geometry_offset(p, depth, position, tap, d, eye, vis_geometry_steps(p));
}

float3 vis_geometry_axis(int2 p, float depth, float3 position, uint id, int2 axis,
                         Vis_Geometry_Steps steps) {
    int2 last = int2(frame.resolution) - 1;
    int2 b = min(p + axis, last);
    float db = opaque_depth_at(g_depth, b);
    float meters = depth_distance(depth);
    float right = all(b == p) || depth_empty(db) || !depth_same_side(db, depth)
        ? FLT_MAX : abs(depth_distance(db) - meters);
    if (id != 0u && right > 0.0 && right < FLT_MAX && vis_geometry_id(b) == id) right = 0.0;
    int2 tap = b;
    float d = db;
    bool before = false;
    // The forward neighbour wins ties. An exact match needs no opposite tap.
    if (right > 0.0) {
        int2 a = max(p - axis, 0);
        float da = opaque_depth_at(g_depth, a);
        float left = all(a == p) || depth_empty(da) || !depth_same_side(da, depth)
            ? FLT_MAX : abs(depth_distance(da) - meters);
        if (id != 0u && left > 0.0 && left < FLT_MAX && vis_geometry_id(a) == id) left = 0.0;
        float width = frame.footprint.x + frame.footprint.y * meters;
        if (min(left, right) > 8.0 * width) {
            // A silhouette narrower than a pixel has no reliable slope on this axis.
            tap = p + axis;
            d = depth;
        } else if (left < right) {
            before = true;
            tap = a;
            d = da;
        }
    }
    float3 delta = vis_geometry_offset(p, depth, position, tap, d, p, steps);
    return before ? -delta : delta;
}

float3 vis_geometry_plane(int2 p, float depth, Pixel pixel, uint id) {
    Vis_Geometry_Steps steps = vis_geometry_steps(p);
    float3 dx = vis_geometry_axis(p, depth, pixel.position, id, int2(1, 0), steps);
    float3 dy = vis_geometry_axis(p, depth, pixel.position, id, int2(0, 1), steps);
    float3 n = cross(dy, dx);
    float n2 = dot(n, n);
    if (n2 < 1e-24) return -pixel.view;
    return (dot(n, pixel.view) > 0.0 ? -n : n) * rsqrt(n2);
}

float3 vis_geometry_normal(int2 p, float depth, Pixel pixel, out uint material) {
    uint id = vis_geometry_id(p);
    material = vis_geometry_row(id);
    return vis_geometry_plane(p, depth, pixel, id);
}
#endif
