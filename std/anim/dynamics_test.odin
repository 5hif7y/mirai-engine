package mirai_anim

import "core:math/linalg"
import "core:testing"
import math "mirai:std/math"

@(test)
dynamics_projects_all_collider_shapes_without_changing_bone_length :: proc(t:^testing.T) {
    Test :: struct {collider:Dynamics_Collider,animated:math.Vec3}
    cases:=[4]Test{
        {{kind=.Sphere,position={0,1,0},radius=.3},{0,1,0}},
        {{kind=.Capsule,position={0,1,0},axis={1,0,0},half_length=.5,radius=.3},{0,1,0}},
        {{kind=.Plane,position={0,.2,0},axis={0,1,0}},{0,-1,0}},
        {{kind=.Inside_Sphere,position={0,1,0},radius=.5},{0,-1,0}},
    }
    grade:=Dynamics_Grade{radius=.05}
    for c in cases {
        point:=Dynamics_Point{position=c.animated}
        shapes:=[1]Dynamics_Collider{c.collider}
        swing,gap,ok:=dynamics_point_step(&point,{},c.animated,{},{},{},grade,shapes[:],.01,false)
        testing.expectf(t,ok && gap<1e-5,"%v leaves %f m of penetration",c.collider.kind,gap)
        testing.expect(t,abs(linalg.length(point.position)-1)<1e-5)
        testing.expect(t,linalg.length(math.quat_rotate(swing,c.animated)-point.position)<1e-4)
    }
    impossible:=[1]Dynamics_Collider{{kind=.Plane,position={0,3,0},axis={0,1,0}}}
    point:=Dynamics_Point{position={0,1,0}}
    _,gap,ok:=dynamics_point_step(&point,{},{0,1,0},{},{},{},grade,impossible[:],.01,false)
    testing.expect(t,ok && gap>2)
}

@(test)
dynamics_replays_point_state_and_distinguishes_air_and_fluid :: proc(t:^testing.T) {
    animated:=math.Vec3{0,1,0}
    grade:=DYNAMICS_GRADE_DEFAULT
    dry,wet,replay:Dynamics_Point
    _,_,ok:=dynamics_point_step(&dry,{},animated,{},{},{},grade,nil,0,true)
    testing.expect(t,ok && dry.position==animated && dry.velocity=={})
    dry.velocity={0,0,4}
    wet,replay=dry,dry
    air:=Dynamics_Medium{wind={2,0,0}}
    water:=Dynamics_Medium{wind=air.wind,density=1000,current={0,0,-.5}}
    for _ in 0..<20 {
        for pointer,i in ([3]^Dynamics_Point{&dry,&wet,&replay}) {
            medium:=water if i==1 else air
            _,_,ok:=dynamics_point_step(pointer,{},animated,{},{},medium,grade,nil,.005,false)
            testing.expect(t,ok)
            testing.expect(t,abs(linalg.length(pointer.position)-1)<1e-5)
        }
    }
    testing.expect_value(t,dry,replay)
    testing.expect(t,dry.position.x>.005 && wet.position.x==0)
    testing.expect(t,wet.velocity.z<dry.velocity.z && wet.position.z<dry.position.z)

    invalid:=grade;invalid.damping=transmute(f32)u32(0x7fc00000)
    before:=dry
    _,_,ok=dynamics_point_step(&dry,{},animated,{},{},air,invalid,nil,.01,false)
    testing.expect(t,!ok && dry==before)
}

@(test)
dynamics_transports_dash_and_turn_by_independent_fractions :: proc(t:^testing.T) {
    previous:=math.TRANSFORM_IDENTITY
    current:=math.Transform{{4,0,0},math.quat_axis_angle({0,0,1},.5*math.PI),{1,1,1}}
    point:=Dynamics_Point{position={0,1,0},velocity={0,2,0}}
    translated:=dynamics_transport(point,previous,current,.5,0)
    testing.expect_value(t,translated,Dynamics_Point{{2,1,0},{0,2,0}})
    turned:=dynamics_transport(point,previous,current,0,1)
    testing.expect(t,linalg.length(turned.position-math.Vec3{-1,0,0})<1e-5)
    testing.expect(t,linalg.length(turned.velocity-math.Vec3{-2,0,0})<1e-5)
}
