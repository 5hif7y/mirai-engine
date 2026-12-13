// The maps of the shadows of a view (render/shadow_atlas.odin), all in one
// atlas of depth: the sun has one for each of its levels, squares around the
// eye each twice as wide as the one before, and a local light that lights
// much of the view one for each face of the cube around it, or one along its
// cone. The direct light reads them first (direct_maps.comp): where the taps
// around a point agree it is lit or hidden; where they disagree, at a
// penumbra, it takes the hard shadow of the map, which direct_spread.comp
// averages over the width of the penumbra. The lights without maps trace rays.
#ifndef MIRAI_SHADOW_MAPS_SLANG
#define MIRAI_SHADOW_MAPS_SLANG
#include "scene.slang"

struct Shadow_Map {
    float3 origin;
    float near;
    float3 right;
    float far;
    float3 up;
    uint kind;     // SHADOW_MAP_ORTHOGRAPHIC, or 0 for a perspective from origin
    float3 forward;
    float skip;    // nearer than this along it lies the body of the light, metres
    float4 span;   // perspective: x / z and y / z, low then high; orthographic: x and y, metres
    uint4 rect;    // its first column and row of the atlas; its side, texels (0: none); its light (INVALID: the sun)
};

// A map from its SHADOW_MAP_ROWS rows.
Shadow_Map shadow_map_from(uint4 a, uint4 b, uint4 c, uint4 d, uint4 e, uint4 f) {
    Shadow_Map m;
    m.origin = asfloat(a.xyz);
    m.near = asfloat(a.w);
    m.right = asfloat(b.xyz);
    m.far = asfloat(b.w);
    m.up = asfloat(c.xyz);
    m.kind = c.w;
    m.forward = asfloat(d.xyz);
    m.skip = asfloat(d.w);
    m.span = asfloat(e);
    m.rect = f;
    return m;
}

Shadow_Map shadow_map_at(StructuredBuffer<uint4> data, uint rows, uint map) {
    uint at = rows + map * SHADOW_MAP_ROWS;
    return shadow_map_from(data[at], data[at + 1u], data[at + 2u], data[at + 3u], data[at + 4u], data[at + 5u]);
}

uint shadow_light_word(StructuredBuffer<uint4> data, uint light) {
    return data[light >> 2u][light & 3u];
}

bool shadow_map_orthographic(Shadow_Map m) { return m.kind == SHADOW_MAP_ORTHOGRAPHIC; }
bool shadow_map_sun(Shadow_Map m) { return m.rect.w == INVALID; }

// A point of the world on the axes of a map: x right, y up, z along it.
float3 shadow_map_local(Shadow_Map m, float3 world) {
    float3 v = world - m.origin;
    return float3(dot(v, m.right), dot(v, m.up), dot(v, m.forward));
}

// Where a point on the axes of a map falls on its span, from -1 to 1.
float2 shadow_map_unit(Shadow_Map m, float3 local) {
    float2 at = shadow_map_orthographic(m) ? local.xy : local.xy / max(local.z, 1e-6);
    return (2.0 * at - (m.span.xy + m.span.zw)) / (m.span.zw - m.span.xy);
}

// The clip coordinates of a point on the axes of a map: reversed depth, 1 at
// near and 0 at far. One nearer the sun than a level of it holds lies at its
// nearest depth, flat, where it hides the points of the level as well.
float4 shadow_map_clip(Shadow_Map m, float3 local) {
    if (shadow_map_orthographic(m)) {
        float2 xy = (2.0 * local.xy - (m.span.xy + m.span.zw)) / (m.span.zw - m.span.xy);
        return float4(xy, min((m.far - local.z) / (m.far - m.near), 1.0), 1.0);
    }
    float x = (2.0 * local.x - (m.span.x + m.span.z) * local.z) / (m.span.z - m.span.x);
    float y = (2.0 * local.y - (m.span.y + m.span.w) * local.z) / (m.span.w - m.span.y);
    return float4(x, y, (m.far - local.z) * m.near / (m.far - m.near), local.z);
}

