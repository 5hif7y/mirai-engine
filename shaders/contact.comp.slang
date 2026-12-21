#include "native.slang"
//! variant hw MIRAI_HW_RT=1
//! constant screen MIRAI_CONTACT_SCREEN
//! constant gather_only MIRAI_GATHER_ONLY
//! constant unlayered MIRAI_GATHER_UNLAYERED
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
// Depth taps on each side of both perpendicular horizon lines.
#define CONTACT_STEPS 3u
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

// The points a group takes the mean of the contact occlusion over: its own
// and the 2 before and the 1 after them along each axis, from its first point
// less 2. Each holds its position in xyz, and in w the side of the opening of
// a nested view times 1 + its contact occlusion (0: none there).
// Decode both normals once per cell, not at every tap of the 4x4 filter.
// The bent normal's z fits beside the surface normal, keeping the three arrays
// under 16 KiB even where a shared float3 has the stride of a float4.
#define CONTACT_TILE (CONTACT_GROUP + 3)
#define CONTACT_BORDER (CONTACT_TILE * CONTACT_TILE - CONTACT_GROUP * CONTACT_GROUP)
groupshared float4 tile_points[CONTACT_TILE * CONTACT_TILE];
groupshared float4 tile_normals[CONTACT_TILE * CONTACT_TILE];
groupshared float2 tile_bent_xy[CONTACT_TILE * CONTACT_TILE];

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
// `depth`, from the depth of the view about it: along two perpendicular lines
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
float contact_horizon(int2 p, float turn, float3 position, float3 n, float depth, float bias, float beyond, out float3 away) {
    away = float3(0.0);
    float linear = depth_distance(depth);
    float width = frame.footprint.x + frame.footprint.y * linear;
    float reach = lerp(CONTACT_RADIUS, max(CONTACT_RADIUS, linear * SKY_SCREEN_SHARE), beyond);
    float pixels = min(reach / width, frame.resolution.y * CONTACT_SCREEN_SHARE);
    if (pixels < 1.0) return 1.0;
    int2 size = int2(frame.resolution);
    // Where along each side the taps fall, by the point as its turn: the 4x4
    // points about a pixel take every turn and every offset once.
    float offset = frac(turn * 5.0 + 0.5 / float(CONTACT_STEPS));
    float2 angles = float2(turn, turn + 0.5) * 3.14159265;
    float2 x = cos(angles), y = sin(angles);
    float hidden = 0.0;
    [loop]
    for (uint i = 0u; i < 4u; i++) {
        float2 axis = i < 2u ? float2(x.x, y.x) : float2(x.y, y.y);
        float2 along = (i & 1u) != 0u ? -axis : axis;
        float side = 0.0;
        float3 towards = float3(0.0);
        [loop]
        for (uint k = 0u; k < CONTACT_STEPS; k++) {
            // Denser near the point, where contact shows.
            float f = (float(k) + offset) / float(CONTACT_STEPS);
            int2 at = int2(floor(float2(p) + 0.5 + along * max(pixels * f * f, float(k) + 1.0)));
            if (any(at < 0) || any(at >= size)) break;
            float d = opaque_depth_at(g_depth, at);
            if (depth_empty(d) || !depth_same_side(d, depth)) continue;
            // A tap farther away on the camera axis cannot be in the search sphere.
            if (!depth_nested(depth) && abs(d - depth) >= reach) continue;
            float3 to = vis_geometry_offset(p, depth, position, at, d, at);
            float height = dot(n, to);
            if (height <= 0.0) continue;
            float apart = length(to);
            if (apart <= bias || apart >= reach) continue;
            float rise = saturate((height / apart - CONTACT_RISE_BIAS) / (1.0 - CONTACT_RISE_BIAS));
            float hides = rise * rise * lerp(1.0 - apart / reach, 1.0, beyond);
            if (!MIRAI_GATHER_UNLAYERED && params.transmission != 0u) {
                // Transmission can only lower the tap. A smaller one needs no material read.
                if (hides <= side) continue;
                uint row = vis_geometry_material(at);
                if (row != INVALID && direct_thin(materials[row].shared.layers)) hides *= CONTACT_THIN_SHARE;
            }
            if (hides > side) {
                side = hides;
                towards = to - n * height;
            }
        }
        hidden += side;
        away -= towards * (side * rsqrt(max(dot(towards, towards), 1e-12)));
    }
    hidden *= 0.25;
    away *= 0.5;
    return lerp(saturate(1.0 - hidden * 1.5), 1.0 - hidden, beyond);
}

