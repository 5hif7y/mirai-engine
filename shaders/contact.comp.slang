#include "native.slang"
//! variant hw MIRAI_HW_RT=1
//! constant screen MIRAI_CONTACT_SCREEN
//! constant gather_only MIRAI_GATHER_ONLY
//! constant unlayered MIRAI_GATHER_UNLAYERED
//! constant coarse MIRAI_CONTACT_COARSE
// The probe gather always runs at the requested lighting rate. Contact optionally
// attenuates the same lobes without another pass or an intermediate AO texture.
#include "lighting.slang"
#include <extension_hooks.slang>
#define CONTACT_GROUP 16
#define MIRAI_GROUP_X CONTACT_GROUP
#define MIRAI_GROUP_Y CONTACT_GROUP
#define MIRAI_GROUP_Z 1
// Metres: how far from a pixel what shadows it can stand.
#define CONTACT_RADIUS 0.6
// Metres: how far what hides the sky from a point beyond the probe volume can stand.
#define SKY_REACH 1e4
// Of the height of the view, the farthest a tap of the horizon search lands.
#define CONTACT_SCREEN_SHARE 0.06
// Of its distance, how far what hides the sky from a point beyond the probe
// volume can stand in the horizon search.
#define SKY_SCREEN_SHARE 0.05
// The sine of the rise over its tangent plane a tap needs before it hides
// anything: what a normal map tilts on a flat surface hides nothing.
#define CONTACT_RISE_BIAS 0.15
// What a tap on a surface that lets light through hides of what a solid one
// would: grass and leaves darken what stands among them, not as walls do.
#define CONTACT_THIN_SHARE 0.7

// scale: the pixels across a point, 1 or 2.
struct Params_Block { uint scale; uint layers; uint transmission; uint geometry; };
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
#include "gbuffer.slang"
#include "pixel.slang"
#include "direct_samples.slang"
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<float4> g_depth : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
#define VIS_ID_SLOT SLOT_PASS0
#define VIS_CLUSTERS_SLOT SLOT_PASS2
#define VIS_IDS_VALID (params.geometry != 0u)
#include "vis_geometry.slang"
#include "gbuffer_build.slang"
// x: the irradiance around the normal by the contact occlusion; y: the light
// around the specular lobe by its specular occlusion, packed (light_pack).
[[vk::binding(SLOT_PASS3, 0)]] [[vk::image_format("rg32f")]] RWTexture2D<float2> out_light : register(MIRAI_REGISTER(u, SLOT_PASS3), space0);
// x: the irradiance on the back side of thin surfaces; y: the light around
// the coat by its specular occlusion, or around the specular lobe where there
// is none, packed; untouched while MIRAI_GATHER_UNLAYERED.
[[vk::binding(SLOT_PASS4, 0)]] [[vk::image_format("rg32f")]] RWTexture2D<float2> out_back : register(MIRAI_REGISTER(u, SLOT_PASS4), space0);

// A one-point halo completes both footprints. Depth retains the side of
// the opening. The mean uses the hidden share so open ground stays exactly open.
#define CONTACT_TILE (CONTACT_GROUP + 2)
#define CONTACT_BORDER (CONTACT_TILE * CONTACT_TILE - CONTACT_GROUP * CONTACT_GROUP)
groupshared float tile_depth[CONTACT_TILE * CONTACT_TILE];
groupshared mhalf3 tile_normals[CONTACT_TILE * CONTACT_TILE];
groupshared mhalf4 tile_bent_hidden[CONTACT_TILE * CONTACT_TILE];