// How far along a map the depth it holds is.
float shadow_map_distance(Shadow_Map m, float depth) {
    if (shadow_map_orthographic(m)) return m.far - depth * (m.far - m.near);
    return m.near * m.far / (depth * (m.far - m.near) + m.near);
}

// How wide a texel of a map is `z` along it, metres.
float shadow_map_texel(Shadow_Map m, float z) {
    float across = (m.span.z - m.span.x) / float(max(m.rect.z, 1u));
    return shadow_map_orthographic(m) ? across : across * z;
}

// Whether a box of the world reaches into the volume of a map.
bool shadow_box_side(float3 low, float3 high, float3 n) {
    return dot(n, select(n >= 0.0, high, low)) >= 0.0;
}
bool shadow_map_reaches(Shadow_Map m, float3 low, float3 high) {
    // The box on the axes of the map, about its center.
    float3 center = 0.5 * (low + high) - m.origin;
    float3 half = 0.5 * (high - low);
    float3 c = float3(dot(center, m.right), dot(center, m.up), dot(center, m.forward));
    float3 e = float3(dot(half, abs(m.right)), dot(half, abs(m.up)), dot(half, abs(m.forward)));
    float3 lo = c - e, hi = c + e;
    if (lo.z > m.far) return false;
    // What lies nearer the sun than a level of it hides its points too.
    if (shadow_map_orthographic(m)) return hi.x >= m.span.x && lo.x <= m.span.z && hi.y >= m.span.y && lo.y <= m.span.w;
    if (hi.z < m.near) return false;
    // The four sides of the pyramid, on the axes of the map.
    return shadow_box_side(lo, hi, float3(1.0, 0.0, -m.span.x)) && shadow_box_side(lo, hi, float3(-1.0, 0.0, m.span.z))
        && shadow_box_side(lo, hi, float3(0.0, 1.0, -m.span.y)) && shadow_box_side(lo, hi, float3(0.0, -1.0, m.span.w));
}

// The shadow of a map is filtered over a disc around each point, the same
// for the sun and for a local light, with no search for what hides it: its
// radius is one of the world, metres, the radius of a local light or what the
// angle of the sun spans SHADOW_SUN_SOFT metres from a caster, so that the
// border of a shadow is as wide near the eye as far from it, taken in texels
// of the map between SHADOW_SOFT_MIN, below which a shadow shows its texels,
// and SHADOW_SOFT_MAX, past which the taps of a point and of those beside it
// (direct_spread.comp) leave holes. Each bound is of the texel of the map, and of a level of the sun grows with where the point lies
// in it (Sun_Pick.grow), so that the levels meet without a line.
#define SHADOW_TAPS 12u
#define SHADOW_SUN_SOFT 4.0
#define SHADOW_SOFT_MIN 1.5
#define SHADOW_SOFT_MAX 16.0
// A point stretched wider than that disc (ground seen at a grazing angle):
// its taps cover its ellipse, as far along its long axis as it reaches,
// texels, over the point and the jitter of the view around it
// (SHADOW_WIDE_COVER points).
#define SHADOW_WIDE_MAX 32.0
#define SHADOW_WIDE_COVER 1.5
// The part of the depths of a level of the sun its bias is at least: a few of
// the steps a depth of 32 bits has across them.
#define SHADOW_DEPTH_STEPS 4.8e-7
// How far off its surface a point is read, texels, so that it does not hide itself.
#define SHADOW_NORMAL_OFFSET 1.5
// The least cosine between a surface and the view the stretch of a point takes.
#define SHADOW_FACING_MIN 0.002
// The least cosine between a surface and the light the slope of its plane takes.
#define SHADOW_SLOPE_FACING 0.05
// The part of the half width of a level of the sun, from its border, its
// points leave to the taps around them and to the texel it is placed on; and
// the part of what it holds over which a point blends its level with the
// next, so that no line shows where they meet.
#define SHADOW_LEVEL_EDGE 0.03
#define SHADOW_LEVEL_BAND 0.2

