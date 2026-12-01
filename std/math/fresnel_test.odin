package mirai_math

import "core:math"
import "core:testing"

// At normal incidence a face reflects ((n - 1) / (n + 1))^2, past the critical angle all of it, and the light
// of a hemisphere crosses into water 0.9333 of it (the integral, to 3e-4); the same from either side at the
// same angle of the refracted ray.
@(test)
fresnel_matches_its_closed_forms :: proc(t:^testing.T) {
    for n in ([3]f32{1.333,1.5,2.4}) {
        normal:=(n-1)/(n+1)
        testing.expectf(t,abs(fresnel_dielectric(1,n)-normal*normal)<1e-6,"%v at normal incidence: %v",n,fresnel_dielectric(1,n))
        critical:=math.cos(math.asin(1/n))
        testing.expectf(t,fresnel_dielectric(critical-1e-3,1/n)==1,"%v past its critical angle reflects all",n)
        inside:=f32(0.5)
        sin_out:=n*math.sqrt(1-inside*inside)
        if sin_out<1 {
            outside:=math.sqrt(1-sin_out*sin_out)
            testing.expectf(t,abs(fresnel_dielectric(inside,1/n)-fresnel_dielectric(outside,n))<1e-5,"%v: the same both ways",n)
        }
    }
    testing.expectf(t,abs(fresnel_diffuse_transmittance(1.333)-0.9333)<3e-4,"water lets in %v of the sky",fresnel_diffuse_transmittance(1.333))
    testing.expect_value(t,fresnel_dielectric(-0.5,1.333),f32(1))
}
