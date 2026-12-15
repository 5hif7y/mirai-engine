package anim

import "core:mem"
import cmath "core:math"
import "core:math/linalg"
import "mirai:core"
import "mirai:engine/volume"
import lib "mirai:std/anim"
import mm "mirai:std/math"

DYNAMICS_ROOTS :: 32
DYNAMICS_TIPS :: 64
DYNAMICS_EXCLUSIONS :: 64
DYNAMICS_COLLIDERS :: 256

Bone_Dynamics_Definition :: struct {
    name:[64]u8 `mirai:"text"`,
    settings:lib.Dynamics_Settings `mirai:"optional"`,
    weight:f32 `mirai:"optional,min=0,max=1"`,
    enabled:bool `mirai:"optional"`,
}

Bone_Dynamics :: struct {
    using definition:Bone_Dynamics_Definition,
    roots,tips,excluded:[]Bone_Ref,
}
BONE_DYNAMICS_DEFAULT :: Bone_Dynamics{
    definition={settings=lib.DYNAMICS_SETTINGS_DEFAULT,weight=1,enabled=true},
}

Bone_Dynamics_Collider :: struct {
    name:[64]u8 `mirai:"text"`,
    bone:Bone_Ref,
    kind:lib.Dynamics_Collider_Kind,
    offset:mm.Vec3 `mirai:"optional"`,
    rotation:mm.Quat `mirai:"optional"`, // local +Y is the capsule axis or outward plane normal
    radius,half_length:f32 `mirai:"optional,min=0,unit=m"`,
}
BONE_DYNAMICS_COLLIDER_DEFAULT :: Bone_Dynamics_Collider{rotation=1}

Dynamics_Environment :: struct {
    winds:^core.Table(volume.Wind,.Read),
    zones:volume.Where,
    query:core.World_Query,
    time:f64,
}

@(private)
Dynamics_Node :: struct {
    bone,child:i32,
    dummy:mm.Vec3,
    grade:lib.Dynamics_Grade,
    point:lib.Dynamics_Point,
    medium:lib.Dynamics_Medium,
    rotation:mm.Quat,
}
@(private)
Dynamics_Binding :: struct {
    using binding:Rig_Binding,
    nodes,followers:int,
    previous:mm.Transform,
    active:bool,
    error:Dynamics_Bind_Error,
}
@(private)
Dynamics_Colliders :: struct {
    using binding:Rig_Binding,
    valid:bool,
}

@(private)
dynamics_profile_check :: proc(profile:Pose_Profile) -> bool {
    if len(profile.dynamics)>POSE_CONSTRAINTS ||
        len(profile.dynamics_colliders)>DYNAMICS_COLLIDERS {return false}
    for &config,i in profile.dynamics {
        if !dynamics_definition_valid(&config) {return false}
        for &other in profile.dynamics[:i] {if config.name==other.name {return false}}
    }
    for &collider,i in profile.dynamics_colliders {
        hash,ok:=bone_ref_hash(collider.bone)
        if !ok || hash==0 || !rig_named_valid(collider.name[:]) ||
            !profile_vector(collider.offset) || !profile_rotation(collider.rotation) ||
            collider.kind>max(lib.Dynamics_Collider_Kind) ||
            !finite(collider.radius) || collider.radius<0 ||
            !finite(collider.half_length) || collider.half_length<0 {return false}
        for &other in profile.dynamics_colliders[:i] {if collider.name==other.name {return false}}
    }
    return true
}

@(private)
dynamics_definition_valid :: proc(config:^Bone_Dynamics) -> bool {
    if !rig_named_valid(config.name[:]) || !profile_weight(config.weight) ||
        len(config.roots)==0 || len(config.roots)>DYNAMICS_ROOTS ||
        len(config.tips)>DYNAMICS_TIPS || len(config.excluded)>DYNAMICS_EXCLUSIONS {return false}
    for list in ([3][]Bone_Ref{config.roots,config.tips,config.excluded}) {
        for ref,i in list {
            hash,ok:=bone_ref_hash(ref)
            if !ok || hash==0 {return false}
            for other in list[:i] {if other==ref {return false}}
        }
    }
    s:=config.settings
    return lib.dynamics_grade_valid(s.root) && lib.dynamics_grade_valid(s.tip) &&
        profile_vector(s.gravity) && profile_vector(s.force) &&
        profile_weight(s.world_damping_location) && profile_weight(s.world_damping_rotation) &&
        finite(s.teleport_distance) && s.teleport_distance>=0 &&
        finite(s.dummy_bone_length) && s.dummy_bone_length>=0 && finite(s.max_step) && s.max_step>0 &&
        finite(s.cone_limit_deg) && s.cone_limit_deg>=0 && s.cone_limit_deg<=180
}