// Where map m reads a point at `position` that the vertex hook moved by
// `swayed` from where it rests (pixel_rest of gbuffer.slang; 0 for one at
// rest): a level of the sun, drawn again every frame, where it is; the tile
// of a light, which is kept, where it rests, as the tile draws what sways.
float3 shadow_place(Shadow_Map m, float3 position, float3 swayed) {
    return shadow_map_sun(m) ? position : position - swayed;
}

// Where a point at position with normal n reads map m of a light, towards
// the light along `toward` (shadow_map_seen): its texel,
// the depth along the map of its surface and how that goes over the texels
// around it by its plane. grow: how many of its texels each texel-based
// constant takes (Sun_Pick.grow; 1 for the tile of a light). False where the
// point turns from the light, or lies past the square of a level of the sun:
// no tap reads it.
struct Shadow_Taps {
    float2 texel;
    float2 radii;  // of the ellipse its taps cover, texels, its first along axis (shadow_map_taps)
    float2 axis;
    float d, step, bias, skip, c, grow;
    float soft;    // the radius of the disc of its filter, metres
    float2 slope;
};
bool shadow_map_point(Shadow_Map m, float3 toward, float3 position, float3 n, float grow, out Shadow_Taps t, float3 swayed = float3(0.0)) {
    t = (Shadow_Taps)0;
    bool sun = shadow_map_sun(m);
    t.grow = grow;
    t.c = dot(n, toward);
    if (!(t.c > 0.0) && any(n != 0.0)) return false;
    position = shadow_place(m, position, swayed);
    t.step = shadow_map_texel(m, shadow_map_local(m, position).z);
    // Off the surface along its normal, by its texel, so that it does not
    // hide itself however wide its filter.
    float3 local = shadow_map_local(m, position + n * (SHADOW_NORMAL_OFFSET * grow * t.step));
    t.d = local.z;
    float2 unit = shadow_map_unit(m, local);
    // Where the offset leaves the face of the cube of a light, at its border.
    if (any(abs(unit) >= 1.0)) {
        if (sun) return false;
        unit = clamp(unit, -0.9999, 0.9999);
    }
    t.texel = float2(unit.x * 0.5 + 0.5, 0.5 - unit.y * 0.5) * float(m.rect.z);
    // The plane of the surface on the axes of the map, along the ray of the
    // light through the point: how far its depth goes with a texel, in texels.
    float3 normal = float3(dot(n, m.right), dot(n, m.up), dot(n, m.forward));
    float3 ray = shadow_map_orthographic(m) ? float3(0.0, 0.0, 1.0) : float3(local.xy / max(local.z, 1e-6), 1.0);
    t.slope = float2(normal.x, -normal.y) / max(-dot(normal, ray), SHADOW_SLOPE_FACING * length(ray));
    // The depth of a map holds what it draws at the detail of its texel: of
    // one along parallel rays, a couple of them at any depth; of one from a
    // point, the farther the more.
    // Never less than what the depths of the map tell apart.
    t.bias = shadow_map_orthographic(m) ? max(2.0 * grow * t.step, (m.far - m.near) * SHADOW_DEPTH_STEPS) : 0.001 * t.d + t.step;
    // What lies nearer the light than this is its body, not what it shines past.
    t.skip = m.skip;
    return true;
}
// And the ellipse its taps cover. radius: of the light, metres, or the angle
// of the sun; across: the width of the point across the view, metres.
bool shadow_map_taps(Shadow_Map m, float3 toward, float3 position, float3 n, float radius, float across, float grow, out Shadow_Taps t, float3 swayed = float3(0.0)) {
    if (!shadow_map_point(m, toward, position, n, grow, t, swayed)) return false;
    float disc = clamp((shadow_map_sun(m) ? radius * SHADOW_SUN_SOFT : radius) / t.step, SHADOW_SOFT_MIN * grow, SHADOW_SOFT_MAX * grow);
    t.soft = disc * t.step;
    // The ellipse of the point in texels: its long axis along the way the view goes over the surface.
    float3 eye = normalize(frame.camera_position.xyz - position);
    float facing = abs(dot(n, eye));
    float3 along = eye - n * dot(eye, n);
    t.axis = float2(dot(along, m.right), -dot(along, m.up));
    t.axis = dot(t.axis, t.axis) > 1e-8 ? normalize(t.axis) : float2(1.0, 0.0);
    float covered = min(SHADOW_WIDE_COVER * 0.5 * across / max(facing, SHADOW_FACING_MIN) / t.step, SHADOW_WIDE_MAX);
    t.radii = float2(max(disc, covered), max(disc, min(0.5 * across / t.step, SHADOW_SOFT_MAX * grow)));
    return true;
}

