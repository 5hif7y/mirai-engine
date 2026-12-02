#include "native.slang"
#include "common.slang"
#include "cloth_common.slang"
// XPBD cloth face pass, before each predict and once after the last substep: gathers the
// triangles around each particle as the cloth has them now, for its normal and for what the air
// does to it. Each triangle takes the air that meets it, relative to its own speed in the world:
// a force of its area, quadratic in that speed, as drag along the flow and lift across it. A
// particle takes the mean over the area around it, so no thread writes the particle of another.
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Cloth_Aero_Params {
    uint particle_base;
    uint particle_count;
    uint corner_base;
    uint pad0;
    float sub_dt;
    float drag;        // of a face square to the flow (Cd)
    float lift;        // of a face along it, across the flow (Cl)
    float air_share;   // 1/m: half the density of the air over the kg/m^2 of the cloth
    float time;
    float ride;        // the share of the motion of the entity the cloth is carried with: 1 - Cloth.inertia_scale
    float pad1;
    float pad2;
    float4 wind_local; // xyz object-space wind (m/s), w gust Hz
    float4 world_row0; // object-to-world 3x4 (where a gust is)
    float4 world_row1;
    float4 world_row2;
    float4 frame_row0; // from where a point of the world was in the space of the entity a substep ago to where it is now
    float4 frame_row1;
    float4 frame_row2;
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Cloth_Aero_Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] RWStructuredBuffer<Cloth_Particle> particles : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] StructuredBuffer<Cloth_Rest> rest : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] StructuredBuffer<Cloth_Corner> corners : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (id.x >= params.particle_count) return;
    uint idx = params.particle_base + id.x;
    Cloth_Rest r = rest[idx];
    float3 x = particles[idx].pos_inv_mass.xyz;
    float3 v = particles[idx].vel.xyz;

    float3 normal_sum = float3(0.0);
    float3 accel_sum = float3(0.0);
    float area_sum = 0.0;
    float gust_hz = params.wind_local.w;
    bool gusty = gust_hz > 0.0 && dot(params.wind_local.xyz, params.wind_local.xyz) > 1e-8;
    for (uint k = 0u; k < r.corner_count; ++k) {
        Cloth_Corner corner = corners[params.corner_base + r.corner_first + k];
        float3 xb = particles[params.particle_base + corner.b].pos_inv_mass.xyz;
        float3 xc = particles[params.particle_base + corner.c].pos_inv_mass.xyz;
        float3 face = cross(xb - x, xc - x);
        float face2 = dot(face, face);
        if (!(face2 > 1e-20)) continue;
        float twice_area = sqrt(face2);
        float3 n = face / twice_area;
        normal_sum += face;
        area_sum += twice_area;

        float3 center = (x + xb + xc) * (1.0 / 3.0);
        float3 wind = params.wind_local.xyz;
        if (gusty) {
            float3 world_p = xform_point(params.world_row0, params.world_row1, params.world_row2, center);
            wind *= 0.85 + 0.3 * sin(6.2831853 * (params.time * gust_hz + dot(world_p, float3(0.37, 0.23, 0.41))));
        }
        // What of the motion of the entity the velocities of the particles do not hold.
        float3 carried = (center - xform_point(params.frame_row0, params.frame_row1, params.frame_row2, center)) * (params.ride / params.sub_dt);
        float3 v_avg = (v + particles[params.particle_base + corner.b].vel.xyz + particles[params.particle_base + corner.c].vel.xyz) * (1.0 / 3.0);
        float3 v_now = lerp(v_avg, xform_vec(params.frame_row0, params.frame_row1, params.frame_row2, v_avg), 1.0 - params.ride);
        float3 n_rot = xform_vec(params.frame_row0, params.frame_row1, params.frame_row2, n);
        float n_rot2 = dot(n_rot, n_rot);
        float3 n_now = n_rot2 > 1e-20 ? n_rot * rsqrt(n_rot2) : n;
        float3 air = wind - (v_now + carried);
        float speed2 = dot(air, air);
        if (!(speed2 > 1e-10)) continue;
        float speed = sqrt(speed2);
        float across = dot(air, n_now);
        // Drag along air; lift strictly orthogonal to air so power >= 0 even when lift > drag.
        float3 accel = params.air_share * (params.drag * abs(across) * air + params.lift * (speed * across * n_now - (across * across / speed) * air));
        // No more than brings the triangle to the speed of the air within the substep.
        float limit = speed / params.sub_dt;
        float accel2 = dot(accel, accel);
        if (accel2 > limit * limit) accel *= limit * rsqrt(accel2);
        accel_sum += accel * twice_area;
    }

    float normal2 = dot(normal_sum, normal_sum);
    float3 normal = normal2 > 1e-20 ? normal_sum * rsqrt(normal2) : particles[idx].ref_normal.xyz;
    float3 aero = area_sum > 0.0 ? accel_sum / area_sum : float3(0.0);
    particles[idx].normal.xyz = finite3(normal) ? normal : particles[idx].ref_normal.xyz;
    particles[idx].aero.xyz = finite3(aero) ? aero : float3(0.0);
}
