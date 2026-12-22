#include "native.slang"
// The vertices of the copy of a mesh with a Bend (shapes.Bend), written from
// those of the mesh at rest: the twin of bend_slice and bend_point of
// bend.odin. The normal and the tangent of each vertex follow the derivative
// of the map: the cofactor of it turns the normal, the map itself the tangent.
#include "common.slang"
#define MIRAI_GROUP_X 64
#define MIRAI_GROUP_Y 1
#define MIRAI_GROUP_Z 1

// shapes.Bend_Gpu_Params.
struct Params_Block {
    uint rest;     // words of the vertex pool where the vertices at rest are (render.Gpu_Posed_Vertex), and where the bent ones go
    uint written;
    uint count;
    uint pad0;
    float3 start;
    float low;     // m along forward where the curve starts
    float3 start_tangent;
    float span;    // m along forward the curve takes; 0: the whole mesh at start
    float3 end;
    float start_roll;
    float3 end_tangent;
    float end_roll;
    float3 forward; // of the mesh, unit
    float scale_right;
    float3 right;
    float scale_up;
    float3 mesh_up;
    float pad1;
};
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_VERTICES, 0)]] RWStructuredBuffer<uint> vertex_words : register(MIRAI_REGISTER(u, SLOT_VERTICES), space0);
#define MIRAI_POSED_STORE
#include "posed.slang"

float3 normalize0(float3 v) {
    float l = dot(v, v);
    return l > 1e-24 ? v * rsqrt(l) : float3(0.0);
}

float3 hermite_point(float a) {
    float a2 = a * a, a3 = a2 * a;
    return (2.0 * a3 - 3.0 * a2 + 1.0) * params.start + (a3 - 2.0 * a2 + a) * params.start_tangent
        + (a3 - a2) * params.end_tangent + (3.0 * a2 - 2.0 * a3) * params.end;
}

float3 hermite_tangent(float a) {
    float3 c = 6.0 * params.start + 3.0 * params.start_tangent + 3.0 * params.end_tangent - 6.0 * params.end;
    float3 d = -6.0 * params.start - 4.0 * params.start_tangent - 2.0 * params.end_tangent + 6.0 * params.end;
    return c * (a * a) + d * a + params.start_tangent;
}

// The curve at a share of it: where it is, and its right and up rolled and scaled.
struct Slice { float3 origin; float3 right; float3 up; };

Slice bend_slice(float a) {
    float3 direction = normalize0(hermite_tangent(a));
    float3 right = cross(direction, float3(0.0, 1.0, 0.0));
    right = dot(right, right) > 1e-6 ? normalize(right) : float3(1.0, 0.0, 0.0);
    float3 up = normalize0(cross(right, direction));
    float roll = lerp(params.start_roll, params.end_roll, a);
    float c = cos(roll), s = sin(roll);
    Slice slice;
    slice.origin = hermite_point(a);
    slice.right = (c * right - s * up) * params.scale_right;
    slice.up = (c * up + s * right) * params.scale_up;
    return slice;
}

float3 slice_point(Slice s, float across, float lift) {
    return s.origin + s.right * across + s.up * lift;
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (id.x >= params.count) return;
    Posed_Vertex rest = posed_load(params.rest, id.x);
    float3 p = rest.position;
    float along = dot(p, params.forward), across = dot(p, params.right), lift = dot(p, params.mesh_up);
    float a = params.span != 0.0 ? (along - params.low) / params.span : 0.0;
    Slice here = bend_slice(a);
    // How the map stretches each axis of the mesh: right, up and back (-forward), a frame like X, Y, Z.
    const float STEP = 1e-3;
    float3 forward = float3(0.0);
    if (params.span != 0.0) {
        forward = (slice_point(bend_slice(a + STEP), across, lift) - slice_point(bend_slice(a - STEP), across, lift)) / (2.0 * STEP * params.span);
    }
    float3 jr = here.right, ju = here.up, jb = -forward;
    float det = dot(jr, cross(ju, jb));
    float3 n = unpack_normal(rest.normal);
    float3 bent = dot(n, params.right) * cross(ju, jb) + dot(n, params.mesh_up) * cross(jb, jr) - dot(n, params.forward) * cross(jr, ju);
    if (det < 0.0) bent = -bent;
    if (dot(bent, bent) > 1e-24) n = normalize(bent);
    float4 tangent = unpack_tangent(rest.tangent);
    float3 t = jr * dot(tangent.xyz, params.right) + ju * dot(tangent.xyz, params.mesh_up) - jb * dot(tangent.xyz, params.forward);
    t -= n * dot(n, t);
    if (dot(t, t) > 1e-24) tangent.xyz = normalize(t);
    Posed_Vertex now;
    now.position = slice_point(here, across, lift);
    now.normal = packSnorm2x16(oct_encode(n));
    now.tangent = pack_tangent(tangent.xyz, tangent.w);
    posed_store(params.written, id.x, now);
}
