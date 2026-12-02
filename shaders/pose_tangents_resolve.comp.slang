#include "native.slang"
#include "common.slang"
#include "pose_tangents.slang"
// Batched GPU recompute tangents pass 2: resolves open-fan boundary/seam
// vertices from global welded sums using relative Rodrigues rotation and
// Gram-Schmidt tangent orthonormalization. Closed-fan vertices already
// finalized in pass 1 early-out when accum[nslot + 3] == 0.
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

[[vk::binding(SLOT_PARAMS,0)]] ConstantBuffer<Pose_Tangent_Params> params : register(MIRAI_REGISTER(b,SLOT_PARAMS),space0);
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
    Cluster_Block block = cluster_block(mesh, c);
    uint vcount = cluster_vertex_count(c);
    for (uint local = lane.x; local < vcount; local += MIRAI_GROUP_X) {
        uint v_global = c.vertex_first + local;
        uint2 wd = welds[job.weld_base + v_global];
        uint nslot = job.normal_accum_base + wd.x * 8u;
        if (accum[nslot + 3u] == 0u) continue;

        float3 rest_n = float3(
            float(asint(accum[nslot + 0u])),
            float(asint(accum[nslot + 1u])),
            float(asint(accum[nslot + 2u]))
        );
        float3 posed_n = float3(
            float(asint(accum[nslot + 4u])),
            float(asint(accum[nslot + 5u])),
            float(asint(accum[nslot + 6u]))
        );
        uint tslot = job.tangent_accum_base + wd.y * 4u;
        float3 acc_t = float3(
            float(asint(accum[tslot + 0u])),
            float(asint(accum[tslot + 1u])),
            float(asint(accum[tslot + 2u]))
        );
        float acc_s = float(asint(accum[tslot + 3u]));

        uint out_index = v_global - job.first_vertex;
        uint at = job.posed_word + out_index * POSED_WORDS;
        float3 imported_n = unpack_normal(vertex_words[block.vertices + local * VERTEX_WORDS + 3u]);
        float3 n;
        if (!resolve_recomputed_normal(rest_n, posed_n, imported_n, n)) {
            n = unpack_normal(vertex_words[at + 3u]);
        }
        float3 t;
        float sign;
        resolve_tangent_frame(n, acc_t, acc_s, vertex_words[at + 4u], t, sign);
        vertex_words[at + 3u] = packSnorm2x16(oct_encode(n));
        vertex_words[at + 4u] = pack_tangent(t, sign);
    }
}
