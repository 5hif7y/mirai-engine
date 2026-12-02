#ifndef MIRAI_HAIR_COMMON_SLANG
#define MIRAI_HAIR_COMMON_SLANG

#define HAIR_MAX_POINTS_PER_STRAND 32u
#define HAIR_COLLIDERS_MAX 16u

// 32 bytes per strand root binding to a live scalp mesh triangle.
struct Hair_Root {
    uint primitive;       // (cluster_ordinal << PRIMITIVE_TRIANGLE_BITS) | local_triangle
    float bary_u;         // barycentric weight for corner B (corner A = 1 - u - v)
    float bary_v;         // barycentric weight for corner C
    float normal_offset;  // offset along live triangle normal (m)
    uint point_first;     // index of point 0 in hair_points buffer
    uint point_count;     // number of control points along this strand (2..32)
    float root_width;     // ribbon width at root (m)
    float tip_width;      // ribbon width at tip (m)
};

// 64 bytes per strand control point.
struct Hair_Point {
    float4 pos_seg_len;    // xyz = simulated position (object space), w = rest segment length from k-1
    float4 vel_bend_len;   // xyz = velocity (object space), w = rest 2-hop bend length from k-2
    float4 rest_local;     // xyz = rest offset in scalp triangle TBN frame, w = stiffness weight [0..1]
    float4 prev_root_dir;  // strand point 0: xyz = previous frame root pos; others: xyz = live scalp tangent, which the ribbon lies across
};

// 48 bytes per sphere or capsule collider (optional GPU bone attachment).
struct Hair_Collider {
    float3 point_a; // in object space; of a bone, where the scalp mesh has it at bind: what its Skin_Joint moves
    float radius;
    float3 point_b;
    int bone;      // joint index in scalp's skinned Pose_Slot; < 0 for object-space static
    uint kind;     // 0 = sphere, 1 = capsule
    float friction;
    uint pad0;
    uint pad1;
};

struct Skin_Joint {
    float4 current[3];
    float4 previous[3];
};

// Where a joint has a point of the mesh at bind, `frac` of the way from the frame before to this one.
float3 joint_point(Skin_Joint j, float3 p, float frac) {
    float3 before = float3(dot(j.previous[0].xyz, p) + j.previous[0].w, dot(j.previous[1].xyz, p) + j.previous[1].w, dot(j.previous[2].xyz, p) + j.previous[2].w);
    float3 now = float3(dot(j.current[0].xyz, p) + j.current[0].w, dot(j.current[1].xyz, p) + j.current[1].w, dot(j.current[2].xyz, p) + j.current[2].w);
    return lerp(before, now, frac);
}

bool finite3(float3 v) { return !(any(isnan(v)) || any(isinf(v))); }

#endif
