#ifndef MIRAI_CLOTH_COMMON_SLANG
#define MIRAI_CLOTH_COMMON_SLANG

#define CLOTH_FLUID_MAX 8u

// 80 bytes per simulated particle.
struct Cloth_Particle {
    float4 pos_inv_mass;      // xyz = simulated position (object space), w = inv_mass (0 = pinned)
    float4 prev_pos_max_dist; // xyz = substep start position, w = max_distance from reference (0 = off)
    float4 vel_tether_len;    // xyz = velocity (object space), w = max tether length (0 = off)
    float4 prev_ref_vert;     // xyz = previous frame reference position, w = asfloat(ref_vertex_index)
    float4 curr_ref_anchor;   // xyz = current frame reference position, w = asfloat(tether_anchor_particle)
};

// 16 bytes per graph-colored distance or bending constraint.
struct Cloth_Constraint {
    uint a;
    uint b;
    float rest_len;
    uint pad;
};

// 16 bytes per proxy simulation triangle (welded particle indices).
struct Cloth_Proxy_Tri {
    uint p0;
    uint p1;
    uint p2;
    uint pad;
};

// 16 bytes per render vertex bound barycentrically to a proxy triangle.
struct Cloth_Proxy_Bind {
    uint tri;
    float bary_u;
    float bary_v;
    float normal_offset;
};

// 48 bytes per sphere or capsule collider (optional GPU bone attachment).
struct Cloth_Collider {
    float3 point_a; // in object space; of a bone, where the mesh has it at bind: what its Skin_Joint moves
    float radius;
    float3 point_b;
    int bone;      // joint index in entity's skinned Pose_Slot; < 0 for object-space static
    uint kind;     // 0 = sphere, 1 = capsule
    float friction;
    uint pad0;
    uint pad1;
};

// 80 bytes per fluid region (plane or oriented box, wet or dry).
struct Cloth_Fluid_Region {
    float4 inv_row0;
    float4 inv_row1;
    float4 inv_row2;
    float4 extents;   // xyz box half-extents
    float4 origin_y;  // w = plane surface Y
    uint kind;        // 0 = plane, 1 = box
    uint dry;         // 0 = fluid (wet), 1 = dry box
    uint pad0;
    uint pad1;
};

struct Cloth_Fluid_Env {
    uint count;
    uint pad0;
    uint pad1;
    uint pad2;
    Cloth_Fluid_Region regions[CLOTH_FLUID_MAX];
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
