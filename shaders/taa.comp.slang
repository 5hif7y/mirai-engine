#include "native.slang"
// Temporal anti-aliasing and upscaling (TAAU). Each output pixel reconstructs
// the current frame from the jittered render-resolution samples around it
// (Gaussian-weighted), reprojects the output-resolution history with an
// anti-ringed Catmull-Rom filter in luminance-compressed space and clips it to
// the YCoCg neighborhood box. Blending happens in a luminance-compressed space
// of exposed light so outliers bright on screen do not ghost, whatever the
// light scale; the history stays in render units, with the depth of each pixel
// in its alpha: where it shows something nearer than everything around the
// pixel now, and wider than a pixel, what stood in front moved away, and the
// pixel starts again from this frame.
//
// History accumulation transitions smoothly with screen-space motion speed: a
// still pixel averages up to TAA_STILL_FRAMES (four rounds of the sixteen
// jitter points), while faster motion tapers the frame cap down to keep
// translating surfaces crisp, with contrast-adaptive sharpening offsetting
// subpixel resampling blur on mid-contrast detail. High-contrast flickering
// edges whose history remains inside the local neighborhood damp their blend
// rate so thin foliage and shadow borders stay stable while moving. A pixel
// whose shadow changed because its caster moved (direct_marks) suppresses
// extra accumulation so moving shadows leave no trail.
//
// Light that changes without motion (caustics, shafts, wisps, a light turned
// up) leaves no mark. Its history is told apart at low frequency: the history
// blurred over the footprint of the samples around the pixel is clamped to the
// box of their 2x2 means, and what the clamp removes of the difference between
// the two is the share of the history that is rejected. A change whose sign
// flips from the frame before is flicker, which the history averages instead.
// A thin feature (a ridge of luminance one sample wide) locks the history of
// its pixel, which then keeps its own value past the box, until the shading
// changes, something reactive covers it or it fades.
#include "scene.slang"
#include "grid.slang"
#include "pixel.slang"
#include "gbuffer.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1

