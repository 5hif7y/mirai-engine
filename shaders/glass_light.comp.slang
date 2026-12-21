#include "native.slang"
//! variant hw MIRAI_HW_RT=1
//! variant mapped MIRAI_NO_SHADOW_RAYS=1
// front: while no glass in sight may transmit diffusely (Translucent.transmits), the back of none is lit.
//! constant front MIRAI_GLASS_LIGHT_FRONT
//! constant dry MIRAI_DRY_VIEW
//! constant blend MIRAI_GLASS_BLEND
//! constant unlayered MIRAI_MATERIAL_NO_LAYERS
// Shade a peel once. Only the sun can cast a per-pixel shadow here.
// Local and extension lights come from the half-resolution points.
#define GLASS_LIGHT
#define MIRAI_LIGHT_MAPS
#define SUN_SHADOW_SLOT SLOT_GLASS_DEPTH
#include "glass_pass.slang"
#include "direct_samples.slang"
#include "aerial.slang"
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
#define MIRAI_GROUP_Z 1
[[vk::binding(SLOT_PASS2, 0)]] Texture2D<float4> points : register(MIRAI_REGISTER(t, SLOT_PASS2), space0);
[[vk::binding(SLOT_PASS9, 0)]] Texture2D<float4> point_probes : register(MIRAI_REGISTER(t, SLOT_PASS9), space0); // glass_probes_texel

// What the points around pixel p of the layer give it: the light of the
// points over their reflectance, from those of the four around it that lie
// on its surface, as the pixels of the opaque scene take theirs
// (vis_light.slang); where none does, from the nearest of its instance,
// else from that of its own 2x2. The light of the probes comes from those on
// its surface that read it alone (`probes`).
struct Points_Seen {
    float3 light;
    float3 diffuse;
    float4 specular;
    bool probes;
};
Points_Seen glass_points_at(int2 p, Glass g, uint instance) {
    int2 size = glass_points_size();
    float2 at = float2(p) * 0.5;
    int2 low = int2(floor(at));
    float2 f = at - float2(low);
    float4 normal = float4(g.normal, frame.footprint.x + frame.footprint.y * view_depth(g.position));
    float3 sum = float3(0.0), nearest = points.Load(int3(p / 2, 0)).rgb, diffuse = float3(0.0);
    float4 specular = float4(0.0);
    float weight = 0.0, read = 0.0, best = -1.0;
    [unroll]
    for (uint i = 0u; i < 4u; i++) {
        int2 o = int2(int(i & 1u), int(i >> 1u));
        int2 q = low + o;
        if (any(q >= size)) continue;
        float4 texel = points.Load(int3(q, 0));
        if (!(texel.a > 0.5)) continue;
        int2 source = min(q * 2 + glass_point_pixel(uint(texel.a) - 1u), int2(frame.resolution) - 1);
        if (layer_meta.Load(int3(source, 0)).y != instance) continue;
        float w = (o.x != 0 ? f.x : 1.0 - f.x) * (o.y != 0 ? f.y : 1.0 - f.y) + 1e-4;
        if (w > best) {
            best = w;
            nearest = texel.rgb;
        }
        float3 position = position_from_depth((float2(source) + 0.5) * frame.inv_resolution, layer_depth.Load(int3(source, 0)).r);
        if (!direct_surface(g.position, normal, position, glass_normal(source), 2.0)) continue;
        sum += w * texel.rgb;
        weight += w;
        float4 d = point_probes.Load(int3(glass_probes_texel(q, 0u), 0));
        if (!(d.a >= 0.0)) continue;
        diffuse += w * d.rgb;
        specular += w * float4(point_probes.Load(int3(glass_probes_texel(q, 1u), 0)).rgb, d.a);
        read += w;
    }
    Points_Seen seen;
    seen.light = weight > 0.0 ? sum / weight : nearest;
    seen.probes = read > 0.0;
    seen.diffuse = seen.probes ? diffuse / read : float3(0.0);
    seen.specular = seen.probes ? specular / read : float4(0.0);
    return seen;
}

// The thickness of a solid that is a pane seen through one of its large
// faces, and the direction across it that leaves that face: its mesh lies on
// the two faces of its box across the axis that is thinner than a fifth of
// the others. 0 for any other solid.
float pane_thickness(uint instance, float3 normal, out float3 across) {
    Instance inst = instances[instance];
    Mesh mesh = meshes[instance_mesh(inst)];
    float3 half_size = 0.5 * (mesh.bounds_max.xyz - mesh.bounds_min.xyz);
    float thickness = FLT_MAX, sides = FLT_MAX;
    uint thin = 0u;
    across = 0.0;
    [ForceUnroll]
    for (uint i = 0u; i < 3u; i++) {
        float3 axis = float3(inst.world[0][i], inst.world[1][i], inst.world[2][i]);
        float scale = length(axis);
        float extent = 2.0 * half_size[i] * scale;
        sides = min(sides, max(thickness, extent));
        if (extent < thickness) {
            thickness = extent;
            thin = i;
            across = scale > 0.0 ? axis / scale : float3(0.0);
        }
    }
    if (dot(across, normal) < 0.0) across = -across;
    bool slab = ((mesh.slab_axes >> thin) & 1u) != 0u;
    return slab && thickness <= 0.2 * sides && dot(across, normal) >= 0.98 ? thickness : 0.0;
}

