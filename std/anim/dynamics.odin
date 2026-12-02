package mirai_anim

import cmath "core:math"
import "core:math/linalg"
import math "mirai:std/math"

Dynamics_Grade :: struct {
    stiffness,damping,radius,gravity_scale,wind_scale:f32 `mirai:"optional,min=0"`,
}
DYNAMICS_GRADE_DEFAULT :: Dynamics_Grade{stiffness=30,damping=4,gravity_scale=1,wind_scale=1}

Dynamics_Settings :: struct {
    root,tip:Dynamics_Grade `mirai:"optional"`,
    gravity,force:math.Vec3 `mirai:"optional"`,
    world_damping_location,world_damping_rotation:f32 `mirai:"optional,min=0,max=1"`,
    teleport_distance,dummy_bone_length:f32 `mirai:"optional,min=0,unit=m"`,
    max_step:f32 `mirai:"optional,min=0,unit=s"`,
    cone_limit_deg:f32 `mirai:"optional,min=0,max=180,unit=deg"`, // 0 or 180 leaves the swing unrestricted
}
DYNAMICS_SETTINGS_DEFAULT :: Dynamics_Settings{
    root={stiffness=60,damping=7,gravity_scale=1,wind_scale=.5},
    tip=DYNAMICS_GRADE_DEFAULT,
    gravity={0,-9.81,0},world_damping_location=.65,world_damping_rotation=.75,
    teleport_distance=2,dummy_bone_length=.05,max_step=1.0/120,
}

dynamics_grade_valid :: proc "contextless" (grade:Dynamics_Grade) -> bool {
    for value in ([5]f32{grade.stiffness,grade.damping,grade.radius,grade.gravity_scale,grade.wind_scale}) {
        if !anim_finite(value) || value<0 {return false}
    }
    return true
}

dynamics_grade_at :: proc "contextless" (root,tip:Dynamics_Grade,fraction:f32) -> Dynamics_Grade {
    return {
        math.lerp(root.stiffness,tip.stiffness,fraction),math.lerp(root.damping,tip.damping,fraction),
        math.lerp(root.radius,tip.radius,fraction),math.lerp(root.gravity_scale,tip.gravity_scale,fraction),
        math.lerp(root.wind_scale,tip.wind_scale,fraction),
    }
}

Dynamics_Collider_Kind :: enum u8 {Sphere,Capsule,Plane,Inside_Sphere}

Dynamics_Collider :: struct {
    kind:Dynamics_Collider_Kind,
    position,axis:math.Vec3, // center, or a point on the plane and its outward normal
    half_length,radius:f32,
}

Dynamics_Point :: struct {position,velocity:math.Vec3}

Dynamics_Medium :: struct {
    wind,current:math.Vec3,
    density:f32, // kg/m3
}

// Transports the point with the rig by a fraction of its translation and rotation.
dynamics_transport :: proc "contextless" (point:Dynamics_Point,previous,current:math.Transform,location,rotation:f32) -> Dynamics_Point {
    delta:=math.quat_slerp(1,current.rotation*conj(previous.rotation),rotation)
    offset:=point.position-previous.position
    return {
        point.position+(current.position-previous.position)*location+math.quat_rotate(delta,offset)-offset,
        math.quat_rotate(delta,point.velocity),
    }
}

