//! mirai needs nested_views
#include "native.slang"
//! variant hw MIRAI_HW_RT=1
// The medium and the light of each cell of the grid of the view
// (fog.fog_record): the medium of the volumes at a point of the cell, the
// same place in every frame, with the wisps of the variable ones as they are
// now; and the light that point gets for each metre of what it scatters,
// from the sun and from the local lights, the same in every frame
// (media_local_light), by what the maps of the view hold of their shadows, a
// ray where none holds the point, and from
// around, by the probe volume. Only the light keeps what the frame before
// found where the cell was then: wisps that drift through a shaft take its
// light at once, with no trail. A cell is lit one frame in fog.turns, by
// turns, and takes what it had by fog.history; in the others it keeps it. One
// where what casts shadows changed since then on the way of its light, or its
// light moved, is lit at once and keeps nothing: a shaft of light that a
// moving thing cuts shows at once. No pixel reads a cell behind everything
// its column and those around it see: it holds no medium and no light, and
// the frame the camera shows it, with nothing to keep, it is lit whole.
// Past the grid, in fog.far cells more along each column, the same light
// keeps what of the sun reaches the media of each slice through the scene,
// by the same maps and rays, history and turns: fog_integrate lights the
// slices past the grid with it, so the rock that hides the sun from the grid
// hides it past it too.
#define SUN_SHADOW_SLOT SLOT_PASS5
#define MIRAI_LIGHT_MAPS
#include "media.slang"
#include "depth.slang"
#include <extension_hooks.slang>
#define FOG_VOLUMES_SLOT SLOT_PASS2
#include "fog_volumes.slang"
#include "fog_pattern.slang"
#define MIRAI_GROUP_X 4
#define MIRAI_GROUP_Y 4
#define MIRAI_GROUP_Z 4

