#include "native.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1
#define MIRAI_VIS_SHADE
#define MIRAI_IMPORT
#define GBUFFER_ALBEDO SLOT_PASS0
#define GBUFFER_NORMAL SLOT_PASS1
#define GBUFFER_EMISSION SLOT_PASS3
#include "vis_lighting.slang"

#define VIS_BIN_SLOT SLOT_TLAS_NODES
#include "vis_work.slang"
[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 group : SV_GroupID, uint lane : SV_GroupIndex) {
    uint2 pixel;
    if (!visibility_pixel(group, lane, pixel)) return;
    int2 p = int2(pixel);
    float depth = opaque_depth_at(g_depth, p);
    if (depth_empty(depth)) {
        image_out[p] = visibility_background(p);
        return;
    }
    float2 uv = (float2(p) + 0.5) * frame.inv_resolution;
    float2 motion = frame.debug_view == DEBUG_MOTION ? g_motion.Load(int3(p, 0)) : float2(0.0);
    image_out[p] = illuminate(p, pixel_at(p, uv, depth), gbuffer_read(p), depth, motion);
}