// The depth along the map of the surface of a point at an offset from its
// texel, texels, by its plane.
float shadow_surface(Shadow_Taps t, float2 off) { return t.d + dot(off, t.slope) * t.step; }

// Whether a blocker `b` along a map hides the surface of a point read at an
// offset from its texel: the depth the map holds of the surface at the middle
// of a texel is the plane there, nearer than where the offset falls by as
// much as the plane rises to it, which the bias takes twice.
bool shadow_blocks(Shadow_Taps t, float b, float2 off) {
    float2 middle = floor(t.texel + off) + 0.5 - t.texel;
    float rise = 2.0 * max(dot(off - middle, t.slope), 0.0) * t.step;
    return b > t.skip && b < shadow_surface(t, off) - rise - t.bias;
}

// Level k of the sun (Frame.sun_maps.x of them, the finest first).
Shadow_Map sun_level(uint k) {
    uint row = k * SHADOW_MAP_ROWS;
    return shadow_map_from(frame.sun_map_rows[row], frame.sun_map_rows[row + 1u], frame.sun_map_rows[row + 2u],
                           frame.sun_map_rows[row + 3u], frame.sun_map_rows[row + 4u], frame.sun_map_rows[row + 5u]);
}
uint sun_levels() { return min(frame.sun_maps.x, uint(SHADOW_SUN_MAPS)); }

// How far from the eye a point lies across the light of the sun, metres: the
// half width of the least square around the eye, on the axes of the levels,
// that holds it.
float sun_across(float3 position) {
    Shadow_Map first = sun_level(0u);
    float3 v = position - frame.camera_position.xyz;
    return max(abs(dot(v, first.right)), abs(dot(v, first.up)));
}

// The level of the sun a point takes: the finest whose square around the eye
// holds it, by how far from the eye it lies across the light alone
// (sun_across), so that neither a view that turns nor the texel a level is
// placed on changes it, and what lies wholly within the square of a level
// shades no point of a coarser one (sun_level_inner).
// Over the outer SHADOW_LEVEL_BAND of what the level holds the point blends
// into the next, by blend, and past the last into the light of the sun with
// nothing in its way; grow: how the texel-based constants of its level grow
// over it, from 1 where the level before ends to 2 where it ends itself, so
// that they meet those of the next there. False past the last level, or in a
// view that drew none.
struct Sun_Pick {
    uint level;
    float blend, grow;
};
bool sun_pick(float3 position, out Sun_Pick pick) {
    pick = (Sun_Pick)0;
    pick.grow = 1.0;
    uint count = sun_levels();
    if (count == 0u) return false;
    Shadow_Map first = sun_level(0u);
    float d = sun_across(position);
    float held = 0.5 * (first.span.z - first.span.x) * (1.0 - SHADOW_LEVEL_EDGE);
    uint k = uint(clamp(ceil(log2(max(d / held, 1e-9))), 0.0, float(count - 1u)));
    float within = d / (held * float(1u << k));
    if (within >= 1.0) return false;
    pick.level = k;
    pick.grow = max(2.0 * within, 1.0);
    pick.blend = saturate((within - (1.0 - SHADOW_LEVEL_BAND)) / SHADOW_LEVEL_BAND);
    return true;
}

