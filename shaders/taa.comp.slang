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
    uint composed;       // at least one transparent surface in the view
    float pad2;
};
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS0, 0)]] Texture2D<float4> current_color : register(MIRAI_REGISTER(t, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<float4> g_motion : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] Texture2D<float4> g_depth : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_PASS3, 0)]] Texture2D<float4> history : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);
[[vk::binding(SLOT_PASS4, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> out_color : register(MIRAI_REGISTER(u, SLOT_PASS4), space0);
// The share of each render pixel the Blend stage covered: it moves with no motion vectors, so the history keeps less of it.
[[vk::binding(SLOT_PASS5, 0)]] Texture2D<float4> reactive : register(MIRAI_REGISTER(t, SLOT_PASS5), space0);
// The frames the history of each pixel holds: of the last frame, and of this one.
[[vk::binding(SLOT_PASS6, 0)]] Texture2D<float> previous_frames : register(MIRAI_REGISTER(t, SLOT_PASS6), space0);
[[vk::binding(SLOT_PASS7, 0)]] [[vk::image_format("r16f")]] RWTexture2D<float> out_frames : register(MIRAI_REGISTER(u, SLOT_PASS7), space0);
// 1 where a sample of the direct light of the pixel met what changed.
[[vk::binding(SLOT_PASS8, 0)]] Texture2D<float4> direct_marks : register(MIRAI_REGISTER(t, SLOT_PASS8), space0);
[[vk::binding(SLOT_DIRECT_BLOCKERS, 0)]] Texture2D<float4> composition : register(MIRAI_REGISTER(t, SLOT_DIRECT_BLOCKERS), space0);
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
static const mhalf TAA_SHARPEN = mhalf(0.14);
static const mhalf TAA_LUMA_GAP = mhalf(0.02);

mhalf3 compress(float3 c) {
    c = max(c, float3(0.0)) * frame.exposure;
    return mhalf3(c / (1.0 + luminance(c)));
}
float3 expand(float3 c) { return c / (max(1.0 - luminance(c), 1e-4) * frame.exposure); }

// Store Y with RGB so all nine neighborhoods sharing a sample reuse it.
// Cg = G - Y. The sharpening mask uses Rec.709 luminance instead.
mhalf taa_y(mhalf3 c) { return (c.r + c.b) * mhalf(0.25) + c.g * mhalf(0.5); }
mhalf3 taa_ycocg(mhalf3 c, mhalf y) {
    return mhalf3(y, (c.r - c.b) * mhalf(0.5), c.g - y);
}
mhalf3 taa_rgb(mhalf3 y) {
    mhalf rb = y.x - y.z;
    return mhalf3(rb + y.y, y.x + y.z, rb - y.y);
}
mhalf cas_luma(mhalf3 c) { return dot(c, mhalf3(mhalf(0.2126), mhalf(0.7152), mhalf(0.0722))); }

// Five bilinear taps approximating a 4x4 Catmull-Rom filter in compressed space,
// clamped to the local tap range to prevent dark and bright ringing halos.
mhalf3 sample_catmull_rom(float2 uv, float2 size, out mhalf2 past) {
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
    mhalf3 s0 = compress(history.SampleLevel(linear_sampler, float2(tc12.x, tc0.y), 0.0).rgb);
    mhalf3 s1 = compress(history.SampleLevel(linear_sampler, float2(tc0.x, tc12.y), 0.0).rgb);
    mhalf3 s2 = compress(history.SampleLevel(linear_sampler, tc12, 0.0).rgb);
    mhalf3 s3 = compress(history.SampleLevel(linear_sampler, float2(tc3.x, tc12.y), 0.0).rgb);
    mhalf3 s4 = compress(history.SampleLevel(linear_sampler, float2(tc12.x, tc3.y), 0.0).rgb);
    mhalf k0 = mhalf(w12.x * w0.y);
    mhalf k1 = mhalf(w0.x * w12.y);
    mhalf k2 = mhalf(w12.x * w12.y);
    mhalf k3 = mhalf(w3.x * w12.y);
    mhalf k4 = mhalf(w12.x * w3.y);
    // Filter differences to retain small corrections near the HDR shoulder.
    mhalf3 correction = (s0 - s2) * k0 + (s1 - s2) * k1
                      + (s3 - s2) * k3 + (s4 - s2) * k4;
    mhalf3 filtered = s2 + correction / (k0 + k1 + k2 + k3 + k4);
    mhalf3 tap_min = min(min(min(s0, s1), min(s3, s4)), s2);
    mhalf3 tap_max = max(max(max(s0, s1), max(s3, s4)), s2);
    past = mhalf2(taa_y(tap_min), taa_y(tap_max));
    return clamp(filtered, tap_min, tap_max);
}

bool clip_to_box(inout mhalf3 history_value, mhalf3 box_min, mhalf3 box_max) {
    mhalf3 center = mhalf(0.5) * (box_max + box_min);
    // Scale the half extent and its 1e-5 margin by 16 so even a flat box has
    // a normal divisor and saturated HDR chroma fits in half after division.
    mhalf3 extent = mhalf(8.0) * (box_max - box_min) + mhalf(1.6e-4);
    mhalf3 offset = history_value - center;
    mhalf3 units = abs(offset / extent);
    mhalf largest = max(units.x, max(units.y, units.z));
    mhalf edge = mhalf(1.0 / 16.0);
    if (largest <= edge) return false;
    history_value = center + offset * (edge / largest);
    return true;
}

// The samples about the pixels of a group, read once for all of them: their
// colors compressed and their depth. The output is never smaller than the
// render grid, so the samples nearest the pixels of a group span at most as
// many as the group has pixels across, and one more on each side.
static const int TAA_HELD = int(MIRAI_GROUP_X) + 2;
groupshared mhalf4 held_color[TAA_HELD * TAA_HELD];
groupshared float held_distance[TAA_HELD * TAA_HELD];
groupshared mhalf3 native_weights[2];
// Keep signed depth with motion for the winning sample. The nine taps only compare distances.
groupshared float4 held_motion[TAA_HELD * TAA_HELD];

#include "temporal.slang"

float3 temporal_motion(int3 q, inout float depth) {
    if (params.glass != 0u) {
        float sheet;
        float2 motion;
        if (temporal_sheet(q, sheet, motion)) {
            depth = sheet;
            return float3(motion, 1.0);
        }
    }
    return float3(g_motion.Load(q).rg, 0.0);
}

// Continuous position of an output pixel in the render grid. The jittered
// projection moves content by +jitter, so sample i shows the unjittered point
// i + 0.5 - jitter.
float2 render_place(int2 p, int2 out_size) {
    return (float2(p) + 0.5) / float2(out_size) * frame.resolution - 0.5 + frame.jitter.xy;
}

mhalf3 gaussian(float3 d) {
    return mhalf3(exp2((-2.29 * 1.44269504089) * d * d));
}

// The 3x3 Gaussian separates even when the border repeats a texel.
mhalf3 axis_weights(int base, float ip, int size) {
    int3 at = clamp(base + int3(-1, 0, 1), int3(0), int3(size - 1));
    return gaussian(float3(at) - ip);
}

mhalf3 native_axis(mhalf3 w, int p, int size) {
    return mhalf3(p == 0 ? w.y : w.x, w.y, p == size - 1 ? w.y : w.z);
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 group : SV_GroupID, uint3 local : SV_GroupThreadID, uint lane : SV_GroupIndex) {
    int2 origin = int2(group.xy) * int2(MIRAI_GROUP_X, MIRAI_GROUP_Y);
    int2 p = origin + int2(local.xy);
    int2 out_size = texture_size(out_color);
    int2 in_size = int2(frame.resolution);
    bool native_res = all(out_size == in_size);
    int2 first = origin - 1;
    if (native_res) {
        // Each axis has the same subpixel offset throughout the group.
        if (lane < 2u) {
            native_weights[lane] = gaussian(float3(-1.0, 0.0, 1.0) - frame.jitter[lane]);
        }
    } else {
        first = int2(floor(render_place(origin, out_size) + 0.5)) - 1;
    }
    for (int i = int(lane); i < TAA_HELD * TAA_HELD; i += int(MIRAI_GROUP_X * MIRAI_GROUP_Y)) {
        int3 q = int3(clamp(first + int2(i % TAA_HELD, i / TAA_HELD), int2(0), in_size - 1), 0);
        float depth = opaque_depth_at(g_depth, q.xy);
        float3 motion = temporal_motion(q, depth);
        held_motion[i] = float4(motion, depth);
        held_distance[i] = depth_empty(depth) ? 1e29 : depth_distance(depth);
        mhalf3 c = compress(current_color.Load(q).rgb);
        held_color[i] = mhalf4(c, taa_y(c));
    }
    GroupMemoryBarrierWithGroupSync();
    if (any(p >= out_size)) return;
    float2 uv = (float2(p) + 0.5) / float2(out_size);
    int2 at = p;
    int2 from = int2(local.xy) + 1;
    mhalf3 wx, wy;
    if (native_res) {
        wx = native_axis(native_weights[0], p.x, in_size.x);
        wy = native_axis(native_weights[1], p.y, in_size.y);
    } else {
        float2 ip = render_place(p, out_size);
        int2 base = int2(floor(ip + 0.5));
        at = clamp(base, int2(0), in_size - 1);
        from = clamp(base - first, int2(1), int2(TAA_HELD - 2));
        wx = axis_weights(base.x, ip.x, in_size.x);
        wy = axis_weights(base.y, ip.y, in_size.y);
    }
    mhalf weight_sum = (wx.x + wx.y + wx.z) * (wy.x + wy.y + wy.z);
    mhalf peak = wx.y * wy.y;
    mhalf3 sum = mhalf3(0.0);
    // The two raw moments nearly cancel at low-contrast edges.
    float3 m1 = float3(0.0), m2 = float3(0.0);
    mhalf3 y_min_3x3 = mhalf3(MHALF_MAX), y_max_3x3 = mhalf3(-MHALF_MAX);
    mhalf3 y_min_cross = mhalf3(MHALF_MAX), y_max_cross = mhalf3(-MHALF_MAX);
    float closest = 1e30;
    int middle = from.y * TAA_HELD + from.x;
    int nearest = middle;
    mhalf3 c_center = held_color[middle].rgb;
    [ForceUnroll] for (int dy = -1; dy <= 1; dy++) {
        [ForceUnroll] for (int dx = -1; dx <= 1; dx++) {
            int slot = middle + dy * TAA_HELD + dx;
            mhalf4 taken = held_color[slot];
            // Differences keep flat colors invariant as the jitter changes.
            sum += (taken.rgb - c_center) * (wx[dx + 1] * wy[dy + 1]);
            mhalf3 y = taa_ycocg(taken.rgb, taken.w);
            m1 += float3(y);
            m2 += float3(y) * float3(y);
            y_min_3x3 = min(y_min_3x3, y);
            y_max_3x3 = max(y_max_3x3, y);
            int manhattan = abs(dx) + abs(dy);
            if (manhattan <= 1) {
                y_min_cross = min(y_min_cross, y);
                y_max_cross = max(y_max_cross, y);
            }
            float distance = held_distance[slot];
            if (distance < closest) { closest = distance; nearest = slot; }
        }
    }
    mhalf3 current = c_center + sum / weight_sum;
    mhalf3 result = current;
    float2 motion = held_motion[nearest].xy;
    float2 previous_uv = uv + motion;
    // Empty visibility samples have no object motion. The reference plane has a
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
    float3 own = held_motion[middle].xyz;
    float2 own_motion = own.xy;
    bool follows = dot((motion - own_motion) * float2(out_size), (motion - own_motion) * float2(out_size)) > 0.25;
    float held = follows ? closest : held_distance[middle];
    float seen = held >= 1e28 ? 0.0 : min(held, 6e4);
    float frames = 1.0;
    if (params.history_valid > 0.5 && inside) {
        float2 moved = motion * float2(out_size);
        float speed = length(moved);
        float motion_t = smoothstep(TAA_MOTION_START, TAA_MOTION_END, speed);
        bool shadow_changed = params.shadows > 0.5 && direct_marks.Load(int3(min(at, texture_size(direct_marks, 0) - 1), 0)).r >= 0.5;
        float stillness = shadow_changed ? 0.0 : (1.0 - motion_t);
        mhalf clamp_tight = shadow_changed ? mhalf(1.0) : mhalf(motion_t);

        float before_frames = max(previous_frames.SampleLevel(linear_sampler, previous_uv, 0.0), 0.0);
        mhalf gamma = mhalf(lerp(params.clip_gamma, TAA_STILL_GAMMA,
                                 stillness * saturate(before_frames / TAA_STILL_WIDEN)));
        float3 mean = m1 / 9.0;
        mhalf3 sigma = mhalf3(sqrt(max(m2 / 9.0 - mean * mean, float3(0.0))));
        mhalf3 box_min = mhalf3(mean) - gamma * sigma;
        mhalf3 box_max = mhalf3(mean) + gamma * sigma;
        if (clamp_tight > mhalf(0.0)) {
            mhalf cross_weight = mhalf(0.5) * clamp_tight;
            mhalf3 bound_min = lerp(y_min_3x3, y_min_cross, cross_weight);
            mhalf3 bound_max = lerp(y_max_3x3, y_max_cross, cross_weight);
            mhalf3 tight_min = clamp(box_min, bound_min, bound_max);
            mhalf3 tight_max = max(min(box_max, bound_max), tight_min);
            box_min = lerp(box_min, tight_min, clamp_tight);
            box_max = lerp(box_max, tight_max, clamp_tight);
        }

        // At a texel centre Catmull-Rom is the point sample already needed for
        // depth. Its other taps only widen the gap bounds. If this tap alone
        // rules out a gap, the four neighbours cannot affect the blend.
        float4 observation = history.SampleLevel(point_sampler, previous_uv, 0.0);
        mhalf3 previous_raw = compress(observation.rgb);
        mhalf centre_luma = taa_y(previous_raw);
        mhalf2 past = mhalf2(centre_luma);
        [branch] if (any(previous_uv != uv) ||
                     max(y_min_3x3.x - centre_luma, centre_luma - y_max_3x3.x) > TAA_LUMA_GAP) {
            previous_raw = sample_catmull_rom(previous_uv, float2(out_size), past);
            centre_luma = taa_y(previous_raw);
        }
        mhalf3 prev_ycocg = taa_ycocg(previous_raw, centre_luma);
        mhalf3 clipped_ycocg = prev_ycocg;
        bool clipped = clip_to_box(clipped_ycocg, box_min, box_max);
        // Preserve in-box RGB without a lossy round trip through half YCoCg.
        mhalf3 previous = clipped ? taa_rgb(clipped_ycocg) : previous_raw;

        // Confidence that reprojected history matches the current neighborhood.
        float covered = params.composed != 0u ? composition.Load(int3(at, 0)).r : 0.0;
        float coverage = max(own.z, covered);
        mhalf in_box = mhalf(1.0);
        if (clipped && (motion_t > 0.0 || coverage > 0.0)) {
            mhalf3 delta = prev_ycocg - clipped_ycocg;
            mhalf radius = length(sigma) + mhalf(0.02);
            in_box = exp(mhalf(-2.0) * dot(delta, delta) / (radius * radius));
            before_frames *= lerp(1.0, lerp(0.2, 1.0, float(in_box)), motion_t);
        }

        // Dampen temporal flicker on high-contrast moving edges whose history
        // stays consistent with the neighborhood (foliage, static shadow borders).
        mhalf cur_luma = taa_y(current);
        mhalf prev_luma = clipped_ycocg.x;
        mhalf difference = abs(cur_luma - prev_luma);
        mhalf flicker_damp = mhalf(0.0);
        float max_frames = TAA_STILL_FRAMES;
        if (motion_t > 0.0 || shadow_changed) {
            float base_feedback = max(params.feedback, 1e-4);
            float fast_feedback = max(base_feedback * 1.5, 0.15);
            max_frames = 1.0 / lerp(1.0 / TAA_STILL_FRAMES, fast_feedback, motion_t);
            if (shadow_changed) {
                max_frames = min(max_frames, 1.0 / base_feedback);
            } else {
                mhalf luma_diff = difference / max(max(cur_luma, prev_luma), mhalf(0.05));
                flicker_damp = smoothstep(mhalf(0.08), mhalf(0.55), luma_diff) * in_box;
                max_frames = lerp(max_frames, max(max_frames, TAA_FLICKER_FRAMES),
                                  float(flicker_damp));
            }
        }

        // Upscaling: output pixels far from any new sample keep more history.
        frames = min(before_frames + 1.0, max_frames);
        mhalf alpha = clamp(peak / mhalf(max(frames, 1.0)), mhalf(0.01), mhalf(1.0));
        // Reject only a luma gap unsupported by any of the five history taps.
        // RGB extrema give conservative bounds even across a hue change.
        mhalf gap = max(y_min_3x3.x - past.y, past.x - y_max_3x3.x);
        mhalf outside = max(y_min_3x3.x - prev_luma, prev_luma - y_max_3x3.x);
        mhalf reject = (min(gap, outside) - TAA_LUMA_GAP) / max(difference, mhalf(0.05));
        alpha = max(alpha, saturate(reject));

        float reactive_weight = params.reactive > 0.5 ? saturate(reactive.Load(int3(at, 0)).r) : 0.0;
        // Moving waves and changing reflections can disagree even when the
        // reprojection is exact. Respond only where history leaves the box.
        reactive_weight = max(reactive_weight, 0.5 * coverage * (1.0 - float(in_box)));
        alpha = max(alpha, mhalf(0.85 * reactive_weight));

        bool disoccluded = false;
        // A negative depth remembers one missed observation of a thin surface.
        // Only a measured depth can vouch for a neighbor or start another such hold.
        float observed = observation.a;
        float kept = abs(observed);
        if (kept > 0.0) {
            // How deep what is seen now was for the previous camera.
            float before = 1e30;
            if (closest < 1e28) {
                int2 offset = int2(nearest % TAA_HELD, nearest / TAA_HELD);
                int2 closest_pixel = clamp(first + offset, int2(0), in_size - 1);
                float closest_depth = held_motion[nearest].w;
                float2 depth_uv = (float2(closest_pixel) + 0.5) * frame.inv_resolution;
                before = previous_depth(closest_pixel, closest_depth, pixel_at(closest_pixel, depth_uv, closest_depth).position);
            }
            float limit = 0.9 * before;
            if (kept < limit) {
                // What stood in front was wider than a pixel both ways. A wire
                // thinner than that, which the samples of this frame missed, is
                // still there: the history is all that holds it.
                // At fractional scales two adjacent outputs can share one input sample.
                float2 step = frame.inv_resolution;
                if (!native_res) {
                    step = ceil(float2(out_size) / frame.resolution) / float2(out_size);
                }
                float left = history.SampleLevel(point_sampler, previous_uv - float2(step.x, 0.0), 0.0).a;
                float right = history.SampleLevel(point_sampler, previous_uv + float2(step.x, 0.0), 0.0).a;
                float up = history.SampleLevel(point_sampler, previous_uv - float2(0.0, step.y), 0.0).a;
                float down = history.SampleLevel(point_sampler, previous_uv + float2(0.0, step.y), 0.0).a;
                bool across = (left > 0.0 && left < limit) || (right > 0.0 && right < limit);
                bool along = (up > 0.0 && up < limit) || (down > 0.0 && down < limit);
                if (across && along) {
                    alpha = mhalf(1.0);
                    disoccluded = true;
                } else if (!native_res && stillness == 1.0 &&
                           !follows && reactive_weight == 0.0) {
                    // A flat background gives a missed wire a zero-width color box.
                    // Keep blending the fresh sample. A third miss clips as usual.
                    previous = previous_raw;
                    if (observed > 0.0) seen = -kept;
                }
            }
        }

        // Subtle contrast-adaptive sharpening of fresh samples during motion,
        // suppressed on high-contrast edges, flickering borders, reactive pixels,
        // shadow-change marks, and disocclusions.
        mhalf3 sharpened_current = current;
        [branch] if (motion_t > 0.0 && !shadow_changed && !disoccluded) {
            mhalf3 left = held_color[middle - 1].rgb;
            mhalf3 right = held_color[middle + 1].rgb;
            mhalf3 up = held_color[middle - TAA_HELD].rgb;
            mhalf3 down = held_color[middle + TAA_HELD].rgb;
            mhalf3 cardinal_sum = (left + right) + (up + down);
            mhalf l_center = cas_luma(c_center);
            mhalf l_left = cas_luma(left), l_right = cas_luma(right);
            mhalf l_up = cas_luma(up), l_down = cas_luma(down);
            mhalf l_min = min(l_center, min(min(l_left, l_right), min(l_up, l_down)));
            mhalf l_max = max(l_center, max(max(l_left, l_right), max(l_up, l_down)));
            mhalf range = min(l_min, mhalf(1.0) - l_max);
            mhalf cas_amp = sqrt(saturate(range / max(l_max, mhalf(1e-4))));
            mhalf edge_guard = mhalf(1.0) - smoothstep(mhalf(0.25), mhalf(0.65), l_max - l_min);
            mhalf sharpen_mask = mhalf(motion_t) * edge_guard
                               * (mhalf(1.0) - flicker_damp) * mhalf(1.0 - reactive_weight);
            mhalf cas_w = -cas_amp * TAA_SHARPEN * sharpen_mask;
            mhalf gain = cas_w / max(mhalf(1.0) + mhalf(4.0) * cas_w, mhalf(0.25));
            mhalf3 detail = (cardinal_sum - mhalf(4.0) * c_center) * gain;
            sharpened_current = max(current + detail, mhalf3(0.0));
            mhalf l_sharp = cas_luma(sharpened_current);
            mhalf l_cap = max(cas_luma(current), l_max);
            mhalf limit = mhalf(0.5) * (l_cap + mhalf(1.0));
            if (l_sharp > max(l_cap, limit)) sharpened_current *= limit / l_sharp;
        }

        result = lerp(previous, sharpened_current, alpha);
        frames = min(frames, 1.0 / float(alpha));
    }
    float3 expanded = finite_or_zero(expand(float3(result)));
    out_color[p] = float4(clamp(expanded, 0.0, MHALF_MAX), seen);
    out_frames[p] = frames;
}
