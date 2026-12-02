package anim

import "core:testing"
import "core:math/linalg"
import "mirai:core"
import mm "mirai:std/math"

// The camera goes to its offset moved by how the bone moved from its rest in the space of the rig,
// by weight: where the rig is and how it turns do not move it.
@(test)
a_camera_bone_driver_moves_its_entity_by_the_motion_of_the_bone_in_the_space_of_its_rig :: proc(t:^testing.T) {
    rig,camera,lost:=core.entity_make(1,1),core.entity_make(2,1),core.entity_make(3,1)
    playback:Playback;defer playback_free(&playback)
    append(&playback.states,rig_test_state(rig,3,.5));resize(&playback.rows,2);playback.rows[1]=1
    state:=&playback.states[0]
    test_state_sockets(state)
    poses:Rig_Poses;defer rig_poses_free(&poses)
    if !testing.expect(t,rig_poses_layout(&poses,&playback)) {return}
    poses.rigs[0].tick=1
    moved:=mm.Transform{{0,0,.1},mm.quat_axis_angle({1,0,0},.2),{1,1,1}}
    local:=make([]mm.Transform,state.pose_count,context.temp_allocator)
    copy(local,playing_topology(state).rest[:])
    local[0]=mm.Transform{{10,0,0},mm.quat_axis_angle({0,1,0},mm.PI/2),{1,1,1}}
    local[3]=mm.transform_compose(local[3],moved)
    world:=state.world
    for bone in 0..<len(world) {
        parent:=playing_topology(state).parents[bone]
        world[bone]=mm.transform_compose(world[parent],local[bone]) if parent>=0 else local[bone]
    }
    drivers:core.Table(Camera_Bone_Driver);defer core.table_destroy(&drivers)
    transforms:core.Table(core.Transform);defer core.table_destroy(&transforms)
    driver:=CAMERA_BONE_DRIVER_DEFAULT;driver.rig,driver.bone,driver.offset.position=rig,bone_ref("joint3"),{0,1.6,0}
    testing.expect(t,core.table_append(&drivers,camera,driver) && core.table_append(&transforms,camera,core.TRANSFORM_IDENTITY))
    missing:=driver;missing.bone=bone_ref("none")
    testing.expect(t,core.table_append(&drivers,lost,missing) && core.table_append(&transforms,lost,core.TRANSFORM_IDENTITY))
    problems:core.Problems
    for weight in ([2]f32{1,.5}) {
        core.edit(&drivers,camera).weight=weight
        animation_camera_bones(core.read(&drivers),core.ref(&poses),&transforms,&problems)
        placed,_:=core.get(&transforms,camera)
        expected:=mm.transform_compose(driver.offset,mm.transform_interpolate(mm.TRANSFORM_IDENTITY,moved,weight))
        testing.expectf(t,linalg.length(placed.position-expected.position)<1e-5 && mm.quat_angle(placed.rotation,expected.rotation)<1e-4,"weight %v: %v, not %v",weight,core.to_math(placed),expected)
    }
    testing.expect(t,core.problem_find(&problems,lost,"animation.camera_bone")!=nil,"a bone the skeleton does not have")
}