// The contact occlusion of point q, at pixel p of linear depth `depth`, where
// `pixel` is and with that normal, and the bent normal of its horizon.
float contact_point(int2 q, int2 p, float depth, Pixel pixel, float3 normal, out float3 bent) {
    // The 4x4 pattern a point turns by, in sixteenths of a turn: by the point, not by
    // where it is, which the jitter of the view moves a little in every frame.
    const uint turns[16] = {0u, 8u, 2u, 10u, 12u, 4u, 14u, 6u, 3u, 11u, 1u, 9u, 15u, 7u, 13u, 5u};
    float turn = float(turns[(uint(q.x) & 3u) + 4u * (uint(q.y) & 3u)]) / 16.0;
    float bias = view_bias(pixel.distance);
    float beyond = probe_volume_beyond(pixel.position);
    float contact = 1.0;
    float3 away = float3(0.0);
    if (beyond > 0.0 || bias < CONTACT_RADIUS) {
        contact = contact_horizon(p, turn, pixel.position, normal, depth, bias, beyond, away);
        // Its rays leave from where the point rests: what they meet rests there.
        if (!MIRAI_CONTACT_SCREEN) contact = min(contact, contact_occlusion(turn, pixel.position - pixel_rest(p, depth), normal, bias, beyond));
    }
    bent = normalize(normal + away);
    return contact;
}

// The cell of the tile of border point k: the 2 rows above, the row below,
// then the 2 columns before and the column after between them.
int2 contact_border_cell(uint k) {
    uint n = uint(CONTACT_TILE), inner = uint(CONTACT_GROUP);
    if (k < 2u * n) return int2(int(k % n), int(k / n));
    k -= 2u * n;
    if (k < n) return int2(int(k), CONTACT_TILE - 1);
    k -= n;
    if (k < 2u * inner) return int2(int(k & 1u), 2 + int(k >> 1u));
    return int2(CONTACT_TILE - 1, 2 + int(k - 2u * inner));
}

