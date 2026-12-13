//! mirai hook ray portal_ray
//! mirai hook lights portal_light_count portal_light
// What the portals ask of every ray and add to every lit point: a ray that
// goes into the opening of a gate from its front goes on from its exit, and
// the lights of the place behind a gate reach what is in front of it through
// its opening alone.
#ifndef PORTALS_HOOKS_SLANG
#define PORTALS_HOOKS_SLANG
#include "portal.slang"

bool portal_ray(float3 origin, float3 direction, float t_max, out float t, out float3 next_origin, out float3 next_direction) {
    t = t_max;
    next_origin = origin;
    next_direction = direction;
    bool found = false;
    for (uint i = 0u; i < frame.portals.count; i++) {
        Portal_Gate gate = frame.portals.gates[i];
        float height = portal_height(gate, origin);
        float approach = dot(gate.to_local[2].xyz, direction);
        if (height <= 0.0 || approach >= 0.0) continue;
        float reach = -height / approach;
        if (reach >= t) continue;
        float3 crossing = origin + direction * reach;
        if (!portal_open(gate, portal_point(gate, crossing))) continue;
        t = reach;
        next_origin = transform_point(gate.through, crossing);
        next_direction = transform_vector(gate.through, direction);
        found = true;
    }
    return found;
}

uint portal_light_count() { return frame.portals.light_count; }

// The share of a light's projected shape the opening leaves in sight: `at` is
// where the center of the light shows in the plane of the gate, `spread` its
// half-extent there in gate units.
float portal_share(Portal_Gate gate, float2 at, float2 spread) {
    float2 width = max(spread, float2(1e-5));
    if (gate.shape.x > 0.5) {
        float soft = max(width.x, width.y);
        return smoothstep(-soft, soft, 0.5 - length(at));
    }
    float2 inside = 0.5 - abs(at);
    return smoothstep(-width.x, width.x, inside.x) * smoothstep(-width.y, width.y, inside.y);
}

// Interleaved gradient noise per pixel, rotated across frames by the R2
// sequence so 4 stratified quadrants stay high-frequency in space and fill
// evenly over frames in TAA without striping.
float2 portal_ign(uint2 px, uint salt, uint frame_index) {
    float2 p = float2(px);
    float u = frac(52.9829189 * frac(dot(p, float2(0.06711056, 0.00583715))));
    float v = frac(52.9829189 * frac(dot(p + float2(17.0, 31.0), float2(0.06711056, 0.00583715))));
    float step = float((frame_index + salt * 13u) & 1023u);
    return frac(float2(u, v) + step * float2(0.754877666, 0.569840291));
}