// Whether the sun shadow maps cover a point: the sun levels cull casters
// against the primary camera's frustum (shadow_unseen_by_view), so a nested
// view (portal or mirror) cannot rely on them and traces the sun in
// direct_samples.comp instead, leaving primary pixels on the maps at zero cost.
bool sun_map_covers(bool nested) {
    return !nested && sun_levels() != 0u;
}

// The half width of the square around the eye, across the light, within
// which no point takes level m of the sun or reads a texel of it: the points
// there take the finer levels, up to where they blend into this one
// (sun_pick), less how far the taps of a point of this one reach
// (SHADOW_WIDE_MAX). 0 for the finest level.
float sun_level_inner(Shadow_Map m) {
    Shadow_Map first = sun_level(0u);
    float radius = 0.5 * (m.span.z - m.span.x), finest = 0.5 * (first.span.z - first.span.x);
    if (radius < 1.5 * finest) return 0.0;
    return 0.5 * radius * (1.0 - SHADOW_LEVEL_EDGE) * (1.0 - SHADOW_LEVEL_BAND) - SHADOW_WIDE_MAX * shadow_map_texel(m, 0.0);
}

// The face of the cube around a light a direction from it falls on.
uint shadow_face_of(float3 v) {
    float3 a = abs(v);
    if (a.x >= a.y && a.x >= a.z) return v.x >= 0.0 ? 0u : 1u;
    if (a.y >= a.z) return v.y >= 0.0 ? 2u : 3u;
    return v.z >= 0.0 ? 4u : 5u;
}

#ifdef SHADOW_DATA_SLOT
// The buffer of the maps of the view (render.pass_shadow_data): the words of
// the lights, then the rows of each map from Frame.sun_maps.y.
[[vk::binding(SHADOW_DATA_SLOT, 0)]] StructuredBuffer<uint4> view_shadow_data : register(MIRAI_REGISTER(t, SHADOW_DATA_SLOT), space0);

// The map of local light `light` a point falls in; false where it has none
// on that side, or the point lies off the face or past its depths: rays tell
// there. A spot with one map along its cone (SHADOW_SPOT_FACE) has it for
// every point in its cone.
bool light_map_of(uint light, float3 position, out Shadow_Map m, float3 swayed = float3(0.0)) {
    m = (Shadow_Map)0;
    if (frame.sun_maps.z == 0u) return false;
    uint word = shadow_light_word(view_shadow_data, light);
    if (word == 0u) return false;
    uint faces = word >> SHADOW_LIGHT_FACES;
    float3 rest = position - swayed;
    uint face = (faces & (1u << SHADOW_SPOT_FACE)) != 0u ? 0u : shadow_face_of(rest - lights[light].position_range.xyz);
    if ((faces & ((1u << face) | (1u << SHADOW_SPOT_FACE))) == 0u) return false;
    m = shadow_map_at(view_shadow_data, frame.sun_maps.y, (word & 0xFFFFu) - 1u + face);
    float3 local = shadow_map_local(m, rest);
    return local.z > m.near && local.z < m.far && all(abs(shadow_map_unit(m, local)) < 1.0);
}
#endif

#ifdef SUN_SHADOW_SLOT
// The atlas of the maps of the view (render.Surface_Source.Shadow_Atlas), for
// a pass that takes the shadows of the lights from it and not from rays.
[[vk::binding(SUN_SHADOW_SLOT, 0)]] Texture2D<float4> view_shadow_atlas : register(MIRAI_REGISTER(t, SUN_SHADOW_SLOT), space0);

