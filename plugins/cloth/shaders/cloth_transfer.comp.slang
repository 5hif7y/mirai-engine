#include "native.slang"
#include "common.slang"
#include "cloth_common.slang"
// XPBD cloth output pass: puts each bound vertex of the mesh the entity draws at its point of
// its triangle of the cloth, offset in the frame the normals of the particles give there, so a
// fold opens no crack between triangles. A vertex that is not bound keeps the pose its skin gave
// it. Normals and tangents are then recomputed by the renderer's batched GPU recompute-tangents
// pass before bounds & ray refit.
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Cloth_Transfer_Params {
    uint particle_base;
    uint tri_base;
    uint bind_base;
    uint written_word;
    uint input_word; // where the pose is before the cloth: written_word when the skin wrote it there
    uint vertex_count;
    uint pad0;
    uint pad1;
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Cloth_Transfer_Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] StructuredBuffer<Cloth_Particle> particles : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] StructuredBuffer<Cloth_Tri> tris : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] StructuredBuffer<Cloth_Bind> binds : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_VERTICES, 0)]] RWStructuredBuffer<uint> vertex_words : register(MIRAI_REGISTER(u, SLOT_VERTICES), space0);

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (id.x >= params.vertex_count) return;
    Cloth_Bind b = binds[params.bind_base + id.x];
    uint at = params.written_word + id.x * POSED_WORDS;
    if (b.tri == INVALID) {
        if (params.input_word != params.written_word) {
            uint from = params.input_word + id.x * POSED_WORDS;
            vertex_words[at + 0u] = vertex_words[from + 0u];
            vertex_words[at + 1u] = vertex_words[from + 1u];
            vertex_words[at + 2u] = vertex_words[from + 2u];
        }
        return;
    }
    Cloth_Tri tri = tris[params.tri_base + b.tri];
    Cloth_Particle a0 = particles[params.particle_base + tri.p0];
    Cloth_Particle a1 = particles[params.particle_base + tri.p1];
    Cloth_Particle a2 = particles[params.particle_base + tri.p2];
    float3 p0 = a0.pos_inv_mass.xyz;
    float3 p1 = a1.pos_inv_mass.xyz;
    float3 p2 = a2.pos_inv_mass.xyz;
    float w = 1.0 - b.bary_u - b.bary_v;
    float3 pos = p0 * w + p1 * b.bary_u + p2 * b.bary_v;
    if (b.offset_t != 0.0 || b.offset_b != 0.0 || b.offset_n != 0.0) {
        // cloth_bind_frame.
        float3 normal = a0.normal.xyz * w + a1.normal.xyz * b.bary_u + a2.normal.xyz * b.bary_v;
        if (!(dot(normal, normal) > 1e-12)) normal = cross(p1 - p0, p2 - p0);
        normal = dot(normal, normal) > 1e-24 ? normal * rsqrt(dot(normal, normal)) : float3(0.0, 1.0, 0.0);
        float3 edge = p1 - p0;
        float3 tangent = edge - normal * dot(normal, edge);
        if (!(dot(tangent, tangent) > 1e-16)) {
            edge = p2 - p0;
            tangent = edge - normal * dot(normal, edge);
        }
        if (!(dot(tangent, tangent) > 1e-16)) tangent = cross(normal, abs(normal.x) < 0.9 ? float3(1.0, 0.0, 0.0) : float3(0.0, 1.0, 0.0));
        tangent *= rsqrt(dot(tangent, tangent));
        pos += tangent * b.offset_t + cross(normal, tangent) * b.offset_b + normal * b.offset_n;
    }
    vertex_words[at + 0u] = asuint(pos.x);
    vertex_words[at + 1u] = asuint(pos.y);
    vertex_words[at + 2u] = asuint(pos.z);
}
