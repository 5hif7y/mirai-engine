// Reconstruct each visible triangle once per pixel. Screen derivatives require
// a fragment quad, while explicit gradients also work in a dense compute bin.
#define MIRAI_TEXTURE_FEEDBACK
#define MATERIAL_GRADIENTS
#define MIRAI_BATCHES
#ifdef MIRAI_VIS_SHADE
// Two bits cover all four modes. Unsampled bins can still read temporal marks.
#define MIRAI_VIS_UNSAMPLED (MIRAI_VIS_DIRECTIONAL || MIRAI_VIS_LISTED)
#define MIRAI_NO_LOCAL_LIGHTS (MIRAI_VIS_DIRECTIONAL && !MIRAI_VIS_LISTED)
#define MIRAI_LIGHTS_COMPACT (MIRAI_VIS_DIRECTIONAL && MIRAI_VIS_LISTED)
#include "raster.slang"
#include "vis_lighting.slang"
#ifdef MIRAI_INDEPENDENT_PIXELS
#ifdef MIRAI_HAS_SURFACE_PROGRAM
#define MIRAI_SIMPLE_INPUTS MIRAI_VIS_SIMPLE
#else
#define MIRAI_SIMPLE_INPUTS false
#endif
#endif
#else
#include "gbuffer_output.slang"
#include "pixel.slang"
struct Params_Block { uint program, quiet, decals, view; uint detailed; };
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS6, 0)]] Texture2D<float4> g_depth : register(MIRAI_REGISTER(t, SLOT_PASS6), space0);
#endif
#include "visibility.slang"
#include "decal_buffer.slang"

// The visible clusters (cull_bins.comp).
[[vk::binding(SLOT_PASS0, 0)]] StructuredBuffer<Visible_Cluster> visible : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<uint> visibility : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
#include <extension_vertex.slang>
#ifdef MIRAI_HOOK_VERTEX
#define MIRAI_READ_MOVED
[[vk::binding(SLOT_PASS4, 0)]] StructuredBuffer<uint> visible_moved : register(MIRAI_REGISTER(t, SLOT_PASS4), space0);
#endif
#include "gbuffer_build.slang"

