package physics

import "mirai:core"
import mm "mirai:std/math"
import sim "plugins:physics/runtime/sim"

// Facade over solver-native Tire_Joint so plugins such as vehicles manage wheel constraints without
// importing the solver package.

Tire_Joint_Handle :: sim.Tire_Joint_Handle
Tire_Joint_Desc :: sim.Tire_Joint_Desc
Tire_Joint_State :: sim.Tire_Joint_State
TIRE_JOINT_DESC_DEFAULT :: sim.TIRE_JOINT_DESC_DEFAULT

tire_joint_create :: proc(state:^Physics_State,desc:Tire_Joint_Desc) -> Tire_Joint_Handle {
    if state==nil || !state.ready {return {}}
    return sim.tire_joint_create(&state.world,desc)
}

tire_joint_destroy :: proc(state:^Physics_State,h:Tire_Joint_Handle) {
    if state==nil || !state.ready || h=={} {return}
    sim.tire_joint_destroy(&state.world,h)
}

tire_joint_valid :: proc(state:core.Ref(Physics_State),h:Tire_Joint_Handle) -> bool {
    if state.ptr==nil || !state.ready || h=={} {return false}
    return sim.tire_joint_valid(&state.world,h)
}

// Updates ground body, world contact point and world normal; swaps ground body in place with impulse carry-over.
tire_joint_set_contact :: proc(state:^Physics_State,h:Tire_Joint_Handle,body_a:Body_Handle,world_point,world_normal:[3]f32) -> bool {
    if state==nil || !state.ready || h=={} || !sim.body_valid(&state.world,body_a) {return false}
    xf:=sim.body_transform(&state.world,body_a)
    local_point:=mm.quat_rotate(conj(xf.q),world_point-xf.p)
    return sim.tire_joint_set_contact(&state.world,h,body_a,local_point,world_normal)
}

tire_joint_set_frame_b :: proc(state:^Physics_State,h:Tire_Joint_Handle,mount:[3]f32,rotation:mm.Quat) -> bool {
    if state==nil || !state.ready || h=={} {return false}
    return sim.tire_joint_set_frame_b(&state.world,h,{mount,rotation})
}

tire_joint_set_controls :: proc(state:^Physics_State,h:Tire_Joint_Handle,drive_force,brake_force,anti_roll_force:f32) -> bool {
    if state==nil || !state.ready || h=={} {return false}
    return sim.tire_joint_set_controls(&state.world,h,drive_force,brake_force,anti_roll_force)
}

tire_joint_set_tuning :: proc(state:^Physics_State,h:Tire_Joint_Handle,desc:Tire_Joint_Desc) -> bool {
    if state==nil || !state.ready || h=={} {return false}
    return sim.tire_joint_set_tuning(&state.world,h,desc)
}

tire_joint_state :: proc(state:core.Ref(Physics_State),h:Tire_Joint_Handle) -> (Tire_Joint_State,bool) {
    if state.ptr==nil || !state.ready || h=={} {return {},false}
    return sim.tire_joint_state(&state.world,h)
}

body_world_to_local :: proc(state:core.Ref(Physics_State),body:Body_Handle,world_point:[3]f32) -> [3]f32 {
    if state.ptr==nil || !state.ready || !sim.body_valid(&state.world,body) {return world_point}
    xf:=sim.body_transform(&state.world,body)
    return mm.quat_rotate(conj(xf.q),world_point-xf.p)
}

body_wake :: proc(state:^Physics_State,body:Body_Handle) {
    if state==nil || !state.ready || !sim.body_valid(&state.world,body) {return}
    sim.body_set_awake(&state.world,body,true)
}