@(private)
Dynamics_Bind_Error :: enum {None,Bones,Memory}

@(private)
dynamics_bind :: proc(runtime:^Modifier_Runtime,state:^Playing,binding:^Dynamics_Binding,config:^Bone_Dynamics,
    allocator:mem.Allocator) -> Dynamics_Bind_Error {
    if !dynamics_definition_valid(config) {return .Bones}
    skeleton:=playing_skeleton(state)
    if !lib.skeleton_validate(skeleton) {return .Bones}
    Mark :: struct {root,tip,excluded,under,selected,affected:bool,depth,height:int,child:i32}
    marks,e:=make([]Mark,len(skeleton.parents),allocator)
    if e!=nil {return .Memory}
    defer delete(marks,allocator)
    for refs,role in ([3][]Bone_Ref{config.roots,config.tips,config.excluded}) {
        for ref in refs {
            bone:=bone_resolve(state,ref)
            if bone<0 || bone>=len(marks) {return .Bones}
            mark:=&marks[bone]
            switch role {
            case 0: mark.root=true
            case 1: mark.tip=true
            case 2: mark.excluded=true
            }
        }
    }
    for parent,bone in skeleton.parents {
        mark:=&marks[bone]
        mark.child=-1
        if parent>=0 && marks[parent].excluded {mark.excluded=true}
        mark.under=!mark.excluded && (mark.root || parent>=0 && marks[parent].under)
        if (mark.root || mark.tip) && !mark.under {return .Bones}
        if parent>=0 && marks[parent].under {mark.root=false}
        mark.selected=mark.under && (len(config.tips)==0 || mark.tip)
    }
    #reverse for parent,bone in skeleton.parents {
        mark:=&marks[bone]
        if !mark.selected || mark.root || parent<0 {continue}
        above:=&marks[parent]
        above.selected=true
        above.height=max(above.height,mark.height+1)
        length:=linalg.dot(skeleton.rest[bone].position,skeleton.rest[bone].position)
        if length>1e-12 && (above.child<0 ||
            length>linalg.dot(skeleton.rest[above.child].position,skeleton.rest[above.child].position)) {
            above.child=i32(bone)
        }
    }
    count,followers:=0,0
    for parent,bone in skeleton.parents {
        mark:=&marks[bone]
        if mark.root && !mark.selected {return .Bones}
        mark.affected=mark.selected || parent>=0 && marks[parent].affected
        if mark.selected {
            if !mark.root && parent>=0 {mark.depth=marks[parent].depth+1}
            count+=1
        } else if mark.affected {followers+=1}
    }
    if !core.pool_resize(&runtime.nodes,&binding.nodes,count) ||
        !core.pool_resize(&runtime.followers,&binding.followers,followers) {return .Memory}
    nodes:=core.pool_items(&runtime.nodes,binding.nodes)
    sides:=core.pool_items(&runtime.followers,binding.followers)
    at,side:=0,0
    for mark,bone in marks {
        if mark.selected {
            node:=Dynamics_Node{bone=i32(bone),child=mark.child}
            fraction:=f32(mark.depth)/f32(mark.depth+mark.height) if mark.depth+mark.height>0 else 1
            node.grade=lib.dynamics_grade_at(config.settings.root,config.settings.tip,fraction)
            if mark.child<0 {
                rest:=skeleton.rest[bone]
                axis:=linalg.normalize0(mm.quat_rotate(conj(rest.rotation),rest.position))
                if axis=={} {axis={0,1,0}}
                node.dummy=axis*config.settings.dummy_bone_length
            }
            nodes[at]=node
            at+=1
        } else if mark.affected {
            sides[side]=i32(bone)
            side+=1
        }
    }
    binding.active=false
    return .None
}