// Interpolate each corner once for the pixel and its two footprint axes.
// All three positions use this triangle, including at seams and silhouettes.
Fragment visibility_surface(uint id, float2 pixel, bool owner, out Raster_Input input) {
    uint e = visibility_entry(id);
    Visible_Cluster entry = visible[e];
    Instance inst = scene_instance(entry.instance);
    if (MIRAI_SIMPLE_INPUTS) inst.pose_slot = INVALID;
    Mesh mesh = meshes[instance_mesh(inst)];
    Cluster cluster = cluster_at(entry.cluster);
    Cluster_Block block = visible_block(mesh, cluster, entry);
    Gbuffer_Cluster k = gbuffer_cluster_of(entry.instance, inst, mesh, entry.material, entry.along);
#ifdef MIRAI_HOOK_VERTEX
    if (instance_batched(entry.instance)) gbuffer_visible_moved(k, e);
#endif
    uint first = visibility_triangle(id) * 3u;
    bool mapped = !MIRAI_SIMPLE_INPUTS && (entry.program & VISIBLE_TANGENTS) != 0u;
    bool tangents = mapped;
#ifdef MIRAI_HAS_SURFACE_PROGRAM
    tangents = tangents || mirai_program_tangent;
#endif
    bool motion = owner && (frame.flags & FRAME_FLAG_MOTION) != 0u;
    Gbuffer_Corner corners[3];
    float4 clip[3];
    // Keep each corner statically indexed across the unrolled loops.
    [ForceUnroll] for (uint c = 0u; c < 3u; c++) {
        corners[c] = gbuffer_corner_place(inst, mesh, cluster, block, k, first + c, tangents, motion);
        clip[c] = view_clip(corners[c].world);
    }
    Visibility_Edges edges = visibility_edges(clip[0], clip[1], clip[2]);
    // Counter-clockwise on the screen is the front, as the raster takes it.
    bool front = visibility_counterclockwise(edges, clip[0]);
    // Edge functions are linear before the perspective divide.
    float3 at = visibility_weights(edges, pixel);
    float3 w = visibility_barycentrics(at);
    input.in_world = corners[0].world * w.x + corners[1].world * w.y + corners[2].world * w.z;
    input.in_clip = input.in_prev_clip = float4(0.0);
    if (motion) {
        float3 before = input.in_world;
        if (!k.still) {
            // A previous hook may use each corner's color as data, before interpolation.
            before = float3(0.0);
            [ForceUnroll] for (uint c = 0u; c < 3u; c++) {
                before += gbuffer_corner_world_previous(inst, k, corners[c]) * w[c];
            }
        }
        input.in_clip = view_clip_unjittered(input.in_world);
        input.in_prev_clip = view_clip_previous(before);
#ifdef MIRAI_VIS_SHADE
        motion_out[int2(pixel)] = visibility_motion(input.in_clip, input.in_prev_clip);
#endif
    }

    float3 wx = visibility_barycentrics(at + float3(edges.a.x, edges.b.x, edges.c.x) * (2.0 * frame.inv_resolution.x));
    float3 wy = visibility_barycentrics(at - float3(edges.a.y, edges.b.y, edges.c.y) * (2.0 * frame.inv_resolution.y));
    if (mirai_program_position_gradients) {
        material_world_gradients[0] = corners[0].world * wx.x + corners[1].world * wx.y + corners[2].world * wx.z - input.in_world;
        material_world_gradients[1] = corners[0].world * wy.x + corners[1].world * wy.y + corners[2].world * wy.z - input.in_world;
    } else {
        material_world_gradients[0] = material_world_gradients[1] = float3(0.0);
    }

    float3 normal = float3(0.0), normal_x = float3(0.0), normal_y = float3(0.0);
    float4 color = float4(0.0), tangent = float4(0.0);
    float2 uv = float2(0.0), uv_x = float2(0.0), uv_y = float2(0.0);
    float2 uv1 = float2(0.0), uv1_x = float2(0.0), uv1_y = float2(0.0);
    [ForceUnroll] for (uint c = 0u; c < 3u; c++) {
        Gbuffer_Corner p = corners[c];
        float3 n = transform_normal(inst.world_inv, p.v.normal);
        normal += n * w[c];
        normal_x += n * wx[c];
        normal_y += n * wy[c];
        color += p.v.color * w[c];
        if (tangents) tangent += instance_tangent(inst, k.mirrored, p.v.tangent) * w[c];
        if (mirai_program_uv0 || mapped || mirai_program_derivatives) {
            uv += p.v.uv * w[c];
            uv_x += p.v.uv * wx[c];
            uv_y += p.v.uv * wy[c];
        }
        if (mirai_program_uv1 || mapped || mirai_program_derivatives) {
            uv1 += p.v.uv1 * w[c];
            uv1_x += p.v.uv1 * wx[c];
            uv1_y += p.v.uv1 * wy[c];
        }
    }
    uint2 surface = MIRAI_SIMPLE_INPUTS ? uint2(0u) : corners[0].v.surface;
    input.in_normal = normal;
    input.in_vertex_color = color;
    input.in_color = (k.tinted ? color.rgb : float3(1.0)) * instance_tint(entry.instance, inst);
    // A far mesh: its emission joins that of the instance, and its roughness
    // and metallic replace those of its material.
    input.in_emission = instance_emission(inst) + ((surface.x & MESH_SURFACE_SET) != 0u ? surface_emission(surface.y) : float3(0.0));
    input.in_surface = surface.x;
    input.in_flags = k.flags;
    // A two-sided card may carry the normal of the plant it represents.
    // When it points more along the card than out of it, crossing its horizon
    // must not turn the whole plant upside down. Use the plane before sway.
    if ((entry.program & VISIBLE_TWO_SIDED) != 0u) {
        float3 face = cross(corners[1].rest - corners[0].rest, corners[2].rest - corners[0].rest);
        float along = dot(normal, face);
        if (2.0 * along * along < dot(face, face) * dot(normal, normal)) input.in_flags |= RASTER_FLAG_TANGENTIAL;
    }
    input.in_uv = uv;
    input.in_material = k.material;
    input.in_instance = entry.instance;
    input.in_uv1 = uv1;
    input.in_tangent = tangent;
    input = raster_facing(input, front);
    material_uv_gradients[0] = float4(uv_x - uv, uv_y - uv);
    material_uv_gradients[1] = float4(uv1_x - uv1, uv1_y - uv1);
    float3 interpolated = normalize(input.in_normal);
    material_normal_gradients[0] = normalize(normal_x) - interpolated;
    material_normal_gradients[1] = normalize(normal_y) - interpolated;

    uint offset = entry.program >> VISIBLE_OVERRIDE_SHIFT;
    uint given = MIRAI_SIMPLE_INPUTS || offset == 0u ? 0u : inst.material_values + offset;
    Material m = material_row_at(input.in_material, inst.material_values, given);
    if (MIRAI_SIMPLE_INPUTS) m.textures[MATERIAL_MAP_NORMAL] = INVALID;
#ifdef MIRAI_VIS_SHADE
    if (MIRAI_VIS_SIMPLE_LAYERS) m.layers &= MATERIAL_LAYER_COAT | MATERIAL_LAYER_UNLIT;
#endif
    texture_feedback_quiet = !owner || params.quiet != 0u;
    float3 to_camera = to_eye(input.in_world);
    float3 n;
    Mirai_Surface_Context ctx = fragment_context(input, inst, m, to_camera, n);
    Fragment f = fragment_evaluate(input, m, to_camera, ctx, n, given);
    if (MIRAI_DECALS) {
        decal_apply(f, int2(pixel), fragment_turned(input, to_camera) ? -interpolated : interpolated);
    }
    return f;
}

