package mirai_anim

import cmath "core:math"
import "core:math/linalg"
import math "mirai:std/math"

Multi_IK_Root_Policy :: enum u8 {Fixed,Translate}
// How a joint turns about one of its limit axes from its rest rotation: freely, between min and
// max radians, or not at all.
Multi_IK_Axis :: enum u8 {Free,Limited,Locked}
Multi_IK_Limit :: struct {kind:Multi_IK_Axis,min,max:f32}
// frame orients the limit axes X, Y and Z in the frame of the bone at rest: a knee is a hinge when
// two axes are Locked. mass<=0 derives rigid-body mass from connected segment lengths.
Multi_IK_Joint :: struct {
    bone:i32,
    stiffness:f32,
    mass:f32,
    preferred:math.Quat,
    preferred_weight:f32,
    frame:math.Quat,
    limits:[3]Multi_IK_Limit,
}
MULTI_IK_JOINT_DEFAULT :: Multi_IK_Joint{preferred=1,frame=1}
// A bone that reaches position by position_weight and rotation by rotation_weight. With use_pole
// the chain above it bends toward pole, a point in the space of the pose. reach softens its
// approach to full extension and stretches it past it, from the topmost joint above it.
Multi_IK_Effector :: struct {
    bone:i32,
    position:math.Vec3,
    rotation:math.Quat,
    position_weight,rotation_weight:f32,
    pole:math.Vec3,
    use_pole:bool,
    reach:Chain_Reach,
}
MULTI_IK_EFFECTOR_DEFAULT :: Multi_IK_Effector{rotation=1,position_weight=1}
MULTI_IK_EFFECTORS :: 16
MULTI_IK_BODIES :: 128
// The turn of each joint of a straight chain toward its pole before the solve, in radians.
@(private) MULTI_IK_POLE_BEND :: f32(.05)
// Maximum angular step per constraint projection, in radians, to prevent overshoot on large pulls.
@(private) MULTI_IK_MAX_STEP_ANGLE :: f32(.55)
// Minimum derived rigid-body mass in meters of connected bone length.
@(private) MULTI_IK_MIN_MASS :: f32(.05)

Multi_IK :: struct {
    root:i32 `mirai:"transient"`,
    root_policy:Multi_IK_Root_Policy `mirai:"optional"`,
    root_stiffness:f32 `mirai:"optional,min=0,max=1"`,
    max_root_translation:f32 `mirai:"optional,min=0"`,
    relaxation:f32 `mirai:"optional,min=0,max=1"`,
    iterations:int `mirai:"optional,min=1,max=256"`,
    tolerance:f32 `mirai:"optional,min=0"`,
    angular_tolerance:f32 `mirai:"optional,min=0,unit=rad"`,
}
MULTI_IK_DEFAULT :: Multi_IK{iterations=32,tolerance=.001,angular_tolerance=.001,relaxation=.7,max_root_translation=1}
// recomposed: the bone transforms the solve composed, its cost.
Multi_IK_Result :: struct {residual,angular_error:f32,iterations,recomposed:int,reached:bool}

// Recomposes the branch of bone and counts its bones, whose links pose_world_branch checked.
@(private)
multi_ik_refresh :: #force_inline proc "contextless" (hierarchy:Pose_Hierarchy,local,world:[]math.Transform,bone:int,root_transform:math.Transform,recomposed:^int) -> bool {
    return pose_world_branch(hierarchy,local,world,bone,root_transform,recomposed)
}

// The rotation of a bone in its parent's space that the limits allow, from `rotation`: each
// component of its rotation vector from rest about the axes of frame kept in its range, 0 when
// Locked. Fails on a limit that is out of range or not finite.
joint_limit_axes :: proc "contextless" (rotation,rest,frame:math.Quat,limits:[3]Multi_IK_Limit) -> (limited:math.Quat,ok:bool) {
    if !multi_ik_limits_valid(limits) || !anim_rotation_valid(rotation) || !anim_rotation_valid(rest) || !anim_rotation_valid(frame) {return rotation,false}
    axes:=rest*frame
    delta:=conj(axes)*rotation*frame
    if real(delta)<0 {delta=-delta}
    v:=math.Vec3{imag(delta),jmag(delta),kmag(delta)}
    length:=linalg.length(v)
    vector:=v*(2*cmath.atan2(length,real(delta))/length) if length>1e-9 else 2*v
    clamped:=vector
    for limit,i in limits {
        switch limit.kind {
        case .Free:
        case .Limited: clamped[i]=clamp(vector[i],limit.min,limit.max)
        case .Locked: clamped[i]=0
        }
    }
    if linalg.length(clamped-vector)<=1e-6 {return rotation,true}
    return linalg.normalize0(axes*math.quat_axis_angle(clamped,linalg.length(clamped))*conj(frame)),true
}
@(private)
multi_ik_limits_valid :: proc "contextless" (limits:[3]Multi_IK_Limit) -> bool {
    for limit in limits {if limit.kind>max(Multi_IK_Axis) || !anim_finite(limit.min) || !anim_finite(limit.max) || limit.min>limit.max || limit.min< -math.PI || limit.max>math.PI {return false}}
    return true
}
@(private)
multi_ik_limited :: proc "contextless" (joint:Multi_IK_Joint) -> bool {return joint.limits[0].kind!=.Free || joint.limits[1].kind!=.Free || joint.limits[2].kind!=.Free}
@(private)
multi_ik_all_locked :: proc "contextless" (joint:Multi_IK_Joint) -> bool {return joint.limits[0].kind==.Locked && joint.limits[1].kind==.Locked && joint.limits[2].kind==.Locked}

@(private)
multi_ik_descendant :: proc "contextless" (skeleton:Skeleton,bone,root:i32) -> bool {
    bone:=bone
    for bone>=0 {if bone==root {return true};bone=skeleton.parents[bone]}
    return false
}

