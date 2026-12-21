#include "native.slang"
//! variant motion FORWARD_MOTION=1
//! variant normal FORWARD_NORMAL=1
//! variant motion_normal FORWARD_MOTION=1 FORWARD_NORMAL=1
#define FORWARD_DEPTH
#include "forward_opaque.slang"
#include "foliage_impostor.slang"

[shader("fragment")]
Forward_Output main(Impostor_Varyings input, float4 pixel_position : SV_Position) {
    // A pixel the fading mesh still covers is not drawn, and the reverse: the
    // two make the instance whole. Far away it fades out as the batches do.
    uint2 pixel = uint2(pixel_position.xy);
    if (!fade_pixel_left(pixel, input.fades.x) || fade_pixel_left(pixel, input.fades.y)) discard;
    Impostor_Row row = impostor_rows[input.frames.w];
    float3 origin = input.local;
    float3 dir = input.eye.w > 0.5 ? normalize(input.local - input.eye.xyz) : input.eye.xyz;
    float radius = row.sphere.w;
    float3 center = row.sphere.xyz;
    uint n = max(row.frames.w & 0xffffu, 2u);
    float lod = input.weights.w;
    float covered = 0.0;
    float3 color = float3(0.0);
    float3 normal = float3(0.0);
    float3 surface = float3(0.0);
    float4 terms = float4(0.0); // roughness, metallic, occlusion, diffuse transmission
    for (uint k = 0u; k < 3u; k++) {
        float weight = input.weights[k];
        if (weight <= 0.0) continue;
        uint2 at = uint2(input.frames[k] & 0xffffu, input.frames[k] >> 16u);
        float3 d = impostor_direction(n, at);
        float facing = dot(dir, d);
        if (facing > -1e-4) continue;
        float3 right, up;
        impostor_axes(d, right, up);
        // The ray meets the plane of the frame through the centre, then the
        // plane of the leaves the frame keeps there: depth 0.5 is the centre.
        float to_center = dot(center - origin, d);
        float3 p = origin + dir * (to_center / facing);
        float2 uv = float2(dot(p - center, right), -dot(p - center, up)) / (2.0 * radius) + 0.5;
        float2 atlas = (float2(at) + saturate(uv)) / float(n);
        float depth = material_textures[mirai_nonuniform(row.frames.y)].SampleLevel(material_sampler, atlas, lod).a;
        p = origin + dir * (((0.5 - depth) * 2.0 * radius + to_center) / facing);
        uv = float2(dot(p - center, right), -dot(p - center, up)) / (2.0 * radius) + 0.5;
        if (any(uv < 0.0) || any(uv > 1.0)) continue;
        atlas = (float2(at) + uv) / float(n);
        float4 albedo = material_textures[mirai_nonuniform(row.frames.x)].SampleLevel(material_sampler, atlas, lod);
        float4 shape = material_textures[mirai_nonuniform(row.frames.y)].SampleLevel(material_sampler, atlas, lod);
        float4 material = material_textures[mirai_nonuniform(row.frames.z)].SampleLevel(material_sampler, atlas, lod);
        float share = weight * albedo.a;
        covered += share;
        color += albedo.rgb * share;
        normal += (shape.rgb * 2.0 - 1.0) * share;
        surface += p * share;
        terms += material * share;
    }
    if (covered < 0.5) discard;
    color /= covered;
    surface /= covered;
    terms /= covered;
    float roughness = terms.x;
    float metallic = terms.y;
    // What the instance shows of its own, as an instance of a batch does.
    uint own = input.color;
    color *= float3(float(own & 255u), float((own >> 8u) & 255u), float((own >> 16u) & 255u)) / 255.0;
    surface_wet(color, roughness, metallic, float(own >> 24u) / 255.0);
    float4 world[3] = {input.world0, input.world1, input.world2};
    float3 place = transform_point(world, surface);
    // Normals go by the inverse transpose: the axes divided by their squared scales.
    float3 axis_x = float3(world[0].x, world[1].x, world[2].x);
    float3 axis_y = float3(world[0].y, world[1].y, world[2].y);
    float3 axis_z = float3(world[0].z, world[1].z, world[2].z);
    float3 turned = axis_x * (normal.x / max(dot(axis_x, axis_x), 1e-12)) + axis_y * (normal.y / max(dot(axis_y, axis_y), 1e-12)) + axis_z * (normal.z / max(dot(axis_z, axis_z), 1e-12));
    turned = dot(turned, turned) > 1e-12 ? normalize(turned) : to_eye(place);
    // The light its leaves let through, in the color its materials give it.
    Material_Layers layers = material_layers_none();
    if (terms.w > 0.0) {
        layers.bits = MATERIAL_LAYER_DIFFUSE_TRANSMISSION;
        layers.diffuse_transmission = terms.w;
        layers.diffuse_transmission_color = row.transmission.rgb;
    }
    Gbuffer_Pixel g = (Gbuffer_Pixel)0;
    g.base_color = saturate(color);
    g.metallic = metallic;
    g.normal = turned;
    g.roughness = roughness;
    g.occlusion = terms.z;
    g.f0 = lerp(float3(0.04), g.base_color, metallic);
    g.f90 = 1.0;
    g.bits = layers.bits;
    g.layers = layers;
    float3 pivot = float3(world[0].w, world[1].w, world[2].w);
    float3 rest = impostor_rest(place, pivot, input.lean.xy);
    float2 motion = float2(0.0);
#ifdef FORWARD_MOTION
    float3 prior = impostor_rest(rest, pivot, -input.lean.zw);
    motion = visibility_motion(view_clip_unjittered(place), view_clip_previous(prior));
#endif
    return forward_opaque(g, pixel_position.xy, place, rest, motion);
}