#ifdef SHADOW_DATA_SLOT
// How far along face m of the cube of a light the blocker a texel past its
// square holds lies, read from the face its direction falls on; false where
// that face has no map.
bool shadow_beside(Shadow_Map m, int2 texel, out float b) {
    b = 0.0;
    uint word = shadow_light_word(view_shadow_data, m.rect.w);
    uint faces = word >> SHADOW_LIGHT_FACES;
    if (word == 0u || (faces & (1u << SHADOW_SPOT_FACE)) != 0u) return false;
    float2 unit = (float2(texel) + 0.5) / float(m.rect.z) * float2(2.0, -2.0) + float2(-1.0, 1.0);
    float2 ratio = 0.5 * ((m.span.xy + m.span.zw) + unit * (m.span.zw - m.span.xy));
    float3 direction = m.right * ratio.x + m.up * ratio.y + m.forward;
    uint face = shadow_face_of(direction);
    if ((faces & (1u << face)) == 0u) return false;
    Shadow_Map n = shadow_map_at(view_shadow_data, frame.sun_maps.y, (word & 0xFFFFu) - 1u + face);
    if (all(n.rect.xy == m.rect.xy)) return false;
    float3 local = float3(dot(direction, n.right), dot(direction, n.up), dot(direction, n.forward));
    float2 there = shadow_map_unit(n, local);
    int2 at = clamp(int2(floor(float2(there.x * 0.5 + 0.5, 0.5 - there.y * 0.5) * float(n.rect.z))), 0, int(n.rect.z) - 1);
    // Along the direction, from the depth along the face that holds it to the depth along m.
    b = shadow_map_distance(n, view_shadow_atlas.Load(int3(int2(n.rect.xy) + at, 0)).r) / local.z;
    return true;
}
#endif

// How far along map m the blocker a texel of it holds lies; false past its
// square, where the texel tells nothing.
bool shadow_blocker(Shadow_Map m, int2 texel, out float b) {
    b = 0.0;
    if (any(texel < 0) || any(texel >= int(m.rect.z))) {
#ifdef SHADOW_DATA_SLOT
        // Past a face of the cube of a light, the face next to it holds the texel.
        if (!shadow_map_sun(m)) return shadow_beside(m, texel, b);
#endif
        return false;
    }
    b = shadow_map_distance(m, view_shadow_atlas.Load(int3(int2(m.rect.xy) + texel, 0)).r);
    return true;
}

// Tap i of count over an ellipse of radii texels around a point, its first
// radius along axis: a spiral of even density, turned by spin.
float2 shadow_tap(uint i, uint count, float spin, float2 radii, float2 axis) {
    float a = float(i) * 2.39996323 + spin;
    float2 disc = float2(cos(a), sin(a)) * sqrt((float(i) + 0.5) / float(count)) * radii;
    return axis * disc.x + float2(-axis.y, axis.x) * disc.y;
}

// How the taps of a point are turned: a fixed pattern of the screen whose
// neighbours differ most, so that the spread over a penumbra evens them out.
float shadow_spin(int2 p) {
    return 2.0 * PI * frac(52.9829189 * frac(0.06711056 * float(p.x) + 0.00583715 * float(p.y)));
}

// What map m of a light says of a point: the share of the taps of its disc
// (shadow_map_taps) that see past what the map holds, the same for the sun
// and for a local light. A point stretched on its surface (ground seen at a
// grazing angle far away) takes them over its ellipse, which the jitter of
// the view does not move as it moves a hard border. spread: where the taps
// disagree, at the border of a shadow, the width in metres direct_spread.comp
// evens them out over, that of the disc across.
float shadow_map_seen(Shadow_Map m, Shadow_Taps t, float spin, out float spread) {
    spread = 0.0;
    uint taps = 0u, lit = 0u;
    for (uint i = 0u; i < SHADOW_TAPS; i++) {
        float2 off = shadow_tap(i, SHADOW_TAPS, spin, t.radii, t.axis);
        // A tap past the square tells nothing.
        float b;
        if (!shadow_blocker(m, int2(floor(t.texel + off)), b)) continue;
        taps++;
        if (!shadow_blocks(t, b, off)) lit++;
    }
    if (taps == 0u || lit == taps) return 1.0;
    spread = 2.0 * t.soft;
    return float(lit) / float(taps);
}
// Both individually listed lights and alias-table draws use the same penumbra.
float shadow_local_seen(Shadow_Map m, float3 toward, float3 position, float3 normal,
                        float radius, float across, float3 swayed, float spin, out float spread) {
    Shadow_Taps t;
    spread = 0.0;
    if (!shadow_map_taps(m, toward, position, normal, radius, across, 1.0, t, swayed)) return 1.0;
    return shadow_map_seen(m, t, spin, spread);
}