// The topmost joint above bone up to root, where its chain hangs from; -1 without one.
@(private)
multi_ik_chain_root :: proc "contextless" (skeleton:Skeleton,joints:[]Multi_IK_Joint,bone,root:i32) -> i32 {
    top:=i32(-1)
    if bone==root {return top}
    for at:=skeleton.parents[bone];at>=0;at=skeleton.parents[at] {
        for joint in joints {if joint.bone==at {top=at;break}}
        if at==root {break}
    }
    return top
}
@(private)
multi_ik_reaches :: proc "contextless" (effector:Multi_IK_Effector) -> bool {return effector.reach.soft_distance!=0 || effector.reach.max_stretch!=0}
@(private)
multi_ik_joint :: proc "contextless" (joints:[]Multi_IK_Joint,bone:i32) -> (Multi_IK_Joint,bool) {
    for joint in joints {if joint.bone==bone {return joint,true}}
    return {},false
}
@(private)
multi_ik_joint_index :: proc "contextless" (joints:[]Multi_IK_Joint,bone:i32) -> i32 {
    for joint,i in joints {if joint.bone==bone {return i32(i)}}
    return -1
}
@(private)
multi_ik_parent_rotation :: proc "contextless" (skeleton:Skeleton,world:[]math.Transform,bone:i32,root_transform:math.Transform) -> math.Quat {
    parent:=skeleton.parents[bone]
    return world[parent].rotation if parent>=0 else root_transform.rotation
}
// The rotation of joint in its parent's space that turns its world rotation by turn, within its
// limits; clamped reports that the limits took some of it.
@(private)
multi_ik_turned :: proc "contextless" (skeleton:Skeleton,world:[]math.Transform,joint:Multi_IK_Joint,turn:math.Quat,root_transform:math.Transform) -> (rotation:math.Quat,clamped,ok:bool) {
    desired:=linalg.normalize0(conj(multi_ik_parent_rotation(skeleton,world,joint.bone,root_transform))*turn*world[joint.bone].rotation)
    if !multi_ik_limited(joint) {return desired,false,true}
    rotation,ok=joint_limit_axes(desired,skeleton.rest[joint.bone].rotation,joint.frame,joint.limits)
    return rotation,ok && math.quat_angle(rotation,desired)>1e-4,ok
}

// Rigid body representing one solved bone segment in world space.
@(private="file")
Multi_IK_Body :: struct {
    bone:i32,
    parent_body:i32, // -1 for the solver root body
    joint:i32,       // index into joints slice, -1 when bone is not a movable joint
    position:math.Vec3,
    rotation:math.Quat,
    bone_local:math.Vec3, // bone joint origin in body-local space
    pin_local_parent:math.Vec3, // joint socket on parent body in parent-local space
    pin_local_self:math.Vec3,   // joint socket on this body in body-local space
    initial_local_rot:math.Quat,
    inv_mass:f32,
    inertia_r2:f32,  // squared characteristic lever arm for scale-invariant angular compliance
    rot_stiffness:f32,
    pos_stiffness:f32,
    pos_locked:bool,
    rot_locked:bool,
    touched:bool,
}

@(private="file")
Multi_IK_Pin :: struct {
    body:i32,
    local_offset:math.Vec3,
    goal:math.Vec3,
    orig_pos:math.Vec3,
    weight:f32,
    is_root:bool,
}

// Safe unit direction and distance in f64 to avoid f32 overflow on extreme targets.
@(private="file")
multi_ik_safe_delta :: proc "contextless" (from,to:math.Vec3) -> (dir:math.Vec3,dist:f64,ok:bool) {
    dx,dy,dz:=f64(to.x)-f64(from.x),f64(to.y)-f64(from.y),f64(to.z)-f64(from.z)
    d2:=dx*dx+dy*dy+dz*dz
    if !(d2>0) || d2>1e300 {return}
    dist=cmath.sqrt(d2)
    if dist<=1e-12 {return}
    inv:=1.0/dist
    return {f32(dx*inv),f32(dy*inv),f32(dz*inv)},dist,true
}

// Applies a world-space angular displacement vector (radians) clamped to MULTI_IK_MAX_STEP_ANGLE.
@(private="file")
multi_ik_apply_omega :: #force_inline proc "contextless" (q:math.Quat,omega:math.Vec3) -> math.Quat {
    angle:=linalg.length(omega)
    if !(angle>1e-7) {return q}
    step:=min(angle,MULTI_IK_MAX_STEP_ANGLE)
    return linalg.normalize0(math.quat_axis_angle(omega/angle,step)*q)
}

// Pins the root body's bone position to root_pos (Fixed) or clamps it within max_translation.
@(private="file")
multi_ik_constrain_root :: proc "contextless" (body:^Multi_IK_Body,root_pos:math.Vec3,policy:Multi_IK_Root_Policy,max_translation:f32) {
    bone_pos:=body.position+math.quat_rotate(body.rotation,body.bone_local)
    if policy==.Fixed {
        body.position=root_pos-math.quat_rotate(body.rotation,body.bone_local)
        return
    }
    offset:=bone_pos-root_pos
    dist:=linalg.length(offset)
    if dist>max_translation {
        clamped:=offset*(max_translation/dist) if dist>1e-8 else math.Vec3{}
        body.position=root_pos+clamped-math.quat_rotate(body.rotation,body.bone_local)
    }
}

// Finds best-fit rigid rotation taking initial effector points to goal points via polar iteration.
@(private="file")
multi_ik_fit_rotation :: proc "contextless" (initial,current:[]math.Vec3,weights:[]f32,initial_c,current_c:math.Vec3) -> math.Quat {
    if len(initial)<2 {return 1}
    m0,m1,m2:math.Vec3
    for i in 0..<len(initial) {
        w:=weights[i]
        if w<=0 {continue}
        p,p_ok:=anim_unit(initial[i]-initial_c)
        q,q_ok:=anim_unit(current[i]-current_c)
        if !p_ok || !q_ok {continue}
        m0+=q*(w*p.x)
        m1+=q*(w*p.y)
        m2+=q*(w*p.z)
    }
    rot:=math.Quat(1)
    for _ in 0..<24 {
        r0:=math.quat_rotate(rot,{1,0,0})
        r1:=math.quat_rotate(rot,{0,1,0})
        r2:=math.quat_rotate(rot,{0,0,1})
        omega:=linalg.cross(r0,m0)+linalg.cross(r1,m1)+linalg.cross(r2,m2)
        denom:=abs(linalg.dot(r0,m0)+linalg.dot(r1,m1)+linalg.dot(r2,m2))+1e-6
        omega/=denom
        w:=linalg.length(omega)
        if w<1e-5 {break}
        rot=linalg.normalize0(math.quat_axis_angle(omega/w,w)*rot)
    }
    return rot
}

@(private="file")
multi_ik_body_of :: proc "contextless" (bodies:[]Multi_IK_Body,bone:i32) -> i32 {
    for &b,i in bodies {if b.bone==bone {return i32(i)}}
    return -1
}