// A point constrained to the sphere about its bone pivot. The rotation preserves its length
// and the residual measures any contact that cannot be satisfied at that length.
dynamics_point_step :: proc "contextless" (
    point:^Dynamics_Point,pivot,animated,gravity,force:math.Vec3,medium:Dynamics_Medium,
    grade:Dynamics_Grade,colliders:[]Dynamics_Collider,step:f32,reset:bool,
    cone_limit_deg:f32=0,
) -> (swing:math.Quat,residual:f32,ok:bool) {
    if point==nil || !anim_finite(step) || step<0 || !dynamics_grade_valid(grade) ||
        !anim_finite(cone_limit_deg) || cone_limit_deg<0 || cone_limit_deg>180 ||
        !anim_vec3_valid(pivot) || !anim_vec3_valid(animated) || !anim_vec3_valid(gravity) ||
        !anim_vec3_valid(force) {return}
    for collider in colliders {if !dynamics_collider_valid(collider) {return}}
    start:=Dynamics_Point{position=animated} if reset else point^
    step:=0 if reset else step
    if !anim_vec3_valid(start.position) || !anim_vec3_valid(start.velocity) {return}
    offset:=animated-pivot
    length:=linalg.length(offset)
    if !anim_finite(length) {return}
    if length<1e-6 {point^={position=animated};return 1,0,true}
    previous:=start.position
    position:=previous
    if step>0 {
        if !anim_vec3_valid(medium.wind) || !anim_vec3_valid(medium.current) ||
            !anim_finite(medium.density) || medium.density<0 {return}
        submerged:=medium.density>0
        density:=min(medium.density/1000,2)
        acceleration:=force+gravity*(grade.gravity_scale*(1-density))
        if !submerged {acceleration+=medium.wind*grade.wind_scale}
        drag:=(4+4*density) if submerged else 0
        // Backward Euler for attraction and drag, before the geometric constraints.
        spring:=grade.stiffness*step
        scaled_drag:=drag*step
        velocity:=(start.velocity+acceleration*step+(animated-previous)*spring+medium.current*scaled_drag)/
            (1+(grade.damping+drag)*step+spring*step)
        position+=velocity*step
    }
    if !anim_vec3_valid(position) {return}
    initial:=offset/length
    direction:=chain_direction(position-pivot,initial)
    limited:=cone_limit_deg>0 && cone_limit_deg<180
    cone_cos:=cmath.cos(cone_limit_deg*math.RAD_PER_DEG) if limited else f32(-1)
    if limited {direction=dynamics_cone(direction,initial,cone_cos)}
    for _ in 0..<8 {
        corrected:=false
        for collider in colliders {
            axis,limit,contact:=dynamics_contact(collider,pivot,direction,length,grade.radius)
            if !contact {continue}
            corrected=true
            direction=dynamics_boundary(direction,axis,limit)
        }
        if !corrected {break}
        if limited {direction=dynamics_cone(direction,initial,cone_cos)}
    }
    position=pivot+direction*length
    for collider in colliders {
        if collider.kind==.Plane {
            residual=max(residual,grade.radius-linalg.dot(position-collider.position,collider.axis))
        } else {
            distance:=linalg.length(position-dynamics_center(collider,position))
            gap:=distance-(collider.radius+grade.radius)
            if collider.kind==.Inside_Sphere {gap=collider.radius-grade.radius-distance}
            residual=max(residual,-gap)
        }
    }
    velocity:=start.velocity
    if step>0 {
        velocity=(position-previous)/step
        velocity-=direction*linalg.dot(velocity,direction)
    }
    if !anim_vec3_valid(position) || !anim_vec3_valid(velocity) || !anim_finite(residual) {return}
    point^={position,velocity}
    return anim_between(initial,direction),residual,true
}

@(private)
dynamics_cone :: proc "contextless" (direction,axis:math.Vec3,cosine:f32) -> math.Vec3 {
    return dynamics_boundary(direction,axis,cosine) if linalg.dot(direction,axis)<cosine else direction
}

@(private)
dynamics_boundary :: proc "contextless" (direction,axis:math.Vec3,cosine:f32) -> math.Vec3 {
    tangent:=chain_direction(direction-axis*linalg.dot(direction,axis),anim_perpendicular(axis))
    return axis*cosine+tangent*cmath.sqrt(max(0,1-cosine*cosine))
}

dynamics_collider_valid :: proc "contextless" (collider:Dynamics_Collider) -> bool {
    if collider.kind>max(Dynamics_Collider_Kind) || !anim_vec3_valid(collider.position) ||
        !anim_finite(collider.radius) || collider.radius<0 || !anim_finite(collider.half_length) ||
        collider.half_length<0 {return false}
    return (collider.kind!=.Capsule && collider.kind!=.Plane) ||
        abs(linalg.dot(collider.axis,collider.axis)-1)<.001
}

@(private)
dynamics_center :: proc "contextless" (collider:Dynamics_Collider,position:math.Vec3) -> math.Vec3 {
    if collider.kind!=.Capsule {return collider.position}
    along:=linalg.dot(position-collider.position,collider.axis)
    return collider.position+collider.axis*clamp(along,-collider.half_length,collider.half_length)
}

// Feasible directions form a spherical cap for a plane or sphere. A capsule uses the nearest
// point on its centerline and refreshes that point after each correction.
@(private)
dynamics_contact :: proc "contextless" (
    collider:Dynamics_Collider,pivot,direction:math.Vec3,length,radius:f32,
) -> (axis:math.Vec3,limit:f32,contact:bool) {
    if collider.kind==.Plane {
        axis=collider.axis
        limit=clamp((radius-linalg.dot(pivot-collider.position,axis))/length,-1,1)
        return axis,limit,linalg.dot(direction,axis)<limit-1e-6
    }
    delta:=dynamics_center(collider,pivot+direction*length)-pivot
    distance:=linalg.length(delta)
    if distance<1e-6 || !anim_finite(distance) {return}
    axis=delta/distance
    size:=collider.radius+radius
    if collider.kind==.Inside_Sphere {size=max(collider.radius-radius,0)}
    // Normalize before squaring to keep the cosine finite at large scales.
    scale:=max(distance,length,size)
    a,b,c:=distance/scale,length/scale,size/scale
    limit=clamp((a*a+b*b-c*c)/(2*a*b),-1,1)
    cosine:=linalg.dot(direction,axis)
    contact=cosine<limit-1e-6 if collider.kind==.Inside_Sphere else cosine>limit+1e-6
    return
}
