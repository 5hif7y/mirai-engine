#include "native.slang"
#include "common.slang"
#include "cloth_common.slang"
// XPBD cloth graph-colored distance & cross-edge bending constraint solver.
// Every batch is conflict-free so particles update directly without atomics.
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Cloth_Solve_Params {
    uint particle_base;
    uint constraint_first;
    uint constraint_count;
    float alpha; // compliance / (sub_dt * sub_dt)
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Cloth_Solve_Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] RWStructuredBuffer<Cloth_Particle> particles : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] StructuredBuffer<Cloth_Constraint> constraints : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (id.x >= params.constraint_count) return;
    Cloth_Constraint c = constraints[params.constraint_first + id.x];
    uint ia = params.particle_base + c.a;
    uint ib = params.particle_base + c.b;
    float4 pa = particles[ia].pos_inv_mass;
    float4 pb = particles[ib].pos_inv_mass;
    float wa = pa.w;
    float wb = pb.w;
    float w_sum = wa + wb;
    if (w_sum <= 0.0) return;

    float3 delta = pb.xyz - pa.xyz;
    float dist = length(delta);
    if (dist <= 1e-6) return;

    float diff = dist - c.rest_len;
    float corr = diff / (w_sum + params.alpha);
    float3 dir = delta / dist;
    if (wa > 0.0) particles[ia].pos_inv_mass.xyz = pa.xyz + dir * (corr * wa);
    if (wb > 0.0) particles[ib].pos_inv_mass.xyz = pb.xyz - dir * (corr * wb);
}