// The contact occlusion of a point by its rays, turned by `turn` (of a turn).
// bias: by how much they leave the surface (view_bias of the distance from the
// eye, which says how well its place is known); where that takes their whole
// reach a point is wider than what could stand that near it, and nothing
// shadows it. beyond: how far past the probe volume it is (probe_volume_beyond).
float contact_occlusion(float turn, float3 position, float3 n, float bias, float beyond) {
    float3 t = normalize(abs(n.y) < 0.99 ? cross(n, float3(0.0, 1.0, 0.0)) : cross(n, float3(1.0, 0.0, 0.0)));
    float3 b = cross(n, t);
    float3 origin = offset_origin(position, n, bias);
    bool near = beyond < 1.0 && bias < CONTACT_RADIUS;
    float hidden = 0.0, covered = 0.0;
    [loop]
    for (uint i = 0u; i < CONTACT_RAYS; i++) {
        float u = (float(i) + 0.5) / float(CONTACT_RAYS);
        float phi = float(i) * 2.3999632 + turn * 6.2831853;
        float r = sqrt(u);
        float3 dir = t * (r * cos(phi)) + b * (r * sin(phi)) + n * sqrt(1.0 - u);
        if (near) {
            // Solid surfaces occlude fully by proximity; thin transmitting foliage
            // passes partial light through each layer so dense canopies still
            // produce short-range sky occlusion instead of leaking full light.
            Ray_Path path;
            ray_through = float3(1.0);
            ray_through_each = float3(0.6);
            ray_through_crossed = 0u;
            ray_through_instance = INVALID;
            Hit hit = trace_ray(origin, dir, 0.0, CONTACT_RADIUS, true, path, BLEND_PASSES | BLEND_THIN);
            // What stands nearer shadows more, so that the edge of the occlusion fades.
            float solid = hit.instance != INVALID ? 1.0 - hit.t / CONTACT_RADIUS : 0.0;
            float canopy = ray_through_crossed > 0u ? (1.0 - ray_through.r) * 0.55 : 0.0;
            hidden += max(solid, canopy);
        }
        // The sky is hidden by what casts shadows, as the sun is.
        if (beyond > 0.0 && !trace_visible(origin, dir, SKY_REACH)) covered += 1.0;
    }
    return lerp(saturate(1.0 - hidden / float(CONTACT_RAYS) * 1.5), 1.0 - covered / float(CONTACT_RAYS), beyond);
}

