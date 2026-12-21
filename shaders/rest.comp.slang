#include "native.slang"
// Where the vertex hook moved the point of each pixel of the view from where
// it rests (pixel_rest in pixel.slang), after the resolve, while a
// batch gives the hook values: the triangle of a pixel of a batch is built
// again with the function of the raster (gbuffer_build.slang), with what the
// cull computed of the hook (cull_bins.comp) and without it, and taken at the
// barycentrics of the pixel center. Every other pixel moved nothing, and is
// not written: the depth the target keeps tells it apart (pixel_rest); nor is
// one the function vertex of its program moves (batch_programmed), which sends
// its rays from where it is shown, as a displaced pose does.
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1
#define MIRAI_BATCHES
#include "visibility.slang"

// The rest target (RG32 uint): x where the vertex hook moved the point of a
// pixel from where it rests, each axis in 10 bits, signed, in 511ths of the
// range of 0.25, 1, 4 or 16 m the top 2 bits choose; y the bits of the linear
// depth of the pixel it was written for.
uint rest_pack(float3 moved) {
    float most = max(abs(moved.x), max(abs(moved.y), abs(moved.z)));
    uint range = most <= 0.25 ? 0u : most <= 1.0 ? 1u : most <= 4.0 ? 2u : 3u;
    uint3 q = uint3(int3(round(clamp(moved / (0.25 * exp2(2.0 * float(range))), -1.0, 1.0) * 511.0))) & 1023u;
    return q.x | (q.y << 10u) | (q.z << 20u) | (range << 30u);
}
[[vk::binding(SLOT_PASS3, 0)]] [[vk::image_format("rg32ui")]]
RWTexture2D<uint2> rest_out : register(MIRAI_REGISTER(u, SLOT_PASS3), space0);

// The visible clusters (cull_bins.comp).
[[vk::binding(SLOT_PASS0, 0)]] StructuredBuffer<Visible_Cluster> visible : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<uint> visibility : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] Texture2D<float4> g_depth : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
#include <extension_vertex.slang>
#ifdef MIRAI_HOOK_VERTEX
#define MIRAI_READ_MOVED
[[vk::binding(SLOT_PASS4, 0)]] StructuredBuffer<uint> visible_moved : register(MIRAI_REGISTER(t, SLOT_PASS4), space0);
#endif
#include "gbuffer_build.slang"

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    int2 p = int2(id.xy);
    if (any(p >= int2(frame.resolution))) return;
    uint own = visibility.Load(int3(p, 0));
    if (own == 0u) return;
    uint e = visibility_entry(own);
    Visible_Cluster entry = visible[e];
    if (!instance_batched(entry.instance) || batch_programmed(entry.instance, entry.material)) return;
#ifdef MIRAI_HOOK_VERTEX
    float4 moved_now = gbuffer_motion_row(e * MOVED_CLUSTER_WORDS + 1u);
    if (all(moved_now == 0.0)) {
        // The target persists. A still pixel may have the same depth as a previous sway.
        rest_out[p] = uint2(0u);
        return;
    }
#endif
    Instance inst = scene_instance(entry.instance);
    Mesh mesh = meshes[instance_mesh(inst)];
    Cluster cluster = cluster_at(entry.cluster);
    Cluster_Block block = visible_block(mesh, cluster, entry);
    Gbuffer_Cluster k = gbuffer_cluster_of(entry.instance, inst, mesh, entry.material, entry.along);
#ifdef MIRAI_HOOK_VERTEX
    k.moved = moved_now;
    k.positions = visible_moved[e * MOVED_CLUSTER_WORDS];
#endif
    uint corner = visibility_triangle(own) * 3u;
    Gbuffer_Corner a = gbuffer_corner_place(inst, mesh, cluster, block, k, corner);
    Gbuffer_Corner b = gbuffer_corner_place(inst, mesh, cluster, block, k, corner + 1u);
    Gbuffer_Corner c = gbuffer_corner_place(inst, mesh, cluster, block, k, corner + 2u);
    float3 w = visibility_barycentrics(visibility_edges(view_clip(a.world), view_clip(b.world), view_clip(c.world)), float2(p) + 0.5);
    float3 moved = (a.world - a.rest) * w.x + (b.world - b.rest) * w.y + (c.world - c.rest) * w.z;
    rest_out[p] = uint2(rest_pack(moved), asuint(opaque_depth_at(g_depth, p)));
}
