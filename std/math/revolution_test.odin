package mirai_math

import "core:math/linalg"
import "core:testing"

// A line is inside a solid of revolution over one stretch, between the two
// places where its depth is none; the points of it a sphere, a capsule and a
// cylinder hold, turned any way, are those of the stretch.
@(test)
a_line_crosses_a_solid_of_revolution_over_one_stretch :: proc(t:^testing.T) {
    solids:=[]Revolution{
        {center={1,2,3},axis={0,1,0},radius=2,caps=true},
        {center={1,2,3},axis=linalg.normalize(Vec3{1,2,-1}),radius=1.5,half=3,caps=true},
        {center={-1,0,2},axis=linalg.normalize(Vec3{-3,1,1}),radius=2,half=1},
        {center={},axis={0,0,1},radius=0.5,half=6},
    }
    for s in solids {
        side:=linalg.normalize(linalg.cross(s.axis,Vec3{0.3,0.5,0.8}))
        for i in 0..<400 {
            a,b:=f32(i)*0.618034,f32(i)*0.414214
            from:=s.center+6*Vec3{2*(a-linalg.floor(a))-1,2*(b-linalg.floor(b))-1,1-f32(i%7)/3}
            direction:=i%5==0?s.axis*1.7:i%5==1?side*0.6:linalg.normalize(s.center+Vec3{f32(i%3)-1,f32(i%4)-1.5,f32(i%11)/5-1}-from)
            near,far:=revolution_interval(s,from,direction)
            for k in 0..=200 {
                at:=-20+0.2*f32(k)
                d:=revolution_depth(s,from+direction*at)
                if abs(d)<1e-3 {continue}
                testing.expectf(t,(d>0)==(at>near && at<far),"%v: %v deep at %v of a line inside from %v to %v",s,d,at,near,far)
            }
            if near<far {
                for end in ([2]f32{near,far}) {testing.expectf(t,abs(revolution_depth(s,from+direction*end))<2e-3,"%v: its border at %v",s,end)}
            }
        }
    }
    // From very far, as the rays of a view past its grid.
    near,far:=revolution_interval({center={},axis={0,1,0},radius=5,caps=true},{-1e6,3,0},{1,0,0})
    testing.expect(t,abs(far-near-8)<0.2 && abs(near-(1e6-4))<0.2)
    // A line of no length is inside for good or never.
    near,far=revolution_interval(solids[2],solids[2].center,{})
    testing.expect(t,near<=-1e6 && far>=1e6)
}

// The planes that close a solid around a point hold all of it, and the first
// one that meets the way out from the point touches it where it is nearest.
@(test)
the_planes_of_a_solid_of_revolution_touch_it_where_it_is_nearest :: proc(t:^testing.T) {
    for s in ([]Revolution{
        {center={1,2,3},axis={0,1,0},radius=2,caps=true},
        {center={1,2,3},axis=linalg.normalize(Vec3{1,2,-1}),radius=1.5,half=3,caps=true},
        {center={-1,0,2},axis=linalg.normalize(Vec3{-3,1,1}),radius=2,half=1},
    }) {
        for i in 0..<200 {
            a,b:=f32(i)*0.618034,f32(i)*0.414214
            p:=s.center+4*Vec3{2*(a-linalg.floor(a))-1,2*(b-linalg.floor(b))-1,1-f32(i%9)/4}
            planes,count:=revolution_planes(s,p)
            testing.expect(t,count>=6 && count<=REVOLUTION_PLANES)
            out:=-max(f32)
            for plane in planes[:count] {
                testing.expect(t,abs(linalg.length(plane.n)-1)<1e-4)
                out=max(out,linalg.dot(plane.n,p)-plane.d)
                // All of it on the inner side: its farthest point along the plane.
                along:=linalg.dot(plane.n,s.axis)
                support:=linalg.dot(plane.n,s.center)+abs(along)*s.half+(s.caps?s.radius:s.radius*linalg.sqrt(max(1-along*along,0)))
                testing.expectf(t,support<=plane.d+1e-3,"%v: past its plane by %v",s,support-plane.d)
            }
            // As far outside, or inside, as the depth says.
            testing.expectf(t,abs(out+revolution_depth(s,p))<1e-3,"%v at %v: %v by its planes, %v by its depth",s,p,-out,revolution_depth(s,p))
        }
    }
}