@(private)
dynamics_colliders_sample :: proc(binding:^Dynamics_Colliders,bones:[]i32,state:^Playing,
    source:[]Bone_Dynamics_Collider,out:[]lib.Dynamics_Collider) -> bool {
    if !rig_binding_current(binding,state) {
        binding.valid=len(source)==len(bones)
        if binding.valid {
            for &collider,i in source {
                bones[i]=i32(bone_resolve(state,collider.bone))
                binding.valid &&=bones[i]>=0
            }
        }
        rig_binding_publish(binding,state,.Bone_Dynamics)
    }
    if !binding.valid || len(source)!=len(bones) || len(out)!=len(bones) {return false}
    world:=playing_pose(state,.World)
    for &shape,i in out {
        config:=&source[i]
        parent:=world[bones[i]]
        scale:=mm.Vec3{abs(parent.scale.x),abs(parent.scale.y),abs(parent.scale.z)}
        direction:=mm.quat_rotate(config.rotation,{0,1,0})
        axis:=mm.transform_vector(parent,direction)
        if config.kind==.Plane {
            if scale.x==0 || scale.y==0 || scale.z==0 {return false}
            axis=mm.quat_rotate(parent.rotation,direction/parent.scale)
        }
        radius_scale:=min(scale.x,scale.y,scale.z) if config.kind==.Inside_Sphere else
            max(scale.x,scale.y,scale.z)
        shape={
            kind=config.kind,position=mm.transform_point(parent,config.offset),
            axis=linalg.normalize0(axis),radius=config.radius*radius_scale,
            half_length=config.half_length*linalg.length(axis),
        }
        if !lib.dynamics_collider_valid(shape) {return false}
    }
    return true
}

@(private)
dynamics_medium_at :: proc(environment:Dynamics_Environment,point:mm.Vec3) -> lib.Dynamics_Medium {
    query:=environment.query
    if query.fluid!=nil {
        sample,ok:=query.fluid(query.user,point)
        if ok && sample.density>0 {return {density=sample.density,current=sample.current}}
    }
    wind:=volume.wind_at(environment.winds,environment.zones,point)
    if wind.xyz=={} {return {}}
    phase:=f32(environment.time*f64(wind.w)*2*mm.PI)+linalg.dot(point,mm.Vec3{.7,.3,1.1})
    gust:=cmath.sin(phase)*.15
    return {wind=wind.xyz*(1+gust)+mm.Vec3{cmath.sin(phase+.9),0,cmath.sin(phase+2.1)}*(linalg.length(wind.xyz)*.06)}
}

@(private)
dynamics_tip :: proc "contextless" (node:^Dynamics_Node,local:[]mm.Transform) -> mm.Vec3 {
    return local[node.child].position if node.child>=0 else node.dummy
}

