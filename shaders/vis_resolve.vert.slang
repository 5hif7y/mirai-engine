#include "native.slang"
#include "visibility.slang"

// The export's first instance selects the program depth set by vis_classify.
[shader("vertex")]
float4 main(uint vertex_id : SV_VulkanVertexID, uint instance_id : SV_VulkanInstanceID) : SV_Position {
    float2 uv = float2((vertex_id << 1) & 2, vertex_id & 2);
    return float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, visibility_program_depth(instance_id), 1.0);
}
