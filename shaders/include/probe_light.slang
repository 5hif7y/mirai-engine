// The light of the probe volume around a point, through the probe gates of
// the extensions. A source that reads it includes this, so only its stages
// change with a probe hook.
#ifndef MIRAI_PROBE_LIGHT_SLANG
#define MIRAI_PROBE_LIGHT_SLANG
#include "scene.slang"
#ifdef MIRAI_HOOK_PROBES
#include <extension_probes.slang>
#endif

// Irradiance (in Lambert-normalized radiance units) arriving around each
// direction a surface point wants, from the probe volume, or zero when no
// cache exists (callers add their own ambient floor) or no probe holds light
// yet; beyond the cascades, the sky's, which the last one blends into. w is
// the share of it that comes from the sky. The normal places the lookup and weights the probes; the
// directions are what the irradiance is read for.
// `view_dir` points towards the eye or the origin of the ray that found the
// point, `viewer_distance` away; below 0, the eye of the view.
// The share of it that comes through a gate of an extension is that of the
// place beyond the gate, so the light of a point at a gate is the same on both
// of its sides.
void probe_volume_light(float3 position, float3 normal, float3 view_dir, float viewer_distance, Probe_Directions directions, bool surface, out float4 light[PROBE_READS]) {
    float pending = probe_volume_read(position, normal, view_dir, viewer_distance, directions, surface, light);
    float beyond = pending >= 0.0 ? probe_volume_beyond(position) : 1.0;
    float sky = lerp(pending, 1.0, beyond);
    if (sky <= 0.0) return;
    // One copy of the sky and of the media for all the directions, each picked
    // by value, not by index, to keep the light in registers.
    [loop]
    for (int d = 0; d < PROBE_READS; d++) {
        if (!probe_wants(directions, d)) continue;
        float3 direction = d == 0 ? directions.at[0] : (d == 1 ? directions.at[1] : directions.at[2]);
        float rough = d == 0 ? directions.rough[0] : (d == 1 ? directions.rough[1] : directions.rough[2]);
        // Keep the same lobe beyond the last probe. A hemisphere in place of
        // the reflected sky makes a band across a smooth surface at that edge.
        float gloss = d == PROBE_DIFFUSE ? 0.0 : probe_gloss_share(rough);
        float3 outside = gloss < 1.0 ? sky_irradiance(direction) : float3(0.0);
        if (gloss > 0.0) outside = lerp(outside, sky_radiance(direction, rough), gloss);
        outside *= medium_through(position, d == PROBE_DIFFUSE ? float3(0, 1, 0) : direction, FLT_MAX, true);
        float4 here = d == 0 ? light[0] : (d == 1 ? light[1] : light[2]);
        float4 mixed = here * (1.0 - beyond) + float4(outside, 1.0) * sky;
        light[0] = d == 0 ? mixed : light[0];
        light[1] = d == 1 ? mixed : light[1];
        light[2] = d == 2 ? mixed : light[2];
    }
}

// `surface` false: a point that is not on a surface (a particle of the vfx plugin), whose
// normal is only a direction to read around. w: the share of each light that
// comes from the sky (probe_specular).
void sample_probes_around(float3 position, float3 normal, float3 view_dir, Probe_Directions directions, out float4 light[PROBE_READS], float viewer_distance = -1.0, bool surface = true) {
    [ForceUnroll]
    for (int d = 0; d < PROBE_READS; d++) light[d] = float4(0.0);
#ifndef MIRAI_VIS_SHADE
    if (frame.volume_atlas.w == 0u || directions.wants == 0u) return;
    if (viewer_distance < 0.0) viewer_distance = eye_distance(position);
#ifndef MIRAI_HOOK_PROBES
    probe_volume_light(position, normal, view_dir, viewer_distance, directions, surface, light);
#else
    // The point reads the volume where it is, then each direction looks
    // through the gate that gives it the most, one after another (picked by
    // value, not by index, to keep the light in registers): all through one
    // call, as each is a copy of the read of the volume.
    [loop]
    for (uint read = 0u; read <= uint(PROBE_READS); read++) {
        uint d = read - 1u;
        Probe_Directions asked = directions;
        float3 from = position, side = normal, front = view_dir;
        float share = 0.0;
        if (read != 0u) {
            if ((directions.wants & (1u << d)) == 0u) continue;
            float3 direction = d == 0u ? directions.at[0] : (d == 1u ? directions.at[1] : directions.at[2]);
            float4 through[3];
            share = mirai_probe_gate(position, direction, from, front, through);
            if (share <= 0.0) continue;
            side = normalize(transform_vector(through, normal));
            asked = probe_directions(normalize(transform_vector(through, direction)));
        }
        float4 there[PROBE_READS];
        probe_volume_light(from, side, front, viewer_distance, asked, surface, there);
        if (read == 0u) {
            light = there;
            continue;
        }
        float4 here = d == 0u ? light[0] : (d == 1u ? light[1] : light[2]);
        float4 mixed = lerp(here, there[0], share);
        light[0] = d == 0u ? mixed : light[0];
        light[1] = d == 1u ? mixed : light[1];
        light[2] = d == 2u ? mixed : light[2];
    }
#endif
#endif
}
float3 sample_probes_towards(float3 position, float3 normal, float3 view_dir, float3 direction, float viewer_distance = -1.0, bool surface = true) {
    float4 light[PROBE_READS];
    sample_probes_around(position, normal, view_dir, probe_directions(direction), light, viewer_distance, surface);
    return light[0].rgb;
}
float3 sample_probes(float3 position, float3 normal, float3 view_dir, float viewer_distance = -1.0) {
    return sample_probes_towards(position, normal, view_dir, normal, viewer_distance);
}

