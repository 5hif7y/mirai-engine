#include "native.slang"
#include "common.slang"
#include "cloth_common.slang"
// XPBD cloth predict pass. On the first substep of a frame it poses each particle of the cloth
// with its own influences and the joints of the skin, for where the animated pose has it and the
// normal there, and a reset starts the particle from that. Every substep it carries the particle
// through the share of the motion of the entity that substep holds, moves a pinned one to its
// animated pose, and integrates gravity, the air (cloth_aero), fluid drag and the drive toward
// the animated pose on a free one.
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Cloth_Predict_Params {
    uint particle_base;
    uint particle_count;
    uint joint_first;
    uint joint_count;     // 0: the mesh has no skin now, and the cloth stays at bind
    uint flags;           // bit 0 = reset to the animated pose, bit 1 = first substep of the frame
    float sub_dt;
    float substep_frac;   // (substep + 1) / substeps
    float damping;        // 1/s, of the velocity the cloth has over that of its entity
    float fluid_drag;     // 1/s, of its velocity in a fluid
    float fluid_buoyancy;
    float inertia_scale;  // the share of the motion of the entity the cloth is left behind by
    float anim_drive;     // 1/s: how fast a free particle is drawn to the animated pose; 0: not at all
    float inv_density;    // m^2/kg
    float pad0;
    float pad1;
    float pad2;
    float4 gravity_local; // xyz object-space gravity (m/s^2)
    float4 world_row0;    // object-to-world 3x4 (for fluid containment test)
    float4 world_row1;
    float4 world_row2;
    float4 frame_row0;    // from where a point of the world was in the space of the entity a substep ago to where it is now
    float4 frame_row1;
    float4 frame_row2;
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Cloth_Predict_Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] RWStructuredBuffer<Cloth_Particle> particles : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] StructuredBuffer<Cloth_Rest> rest : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] StructuredBuffer<Cloth_Fluid_Env> fluid_env : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_PASS3, 0)]] StructuredBuffer<Skin_Joint> skin_joints : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);

bool point_in_fluid(float3 world_p) {
    Cloth_Fluid_Env env = fluid_env[0];
    uint count = min(env.count, CLOTH_FLUID_MAX);
    bool wet = false;
    for (uint i = 0u; i < count; ++i) {
        Cloth_Fluid_Region f = env.regions[i];
        bool inside = false;
        if (f.kind == 0u) {
            // Plane: submerged when y <= surface_y
            inside = (world_p.y <= f.origin_y.w);
        } else {
            // Oriented box: transform world_p into box local space
            float3 local_p = xform_point(f.inv_row0, f.inv_row1, f.inv_row2, world_p);
            inside = all(abs(local_p) <= f.extents.xyz);
        }
        if (inside) {
            wet = (f.dry == 0u);
        }
    }
    return wet;
}

