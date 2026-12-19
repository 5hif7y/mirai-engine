#include "native.slang"
//! per surface program glass
// One layer of glass and lit blends, which let nothing through but where they
// do not cover, for the pass that lights them once per pixel: the nearest one in front of the opaque scene, or the nearest one
// behind the layer before it. The nearest one can also be a back face of the
// solid the camera may be in (params.medium): with nothing of it nearer, the
// camera is inside it and the view leaves it there (GBUFFER_GLASS_EXIT).
// layers: with the layers of its material in a target of their own
// (gbuffer_layers_pack), while some blended instance of the scene has them;
// the others keep only the unlit bit.
//! variant layers MIRAI_GLASS_LAYERS=1
#ifndef MIRAI_GLASS_LAYERS
#define MIRAI_MATERIAL_NO_LAYERS true
#endif
// It reports the levels it samples of each texture (texture_feedback in scene.slang).
#define MIRAI_TEXTURE_FEEDBACK
#include "raster.slang"
#include "gbuffer.slang"
#include "depth.slang"
#include "solid_cuts.slang"

struct Params_Block { uint peeled; uint medium; uint pad1; float medium_top; Solid_Cuts cuts; };
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] Texture2D<float4> g_depth : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<float4> nearer_depth : register(MIRAI_REGISTER(t, SLOT_PASS1), space0); // the layer before this one
// render.Gpu_Glass_Dispatch: a fragment of glass that refracts turns on the
// copy of the scene and the way through of its layer (glass_shade), from word
// GLASS_DISPATCH_THROUGH / 4, a dispatch of 4 words for each layer.
[[vk::binding(SLOT_PASS2, 0)]] RWStructuredBuffer<uint> glass_dispatch : register(MIRAI_REGISTER(u, SLOT_PASS2), space0);
#define GLASS_DISPATCH_THROUGH_WORD 8u

struct Stage_Output {
    [[vk::location(0)]] float4 out_albedo : SV_Target0;
    [[vk::location(1)]] float4 out_normal : SV_Target1;
    [[vk::location(2)]] float4 out_emission : SV_Target2;
    [[vk::location(3)]] uint2 out_ids : SV_Target3;
    [[vk::location(4)]] float out_depth : SV_Target4;
    [[vk::location(5)]] float4 out_specular : SV_Target5;
#ifdef MIRAI_GLASS_LAYERS
    [[vk::location(6)]] uint4 out_layers : SV_Target6;
#endif
};
[shader("fragment")]
Stage_Output main(Raster_Input input, float4 pixel_position : SV_Position, bool front_facing : SV_IsFrontFace) {
    Stage_Output output;
    input = raster_facing(input, front_facing);
    int2 p = int2(pixel_position.xy);
    float depth = fragment_depth(input);
    // Texture feedback has side effects. With discard in the peel, drivers may
    // defer the hardware depth test until after the whole surface program.
    float opaque = g_depth.Load(int3(p, 0)).r;
    if (behind_layer(depth, depth_distance(opaque))) discard;
    if (params.peeled != 0u && !behind_layer(depth, nearer_depth.Load(int3(p, 0)).r)) discard;
    uint bits = 0u;
    Material m = fragment_material(input);
    if (!material_layered(m)) discard;
    if (input.in_instance + 1u == params.medium && solid_cut_contains(params.cuts, input.in_world)) discard;
    if (!fragment_blended(input, m)) {
        if (input.in_instance + 1u != params.medium || m.alpha_mode != ALPHA_BLEND || !material_solid(m)) discard;
        if (frame.camera_position.y > params.medium_top + 0.25) discard;
        if (params.peeled != 0u && params.cuts.count == 0u) discard;
        bits = GBUFFER_GLASS_EXIT;
    }
    uint through = GLASS_DISPATCH_THROUGH_WORD + 4u * params.peeled;
    if (WaveActiveAnyTrue(m.transmission > 0.0) && WaveIsFirstLane() && glass_dispatch[through + 2u] == 0u) {
        uint2 groups = (uint2(frame.resolution) + 7u) / 8u;
        InterlockedMax(glass_dispatch[through], groups.x);
        InterlockedMax(glass_dispatch[through + 1u], groups.y);
        InterlockedMax(glass_dispatch[through + 2u], 1u);
    }
    Fragment f = fragment_evaluate(input, m, opaque);
    bits |= f.values.layers.bits;
    if (material_solid(m) && f.values.alpha >= 0.5 &&
        (meshes[instance_mesh(instances[input.in_instance])].flags & MESH_FLAG_CLOSED) == 0u)
        bits |= GBUFFER_GLASS_SHEET;
#ifdef MIRAI_GLASS_LAYERS
    output.out_layers = gbuffer_layers_pack(f.values.layers);
#endif
    output.out_albedo = float4(clamp(f.values.base_color, 0.0, 1.0), f.values.metallic);
    output.out_normal = gbuffer_normal_pack(f.normal, f.values.roughness, bits);
    output.out_emission = float4(f.values.emission, f.values.alpha);
    output.out_ids = uint2(input.in_material, input.in_instance);
    output.out_depth = depth;
    output.out_specular = specular_pack(f.values.f0, f.values.f90);
    return output;
}