// The contact occlusion of a point at `position` of pixel p, of linear depth
// `depth`, from the depth of the view about it: along one or two perpendicular lines
// across the view, turned by `turn` (of a turn), each side keeps the highest
// rise over the tangent plane of what its taps show within the reach, which
// hides the cosine-weighted share sin^2 of that side. Near the eye what stands
// nearer hides more, as the rays weigh it; beyond the probe volume a tap hides
// the sky whole within a reach of a share of the distance. A tap off the view,
// on the sky or across the opening of a nested view hides nothing, nor does
// one past the reach: what stands far before the point (thick foreground) is
// not taken for its horizon. away: the mean over the lines of the tangent
// ways towards the highest tap of each side by what that side hides, which
// leans the normal off what hides it (the bent normal, n + away).
float contact_horizon(int2 p, float turn, float3 position, float3 n, float depth,
                      float bias, float beyond, out float3 away) {
    away = float3(0.0);
    float linear = depth_distance(depth);
    float width = frame.footprint.x + frame.footprint.y * linear;
    float reach = lerp(CONTACT_RADIUS, max(CONTACT_RADIUS, linear * SKY_SCREEN_SHARE), beyond);
    float pixels = min(reach / width, frame.resolution.y * CONTACT_SCREEN_SHARE);
    if (pixels < 1.0) return 1.0;
    uint2 size = uint2(frame.resolution);
    // One axis still gives the 3x3 filter eighteen directions. Stagger its
    // radii twice across the half turn to separate adjacent pairs of taps.
    uint sides = MIRAI_CONTACT_COARSE ? 2u : 4u;
    uint taps = MIRAI_CONTACT_COARSE ? 2u : 3u;
    float offset = frac(turn * (MIRAI_CONTACT_COARSE ? 2.0 : 5.0) + 1.0 / 6.0);
    float3 f = (float3(0.0, 1.0, 2.0) + offset) / float(taps);
    float3 radii = max(pixels * f * f, float3(1.0, 2.0, 3.0));
    float2 along = float2(cos(turn * PI), sin(turn * PI));
    Vis_Geometry_Steps steps = vis_geometry_steps(p);
    float bias2 = bias * bias, reach2 = reach * reach;
    float attenuation = (1.0 - beyond) / reach;
    bool transmission = !MIRAI_GATHER_UNLAYERED && params.transmission != 0u;
    float hidden = 0.0;
    [loop]
    for (uint i = 0u; i < sides; i++) {
        mhalf side = mhalf(0.0);
        float3 towards = float3(0.0);
        [loop]
        for (uint k = 0u; k < taps; k++) {
            int2 at = p + int2(floor(0.5 + along * radii[k]));
            if (any(uint2(at) >= size)) break;
            float d = opaque_depth_at(g_depth, at);
            if (depth_empty(d) || !depth_same_side(d, depth)) continue;
            // A tap farther away on the camera axis cannot be in the search sphere.
            if (!depth_nested(depth) && abs(d - depth) >= reach) continue;
            float3 to = vis_geometry_offset(p, depth, position, at, d, at, steps);
            float height = dot(n, to);
            if (height <= 0.0) continue;
            float apart2 = dot(to, to);
            if (apart2 <= bias2 || apart2 >= reach2) continue;
            if (height * height <= (CONTACT_RISE_BIAS * CONTACT_RISE_BIAS) * apart2) continue;
            float inverse = rsqrt(apart2);
            mhalf rise = mhalf(saturate((height * inverse - CONTACT_RISE_BIAS)
                                        / (1.0 - CONTACT_RISE_BIAS)));
            mhalf hides = rise * rise * mhalf(1.0 - apart2 * inverse * attenuation);
            // Transmission can only lower the tap. A smaller one needs no material read.
            if (hides <= side) continue;
            if (transmission) {
                uint row = vis_geometry_material(at);
                if (row != INVALID && direct_thin(materials[row].shared.layers)) {
                    hides *= mhalf(CONTACT_THIN_SHARE);
                    if (hides <= side) continue;
                }
            }
            side = hides;
            towards = to - n * height;
        }
        along = MIRAI_CONTACT_COARSE ? -along : float2(-along.y, along.x);
        hidden += side;
        if (side > 0.0) away -= towards * (float(side) * rsqrt(max(dot(towards, towards), 1e-12)));
    }
    hidden *= 1.0 / float(sides);
    away *= 2.0 / float(sides);
    return lerp(saturate(1.0 - hidden * 1.5), 1.0 - hidden, beyond);
}

// Contact rays trace the undeformed mesh. Match the hemisphere to its plane
// even on thin moving triangles with no continuous depth on one axis.
float3 contact_rest_normal(uint id, float3 n) {
    Visible_Cluster entry = vis_clusters[visibility_entry(id)];
    Instance inst = scene_instance(entry.instance);
    Mesh mesh = meshes[instance_mesh(inst)];
    Cluster cluster = cluster_at(entry.cluster);
    Cluster_Block block = visible_block(mesh, cluster, entry);
    uint3 corners = block_triangle(block, visibility_triangle(id));
    float3 a = block_rest_position(mesh, cluster, block, corners.x);
    float3 b = block_rest_position(mesh, cluster, block, corners.y);
    float3 c = block_rest_position(mesh, cluster, block, corners.z);
    float3 face = cross(b - a, c - a);
    if (dot(face, face) < 1e-20) return n;
    face = transform_normal(inst.world_inv, face);
    return dot(face, n) < 0.0 ? -face : face;
}

// The contact occlusion of point q, at pixel p of linear depth `depth`, where
// `pixel` is and with that normal, and the bent normal of its horizon.
float contact_point(int2 q, int2 p, float depth, Pixel pixel, float3 normal, uint id,
                    out float3 bent) {
    float turn;
    if (MIRAI_CONTACT_SCREEN) {
        // Nine distinct orientations even modulo the two perpendicular lines.
        turn = float(direct_place(q.yx)) / 9.0;
    } else {
        const uint turns[16] = {0u, 8u, 2u, 10u, 12u, 4u, 14u, 6u,
                                3u, 11u, 1u, 9u, 15u, 7u, 13u, 5u};
        turn = float(turns[(uint(q.x) & 3u) + 4u * (uint(q.y) & 3u)]) / 16.0;
    }
    float bias = view_bias(pixel.distance);
    float beyond = probe_volume_beyond(pixel.position);
    float contact = 1.0;
    float3 away = float3(0.0);
    if (beyond > 0.0 || bias < CONTACT_RADIUS) {
        contact = contact_horizon(p, turn, pixel.position, normal, depth, bias, beyond, away);
        // Its rays leave from where the point rests: what they meet rests there.
        if (!MIRAI_CONTACT_SCREEN) {
            float3 moved = pixel_rest(p, depth);
            float3 rest = pixel.position - moved;
            float3 axis = normal;
            if (id != 0u && any(moved != 0.0)) axis = contact_rest_normal(id, normal);
            contact = min(contact, contact_occlusion(turn, rest, axis, bias, beyond));
        }
    }
    bent = normalize(normal + away);
    return contact;
}

