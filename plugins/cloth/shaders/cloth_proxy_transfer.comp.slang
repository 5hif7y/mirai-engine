#include "native.slang"
#include "common.slang"
#include "cloth_common.slang"
// Transfers deformed XPBD proxy-mesh triangles onto a higher-resolution render
// mesh's Pose_Slot via barycentric coordinates and normal offset. Normals and
// tangents are then recomputed by the renderer's batched GPU recompute-tangents
// pass before bounds & ray refit.
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Cloth_Proxy_Transfer_Params {
    uint particle_base;
    uint tri_base;
    uint bind_base;
    uint written_word;
    uint vertex_count;
    uint pad0;
    uint pad1;
    uint pad2;
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Cloth_Proxy_Transfer_Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] StructuredBuffer<Cloth_Particle> particles : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] StructuredBuffer<Cloth_Proxy_Tri> proxy_tris : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] StructuredBuffer<Cloth_Proxy_Bind> proxy_binds : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_VERTICES, 0)]] RWStructuredBuffer<uint> vertex_words : register(MIRAI_REGISTER(u, SLOT_VERTICES), space0);

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (id.x >= params.vertex_count) return;
    Cloth_Proxy_Bind b = proxy_binds[params.bind_base + id.x];
    Cloth_Proxy_Tri tri = proxy_tris[params.tri_base + b.tri];
    float3 p0 = particles[params.particle_base + tri.p0].pos_inv_mass.xyz;
    float3 p1 = particles[params.particle_base + tri.p1].pos_inv_mass.xyz;
    float3 p2 = particles[params.particle_base + tri.p2].pos_inv_mass.xyz;
    float w0 = 1.0 - b.bary_u - b.bary_v;
    float3 pos = p0 * w0 + p1 * b.bary_u + p2 * b.bary_v;
    if (b.normal_offset != 0.0) {
        float3 fn = cross(p1 - p0, p2 - p0);
        float fn2 = dot(fn, fn);
        if (fn2 > 1e-20) {
            pos += (fn * rsqrt(fn2)) * b.normal_offset;
        }
    }
    uint at = params.written_word + id.x * POSED_WORDS;
    vertex_words[at + 0u] = asuint(pos.x);
    vertex_words[at + 1u] = asuint(pos.y);
    vertex_words[at + 2u] = asuint(pos.z);
}