// The way of the view across a closed solid: a slab as thick as its pane, or
// else as its material says, under the face it entered, no farther than the
// box of the instance. It leaves by the parallel face, in its original
// direction; a face that would reflect it inside keeps the entry bend.
float solid_exit(Material m, Glass g, uint instance, inout float3 direction, out float3 exit) {
    float3 across;
    float pane = pane_thickness(instance, g.normal, across);
    if (!(pane > 0.0)) { pane = m.thickness; across = g.normal; }
    Instance inst = instances[instance];
    float path = min(pane / max(dot(direction, -across), 1e-3),
                     glass_box_exit(g.position, direction, inst.bounds_min.xyz, inst.bounds_max.xyz));
    exit = g.position + direction * path;
    float3 outside = refract(direction, across, m.ior);
    if (dot(outside, outside) > 0.0) direction = outside;
    return path;
}

// Resolve the two sides of the critical angle over a pixel. Fresnel is
// continuous at the critical angle but its slope there is unbounded.
float3 glass_leave(int2 p, float2 uv, float depth, Glass g, Material m, uint instance) {
    float covered = saturate(g.alpha);
    float3 face = (1.0 - covered) * scene.Load(int3(p, 0)).rgb + covered * g.emission;
    if (!(covered > 0.0)) return face;
    float cosine = saturate(dot(g.view, g.normal));
    float eta = 1.0 / max(m.ior, 1e-3);
    float critical = sqrt(saturate(1.0 - eta * eta));
    float width = 0.5 * (frame.footprint.y + g.roughness * g.roughness);
    float reflection = fresnel_dielectric(cosine, eta);
    if (abs(cosine - critical) < width && critical > 0.0) {
        float share = saturate(0.5 + (cosine - critical) / (2.0 * width));
        cosine = min(1.0, 0.5 * (critical + cosine + width));
        reflection = lerp(1.0, fresnel_dielectric(cosine, eta), share);
    }
    if (reflection < 1.0) {
        float3 tangent = -g.view + dot(g.view, g.normal) * g.normal;
        float3 outside = tangent * m.ior - g.normal * sqrt(saturate(1.0 - m.ior * m.ior * (1.0 - cosine * cosine)));
        face += covered * scene_refracted(g.position, normalize(outside), depth, g.roughness, uv)
            * surface_through(m, g.base_color, float3(reflection));
    }
    float3 transmission = material_absorption(m, params.max_distance);
    float3 around = float3(0.0);
    if (any(transmission != 0.0)) {
        Shading s = glass_shading(m, g);
        around = indirect_lobes(g.position, g.normal, g.view, s, INDIRECT_SPECULAR, g.occlusion).radiance;
    }
    float3 back = reflect(-g.view, g.normal);
    float3 inside = around * transmission
        + solid_scatter(m, instance, g.position, back, params.max_distance, params.medium_top);
    return face + covered * inside * reflection;
}

// Keep the local light tree out of the pixel bindings. The atlas answers
// every mapped front. Thin backs can recover light across other thin faces.
float3 glass_sun(Shading s) {
    float3 light = 0.0;
    uint sides = !MIRAI_GLASS_LIGHT_FRONT && SHADOW_RAYS && shading_transmits(s) ? 2u : 1u;
    [loop]
    for (uint side = 0u; side < sides; side++) {
        bool thin = side != 0u;
        Shading face = thin ? shading_back(s) : s;
        float3 sun;
        if (!direct_sun(face, 1.0, true, sun)) continue;
        float mapped = sun_shadow_seen(face.position, face.normal, true);
        float3 visible = mapped;
#ifndef MIRAI_NO_SHADOW_RAYS
        if (mapped < (thin ? 1.0 : 0.0)) {
            float3 origin = offset_origin(face.position, face.normal, view_bias(eye_distance(face.position)));
            float3 dir = frame.sun_direction.xyz;
            uint crossed;
            visible = trace_shadow(origin, dir, sun_reach(origin, dir), true, thin, face.diffuse, crossed);
            if (mapped >= 0.0) visible = mapped + (1.0 - mapped) * (crossed != 0u ? visible : 0.0);
        }
#endif
        light += sun * visible;
    }
    return light;
}

