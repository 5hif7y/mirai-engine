#include "native.slang"
#include "common.slang"
#include "hair_common.slang"
// Builds posed hair ribbon strip vertices directly into the ribbon mesh's
// Pose_Slot vertex buffer so hair strands participate natively in Mirai's
// unified deferred visibility, shadows, GI, reflections, and ray tracing.
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Hair_Ribbon_Params {
    uint root_first;
    uint vertex_map_first;
    uint written_word;
    uint vertex_count;
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Hair_Ribbon_Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] StructuredBuffer<Hair_Root> roots : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] StructuredBuffer<Hair_Point> points : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] StructuredBuffer<uint> vertex_map : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_VERTICES, 0)]] RWStructuredBuffer<uint> vertex_words : register(MIRAI_REGISTER(u, SLOT_VERTICES), space0);
#define MIRAI_POSED_STORE
#include "posed.slang"

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (id.x >= params.vertex_count) return;
    uint packed = vertex_map[params.vertex_map_first + id.x];
    uint strand_idx = packed >> 16u;
    uint point_idx = (packed >> 1u) & 0x7FFFu;
    float side = (packed & 1u) != 0u ? 1.0 : -1.0;

    Hair_Root root = roots[params.root_first + strand_idx];
    uint count = max(root.point_count, 2u);
    uint k = min(point_idx, count - 1u);
    uint k_prev = k > 0u ? k - 1u : 0u;
    uint k_next = k + 1u < count ? k + 1u : count - 1u;

    float3 p_curr = points[root.point_first + k].pos_seg_len.xyz;
    float3 p_prev = points[root.point_first + k_prev].pos_seg_len.xyz;
    float3 p_next = points[root.point_first + k_next].pos_seg_len.xyz;

    float3 tang = p_next - p_prev;
    float t2 = dot(tang, tang);
    float3 T = t2 > 1e-16 ? tang * rsqrt(t2) : float3(0.0, -1.0, 0.0);

    // The ribbon lies across the live scalp tangent stored on point 1. Across its normal, a strand
    // that leaves the scalp straight out, as most do, would have no width axis at its root.
    float3 ref_t = points[root.point_first + 1u].prev_root_dir.xyz;
    float3 width_axis = cross(T, ref_t);
    float w2 = dot(width_axis, width_axis);
    float3 W;
    float3 N_base;
    if (w2 > 1e-12) {
        W = width_axis * rsqrt(w2);
        N_base = normalize(cross(W, T));
    } else {
        make_basis(T, W, N_base);
    }

    float t_along = float(k) / float(count - 1u);
    float half_w = 0.5 * lerp(root.root_width, root.tip_width, t_along);

    // Gently curve the ribbon shading normal across the ribbon width for cylindrical lighting.
    float3 N = normalize(N_base * 0.85 + W * (side * 0.5268));

    Posed_Vertex out_v;
    out_v.position = p_curr + W * (side * half_w);
    out_v.normal = packSnorm2x16(oct_encode(N));
    out_v.tangent = pack_tangent(T, 1.0);
    posed_store(params.written_word, id.x, out_v);
}
