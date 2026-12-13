package mirai_physics

import "core:testing"

// A hole that a cut makes in a wall lets through what goes into it at the
// speed it had, and the wall stops what goes at it beside the hole, whichever
// of the two shapes the contact has as its A: each loses the points of its own
// surface that are in its cuts, not those of the other.
@(test)
a_cut_takes_from_a_shape_the_points_of_its_own_surface :: proc(t:^testing.T) {
    SPEED :: 3
    HOLE :: 0.6 // m, half the side of the hole
    FRONT :: 0.01 // m of the hole in front of the face of the wall
    orientations:=[]struct{name:string,rotation:Quat}{
        {"a wall",QUAT_IDENTITY},{"a floor",q_axis_angle({1,0,0},-PI/2)},{"a leaning wall",q_axis_angle({0,1,0},0.7)},
    }
    travelers:=[]struct{name:string,geometry:Geometry,reach:f32}{
        {"box",Box{{0.2,0.2,0.2}},0.2},{"sphere",Sphere{0.2},0.2},{"capsule",Capsule{0.2,0.15},0.2},
    }
    for orientation in orientations do for thickness in ([3]f32{0.1,0.5,2}) do for traveler in travelers do for wall_first in ([2]bool{true,false}) do for beside in ([2]bool{false,true}) {
        w:World
        if !testing.expect(t,test_world(&w)) {return}
        defer world_destroy(&w)
        world_set_gravity(&w,{})
        // The face of the wall is the plane z=0 of its frame, and the wall is behind it.
        out:=q_rotate(orientation.rotation,Vec3{0,0,1})
        side:=q_rotate(orientation.rotation,Vec3{beside?2:0,0,0})
        // 5 cm a tick: one tick starts with the traveler 1.5 cm from the face, nearer than a contact
        // looks ahead and farther than the hole reaches.
        start:=side+out*(traveler.reach+0.115)
        wall,moving:Body_Handle
        make_wall :: proc(w:^World,rotation:Quat,out:Vec3,thickness:f32) -> Body_Handle {
            desc:=BODY_DESC_DEFAULT
            desc.type=.Static
            desc.position,desc.rotation=-out*(0.5*thickness),rotation
            body:=body_create(w,desc)
            shape:=SHAPE_DESC_DEFAULT
            shape.geometry=Box{{4,4,0.5*thickness}}
            shape_create(w,body,shape)
            return body
        }
        make_traveler :: proc(w:^World,geometry:Geometry,rotation:Quat,position,velocity:Vec3) -> Body_Handle {
            desc:=BODY_DESC_DEFAULT
            desc.position,desc.rotation,desc.linear_velocity=position,rotation,velocity
            body:=body_create(w,desc)
            shape:=SHAPE_DESC_DEFAULT
            shape.geometry=geometry
            shape.friction=0
            shape_create(w,body,shape)
            return body
        }
        if wall_first {wall=make_wall(&w,orientation.rotation,out,thickness)}
        moving=make_traveler(&w,traveler.geometry,orientation.rotation,start,-out*SPEED)
        if !wall_first {wall=make_wall(&w,orientation.rotation,out,thickness)}
        depth:=thickness+2*FRONT
        hole:=Cut{body=wall,region={out*(FRONT-0.5*depth),orientation.rotation,{HOLE,HOLE,0.5*depth}}}
        if !testing.expect(t,world_set_cuts(&w,{hole})) {return}
        // Until its middle is at the face: what goes on from there is the passage of who made the hole.
        test_steps(&w,int((traveler.reach+0.115)/(SPEED/60.0)))
        speed:=-dot(body_linear_velocity(&w,moving),out)
        ahead:=dot(body_position(&w,moving),out)
        if beside {
            testing.expectf(t,speed<0.5 && ahead>traveler.reach-0.02,"%s %v m thick, a %s beside the hole, wall first %v: it goes on at %v m/s, %v m from the face",orientation.name,thickness,traveler.name,wall_first,speed,ahead)
        } else {
            testing.expectf(t,abs(speed-SPEED)<1e-3 && ahead<0.02,"%s %v m thick, a %s into the hole, wall first %v: it goes on at %v m/s, %v m from the face",orientation.name,thickness,traveler.name,wall_first,speed,ahead)
        }
    }
}