// Whether the probe volume holds the light around: GI is on and its probes traced.
bool indirect_cached() {
#ifdef MIRAI_VIS_SHADE
    return false;
#else
    return (frame.flags & FRAME_FLAG_GI) != 0u && frame.volume_atlas.w != 0u;
#endif
}

// The irradiance around the normal of a point that the view gets from what
// holds the light around: the probe volume, or without it the sky, which
// nothing then shadows but the ambient occlusion of the material; either by
// frame.indirect.
float3 indirect_irradiance(float3 position, float3 normal, float3 view_dir, bool surface = true) {
    if (!indirect_cached()) return sky_irradiance(normal) * frame.indirect * medium_through(position, float3(0, 1, 0), FLT_MAX, true);
    return sample_probes_towards(position, normal, view_dir, normal, -1.0, surface) * frame.indirect;
}

// What a specular lobe of that roughness gathers around `direction` from what
// the probes hold there (`around`, w the share of it from the sky): their
// gloss, which holds the sky as blurred as their rays read it. Where the frame
// shows a background, a smoother lobe sees more of that share as the
// background (sky_reflected).
float3 probe_specular(float4 around, float3 direction, float roughness, bool exterior) {
    // The nearest probes can straddle a water surface. Their sky visibility
    // still describes occlusion, but the reflected ray starts on the air side.
    if (exterior && around.w > 0.0)
        around.rgb = lerp(around.rgb, sky_radiance(direction, roughness),
                          around.w * probe_gloss_share(roughness));
    if (frame.background_map.y < 0.5) return around.rgb;
    return lerp(around.rgb, background_look(direction, roughness), around.w * (1.0 - roughness));
}

// What indirect_lobes reads: the light around the normal, and around the
// dominant directions of the specular lobe and of the coat.
#define INDIRECT_DIFFUSE (1u << PROBE_DIFFUSE)
#define INDIRECT_SPECULAR (1u << PROBE_SPECULAR)
#define INDIRECT_COAT (1u << PROBE_COAT)
// Skip sampling back-side transmission irradiance when the caller supplies it (contact.comp).
#define INDIRECT_NO_BACK (1u << 3u)

