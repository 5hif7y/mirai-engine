#include "native.slang"
//! variant hw MIRAI_HW_RT=1
// unlayered: while no instance with layers or a thin diffuse transmission is in
// sight (gbuffer.slang).
//! constant unlayered MIRAI_GBUFFER_NO_LAYERS
// Unified RT direct-light sampling pass (direct_samples.slang): evaluates all
// local shadowed lights, extension/portal lights, and (when sun CSM does not
// cover the point) the sun using deterministic 3x3-stratified rays capped at
// params.rays per light. Under HWRT, traces directly without
// direct_rays.comp or the blockers texture. Under SWRT, tests blockers gathered
// by direct_rays.comp in shared memory.
#define GBUFFER_ALBEDO SLOT_PASS3
#define GBUFFER_NORMAL SLOT_PASS0
#define DIRECT_TILES_SLOT SLOT_PASS4
#include "lighting.slang"
#include "gbuffer.slang"
#include <extension_hooks.slang>
#include "pixel.slang"
#include "direct_samples.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1

struct Params_Block { uint pad0; uint samples; float sun_radius; uint scale; uint hard; uint skip_rays; uint rays; uint pad3; float3 grid_origin; float grid_cell; uint3 grid_size; uint cells; };
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<float4> g_depth : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
[[vk::binding(SLOT_PASS2, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> out_samples : register(MIRAI_REGISTER(u, SLOT_PASS2), space0);
#ifndef MIRAI_HW_RT
[[vk::binding(SLOT_DIRECT_BLOCKERS, 0)]] Texture2D<uint> blockers : register(MIRAI_REGISTER(t, SLOT_DIRECT_BLOCKERS), space0);
#endif
[[vk::binding(SLOT_PASS5, 0)]] [[vk::image_format("rgba16f")]] RWTexture2D<float4> out_depth : register(MIRAI_REGISTER(u, SLOT_PASS5), space0);
[[vk::binding(SLOT_PASS6, 0)]] StructuredBuffer<uint4> light_grid : register(MIRAI_REGISTER(t, SLOT_PASS6), space0);
[[vk::binding(SLOT_PASS7, 0)]] [[vk::image_format("r16f")]] RWTexture2D<float> out_sun : register(MIRAI_REGISTER(u, SLOT_PASS7), space0);
#include "shadow_maps.slang"
#include "direct_grid.slang"

#define GROUP_SIZE uint(MIRAI_GROUP_X * MIRAI_GROUP_Y)
groupshared uint samples_weights[GROUP_SIZE * DIRECT_FEW / 2u];
float samples_weight(uint i, uint index) { return asfloat((samples_weights[(i >> 1u) * GROUP_SIZE + index] << ((i & 1u) != 0u ? 0u : 16u)) & 0xFFFF0000u); }

#ifndef MIRAI_HW_RT
groupshared uint group_samples;
#define DIRECT_LIST_MAX 64u
#define DIRECT_TABLE 256u
groupshared uint list_table[DIRECT_TABLE];
groupshared uint list_count;
groupshared uint list_ids[DIRECT_LIST_MAX];
groupshared uint list_mesh[DIRECT_LIST_MAX];
groupshared uint list_pose[DIRECT_LIST_MAX];
groupshared uint list_tested[DIRECT_LIST_MAX];
groupshared float4 list_spheres[DIRECT_LIST_MAX];
groupshared float4 list_lo[DIRECT_LIST_MAX];
groupshared float4 list_hi[DIRECT_LIST_MAX];
groupshared float4 list_inverse[DIRECT_LIST_MAX * 3u];

void list_add(uint id) {
    if (id == DIRECT_NONE) return;
    uint slot = (id * 2654435761u) >> 24u;
    for (uint probe = 0u; probe < DIRECT_TABLE; probe++) {
        uint at = (slot + probe) & (DIRECT_TABLE - 1u);
        uint was;
        InterlockedCompareExchange(list_table[at], INVALID, id, was);
        if (was == id) return;
        if (was != INVALID) continue;
        uint entry;
        InterlockedAdd(list_count, 1u, entry);
        if (entry >= DIRECT_LIST_MAX) return;
        Instance inst = scene_instance(id);
        float3 lo = inst.bounds_min.xyz, hi = inst.bounds_max.xyz;
        list_ids[entry] = id;
        list_mesh[entry] = inst.meta.x;
        list_pose[entry] = inst.pose_slot;
        list_tested[entry] = inst.tested;
        list_lo[entry] = float4(lo, 0.0);
        list_hi[entry] = float4(hi, 0.0);
        list_spheres[entry] = float4(0.5 * (lo + hi), 0.5 * length(hi - lo));
        for (uint row = 0u; row < 3u; row++) list_inverse[entry * 3u + row] = inst.world_inv[row];
        return;
    }
}

uint2 list_cone(float3 o, float3 axis, float far, float spread) {
    uint2 mask = uint2(0u);
    uint known = min(list_count, DIRECT_LIST_MAX);
    for (uint i = 0u; i < known; i++) {
        float4 sphere = list_spheres[i];
        float3 to = sphere.xyz - o;
        float t = clamp(dot(to, axis), 0.0, far);
        float3 off = to - axis * t;
        float room = sphere.w + spread * t;
        if (dot(off, off) <= room * room) mask[i >> 5u] |= 1u << (i & 31u);
    }
    return mask;
}

uint2 list_all() {
    uint known = min(list_count, DIRECT_LIST_MAX);
    return uint2(known >= 32u ? 0xFFFFFFFFu : (1u << known) - 1u, known >= 64u ? 0xFFFFFFFFu : known > 32u ? (1u << (known - 32u)) - 1u : 0u);
}
#endif

float direct_hit(float3 o, float3 w, float reach, uint2 mask) {
#ifdef MIRAI_HW_RT
    Hit found = trace_ray_impl(o, w, 0.0, reach, true, BLEND_PASSES, RAY_SHADOWS);
    return found.instance != INVALID ? found.t : -1.0;
#else
    trace_steps = 0u;
    float3 inv = safe_inverse(w);
    for (uint word = 0u; word < 2u; word++) {
        uint bits = mask[word];
        while (bits != 0u) {
            uint i = word * 32u + firstbitlow(bits);
            bits &= bits - 1u;
            float4 sphere = list_spheres[i];
            float3 to = sphere.xyz - o;
            float3 off = to - w * clamp(dot(to, w), 0.0, reach);
            if (dot(off, off) > sphere.w * sphere.w) continue;
            float3 lo = (list_lo[i].xyz - o) * inv;
            float3 hi = (list_hi[i].xyz - o) * inv;
            if (max(max(min(lo.x, hi.x), min(lo.y, hi.y)), max(min(lo.z, hi.z), 0.0)) > min(min(max(lo.x, hi.x), max(lo.y, hi.y)), min(max(lo.z, hi.z), reach))) continue;
            float4 inverse[3] = {list_inverse[i * 3u], list_inverse[i * 3u + 1u], list_inverse[i * 3u + 2u]};
            Hit hit;
            hit.t = reach;
            hit.instance = INVALID;
            hit.primitive = INVALID;
            hit.bary = float2(0.0);
            if (trace_blas(list_mesh[i], list_pose[i], transform_point(inverse, o), transform_vector(inverse, w), 0.0, hit, list_ids[i], true, list_tested[i], BLEND_PASSES)) return hit.t;
        }
    }
    return -1.0;
#endif
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 group : SV_GroupID, uint index : SV_GroupIndex) {
    int scale = int(max(params.scale, 1u));
    int2 p = direct_group_pixel(direct_tile(DIRECT_TILES_SAMPLES_LIST, group.x, group.xy, scale), index);
    int2 source = p * scale;
    int2 size = direct_points(scale);
    bool inside = all(p < size);
    bool maps = frame.sun_maps.x != 0u;
    float4 given_depth = float4(0.0);
    bool sampled = inside;
    if (sampled && maps) {
        given_depth = out_depth[p];
        sampled = given_depth.z < -0.5;
    }
#ifdef MIRAI_HW_RT
    if (!sampled) return;
#else
    if (index == 0u) {
        list_count = 0u;
        group_samples = 0u;
    }
    for (uint i = index; i < DIRECT_TABLE; i += uint(MIRAI_GROUP_X * MIRAI_GROUP_Y)) list_table[i] = INVALID;
    GroupMemoryBarrierWithGroupSync();
    if (sampled) InterlockedOr(group_samples, 1u);
    GroupMemoryBarrierWithGroupSync();
    if (group_samples == 0u) return;
    for (int g = 0; g < 9; g++) {
        int2 q = p + int2(g % 3 - 1, g / 3 - 1) * 8;
        if (all(q >= 0) && all(q < size)) list_add(blockers.Load(int3(q, 0)) & ~DIRECT_CHANGED);
    }
    GroupMemoryBarrierWithGroupSync();
    if (index < frame.moved.x) {
        uint moved = asuint(frame.moved_boxes[2u * index].w);
        if (moved < frame.instance_count) {
            Instance mover = scene_instance(moved);
            if ((mover.meta.w & (INSTANCE_FLAG_HIDDEN | INSTANCE_FLAG_BLENDED)) == 0u && (mover.meta.x & INSTANCE_UNSHADOWED) == 0u) list_add(moved);
        }
    }
    GroupMemoryBarrierWithGroupSync();
    if (!sampled) return;
#endif
    float depth = g_depth.Load(int3(source, 0)).r;
    if (depth_empty(depth)) {
        out_depth[p] = float4(0.0);
        out_samples[p] = float4(0.0, 0.0, 0.0, -1.0);
        out_sun[p] = -1.0;
        return;
    }
    float2 uv = (float2(source) + 0.5) * frame.inv_resolution;
    Pixel pixel = pixel_at(source, uv, depth);
    float3 normal = gbuffer_normal(source);
    Shading s = gbuffer_shading(direct_point_gbuffer(source, scale), pixel);
    float3 reflectance = max(s.diffuse + specular_albedo(s), float3(0.02));
    float3 swayed = pixel_rest(source, depth);
    float3 rest = pixel.position - swayed;
    float3 origin = offset_origin(rest, normal, view_bias(pixel.distance));
    bool changes = frame.moved.x > 0u;
    float spin = direct_spin(p);
    float width = float(scale) * (frame.footprint.x + frame.footprint.y * depth_distance(depth));
    bool marked = maps && given_depth.z < -1.5;
#ifdef MIRAI_HW_RT
    bool traced_open = false;
#else
    uint stopped = blockers.Load(int3(p, 0));
    marked = marked || (stopped & DIRECT_CHANGED) != 0u;
    bool traced_open = (stopped & ~DIRECT_CHANGED) == DIRECT_NONE;
#endif
    uint4 row = direct_cell(pixel.position);
    uint count = direct_items(row);
    bool sun_given = sun_map_covers(depth_nested(depth));
    float sun = sun_given ? 0.0 : direct_sun_weight(pixel.position, normal);
    float sun_part = -1.0, sun_wide = 0.0;
    float total = sun;
    float least = 3.402823e38;
    for (uint i = 0u; i < count; i++) {
        uint item = direct_item(row, i);
        float w = direct_item_weight(row, item, pixel.position, normal);
        uint bits = asuint(w) >> 16u;
        if (bits != 0u) least = min(least, item == DIRECT_CELL_TABLE ? 0.0 : asfloat(bits << 16u));
        if ((i & 1u) == 0u) samples_weights[(i >> 1u) * GROUP_SIZE + index] = bits;
        else samples_weights[(i >> 1u) * GROUP_SIZE + index] |= bits << 16u;
        total += w;
    }
    float3 open = float3(0.0), lit = float3(0.0);
    float wide = 0.0, hid = 0.0;
    bool rare = false;
    uint m = max(params.samples, 1u);
    uint place = direct_place(p);
    if (total > 0.0) {
#ifdef MIRAI_HW_RT
        uint traced = INVALID;
#else
        uint traced = direct_traced(p, m);
#endif
        float step = total / float(m);
        rare = least < step;
        float cutoff = light_cutoff() / float(m);
        float next = direct_start(place) * step;
        float upto = 0.0;
        uint k = 0u, i = 0u;
        while (k < m) {
            uint item = INVALID, first = k;
            float w = 0.0;
            while (i <= count) {
                item = i < count ? direct_item(row, i) : INVALID;
                w = i < count ? samples_weight(i, index) : sun;
                i++;
                upto += w;
                first = k;
                while (k < m && next < upto) {
                    k++;
                    next += step;
                }
                if (k > first && w > 0.0) break;
            }
            if (k == first || !(w > 0.0)) break;
            float factor = total / (float(m) * w);
            bool whole = w >= step;
            if (item != DIRECT_CELL_TABLE) {
                bool of_sun = item == INVALID;
                float3 radiance = float3(0.0), axis;
                float far, spread;
                if (of_sun) {
                    axis = frame.sun_direction.xyz;
                    far = 1e5;
                    spread = params.sun_radius;
                } else {
                    Light chosen = lights[item];
                    radiance = light_radiance(chosen, s, axis, far);
                    float3 toward = chosen.position_range.xyz - rest;
                    far = length(toward);
                    axis = toward / max(far, 1e-6);
                    spread = light_extent(chosen) / max(far, 1e-4);
                }
                float3 share = radiance * (whole ? 1.0 : float(k - first) * factor);
                if (!of_sun && !(luminance(share) > cutoff)) continue;
                open += share;
                if (changes && !of_sun && light_moved(item)) marked = true;
                if (changes && !marked) marked = occluder_changed_in_cone(origin, axis, far, spread);
                uint run = k - first;
                uint rays = min(run, params.rays);
                bool traced_here = traced >= first && traced < k;
                uint traced_j = traced_here ? ((traced - first) * rays) / run : INVALID;
#ifdef MIRAI_HW_RT
                uint2 mask = uint2(0u);
#else
                uint2 mask = list_cone(origin, axis, far, spread);
                if (all(mask == 0u) && (!traced_here || traced_open)) {
                    if (of_sun) sun_part = 1.0;
                    lit += share;
                    continue;
                }
#endif
                float seen = 0.0, met = 0.0, hidden = 0.0, hidden_wide = 0.0;
                for (uint j = 0u; j < rays; j++) {
                    float3 direction;
                    float reach;
                    direct_ray(item, origin, direct_point(place, rays, j), spin, params.sun_radius, direction, reach);
                    if (!(dot(direction, normal) > 0.0)) continue;
                    met += 1.0;
                    if (j == traced_j) {
                        if (traced_open) seen += 1.0;
                        continue;
                    }
                    float near = direct_hit(origin, direction, reach, mask);
                    if (near < 0.0) {
                        seen += 1.0;
                    } else {
                        hidden_wide += direct_penumbra(item, reach, near, params.sun_radius);
                        hidden += 1.0;
                    }
                }
                if (of_sun) {
                    sun_part = met > 0.0 ? seen / met : 1.0;
                    sun_wide = hidden > 0.0 ? hidden_wide / hidden : 0.0;
                    continue;
                }
                float unit = luminance(share) / max(met, 1.0);
                wide += unit * hidden_wide;
                hid += unit * hidden;
                lit += share * (met > 0.0 ? seen / met : 1.0);
            } else {
#ifdef MIRAI_HW_RT
                uint2 mask = uint2(0u);
#else
                uint2 mask = list_all();
#endif
                for (uint q = first; q < k; q++) {
                    float chance;
                    uint light = direct_table_draw(row, (float(q - first) + direct_start(place)) / float(k - first), chance);
                    float3 direction, toward;
                    float reach, distance;
                    float3 add = light_radiance(lights[light], s, toward, distance) * (factor / max(chance, 1e-6));
                    if (!(luminance(add) > cutoff)) continue;
                    open += add;
                    direct_ray(light, origin, direct_point(place, m, q), spin, params.sun_radius, direction, reach);
                    if (changes && !marked) marked = light_moved(light) || (q != traced && occluder_changed(origin, direction, reach, INVALID, reach));
                    float near = q == traced ? -1.0 : direct_hit(origin, direction, reach, mask);
                    if (near >= 0.0) {
                        wide += luminance(add) * direct_penumbra(light, reach, near, params.sun_radius);
                        hid += luminance(add);
                    } else if (q != traced || traced_open) {
                        lit += add;
                    }
                }
            }
        }
    }
#ifdef MIRAI_HOOK_LIGHTS
    // Extension/portal lights sampled deterministically at half-res with the
    // same 3x3 pattern, 2-segment portal rays, and zero per-frame jitter.
    uint ext_count = mirai_extension_light_count();
    uint ext_rays = min(m, params.rays);
    for (uint ei = 0u; ei < ext_count; ei++) {
        Extension_Light ext;
        if (!mirai_extension_light(ei, origin, normal, float2(-1.0, 0.0), ext)) continue;
        float3 radiance = extension_radiance(s, ext);
        if (!(luminance(radiance) > light_cutoff())) continue;
        open += radiance;
        if (ext.reach <= 0.0 && ext.beyond_reach <= 0.0) {
            lit += radiance;
            continue;
        }
        if (changes && !marked) {
            float total_reach = ext.reach + ext.beyond_reach;
            float cone = ext.radius / max(total_reach, 1e-4);
            marked = occluder_changed_in_cone(origin, ext.direction, ext.reach, cone);
            if (!marked && ext.beyond_reach > 0.0) {
                marked = occluder_changed_in_cone(ext.beyond_origin, ext.beyond_direction, ext.beyond_reach, cone);
            }
        }
        float seen = 0.0, met = 0.0, hidden = 0.0, hidden_wide = 0.0;
        for (uint j = 0u; j < ext_rays; j++) {
            Extension_Light sample_ext;
            if (!mirai_extension_light(ei, origin, normal, float2(direct_point(place, ext_rays, j), spin), sample_ext)) sample_ext = ext;
            if (!(dot(sample_ext.direction, normal) > 0.0)) continue;
            met += 1.0;
            float near = -1.0;
            float total_reach = sample_ext.reach + sample_ext.beyond_reach;
            float3 from = origin, direction = sample_ext.direction;
            float reach = sample_ext.reach;
            [loop]
            for (uint segment = 0u; segment < 2u; segment++) {
                Hit hit = trace_ray_impl(from, direction, 0.0, reach, true, BLEND_PASSES, RAY_SHADOWS);
                if (hit.instance != INVALID) {
                    near = (segment == 0u ? 0.0 : sample_ext.reach) + hit.t;
                    break;
                }
                if (sample_ext.beyond_reach <= 0.0) break;
                from = sample_ext.beyond_origin;
                direction = sample_ext.beyond_direction;
                reach = sample_ext.beyond_reach;
            }
            if (near < 0.0) {
                seen += 1.0;
            } else {
                hidden_wide += 2.0 * sample_ext.radius * near / max(total_reach + sample_ext.radius - near, max(sample_ext.radius, 1e-4));
                hidden += 1.0;
            }
        }
        float unit = luminance(radiance) / max(met, 1.0);
        wide += unit * hidden_wide;
        hid += unit * hidden;
        lit += radiance * (met > 0.0 ? seen / met : 1.0);
    }
#endif
    float seen_luma = luminance(lit);
    float part = luminance(open) > 0.0 ? saturate(seen_luma / luminance(open)) : 1.0;
    out_samples[p] = float4(finite_or_zero(open / reflectance), (isfinite(part) ? part : 1.0) + (marked ? 2.0 : 0.0));
    float radius = hid > 0.0 ? min(DIRECT_SPREAD_REACH * wide / (hid * width) + 0.5, float(DIRECT_SPREAD_MAX)) : 0.0;
    float sun_radius = sun_part >= 0.0 && sun_wide > 0.0 ? min(DIRECT_SPREAD_REACH * sun_wide / width + 0.5, float(DIRECT_SPREAD_MAX)) : 0.0;
    if (sun_given) {
        sun_radius = given_depth.y;
    } else {
        out_sun[p] = isfinite(sun_part) ? sun_part : 1.0;
    }
    out_depth[p] = float4(depth_distance(depth), isfinite(sun_radius) ? sun_radius : 0.0, rare ? 1.0 : 0.0, isfinite(radius) ? radius : 0.0);
}
