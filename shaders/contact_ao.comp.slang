#include "native.slang"
//! variant hw MIRAI_HW_RT=1
//! constant screen MIRAI_CONTACT_SCREEN
//! constant unlayered MIRAI_CONTACT_UNLAYERED
//! constant coarse MIRAI_CONTACT_COARSE
// What stands near each lighting point: its horizon in the depth of the view
// and, with rays, what they meet. contact.comp takes the mean around each
// point and gathers the probes, which needs no halo in the groups of either;
// a view without contact occlusion runs that pass alone.
#include "lighting.slang"
#include <extension_hooks.slang>
#define MIRAI_GROUP_X 8
#define MIRAI_GROUP_Y 8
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

// As contact.comp takes them. scale: the pixels across a point, 1 or 2.
struct Params_Block { uint scale; uint layers; uint transmission; uint geometry; };
[[vk::binding(SLOT_PARAMS, 0)]] ConstantBuffer<Params_Block> params : register(MIRAI_REGISTER(b, SLOT_PARAMS), space0);
#include "pixel.slang"
#include "direct_samples.slang"
[[vk::binding(SLOT_PASS1, 0)]] Texture2D<float4> g_depth : register(MIRAI_REGISTER(t, SLOT_PASS1), space0);
#define VIS_ID_SLOT SLOT_PASS0
#define VIS_CLUSTERS_SLOT SLOT_PASS2
#define VIS_IDS_VALID (params.geometry != 0u)
#include "vis_geometry.slang"
#include "gbuffer.slang"
// x: the normal of the point, y: its bent normal, both as gbuffer_normal_pack
// leaves them, with the share the occlusion hides in their high bytes, the low
// 8 of its 16 bits in x: a point nothing hides holds exactly 0. Zero where
// nothing was drawn.
[[vk::binding(SLOT_PASS3, 0)]] [[vk::image_format("rg32ui")]] RWTexture2D<uint2> out_raw : register(MIRAI_REGISTER(u, SLOT_PASS3), space0);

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
    bool transmission = !MIRAI_CONTACT_UNLAYERED && params.transmission != 0u;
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
                uint row = vis_geometry_material(at, d);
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

[shader("compute")]
[numthreads(MIRAI_GROUP_X, MIRAI_GROUP_Y, MIRAI_GROUP_Z)]
void main(uint3 thread : SV_DispatchThreadID) {
    int scale = int(params.scale);
    int2 q = int2(thread.xy);
    if (any(q >= direct_points(scale))) return;
    int2 p = q * scale;
    float depth = opaque_depth_at(g_depth, p);
    uint2 raw = uint2(0u);
    if (!depth_empty(depth)) {
        Pixel hit = pixel_at(p, (float2(p) + 0.5) * frame.inv_resolution, depth);
        uint id = vis_geometry_id(p, depth);
        float3 n = vis_geometry_plane(p, depth, hit, id);
        float3 bent;
        float contact = contact_point(q, p, depth, hit, n, id, bent);
        uint hidden = uint(round(saturate(1.0 - contact) * 65535.0));
        raw = uint2(gbuffer_normal_pack(n, hidden), gbuffer_normal_pack(bent, hidden >> 8u));
    }
    out_raw[q] = raw;
}
