#include "native.slang"
#include "common.slang"
#include "cloth_common.slang"
// XPBD cloth predict pass: initializes/resets particles, applies world-motion
// inertia on substep 0, interpolates pinned reference targets from the live
// Pose_Slot vertex buffer, and integrates gravity, wind, and fluid drag.
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Cloth_Predict_Params {
    uint particle_base;
    uint particle_count;
    uint input_word;
    uint flags;          // bit 0 = reset to reference pose, bit 1 = substep 0
    float sub_dt;
    float substep_frac;  // (substep + 1) / substeps
    float damping;
    float wind_drag;
    float fluid_drag;
    float fluid_buoyancy;
    float inertia_scale;
    float time;
    float4 gravity_local; // xyz object-space gravity (m/s^2)
    float4 wind_local;    // xyz object-space wind (m/s), w gust Hz
    float4 world_row0;    // object-to-world 3x4 (for fluid containment test)
    float4 world_row1;
    float4 world_row2;
    float4 prev_to_curr0; // inv(world_curr) * world_prev 3x4
    float4 prev_to_curr1;
    float4 prev_to_curr2;
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Cloth_Predict_Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] RWStructuredBuffer<Cloth_Particle> particles : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] StructuredBuffer<Cloth_Fluid_Env> fluid_env : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_VERTICES, 0)]] StructuredBuffer<uint> vertex_words : register(MIRAI_REGISTER(t, SLOT_VERTICES), space0);
#include "posed.slang"

float3 xform_point(float4 r0, float4 r1, float4 r2, float3 p) {
    return float3(dot(r0.xyz, p) + r0.w, dot(r1.xyz, p) + r1.w, dot(r2.xyz, p) + r2.w);
}

float3 xform_vec(float4 r0, float4 r1, float4 r2, float3 v) {
    return float3(dot(r0.xyz, v), dot(r1.xyz, v), dot(r2.xyz, v));
}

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

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (id.x >= params.particle_count) return;
    uint idx = params.particle_base + id.x;
    Cloth_Particle pt = particles[idx];

    uint ref_vert = asuint(pt.prev_ref_vert.w);
    float inv_mass = pt.pos_inv_mass.w;
    bool is_reset = (params.flags & 1u) != 0u;
    bool is_first = (params.flags & 2u) != 0u;

    if (is_first) {
        float3 live_ref = posed_position(params.input_word, ref_vert);
        if (is_reset) {
            pt.pos_inv_mass.xyz = live_ref;
            pt.prev_pos_max_dist.xyz = live_ref;
            pt.vel_tether_len.xyz = float3(0.0);
            pt.prev_ref_vert.xyz = live_ref;
            pt.curr_ref_anchor.xyz = live_ref;
            particles[idx] = pt;
            return;
        }
        pt.curr_ref_anchor.xyz = live_ref;
        // Carry free particle state into the entity's new object frame for world inertia.
        if (inv_mass > 0.0) {
            float3 moved_p = xform_point(params.prev_to_curr0, params.prev_to_curr1, params.prev_to_curr2, pt.pos_inv_mass.xyz);
            float3 moved_v = xform_vec(params.prev_to_curr0, params.prev_to_curr1, params.prev_to_curr2, pt.vel_tether_len.xyz);
            pt.pos_inv_mass.xyz = lerp(pt.pos_inv_mass.xyz, moved_p, params.inertia_scale);
            pt.vel_tether_len.xyz = lerp(pt.vel_tether_len.xyz, moved_v, params.inertia_scale);
        }
    }

    float3 sub_ref = lerp(pt.prev_ref_vert.xyz, pt.curr_ref_anchor.xyz, params.substep_frac);
    if (inv_mass <= 0.0) {
        pt.prev_pos_max_dist.xyz = pt.pos_inv_mass.xyz;
        pt.pos_inv_mass.xyz = sub_ref;
        pt.vel_tether_len.xyz = float3(0.0);
        particles[idx] = pt;
        return;
    }

    float3 pos = pt.pos_inv_mass.xyz;
    float3 vel = pt.vel_tether_len.xyz;
    float3 world_p = xform_point(params.world_row0, params.world_row1, params.world_row2, pos);
    bool submerged = point_in_fluid(world_p);

    float drag = params.damping + (submerged ? params.fluid_drag : 0.0);
    float3 grav = params.gravity_local.xyz * (submerged ? (1.0 - params.fluid_buoyancy) : 1.0);

    float3 wind_v = params.wind_local.xyz;
    float gust_hz = params.wind_local.w;
    if (gust_hz > 0.0 && dot(wind_v, wind_v) > 1e-8) {
        float phase = 6.2831853 * (params.time * gust_hz + dot(world_p, float3(0.37, 0.23, 0.41)));
        wind_v *= (0.85 + 0.3 * sin(phase));
    }
    float w_drag = params.wind_drag * (submerged ? 0.1 : 1.0);
    float3 wind_accel = (wind_v - vel) * w_drag;

    float dt = params.sub_dt;
    float damp = exp(-max(drag, 0.0) * dt);
    vel = vel * damp + (grav + wind_accel) * dt;
    pt.prev_pos_max_dist.xyz = pos;
    pt.pos_inv_mass.xyz = pos + vel * dt;
    pt.vel_tether_len.xyz = vel;
    particles[idx] = pt;
}
