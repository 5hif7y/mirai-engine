#include "native.slang"
// The depth of the Surface program of each pixel of the visibility target
// (visibility_program_depth; 0 for a material without one), as the cull
// listed it with its cluster: the resolve of each program draws where this
// depth is its own, so the pixels of the others are rejected before its
// fragments run. A pixel without a triangle keeps the depth the pass clears
// to, which no program has.
//
// A program with a detail (render.Program.detail) gives its pixels to the
// resolve of its row where a pixel spans more than twice that detail, and
// between once and twice it in the pattern of the fade (fade_pixel_left),
// which the TAA blends: what the program adds there is finer than a pixel.
#include "visibility.slang"

// detailed: the depth is that of the raster of the view, and programs take their detail.
#include "decal_textures.slang"
struct Params_Block {
    uint detailed, partial, decals, scatter;
    uint4 raster[8];
};
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
// The visible clusters (cull_bins.comp).
[[vk::binding(SLOT_PASS0, 0)]] StructuredBuffer<Visible_Cluster> visible : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<uint> visibility : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
// The detail of each Surface program by its id, metres; 0: none (render.program_details).
[[vk::binding(SLOT_PASS2, 0)]] StructuredBuffer<float> program_details : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
// The reversed depth the raster of the visibility target left.
[[vk::binding(SLOT_PASS3, 0)]] Texture2D<float> depth : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);

#include "vis_key.slang"
[shader("fragment")]
float main(float4 pixel : SV_Position) : SV_Depth {
    int2 at = int2(pixel.xy);
    uint id = visibility.Load(int3(at, 0));
    if (id == 0u) discard;
    uint key = visibility_key(at, id);
    bool skin = params.scatter != 0u && (visible[visibility_entry(id)].program & VISIBLE_SUBSURFACE) != 0u;
    if (params.partial != 0u && !skin && (params.raster[key >> 7u][(key >> 5u) & 3u] & (1u << (key & 31u))) == 0u) {
        if (params.decals == 0u) discard;
        int3 p = int3(at, 0);
        float coverage = decal_color.Load(p).a + decal_normal.Load(p).a + decal_surface.Load(p).a;
        if (params.decals == 2u) coverage += decal_emission.Load(p).a;
        if (coverage == 0.0) discard;
    }
    return visibility_program_depth(key);
}
