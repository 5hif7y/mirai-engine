package mirai_physics

import "core:testing"

// The area of a test: a ball whose weight goes from 0 at its border to 1 at its center, or is 1 in all of it.
Test_Ball :: struct {center:Vec3,radius:f32,whole:bool}

test_ball_area :: proc(ball:^Test_Ball) -> Area {
    weight :: proc "contextless" (user:rawptr,point:Vec3) -> f32 {
        ball:=(^Test_Ball)(user)
        at:=max(1-length(point-ball.center)/ball.radius,0)
        return at>0 && ball.whole?1:at
    }
    reach:=Vec3{ball.radius,ball.radius,ball.radius}
    return {bounds={ball.center-reach,ball.center+reach},center=ball.center,weight=weight,user=ball}
}

@(test)
radial_impulses_launch_a_grounded_character_in_the_same_tick :: proc(t:^testing.T) {
    w:World
    testing.expect(t,test_character_world(&w))
    defer world_destroy(&w)
    test_ground(&w)
    character:=character_create(&w,CHARACTER_DESC_DEFAULT,{})
    test_steps(&w,60)
    testing.expect(t,.Standing in character_state(&w,character).ground)
    ball:=Test_Ball{{0,-1,0},5,true}
    count,ok:=world_apply_area(&w,test_ball_area(&ball),{800,0,0},radial=true,impulse=true)
    testing.expect(t,ok && count==1)
    world_step(&w,1.0/60)
    testing.expect(t,.Standing not_in character_state(&w,character).ground)
    testing.expect(t,character_velocity(&w,character).y>5)
}

@(test)
an_area_weighs_filters_and_pushes_each_body_once :: proc(t:^testing.T) {
    w:World
    testing.expect(t,test_world(&w))
    defer world_destroy(&w)
    world_set_gravity(&w,{})
    body:=test_body(&w,Sphere{0.1},{1,0,0})
    shape:=SHAPE_DESC_DEFAULT
    shape.geometry=Sphere{0.1}
    shape.transform.p={0,0.1,0}
    shape_create(&w,body,shape)
    mass:=body_mass(&w,body)
    // The body, of two shapes, is halfway from the border of the ball to its center.
    ball:=Test_Ball{center={},radius=2}
    count,ok:=world_apply_area(&w,test_ball_area(&ball),{mass*60,0,0})
    testing.expect(t,ok && count==1)
    world_step(&w,1.0/60)
    testing.expect(t,abs(body_linear_velocity(&w,body).x-0.5)<0.01)
    ball.whole=true
    count,ok=world_apply_area(&w,test_ball_area(&ball),{0,mass*60,0})
    testing.expect(t,ok && count==1)
    world_step(&w,1.0/60)
    testing.expect(t,abs(body_linear_velocity(&w,body).y-1)<0.01)
    count,ok=world_apply_area(&w,test_ball_area(&ball),{mass*60,0,0},radial=true,filter={filter={}})
    testing.expect(t,ok && count==0)
    // A body whose shapes are in the box of the area and whose center is out of the area gets nothing.
    far:=Test_Ball{center=body_center(&w,body)-Vec3{1.95,0,0},radius=2}
    count,ok=world_apply_area(&w,test_ball_area(&far),{mass*60,0,0})
    testing.expect(t,ok && count==1)
    far.radius=1.9
    count,ok=world_apply_area(&w,test_ball_area(&far),{mass*60,0,0})
    testing.expect(t,ok && count==0)
}

@(test)
the_weight_of_an_area_is_the_share_of_its_force_and_hostile_areas_push_nothing :: proc(t:^testing.T) {
    w:World
    testing.expect(t,test_world(&w))
    defer world_destroy(&w)
    world_set_gravity(&w,{})
    // At a quarter, a half and seven eighths of the way from the border of the ball to its center.
    weights:=[3]f32{0.25,0.5,0.875}
    ball:=Test_Ball{center={0,1,0},radius=4}
    bodies:[3]Body_Handle
    for weight,i in weights {bodies[i]=test_body(&w,Sphere{0.1},{(1-weight)*4,1,0})}
    mass:=body_mass(&w,bodies[0])
    count,ok:=world_apply_area(&w,test_ball_area(&ball),{0,0,mass*60})
    testing.expect(t,ok && count==3)
    world_step(&w,1.0/60)
    for weight,i in weights {
        testing.expectf(t,near(body_linear_velocity(&w,bodies[i]).z,weight,1e-3),"weight %v: %v",weight,body_linear_velocity(&w,bodies[i]).z)
        body_set_velocity(&w,bodies[i],{},{})
    }
    ball.whole=true
    // An area without end reaches every body; one whose weight is not a number pushes none.
    everywhere:=test_ball_area(&ball)
    everywhere.bounds={{-max(f32),-max(f32),-max(f32)},{max(f32),max(f32),max(f32)}}
    count,ok=world_apply_area(&w,everywhere,{})
    testing.expect(t,ok && count==0,"a force of zero pushes nothing")
    count,ok=world_apply_area(&w,everywhere,{mass*60,0,0})
    testing.expect(t,ok && count==3)
    everywhere.weight=proc "contextless" (user:rawptr,point:Vec3) -> f32 {
        nan:=f32(0)
        return nan/nan
    }
    count,ok=world_apply_area(&w,everywhere,{mass*60,0,0})
    testing.expect(t,ok && count==0)
    nan:=f32(0)
    nan/=nan
    Hostile :: struct {name:string,area:Area,force:Vec3}
    good:=test_ball_area(&ball)
    cases:=[?]Hostile{
        {name="no weight",area={bounds=good.bounds},force={1,0,0}},
        {name="a center that is not a number",area={bounds=good.bounds,center={nan,0,0},weight=good.weight,user=&ball},force={1,0,0}},
        {name="a box inside out",area={bounds={{1,1,1},{-1,-1,-1}},weight=good.weight,user=&ball},force={1,0,0}},
        {name="a box that is not a number",area={bounds={{nan,0,0},{1,1,1}},weight=good.weight,user=&ball},force={1,0,0}},
        {name="a force that is not finite",area=good,force={max(f32)*2,0,0}},
    }
    for c in cases {
        count,ok=world_apply_area(&w,c.area,c.force)
        testing.expectf(t,!ok && count==0,"%s was applied",c.name)
    }
    world_step(&w,1.0/60)
    for body in bodies {testing.expectf(t,near(body_linear_velocity(&w,body).x,1,1e-3),"only the area without end pushed: %v",body_linear_velocity(&w,body))}
}
