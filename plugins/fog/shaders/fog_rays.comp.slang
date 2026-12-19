//! mirai needs nested_views
#include "native.slang"
//! variant hw MIRAI_HW_RT=1
// The shadows the cells of the grid take through rays (fog.fog_record), at
// a cell of these for each 2 x 2 x 2 of the grid, of the blocks the eye sees
// that a light with shadows reaches, or that the sun lights in a view that
// drew no level of its maps: at one of its cells in each frame, the eight
// over eight frames, kept over frames by fog.HISTORY where it was, what the
// lights with shadows give it through their rays and what they would give it
// with nothing in their way, and what of the sun reaches it. fog_lit_cut
// weighs the light of those lights at each cell of the grid by the first
// over the second, read between these cells, so that each cell keeps the
// shape of their light and the shadows come from a ray for eight cells.
// Where what casts their shadows or the lights changed, a cell keeps nothing
// and takes two places.
#define SUN_SHADOW_SLOT SLOT_PASS5
#include "media.slang"
#include <extension_hooks.slang>
#define FOG_VOLUMES_SLOT SLOT_PASS2
#define FOG_DEPTH
[[vk::binding(SLOT_PASS6, 0)]] Texture2D<float4> linear_depth : register(MIRAI_REGISTER(t, SLOT_PASS6), space0);
#include "fog_cells.slang"
#define MIRAI_GROUP_X 4
#define MIRAI_GROUP_Y 4
#define MIRAI_GROUP_Z 4

// x the luminance the lights with shadows give a point of the cell through
// their rays, y the same with nothing in their way, z what of the sun
// reaches it, w 1 where it holds them; all 0 where none is taken.
[[vk::binding(SLOT_PASS0, 0)]] [[vk::image_format("rgba16f")]] RWTexture3D<float4> rays_now : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture3D<float4> rays_before : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS3, 0)]] Texture3D<uint> blocks : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);

// The cells of these: one for each 2 x 2 x 2 of the grid.
uint3 fog_rays_size() { return (fog.grid.xyz + 1u) / 2u; }

// What the frame before left where the middle of a cell of these was then;
// false when the view keeps none or it was outside them.
bool fog_rays_before(uint3 c, out float4 before) {
    before = float4(0.0);
    if (fog.kept == 0u) return false;
    float3 cells = float3(fog_rays_size()) * 2.0;
    float2 uv = (float2(c.xy) * 2.0 + 1.0) / float2(fog.grid.xy);
    float3 middle = position_from_depth(uv, fog_slice_depth(float(c.z) * 2.0 + 1.0));
    float4 clip = view_clip_previous(middle);
    if (!(clip.w > 1e-6)) return false;
    float depth = dot(frame.prev_depth_plane.xyz, middle) + frame.prev_depth_plane.w;
    float s = media_depth_slice(fog_grid(), depth);
    float2 at_uv = float2(clip.x / clip.w * 0.5 + 0.5, 0.5 - clip.y / clip.w * 0.5);
    float3 at = float3(at_uv * float2(fog.grid.xy) / cells.xy, s / cells.z);
    if (any(at < 0.0) || any(at > 1.0)) return false;
    before = rays_before.SampleLevel(linear_sampler, at, 0.0);
    return before.w >= 0.99;
}

// What the lights with shadows give a point through their rays and with
// nothing in their way, and what of the sun reaches it.
float3 fog_rays_at(float3 at, float3 eye_ray, float width, bool shadowed, bool sun, inout bool changed) {
    float3 taken = float3(0.0, 0.0, 1.0);
    if (shadowed) {
        Shading s = shading_medium(at, -eye_ray, 0.0, width);
        [loop]
        for (uint k = 0u; k < 2u; k++) {
            uint which = LIGHTS_LOCAL | LIGHTS_SCATTERED | LIGHTS_SHADOWED | (k == 0u ? LIGHTS_CHANGES : LIGHTS_UNSHADOWED);
            float light = luminance(direct_lighting(s, 0.0, MEDIA_LIGHT_BUDGET, which, float2(-1.0, 0.0), changed));
            if (k == 0u) taken.x = light;
            else taken.y = light;
        }
    }
    if (sun) taken.z = media_sun_through(at, changed);
    return taken;
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 c : SV_DispatchThreadID) {
    if (any(c >= fog_rays_size())) return;
    uint word = blocks.Load(int4(int3(c / 2u), 0));
    bool lit = (word & (FOG_BLOCK_MEDIUM | FOG_BLOCK_SEEN)) == (FOG_BLOCK_MEDIUM | FOG_BLOCK_SEEN);
    bool shadowed = lit && (word & FOG_BLOCK_SHADOWED) != 0u && frame.light_nodes != 0u;
    bool sun = lit && fog_sun_traced();
    if (!shadowed && !sun) {
        rays_now[c] = float4(0.0);
        return;
    }
    float4 before;
    bool held = fog_rays_before(c, before);
    bool changed = false;
    float3 sum = float3(0.0);
    uint count = 1u;
    uint stratum = frame.frame_index & 7u;
    [loop]
    for (uint k = 0u; k < count; k++) {
        // The cell of the eight this frame, and on a miss the one across from it.
        uint s = k == 0u ? stratum : 7u - stratum;
        uint3 id = min(c * 2u + uint3(s & 1u, (s >> 1u) & 1u, s >> 2u), fog.grid.xyz - 1u);
        float2 uv;
        float3 at = fog_cell_sample(id, fog_steady_offset(), uv);
        float2 middle_uv;
        float depth;
        float3 middle = fog_cell_center(id, middle_uv, depth);
        float width, radius, footprint;
        fog_cell_size(id, middle_uv, depth, middle, width, radius, footprint);
        media_across = width;
        media_set_froxel_filter(radius, width);
        sum += fog_rays_at(at, view_direction(uv), width, shadowed, sun, changed);
        if (k == 0u && (changed || !held)) count = 2u;
    }
    float4 now = float4(sum / float(count), 1.0);
    if (held && !changed) now = lerp(now, before, FOG_HISTORY_WEIGHT);
    rays_now[c] = float4(finite_or_zero(now.xyz), 1.0);
}