// The light around a point of shading `s` for the lobes in `wants`, from one
// read of the probe volume, or without it from the sky, by frame.indirect;
// zero for the others. A point that lets light through also gets the
// irradiance around its other side unless INDIRECT_NO_BACK is set. Both sides
// read in one call in the source: a second would be a second copy of the read
// in every stage, whatever `wants` asks at run time.
Indirect indirect_sky(float3 position, float3 normal, Shading s, float occlusion) {
    Indirect light = indirect_make(float3(0.0), float3(0.0), occlusion);
    light.coat_radiance = float3(0.0);
    float3 up_through = medium_through(position, float3(0, 1, 0), FLT_MAX, true);
    light.irradiance = sky_irradiance(normal) * frame.indirect * up_through;
    float3 spec_dir = dominant_direction(s);
    light.radiance = sky_reflected(spec_dir, s.roughness) * frame.indirect * medium_through(position, spec_dir, FLT_MAX, true);
    if (s.coat > 0.0) {
        float3 coat_dir = coat_dominant_direction(s);
        light.coat_radiance = sky_reflected(coat_dir, s.coat_roughness) * frame.indirect * medium_through(position, coat_dir, FLT_MAX, true);
    }
#ifdef MIRAI_VIS_SINGLE_WALK
    if (!MIRAI_VIS_SINGLE_WALK && shading_transmits(s)) {
#else
    if (shading_transmits(s)) {
#endif
        light.back_irradiance = sky_irradiance(-normal) * frame.indirect * up_through;
    }
    return light;
}

Indirect indirect_lobes(float3 position, float3 normal, float3 view_dir, Shading s, uint wants, float occlusion, bool exterior = false) {
    Indirect light = indirect_make(float3(0.0), float3(0.0), occlusion);
    light.coat_radiance = float3(0.0);
    bool back = (wants & INDIRECT_NO_BACK) == 0u && shading_transmits(s);
    wants &= ~INDIRECT_NO_BACK;
    [loop]
    for (uint side = 0u; side < 2u; side++) {
        uint asked = side == 0u ? wants : (back ? INDIRECT_DIFFUSE : 0u);
        if (asked == 0u) continue;
        float3 n = side == 0u ? normal : -normal;
        Probe_Directions directions;
        directions.at[PROBE_DIFFUSE] = n;
        directions.at[PROBE_SPECULAR] = (asked & INDIRECT_SPECULAR) != 0u ? dominant_direction(s) : n;
        directions.at[PROBE_COAT] = (asked & INDIRECT_COAT) != 0u ? coat_dominant_direction(s) : n;
        directions.rough[PROBE_DIFFUSE] = 1.0;
        directions.rough[PROBE_SPECULAR] = s.roughness;
        directions.rough[PROBE_COAT] = s.coat_roughness;
        directions.wants = asked;
        float3 irradiance = float3(0.0), radiance = float3(0.0), coat = float3(0.0);
        float4 around[PROBE_READS];
        bool cached = indirect_cached();
        bool reflect_sky = exterior;
        if (cached) {
#ifdef MIRAI_CONTACT_COARSE
            if (MIRAI_CONTACT_COARSE) directions.wants = INDIRECT_DIFFUSE;
#endif
            sample_probes_around(position, n, view_dir, directions, around);
            irradiance = around[PROBE_DIFFUSE].rgb * frame.indirect;
#ifdef MIRAI_CONTACT_COARSE
            if (MIRAI_CONTACT_COARSE) {
                // E / pi is the mean incident radiance. Restore direction only for
                // the visible sky, keeping the probes' attenuation inside media.
                float4 mean = around[PROBE_DIFFUSE];
                around[PROBE_SPECULAR] = mean;
                around[PROBE_COAT] = mean;
                reflect_sky = all(medium_through(position, float3(0, 1, 0),
                                                 FLT_MAX, true) == float3(1.0));
            }
#endif
        }
        // The lobes one after another through one copy of the sky and the media.
        [loop]
        for (uint lobe = cached ? uint(PROBE_SPECULAR) : 0u; lobe < uint(PROBE_READS); lobe++) {
            if ((asked & (1u << lobe)) == 0u) continue;
            bool diffuse = lobe == uint(PROBE_DIFFUSE), specular = lobe == uint(PROBE_SPECULAR);
            float3 direction = specular ? directions.at[PROBE_SPECULAR] : directions.at[PROBE_COAT];
            float rough = specular ? s.roughness : s.coat_roughness;
            float3 taken;
            if (cached) {
                taken = probe_specular(specular ? around[PROBE_SPECULAR] : around[PROBE_COAT], direction, rough, reflect_sky) * frame.indirect;
            } else {
                if (diffuse) taken = sky_irradiance(n) * frame.indirect;
                else taken = sky_reflected(direction, rough) * frame.indirect;
                if (diffuse || !exterior) taken *= medium_through(position, diffuse ? float3(0, 1, 0) : direction, FLT_MAX, true);
            }
            if (diffuse) irradiance = taken;
            else if (specular) radiance = taken;
            else coat = taken;
        }
        if (side != 0u) {
            light.back_irradiance = irradiance;
            continue;
        }
        light.irradiance = irradiance;
        light.radiance = radiance;
        light.coat_radiance = coat;
    }
    return light;
}

// A light in the bits of one float: 8 bits of each channel under an exponent
// they share, of 5 bits over the range of a half float, and bit 29 set with
// bit 30 clear, so that the float is a normal one, which a texture keeps as it
// is (contact.comp takes two to the composition in one texel).
float light_pack(float3 light) {
    light = clamp(finite_or_zero(light), 0.0, 65000.0);
    float most = max(light.r, max(light.g, light.b));
    int e = clamp(int(floor(log2(max(most, 1e-30)))) + 1, -15, 16);
    uint3 q = min(uint3(light * exp2(float(8 - e)) + 0.5), uint3(255u));
    return asfloat((1u << 29) | (uint(e + 15) << 24) | (q.r << 16) | (q.g << 8) | q.b);
}
float3 light_unpack(float packed) {
    uint bits = asuint(packed);
    float3 q = float3(float((bits >> 16) & 255u), float((bits >> 8) & 255u), float(bits & 255u));
    return q * exp2(float(int((bits >> 24) & 31u) - 23));
}
#endif
