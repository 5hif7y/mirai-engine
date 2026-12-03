#include "native.slang"
#include "common.slang"
#include "cloth_common.slang"
// XPBD cloth post-solve pass: unilateral tether to nearest pinned particle, max-distance limit
// around the animated pose, the backstop sphere behind it, bone-attached GPU sphere and tapered
// capsule colliders (reading skin_joints directly) with Coulomb friction against their own
// motion, and substep velocity derivation.
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Cloth_Collide_Params {
    uint particle_base;
    uint particle_count;
    uint collider_count;
    uint joint_first;
    uint joint_count;
    uint flags;              // bit 0 = final substep of frame
    float sub_dt;
    float substep_frac;      // (substep + 1) / substeps
    float substep_before;    // substep / substeps
    float collision_margin;
    float max_distance;      // metres from the animated pose where its map is 1; 0: any
    float tether_scale;      // of the length along the surface to the tether anchor; 0: no tethers
    float backstop_radius;   // metres where its map is 1; 0: no backstop
    float backstop_distance; // metres from the animated surface to the sphere, along its normal inward
    float inertia_scale;
    float pad0;
    float4 frame_row0;       // from where a point of the world was in the space of the entity a substep ago to where it is now
    float4 frame_row1;
    float4 frame_row2;
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Cloth_Collide_Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] RWStructuredBuffer<Cloth_Particle> particles : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] StructuredBuffer<Cloth_Rest> rest : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] StructuredBuffer<Cloth_Collider> colliders : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_PASS3, 0)]] StructuredBuffer<Skin_Joint> skin_joints : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);

// What a point that stays where it is on the entity moves by in a substep, as the velocities of
// the particles count motion.
float3 held_move(float3 p) {
    return (p - xform_point(params.frame_row0, params.frame_row1, params.frame_row2, p)) * params.inertia_scale;
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (id.x >= params.particle_count) return;
    uint idx = params.particle_base + id.x;
    Cloth_Particle pt = particles[idx];
    bool is_last = (params.flags & 1u) != 0u;

    if (pt.pos_inv_mass.w > 0.0) {
        Cloth_Rest r = rest[idx];
        float3 pos = pt.pos_inv_mass.xyz;
        float3 prev_pos = pt.prev_pos.xyz;

        // 1. Unilateral tether constraint to nearest pinned anchor particle.
        float tether_len = r.normal_tether.w * params.tether_scale;
        if (r.tether_anchor != INVALID && tether_len > 0.0) {
            float3 anchor_p = particles[params.particle_base + r.tether_anchor].pos_inv_mass.xyz;
            float3 d = pos - anchor_p;
            float dist = length(d);
            if (dist > tether_len) {
                pos = anchor_p + d * (tether_len / dist);
            }
        }

        // 2. Max distance from the animated pose.
        float3 sub_ref = lerp(pt.prev_ref.xyz, pt.curr_ref.xyz, params.substep_frac);
        float max_dist = r.maps.x * params.max_distance;
        if (max_dist > 0.0) {
            float3 d = pos - sub_ref;
            float dist = length(d);
            if (dist > max_dist) {
                pos = sub_ref + d * (max_dist / dist);
            }
        }

        // Backstop: a sphere behind the animated surface, along its normal, the cloth stays out
        // of. It stands for the body under it where no collider does.
        float backstop_radius = r.maps.z * params.backstop_radius;
        if (backstop_radius > 0.0) {
            float3 inward = -pt.ref_normal.xyz;
            float3 center = sub_ref + inward * (r.maps.y * params.backstop_distance + backstop_radius);
            float3 d = pos - center;
            float dist = length(d);
            if (dist < backstop_radius) {
                pos = center + (dist > 1e-6 ? d / dist : -inward) * backstop_radius;
            }
        }

        // 3. Bone-attached and static sphere and tapered capsule collider projection.
        for (uint c = 0u; c < params.collider_count; ++c) {
            Cloth_Collider col = colliders[c];
            // Where its bone has it at this substep and had it at the one before: one taken
            // where the frame ends would sweep through cloth the substeps before have not moved.
            float3 a = col.point_a;
            float3 b = col.point_b;
            float3 a_before = a;
            float3 b_before = b;
            if (col.bone >= 0 && uint(col.bone) < params.joint_count) {
                Skin_Joint j = skin_joints[params.joint_first + uint(col.bone)];
                a = joint_point(j, col.point_a, params.substep_frac);
                a_before = joint_point(j, col.point_a, params.substep_before);
                if (col.kind != 0u) {
                    b = joint_point(j, col.point_b, params.substep_frac);
                    b_before = joint_point(j, col.point_b, params.substep_before);
                }
            }
            // A capsule is every sphere between its two: the nearest to a point is the one its
            // foot on the axis leans to by the slope of the taper, toward the wider end.
            float t = 0.0;
            float radius = col.radius;
            if (col.kind != 0u) {
                float radius_b = col.radius_b > 0.0 ? col.radius_b : col.radius;
                float3 ab = b - a;
                float ab2 = dot(ab, ab);
                if (ab2 > 1e-8) {
                    float along = dot(pos - a, ab) / ab2;
                    float slope = (col.radius - radius_b) * rsqrt(ab2);
                    if (abs(slope) < 0.999) {
                        float away = length(pos - a - ab * along);
                        t = saturate(along - away * slope * rsqrt((1.0 - slope * slope) * ab2));
                    } else {
                        t = slope > 0.0 ? 0.0 : 1.0;
                    }
                }
                radius = lerp(col.radius, radius_b, t);
            }
            float3 closest = lerp(a, b, t);
            float reach = radius + params.collision_margin;
            float3 diff = pos - closest;
            float dist = length(diff);
            if (dist < reach) {
                float3 n = dist > 1e-6 ? diff / dist : float3(0.0, 1.0, 0.0);
                pos = closest + n * reach;
                if (col.friction > 0.0) {
                    // Coulomb: what the particle slid along the collider this substep, over the
                    // motion of the collider itself, is held by no more than the friction of
                    // how deep it was pressed in.
                    float3 collider_move = closest - lerp(a_before, b_before, t) + held_move(closest);
                    float3 slide = pos - prev_pos - collider_move;
                    slide -= n * dot(slide, n);
                    float slid = length(slide);
                    if (slid > 1e-9) pos -= slide * min(1.0, saturate(col.friction) * (reach - dist) / slid);
                }
            }
        }

        // 4. Derive substep velocity, with a stability cap on the speed over that of the entity.
        if (!finite3(pos)) pos = sub_ref;
        float3 vel = finite3(prev_pos) ? (pos - prev_pos) / params.sub_dt : float3(0.0);
        float3 held = held_move(pos) / params.sub_dt;
        float3 over = vel - held;
        float speed2 = dot(over, over);
        const float MAX_SPEED = 40.0;
        if (speed2 > MAX_SPEED * MAX_SPEED) {
            vel = held + over * (MAX_SPEED * rsqrt(speed2));
        }
        particles[idx].pos_inv_mass.xyz = pos;
        particles[idx].vel.xyz = vel;
    }

    if (is_last) {
        particles[idx].prev_ref.xyz = pt.curr_ref.xyz;
    }
}