@(private)
dynamics_solve :: proc(runtime:^Modifier_Runtime,state:^Playing,binding:^Dynamics_Binding,config:lib.Dynamics_Settings,
    colliders:[]lib.Dynamics_Collider,root_transform:mm.Transform,environment:Dynamics_Environment,
    force:mm.Vec3,weight,dt:f32) -> (residual:f32,steps:int,ok:bool) {
    local,world:=playing_pose(state,.Local),playing_pose(state,.World)
    parents:=playing_topology(state).parents
    nodes:=core.pool_items(&runtime.nodes,binding.nodes)
    actor:=world[0]
    substeps:=cmath.ceil(dt/config.max_step)
    if !finite(substeps) || substeps>256 {binding.active=false;return}
    reset:=!binding.active ||
        linalg.length(actor.position-binding.previous.position)>config.teleport_distance
    steps=1 if reset else max(1,int(substeps))
    step:=dt/f32(steps)
    if !reset {
        for &node in nodes {
            node.point=lib.dynamics_transport(node.point,binding.previous,actor,
                config.world_damping_location,config.world_damping_rotation)
            position:=mm.transform_point(world[node.bone],dynamics_tip(&node,local))
            node.medium=dynamics_medium_at(environment,position)
        }
    }
    for _ in 0..<steps {
        residual=0
        for &node in nodes {
            bone:=node.bone
            parent:=parents[bone]
            basis:=world[parent] if parent>=0 else root_transform
            posed:=mm.transform_compose(basis,local[bone])
            animated:=mm.transform_point(posed,dynamics_tip(&node,local))
            swing,gap,solved:=lib.dynamics_point_step(&node.point,posed.position,animated,
                config.gravity,force,node.medium,node.grade,colliders,step,reset,config.cone_limit_deg)
            if !solved {
                // The pose stays coherent even if a numerical failure interrupts a pass.
                for entry in nodes {
                    p:=parents[entry.bone]
                    basis:=world[p] if p>=0 else root_transform
                    world[entry.bone]=mm.transform_compose(basis,local[entry.bone])
                }
                binding.active=false
                return
            }
            residual=max(residual,gap)
            swing=mm.quat_slerp(1,swing,weight)
            node.rotation=local[bone].rotation
            if swing!=1 {
                node.rotation=linalg.normalize0(conj(basis.rotation)*swing*posed.rotation)
                posed.rotation=basis.rotation*node.rotation
            }
            world[bone]=posed
        }
    }
    for node in nodes {local[node.bone].rotation=node.rotation}
    for bone in core.pool_items(&runtime.followers,binding.followers) {
        world[bone]=mm.transform_compose(world[parents[bone]],local[bone])
    }
    binding.active=true
    binding.previous=actor
    return residual,steps,true
}

@(private)
dynamics_apply :: proc(state:^Playing,runtime:^Modifier_Runtime,rig:Modifier_View,pose:Pose_Profile,
    inputs:Constraint_Inputs,root_transform:mm.Transform,dt:f32) -> bool {
    if len(pose.dynamics)==0 {return true}
    sampled,colliders_ok:bool
    colliders:[DYNAMICS_COLLIDERS]lib.Dynamics_Collider
    valid:=true
    for &config,slot in pose.dynamics {
        binding:=&rig.dynamics_states[slot]
        binding.diagnostic={rig=state.entity,kind=.Bone_Dynamics}
        weight,enabled:=modifier_weight(&modifier_states(rig,.Bone_Dynamics)[slot],runtime.time)
        if !enabled || weight<=0 || state.lod.plain {binding.active=false;continue}
        if !rig_binding_current(binding,state) {
            binding.error=dynamics_bind(runtime,state,binding,&config,runtime.dynamics_states.values.allocator)
            if binding.error!=.Memory {rig_binding_publish(binding,state,.Bone_Dynamics)}
        }
        if binding.error!=.None {
            if binding.error==.Memory {memory_problem(inputs.problems,state.entity,"its bone dynamics")}
            else {dynamics_bind_problem(inputs.problems,state.entity,&config)}
            valid=false
            continue
        }
        if !sampled {
            colliders_ok=len(pose.dynamics_colliders)<=len(colliders) &&
                dynamics_colliders_sample(&rig.dynamics_colliders,rig.collider_bones,state,pose.dynamics_colliders,
                    colliders[:len(pose.dynamics_colliders)])
            sampled=true
        }
        if !colliders_ok {
            dynamics_bind_problem(inputs.problems,state.entity,&config)
            binding.active=false
            valid=false
            continue
        }
        shapes:=colliders[:len(pose.dynamics_colliders)]
        force:=config.settings.force
        if override:=modifier_override(rig,.Bone_Dynamics,slot);override!=nil {force=override.position}
        residual,steps,solved:=dynamics_solve(runtime,state,binding,config.settings,shapes,root_transform,
            inputs.dynamics,force,weight,dt)
        binding.diagnostic.residual,binding.diagnostic.iterations=residual,steps
        binding.diagnostic.valid,binding.diagnostic.reached=solved,solved && residual<=.001
        if !solved {rig_problem(inputs.problems,state.entity,.Bone_Dynamics,&config,.Solve)}
        valid &&=solved
    }
    return valid
}

@(private)
dynamics_bind_problem :: proc(problems:^core.Problems,entity:core.Entity,config:^Bone_Dynamics) {
    core.report(problems,entity,"animation.rig_bind",
        "Bone Dynamics '%s' cannot bind its roots, tips, exclusions or colliders to the skeleton",
        modifier_operation_name(config))
}
