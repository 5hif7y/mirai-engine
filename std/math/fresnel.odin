package mirai_math

import "core:math"

// The Fresnel reflectance of a smooth face between two dielectrics, on the CPU: what a plugin computes once a
// frame for a shader to read, as the share of the sun a water surface lets in. The twins of fresnel_dielectric
// (shaders/include/fresnel.slang) and fresnel_diffuse_transmittance (shaders/include/brdf.slang).

// The share of unpolarized light a smooth face between two dielectrics reflects (Fresnel; Tessendorf eq. 62).
// cos_i: of the incoming ray with the normal on its side; eta: the index of the far side over that of the near
// one. 1 past the critical angle. Its edges, the same in both twins: eta 1 is no face (0, at every angle, grazing
// included); an eta not over 0 (or NaN) is its limit from above, every ray reflected (1); a cos_i not over 0 (or
// NaN) is grazing.
fresnel_dielectric :: proc "contextless" (cos_i,eta:f32) -> f32 {
    if eta==1 {return 0}
    if !(eta>0) {return 1}
    c:=cos_i>0?min(cos_i,1):0
    sin2_t:=(1-c*c)/(eta*eta)
    if sin2_t>=1 {return 1}
    cos_t:=math.sqrt(1-sin2_t)
    s:=(c-eta*cos_t)/(c+eta*cos_t)
    p:=(eta*c-cos_t)/(eta*c+cos_t)
    return 0.5*(s*s+p*p)
}

// The share of light coming evenly from the hemisphere that a smooth face lets through,
// 2 * integral over mu of (1 - R(mu)) mu, by 16 midpoints (Tessendorf eq. 61-62).
fresnel_diffuse_transmittance :: proc "contextless" (eta:f32) -> f32 {
    sum:f32
    for i in 0..<16 {
        mu:=(f32(i)+0.5)/16
        sum+=(1-fresnel_dielectric(mu,eta))*mu
    }
    return sum*(2.0/16.0)
}
