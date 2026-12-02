#include "native.slang"
#include "common.slang"
// Batched GPU recompute tangents pass 1: accumulates angle-weighted face
// normals and UV-derived tangents into fixed-point integer accumulators per
// welded vertex so hard edges stay crisp while cluster seams weld seamlessly.
// Uses 32-bit integer atomics for identical Vulkan & Metal execution.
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
[[vk::binding(SLOT_PASS2,0)]] RWStructuredBuffer<uint> accum : register(MIRAI_REGISTER(u,SLOT_PASS2),space0);
[[vk::binding(SLOT_MESHES,0)]] StructuredBuffer<Mesh> meshes : register(MIRAI_REGISTER(t,SLOT_MESHES),space0);
[[vk::binding(SLOT_VERTICES,0)]] StructuredBuffer<uint> vertex_words : register(MIRAI_REGISTER(t,SLOT_VERTICES),space0);
[[vk::binding(SLOT_INDICES,0)]] StructuredBuffer<uint> indices : register(MIRAI_REGISTER(t,SLOT_INDICES),space0);
#include "geometry.slang"

groupshared float3 posed_positions[256];
groupshared float2 vertex_uvs[256];
groupshared uint2 vertex_welds[256];

Pose_Tangent_Job pose_tangent_job(uint group_index) {
    uint low = 0u, high = params.count;
    while (high - low > 1u) {
        uint middle = (low + high) / 2u;
        if (jobs[middle].start_group <= group_index) low = middle;
        else high = middle;
    }
    return jobs[low];
}

float corner_angle(float3 a, float3 b) {
    float la = dot(a, a), lb = dot(b, b);
    if (!(la > 1e-24) || !(lb > 1e-24)) return 0.0;
    return acos(clamp(dot(a, b) * rsqrt(la * lb), -1.0, 1.0));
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
        posed_positions[local] = posed_position(job.posed_word, v_global - job.first_vertex);
        vertex_uvs[local] = block_uv_at(mesh, c, block, local, 0u);
        vertex_welds[local] = welds[job.weld_base + v_global];
    }
    GroupMemoryBarrierWithGroupSync();

    // A corner adds at most pi of it to a component: a welded vertex takes hundreds within 32 bits.
    const float FIXED_SCALE = 1048576.0;
    uint tcount = cluster_triangle_count(c);
    for (uint t = lane.x; t < tcount; t += MIRAI_GROUP_X) {
        uint3 corners = block_triangle(block, t);
        float3 p0 = posed_positions[corners.x];
        float3 p1 = posed_positions[corners.y];
        float3 p2 = posed_positions[corners.z];
        float3 e1 = p1 - p0;
        float3 e2 = p2 - p0;
        float3 fn = cross(e1, e2);
        float fn2 = dot(fn, fn);
        // Written to refuse what is not a number too.
        if (!(fn2 > 1e-24)) continue;
        float3 face_n = fn * rsqrt(fn2);

        float angles[3] = {
            corner_angle(p1 - p0, p2 - p0),
            corner_angle(p2 - p1, p0 - p1),
            corner_angle(p0 - p2, p1 - p2),
        };
        uint cv[3] = { corners.x, corners.y, corners.z };

        float2 uv0 = vertex_uvs[corners.x];
        float2 uv1 = vertex_uvs[corners.y];
        float2 uv2 = vertex_uvs[corners.z];
        float2 duv1 = uv1 - uv0;
        float2 duv2 = uv2 - uv0;
        float det = duv1.x * duv2.y - duv1.y * duv2.x;
        bool has_uv = false;
        float3 tri_t = float3(0.0);
        float tri_sign = 1.0;
        if (abs(det) > 1e-12) {
            float inv_det = 1.0 / det;
            float3 t_raw = (e1 * duv2.y - e2 * duv1.y) * inv_det;
            float3 b_raw = (e2 * duv1.x - e1 * duv2.x) * inv_det;
            float t2 = dot(t_raw, t_raw);
            if (t2 > 1e-24) {
                tri_t = t_raw * rsqrt(t2);
                tri_sign = dot(cross(face_n, tri_t), b_raw) < 0.0 ? -1.0 : 1.0;
                has_uv = true;
            }
        }

        for (uint k = 0u; k < 3u; ++k) {
            float w = angles[k] * FIXED_SCALE;
            if (!(w > 0.0)) continue;
            uint2 wd = vertex_welds[cv[k]];
            uint nslot = job.normal_accum_base + wd.x * 4u;
            int3 qn = int3(round(face_n * w));
            if (qn.x != 0) InterlockedAdd(accum[nslot + 0u], asuint(qn.x));
            if (qn.y != 0) InterlockedAdd(accum[nslot + 1u], asuint(qn.y));
            if (qn.z != 0) InterlockedAdd(accum[nslot + 2u], asuint(qn.z));
            if (has_uv) {
                uint tslot = job.tangent_accum_base + wd.y * 4u;
                int3 qt = int3(round(tri_t * w));
                int qs = int(round(tri_sign * w));
                if (qt.x != 0) InterlockedAdd(accum[tslot + 0u], asuint(qt.x));
                if (qt.y != 0) InterlockedAdd(accum[tslot + 1u], asuint(qt.y));
                if (qt.z != 0) InterlockedAdd(accum[tslot + 2u], asuint(qt.z));
                if (qs != 0) InterlockedAdd(accum[tslot + 3u], asuint(qs));
            }
        }
    }
}
