#include "native.slang"
// Clear each sun level to far depth before rasterizing its clusters.
#include "shadow_maps.slang"
#include "shadow_cull.slang"

[shader("vertex")]
float4 main(uint vertex_id : SV_VulkanVertexID, uint instance_id : SV_VulkanInstanceID) : SV_Position {
    if (vertex_id >= 6u || instance_id >= params.draw_count) return float4(2.0, 2.0, 2.0, 1.0);
    float2 at = float2(vertex_id == 1u || vertex_id >= 4u ? 1.0 : 0.0, vertex_id == 2u || vertex_id == 3u || vertex_id == 5u ? 0.0 : 1.0);
    Shadow_Map m = sun_level(instance_id);
    float2 texel = float2(m.rect.xy) + at * float(m.rect.z);
    return float4(2.0 * texel.x / float(SHADOW_ATLAS) - 1.0, 1.0 - 2.0 * texel.y / float(SHADOW_ATLAS_HEIGHT), 0.0, 1.0);
}