// Project the increments of vis_geometry_offset onto the plane once per receiver.
// Each tap then needs only the signed depth to recover its height above the plane.
struct Contact_Plane {
    float dz;
    float2 eye, ray;
    float falloff;
};

mhalf contact_weight(uint cell, int2 p, int2 offset, float3 position, float3 n, float depth,
                     Contact_Plane plane) {
    float d = tile_depth[cell];
    if (depth_empty(d) || !depth_same_side(d, depth)) return mhalf(0.0);
    mhalf facing = mhalf(saturate(dot(tile_normals[cell], mhalf3(n))));
    if (facing < 0.5) return mhalf(0.0);
    float height = plane.dz * (d - depth) + dot(float2(offset), plane.eye + plane.ray * d);
#ifdef MIRAI_NESTED_VIEWS
    if (depth_nested(depth)) {
        int2 tap = p + offset;
        height = dot(n, vis_geometry_offset(p, depth, position, tap, d, tap));
    }
#endif
    mhalf facing2 = facing * facing;
    mhalf facing4 = facing2 * facing2;
    return mhalf(exp2(-abs(height) * plane.falloff)) * facing4 * facing4;
}

// Only anisotropic points need mesh tangents. Use the visible cut and posed
// vertices, without evaluating a surface program or sampling normal maps.
float3 contact_anisotropy_axis(int2 p, uint id, float3 normal, float2 rotation) {
    Visible_Cluster entry = vis_clusters[visibility_entry(id)];
    Instance inst = scene_instance(entry.instance);
    Mesh mesh = meshes[instance_mesh(inst)];
    Cluster cluster = cluster_at(entry.cluster);
    Cluster_Block block = visible_block(mesh, cluster, entry);
    Gbuffer_Cluster k = gbuffer_cluster_of(entry.instance, inst, mesh, entry.material, entry.along);
    uint first = visibility_triangle(id) * 3u;
    float4 clip[3], t[3];
    [ForceUnroll] for (uint i = 0u; i < 3u; i++) {
        Gbuffer_Corner corner = gbuffer_corner_place(inst, mesh, cluster, block, k, first + i);
        clip[i] = view_clip(corner.world);
        t[i] = instance_tangent(inst, k.mirrored, corner.v.tangent);
    }
    float3 w = visibility_barycentrics(visibility_edges(clip[0], clip[1], clip[2]), float2(p) + 0.5);
    float4 tangent = t[0] * w.x + t[1] * w.y + t[2] * w.z;
    float3 axis = rotation.x * tangent.xyz + rotation.y * tangent.w * cross(normal, tangent.xyz);
    return axis - normal * dot(normal, axis);
}

