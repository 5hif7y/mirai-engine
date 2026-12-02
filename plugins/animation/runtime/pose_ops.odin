package anim

import "core:math/linalg"
import "mirai:core"
import lib "mirai:std/anim"
import mm "mirai:std/math"

Pose_Op_Kind :: enum u8 {Additive,Override,Aim}
Pose_Op_Space :: enum u8 {Local,Model}
Pose_Op_Channel :: enum u8 {Translation,Rotation}
Pose_Op_Channels :: bit_set[Pose_Op_Channel;u8]

// Local channels are relative to the parent. Additive turns are in the axes of the bone in
// Local and of the rig in Model. Aim uses translation as a target point and forward as the axis
// in the bone to aim. Model space starts at the rig entity, bone 0.
Pose_Op :: struct {
    bone:i32,
    kind:Pose_Op_Kind,
    space:Pose_Op_Space,
    channels:Pose_Op_Channels,
    translation,forward:mm.Vec3,
    rotation:mm.Quat,
    weight:f32,
}

// Applies ops in caller order, including successive edits of the same bone. Call from a
// fixed react step after animation_constraints and before animation_place, with the revision
// from animation_bone_bind. A rig skipped by its LOD needs Pose_Read. The rig entity itself
// is excluded. False reports a rejected op. A malformed batch is rejected before it edits.
rig_pose_ops :: proc(playback:^Playback,poses:^Rig_Poses,rig:core.Entity,revision:u64,
    ops:[]Pose_Op,problems:^core.Problems) -> bool {
    state,pose:=rig_pose_edit(playback,poses,rig,revision,problems)
    if state==nil {return false}
    topology:=playing_topology(state)
    hierarchy:=lib.Pose_Hierarchy{topology.parents[:],topology.links[:]}
    local,world:=playing_pose(state,.Local),state.world
    for op in ops {
        if op.bone<=0 || int(op.bone)>=len(local) || !pose_op_valid(op) {
            core.report(problems,rig,"animation.pose_op","a pose operation needs a valid bone, transform, and weight")
            return false
        }
    }
    applied:=true
    for op in ops {
        if op.weight==0 {continue}
        if !pose_op_apply(op,hierarchy,local,world,pose.parent) {
            core.report(problems,rig,"animation.pose_op_space",
                "pose operation on bone %d could not resolve its space or aim",op.bone)
            applied=false
        }
    }
    state.held=false
    return applied
}

@(private)
pose_op_valid :: proc "contextless" (op:Pose_Op) -> bool {
    if op.kind>max(Pose_Op_Kind) || op.space>max(Pose_Op_Space) ||
        !profile_weight(op.weight) {return false}
    if op.kind==.Aim {
        length2:=linalg.dot(op.forward,op.forward)
        if op.channels!={} || !(length2>1e-14) || !finite(length2) {return false}
    } else if op.channels=={} || op.channels-(Pose_Op_Channels{.Translation,.Rotation})!={} {
        return false
    }
    if .Rotation in op.channels && !(abs(linalg.dot(op.rotation,op.rotation)-1)<.002) {return false}
    if op.kind==.Aim || .Translation in op.channels {
        for value in op.translation {if !finite(value) {return false}}
    }
    return true
}

@(private)
pose_op_apply :: proc "contextless" (op:Pose_Op,hierarchy:lib.Pose_Hierarchy,
    local,world:[]mm.Transform,root:mm.Transform) -> bool {
    bone:=op.bone
    before:=local[bone]
    value:=before
    if op.space==.Model {
        current,ok:=mm.transform_relative(world[bone],world[0])
        if !ok {return false}
        value=current
    }
    if op.kind==.Aim {
        aimed,ok:=lib.look_at(value.rotation,op.forward,op.translation-value.position,mm.PI,op.weight)
        if !ok {return false}
        value.rotation=aimed
    } else {
        if .Translation in op.channels {
            wanted:=value.position+op.translation if op.kind==.Additive else op.translation
            value.position=mm.lerp(value.position,wanted,op.weight)
        }
        if .Rotation in op.channels {
            wanted:=op.rotation
            if op.kind==.Additive {
                wanted=value.rotation*op.rotation if op.space==.Local else op.rotation*value.rotation
            }
            value.rotation=mm.quat_slerp(value.rotation,wanted,op.weight)
        }
    }
    if op.space==.Model {
        parent:=hierarchy.parents[bone]
        above:=world[parent] if parent>=0 else root
        moved,ok:=mm.transform_relative(mm.transform_compose(world[0],value),above)
        if !ok {return false}
        // A turn leaves position and scale untouched, even through nonuniform parent scale.
        if .Translation in op.channels {value.position=moved.position} else {value.position=before.position}
        value.rotation=moved.rotation if op.kind==.Aim || .Rotation in op.channels else before.rotation
        value.scale=before.scale
    }
    local[bone]=value
    if lib.pose_world_branch(hierarchy,local,world,int(bone),root) {return true}
    local[bone]=before
    lib.pose_world_branch(hierarchy,local,world,int(bone),root)
    return false
}
