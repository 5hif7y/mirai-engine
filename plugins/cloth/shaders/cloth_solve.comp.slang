#include "native.slang"
#include "common.slang"
#include "cloth_common.slang"
// XPBD cloth graph-colored solver of stretch along the edges and of the dihedral angle across
// them. Every batch is conflict-free so particles update directly without atomics.
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Cloth_Solve_Params {
    uint particle_base;
    uint constraint_first;
    uint constraint_count;
    uint kind;   // 0 = stretch, 1 = bend
    float alpha; // compliance of the Cloth / (sub_dt * sub_dt): m/N for stretch, 1/(N m) for bend
    uint pad0;
    uint pad1;
    uint pad2;
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Cloth_Solve_Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] RWStructuredBuffer<Cloth_Particle> particles : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] StructuredBuffer<Cloth_Constraint> constraints : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);

// cloth_stretch_project.
void stretch(Cloth_Constraint k, float alpha) {
    uint ia = params.particle_base + k.a;
    uint ib = params.particle_base + k.b;
    float4 pa = particles[ia].pos_inv_mass;
    float4 pb = particles[ib].pos_inv_mass;
    float w_sum = pa.w + pb.w;
    if (!(w_sum > 0.0)) return;
    float3 delta = pb.xyz - pa.xyz;
    float dist = length(delta);
    if (dist <= 1e-6) return;
    float corr = (dist - k.rest) / (w_sum + alpha);
    float3 dir = delta / dist;
    if (pa.w > 0.0) particles[ia].pos_inv_mass.xyz = pa.xyz + dir * (corr * pa.w);
    if (pb.w > 0.0) particles[ib].pos_inv_mass.xyz = pb.xyz - dir * (corr * pb.w);
}

// The signed angle the triangles (c, a, b) and (d, b, a) fold by about their edge a to b, 0 when
// flat, drawn back to the one they were made with: cloth_dihedral and cloth_bend_project.
void bend(Cloth_Constraint k, float alpha) {
    uint ia = params.particle_base + k.a;
    uint ib = params.particle_base + k.b;
    uint ic = params.particle_base + k.c;
    uint id = params.particle_base + k.d;
    float4 pa = particles[ia].pos_inv_mass;
    float4 pb = particles[ib].pos_inv_mass;
    float4 pc = particles[ic].pos_inv_mass;
    float4 pd = particles[id].pos_inv_mass;
    float3 e = pb.xyz - pa.xyz;
    float3 na = cross(pa.xyz - pc.xyz, pb.xyz - pc.xyz);
    float3 nb = cross(pb.xyz - pd.xyz, pa.xyz - pd.xyz);
    float e2 = dot(e, e);
    float na2 = dot(na, na);
    float nb2 = dot(nb, nb);
    if (!(e2 > 1e-12 && na2 > 1e-16 && nb2 > 1e-16)) return;
    float e_len = sqrt(e2);
    float angle = atan2(dot(cross(na, nb), e) / e_len, dot(na, nb));
    float3 gc = na * (-e_len / na2);
    float3 gd = nb * (-e_len / nb2);
    float3 ga = gc * (-dot(pb.xyz - pc.xyz, e) / e2) + gd * (-dot(pb.xyz - pd.xyz, e) / e2);
    float3 gb = gc * (-dot(pc.xyz - pa.xyz, e) / e2) + gd * (-dot(pd.xyz - pa.xyz, e) / e2);
    // The short way round: a hinge folded past flat on the other side is not a turn away.
    float c = angle - k.rest;
    if (c > 3.14159265) c -= 6.2831853;
    else if (c < -3.14159265) c += 6.2831853;
    float denom = alpha + pa.w * dot(ga, ga) + pb.w * dot(gb, gb) + pc.w * dot(gc, gc) + pd.w * dot(gd, gd);
    if (!(denom > 1e-12)) return;
    float lambda = -c / denom;
    if (pa.w > 0.0) particles[ia].pos_inv_mass.xyz = pa.xyz + ga * (pa.w * lambda);
    if (pb.w > 0.0) particles[ib].pos_inv_mass.xyz = pb.xyz + gb * (pb.w * lambda);
    if (pc.w > 0.0) particles[ic].pos_inv_mass.xyz = pc.xyz + gc * (pc.w * lambda);
    if (pd.w > 0.0) particles[id].pos_inv_mass.xyz = pd.xyz + gd * (pd.w * lambda);
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (id.x >= params.constraint_count) return;
    Cloth_Constraint k = constraints[params.constraint_first + id.x];
    float alpha = params.alpha * k.scale;
    if (params.kind == 0u) stretch(k, alpha);
    else bend(k, alpha);
}
