//! mirai surface Hair_Fiber
//! use opaque
//! parameter primary_roughness {"default":0.25,"min":0.08,"max":1}
//! parameter secondary_roughness {"default":0.42,"min":0.08,"max":1}
//! parameter lobe_shift {"default":0.12,"min":0,"max":0.4}
//! parameter secondary_weight {"default":0.45,"min":0,"max":1}
//! parameter backscatter {"default":0.35,"min":0,"max":1}
//! parameter root_darkening {"default":0.25,"min":0,"max":1}

namespace Hair_Fiber {
struct Parameters {
    float primary_roughness;
    float secondary_roughness;
    float lobe_shift;
    float secondary_weight;
    float backscatter;
    float root_darkening;
};

Mirai_Surface evaluate(Mirai_Surface_Context ctx, Parameters p) {
    Mirai_Surface s = mirai_surface_standard(ctx);
    float3 t = ctx.tangent.xyz;
    t -= s.normal * dot(t, s.normal);
    float t2 = dot(t, t);
    if (t2 < 1e-8) return s;
    t *= rsqrt(t2);

    // Cuticle reflection and the broader internally reflected lobe peak at
    // different angles along the fiber. The coat stores the narrower lobe.
    float3 n = s.normal;
    float shift = tan(p.lobe_shift);
    s.coat_normal = normalize(n - shift * t);
    s.normal = normalize(n + 1.5 * shift * t);
    s.specular_tangent = normalize(t - s.normal * dot(t, s.normal));
    s.specular_anisotropy = 0.8;
    s.roughness = p.secondary_roughness;
    s.coat_roughness = p.primary_roughness;
    s.coat_weight = 0.8;
    s.coat_ior = 1.55;

    float tip = smoothstep(0.0, 0.75, ctx.uv0.y);
    s.base_color *= lerp(1.0 - p.root_darkening, 1.0, tip);
    s.metallic = 0.0;
    s.specular_ior = 1.55;
    s.specular_factor = p.secondary_weight;
    s.specular_color *= float3(1.0, 0.78, 0.60);

    // The light entering the back of the ribbon scatters across the fiber.
    float longitudinal = dot(t, ctx.view_direction);
    float across = sqrt(saturate(1.0 - longitudinal * longitudinal));
    s.diffuse_transmission_weight = p.backscatter * across;
    s.diffuse_transmission_color = float3(1.0, 0.72, 0.46);
    return s;
}
}