// Enforces 3-axis joint limits or locked orientation between parent body A and child body B.
// When hard is true, B absorbs the full correction (root-to-leaf final projection).
@(private="file")
multi_ik_enforce_joint_limits :: proc "contextless" (skeleton:Skeleton,joints:[]Multi_IK_Joint,a,b:^Multi_IK_Body,hard:bool) -> bool {
    if b.joint<0 || b.rot_locked {
        target_b:=linalg.normalize0(a.rotation*b.initial_local_rot)
        if hard || a.rot_locked {
            b.rotation=target_b
            return true
        }
        // Locked child transfers rotational resistance onto its free parent.
        delta:=target_b*conj(b.rotation)
        if real(delta)<0 {delta=-delta}
        a.rotation=linalg.normalize0(conj(delta)*a.rotation)
        a.touched=true
        b.rotation=linalg.normalize0(a.rotation*b.initial_local_rot)
        return true
    }
    joint:=joints[b.joint]
    if !multi_ik_limited(joint) {return true}
    local_rot:=linalg.normalize0(conj(a.rotation)*b.rotation)
    clamped,ok:=joint_limit_axes(local_rot,skeleton.rest[b.bone].rotation,joint.frame,joint.limits)
    if !ok {return false}
    if math.quat_angle(clamped,local_rot)<=1e-6 {return true}
    if hard || a.rot_locked {
        b.rotation=linalg.normalize0(a.rotation*clamped)
        b.touched=true
        return true
    }
    // Split limit reaction between parent and child by angular compliance so hinges drive upstream joints.
    w_a:=(a.inv_mass/a.inertia_r2)*(1-a.rot_stiffness)
    w_b:=(b.inv_mass/b.inertia_r2)*(1-b.rot_stiffness)
    w_sum:=w_a+w_b
    share_a:=w_a/w_sum if w_sum>1e-12 else f32(0)
    target_b:=linalg.normalize0(a.rotation*clamped)
    delta:=target_b*conj(b.rotation)
    if real(delta)<0 {delta=-delta}
    if share_a>1e-5 {
        a.rotation=linalg.normalize0(math.quat_slerp(1,conj(delta),share_a)*a.rotation)
        a.touched=true
    }
    b.rotation=linalg.normalize0(a.rotation*clamped)
    b.touched=true
    return true
}

