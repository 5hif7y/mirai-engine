#include "native.slang"
#include "common.slang"
#include "hair_common.slang"
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

struct Hair_Ribbon_Params {
    uint root_first;
    uint render_first;
    uint vertex_map_first;
    uint written_word;
    uint vertex_count;
    uint scalp_mesh;
    uint scalp_pose_slot;
    uint view_kind;
    float4 eye_pixel_scale;
    float4 forward_min_width;
    float4 object_to_world[3];
    float4 world_to_object[3];
};

[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Hair_Ribbon_Params> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] StructuredBuffer<Hair_Root> roots : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] StructuredBuffer<Hair_Point> points : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] StructuredBuffer<uint> vertex_map : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_PASS3, 0)]] StructuredBuffer<Hair_Render_Strand> render_strands : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);
[[vk::binding(SLOT_MESHES, 0)]] StructuredBuffer<Mesh> meshes : register(MIRAI_REGISTER(t, SLOT_MESHES), space0);
[[vk::binding(SLOT_INDICES, 0)]] StructuredBuffer<uint> indices : register(MIRAI_REGISTER(t, SLOT_INDICES), space0);
[[vk::binding(SLOT_VERTICES, 0)]] RWStructuredBuffer<uint> vertex_words : register(MIRAI_REGISTER(u, SLOT_VERTICES), space0);
#define MIRAI_POSED_STORE
#include "geometry.slang"

struct Scalp_Frame {
    float3 a, b, c;
    float3 t, b_axis, n;
};

Scalp_Frame scalp_frame(uint primitive) {
    Scalp_Frame f;
    uint material;
    mesh_triangle_positions_posed(meshes[params.scalp_mesh], params.scalp_pose_slot,
                                  primitive, f.a, f.b, f.c, material);
    triangle_frame(f.a, f.b, f.c, f.t, f.b_axis, f.n);
    return f;
}

float3 scalp_anchor(Scalp_Frame f, float u, float v, float offset) {
    return f.a + u * (f.b - f.a) + v * (f.c - f.a) + offset * f.n;
}

float3 scalp_vector(Scalp_Frame f, float3 local) {
    return f.t * local.x + f.b_axis * local.y + f.n * local.z;
}

float3 guide_displacement(Hair_Point point, Scalp_Frame f, float3 root) {
    float3 d = point.pos_seg_len.xyz - (root + scalp_vector(f, point.rest_local.xyz));
    return float3(dot(d, f.t), dot(d, f.b_axis), dot(d, f.n));
}

float3 render_point(uint k, Hair_Render_Strand strand, Hair_Root g0, Hair_Root g1,
                    Scalp_Frame f0, Scalp_Frame f1, float3 root0, float3 root1, float3 anchor) {
    Hair_Point p = points[g0.point_first + k];
    if (strand.weight0 == 1.0) return p.pos_seg_len.xyz;
    if (k == 0u) return anchor;
    float3 delta0 = guide_displacement(p, f0, root0);
    float3 delta1 = guide_displacement(points[g1.point_first + k], f1, root1);
    float3 local = p.rest_local.xyz + lerp(delta1, delta0, strand.weight0);

    float t = float(k) / float(g0.point_count - 1u);
    float angle = 6.2831853 * t;
    float2 curl = strand.rest_local_offset.xy;
    float2 rotated = curl * cos(angle) + float2(-curl.y, curl.x) * sin(angle);
    local.xy += (rotated - curl) * t;
    local.z += strand.rest_local_offset.z * t;
    return anchor + scalp_vector(f0, local);
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (id.x >= params.vertex_count) return;
    uint packed = vertex_map[params.vertex_map_first + id.x];
    uint k = (packed >> 1u) & 0x7FFFu;
    float side = (packed & 1u) != 0u ? 1.0 : -1.0;

    Hair_Render_Strand strand = render_strands[params.render_first + (packed >> 16u)];
    Hair_Root g0 = roots[params.root_first + strand.guide0];
    Hair_Root g1 = roots[params.root_first + strand.guide1];
    Scalp_Frame f0 = scalp_frame(g0.primitive);
    Scalp_Frame f1 = f0;
    if (g1.primitive != g0.primitive) f1 = scalp_frame(g1.primitive);
    float3 root0 = scalp_anchor(f0, g0.bary_u, g0.bary_v, g0.normal_offset);
    float3 root1 = scalp_anchor(f1, g1.bary_u, g1.bary_v, g1.normal_offset);
    float3 anchor = scalp_anchor(f0, strand.bary_u, strand.bary_v, g0.normal_offset);
    float3 p = render_point(k, strand, g0, g1, f0, f1, root0, root1, anchor);
    float3 prev = k == 0u ? p : render_point(k-1u, strand, g0, g1, f0, f1, root0, root1, anchor);
    float3 next = k+1u == g0.point_count ? p : render_point(k+1u, strand, g0, g1, f0, f1, root0, root1, anchor);
    float3 tang = next - prev;
    float t2 = dot(tang, tang);
    float3 T = t2 > 1e-16 ? tang * rsqrt(t2) : f0.n;
    float3 W = cross(T, f0.t);
    float depth = 0.0;

    if (params.view_kind != 0u) {
        float3 eye_delta = params.eye_pixel_scale.xyz - p;
        float3 to_eye = xform_vec(params.object_to_world[0], params.object_to_world[1], params.object_to_world[2], eye_delta);
        float3 forward = params.forward_min_width.xyz;
        bool perspective = params.view_kind == 1u;
        float3 view_dir = perspective ? to_eye : -forward;
        float3 world_t = xform_vec(params.object_to_world[0], params.object_to_world[1], params.object_to_world[2], T);
        float3 width = cross(world_t, view_dir);
        float w2 = dot(width, width);
        if (w2 > 1e-8 * dot(world_t, world_t) * dot(view_dir, view_dir)) {
            W = xform_vec(params.world_to_object[0], params.world_to_object[1], params.world_to_object[2], width * rsqrt(w2));
        }
        depth = perspective ? max(dot(to_eye, -forward), 0.0) : 1.0;
    }

    float w2 = dot(W, W);
    float3 unused;
    if (w2 > 1e-16) W *= rsqrt(w2);
    else make_basis(T, W, unused);
    float3 N_base = normalize(cross(W, T));
    float half_w = 0.5 * lerp(g0.root_width, g0.tip_width, float(k) / float(g0.point_count - 1u));
    if (depth > 0.0) {
        float3 world_w = xform_vec(params.object_to_world[0], params.object_to_world[1], params.object_to_world[2], W);
        float minimum = params.forward_min_width.w * depth * params.eye_pixel_scale.w / max(length(world_w), 1e-8);
        half_w = max(half_w, minimum);
    }
    float3 N = normalize(N_base * 0.85 + W * (side * 0.5268));

    Posed_Vertex out_v;
    out_v.position = p + W * (side * half_w);
    out_v.normal = packSnorm2x16(oct_encode(N));
    out_v.tangent = pack_tangent(T, 1.0);
    posed_store(params.written_word, id.x, out_v);
}
