package anim

import "mirai:core"
import mm "mirai:std/math"

// Moves this entity (a camera, the view of a first-person weapon) by how a bone of a rig moved from
// its rest in the space of the rig: a reload or a recoil clip that animates tag_camera moves the
// camera with it. The entity goes to offset, under its parent, moved by that motion scaled by
// weight. The motion is taken in the space of the rig, so a viewmodel that hangs from the camera it
// drives does not feed back. Its rig is posed in full in every tick, at any distance.
@(component,description="Moves this entity (a camera) by how a bone of a rig moved from its rest in the space of the rig, from offset and by weight: the camera bone of a first-person clip.")
Camera_Bone_Driver :: struct {
    rig:core.Entity,
    bone:Bone_Ref,
    offset:mm.Transform, // where the entity is under its parent while the bone rests
    weight:f32 `mirai:"min=0,max=1"`,
    enabled:bool,
}
CAMERA_BONE_DRIVER_DEFAULT :: Camera_Bone_Driver{offset=mm.TRANSFORM_IDENTITY,weight=1,enabled=true}

@(step="fixed",loops="game",stage="react",after="animation_place")
animation_camera_bones :: proc(drivers:^core.Table(Camera_Bone_Driver,.Read),poses:core.Ref(Rig_Poses),transforms:^core.Table(core.Transform),problems:^core.Problems) {
    for row in 0..<core.count(drivers) {
        driver:=core.at(drivers,row)
        if !driver.enabled {continue}
        e:=core.entity_at(drivers,row)
        if _,_,_,posed:=world_slice(poses,driver.rig);!posed {continue}
        delta,ok:=camera_bone_delta(poses,driver.rig,driver.bone)
        if !ok || !(driver.weight>=0 && driver.weight<=1) {
            core.report(problems,e,"animation.camera_bone","this Camera_Bone_Driver names a bone its rig does not have below its root, or a weight out of 0 to 1; name a bone of the skeleton of the rig")
            continue
        }
        moved:=camera_bone_transform(driver,delta)
        if current,exists:=core.get(transforms,e);exists && core.to_math(current)==moved {continue}
        output:=core.free(transforms,e)
        if output==nil {
            core.report(problems,e,"animation.camera_bone_owner","this Camera_Bone_Driver cannot move its entity: it has no Transform, or another component owns it; drive an entity that only the driver moves")
            continue
        }
        output^=core.from_math(moved)
    }
}

// How bone of rig moved from its rest after its last tick, in the space of the rig (its bone 0).
camera_bone_delta :: proc(poses:core.Ref(Rig_Poses),rig:core.Entity,bone:Bone_Ref) -> (mm.Transform,bool) {
    handle,found:=rig_bone(poses,rig,bone)
    if !found || handle.index<=0 {return mm.TRANSFORM_IDENTITY,false}
    pose:=&poses.rigs[rig_pose_find(poses.ptr,rig)]
    if pose.tick==0 || int(handle.index)>=int(pose.count) {return mm.TRANSFORM_IDENTITY,false}
    bones:=poses.bones[pose.first:][:pose.count]
    return camera_bone_delta_of(bones,int(handle.index),pose.topology)
}

@(private)
camera_bone_delta_of :: proc(bones:[]mm.Transform,bone:int,topology:^Skeleton_Topology) -> (mm.Transform,bool) {
    if bone<=0 || bone>=len(bones) {return mm.TRANSFORM_IDENTITY,false}
    now,now_ok:=mm.transform_relative(bones[bone],bones[0])
    rest:=mm.TRANSFORM_IDENTITY
    for index:=bone;index>0;index=int(topology.parents[index]) {
        if int(topology.parents[index])>=index {return mm.TRANSFORM_IDENTITY,false}
        rest=mm.transform_compose(topology.rest[index],rest)
    }
    delta,delta_ok:=mm.transform_relative(now,rest)
    return delta,now_ok && delta_ok
}

@(private)
camera_bone_transform :: proc(driver:Camera_Bone_Driver,delta:mm.Transform) -> mm.Transform {
    return mm.transform_compose(driver.offset,
        mm.transform_interpolate(mm.TRANSFORM_IDENTITY,delta,driver.weight))
}