float3 glass_lit(int2 p, Glass g, Shading s, uint instance, bool sheet, float covered) {
    if ((s.layers & MATERIAL_LAYER_UNLIT) != 0u) return g.emission * covered;
    Points_Seen seen = (Points_Seen)0;
    if (params.points != 0u) seen = glass_points_at(p, g, instance);
    float3 around;
    [branch]
    if (seen.probes && glass_probes_shared(s)) around = glass_indirect_given(g, s, seen.diffuse, seen.specular, sheet);
    else around = glass_indirect(g, s, 0.0, covered, sheet);
    return (glass_sun(s) + g.emission + seen.light * glass_point_reflectance(s) + around) * covered;
}

float3 glass_composite(int2 p, float2 uv, float depth) {
    uint4 surface = layer_surface.Load(int3(p, 0));
    uint4 meta = layer_meta.Load(int3(p, 0));
    uint bits = glass_bits(surface);
    uint instance = meta.y;
    Material m = material_row(meta.x, material_values_of(instance));
    Glass g = glass_of(p, uv, depth, surface, meta);
    float covered = saturate(g.alpha);
    if (!MIRAI_GLASS_BLEND && (bits & GBUFFER_GLASS_EXIT) != 0u) {
        glass_coverage(p, covered);
        return glass_leave(p, uv, depth, g, m, instance);
    }
    bool sheet = (bits & GBUFFER_GLASS_SHEET) != 0u;
    Shading s = glass_shading(m, g);
    float3 own = g.emission * covered;
    bool matched = m.transmission == 1.0 && g.f90 == 0.0 && all(g.f0 == 0.0) && g.layers.bits == 0u;
    if (covered > 0.0 && !matched) own = glass_lit(p, g, s, instance, sheet, covered);
    Air_Between air = air_between(uv, length(g.position - frame.camera_position.xyz));
    // Lit blends outside a medium need no scene copy.
    if (MIRAI_GLASS_BLEND || (!(m.transmission > 0.0) && params.medium == 0u)) {
        glass_coverage(p, covered);
        return own * air.kept + (1.0 - covered) * out_color[p].rgb + covered * air.sent;
    }
    float3 sharp = scene.Load(int3(p, 0)).rgb;
    float4 effect = 0.0;
    float3 behind = sharp;
    if (sheet && params.wet_blend != 0u) {
        effect = wet_effect[p];
        if (covered < 1.0) behind = max(0.0, behind * (1.0 - effect.a) + effect.rgb);
    }
    if (!(covered > 0.0)) return behind;
    behind *= 1.0 - covered;
    float3 through = covered * glass_through(m, g, s);
    if (!material_solid(m)) {
        float3 passed = (1.0 - covered) + through;
        glass_coverage(p, 1.0 - luminance(saturate(passed)));
        float roughness = m.transmission > 0.0 ? g.roughness : 0.0;
        return own * air.kept + behind + scene_through(uv, depth, roughness, sharp, opaque_depth(uv)) * through
            + saturate(1.0 - passed) * air.sent;
    }
    float3 direction;
    float3 radiance;
    float path;
    float3 absorbed;
    if (sheet) {
        Sheet_Seen seen = sheet_through(m, g, uv, instance, sharp, effect);
        absorbed = seen.absorbed;
        radiance = seen.radiance;
        path = seen.travelled;
        direction = seen.direction;
    } else {
        float3 exit;
        direction = refract(-g.view, g.normal, 1.0 / m.ior);
        float3 outside = direction;
        path = solid_exit(m, g, instance, outside, exit);
        absorbed = material_absorption(m, path);
        radiance = scene_refracted(exit, outside, depth, g.roughness, uv) * absorbed;
    }
    // Through a top that faces up the view entered at the height of the top.
    float3 scattered = solid_scatter(m, instance, g.position, direction, path,
                                     g.normal.y > 0.7 ? g.position.y : SOLID_TOP_UNKNOWN);
    float3 passed = (1.0 - covered) + absorbed * through;
    glass_coverage(p, 1.0 - luminance(saturate(passed)), sheet && covered >= 0.5);
    return (own + scattered * through) * air.kept + behind + radiance * through + saturate(1.0 - passed) * air.sent;
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 dispatch_id : SV_DispatchThreadID) {
    int2 p = int2(dispatch_id.xy);
    if (any(p >= int2(frame.resolution))) return;
    float depth = layer_depth.Load(int3(p, 0)).r;
    if (depth <= 0.0) return;
    float2 uv = (float2(p) + 0.5) * frame.inv_resolution;
    out_color[p] = float4(finite_or_zero(glass_composite(p, uv, depth)), 1.0);
}