// Whether the center of the light sees a point past what the 2x2 texels
// around its texel hold (shadow_map_point), blended between them.
float shadow_hard_seen(Shadow_Map m, Shadow_Taps t) {
    float2 corner = t.texel - 0.5;
    float2 first = floor(corner), f = corner - first;
    float seen = 0.0, total = 0.0;
    for (uint i = 0u; i < 4u; i++) {
        float2 at = first + float2(i & 1u, i >> 1u);
        float b;
        if (!shadow_blocker(m, int2(at), b)) continue;
        float weight = ((i & 1u) != 0u ? f.x : 1.0 - f.x) * ((i >> 1u) != 0u ? f.y : 1.0 - f.y);
        // Read at the middle of the texel, where the map holds the surface.
        seen += shadow_blocks(t, b, at + 0.5 - t.texel) ? 0.0 : weight;
        total += weight;
    }
    return total > 0.0 ? seen / total : 1.0;
}

// Whether the center of the light sees a point past what the texel it falls
// in holds (shadow_map_point).
float shadow_texel_seen(Shadow_Map m, Shadow_Taps t) {
    float b;
    return shadow_blocker(m, int2(floor(t.texel)), b) && shadow_blocks(t, b, float2(0.0)) ? 0.0 : 1.0;
}

// How much of the sun reaches a point past what level k holds, the
// texel-based constants grown by grow.
float sun_level_seen(uint k, float grow, float3 position, float3 n, bool blended) {
    Shadow_Map m = sun_level(k);
    Shadow_Taps t;
    if (!shadow_map_point(m, frame.sun_direction.xyz, position, n, grow, t)) return 1.0;
    return blended ? shadow_hard_seen(m, t) : shadow_texel_seen(m, t);
}

// How much of the sun reaches a point past what the maps of the view hold;
// -1 in a view that drew no level of the sun: a ray tells. Past the last
// level the sun reaches it whole, which its outer band blends into. n: the
// normal of its surface, zero for a point of a medium. blended: between the
// texels around the point; else by the texel it falls in alone.
float sun_shadow_seen(float3 position, float3 n, bool blended = true) {
    if (sun_levels() == 0u) return -1.0;
    Sun_Pick pick;
    if (!sun_pick(position, pick)) return 1.0;
    float seen = sun_level_seen(pick.level, pick.grow, position, n, blended);
    if (pick.blend > 0.0) seen = lerp(seen, pick.level + 1u < sun_levels() ? sun_level_seen(pick.level + 1u, 1.0, position, n, blended) : 1.0, pick.blend);
    return seen;
}

#ifdef SHADOW_DATA_SLOT
// How much of local light `light` reaches a point past what its map holds, as
// sun_shadow_seen; -1 where no map of it holds the point.
float light_shadow_seen(uint light, float3 position, float3 n, float3 swayed = float3(0.0), bool blended = true) {
    Shadow_Map m;
    if (!light_map_of(light, position, m, swayed)) return -1.0;
    Shadow_Taps t;
    if (!shadow_map_point(m, normalize(lights[light].position_range.xyz - (position - swayed)), position, n, 1.0, t, swayed)) return 1.0;
    // Past its far plane a map holds nothing: an empty texel would read as a blocker there.
    if (t.d <= m.near || t.d >= m.far) return -1.0;
    return blended ? shadow_hard_seen(m, t) : shadow_texel_seen(m, t);
}
#endif
#endif

#endif
