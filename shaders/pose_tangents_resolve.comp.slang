#include "native.slang"
#include "common.slang"
// Batched GPU recompute tangents pass 2: normalizes accumulated vertex normals,
// Gram-Schmidt orthonormalizes UV tangents against the recomputed normal, and
// packs both into the posed vertex buffer before cluster bounds & ray refit.
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1
struct Params_Block { uint count; uint total_groups; uint pad0; uint pad1; };
struct Pose_Tangent_Job {
    uint start_group;
    uint cluster_first;
    uint mesh;
    uint posed_word;
    uint first_vertex;
    uint weld_base;
    uint normal_accum_base;
    uint tangent_accum_base;
};
[[vk::binding(SLOT_PARAMS,0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b,SLOT_PARAMS),space0);
[[vk::binding(SLOT_PASS0,0)]] StructuredBuffer<Pose_Tangent_Job> jobs : register(MIRAI_REGISTER(t,SLOT_PASS0),space0);
[[vk::binding(SLOT_PASS1,0)]] StructuredBuffer<uint2> welds : register(MIRAI_REGISTER(t,SLOT_PASS1),space0);
[[vk::binding(SLOT_PASS2,0)]] StructuredBuffer<uint> accum : register(MIRAI_REGISTER(t,SLOT_PASS2),space0);
[[vk::binding(SLOT_MESHES,0)]] StructuredBuffer<Mesh> meshes : register(MIRAI_REGISTER(t,SLOT_MESHES),space0);
[[vk::binding(SLOT_VERTICES,0)]] RWStructuredBuffer<uint> vertex_words : register(MIRAI_REGISTER(u,SLOT_VERTICES),space0);
[[vk::binding(SLOT_INDICES,0)]] StructuredBuffer<uint> indices : register(MIRAI_REGISTER(t,SLOT_INDICES),space0);
#include "geometry.slang"

Pose_Tangent_Job pose_tangent_job(uint group_index) {
    uint low = 0u, high = params.count;
    while (high - low > 1u) {
        uint middle = (low + high) / 2u;
        if (jobs[middle].start_group <= group_index) low = middle;
        else high = middle;
    }
    return jobs[low];
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X,MIRAI_GROUP_Y,MIRAI_GROUP_Z)]
void main(uint3 group:SV_GroupID, uint3 lane:SV_GroupThreadID) {
    uint group_index = group.y * SKIN_DISPATCH_X + group.x;
    if (group_index >= params.total_groups) return;
    Pose_Tangent_Job job = pose_tangent_job(group_index);
    uint ordinal = job.cluster_first + (group_index - job.start_group);
    Mesh mesh = meshes[job.mesh];
    Cluster c = mesh_cluster(mesh, ordinal);
    if (!cluster_resident(mesh, c)) return;
    uint vcount = cluster_vertex_count(c);
    for (uint local = lane.x; local < vcount; local += MIRAI_GROUP_X) {
        uint v_global = c.vertex_first + local;
        uint out_index = v_global - job.first_vertex;
        uint2 wd = welds[job.weld_base + v_global];
        uint nslot = job.normal_accum_base + wd.x * 4u;
        uint tslot = job.tangent_accum_base + wd.y * 4u;
        float3 acc_n = float3(
            float(asint(accum[nslot + 0u])),
            float(asint(accum[nslot + 1u])),
            float(asint(accum[nslot + 2u]))
        );
        float3 acc_t = float3(
            float(asint(accum[tslot + 0u])),
            float(asint(accum[tslot + 1u])),
            float(asint(accum[tslot + 2u]))
        );
        float acc_s = float(asint(accum[tslot + 3u]));

        uint at = job.posed_word + out_index * POSED_WORDS;
        float3 n = dot(acc_n, acc_n) > 1e-6 ? normalize(acc_n) : unpack_normal(vertex_words[at + 3u]);
        float3 t_ortho = acc_t - n * dot(n, acc_t);
        float3 t;
        float sign;
        if (dot(t_ortho, t_ortho) > 1e-6) {
            t = normalize(t_ortho);
            sign = acc_s < 0.0 ? -1.0 : 1.0;
        } else {
            float4 old_t = unpack_tangent(vertex_words[at + 4u]);
            float3 proj = old_t.xyz - n * dot(n, old_t.xyz);
            if (dot(proj, proj) > 1e-6) {
                t = normalize(proj);
                sign = old_t.w;
            } else {
                float3 b_tmp;
                make_basis(n, t, b_tmp);
                sign = 1.0;
            }
        }
        vertex_words[at + 3u] = packSnorm2x16(oct_encode(n));
        vertex_words[at + 4u] = pack_tangent(t, sign);
    }
}