struct Params_Block {
    float history_valid;
    float feedback;      // base weight of the current frame at full sample coverage
    float clip_gamma;    // base variance box size in standard deviations
    float reactive;      // 1: reactive holds where the Blend stage drew this frame
    float shadows;       // 1: direct_marks holds the marks of the direct light of this frame
    uint glass;          // the nearest glass layer was drawn this frame
    float shading;       // 1: shading changes reject history and thin features lock it; 0: neither
    float pad;
};
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] Texture2D<float4> current_color : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<float4> g_motion : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] Texture2D<float4> g_depth : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_PASS3, 0)]] Texture2D<float4> history : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);
[[vk::binding(SLOT_PASS4, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> out_color : register(MIRAI_REGISTER(u, SLOT_PASS4), space0);
// The share of each render pixel the Blend stage covered: it moves with no motion vectors, so the history keeps less of it.
[[vk::binding(SLOT_PASS5, 0)]] Texture2D<float4> reactive : register(MIRAI_REGISTER(t, SLOT_PASS5), space0);
// Of the history of each pixel, of the last frame and of this one: x the
// frames it holds; y its detail (taa_detail): the lock of a thin feature (0
// to 1) and the sign of the change of its shading at low frequency, while
// that rejected some of it.
[[vk::binding(SLOT_PASS6, 0)]] Texture2D<float2> previous_frames : register(MIRAI_REGISTER(t, SLOT_PASS6), space0);
[[vk::binding(SLOT_PASS7, 0)]] [[vk::image_format("rg16f")]] RWTexture2D<float2> out_frames : register(MIRAI_REGISTER(u, SLOT_PASS7), space0);
// 1 where a sample of the direct light of the pixel met what changed.
[[vk::binding(SLOT_PASS8, 0)]] Texture2D<float4> direct_marks : register(MIRAI_REGISTER(t, SLOT_PASS8), space0);
[[vk::binding(SLOT_PASS9, 0)]] Texture2D<float4> glass_normal : register(MIRAI_REGISTER(t, SLOT_PASS9), space0);
[[vk::binding(SLOT_GLASS_DEPTH, 0)]] Texture2D<float4> glass_depth : register(MIRAI_REGISTER(t, SLOT_GLASS_DEPTH), space0);

// Output-pixel speed range over which accumulation transitions from still to fast motion.
static const float TAA_MOTION_START = 0.02;
static const float TAA_MOTION_END = 3.0;
static const float TAA_STILL_FRAMES = 64.0;
// Frame cap raised smoothly for in-box high-contrast edges that flicker while moving.
static const float TAA_FLICKER_FRAMES = 28.0;
// Variance box size a still pixel widens to as its history fills (TAA_STILL_WIDEN frames),
// preventing jitter-induced clipping jumps on sharp subpixel edges.
static const float TAA_STILL_GAMMA = 3.0;
static const float TAA_STILL_WIDEN = 16.0;
// Maximum negative neighbor weight for contrast-adaptive sharpening during motion.
static const float TAA_SHARPEN = 0.14;
// The box of the shading widens by this share of the range of the samples
// around and by TAA_REJECT_FLOOR (compressed units): the jitter of a still
// edge and the quantization of the image reject nothing.
static const float TAA_REJECT_SPREAD = 0.25;
static const float TAA_REJECT_FLOOR = 0.004;
// Of the rejection of a change whose sign flips from the frame before (flicker), what is kept.
static const float TAA_FLICKER_REJECT = 0.25;
// A change that rejects more of the history than this keeps its sign for the next frame.
static const float TAA_CHANGE_KEPT = 0.1;
// A neighbour of the sample at the pixel within this share of the range of
// the 3x3 around of its luminance is like it; a thin feature has no 2x2 of
// samples alike that holds it.
static const float TAA_LOCK_ALIKE = 0.9;
// The 2x2 squares of a 3x3 (row by row) that hold its middle, a bit each.
static const uint TAA_SQUARES[4] = {0x1Bu, 0x36u, 0xD8u, 0x1B0u};
// Of a lock (0 to 1), what a frame takes away while nothing kills it: a full
// one fades in 320 frames, twenty rounds of the jitter. Past half it holds.
static const float TAA_LOCK_FADE = 0.1 / 32.0;

float3 compress(float3 c) { c = max(c, float3(0.0)) * frame.exposure; return c / (1.0 + luminance(c)); }
float3 expand(float3 c) { return c / (max(1.0 - luminance(c), 1e-4) * frame.exposure); }

// Five bilinear taps approximating a 4x4 Catmull-Rom filter in compressed space,
// clamped to the local tap range to prevent dark and bright ringing halos.
float3 sample_catmull_rom(float2 uv, float2 size) {
    float2 position = uv * size;
    float2 center = floor(position - 0.5) + 0.5;
    float2 f = position - center;
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
    float2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
    float2 w3 = f * f * (-0.5 + 0.5 * f);
    float2 w12 = w1 + w2;
    float2 half_texel = 0.5 / size;
    float2 tc12 = clamp((center + w2 / w12) / size, half_texel, 1.0 - half_texel);
    float2 tc0 = clamp((center - 1.0) / size, half_texel, 1.0 - half_texel);
    float2 tc3 = clamp((center + 2.0) / size, half_texel, 1.0 - half_texel);
    float3 s0 = compress(history.SampleLevel(linear_sampler, float2(tc12.x, tc0.y), 0.0).rgb);
    float3 s1 = compress(history.SampleLevel(linear_sampler, float2(tc0.x, tc12.y), 0.0).rgb);
    float3 s2 = compress(history.SampleLevel(linear_sampler, float2(tc12.x, tc12.y), 0.0).rgb);
    float3 s3 = compress(history.SampleLevel(linear_sampler, float2(tc3.x, tc12.y), 0.0).rgb);
    float3 s4 = compress(history.SampleLevel(linear_sampler, float2(tc12.x, tc3.y), 0.0).rgb);
    float k0 = w12.x * w0.y;
    float k1 = w0.x * w12.y;
    float k2 = w12.x * w12.y;
    float k3 = w3.x * w12.y;
    float k4 = w12.x * w3.y;
    float3 filtered = (s0 * k0 + s1 * k1 + s2 * k2 + s3 * k3 + s4 * k4) / (k0 + k1 + k2 + k3 + k4);
    float3 tap_min = min(min(min(s0, s1), min(s3, s4)), s2);
    float3 tap_max = max(max(max(s0, s1), max(s3, s4)), s2);
    return clamp(filtered, tap_min, tap_max);
}

// The history blurred over the footprint of the 3x3 samples about the pixel
// (render pixels around uv), in compressed YCoCg: four bilinear taps half a
// sample off each way, a tent over the samples as their 2x2 means are.
float3 history_blurred(float2 uv) {
    float2 o = 0.5 * frame.inv_resolution;
    float3 sum = compress(history.SampleLevel(linear_sampler, uv + float2(-o.x, -o.y), 0.0).rgb);
    sum += compress(history.SampleLevel(linear_sampler, uv + float2(o.x, -o.y), 0.0).rgb);
    sum += compress(history.SampleLevel(linear_sampler, uv + float2(-o.x, o.y), 0.0).rgb);
    sum += compress(history.SampleLevel(linear_sampler, uv + float2(o.x, o.y), 0.0).rgb);
    return to_ycocg(0.25 * sum);
}

// How thin the feature at the middle of a 3x3 of luminances is (row by row,
// the middle at 4): 0 unless it stands out of the samples unlike it, above or
// below them all, and no 2x2 of samples like it holds it; else its contrast.
float thin_feature(float l[9]) {
    float low = l[0], high = l[0];
    for (int i = 1; i < 9; i++) { low = min(low, l[i]); high = max(high, l[i]); }
    if (!(high - low > 1e-4)) return 0.0;
    uint alike = 1u << 4u;
    float unlike_low = 1e30, unlike_high = 0.0;
    for (int i = 0; i < 9; i++) {
        if (i == 4) continue;
        if (abs(l[i] - l[4]) / (high - low) < TAA_LOCK_ALIKE) {
            alike |= 1u << uint(i);
        } else {
            unlike_low = min(unlike_low, l[i]);
            unlike_high = max(unlike_high, l[i]);
        }
    }
    if (!(l[4] > unlike_high || l[4] < unlike_low)) return 0.0;
    for (int k = 0; k < 4; k++) {
        if ((alike & TAA_SQUARES[k]) == TAA_SQUARES[k]) return 0.0;
    }
    return 1.0 - low / max(high, 1e-6);
}

// The detail of a pixel is its lock where its shading kept still, and the
// lock moved two on, positive or negative as its shading went, where it
// changed: so linear filtering is never needed, the history reads it at the
// nearest pixel.
float taa_detail(float lock, float turn) { return turn == 0.0 ? lock : turn * (2.0 + lock); }
float taa_detail_lock(float detail) { float a = abs(detail); return saturate(a >= 1.5 ? a - 2.0 : a); }
float taa_detail_turn(float detail) { return abs(detail) >= 1.5 ? sign(detail) : 0.0; }

float3 clip_to_box(float3 history_value, float3 box_min, float3 box_max) {
    float3 center = 0.5 * (box_max + box_min);
    float3 extent = 0.5 * (box_max - box_min) + 1e-5;
    float3 offset = history_value - center;
    float3 units = abs(offset / extent);
    float largest = max(units.x, max(units.y, units.z));
    return largest > 1.0 ? center + offset / largest : history_value;
}

// The samples about the pixels of a group, read once for all of them: their
// colors compressed and their depth. The output is never smaller than the
// render grid, so the samples nearest the pixels of a group span at most as
// many as the group has pixels across, and one more on each side.
static const int TAA_HELD = int(MIRAI_GROUP_X) + 2;
groupshared float4 held_samples[TAA_HELD * TAA_HELD];
groupshared float3 held_motion[TAA_HELD * TAA_HELD];

// The water grid recentres in whole cells as the camera moves. Its vertices
// are not material points. Reproject the actual interface in world space,
// independently of the mesh translation, opaque motion and sky behind it.
float3 temporal_motion(int3 q, inout float depth) {
    if (params.glass != 0u) {
        float sheet = glass_depth.Load(q).r;
        if (sheet > 0.0 && (gbuffer_bits_unpack(glass_normal.Load(q)) & GBUFFER_GLASS_SHEET) != 0u) {
            depth = sheet;
            float2 uv = (float2(q.xy) + 0.5) * frame.inv_resolution;
            float4 clip = view_clip_previous(position_from_depth(uv, sheet));
            float2 before = clip.w > 1e-5 ? clip.xy / clip.w * float2(0.5, -0.5) + 0.5 : float2(-1.0);
            return float3(before - uv + frame.jitter.xy * frame.inv_resolution, 1.0);
        }
    }
    return float3(g_motion.Load(q).rg, 0.0);
}

// Continuous position of an output pixel in the render grid. The jittered
// projection moves content by +jitter, so sample i shows the unjittered point
// i + 0.5 - jitter.
float2 render_place(int2 p, int2 out_size) { return (float2(p) + 0.5) / float2(out_size) * frame.resolution - 0.5 + frame.jitter.xy; }

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 dispatch_id : SV_DispatchThreadID, uint3 group : SV_GroupID, uint lane : SV_GroupIndex) {
    int2 p = int2(dispatch_id.xy);
    int2 out_size = texture_size(out_color);
    int2 in_size = int2(frame.resolution);
    int2 first = int2(floor(render_place(int2(group.xy) * int2(MIRAI_GROUP_X, MIRAI_GROUP_Y), out_size) + 0.5)) - 1;
    for (int i = int(lane); i < TAA_HELD * TAA_HELD; i += int(MIRAI_GROUP_X * MIRAI_GROUP_Y)) {
        int3 q = int3(clamp(first + int2(i % TAA_HELD, i / TAA_HELD), int2(0), in_size - 1), 0);
        float depth = g_depth.Load(q).r;
        held_motion[i] = temporal_motion(q, depth);
        held_samples[i] = float4(compress(current_color.Load(q).rgb), depth);
    }
    GroupMemoryBarrierWithGroupSync();
    if (any(((p) >= (out_size)))) return;
    float2 uv = (float2(p) + 0.5) / float2(out_size);
    float2 ip = render_place(p, out_size);
    int2 base = int2(floor(ip + 0.5));
    int2 from = clamp(base - first, int2(1), int2(TAA_HELD - 2));
    float3 sum = float3(0.0);
    float weight_sum = 0.0;
    float peak = 0.0;
    float3 m1 = float3(0.0), m2 = float3(0.0);
    float3 y_min_3x3 = float3(1e30), y_max_3x3 = float3(-1e30);
    float3 y_min_cross = float3(1e30), y_max_cross = float3(-1e30);
    float3 c_center = float3(0.0);
    float3 taps[9];
    float3 cardinal_sum = float3(0.0);
    float cardinal_luma_min = 1e30;
    float cardinal_luma_max = 0.0;
    float closest = 1e30;
    float closest_depth = 0.0;
    float center = 0.0;
    int2 closest_pixel = clamp(base, int2(0), in_size - 1);
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            int2 q = clamp(base + int2(dx, dy), int2(0), in_size - 1);
            float4 taken = held_samples[(from.y + dy) * TAA_HELD + from.x + dx];
            float3 c = taken.rgb;
            float2 d = float2(q) - ip;
            float w = exp(-2.29 * dot(d, d));
            sum += c * w;
            weight_sum += w;
            peak = max(peak, w);
            float3 y = to_ycocg(c);
            taps[(dy + 1) * 3 + dx + 1] = y;
            m1 += y;
            m2 += y * y;
            y_min_3x3 = min(y_min_3x3, y);
            y_max_3x3 = max(y_max_3x3, y);
            int manhattan = abs(dx) + abs(dy);
            if (manhattan <= 1) {
                y_min_cross = min(y_min_cross, y);
                y_max_cross = max(y_max_cross, y);
            }
            float depth = taken.a;
            float z = depth_empty(depth) ? 1e29 : depth_distance(depth);
            if (z < closest) { closest = z; closest_depth = depth; closest_pixel = q; }
            if (manhattan == 0) {
                center = z;
                c_center = c;
            } else if (manhattan == 1) {
                cardinal_sum += c;
                float l = luminance(c);
                cardinal_luma_min = min(cardinal_luma_min, l);
                cardinal_luma_max = max(cardinal_luma_max, l);
            }
        }
    }
    float3 current = sum / max(weight_sum, 1e-6);
    float3 result = current;
    int2 nearest = closest_pixel - first;
    float2 motion = held_motion[nearest.y * TAA_HELD + nearest.x].xy;
    float2 previous_uv = uv + motion;
    // Empty G-buffer samples have no object motion. The reference plane has a
    // finite world position, so reproject it with the previous camera instead
    // of retaining lines at their old screen position during translation.
    if (closest >= 1e28) {
        float3 point;
        float distance;
        if (ground_grid_point(uv + frame.jitter.xy * frame.inv_resolution, point, distance)) {
            float4 previous_clip = view_clip_previous(point);
            previous_uv = previous_clip.w > 1e-4 ? previous_clip.xy / previous_clip.w * float2(0.5, -0.5) + 0.5 : float2(-1.0);
        }
    }
    bool inside = all(((previous_uv) >= (float2(0.0)))) && all(((previous_uv) <= (float2(1.0))));
    // The depth the history holds: that of the sample at the pixel, 0 for
    // nothing drawn; half floats end at 65504. It is compared with the nearest
    // of the samples around, so that the jitter of a still edge rejects nothing.
    // A pixel that follows a nearer neighbour which moves another way takes the
    // history of that neighbour, and its depth with it: it starts again once the
    // neighbour is gone.
    int2 at = clamp(base, int2(0), in_size - 1);
    float3 own = held_motion[from.y * TAA_HELD + from.x];
    float2 own_motion = own.xy;
    bool follows = dot((motion - own_motion) * float2(out_size), (motion - own_motion) * float2(out_size)) > 0.25;
    float held = follows ? closest : center;
    float seen = held >= 1e28 ? 0.0 : min(held, 6e4);
    float frames = 1.0;
    float detail = 0.0;
    if (params.history_valid > 0.5 && inside) {
        float2 moved = motion * float2(out_size);
        float speed = length(moved);
        float motion_t = smoothstep(TAA_MOTION_START, TAA_MOTION_END, speed);
        bool shadow_changed = params.shadows > 0.5 && direct_marks.Load(int3(min(at, texture_size(direct_marks, 0) - 1), 0)).r >= 0.5;
        float stillness = shadow_changed ? 0.0 : (1.0 - motion_t);
        float clamp_tight = shadow_changed ? 1.0 : motion_t;

        float before_frames = max(previous_frames.SampleLevel(linear_sampler, previous_uv, 0.0).x, 0.0);

        // The shading at low frequency: this frame's 2x2 means about the
        // pixel and their tent against the history blurred alike.
        float change = 0.0;
        float turn = 0.0;
        float before_detail = previous_frames.SampleLevel(point_sampler, previous_uv, 0.0).y;
        float lock = params.shading > 0.5 ? taa_detail_lock(before_detail) : 0.0;
        if (params.shading > 0.5) {
            float3 q0 = 0.25 * (taps[0] + taps[1] + taps[3] + taps[4]);
            float3 q1 = 0.25 * (taps[1] + taps[2] + taps[4] + taps[5]);
            float3 q2 = 0.25 * (taps[3] + taps[4] + taps[6] + taps[7]);
            float3 q3 = 0.25 * (taps[4] + taps[5] + taps[7] + taps[8]);
            float3 now = 0.25 * (q0 + q1 + q2 + q3);
            float3 widen = TAA_REJECT_FLOOR + TAA_REJECT_SPREAD * (y_max_3x3 - y_min_3x3);
            float3 low = min(min(q0, q1), min(q2, q3)) - widen;
            float3 high = max(max(q0, q1), max(q2, q3)) + widen;
            float3 then = history_blurred(previous_uv);
            float3 removed = abs(clamp(then, low, high) - then);
            float3 apart = max(abs(now - then), 0.25 * (high - low));
            float3 kept = saturate(1.0 - removed / max(apart, 1e-6));
            change = 1.0 - min(kept.x, min(kept.y, kept.z));
            float went = now.x >= then.x ? 1.0 : -1.0;
            float before_turn = taa_detail_turn(before_detail);
            if (before_turn != 0.0 && went != before_turn) change *= TAA_FLICKER_REJECT;
            turn = change > TAA_CHANGE_KEPT ? went : 0.0;
            before_frames *= 1.0 - change;
            stillness *= 1.0 - change;
            clamp_tight = max(clamp_tight, change);
        }
        float gamma = lerp(params.clip_gamma, TAA_STILL_GAMMA, stillness * saturate(before_frames / TAA_STILL_WIDEN));
        float3 mean = m1 / 9.0;
        float3 sigma = sqrt(max(m2 / 9.0 - mean * mean, float3(0.0)));
        float3 var_min = mean - gamma * sigma;
        float3 var_max = mean + gamma * sigma;
        float3 round_min = 0.5 * (y_min_3x3 + y_min_cross);
        float3 round_max = 0.5 * (y_max_3x3 + y_max_cross);
        float3 bound_min = lerp(y_min_3x3, round_min, clamp_tight);
        float3 bound_max = lerp(y_max_3x3, round_max, clamp_tight);
        float3 tight_min = min(max(var_min, bound_min), bound_max);
        float3 tight_max = max(min(var_max, bound_max), tight_min);
        float3 box_min = lerp(var_min, tight_min, clamp_tight);
        float3 box_max = lerp(var_max, tight_max, clamp_tight);

        float3 previous_raw = sample_catmull_rom(previous_uv, float2(out_size));
        float3 prev_ycocg = to_ycocg(previous_raw);
        float3 clipped_ycocg = clip_to_box(prev_ycocg, box_min, box_max);

        // Confidence that reprojected history matches the current neighborhood.
        float clip_dist = length(prev_ycocg - clipped_ycocg) / max(length(sigma) + 0.02, 0.02);
        float in_box = exp(-2.0 * clip_dist * clip_dist);
        before_frames *= lerp(1.0, lerp(0.2, 1.0, in_box), motion_t);

        // Dampen temporal flicker on high-contrast moving edges whose history
        // stays consistent with the neighborhood (foliage, static shadow borders).
        float cur_luma = to_ycocg(current).x;
        float prev_luma = clipped_ycocg.x;
        float luma_diff = abs(cur_luma - prev_luma) / max(max(cur_luma, prev_luma), 0.05);
        float flicker_damp = smoothstep(0.08, 0.55, luma_diff) * in_box * (shadow_changed ? 0.0 : 1.0);

        float base_feedback = max(params.feedback, 1e-4);
        float fast_feedback = max(base_feedback * 1.5, 0.15);
        float target_frames = 1.0 / lerp(1.0 / TAA_STILL_FRAMES, fast_feedback, motion_t);
        if (shadow_changed) target_frames = min(target_frames, 1.0 / base_feedback);
        float max_frames = max(target_frames, lerp(target_frames, TAA_FLICKER_FRAMES, flicker_damp));

        // Upscaling: output pixels far from any new sample keep more history.
        frames = min(before_frames + 1.0, max_frames);
        float alpha = clamp(peak / max(frames, 1.0), 0.01, 1.0);

        float reactive_weight = params.reactive > 0.5 ? saturate(reactive.Load(int3(at, 0)).r) : 0.0;
        // Moving waves and changing reflections can disagree even when the
        // reprojection is exact. Respond only where history leaves the box.
        reactive_weight = max(reactive_weight, 0.5 * own.z * (1.0 - in_box));
        if (reactive_weight > 0.0) alpha = max(alpha, 0.85 * reactive_weight);
        // What the shading rejected is replaced by this frame.
        alpha = max(alpha, change);

        // A locked thin feature keeps its history past the box. Shading
        // changes and what is reactive take its lock away; the feature found
        // at the sample nearest the pixel gives it more.
        lock = max(lock - max(change, reactive_weight), 0.0);
        float3 previous = from_ycocg(lerp(clipped_ycocg, prev_ycocg, saturate(2.0 * lock - 1.0)));
        if (params.shading > 0.5) {
            float l[9];
            for (int i = 0; i < 9; i++) l[i] = taps[i].x;
            float fresh = thin_feature(l) * peak * (1.0 - reactive_weight);
            lock = saturate(lock + 0.5 * fresh - TAA_LOCK_FADE * (1.0 - max(change, reactive_weight)));
        }

        bool disoccluded = false;
        float kept = history.SampleLevel(point_sampler, previous_uv, 0.0).a;
        if (kept > 0.0) {
            // How deep what is seen now was for the previous camera.
            float before = 1e30;
            if (closest < 1e28) {
                float2 depth_uv = (float2(closest_pixel) + 0.5) * frame.inv_resolution;
                before = previous_depth(closest_pixel, closest_depth, pixel_at(closest_pixel, depth_uv, closest_depth).position);
            }
            float limit = 0.9 * before;
            if (kept < limit) {
                // What stood in front was wider than a pixel both ways. A wire
                // thinner than that, which the samples of this frame missed, is
                // still there: the history is all that holds it.
                float2 step = frame.inv_resolution;
                float left = history.SampleLevel(point_sampler, previous_uv - float2(step.x, 0.0), 0.0).a;
                float right = history.SampleLevel(point_sampler, previous_uv + float2(step.x, 0.0), 0.0).a;
                float up = history.SampleLevel(point_sampler, previous_uv - float2(0.0, step.y), 0.0).a;
                float down = history.SampleLevel(point_sampler, previous_uv + float2(0.0, step.y), 0.0).a;
                bool across = (left > 0.0 && left < limit) || (right > 0.0 && right < limit);
                bool along = (up > 0.0 && up < limit) || (down > 0.0 && down < limit);
                if (across && along) {
                    alpha = 1.0;
                    disoccluded = true;
                    lock = 0.0;
                }
            }
        }

        // Subtle contrast-adaptive sharpening of fresh samples during motion,
        // suppressed on high-contrast edges, flickering borders, reactive pixels,
        // shadow-change marks, and disocclusions.
        float l_center = luminance(c_center);
        float l_min = min(l_center, cardinal_luma_min);
        float l_max = max(l_center, cardinal_luma_max);
        float cas_amp = sqrt(saturate(min(l_min, 1.0 - l_max) / max(l_max, 1e-4)));
        float edge_guard = 1.0 - smoothstep(0.25, 0.65, l_max - l_min);
        float sharpen_mask = motion_t * edge_guard * (1.0 - flicker_damp) * (1.0 - reactive_weight) * (shadow_changed || disoccluded ? 0.0 : 1.0);
        float cas_w = -cas_amp * TAA_SHARPEN * sharpen_mask;
        float3 c_sharp = (c_center + cas_w * cardinal_sum) / max(1.0 + 4.0 * cas_w, 0.25);
        float3 sharpened_current = max(current + (c_sharp - c_center), float3(0.0));
        float l_sharp = luminance(sharpened_current);
        float l_cap = max(luminance(current), l_max);
        if (l_sharp > l_cap && l_sharp > 1e-5) {
            sharpened_current *= min(l_sharp, 0.5 * (l_cap + 1.0)) / l_sharp;
        }

        result = lerp(previous, sharpened_current, alpha);
        frames = min(frames, 1.0 / alpha);
        detail = params.shading > 0.5 ? taa_detail(lock, turn) : 0.0;
    }
    out_color[p] = float4(finite_or_zero(expand(result)), seen);
    out_frames[p] = float2(frames, detail);
}
