package mirai_render

import "core:math"
import "core:testing"

// A camera looks along forward with its up as close to up as that allows; a
// degenerate one still gives finite matrices, which temporal history keeps.
@(test)
camera_matrices_give_a_view_along_forward_and_stay_finite :: proc(t:^testing.T) {
    view,_,forward:=camera_matrices({forward={0,0,-1},up={0,1,0},near=0.1,fov_y=60},1)
    testing.expect_value(t,forward,Vec3{0,0,-1})
    testing.expect_value(t,view,Mat4(1))
    cases:=[]Camera{
        {forward={0,0,0},up={0,1,0},near=0.1,fov_y=60},
        {forward={0,1,0},up={0,1,0},near=0.1,fov_y=60},
        {forward={0,0,-1},up={0,0,0},near=0.1,fov_y=60},
    }
    for camera in cases {
        matrices,projection,along:=camera_matrices(camera,1)
        for v in ([3]f32)(along) {testing.expect(t,!math.is_nan(v) && !math.is_inf(v))}
        for column in 0..<4 {
            for row in 0..<4 {
                testing.expect(t,!math.is_nan(matrices[row,column]) && !math.is_inf(matrices[row,column]) && !math.is_nan(projection[row,column]))
            }
        }
    }
}

@(test)
opaque_depth_recovers_the_camera_distance_and_nested_sign :: proc(t:^testing.T) {
    camera:=Camera{near=0.2,far=100,forward={0,0,-1},up={0,1,0},fov_y=90}
    _,perspective,_:=camera_matrices(camera,1)
    camera.far=0
    _,infinite,_:=camera_matrices(camera,1)
    camera.projection,camera.height=.Orthographic,2
    _,parallel,_:=camera_matrices(camera,1,100)
    oblique:=perspective
    oblique[2,0],oblique[2,1]=0.002,-0.001
    for projection in ([]Mat4{perspective,infinite,parallel,oblique}) {
        // Centres of two opposite pixels. A column of padding is outside the active width.
        targets:=Targets{width=2,height=2,full_width=3,full_height=2,depth_projection=projection}
        distance:=f32(5)
        w:=projection[3,3]-distance*projection[3,2]
        a:=projection*Vec4{-0.5*w,0.5*w,-distance,1}
        b:=projection*Vec4{0.5*w,-0.5*w,-distance,1}
        samples:=[6]f32{a.z/a.w,0,1,0,-b.z/b.w,1}
        opaque_depth_decode(&targets,samples[:])
        for expected,i in ([4]f32{distance,0,0,-distance}) {
            testing.expectf(t,abs(samples[i]-expected)<0.0001,"pixel %d: %v, want %v",i,samples[i],expected)
        }
    }
}

// What follows a cut starts the jitter and the pixels that share a ray over:
// its frames do not depend on how many the view drew before it.
@(test)
a_cut_restarts_the_turn_of_a_view :: proc(t:^testing.T) {
    long,short:=View_State{frames=37,turn=37,has_previous=true},View_State{frames=5,turn=5,has_previous=true}
    view_camera_cut(&long)
    view_camera_cut(&short)
    testing.expect_value(t,long.turn,short.turn)
    testing.expect_value(t,taa_jitter(long.turn,TAA_JITTER_PHASES),taa_jitter(short.turn,TAA_JITTER_PHASES))
    testing.expect_value(t,long.frames,u64(37))
}
