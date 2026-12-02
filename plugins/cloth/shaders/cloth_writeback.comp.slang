#include "native.slang"
#include "common.slang"
#include "cloth_common.slang"
// XPBD cloth writeback pass: writes welded particle positions back into the
// Pose_Slot vertex buffer; normals and tangents are then recomputed by the
// renderer's batched GPU recompute-tangents pass before bounds & ray refit.
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Cloth_Writeback_Params {
    uint particle_base;
    uint vertex_map_base;
    uint written_word;
    uint vertex_count;
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Cloth_Writeback_Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] StructuredBuffer<Cloth_Particle> particles : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] StructuredBuffer<uint> vertex_to_particle : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_VERTICES, 0)]] RWStructuredBuffer<uint> vertex_words : register(MIRAI_REGISTER(u, SLOT_VERTICES), space0);

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (id.x >= params.vertex_count) return;
    uint p = vertex_to_particle[params.vertex_map_base + id.x];
    float3 pos = particles[params.particle_base + p].pos_inv_mass.xyz;
    uint at = params.written_word + id.x * POSED_WORDS;
    vertex_words[at + 0u] = asuint(pos.x);
    vertex_words[at + 1u] = asuint(pos.y);
    vertex_words[at + 2u] = asuint(pos.z);
}