// hierarchy is that of skeleton's parents (pose_hierarchy_prepare): a rotated joint recomposes
// only its own branch. The residual of an effector is from its goal: its target, or where its
// reach softens the target to.
multi_ik :: proc "contextless" (skeleton:Skeleton,hierarchy:Pose_Hierarchy,local,world:[]math.Transform,joints:[]Multi_IK_Joint,effectors:[]Multi_IK_Effector,settings:Multi_IK,residuals:[]f32,root_transform:math.Transform=math.TRANSFORM_IDENTITY) -> (result:Multi_IK_Result,ok:bool) {
    if !skeleton_validate(skeleton) || len(local)!=len(skeleton.rest) || len(world)!=len(local) || settings.root<0 || int(settings.root)>=len(local) || settings.root_policy>max(Multi_IK_Root_Policy) || settings.iterations<1 || settings.iterations>256 || !anim_finite(settings.tolerance) || settings.tolerance<0 || !anim_finite(settings.relaxation) || settings.relaxation<=0 || settings.relaxation>1 || !anim_finite(settings.root_stiffness) || settings.root_stiffness<0 || settings.root_stiffness>1 || !anim_finite(settings.max_root_translation) || settings.max_root_translation<0 || len(effectors)==0 || len(residuals)!=len(effectors) {return}
    if !anim_finite(settings.angular_tolerance) || settings.angular_tolerance<0 || len(hierarchy.parents)!=len(local) || raw_data(hierarchy.parents)!=raw_data(skeleton.parents) || len(hierarchy.links)!=len(local) {return}
    for joint,i in joints {
        if joint.bone<0 || int(joint.bone)>=len(local) || !multi_ik_descendant(skeleton,joint.bone,settings.root) || !anim_finite(joint.stiffness) || joint.stiffness<0 || joint.stiffness>1 || !anim_finite(joint.mass) || joint.mass<0 || !anim_rotation_valid(joint.preferred) || !anim_finite(joint.preferred_weight) || joint.preferred_weight<0 || joint.preferred_weight>1 {return}
        for other in joints[:i] {if other.bone==joint.bone {return}}
        if !anim_rotation_valid(joint.frame) || !multi_ik_limits_valid(joint.limits) {return}
    }
    if len(effectors)>MULTI_IK_EFFECTORS {return}
    for effector in effectors {
        if effector.bone<0 || int(effector.bone)>=len(local) || !multi_ik_descendant(skeleton,effector.bone,settings.root) || !anim_vec3_valid(effector.position) || !anim_rotation_valid(effector.rotation) || !anim_finite(effector.position_weight) || effector.position_weight<0 || effector.position_weight>1 || !anim_finite(effector.rotation_weight) || effector.rotation_weight<0 || effector.rotation_weight>1 {return}
        if !anim_vec3_valid(effector.pole) || !anim_finite(effector.reach.soft_distance) || effector.reach.soft_distance<0 || !anim_finite(effector.reach.max_stretch) || effector.reach.max_stretch<0 {return}
    }
    if !pose_world(skeleton.parents,local,world,root_transform) {return}
    result.recomposed=len(local)

    // Where each effector hangs from and the position it solves for: its target, or where reach
    // softens it to, with the bones below the top stretched by the scale reach asks.
    tops:[MULTI_IK_EFFECTORS]i32
    goals:[MULTI_IK_EFFECTORS]math.Vec3
    stretched:=false
    for effector,i in effectors {
        tops[i],goals[i]=multi_ik_chain_root(skeleton,joints,effector.bone,settings.root),effector.position
        if !multi_ik_reaches(effector) {continue}
        top:=tops[i]
        if top<0 {return}
        length:f32
        for at:=effector.bone;at!=top;at=skeleton.parents[at] {length+=linalg.length(world[at].position-world[skeleton.parents[at]].position)}
        adjusted,scale,valid:=chain_reach(world[top].position,effector.position,length,effector.reach)
        if !valid {return}
        goals[i]=adjusted
        if scale==1 {continue}
        for at:=effector.bone;at!=top;at=skeleton.parents[at] {
            shared:=false
            for other,j in effectors[:i] {if multi_ik_reaches(other) && tops[j]>=0 && at!=tops[j] && multi_ik_descendant(skeleton,other.bone,at) && multi_ik_descendant(skeleton,at,tops[j]) {shared=true;break}}
            if !shared {local[at].position*=scale;stretched=true}
        }
    }
    if stretched {
        if !pose_world(skeleton.parents,local,world,root_transform) {return}
        result.recomposed+=len(local)
    }

    // A straight chain has no side to bend to: its joints turn a little toward its pole first.
    for effector,i in effectors {
        top:=tops[i]
        if !effector.use_pole || top<0 || skeleton.parents[effector.bone]==top {continue}
        origin:=world[top].position
        axis,axis_ok:=anim_unit(world[effector.bone].position-origin)
        if !axis_ok {continue}
        straight:=true
        for at:=skeleton.parents[effector.bone];at!=top;at=skeleton.parents[at] {
            delta:=world[at].position-origin
            if linalg.length(delta-axis*linalg.dot(delta,axis))>1e-5 {straight=false;break}
        }
        if !straight {continue}
        pole:=effector.pole-origin
        bend:=chain_direction(pole-axis*linalg.dot(pole,axis),anim_perpendicular(axis))
        hinge:=linalg.cross(axis,bend)
        for at:=skeleton.parents[effector.bone];at>=0;at=skeleton.parents[at] {
            if joint,found:=multi_ik_joint(joints,at);found {
                rotation,_,valid:=multi_ik_turned(skeleton,world,joint,math.quat_axis_angle(hinge,MULTI_IK_POLE_BEND*(1-joint.stiffness)),root_transform)
                if !valid {return}
                local[at].rotation=rotation
            }
            if at==top {break}
        }
        if !multi_ik_refresh(hierarchy,local,world,int(top),root_transform,&result.recomposed) {return}
    }

    // Build fixed-capacity rigid-body list for the active subtree, sorted root-to-leaf (ascending bone index).
    body_bones:[MULTI_IK_BODIES]i32
    body_count:=0
    add_body_bone :: proc "contextless" (list:^[MULTI_IK_BODIES]i32,count:^int,bone:i32) -> bool {
        for i in 0..<count^ {if list[i]==bone {return true}}
        if count^>=MULTI_IK_BODIES {return false}
        list[count^]=bone;count^+=1
        return true
    }
    if !add_body_bone(&body_bones,&body_count,settings.root) {return}
    for effector in effectors {
        at:=effector.bone if effector.bone==settings.root else skeleton.parents[effector.bone]
        for at>=0 {
            if !add_body_bone(&body_bones,&body_count,at) {return}
            if at==settings.root {break}
            at=skeleton.parents[at]
        }
    }
    // Insertion sort ascending by bone index: guaranteed root-to-leaf topological order.
    for i in 1..<body_count {
        key:=body_bones[i]
        j:=i-1
        for j>=0 && body_bones[j]>key {body_bones[j+1]=body_bones[j];j-=1}
        body_bones[j+1]=key
    }

    bodies:[MULTI_IK_BODIES]Multi_IK_Body
    root_world_pos:=world[settings.root].position
    root_parent_rot:=multi_ik_parent_rotation(skeleton,world,settings.root,root_transform)

    for i in 0..<body_count {
        bone:=body_bones[i]
        b:=&bodies[i]
        b.bone=bone
        b.parent_body=-1 if bone==settings.root else multi_ik_body_of(bodies[:i],skeleton.parents[bone])
        b.joint=multi_ik_joint_index(joints,bone)
        b.rotation=world[bone].rotation
        b.initial_local_rot=local[bone].rotation

        // Centroid and segment-length mass over active solved children (bodies + leaf effectors).
        centroid:=world[bone].position
        child_count:=f32(1)
        seg_mass:=f32(0)
        for j in i+1..<body_count {
            if skeleton.parents[body_bones[j]]==bone {
                p:=world[body_bones[j]].position
                centroid+=p
                seg_mass+=linalg.length(p-world[bone].position)
                child_count+=1
            }
        }
        for effector in effectors {
            if effector.bone!=bone && skeleton.parents[effector.bone]==bone {
                counted:=false
                for j in 0..<body_count {if body_bones[j]==effector.bone {counted=true;break}}
                if !counted {
                    p:=world[effector.bone].position
                    centroid+=p
                    seg_mass+=linalg.length(p-world[bone].position)
                    child_count+=1
                }
            }
        }
        centroid/=child_count
        b.position=centroid
        b.bone_local=math.quat_rotate(conj(b.rotation),world[bone].position-centroid)

        // Characteristic squared lever radius from body centroid to its joint sockets.
        r2_sum:=linalg.dot(b.bone_local,b.bone_local)
        r2_count:=f32(1)
        for j in i+1..<body_count {
            if skeleton.parents[body_bones[j]]==bone {
                d:=world[body_bones[j]].position-centroid
                r2_sum+=linalg.dot(d,d);r2_count+=1
            }
        }
        for effector in effectors {
            if effector.bone!=bone && skeleton.parents[effector.bone]==bone {
                d:=world[effector.bone].position-centroid
                r2_sum+=linalg.dot(d,d);r2_count+=1
            }
        }
        b.inertia_r2=max(r2_sum/r2_count,1e-4)

        mass:=seg_mass
        if b.joint>=0 {
            joint:=joints[b.joint]
            if joint.mass>0 {mass=joint.mass}
            b.rot_stiffness=joint.stiffness
            b.rot_locked=joint.stiffness>=1-1e-6 || multi_ik_all_locked(joint)
        } else {
            b.rot_stiffness=1
            b.rot_locked=true
        }
        b.inv_mass=1.0/max(mass,MULTI_IK_MIN_MASS)

        if bone==settings.root {
            if settings.root_policy==.Fixed {
                b.pos_locked=true
                b.pos_stiffness=1
            } else {
                b.pos_stiffness=settings.root_stiffness
                b.pos_locked=settings.root_stiffness>=1-1e-6 || settings.max_root_translation<=0
            }
        } else {
            // Internal body joints are pinned by parent-child joint constraints, not position-damped.
            b.pos_stiffness=0
            b.pos_locked=false
        }
    }

    // Precompute local joint pin points between each body and its parent body.
    for i in 1..<body_count {
        b:=&bodies[i]
        a:=&bodies[b.parent_body]
        pin_world:=world[b.bone].position
        b.pin_local_parent=math.quat_rotate(conj(a.rotation),pin_world-a.position)
        b.pin_local_self=math.quat_rotate(conj(b.rotation),pin_world-b.position)
    }

    // Build effector pins and clamp working pin goals to chain reach to stay well-conditioned on far targets.
    pins:[MULTI_IK_EFFECTORS]Multi_IK_Pin
    for effector,e in effectors {
        is_root:=effector.bone==settings.root
        host_bone:=settings.root if is_root else skeleton.parents[effector.bone]
        host_idx:=multi_ik_body_of(bodies[:body_count],host_bone)
        host:=&bodies[host_idx]
        orig:=world[effector.bone].position
        pin_goal:=goals[e]
        // Compute total bone chain length from root to effector.
        chain_len:f32
        for at:=effector.bone;at!=settings.root;at=skeleton.parents[at] {
            chain_len+=linalg.length(world[at].position-world[skeleton.parents[at]].position)
        }
        max_reach:=chain_len+(settings.max_root_translation if settings.root_policy==.Translate else 0)
        if max_reach>1e-5 {
            if dir,dist,valid:=multi_ik_safe_delta(root_world_pos,pin_goal);valid && dist>f64(max_reach*1.05) {
                pin_goal=root_world_pos+dir*(max_reach*1.05)
            }
        }
        pins[e]={
            body=host_idx,
            local_offset=math.quat_rotate(conj(host.rotation),orig-host.position),
            goal=pin_goal,
            orig_pos=orig,
            weight=effector.position_weight,
            is_root=is_root,
        }
    }

    // Root pre-pull: translate (and rigidly rotate when root is a free joint) the entire body tree
    // toward the best-fit effector centroid/orientation before running constraint iterations.
    if settings.root_policy==.Translate && settings.root_stiffness<1 && settings.max_root_translation>0 {
        init_pts:[MULTI_IK_EFFECTORS]math.Vec3
        goal_pts:[MULTI_IK_EFFECTORS]math.Vec3
        pt_weights:[MULTI_IK_EFFECTORS]f32
        init_c,goal_c:math.Vec3
        w_sum:f32
        n_pts:=0
        for e in 0..<len(effectors) {
            w:=pins[e].weight
            if w<=0 {continue}
            blended:=math.lerp(pins[e].orig_pos,pins[e].goal,w)
            init_pts[n_pts]=pins[e].orig_pos
            goal_pts[n_pts]=blended
            pt_weights[n_pts]=w
            init_c+=pins[e].orig_pos*w
            goal_c+=blended*w
            w_sum+=w
            n_pts+=1
        }
        if w_sum>0 {
            init_c/=w_sum
            goal_c/=w_sum
            alpha:=(1-settings.root_stiffness)*settings.relaxation
            delta_pos:=(goal_c-init_c)*alpha
            if dist:=linalg.length(delta_pos);dist>settings.max_root_translation {
                delta_pos*=settings.max_root_translation/dist
            }
            delta_rot:=math.Quat(1)
            root_body:=&bodies[0]
            if !root_body.rot_locked && n_pts>=2 {
                fit:=multi_ik_fit_rotation(init_pts[:n_pts],goal_pts[:n_pts],pt_weights[:n_pts],init_c,goal_c)
                rot_alpha:=alpha*(1-root_body.rot_stiffness)
                desired_world:=linalg.normalize0(math.quat_slerp(1,fit,rot_alpha)*root_body.rotation)
                desired_local:=linalg.normalize0(conj(root_parent_rot)*desired_world)
                if root_body.joint>=0 && multi_ik_limited(joints[root_body.joint]) {
                    clamped,valid:=joint_limit_axes(desired_local,skeleton.rest[settings.root].rotation,joints[root_body.joint].frame,joints[root_body.joint].limits)
                    if !valid {return result,false}
                    desired_world=linalg.normalize0(root_parent_rot*clamped)
                }
                delta_rot=linalg.normalize0(desired_world*conj(root_body.rotation))
                if math.quat_angle(delta_rot,1)>1e-6 {root_body.touched=true}
            }
            pivot:=root_world_pos
            new_pivot:=pivot+delta_pos
            for i in 0..<body_count {
                b:=&bodies[i]
                b.position=new_pivot+math.quat_rotate(delta_rot,b.position-pivot)
                b.rotation=linalg.normalize0(delta_rot*b.rotation)
            }
            multi_ik_constrain_root(&bodies[0],root_world_pos,settings.root_policy,settings.max_root_translation)
        }
    }

    // Chain pre-pull: align each effector's independent sub-chain (stopping at the nearest
    // branching sub-root) toward its goal before constraint iterations.
    body_children:[MULTI_IK_BODIES]i32
    for i in 1..<body_count {body_children[bodies[i].parent_body]+=1}
    for effector in effectors {
        if effector.bone!=settings.root && multi_ik_body_of(bodies[:body_count],effector.bone)<0 {
            if pi:=multi_ik_body_of(bodies[:body_count],skeleton.parents[effector.bone]);pi>=0 {body_children[pi]+=1}
        }
    }
    for effector,e in effectors {
        pin:=&pins[e]
        top:=tops[e]
        if pin.weight<=0 || pin.is_root || top<0 {continue}
        // Walk up from effector's parent and stop before crossing any branching sub-root.
        sub_root:=i32(-1)
        at:=skeleton.parents[effector.bone]
        for at>=0 {
            bi:=multi_ik_body_of(bodies[:body_count],at)
            if bi<0 {break}
            sub_root=at
            if at==top || at==settings.root || body_children[bi]>1 {break}
            at=skeleton.parents[at]
        }
        if sub_root<0 {continue}
        sub_idx:=multi_ik_body_of(bodies[:body_count],sub_root)
        if sub_idx<0 || (body_children[sub_idx]>1 && sub_root==skeleton.parents[effector.bone]) {continue}
        // Stop the pulled segment below a branching sub-root so shared ancestors are not overwritten.
        pull_top:=sub_root
        if body_children[sub_idx]>1 {
            pull_top=-1
            for cur:=skeleton.parents[effector.bone];cur>=0 && cur!=sub_root;cur=skeleton.parents[cur] {pull_top=cur}
            if pull_top<0 {continue}
        }
        top_idx:=multi_ik_body_of(bodies[:body_count],pull_top)
        if top_idx<0 {continue}
        chain_len:f32
        for cur:=effector.bone;cur!=pull_top;cur=skeleton.parents[cur] {
            chain_len+=linalg.length(world[cur].position-world[skeleton.parents[cur]].position)
        }
        if chain_len<=1e-5 {continue}
        top_b:=&bodies[top_idx]
        start:=top_b.position+math.quat_rotate(top_b.rotation,top_b.bone_local)
        host:=&bodies[pin.body]
        cur_eff:=host.position+math.quat_rotate(host.rotation,pin.local_offset)
        cur_dir,cur_ok:=anim_unit(cur_eff-start)
        new_dir,new_ok:=anim_unit(pin.goal-start)
        if !cur_ok || !new_ok {continue}
        alpha:=pin.weight*settings.relaxation
        chain_rot:=math.quat_slerp(1,anim_between(cur_dir,new_dir),alpha)
        cur_len:=linalg.length(cur_eff-start)
        new_len:=linalg.length(pin.goal-start)
        chain_delta:=new_dir*((new_len-cur_len)*alpha)
        dist_from_eff:f32
        child:=effector.bone
        for cur:=skeleton.parents[effector.bone];cur>=0;cur=skeleton.parents[cur] {
            dist_from_eff+=linalg.length(world[child].position-world[cur].position)
            if bi:=multi_ik_body_of(bodies[:body_count],cur);bi>=0 {
                b:=&bodies[bi]
                if !b.pos_locked {
                    strength:=math.saturate(1-dist_from_eff/chain_len)
                    b.position=start+math.quat_rotate(chain_rot,b.position-start)+chain_delta*strength
                }
                if !b.rot_locked {
                    rot_step:=math.quat_slerp(1,chain_rot,1-b.rot_stiffness)
                    b.rotation=linalg.normalize0(rot_step*b.rotation)
                    b.touched=true
                }
            }
            if cur==pull_top {break}
            child=cur
        }
    }

    // Reference inverse mass across movable bodies so pin rotation respects relative mass weighting.
    mean_inv_mass:f32
    inv_mass_count:=0
    for i in 0..<body_count {
        if !bodies[i].rot_locked {mean_inv_mass+=bodies[i].inv_mass;inv_mass_count+=1}
    }
    if inv_mass_count>0 {mean_inv_mass/=f32(inv_mass_count)} else {mean_inv_mass=1}

    has_preferred:=false
    for joint in joints {if joint.preferred_weight>0 {has_preferred=true;break}}

    // Track leaf effector local rotations separately (for effectors that have no child body of their own).
    leaf_rotations:[MULTI_IK_EFFECTORS]math.Quat
    leaf_touched:[MULTI_IK_EFFECTORS]bool
    for effector,e in effectors {leaf_rotations[e]=local[effector.bone].rotation}

    // Track leaf preferred joints (joints in `joints` that are not represented in `bodies`).
    leaf_pref_rot:[MULTI_IK_BODIES]math.Quat
    leaf_pref_bone:[MULTI_IK_BODIES]i32
    leaf_pref_joint:[MULTI_IK_BODIES]i32
    leaf_pref_count:=0
    if has_preferred {
        for joint,j in joints {
            if joint.preferred_weight<=0 {continue}
            if multi_ik_body_of(bodies[:body_count],joint.bone)<0 {
                if leaf_pref_count<MULTI_IK_BODIES {
                    leaf_pref_bone[leaf_pref_count]=joint.bone
                    leaf_pref_joint[leaf_pref_count]=i32(j)
                    leaf_pref_rot[leaf_pref_count]=local[joint.bone].rotation
                    leaf_pref_count+=1
                }
            }
        }
    }

    // Identify branching sub-roots (pelvis, chest) and their ancestors so limbs settle first on trees.
    is_core_body:[MULTI_IK_BODIES]bool
    has_branches:=false
    for i in 0..<body_count {
        if body_children[i]>1 {
            has_branches=true
            for cur:=i32(i);cur>=0;cur=bodies[cur].parent_body {is_core_body[cur]=true}
        }
    }
    sub_iters:=min(4,settings.iterations/4) if (has_branches && settings.iterations>=8) else 0

    // Main constraint iterations.
    pin_relax:=settings.relaxation
    over_relax:=0.8+0.5*settings.relaxation
    stretch_ramp:=f32(min(max(settings.iterations/4,1),8))
    for iteration in 0..<settings.iterations {
        sub_pass:=iteration<sub_iters
        stretch_alpha:=min(f32(1),f32(iteration+1)/stretch_ramp)
        if iteration==settings.iterations-1 {stretch_alpha=1}
        // 1. Soft preferred-rotation posture prior.
        if has_preferred {
            step_scale:=settings.relaxation/f32(settings.iterations)
            for i in 0..<body_count {
                b:=&bodies[i]
                if b.joint<0 || b.rot_locked {continue}
                joint:=joints[b.joint]
                if joint.preferred_weight<=0 {continue}
                parent_rot:=root_parent_rot if b.parent_body<0 else bodies[b.parent_body].rotation
                cur_local:=linalg.normalize0(conj(parent_rot)*b.rotation)
                next_local:=math.quat_slerp(cur_local,joint.preferred,joint.preferred_weight*step_scale)
                if multi_ik_limited(joint) {
                    clamped,valid:=joint_limit_axes(next_local,skeleton.rest[b.bone].rotation,joint.frame,joint.limits)
                    if !valid {return result,false}
                    next_local=clamped
                }
                b.rotation=linalg.normalize0(parent_rot*next_local)
                b.touched=true
                if b.parent_body>=0 {
                    a:=&bodies[b.parent_body]
                    b.position=a.position+math.quat_rotate(a.rotation,b.pin_local_parent)-math.quat_rotate(b.rotation,b.pin_local_self)
                } else {
                    multi_ik_constrain_root(b,root_world_pos,settings.root_policy,settings.max_root_translation)
                }
            }
            for k in 0..<leaf_pref_count {
                joint:=joints[leaf_pref_joint[k]]
                next_local:=math.quat_slerp(leaf_pref_rot[k],joint.preferred,joint.preferred_weight*step_scale)
                if multi_ik_limited(joint) {
                    clamped,valid:=joint_limit_axes(next_local,skeleton.rest[joint.bone].rotation,joint.frame,joint.limits)
                    if !valid {return result,false}
                    next_local=clamped
                }
                leaf_pref_rot[k]=next_local
                // Sync if this leaf joint is also an effector bone.
                for effector,e in effectors {if effector.bone==joint.bone {leaf_rotations[e]=next_local;leaf_touched[e]=true}}
            }
        }

        // 2. Effector pin constraints: pull effector attachment points toward goals.
        for e in 0..<len(effectors) {
            pin:=&pins[e]
            if pin.weight<=0 {continue}
            b:=&bodies[pin.body]
            r:=math.quat_rotate(b.rotation,pin.local_offset)
            pin_world:=b.position+r
            corr:=(pin.goal-pin_world)*pin.weight
            if pin.is_root {
                if !b.pos_locked {
                    b.position+=corr*(1-b.pos_stiffness)*pin_relax
                    multi_ik_constrain_root(b,root_world_pos,settings.root_policy,settings.max_root_translation)
                }
                continue
            }
            if !b.rot_locked {
                r_sq:=linalg.dot(r,r)
                if r_sq>1e-8 {
                    mass_share:=min(f32(1),b.inv_mass/max(mean_inv_mass,1e-6))
                    omega:=linalg.cross(r,corr)*(1-b.rot_stiffness)*mass_share*over_relax/max(r_sq,b.inertia_r2)
                    b.rotation=multi_ik_apply_omega(b.rotation,omega)
                    b.touched=true
                }
            }
            if !b.pos_locked {
                r_new:=math.quat_rotate(b.rotation,pin.local_offset)
                corr_pos:=(pin.goal-(b.position+r_new))*pin.weight
                b.position+=corr_pos*(1-b.pos_stiffness)*over_relax
            }
        }

        // 3. Leaf-to-root rigid-body joint constraints (mass + stiffness weighted + 3-axis limits).
        for i:=body_count-1;i>=1;i-=1 {
            b:=&bodies[i]
            a:=&bodies[b.parent_body]
            a_locked:=sub_pass && is_core_body[b.parent_body]
            b_locked:=sub_pass && is_core_body[i]
            if a_locked && b_locked {continue}
            r_a:=math.quat_rotate(a.rotation,b.pin_local_parent)
            r_b:=math.quat_rotate(b.rotation,b.pin_local_self)
            corr:=(b.position+r_b)-(a.position+r_a)
            dist:=linalg.length(corr)
            if dist>1e-7 {
                n:=corr/dist
                cross_a:=linalg.cross(r_a,n)
                cross_b:=linalg.cross(r_b,n)
                w_a_lin:=f32(0) if (a.pos_locked || a_locked) else a.inv_mass*(1-a.pos_stiffness)
                w_b_lin:=f32(0) if (b.pos_locked || b_locked) else b.inv_mass*(1-b.pos_stiffness)
                w_a_ang:=f32(0) if (a.rot_locked || a_locked) else (a.inv_mass/a.inertia_r2)*(1-a.rot_stiffness)
                w_b_ang:=f32(0) if (b.rot_locked || b_locked) else (b.inv_mass/b.inertia_r2)*(1-b.rot_stiffness)
                w_total:=w_a_lin+w_b_lin+w_a_ang*linalg.dot(cross_a,cross_a)+w_b_ang*linalg.dot(cross_b,cross_b)
                if w_total>1e-12 {
                    impulse:=n*(dist/w_total)
                    if w_a_ang>0 {
                        a.rotation=multi_ik_apply_omega(a.rotation,linalg.cross(r_a,impulse)*w_a_ang)
                        a.touched=true
                    }
                    if w_b_ang>0 {
                        b.rotation=multi_ik_apply_omega(b.rotation,-linalg.cross(r_b,impulse)*w_b_ang)
                        b.touched=true
                    }
                    if w_a_lin>0 {a.position+=impulse*w_a_lin}
                    if w_b_lin>0 {b.position-=impulse*w_b_lin}
                }
            }
            if !multi_ik_enforce_joint_limits(skeleton,joints,a,b,a_locked) {return result,false}
            if a.parent_body<0 && !a_locked {
                if !a.rot_locked && a.joint>=0 && multi_ik_limited(joints[a.joint]) {
                    local_rot:=linalg.normalize0(conj(root_parent_rot)*a.rotation)
                    clamped,valid:=joint_limit_axes(local_rot,skeleton.rest[a.bone].rotation,joints[a.joint].frame,joints[a.joint].limits)
                    if !valid {return result,false}
                    a.rotation=linalg.normalize0(root_parent_rot*clamped)
                }
                multi_ik_constrain_root(a,root_world_pos,settings.root_policy,settings.max_root_translation)
            }
        }

        // 4. Root-to-leaf exact limit projection and stretch removal so bone lengths stay invariant.
        {
            root_b:=&bodies[0]
            if !root_b.rot_locked && root_b.joint>=0 && multi_ik_limited(joints[root_b.joint]) {
                local_rot:=linalg.normalize0(conj(root_parent_rot)*root_b.rotation)
                clamped,valid:=joint_limit_axes(local_rot,skeleton.rest[root_b.bone].rotation,joints[root_b.joint].frame,joints[root_b.joint].limits)
                if !valid {return result,false}
                root_b.rotation=linalg.normalize0(root_parent_rot*clamped)
            }
            multi_ik_constrain_root(root_b,root_world_pos,settings.root_policy,settings.max_root_translation)
        }
        for i in 1..<body_count {
            b:=&bodies[i]
            a:=&bodies[b.parent_body]
            if !multi_ik_enforce_joint_limits(skeleton,joints,a,b,stretch_alpha>=1) {return result,false}
            pin_a:=a.position+math.quat_rotate(a.rotation,b.pin_local_parent)
            pin_b:=b.position+math.quat_rotate(b.rotation,b.pin_local_self)
            b.position-=(pin_b-pin_a)*stretch_alpha
        }

        // 5. Pole alignment: twist each pole-guided chain about its top-to-effector axis when limits allow.
        for effector,e in effectors {
            top:=tops[e]
            if !effector.use_pole || top<0 {continue}
            top_idx:=multi_ik_body_of(bodies[:body_count],top)
            if top_idx<0 {continue}
            top_b:=&bodies[top_idx]
            if top_b.rot_locked || top_b.joint<0 {continue}
            origin:=top_b.position+math.quat_rotate(top_b.rotation,top_b.bone_local)
            pin:=&pins[e]
            host:=&bodies[pin.body]
            eff_pos:=host.position+math.quat_rotate(host.rotation,pin.local_offset)
            axis,axis_ok:=anim_unit(eff_pos-origin)
            if !axis_ok {continue}
            middle:math.Vec3
            for at:=skeleton.parents[effector.bone];at!=top;at=skeleton.parents[at] {
                if bi:=multi_ik_body_of(bodies[:body_count],at);bi>=0 {
                    mb:=&bodies[bi]
                    middle+=mb.position+math.quat_rotate(mb.rotation,mb.bone_local)-origin
                }
            }
            pole:=effector.pole-origin
            a_dir,a_ok:=anim_unit(middle-axis*linalg.dot(middle,axis))
            b_dir,b_ok:=anim_unit(pole-axis*linalg.dot(pole,axis))
            if !a_ok || !b_ok {continue}
            angle:=cmath.atan2(linalg.dot(axis,linalg.cross(a_dir,b_dir)),linalg.dot(a_dir,b_dir))*settings.relaxation*(1-top_b.rot_stiffness)
            if abs(angle)<=1e-5 {continue}
            turn:=math.quat_axis_angle(axis,angle)
            parent_rot:=root_parent_rot if top_b.parent_body<0 else bodies[top_b.parent_body].rotation
            desired_local:=linalg.normalize0(conj(parent_rot)*turn*top_b.rotation)
            joint:=joints[top_b.joint]
            clamped:=false
            if multi_ik_limited(joint) {
                lim,valid:=joint_limit_axes(desired_local,skeleton.rest[top].rotation,joint.frame,joint.limits)
                if !valid {return result,false}
                clamped=math.quat_angle(lim,desired_local)>1e-4
            }
            if !clamped {
                // Rotate top body and all its descendant bodies rigidly around origin.
                top_b.rotation=linalg.normalize0(turn*top_b.rotation)
                top_b.position=origin+math.quat_rotate(turn,top_b.position-origin)
                top_b.touched=true
                for k:=top_idx+1;k<i32(body_count);k+=1 {
                    if multi_ik_descendant(skeleton,bodies[k].bone,top) {
                        bodies[k].rotation=linalg.normalize0(turn*bodies[k].rotation)
                        bodies[k].position=origin+math.quat_rotate(turn,bodies[k].position-origin)
                    }
                }
            }
        }

        // 6. Effector orientation goals (body effectors and leaf effectors).
        for effector,e in effectors {
            if effector.rotation_weight<=0 {continue}
            if bi:=multi_ik_body_of(bodies[:body_count],effector.bone);bi>=0 {
                b:=&bodies[bi]
                parent_rot:=root_parent_rot if b.parent_body<0 else bodies[b.parent_body].rotation
                desired:=linalg.normalize0(conj(parent_rot)*effector.rotation)
                stiffness:=f32(0)
                if b.joint>=0 {
                    joint:=joints[b.joint]
                    stiffness=joint.stiffness
                    if multi_ik_limited(joint) {
                        lim,valid:=joint_limit_axes(desired,skeleton.rest[b.bone].rotation,joint.frame,joint.limits)
                        if !valid {return result,false}
                        desired=lim
                    }
                }
                alpha:=effector.rotation_weight*settings.relaxation*(1-stiffness)
                if alpha>0 {
                    cur_local:=linalg.normalize0(conj(parent_rot)*b.rotation)
                    next_local:=math.quat_slerp(cur_local,desired,alpha)
                    b.rotation=linalg.normalize0(parent_rot*next_local)
                    b.touched=true
                    if b.parent_body>=0 {
                        a:=&bodies[b.parent_body]
                        b.position=a.position+math.quat_rotate(a.rotation,b.pin_local_parent)-math.quat_rotate(b.rotation,b.pin_local_self)
                    } else {
                        multi_ik_constrain_root(b,root_world_pos,settings.root_policy,settings.max_root_translation)
                    }
                }
            } else {
                host:=&bodies[pins[e].body]
                desired:=linalg.normalize0(conj(host.rotation)*effector.rotation)
                stiffness:=f32(0)
                if j_idx:=multi_ik_joint_index(joints,effector.bone);j_idx>=0 {
                    joint:=joints[j_idx]
                    stiffness=joint.stiffness
                    if multi_ik_limited(joint) {
                        lim,valid:=joint_limit_axes(desired,skeleton.rest[effector.bone].rotation,joint.frame,joint.limits)
                        if !valid {return result,false}
                        desired=lim
                    }
                }
                alpha:=effector.rotation_weight*settings.relaxation*(1-stiffness)
                if alpha>0 {
                    leaf_rotations[e]=math.quat_slerp(leaf_rotations[e],desired,alpha)
                    leaf_touched[e]=true
                }
            }
        }

        // 7. Evaluate residuals directly in body space for early convergence without full FK refresh.
        result.residual,result.angular_error=0,0
        for effector,e in effectors {
            pin:=&pins[e]
            host:=&bodies[pin.body]
            eff_pos:=host.position+math.quat_rotate(host.rotation,pin.local_offset)
            eff_rot:=host.rotation
            if bi:=multi_ik_body_of(bodies[:body_count],effector.bone);bi>=0 {
                eff_rot=bodies[bi].rotation
            } else {
                eff_rot=linalg.normalize0(host.rotation*leaf_rotations[e])
            }
            positional:=linalg.length(eff_pos-goals[e])*effector.position_weight
            rotational:=math.quat_angle(eff_rot,effector.rotation)
            residuals[e]=positional
            if !anim_finite(residuals[e]) {return result,false}
            result.residual=max(result.residual,residuals[e])
            result.angular_error=max(result.angular_error,rotational*effector.rotation_weight)
        }
        result.iterations=iteration+1
        result.reached=result.residual<=settings.tolerance && result.angular_error<=settings.angular_tolerance
        if result.reached && stretch_alpha>=1 {break}
    }

    // Write back local transforms from solved rigid bodies (root-to-leaf).
    if settings.root_policy==.Translate {
        root_b:=&bodies[0]
        solved_root:=root_b.position+math.quat_rotate(root_b.rotation,root_b.bone_local)
        offset:=solved_root-root_world_pos
        if linalg.length(offset)>1e-7 {
            parent:=skeleton.parents[settings.root]
            parent_pose:=world[parent] if parent>=0 else root_transform
            local[settings.root].position+=math.transform_inverse_vector(parent_pose,offset)
        }
    }
    for i in 0..<body_count {
        b:=&bodies[i]
        if !b.touched {continue}
        parent_rot:=root_parent_rot if b.parent_body<0 else bodies[b.parent_body].rotation
        local[b.bone].rotation=linalg.normalize0(conj(parent_rot)*b.rotation)
    }
    for k in 0..<leaf_pref_count {
        local[leaf_pref_bone[k]].rotation=leaf_pref_rot[k]
    }
    for effector,e in effectors {
        if leaf_touched[e] {local[effector.bone].rotation=leaf_rotations[e]}
    }

    // Single branch refresh from solver root updates world transforms for exact residuals.
    if !multi_ik_refresh(hierarchy,local,world,int(settings.root),root_transform,&result.recomposed) {return result,false}

    result.residual,result.angular_error=0,0
    for effector,e in effectors {
        positional:=linalg.length(world[effector.bone].position-goals[e])*effector.position_weight
        rotational:=math.quat_angle(world[effector.bone].rotation,effector.rotation)
        residuals[e]=positional
        if !anim_finite(residuals[e]) {return result,false}
        result.residual=max(result.residual,residuals[e])
        result.angular_error=max(result.angular_error,rotational*effector.rotation_weight)
    }
    result.reached=result.residual<=settings.tolerance && result.angular_error<=settings.angular_tolerance
    return result,true
}