// Where the skin has a particle and its normal, as skin.comp.slang poses a vertex: the weighted
// rows of its joints, and their cofactors for the normal.
void animated(Cloth_Rest r, out float3 position, out float3 normal) {
    position = r.pos_inv_area.xyz;
    normal = r.normal_tether.xyz;
    if (params.joint_count == 0u) return;
    uint words[6] = {r.joints0, r.joints1, r.joints2, r.joints3, r.weights0, r.weights1};
    float4 rows[3] = {float4(0.0), float4(0.0), float4(0.0)};
    float total = 0.0;
    for (uint i = 0u; i < 8u; ++i) {
        float weight = float((words[4u + (i >> 2u)] >> ((i & 3u) * 8u)) & 255u) / 255.0;
        if (weight == 0.0) continue;
        uint joint = (words[i >> 1u] >> ((i & 1u) * 16u)) & 65535u;
        if (joint >= params.joint_count) continue;
        Skin_Joint j = skin_joints[params.joint_first + joint];
        for (uint row = 0u; row < 3u; ++row) rows[row] += j.current[row] * weight;
        total += weight;
    }
    if (!(total > 0.0)) return;
    float3 posed = xform_point(rows[0], rows[1], rows[2], position);
    float3 cof0 = cross(rows[1].xyz, rows[2].xyz);
    float3 cof1 = cross(rows[2].xyz, rows[0].xyz);
    float3 cof2 = cross(rows[0].xyz, rows[1].xyz);
    float3 turned = float3(dot(cof0, normal), dot(cof1, normal), dot(cof2, normal));
    if (finite3(posed)) position = posed;
    if (dot(turned, turned) > 1e-20 && finite3(turned)) normal = normalize(turned) * (dot(rows[0].xyz, cof0) < 0.0 ? -1.0 : 1.0);
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (id.x >= params.particle_count) return;
    uint idx = params.particle_base + id.x;
    Cloth_Rest r = rest[idx];
    Cloth_Particle pt = particles[idx];
    float inv_mass = r.pos_inv_area.w * params.inv_density;
    pt.pos_inv_mass.w = inv_mass;

    if ((params.flags & 2u) != 0u) {
        float3 ref;
        float3 ref_normal;
        animated(r, ref, ref_normal);
        pt.curr_ref.xyz = ref;
        pt.ref_normal.xyz = ref_normal;
        if ((params.flags & 1u) != 0u) {
            pt.pos_inv_mass.xyz = ref;
            pt.prev_pos = float4(ref, 0.0);
            pt.vel = float4(0.0);
            pt.prev_ref = float4(ref, 0.0);
            pt.curr_ref = float4(ref, 0.0);
            pt.ref_normal = float4(ref_normal, 0.0);
            pt.normal = float4(ref_normal, 0.0);
            pt.aero = float4(0.0);
            particles[idx] = pt;
            return;
        }
    }

    float dt = params.sub_dt;
    float3 sub_ref = lerp(pt.prev_ref.xyz, pt.curr_ref.xyz, params.substep_frac);
    float3 pos = pt.pos_inv_mass.xyz;
    float3 vel = pt.vel.xyz;
    // A particle that is not a number starts again from its reference, at rest.
    if (!finite3(pos) || !finite3(vel)) {
        pos = sub_ref;
        vel = float3(0.0);
    }
    // A point at rest in the world goes where the motion of the entity leaves it in its space:
    // the cloth keeps its place and its velocity in the world while its entity moves under it,
    // every substep by the share of the frame it holds.
    float3 moved = xform_point(params.frame_row0, params.frame_row1, params.frame_row2, pos);
    float3 start = lerp(pos, moved, params.inertia_scale);
    vel = lerp(vel, xform_vec(params.frame_row0, params.frame_row1, params.frame_row2, vel), params.inertia_scale);
    pt.prev_pos.xyz = start;

    if (!(inv_mass > 0.0)) {
        pt.pos_inv_mass.xyz = sub_ref;
        pt.vel.xyz = (sub_ref - start) / dt;
        particles[idx] = pt;
        return;
    }

    // The velocity of a point that stays where it is on the entity: damping draws the cloth to
    // it, not to rest in the world, so it does not hold a moving entity back as air does.
    float3 held = (pos - start) / dt;
    vel = held + (vel - held) * exp(-max(params.damping, 0.0) * dt);

    float3 accel = params.gravity_local.xyz;
    if (point_in_fluid(xform_point(params.world_row0, params.world_row1, params.world_row2, pos))) {
        // A fluid at rest in the world slows it and bears part of its weight; the wind is not in it.
        float3 still = (moved - pos) * ((1.0 - params.inertia_scale) / dt);
        vel = still + (vel - still) * exp(-max(params.fluid_drag, 0.0) * dt);
        accel *= 1.0 - params.fluid_buoyancy;
    } else {
        accel += pt.aero.xyz;
    }
    vel += accel * dt;
    pos = start + vel * dt;
    // The drive closes a share of the way to the animated pose: an approach no stiffness overshoots.
    pos = lerp(pos, sub_ref, 1.0 - exp(-max(params.anim_drive * r.maps.w, 0.0) * dt));
    pt.pos_inv_mass.xyz = pos;
    pt.vel.xyz = vel;
    particles[idx] = pt;
}