bool portal_light(uint index, float3 position, float3 normal, float2 point, out Extension_Light light) {
    light = (Extension_Light)0;
    Portal_Light source = frame.portals.lights[index];
    // Most points are out of the reach of a light, or face away from it: they ask nothing of its gate.
    bool sun = source.position_range.w <= 0.0;
    float3 direction = source.position_range.xyz;
    float distance = 1e4;
    float3 irradiance = float3(0.0);
    Light local;
    local.position_range = source.position_range;
    local.color_intensity = source.color_intensity;
    local.direction_cone = source.direction_cone;
    local.size = source.size;
    local.axis = source.axis;
    // In render units, as the scene turns its own lights (gpu_light, frame_sun_sky).
    float power = source.color_intensity.w / PI * light_scale();
    if (!sun && light_is_rect(local)) power *= 4.0 * source.size.y * source.size.z;
    local.color_intensity.w = power;
    float sun_cosine = 0.0;
    if (sun) {
        sun_cosine = dot(normal, direction);
        if (sun_cosine <= 0.0) return false;
    } else {
        float3 away = source.position_range.xyz - position;
        if (dot(away, away) >= source.position_range.w * source.position_range.w || dot(away, normal) <= -source.extra.x) return false;
    }
    Portal_Gate gate = frame.portals.gates[uint(source.extra.y)];
    float height = portal_height(gate, position);
    if (height <= 0.0) return false;
    float2 scale = float2(length(gate.to_local[0].xyz), length(gate.to_local[1].xyz));
    if (!sun) {
        // The way to the middle of the light, against the opening widened by
        // twice what the light spans there: what misses it sees none of the
        // light through the opening, and asks nothing more.
        float3 away = source.position_range.xyz - position;
        float middle = length(away);
        float middle_approach = dot(gate.to_local[2].xyz, away) / max(middle, 1e-6);
        if (middle_approach >= -1e-5) return false;
        float middle_reach = -height / middle_approach;
        float spread = 2.0 * source.extra.x * (middle_reach / max(middle, 1e-4)) / max(-middle_approach, 0.2);
        if (portal_share(gate, portal_point(gate, position + away * (middle_reach / max(middle, 1e-6))), spread * scale) <= 0.0) return false;
        irradiance = light_contribution(local, position, normal, direction, distance);
        if (luminance(irradiance) <= 0.0) return false;
    }
    // The light is behind the opening: the way to it crosses the plane of the gate.
    float3 gate_n = gate.to_local[2].xyz;
    float approach = dot(gate_n, direction);
    if (approach >= -1e-5) return false;
    float reach = -height / approach;
    if (reach >= distance) return false;
    float3 crossing = position + direction * reach;
    float2 crossing_at = portal_point(gate, crossing);
    // Projected half-extent of the light on the gate plane (anisotropic for rectangles and capsules).
    float2 spread;
    if (!sun && light_is_rect(local)) {
        float denom = min(approach, -0.2);
        float3 half_w = local.axis.xyz * local.size.y;
        float3 half_h = cross(local.direction_cone.xyz, local.axis.xyz) * local.size.z;
        float3 wp = half_w - direction * (dot(gate_n, half_w) / denom);
        float3 hp = half_h - direction * (dot(gate_n, half_h) / denom);
        float ratio = reach / max(distance, 1e-4);
        spread = ratio * float2(abs(dot(gate.to_local[0].xyz, wp)) + abs(dot(gate.to_local[0].xyz, hp)),
                                abs(dot(gate.to_local[1].xyz, wp)) + abs(dot(gate.to_local[1].xyz, hp)));
    } else if (!sun && light_is_capsule(local)) {
        float denom = min(approach, -0.2);
        float3 half_a = local.axis.xyz * local.size.y;
        float3 ap = half_a - direction * (dot(gate_n, half_a) / denom);
        float ratio = reach / max(distance, 1e-4);
        spread = (local.size.x * ratio / max(-approach, 0.2)) * scale + ratio * float2(abs(dot(gate.to_local[0].xyz, ap)), abs(dot(gate.to_local[1].xyz, ap)));
    } else {
        float radius = source.extra.x * (sun ? reach : reach / max(distance, 1e-4)) / max(-approach, 0.2);
        spread = radius * scale;
    }
    float share = portal_share(gate, crossing_at, spread);
    if (share <= 0.0) return false;
    if (sun) {
        float3 sun_col = frame.sun_direction.w > 0.5 ? sun_light(transform_point(gate.through, crossing)) : source.color_intensity.rgb * power;
        irradiance = sun_col * sun_cosine;
    }
    light.irradiance = irradiance * share;
    light.radius = source.extra.x * (sun ? distance : 1.0);
    light.shaped = !sun;
    light.shape = local;
    light.share = share;
    // A light that casts no shadows asks for a ray of no length, which meets nothing.
    if (source.extra.z > 0.5) {
        light.direction = direction;
        return true;
    }
    // The shadow ray, while it goes through the opening (the share already
    // softens the edge of the opening): to the point asked for, or, in pixel
    // shadow passes asked for the center of an area light, four fixed
    // stratified quadrants with IGN phase so penumbrae stay clean in still
    // frames and motion with uniform warp work. DDGI probes and non-ray
    // callers keep the deterministic center ray.
    bool aimed = false;
#if !defined(MIRAI_TRACE_PROBES) && !defined(MIRAI_NO_SHADOW_RAYS)
    if (point.x >= 0.0) {
        float3 aim;
        float aim_distance = distance;
        if (sun) {
            float3 across, up;
            make_basis(direction, across, up);
            float angle = point.y + floor(point.x) * 2.3999632;
            float2 disc = sqrt(point.x / 16.0) * float2(cos(angle), sin(angle)) * source.extra.x;
            aim = normalize(direction + across * disc.x + up * disc.y);
        } else {
            float3 toward = light_point(local, position, point.x, point.y);
            if (dot(normal, toward) <= 0.0 && (light_is_rect(local) || light_is_capsule(local))) toward = light_point(local, position, 16.0 - point.x, point.y);
            aim_distance = length(toward);
            aim = toward / max(aim_distance, 1e-6);
        }
        float aim_approach = dot(gate_n, aim);
        float aim_reach = aim_approach < -1e-5 ? -height / aim_approach : -1.0;
        float3 aim_crossing = position + aim * aim_reach;
        if (aim_reach > 0.0 && aim_reach < aim_distance && portal_open(gate, portal_point(gate, aim_crossing))) {
            direction = aim;
            reach = aim_reach;
            crossing = aim_crossing;
            distance = aim_distance;
            aimed = true;
        }
    } else if ((sun && source.extra.x > 0.0) || (!sun && (light_is_rect(local) || light_is_capsule(local) || local.size.x > 0.0))) {
        float4 clip = view_clip(position);
        float2 uv = float2(clip.x * 0.5 + clip.w * 0.5, clip.w * 0.5 - clip.y * 0.5) / max(clip.w, 1e-6);
        bool in_view = clip.w > 1e-4 && all(uv >= 0.0) && all(uv < 1.0);
        if (!in_view) {
            // A surface seen through the exit of this gate lies in the carried
            // space of the primary view: map it there to recover its pixel.
            clip = view_clip(transform_point(gate.through, position));
            uv = float2(clip.x * 0.5 + clip.w * 0.5, clip.w * 0.5 - clip.y * 0.5) / max(clip.w, 1e-6);
            in_view = clip.w > 1e-4 && all(uv >= 0.0) && all(uv < 1.0);
        }
        uint2 px = in_view
            ? uint2(uv * frame.resolution)
            : uint2(asuint(int(floor(position.x * 256.0))) ^ asuint(int(floor(position.y * 256.0)) * 73856093),
                    asuint(int(floor(position.z * 256.0))) ^ asuint(int(floor(position.y * 256.0)) * 19349663));
        float2 phase = portal_ign(px, index, frame.frame_index);
        float3 sun_across = float3(0.0), sun_up = float3(0.0);
        if (sun) make_basis(direction, sun_across, sun_up);
        float3 rect_h = !sun && light_is_rect(local) ? cross(local.direction_cone.xyz, local.axis.xyz) : float3(0.0);
        float lit = 0.0, tested = 0.0;
        for (uint q = 0u; q < 4u; q++) {
            float2 j = frac(phase + float(q) * float2(0.754877666, 0.569840291));
            float3 aim;
            float aim_distance = distance;
            if (sun) {
                uint r_stratum = q ^ ((px.x + px.y) & 3u);
                float r = sqrt((float(r_stratum) + j.x) * 0.25) * source.extra.x;
                float a = (float(q) + j.y) * (0.5 * PI);
                aim = normalize(direction + sun_across * (r * cos(a)) + sun_up * (r * sin(a)));
            } else if (light_is_rect(local)) {
                float2 inside = (float2(q & 1u, q >> 1u) + j) - 1.0;
                float3 toward = (local.position_range.xyz - position) + local.axis.xyz * (inside.x * local.size.y) + rect_h * (inside.y * local.size.z);
                if (dot(normal, toward) <= 0.0) {
                    inside = -inside;
                    toward = (local.position_range.xyz - position) + local.axis.xyz * (inside.x * local.size.y) + rect_h * (inside.y * local.size.z);
                }
                aim_distance = length(toward);
                aim = toward / max(aim_distance, 1e-6);
            } else {
                float k = float(q) * 4.0 + j.x * 4.0;
                float3 toward = light_point(local, position, k, j.y * 2.0 * PI);
                if (dot(normal, toward) <= 0.0 && light_is_capsule(local)) toward = light_point(local, position, 16.0 - k, j.y * 2.0 * PI);
                aim_distance = length(toward);
                aim = toward / max(aim_distance, 1e-6);
            }
            float aim_approach = dot(gate_n, aim);
            float aim_reach = aim_approach < -1e-5 ? -height / aim_approach : -1.0;
            float3 aim_crossing = position + aim * aim_reach;
            if (!(aim_reach > 0.0 && aim_reach < aim_distance && portal_open(gate, portal_point(gate, aim_crossing)))) continue;
            tested += 1.0;
            if (trace_visible(position, aim, aim_reach, false)) {
                float stop = sun ? aim_distance - 0.02 : light_reach(local, position, aim, aim_distance);
                float far_reach = max(stop - aim_reach, 0.0);
                if (far_reach <= 0.0 || trace_visible(transform_point(gate.through, aim_crossing), transform_vector(gate.through, aim), far_reach, false)) {
                    lit += 1.0;
                }
            }
        }
        if (tested > 0.0) {
            float vis = lit / tested;
            if (vis <= 0.0) return false;
            light.irradiance = irradiance * (share * vis);
            light.share = share * vis;
            light.direction = direction;
            return true;
        }
    }
#endif
    // In the soft fringe of portal_share for a local light where the center ray
    // misses the opening (and retries did not land inside), aim segment 1 into
    // the nearest point of the opening so the wall beside the portal does not
    // notch the edge. Sun uses light.direction for shading too, so keep it straight.
    float3 beyond_dir = direction;
    bool bent = false;
    if (!sun && !aimed && !portal_open(gate, crossing_at)) {
        float2 clamped = gate.shape.x > 0.5 ? crossing_at * (0.499 / max(length(crossing_at), 0.499)) : clamp(crossing_at, float2(-0.499), float2(0.499));
        float3 gx = gate.to_local[0].xyz / max(dot(gate.to_local[0].xyz, gate.to_local[0].xyz), 1e-8);
        float3 gy = gate.to_local[1].xyz / max(dot(gate.to_local[1].xyz, gate.to_local[1].xyz), 1e-8);
        crossing += gx * (clamped.x - crossing_at.x) + gy * (clamped.y - crossing_at.y);
        float3 seg1 = crossing - position;
        reach = length(seg1);
        direction = seg1 / max(reach, 1e-6);
        float3 seg2 = local.position_range.xyz - crossing;
        distance = length(seg2);
        beyond_dir = seg2 / max(distance, 1e-6);
        bent = true;
    }
    light.direction = direction;
    light.reach = reach;
    light.beyond_origin = transform_point(gate.through, crossing);
    light.beyond_direction = transform_vector(gate.through, beyond_dir);
    // Short of the lamp a light is in, as its rays on its own side stop.
    if (bent) {
        light.beyond_reach = max(light_reach(local, crossing, beyond_dir, distance), 0.0);
    } else {
        float stop = sun ? distance - 0.02 : light_reach(local, position, direction, distance);
        light.beyond_reach = max(stop - reach, 0.0);
    }
    return true;
}

#endif
