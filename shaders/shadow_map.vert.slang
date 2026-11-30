#include "native.slang"
// The squares of the atlas the maps of the shadows a frame draws clear
// (shadow_maps.slang), before the raster of their clusters (vis_raster.vert
// shadow): an instance for each map drawn, the words of the buffer of the
// maps from params.draws, the square of its map at the far depth.
#include "shadow_maps.slang"
#include "shadow_cull.slang"
[[vk::binding(SLOT_PASS0, 0)]] StructuredBuffer<uint4> shadow_data : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);

[shader("vertex")]
float4 main(uint vertex_id : SV_VulkanVertexID, uint instance_id : SV_VulkanInstanceID) : SV_Position {
    if (vertex_id >= 6u || instance_id >= params.draw_count) return float4(2.0, 2.0, 2.0, 1.0);
    float2 at = float2(vertex_id == 1u || vertex_id >= 4u ? 1.0 : 0.0, vertex_id == 2u || vertex_id == 3u || vertex_id == 5u ? 0.0 : 1.0);
    Shadow_Map m = shadow_map_at(shadow_data, params.rows, shadow_word(shadow_data, params.draws + instance_id));
    float2 texel = float2(m.rect.xy) + at * float(m.rect.z);
    return float4(2.0 * texel.x / float(SHADOW_ATLAS) - 1.0, 1.0 - 2.0 * texel.y / float(SHADOW_ATLAS_HEIGHT), 0.0, 1.0);
}