// How much a point of the tile weighs in the mean of one at `position` with
// normal `n`. Falloff is the reciprocal width of the kernel in metres.
// Points across an opening or off that surface have zero weight.
float contact_weight(uint cell, float3 position, float3 n, float depth, float falloff) {
    float4 point = tile_points[cell];
    if (point.w == 0.0 || !depth_same_side(point.w, depth)) return 0.0;
    float facing = dot(tile_normals[cell].xyz, n);
    if (facing < 0.5) return 0.0;
    float facing2 = facing * facing;
    facing2 *= facing2;
    return exp(-abs(dot(point.xyz - position, n)) * falloff) * facing2 * facing2;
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
    position = view = float3(0.0);
    id = 0u;
    depth = 0.0;
    n = bent = float3(0.0);
    int2 corner = int2(group.xy) * CONTACT_GROUP - 2;
    [loop]
    for (uint job = 0u; job < 2u; job++) {
        bool mine = job == 1u;
        if (!mine && index >= uint(CONTACT_BORDER)) continue;
        int2 cell = mine ? int2(local.xy) + 2 : contact_border_cell(index);
        int2 at = corner + cell;
        int2 p = at * scale;
        bool inside = all(at >= 0) && all(at < points);
        float d = inside ? opaque_depth_at(g_depth, p) : 0.0;
        float4 point = float4(0.0);
        float3 normal = float3(0.0), leaned = float3(0.0);
        if (!depth_empty(d)) {
            Pixel hit = pixel_at(p, (float2(p) + 0.5) * frame.inv_resolution, d);
            // The halo needs only the plane. Look up the material after filtering.
            uint owner = vis_geometry_id(p);
            normal = vis_geometry_plane(p, d, hit, owner);
            if (mine) {
                view = -hit.view;
                id = owner;
                depth = d;
            }
            float contact = contact_point(at, p, d, hit, normal, leaned);
            point = float4(hit.position, (d < 0.0 ? -1.0 : 1.0) * (1.0 + contact));
        }
        uint i = uint(cell.x + cell.y * CONTACT_TILE);
        tile_points[i] = point;
        tile_normals[i] = float4(normal, leaned.z);
        tile_bent_xy[i] = leaned.xy;
    }
    GroupMemoryBarrierWithGroupSync();
    if (depth_empty(depth)) return 1.0;
    uint own = uint(int(local.x) + 2 + (int(local.y) + 2) * CONTACT_TILE);
    position = tile_points[own].xyz;
    n = tile_normals[own].xyz;
    // The 4x4 footprint contains only three Chebyshev distances: 0, 1 and 2.
    float width = frame.footprint.x + frame.footprint.y * depth_distance(depth);
    float3 falloff = 1.0 / (width * float3(1.0, float(scale + 1), float(scale * 2 + 1)));
    float contact = 0.0, weights = 0.0;
    [loop]
    for (int y = 0; y < 4; y++) {
        [loop]
        for (int x = 0; x < 4; x++) {
            uint cell = uint(int(local.x) + x + (int(local.y) + y) * CONTACT_TILE);
            int radius = max(abs(x - 2), abs(y - 2));
            float k = radius == 0 ? falloff.x : radius == 1 ? falloff.y : falloff.z;
            float w = contact_weight(cell, position, n, depth, k);
            contact += (abs(tile_points[cell].w) - 1.0) * w;
            if (w > 0.0) bent += float3(tile_bent_xy[cell], tile_normals[cell].w) * w;
            weights += w;
        }
    }
    bent = normalize(bent);
    return contact / weights;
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
    if (row != INVALID) roughness = materials[row].shared.roughness;
    Shading s = shading_surface(position, n, view, float3(0.0), 0.0, roughness);
    if (layered) {
        Material_Layers layers = material_layers_none();
        if (row != INVALID) {
            uint bits = materials[row].shared.layers;
            layers.bits = bits & (MATERIAL_LAYER_DIFFUSE_TRANSMISSION | MATERIAL_LAYER_COAT);
            if ((bits & MATERIAL_LAYER_ANISOTROPY) != 0u) {
                Material_Anisotropy grooves = materials[row].blocks.anisotropy;
                float3 axis = contact_anisotropy_axis(p, id, n, grooves.rotation);
                if (dot(axis, axis) > 1e-8) {
                    layers.bits |= MATERIAL_LAYER_ANISOTROPY;
                    layers.tangent = normalize(axis);
                    layers.anisotropy = grooves.amount;
                }
            }
            if ((bits & MATERIAL_LAYER_COAT) != 0u) {
                layers.coat = 1.0;
                layers.coat_normal = n;
                layers.coat_roughness = materials[row].blocks.coat.roughness;
            }
        } else if (params.transmission != 0u) {
            layers.bits = MATERIAL_LAYER_DIFFUSE_TRANSMISSION;
        }
        layers.diffuse_transmission = 1.0;
        shading_layers(s, layers, 0.0);
    }
    uint wants = INDIRECT_DIFFUSE | INDIRECT_SPECULAR | (s.coat > 0.0 ? INDIRECT_COAT : 0u);
    Indirect light = indirect_lobes(position - pixel_rest(p, depth), n, view, s, wants, 1.0);
    // The light around each lobe keeps the share of its cone within the cone
    // the contact occlusion leaves open about the bent normal: the probes see
    // past what stands this near, and a lobe reads them at least as wide as
    // their narrow lobes (PROBE_GLOSS_ROUGHNESS).
    if (!MIRAI_GATHER_ONLY) light.radiance *= specular_cone_occlusion(n, bent, contact, dominant_direction(s),
                                             max(s.roughness, PROBE_GLOSS_ROUGHNESS));
    float specular = light_pack(light.radiance);
    out_light[q] = float2(light_pack(light.irradiance * contact), specular);
    // A coated pixel next to a point without coat takes its specular light,
    // which is around the same mirror direction, rather than none.
    if (layered) {
        if (s.coat > 0.0) {
            if (!MIRAI_GATHER_ONLY) light.coat_radiance *= specular_cone_occlusion(n, bent, contact,
                coat_dominant_direction(s), max(s.coat_roughness, PROBE_GLOSS_ROUGHNESS));
            specular = light_pack(light.coat_radiance);
        }
        out_back[q] = float2(light_pack(light.back_irradiance), specular);
    }
}