#ifndef MIRAI_INDEPENDENT_PIXELS
[[vk::binding(SLOT_PASS3, 0)]] StructuredBuffer<float> program_details : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);
#include "vis_key.slang"

// Each distinct triangle runs over a complete quad, extrapolating its own
// attributes across UV seams and silhouettes. Only owners report feedback
// or write lighting, including when the other lanes belong to another view.
bool visibility_fragment(float2 pixel, out Raster_Input input, out Fragment result) {
    int2 p = int2(pixel);
    uint id = IsHelperLane() ? 0u : visibility.Load(int3(p, 0));
    if (id != 0u && (params.view != 0u
#ifdef MIRAI_VIS_SHADE
        || (frame.flags & FRAME_FLAG_NESTED) != 0u
#endif
        ) && pixel_view(p) != params.view) id = 0u;
    if (id != 0u && visibility_key(p, id) != params.program) id = 0u;
    uint pending = id;
    result = (Fragment)0;
    input = (Raster_Input)0;
    for (uint round = 0u; round < 4u; ++round) {
        uint a = QuadReadLaneAt(pending, 0u), b = QuadReadLaneAt(pending, 1u);
        uint c = QuadReadLaneAt(pending, 2u), d = QuadReadLaneAt(pending, 3u);
        uint leader = a != 0u ? a : b != 0u ? b : c != 0u ? c : d;
        if (leader == 0u) break;
        bool own = leader == pending;
        Raster_Input lane;
        Fragment f = visibility_surface(leader, pixel, own, lane);
        if (own) {
            result = f;
            input = lane;
            pending = 0u;
        }
    }
    // Discard can demote to a helper. The caller also exits before lighting.
    return id != 0u;
}
#endif
