#include "native.slang"
#include "common.slang"
#include "cloth_common.slang"
// XPBD cloth post-solve pass: unilateral tether to nearest pinned particle,
// max-distance backstop around the live reference pose, bone-attached GPU
// sphere/capsule collider projection (reading skin_joints directly), and
// substep velocity derivation.
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Cloth_Collide_Params {
    uint particle_base;
    uint particle_count;
    uint collider_count;
    uint joint_first;
    uint joint_count;
    uint flags; // bit 0 = final substep of frame
    float sub_dt;
    float substep_frac;
    float collision_margin;
    float pad0;
    float pad1;
    float pad2;
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Cloth_Collide_Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] RWStructuredBuffer<Cloth_Particle> particles : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] StructuredBuffer<Cloth_Collider> colliders : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] StructuredBuffer<Skin_Joint> skin_joints : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);

float3 skin_xform(Skin_Joint j, float3 p) {
    return float3(
        dot(j.current[0].xyz, p) + j.current[0].w,
        dot(j.current[1].xyz, p) + j.current[1].w,
        dot(j.current[2].xyz, p) + j.current[2].w
    );
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (id.x >= params.particle_count) return;
    uint idx = params.particle_base + id.x;
    Cloth_Particle pt = particles[idx];
    bool is_last = (params.flags & 1u) != 0u;

    float inv_mass = pt.pos_inv_mass.w;
    if (inv_mass > 0.0) {
        float3 pos = pt.pos_inv_mass.xyz;
        float3 prev_pos = pt.prev_pos_max_dist.xyz;

        // 1. Unilateral tether constraint to nearest pinned anchor particle.
        uint anchor = asuint(pt.curr_ref_anchor.w);
        float tether_len = pt.vel_tether_len.w;
        if (anchor != INVALID && tether_len > 0.0) {
            float3 anchor_p = particles[params.particle_base + anchor].pos_inv_mass.xyz;
            float3 d = pos - anchor_p;
            float dist = length(d);
            if (dist > tether_len) {
                pos = anchor_p + d * (tether_len / dist);
            }
        }

        // 2. Max-distance backstop from live skinned/rest reference pose.
        float max_dist = pt.prev_pos_max_dist.w;
        if (max_dist > 0.0) {
            float3 sub_ref = lerp(pt.prev_ref_vert.xyz, pt.curr_ref_anchor.xyz, params.substep_frac);
            float3 d = pos - sub_ref;
            float dist = length(d);
            if (dist > max_dist) {
                pos = sub_ref + d * (max_dist / dist);
            }
        }

        // 3. Bone-attached and static sphere/capsule collider projection.
        for (uint c = 0u; c < params.collider_count; ++c) {
            Cloth_Collider col = colliders[c];
            float3 a = col.point_a;
            float3 b = col.point_b;
            if (col.bone >= 0 && uint(col.bone) < params.joint_count) {
                Skin_Joint j = skin_joints[params.joint_first + uint(col.bone)];
                a = skin_xform(j, a);
                if (col.kind != 0u) b = skin_xform(j, b);
            }
            float3 closest = a;
            if (col.kind != 0u) {
                float3 ab = b - a;
                float ab2 = dot(ab, ab);
                float t = ab2 > 1e-8 ? saturate(dot(pos - a, ab) / ab2) : 0.0;
                closest = a + ab * t;
            }
            float r = col.radius + params.collision_margin;
            float3 diff = pos - closest;
            float dist = length(diff);
            if (dist < r) {
                float3 n = dist > 1e-6 ? diff / dist : float3(0.0, 1.0, 0.0);
                pos = closest + n * r;
                if (col.friction > 0.0) {
                    float3 disp = pos - prev_pos;
                    float3 tang = disp - n * dot(disp, n);
                    prev_pos += tang * saturate(col.friction);
                }
            }
        }

        // 4. Derive substep velocity with stability speed cap.
        float3 vel = params.sub_dt > 1e-6 ? (pos - prev_pos) / params.sub_dt : float3(0.0);
        float speed2 = dot(vel, vel);
        const float MAX_SPEED = 40.0;
        if (speed2 > MAX_SPEED * MAX_SPEED) {
            vel *= MAX_SPEED * rsqrt(speed2);
        }
        particles[idx].pos_inv_mass.xyz = pos;
        particles[idx].vel_tether_len.xyz = vel;
    }

    if (is_last) {
        particles[idx].prev_ref_vert.xyz = pt.curr_ref_anchor.xyz;
    }
}
