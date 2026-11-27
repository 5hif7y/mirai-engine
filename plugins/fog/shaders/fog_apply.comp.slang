//! mirai needs nested_views
#include "native.slang"
// The fog over the lit image (fog.fog_record): what lies behind it dimmed by
// what it lets through, and the light it turns towards the eye added, read
// from the grid and the slices past it at the depth of each pixel. What
// nothing was drawn on takes them all, to the end of the view. With glass in
// view it runs on each side of the nearest layer: behind it, over the opaque
// scene, the fog from the layer on, which the glass lets through; in front,
// over the lit glass, the fog from the eye to it.
#include "fog.slang"
#include "depth.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1

[[vk::binding(SLOT_PASS0, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> image : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture3D<float4> seen : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] Texture2D<float4> linear_depth : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_PASS4, 0)]] Texture2D<float4> glass_depth : register(MIRAI_REGISTER(t, SLOT_PASS4), space0);

// Of what an rgba16f image holds.
#define FOG_IMAGE_MOST 65000.0


[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    int2 p = int2(id.xy);
    if (any(p >= int2(frame.resolution))) return;
    float2 uv = (float2(p) + 0.5) * frame.inv_resolution;
    float layer = fog.side != FOG_SIDE_ALL ? glass_depth.Load(int3(p, 0)).r : 0.0;
    float4 color = image[p];
    if (fog.side == FOG_SIDE_FRONT) {
        if (!(layer > 0.0)) return;
        float4 front = media_seen(seen, fog_grid(), uv, layer, false);
        image[p] = float4(color.rgb * front.a + front.rgb, color.a);
        return;
    }
    // What lies from the eye to the glass goes over it later.
    float depth = linear_depth.Load(int3(p, 0)).r;
    float4 fog_seen = media_seen_from(seen, fog_grid(), uv, layer, depth_distance(depth), depth_empty(depth));
    image[p] = float4(min(color.rgb * fog_seen.a + fog_seen.rgb, FOG_IMAGE_MOST), color.a);
}