// Every lane contributes before the barrier, including the last partial group.
float filter_contact(uint3 group, uint3 local, uint index, int2 points, int scale,
                     out float3 position, out float3 view, out float depth, out uint id,
                     out float3 n, out float3 bent) {
    int2 corner = int2(group.xy) * CONTACT_GROUP - 1;
    int2 own = int2(local.xy) + 1;
    int2 cell = own;
    // Pair opposite edges. The first 32 lanes cover the two columns without
    // corners and the next 36 cover both complete rows. Every lane ends on its own point.
    bool border = index < uint(CONTACT_BORDER);
    if (border) {
        int edge = int(index & 1u) * (CONTACT_TILE - 1);
        int k = int(index >> 1u);
        cell = k < CONTACT_GROUP ? int2(edge, k + 1) : int2(k - CONTACT_GROUP, edge);
    }
    mhalf4 sum;
    [loop]
    for (;;) {
        int2 at = corner + cell;
        int2 p = at * scale;
        depth = all(uint2(at) < uint2(points)) ? opaque_depth_at(g_depth, p) : 0.0;
        position = view = n = bent = float3(0.0);
        id = 0u;
        sum = mhalf4(0.0);
        if (!depth_empty(depth)) {
            Pixel hit = pixel_at(p, (float2(p) + 0.5) * frame.inv_resolution, depth);
            position = hit.position;
            view = -hit.view;
            id = vis_geometry_id(p);
            n = vis_geometry_plane(p, depth, hit, id);
            float contact = contact_point(at, p, depth, hit, n, id, bent);
            sum = mhalf4(float4(bent, 1.0 - contact));
        }
        uint i = uint(cell.x + cell.y * CONTACT_TILE);
        tile_depth[i] = depth;
        tile_normals[i] = mhalf3(n);
        tile_bent_hidden[i] = sum;
        if (!border) break;
        border = false;
        cell = own;
    }
    GroupMemoryBarrierWithGroupSync();
    if (depth_empty(depth)) return 1.0;
    int2 p = (corner + own) * scale;
    Vis_Geometry_Steps steps = vis_geometry_steps(p);
    Contact_Plane plane;
    plane.dz = dot(n, steps.ray);
    plane.eye = float2(dot(n, steps.eye_dx), dot(n, steps.eye_dy));
    plane.ray = float2(dot(n, steps.ray_dx), dot(n, steps.ray_dy));
    // Each 2x2 of ray receivers shares a 4x4 window of all sixteen turns.
    // The same one-point halo also surrounds each screen receiver's 3x3.
    int2 direction = MIRAI_CONTACT_SCREEN ? int2(1) : 1 - 2 * int2(local.xy & 1u);
    float width = frame.footprint.x + frame.footprint.y * depth_distance(depth);
    plane.falloff = 1.44269504 / (width * float(scale + 1)); // log2(e) per kernel width
    float far_falloff = 1.44269504 / (width * float(2 * scale + 1));
    mhalf weights = mhalf(1.0);
    [ForceUnroll]
    for (int y = -1; y <= 2; y++) {
        [ForceUnroll]
        for (int x = -1; x <= 2; x++) {
            if (MIRAI_CONTACT_SCREEN && (x == 2 || y == 2)) continue;
            if (x == 0 && y == 0) continue;
            int2 delta = int2(x, y) * direction;
            int2 tap = own + delta;
            uint i = uint(tap.x + tap.y * CONTACT_TILE);
            Contact_Plane kernel = plane;
            if (x == 2 || y == 2) kernel.falloff = far_falloff;
            mhalf w = contact_weight(i, p, delta * scale, position, n, depth, kernel);
            sum += tile_bent_hidden[i] * w;
            weights += w;
        }
    }
    bent = normalize(float3(sum.xyz));
    return saturate(1.0 - float(sum.w) / float(weights));
}

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 group : SV_GroupID, uint3 local : SV_GroupThreadID, uint index : SV_GroupIndex) {
    int scale = int(params.scale);
    bool layered = !MIRAI_GATHER_UNLAYERED && params.layers != 0u;
    int2 points = direct_points(scale);
    int2 q = int2(group.xy) * CONTACT_GROUP + int2(local.xy);
    int2 p = q * scale;
    float depth, contact = 1.0;
    float3 n, bent;
    float3 position, view;
    uint id;
    if (MIRAI_GATHER_ONLY) {
        if (any(q >= points)) return;
        depth = opaque_depth_at(g_depth, p);
        id = 0u;
        position = view = n = bent = float3(0.0);
        if (!depth_empty(depth)) {
            Pixel pixel = pixel_at(p, (float2(p) + 0.5) * frame.inv_resolution, depth);
            position = pixel.position;
            view = -pixel.view;
            id = vis_geometry_id(p);
            n = vis_geometry_plane(p, depth, pixel, id);
        }
    } else {
        contact = filter_contact(group, local, index, points, scale, position, view, depth, id, n, bent);
        if (any(q >= points)) return;
    }
    if (depth_empty(depth)) {
        out_light[q] = float2(0.0);
        if (layered) out_back[q] = float2(0.0);
        return;
    }
    // Only scalar lobe widths and presence come from the row. Maps, programs
    // and layer response are evaluated once at the receiving pixel.
    uint row = vis_geometry_row(id);
    float roughness = 0.5;
    uint bits = 0u;
    if (row != INVALID) {
        roughness = materials[row].shared.roughness;
        if (layered) {
            bits = materials[row].shared.layers & (MATERIAL_LAYER_DIFFUSE_TRANSMISSION
                                                 | MATERIAL_LAYER_COAT | MATERIAL_LAYER_ANISOTROPY);
        }
    } else if (layered && params.transmission != 0u) {
        bits = MATERIAL_LAYER_DIFFUSE_TRANSMISSION;
    }
    // Only the layers use BRDF albedo here. Zero reflectance skips its lookup
    // while still setting up the same mirror direction and width for the probes.
    Shading s;
    if (bits == 0u) {
        s = shading_surface(position, n, view, float3(0.0), 0.0, roughness, float3(0.0), 0.0);
    } else {
        s = shading_surface(position, n, view, float3(0.0), 0.0, roughness);
        Material_Layers layers = material_layers_none();
        layers.bits = bits & (MATERIAL_LAYER_DIFFUSE_TRANSMISSION | MATERIAL_LAYER_COAT);
        if ((bits & MATERIAL_LAYER_ANISOTROPY) != 0u) {
            Material_Anisotropy grooves = materials[row].blocks.anisotropy;
            if (grooves.amount > 0.0) {
                float3 axis = contact_anisotropy_axis(p, id, n, grooves.rotation);
                if (dot(axis, axis) > 1e-8) {
                    layers.bits |= MATERIAL_LAYER_ANISOTROPY;
                    layers.tangent = normalize(axis);
                    layers.anisotropy = grooves.amount;
                }
            }
        }
        if ((bits & MATERIAL_LAYER_COAT) != 0u) {
            layers.coat = 1.0;
            layers.coat_normal = n;
            layers.coat_roughness = materials[row].blocks.coat.roughness;
        }
        layers.diffuse_transmission = 1.0;
        shading_layers(s, layers, 0.0);
    }
    uint wants = INDIRECT_DIFFUSE | INDIRECT_SPECULAR | (s.coat > 0.0 ? INDIRECT_COAT : 0u);
    bool thin = direct_thin(bits);
    if (!thin) wants |= INDIRECT_NO_BACK;
    Indirect light = indirect_lobes(position - pixel_rest(p, depth), n, view, s, wants, 1.0);
    // The light around each lobe keeps the share of its cone within the cone
    // the contact occlusion leaves open about the bent normal: the probes see
    // past what stands this near, and a lobe reads them at least as wide as
    // their narrow lobes (PROBE_GLOSS_ROUGHNESS).
    bool occlude = !MIRAI_GATHER_ONLY && contact < 1.0;
    if (occlude) {
        light.radiance *= specular_cone_occlusion(n, bent, contact, dominant_direction(s),
                                                 max(s.roughness, PROBE_GLOSS_ROUGHNESS));
    }
    float specular = light_pack(light.radiance);
    out_light[q] = float2(light_pack(light.irradiance * contact), specular);
    // A coated pixel next to a point without coat takes its specular light,
    // which is around the same mirror direction, rather than none.
    if (layered) {
        if (s.coat > 0.0) {
            if (occlude) light.coat_radiance *= specular_cone_occlusion(n, bent, contact,
                coat_dominant_direction(s), max(s.coat_roughness, PROBE_GLOSS_ROUGHNESS));
            specular = light_pack(light.coat_radiance);
        }
        float back = thin ? light_pack(light.back_irradiance) : light_pack(float3(0.0));
        out_back[q] = float2(back, specular);
    }
}