// rgb the light towards the eye for each unit of fog_amount of the medium
// there, times a: 1 where there is a medium, 0 where none. Past the grid, rgb
// what of the sun reaches the media of the slice through the scene, times a.
[[vk::binding(SLOT_PASS0, 0)]] [[vk::image_format("rgba16f")]] RWTexture3D<float4> light_now : register(MIRAI_REGISTER(u, SLOT_PASS0), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture3D<float4> light_before : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
// The farthest depth each column and those around it see (fog_reach.comp).
[[vk::binding(SLOT_PASS3, 0)]] Texture2D<float4> column_reach : register(MIRAI_REGISTER(t, SLOT_PASS3), space0);
// rgb what the medium of the cell scatters in a metre, a what it stops.
[[vk::binding(SLOT_PASS4, 0)]] [[vk::image_format("rgba16f")]] RWTexture3D<float4> medium_now : register(MIRAI_REGISTER(u, SLOT_PASS4), space0);
[[vk::binding(SLOT_PASS6, 0)]] Texture2D<float4> linear_depth : register(MIRAI_REGISTER(t, SLOT_PASS6), space0);
// The sun pattern of a medium (fog.Sun_Pattern), one layer a depth under its surface.
[[vk::binding(SLOT_PASS7, 0)]] Texture2DArray<float> sun_pattern : register(MIRAI_REGISTER(t, SLOT_PASS7), space0);
// The reach of each column before dilation in the previous view.
[[vk::binding(SLOT_PASS9, 0)]] Texture2D<float> depth_before : register(MIRAI_REGISTER(t, SLOT_PASS9), space0);
// What scales it over a square of the world (fog.Sun_Pattern.local), one layer a depth as it.
[[vk::binding(SLOT_PASS8, 0)]] Texture2DArray<float> sun_local : register(MIRAI_REGISTER(t, SLOT_PASS8), space0);

// A layer of what scales the pattern where the sun crossed, filtered by the sampler; 1 off its square, and for
// a layer the local texture does not have (a plugin may give it fewer layers than the pattern).
float fog_local_at(float2 crossed, uint layer) {
    if (!(fog.pattern_local.z > 0.0) || layer >= uint(fog.pattern_crossing.w)) return 1.0;
    float2 at = (crossed - fog.pattern_local.xy) / fog.pattern_local.z;
    if (any(at < 0.0) || any(at > 1.0)) return 1.0;
    return sun_local.SampleLevel(linear_sampler, float3(at, float(layer)), 0.0);
}

// A layer of the sun pattern at a point in texels, repeating, filtered by the sampler.
float fog_pattern_at(float2 texel, uint layer) {
    return sun_pattern.SampleLevel(material_sampler, float3(texel / fog.pattern_crossing.z, float(layer)), 0.0);
}

// A layer of the sun pattern where the sun crossed, with its second reading where it has one
// (fog_pattern.slang), each read only where the choice between them takes some of it, scaled by what scales it
// there.
float fog_pattern_read(float2 crossed, uint layer) {
    float patches = fog.pattern_local.w;
    float g;
    if (!(patches > 0.0)) {
        g = fog_pattern_at(crossed * fog.pattern_map.x + fog.pattern_map.yz, layer);
    } else {
        float2 texel = crossed * fog.pattern_map.x + fog.pattern_varied.xy;
        float choice = sun_pattern_choice(crossed / patches + fog.pattern_varied.zw);
        float a = choice < 1.0 ? fog_pattern_at(texel, layer) : 0.0;
        float b = choice > 0.0 ? fog_pattern_at(sun_pattern_turn(texel), layer) : 0.0;
        g = lerp(a, b, choice);
    }
    return g * fog_local_at(crossed, layer);
}

float fog_pattern_depth(uint layer) { return layer < 4u ? fog.pattern_depths[layer] : fog.pattern_more.x; }

// What the sun pattern makes of the light of the sun at a point of the medium it lights: the sun crosses the
// still surface bent by its index (Snell, Tessendorf eq. 56-58), and the point takes the pattern where it
// crossed, between the layers around its depth by the logarithm of the depth; over the first, from 1 at the
// surface; under the last, the last. Its strength scales what it changes.
// 1 elsewhere.
float fog_sun_pattern(float3 position) {
    int at = int(fog.pattern_more.w);
    if (at < 0 || uint(at) >= fog.grid.w) return 1.0;
    if (!(fog_volume_share(fog_volumes[at], position) > 0.0)) return 1.0;
    float under = fog.pattern_map.w - position.y;
    if (!(under > 0.0)) return 1.0;
    float2 crossed = position.xz + fog.pattern_crossing.xy * under;
    float strength = fog.pattern_look.x;
    uint layers = uint(clamp(fog.pattern_more.z, 1.0, 5.0));
    float first = fog_pattern_depth(0u);
    float g;
    if (under <= first) {
        g = lerp(1.0, fog_pattern_read(crossed, 0u), saturate(under / first));
    } else if (layers == 1u) {
        g = fog_pattern_read(crossed, 0u);
    } else {
        uint low = 0u;
        for (uint k = 1u; k + 1u < layers; k++) if (under >= fog_pattern_depth(k)) low = k;
        float a = fog_pattern_depth(low), b = fog_pattern_depth(low + 1u);
        float t = saturate(log(under / a) / log(b / a));
        g = lerp(fog_pattern_read(crossed, low), fog_pattern_read(crossed, low + 1u), t);
    }
    return 1.0 + (g - 1.0) * strength;
}

// The media of the volumes at a point, without what dry boxes take out
// (taken, fog_dry_at), for a cell footprint metres across: rgb what they
// scatter in a metre, a what they stop. mean: the same by the mean density
// of each. Shafts add direct lighting, with their sky term handled by the
// surface. Only those open to local lights contribute to local_shafts.
float4 fog_medium(float3 position, float taken, float footprint, float3 a, float3 span, uint volumes,
                  out float4 mean, out float3 shafts, out float3 local_shafts, out float3 glow, out float g) {
    float4 sum = float4(0.0);
    float4 given = float4(0.0);
    float turned = 0.0;
    float sun_turned = 0.0;
    mean = float4(0.0);
    shafts = local_shafts = float3(0.0);
    for (uint mask = volumes & ~fog.dry; mask != 0u; mask &= mask - 1u) {
        uint i = firstbitlow(mask);
        Fog_Volume v = fog_volumes[i];
        float w;
        if (fog_carve(v, FOG_CARVE_GLASS)) {
            // The surface and dry rooms can cross a slice. A point test
            // would switch its entire shaft on or off as the view moves.
            w = wet_length(wet_path(i, a, span, 1.0, volumes), 1.0, a, span);
        } else {
            if (fog_taken(v, taken)) continue;
            Fog_Outlines outlines;
            w = volume_weight(v.volume, position, outlines) * fog_start_share(v, position, footprint);
        }
        if (!(w > 0.0)) continue;
        float4 medium = v.medium * exp(-v.params.z * max(position.y - v.params.w, 0.0));
        float4 varied = medium * fog_wisps(v, position, footprint);
        float t = v.params.y * luminance(medium.rgb);
        bool sun_only = fog_carve(v, FOG_CARVE_SUN_ONLY);
        if (sun_only || fog_carve(v, FOG_CARVE_GLASS)) {
            // The column integrator applies glass extinction to every source
            // on the path, including lights of overlapping authored media.
            if (!fog_carve(v, FOG_CARVE_GLASS)) {
                sum.a += varied.a * w;
                mean.a += medium.a * w;
            }
            float3 direct = medium.rgb * w;
            shafts += direct;
            if (!sun_only) local_shafts += direct;
            // Its phase must carry the same weight as the light that reaches
            // the eye. Otherwise g can exceed one, making the phase negative.
            sun_turned += t * w;
            continue;
        }
        sum = volume_mix(sum, varied, w, v.volume);
        mean = volume_mix(mean, medium, w, v.volume);
        given = volume_mix(given, float4(v.glow.rgb * medium.a, 0.0), w, v.volume);
        turned = v.volume.kind.y != 0u ? turned + t * w : lerp(turned, t, w);
    }
    g = (turned + sun_turned) / max(luminance(mean.rgb + shafts), 1e-8);
    glow = given.rgb;
    return float4(sum.rgb + shafts, sum.a);
}

// The light the frame before left where the middle of the cell was then; false
// when the view keeps none or when it was outside the grid then.
bool fog_before(uint3 id, out float4 before) {
    before = float4(0.0);
    if (fog.kept == 0u) return false;
    float3 middle = position_from_depth((float2(id.xy) + 0.5) / float2(fog.grid.xy), fog_cell_depth(float(id.z) + 0.5));
    float4 clip = view_clip_previous(middle);
    if (!(clip.w > 1e-6)) return false;
    float depth = dot(frame.prev_depth_plane.xyz, middle) + frame.prev_depth_plane.w;
    // A cell of the grid and one past it hold different things: neither takes what the other had.
    bool past = id.z >= fog.grid.z;
    float s = media_seen_slice(fog_grid(), depth, false);
    if (past != (s >= float(fog.grid.z))) return false;
    s = past ? max(s, float(fog.grid.z) + 0.5) : min(s, float(fog.grid.z) - 0.5);
    float3 at = float3(clip.x / clip.w * 0.5 + 0.5, 0.5 - clip.y / clip.w * 0.5, s / float(fog.grid.z + fog.far));
    if (any(at < 0.0) || any(at > 1.0)) return false;
    // Use only history on the visible side of the old wall. The last
    // partial cell was lit at a depth clipped to that wall. Re-evaluate it
    // too when uncovered. Gather order is lower left, lower right, TR, TL.
    float2 size = float2(fog.grid.xy);
    float2 centre = floor(at.xy * size - 0.5) + 1.0;
    float4 reach = depth_before.GatherRed(point_sampler, centre / size);
    bool4 clear = reach >= fog_cell_depth(s + 0.5);
    if (!all(clear)) {
        bool left = at.x * size.x < centre.x, top = at.y * size.y < centre.y;
        if (!(top ? (left ? clear.w : clear.z) : (left ? clear.x : clear.y))) return false;
        float2 closest = (floor(at.xy * size) + 0.5) / size;
        if (top ? all(clear.wz) : all(clear.xy)) at.y = closest.y;
        else if (left ? all(clear.wx) : all(clear.zy)) at.x = closest.x;
        else at.xy = closest;
    }
    before = light_before.SampleLevel(linear_sampler, at, 0.0);
    return true;
}

// How many places of a cell are evaluated on history miss (UE6 HistoryMissSuperSampleCount = 4)
// and for the sun. A local light that moved relights a held cell from its steady place alone:
// what that cell converges to while still, so a moving lamp looks as a resting one at a quarter
// of the cost. The sun: four antithetic pairs cover eight stratified sub-froxel points across four
// turns with zero first-order bias and matched second-order Z variance around the 2-point
// Gauss-Legendre nodes (0.5 +- 1/(2*sqrt(3)) ~= 0.211, 0.789). Transverse offsets stay within
// the column whose neighbours fog_tent blends.
#define FOG_SUPERSAMPLES 4u
#define FOG_SUN_POINTS 4u
static const float3 FOG_JITTER_PAIRS[4][2] = {
    { float3(0.5 - 0.080, 0.5 - 0.033, 0.38),
      float3(0.5 + 0.080, 0.5 + 0.033, 0.62) },
    { float3(0.5 - 0.033, 0.5 + 0.080, 0.43),
      float3(0.5 + 0.033, 0.5 - 0.080, 0.57) },
    { float3(0.5 - 0.080, 0.5 + 0.033, 0.40),
      float3(0.5 + 0.080, 0.5 - 0.033, 0.60) },
    { float3(0.5 + 0.033, 0.5 + 0.080, 0.41),
      float3(0.5 - 0.033, 0.5 - 0.080, 0.59) },
};

// Steady-state 1-sample sub-froxel jitter (UE6 NumSuperSamples = 1 when history is valid):
// four low-discrepancy offsets around cell center keep temporal aliasing smooth across turns
// without inducing frame-to-frame flicker near point lights. History misses and cuts expand
// to the 4-point strata in FOG_JITTER_PAIRS.
static const float3 FOG_STEADY_JITTER[4] = {
    float3(0.5 - 0.008, 0.5 - 0.004, 0.494),
    float3(0.5 + 0.008, 0.5 + 0.004, 0.506),
    float3(0.5 - 0.004, 0.5 + 0.008, 0.497),
    float3(0.5 + 0.004, 0.5 - 0.008, 0.503),
};

float3 fog_steady_offset() {
    uint base = (frame.frame_index / max(fog.turns, 1u)) & 3u;
    return FOG_STEADY_JITTER[base];
}

// The k-th 3D sub-froxel offset for this cell's turn (0..3): dividing frame_index by
// fog.turns prevents phase-lock between turn groups and the 4-pair cycle so every group
// visits all eight strata equally. Pairs (0,1) and (2,3) stay matched under XOR 1 so
// 4x history-miss supersampling always spans balanced strata.
float3 fog_jitter_offset(uint k) {
    uint base = (frame.frame_index / max(fog.turns, 1u)) & 3u;
    uint pair = k < 2u ? base : (base ^ 1u);
    return FOG_JITTER_PAIRS[pair][k & 1u];
}

// The centre of a cell for medium evaluation, kept on the visible side of a wall.
float3 fog_cell_center(uint3 id, out float2 uv, out float depth) {
    uv = (float2(id.xy) + 0.5) / float2(fog.grid.xy);
    depth = fog_slice_depth(float(id.z) + 0.5);
    int2 p = clamp(int2(uv * frame.resolution), int2(0), int2(frame.resolution) - 1);
    float raw = linear_depth.Load(int3(p, 0)).r;
    if (!depth_empty(raw)) {
        float near = fog_slice_depth(float(id.z));
        float wall = depth_distance(raw);
        if (wall > near && wall < fog_slice_depth(float(id.z + 1u))) depth = lerp(near, wall, 0.5);
    }
    return position_from_depth(uv, depth);
}

// A lighting sample inside a cell at sub-froxel offset, constrained against scene depth
// (UE6 ApplyFroxelGridDepthConstraintsToOffset + visible-slice clamp) so light never
// leaks from behind opaque surfaces or self-intersects walls.
float3 fog_cell_sample(uint3 id, float3 offset, out float2 uv) {
    uv = (float2(id.xy) + offset.xy) / float2(fog.grid.xy);
    float sample_slice = float(id.z) + offset.z;
    float depth = fog_slice_depth(sample_slice);
    int2 p = clamp(int2(uv * frame.resolution), int2(0), int2(frame.resolution) - 1);
    float raw = linear_depth.Load(int3(p, 0)).r;
    if (!depth_empty(raw)) {
        float wall = depth_distance(raw);
        float far_guard = fog_slice_depth(float(id.z) + 2.5);
        if (wall < far_guard) {
            float target_slice = media_depth_slice(fog_grid(), wall) - 0.5;
            float delta = target_slice - sample_slice;
            if (delta < 0.0 && -delta < 1.0) {
                depth = fog_slice_depth(max(sample_slice + delta, 0.0));
            }
            float near = fog_slice_depth(float(id.z));
            if (wall > near && wall < fog_slice_depth(float(id.z + 1u))) {
                depth = min(depth, lerp(near, wall, offset.z));
            }
        }
    }
    return position_from_depth(uv, depth);
}

// Whether the cell lies behind everything its column and those around it see,
// with a slice to spare for the slices the grid is read between.
bool fog_hidden(uint3 id) {
    return fog_cell_depth(float(id.z) - 1.0) > column_reach.Load(int3(id.xy, 0)).r;
}

// The k-th place of a cell past the grid the sun is taken at: on the part of
// its ray in the slice that the volumes with a medium hold; false where they
// hold none of it.
bool fog_far_point(uint3 id, uint k, out float3 at) {
    at = float3(0.0);
    float near = fog_cell_depth(float(id.z));
    bool last = id.z + 1u >= fog.grid.z + fog.far;
    float2 uv = (float2(id.xy) + sequence_point(uint2(id.x + id.z * 2039u, id.y), 11u, k)) / float2(fog.grid.xy);
    float far = last ? near + FOG_ENDLESS / length(view_ray(uv)) : fog_cell_depth(float(id.z + 1u));
    float3 a = position_from_depth(uv, near), b = position_from_depth(uv, far);
    float low = 1.0, high = 0.0;
    for (uint i = 0u; i < fog.grid.w; i++) {
        Fog_Volume v = fog_volumes[i];
        if (fog_carve(v, FOG_CARVE_DRY) || !(v.medium.a > 0.0)) continue;
        float start, end;
        fog_volume_segment(v, a, b, start, end);
        fog_start_segment(v, a, b, start);
        if (!(end > start)) continue;
        low = min(low, start);
        high = max(high, end);
    }
    if (!(high > low)) return false;
    float along = sequence_point(uint2(id.y + id.z * 3121u, id.x), 13u, k).x;
    at = lerp(a, b, lerp(low, high, along));
    return true;
}

bool fog_sun_lights() { return frame.sun_direction.w > 0.5 && frame.sun_shares.y > 0.0; }

// What of the sun reaches the media of a slice past the grid through the
// scene, times 1 (none where no medium crosses the cell): the mean of
// FOG_SUN_POINTS places of the cell, each along the part of its ray in the
// slice that the volumes with a medium hold.
float4 fog_far_sun(uint3 id, inout bool changed) {
    if (!fog_sun_lights()) return float4(0.0);
    media_across = fog_cell_depth(float(id.z)) * length(view_ray(float2(1.0) / float2(fog.grid.xy)) - view_ray(float2(0.0)));
    float3 through = float3(0.0);
    float held = 0.0;
    for (uint k = 0u; k < FOG_SUN_POINTS; k++) {
        float3 at;
        if (!fog_far_point(id, k, at)) continue;
        through += media_sun_through(at, changed);
        held += 1.0;
    }
    return held > 0.0 ? float4(through / held, 1.0) : float4(0.0);
}

// The light trees can approximate a group before reaching its leaves, so
// bound the roots by their own reach. Edited lights have independent bounds
// because their former range may lie entirely outside both current roots.
bool fog_root_reaches(uint root, float3 center, float radius) {
    Light_Node node = light_nodes[root];
    float3 delta = node.center_radius.xyz - center;
    float reach = node.power_reach.w + radius;
    return node.scattering > 0.0 && dot(delta, delta) < reach * reach;
}

static const uint FOG_LOCAL = 1u;
static const uint FOG_SUN_CHANGE = 2u;
static const uint FOG_SHADOWED = 4u;
static const uint FOG_DYNAMIC = 8u;
static const uint FOG_SCATTER_SHIFT = 4u;

bool fog_change_reaches(uint i, float3 center, float radius) {
    float4 sphere = frame.scatter_changes[i];
    float3 delta = sphere.xyz - center;
    float reach = sphere.w + radius;
    return dot(delta, delta) <= reach * reach;
}

bool fog_scattering_changed(uint candidates, float3 center, float radius) {
    if (frame.moved.w > LIGHT_MOVES_MAX) return true;
    while (candidates != 0u) {
        if (fog_change_reaches(firstbitlow(candidates), center, radius)) return true;
        candidates &= candidates - 1u;
    }
    return false;
}

// All lanes belong to one 4x4x4 block. The extrema of the view frustum
// lie at its corners. Depth constraints can pull a sample one slice nearer.
void fog_group_bounds(uint3 id, out float3 center, out float3 extent) {
    uint3 size = uint3(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z);
    uint3 first = id / size * size;
    float2 half_uv = 0.5 * float2(size.xy) / float2(fog.grid.xy);
    float2 uv = float2(first.xy) / float2(fog.grid.xy) + half_uv;
    float a = fog_slice_depth(max(float(first.z) - 1.0, 0.0));
    float b = fog_slice_depth(float(min(first.z + size.z, fog.grid.z)));
    float3 near = position_from_depth(uv, a), far = position_from_depth(uv, b);
    center = (near + far) * 0.5;
    extent = abs(far - near) * 0.5
        + (abs(frame.eye_du.xyz) + b * abs(frame.ray_du.xyz)) * half_uv.x
        + (abs(frame.eye_dv.xyz) + b * abs(frame.ray_dv.xyz)) * half_uv.y
        + 1e-4 * (1.0 + abs(center) + b);
}

// Test the block box against the local axes of each volume. A sphere and
// an outline fit inside their boxes. Blending only reaches inward.
uint fog_group_volumes(float3 center, float3 extent) {
    uint bits = 0u;
    uint stride = WaveActiveCountBits(true);
    // Some lanes can be behind a wall. Assign volumes only to surviving lanes.
    for (uint i = WavePrefixCountBits(true); i < fog.grid.w; i += stride) {
        Gpu_Volume v = fog_volumes[i].volume;
        bool reaches = true;
        if (v.kind.x != 0u) {
            float3 half_size = v.kind.x == 2u ? v.shape.xxx : v.shape.xyz;
            float3 distance;
            [unroll]
            for (uint k = 0u; k < 3u; k++) {
                float4 row = v.to_local[k];
                float at = dot(row.xyz, center) + row.w;
                distance[k] = (v.kind.x == 3u ? at : abs(at)) - dot(abs(row.xyz), extent);
            }
            reaches = v.kind.x == 3u ? distance.y <= 0.0 : all(distance <= half_size);
        }
        if (reaches) bits |= 1u << i;
    }
    return WaveActiveBitOr(bits);
}

// Of the lights extensions write (dynamic_lights_reach): FOG_LOCAL when one
// reaches the block, FOG_DYNAMIC when one reaches it or reached it in the
// frame before, so that what it lit changes.
uint fog_group_dynamic(float3 center, float3 extent) {
    uint flags = 0u;
    if (WaveIsFirstLane() && frame.dynamic_lights.x != 0u) {
        if (dynamic_lights_reach(center - extent, center + extent)) flags = FOG_LOCAL | FOG_DYNAMIC;
        else if (dynamic_lights_reach(center - extent, center + extent, true)) flags = FOG_DYNAMIC;
    }
    return WaveReadLaneFirst(flags);
}

uint fog_group_lights(float3 center, float3 extent, uint dynamic) {
    uint flags = dynamic;
    if (WaveIsFirstLane()) {
        float radius = length(extent);
        if (frame.moved.w <= LIGHT_MOVES_MAX) {
            for (uint i = 0u; i < frame.moved.w; ++i)
                if (fog_change_reaches(i, center, radius)) flags |= 1u << (FOG_SCATTER_SHIFT + i);
        }
        if (frame.light_nodes != 0u) {
            if (fog_root_reaches(0u, center, radius)) flags |= FOG_LOCAL | FOG_SHADOWED;
            if (frame.shadowless_lights != 0u && fog_root_reaches(frame.shadowless_lights, center, radius))
                flags |= FOG_LOCAL;
        }
        if (fog_sun_lights() && ((frame.moved.z & MOVED_SUN) != 0u ||
            occluder_changed(center, frame.sun_direction.xyz, FLT_MAX, INVALID, FLT_MAX, extent)))
            flags |= FOG_SUN_CHANGE;
    }
    return WaveReadLaneFirst(flags);
}

bool fog_sun_changed(uint3 id, bool past) {
    if (!fog_sun_lights()) return false;
    if ((frame.moved.z & MOVED_SUN) != 0u) return true;
    if (frame.moved.x == 0u) return false;
    for (uint k = 0u; k < FOG_SUN_POINTS; k++) {
        float3 at;
        if (past) {
            if (!fog_far_point(id, k, at)) continue;
        } else {
            float2 uv;
            at = fog_cell_sample(id, fog_jitter_offset(k), uv);
        }
        if (media_sun_changed(at)) return true;
    }
    return false;
}

// Whether the turn of the cell is this frame: that of its group, so that the
// threads that run together skip together.
bool fog_turn(uint3 id) {
    uint3 group = id / uint3(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z);
    return (group.x + group.y * 3u + group.z * 5u + frame.frame_index) % fog.turns == 0u;
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 id : SV_DispatchThreadID) {
    if (any(id.xy >= fog.grid.xy) || id.z >= fog.grid.z + fog.far) return;
    bool past = id.z >= fog.grid.z;
    if (fog.turns != 1u && fog_hidden(id)) {
        if (!past) medium_now[id] = float4(0.0);
        light_now[id] = float4(0.0);
        return;
    }
    if (past) {
        float4 before;
        bool held = fog_before(id, before) && before.a >= 0.99;
        if (held && !fog_turn(id) && !fog_sun_changed(id, true)) {
            light_now[id] = before;
            return;
        }
        bool moved = false;
        float4 sun = fog_far_sun(id, moved);
        if (!moved && held) sun = lerp(sun, before, fog.history);
        light_now[id] = float4(finite_or_zero(sun.rgb), saturate(sun.a));
        return;
    }
    float2 center_uv;
    float center_depth;
    float3 center = fog_cell_center(id, center_uv, center_depth);
    float3 center_eye_ray = view_direction(center_uv);
    // Froxel world extent for medium wisps, shadow maps, distance bias and soft fade.
    float2 cell_step = 1.0 / float2(fog.grid.xy);
    // Advance one log slice from the actual centre, including wall clipping.
    float advance = (center_depth + fog.scale) * (fog_slice_depth(1.0) / fog.scale);
    float2 next_uv = center_uv + cell_step;
    float width = length(position_from_depth(next_uv, center_depth) - center);
    float cell_radius = length(position_from_depth(next_uv, center_depth + advance) - center);
    float near = fog_slice_depth(float(id.z)), far = fog_slice_depth(float(id.z + 1u));
    float footprint = max(far - near, width);
    media_across = width;
    media_set_froxel_filter(cell_radius, width);
    float g;
    float4 mean;
    float3 shafts, local_shafts;
    float3 glow;
    float3 block_center, block_extent;
    fog_group_bounds(id, block_center, block_extent);
    uint volumes = fog_group_volumes(block_center, block_extent);
    float taken = fog_dry_at(center, volumes);
    float4 medium = fog_medium(center, taken, footprint, position_from_depth(center_uv, near),
                               view_ray(center_uv) * (far - near), volumes, mean, shafts, local_shafts, glow, g);
    medium_now[id] = float4(finite_or_zero(medium.rgb), isfinite(medium.a) ? max(medium.a, 0.0) : 0.0);
    float3 scattered = mean.rgb + shafts;
    float amount = fog_amount(float4(scattered, mean.a));
    if (!(amount > 0.0)) {
        light_now[id] = float4(0.0);
        return;
    }
    // Empty cells need neither reprojection nor a previous depth gather.
    // A mixed validity sample can straddle an old wall or dry boundary.
    float4 before;
    bool held = fog_before(id, before) && before.a >= 0.99;
    bool on_turn = fog.turns == 1u || fog_turn(id);
    uint dynamic = fog_group_dynamic(block_center, block_extent);
    bool moving = any(frame.moved != 0u) || dynamic != 0u;
    if (held && !on_turn && !moving) {
        light_now[id] = before;
        return;
    }
    uint group_lights = fog_group_lights(block_center, block_extent, dynamic);
    bool in_range = (group_lights & FOG_LOCAL) != 0u;
    bool changed = held && fog_scattering_changed(group_lights >> FOG_SCATTER_SHIFT, center, cell_radius);
    // Only a shadow-casting candidate needs a cut to test moved occluders.
    bool check_shadow = frame.moved.x != 0u && (group_lights & FOG_SHADOWED) != 0u;
    if (held && !changed && (check_shadow || (group_lights & FOG_DYNAMIC) != 0u))
        changed = media_local_changed(center);
    if (held && !on_turn && !changed) {
        if ((group_lights & FOG_SUN_CHANGE) == 0u || !fog_sun_changed(id, false)) {
            light_now[id] = before;
            return;
        }
    }
    float3 local = mean.rgb + local_shafts;
    bool has_local = in_range && any(local > 0.0) && (frame.light_nodes != 0u || frame.dynamic_lights.x != 0u);
    bool has_sun = fog_sun_lights() && any(scattered > 0.0);
    // Evaluate sun, ambient, and local light in separate phases so register lifetimes
    // do not overlap across the ray-traced sun and local-light BVH loops.
    float3 light = render_units(glow);
    if (has_sun) {
        float3 sun_sum = float3(0.0);
        for (uint k = 0u; k < FOG_SUN_POINTS; k++) {
            float2 uv;
            float3 at = fog_cell_sample(id, fog_jitter_offset(k), uv);
            float3 eye_ray = view_direction(uv);
            bool moved = false;
            float3 toward;
            float taken_at = fog_dry_at(at, volumes);
            float3 kept = fog_shade_sun(at, taken_at, toward) * fog_sun_pattern(at);
            sun_sum += media_sun(at, eye_ray, g, kept, moved, toward);
            changed = changed || moved;
        }
        light += (sun_sum / float(FOG_SUN_POINTS)) * scattered;
    }
    if (any(mean.rgb > 0.0)) light += mean.rgb * media_ambient(center, -center_eye_ray) * fog_shade_sky(center, taken);
    if (has_local) {
        // Keep one copy of the light-tree walk and ray queries in the driver.
        uint samples = held ? 1u : FOG_SUPERSAMPLES;
        float3 local_sum = 0.0;
        [loop]
        for (uint k = 0u; k < samples; k++) {
            float2 uv;
            float3 offset = held ? fog_steady_offset() : fog_jitter_offset(k);
            float3 at = fog_cell_sample(id, offset, uv);
            local_sum += media_local_light(at, view_direction(uv), g, changed);
        }
        light += (local_sum / float(samples)) * local;
    }
    float4 now = float4(light / amount, 1.0);
    float keep = fog.turns == 1u ? fog.history_frame : fog.history;
    if (!changed && held) now = lerp(now, before, keep);
    light_now[id] = float4(finite_or_zero(now.rgb), saturate(now.a));
}
