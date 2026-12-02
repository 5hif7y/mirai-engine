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

// The edges: no face where both sides have the same index, at every angle; an index ratio not over 0 (or NaN)
// reflects all, as its limit from above does; a NaN angle is grazing. None of them makes a NaN.
@(test)
fresnel_holds_at_its_edges :: proc(t:^testing.T) {
    nan:=math.nan_f32()
    for c in ([4]f32{1,0.5,1e-4,0}) {
        testing.expectf(t,fresnel_dielectric(c,1)==0,"no face at cos %v: %v",c,fresnel_dielectric(c,1))
        for eta in ([3]f32{0,-1,nan}) {
            testing.expectf(t,fresnel_dielectric(c,eta)==1,"eta %v at cos %v reflects all: %v",eta,c,fresnel_dielectric(c,eta))
        }
    }
    for eta in ([3]f32{0.75,1.333,2.4}) {
        testing.expectf(t,fresnel_dielectric(nan,eta)==fresnel_dielectric(0,eta),"a NaN angle is grazing at eta %v",eta)
        testing.expectf(t,fresnel_dielectric(0,eta)==1,"grazing reflects all at eta %v",eta)
    }
    testing.expect_value(t,fresnel_diffuse_transmittance(1),f32(1))
}
