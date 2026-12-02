#include "native.slang"
#include "common.slang"
#include "cloth_common.slang"
// XPBD cloth post-solve pass: unilateral tether to nearest pinned particle,
// max-distance limit around the live reference pose, the backstop sphere
// behind it, bone-attached GPU sphere/capsule collider projection (reading
// skin_joints directly), and substep velocity derivation.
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
    uint reference_word;     // the posed vertices the cloth follows: their normals aim the backstop
    float backstop_radius;   // metres; 0: no backstop
    float backstop_distance; // metres from the reference surface to the sphere, along its normal inward
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Cloth_Collide_Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] RWStructuredBuffer<Cloth_Particle> particles : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] StructuredBuffer<Cloth_Collider> colliders : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] StructuredBuffer<Skin_Joint> skin_joints : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_VERTICES, 0)]] StructuredBuffer<uint> vertex_words : register(MIRAI_REGISTER(t, SLOT_VERTICES), space0);
#include "posed.slang"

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

        // 2. Max distance from the live skinned/rest reference pose.
        float3 sub_ref = lerp(pt.prev_ref_vert.xyz, pt.curr_ref_anchor.xyz, params.substep_frac);
        float max_dist = pt.prev_pos_max_dist.w;
        if (max_dist > 0.0) {
            float3 d = pos - sub_ref;
            float dist = length(d);
            if (dist > max_dist) {
                pos = sub_ref + d * (max_dist / dist);
            }
        }

        // Backstop: a sphere behind the reference surface, along its live normal, the cloth stays out
        // of. It stands for the body under it where no collider does.
        if (params.backstop_radius > 0.0) {
            float3 inward = -unpack_normal(posed_load(params.reference_word, asuint(pt.prev_ref_vert.w)).normal);
            float3 center = sub_ref + inward * (params.backstop_distance + params.backstop_radius);
            float3 d = pos - center;
            float dist = length(d);
            if (dist < params.backstop_radius) {
                pos = center + (dist > 1e-6 ? d / dist : -inward) * params.backstop_radius;
            }
        }

        // 3. Bone-attached and static sphere/capsule collider projection.
        for (uint c = 0u; c < params.collider_count; ++c) {
            Cloth_Collider col = colliders[c];
            float3 a = col.point_a;
            float3 b = col.point_b;
            if (col.bone >= 0 && uint(col.bone) < params.joint_count) {
                // Where its bone has it at this substep: one taken where the frame ends would sweep
                // through cloth the substeps before have not moved yet.
                Skin_Joint j = skin_joints[params.joint_first + uint(col.bone)];
                a = joint_point(j, a, params.substep_frac);
                if (col.kind != 0u) b = joint_point(j, b, params.substep_frac);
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
        if (!finite3(pos)) pos = sub_ref;
        float3 vel = params.sub_dt > 1e-6 && finite3(prev_pos) ? (pos - prev_pos) / params.sub_dt : float3(0.0);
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
