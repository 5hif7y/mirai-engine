#include "native.slang"
// unlayered: while no instance with layers or a thin diffuse transmission is in
// sight (gbuffer.slang).
//! constant unlayered MIRAI_GBUFFER_NO_LAYERS
// coat: the light around the coat too, which composite.comp then takes from
// the points instead of reading the probe volume at each coated pixel.
//! variant coat MIRAI_COAT_POINTS=1
// The light the probe volume gives each point of contact.comp, around its
// normal and the specular lobe of its roughness (and of its coat, with coat), bent along an anisotropic
// lobe as composite.comp bends it, which contact_pixels.comp takes to the
// pixels. Apart from the rays of contact.comp, which would leave
// it fewer registers.
#include "probe_light.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1

// scale: the pixels across a point, 1 or 2.
struct Params_Block { uint scale; uint pad0; uint pad1; uint pad2; };
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
#define GBUFFER_NORMAL SLOT_PASS0
#include "gbuffer.slang"
#include "pixel.slang"
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<float4> g_depth : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
// rgb: the irradiance around the normal / the light around the specular lobe / the irradiance on the back side of thin surfaces.
[[vk::binding(SLOT_PASS3, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> out_irradiance : register(MIRAI_REGISTER(u, SLOT_PASS3), space0);
[[vk::binding(SLOT_PASS5, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> out_specular : register(MIRAI_REGISTER(u, SLOT_PASS5), space0);
[[vk::binding(SLOT_PASS6, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> out_back : register(MIRAI_REGISTER(u, SLOT_PASS6), space0);
#ifdef MIRAI_COAT_POINTS
// rgb: the light around the coat, or around the specular lobe where there is none.
[[vk::binding(SLOT_PASS7, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> out_coat : register(MIRAI_REGISTER(u, SLOT_PASS7), space0);
#endif

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 dispatch_id : SV_DispatchThreadID) {
    int2 q = int2(dispatch_id.xy);
    int scale = int(params.scale);
    if (any(q >= (int2(frame.resolution) + scale - 1) / scale)) return;
    int2 p = q * scale;
    float depth = g_depth.Load(int3(p, 0)).r;
    if (depth_empty(depth)) {
        out_irradiance[q] = float4(0.0);
        out_specular[q] = float4(0.0);
        if (!MIRAI_GBUFFER_NO_LAYERS) out_back[q] = float4(0.0);
#ifdef MIRAI_COAT_POINTS
        if (!MIRAI_GBUFFER_NO_LAYERS) out_coat[q] = float4(0.0);
#endif
        return;
    }
    Pixel pixel = pixel_at(p, (float2(p) + 0.5) * frame.inv_resolution, depth);
    float4 normal = gbuffer_normal_roughness(p);
    Shading s = shading_surface(pixel.position, normal.xyz, -pixel.view, float3(0.0), 0.0, normal.w);
    // The light around an anisotropic lobe comes from its bent reflection; thin surfaces also gather back-side irradiance here.
    Material_Layers layers = gbuffer_layers(p, gbuffer_bits_unpack(gbuffer_normal_texel(p)));
    uint read = MATERIAL_LAYER_ANISOTROPY | MATERIAL_LAYER_DIFFUSE_TRANSMISSION;
#ifdef MIRAI_COAT_POINTS
    read |= MATERIAL_LAYER_COAT;
#endif
    layers.bits &= read;
    shading_layers(s, layers, 0.0);
    uint wants = INDIRECT_DIFFUSE | INDIRECT_SPECULAR;
#ifdef MIRAI_COAT_POINTS
    if (s.coat > 0.0) wants |= INDIRECT_COAT;
#endif
    // Read where the point rests: the probes see what rests around it.
    Indirect light = indirect_lobes(pixel.position - pixel_rest(p, depth), normal.xyz, -pixel.view, s, wants, 1.0);
    out_irradiance[q] = float4(light.irradiance, 1.0);
    out_specular[q] = float4(light.radiance, 1.0);
    if (!MIRAI_GBUFFER_NO_LAYERS) out_back[q] = float4(light.back_irradiance, 0.0);
#ifdef MIRAI_COAT_POINTS
    // A coated pixel next to a point without coat takes its specular light,
    // which is around the same mirror direction, rather than none.
    if (!MIRAI_GBUFFER_NO_LAYERS) out_coat[q] = float4(s.coat > 0.0 ? light.coat_radiance : light.radiance, 0.0);
#endif
}
