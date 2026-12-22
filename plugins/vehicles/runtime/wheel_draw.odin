package vehicles

import "core:math/linalg"
import "mirai:core"
import inp "mirai:engine/input"
import "mirai:engine/render"
import mm "mirai:std/math"
import phys "plugins:physics/runtime"

// The Transform of a Wheel is its suspension mount, which the simulation reads. Where the wheel is drawn,
// with what hangs from it, is of the presentation: on its suspension, steered and turned by the way its
// car is seen to go. An end that simulates the car reads the Wheel_State; one that only sees it finds the
// ground under its pose and steers by its Move_Input, so nothing of a wheel travels.
@(private)
Wheel_Pose :: struct {
    length:[2]f32, // m, of its suspension at the tick before and at this one
    steer:[2]f32,  // rad, likewise; positive right
    spin:f32,      // rad, forward
    hub:[3]f32,    // its mount in the world when it was last drawn
    tick:u64,
    pass:u32,
}

@(storage,life="world_host")
Wheel_Poses :: struct {
    wheels:core.Entity_Map(Wheel_Pose),
    pass:u32,
}

@(params)
Wheels_Seen :: struct {
    moves:^core.Table(inp.Move_Input,.Read),
    motions:^core.Table(core.Motion,.Read),
    locals:^core.Table(core.Transform,.Read),
    worlds:^core.Table(core.World_Transform,.Read),
    hierarchy:core.Ref(core.Hierarchy),
    physics:core.Ref(phys.Physics_State),
}

@(step="late",stage="end",after="transforms_propagate",before="camera_blend camera_view")
wheels_draw :: proc(
    wheeled:core.Owned(Wheeled_Vehicle,.Read),wheels:^core.Table(Wheel,.Read),wheel_states:^core.Table(Wheel_State,.Read),
    seen:Wheels_Seen,poses:^Wheel_Poses,draws:^render.Draw_Transforms,
    time:core.Time,frame:core.Frame_Time,problems:^core.Problems,
) {
    if poses==nil || draws==nil {return}
    poses.pass+=1
    for row in 0..<core.count(wheeled.table) {
        chassis:=core.entity_at(wheeled.table,row)
        world:=core.get(seen.worlds,chassis) or_continue
        vehicle:=core.at(wheeled.table,row)
        owned:=core.owned(wheeled.remotes,chassis)
        shown:=render.drawn_transform(world,frame)
        move,_:=core.get(seen.moves,chassis)
        asked:=move_controls(move,world.rotation)
        steer,wheelbase:f32
        if !owned {
            lo,hi:=max(f32),-max(f32)
            for e:=core.first_child(seen.hierarchy,chassis);e!=core.NONE;e=core.next_sibling(seen.hierarchy,e) {
                if !core.has(wheels,e) {continue}
                local,_:=core.get(seen.locals,e)
                lo,hi=min(lo,local.position.z),max(hi,local.position.z)
            }
            wheelbase=wheelbase_of(vehicle,lo,hi)
            motion,_:=core.get(seen.motions,chassis)
            speed:=linalg.dot(motion.linear,mm.quat_forward(world.rotation))
            steer=asked.steer*wheel_speed_steer_limit(vehicle.max_steer,vehicle.max_lateral_accel,wheelbase,speed)
        }
        for e:=core.first_child(seen.hierarchy,chassis);e!=core.NONE;e=core.next_sibling(seen.hierarchy,e) {
            wheel:=core.get(wheels,e) or_continue
            local:=core.get(seen.locals,e) or_continue
            mount:=local.rotation==0?mm.QUAT_IDENTITY:local.rotation
            hub:=shown.position+mm.quat_rotate(shown.rotation,local.position)
            pose:=core.entity_map_get(&poses.wheels,e)
            if pose==nil {
                made:bool
                if pose,made=core.entity_map_put(&poses.wheels,e,Wheel_Pose{hub=hub});!made {
                    core.report(problems,e,"vehicles.memory","out of memory to draw this wheel on its suspension; free memory")
                    continue
                }
            }
            if first:=pose.pass==0;first || pose.tick!=time.tick {
                length,turned:=pose.length[1],pose.steer[1]
                if owned {
                    length=wheel.max_length
                    if state,ok:=core.get(wheel_states,e);ok {length,turned=state.suspension_length,state.steer_angle}
                } else {
                    target:=wheel_ackermann_steer(steer,wheelbase,local.position.x) if wheel.steered else 0
                    rate:=vehicle.steer_rate*time.dt
                    turned=turned+clamp(target-turned,-rate,rate) if rate>0 && !first else target
                    // The wheels of a car that stands on the ground stay as they are.
                    if first || world.previous!=world.transform || length>=wheel.max_length {
                        length=wheel_length_seen(seen.physics,chassis,world.transform,local.position,
                            mount*mm.quat_axis_angle({0,1,0},-turned),wheel,vehicle.max_ground_angle)
                    }
                }
                pose.length={length if first else pose.length[1],length}
                pose.steer={turned if first else pose.steer[1],turned}
                pose.tick=time.tick
            }
            alpha:=mm.saturate(frame.alpha)
            turn:=mount*mm.quat_axis_angle({0,1,0},-linalg.lerp(pose.steer[0],pose.steer[1],alpha))
            if !(wheel.handbraked && asked.rise>0.5) {
                rolled:=linalg.dot(hub-pose.hub,mm.quat_forward(shown.rotation*turn))
                pose.spin=mm.angle_wrap(pose.spin+rolled/max(wheel.radius,0.05))
            }
            pose.hub,pose.pass=hub,poses.pass
            placed:=core.to_math(local)
            placed.position-=mm.quat_rotate(mount,[3]f32{0,linalg.lerp(pose.length[0],pose.length[1],alpha),0})
            placed.rotation=turn*mm.quat_axis_angle({1,0,0},-pose.spin)
            if _,ok:=core.entity_map_put(&draws.roots,e,render.Draw_Transform{transform=placed,local=true});!ok {
                core.report(problems,e,"vehicles.memory","out of memory to draw this wheel on its suspension; free memory")
            }
        }
    }
    #reverse for e in poses.wheels.entities {
        if core.entity_map_get(&poses.wheels,e).pass!=poses.pass {core.entity_map_remove(&poses.wheels,e)}
    }
}

wheel_poses_free :: proc(poses:^Wheel_Poses) {core.entity_map_destroy(&poses.wheels)}

// The length of the suspension of a wheel over the ground found under a car at pose.
@(private)
wheel_length_seen :: proc(physics:core.Ref(phys.Physics_State),chassis:core.Entity,pose:mm.Transform,mount:[3]f32,turn:mm.Quat,wheel:Wheel,max_ground_angle:f32) -> f32 {
    rotation:=pose.rotation*turn
    up:=mm.quat_rotate(rotation,{0,1,0})
    at:=pose.position+mm.quat_rotate(pose.rotation,mount)
    hit,ok:=wheel_query_ground(physics,chassis,phys.body_of(physics,chassis),at,rotation,up,wheel,max_ground_angle)
    if !ok {return wheel.max_length}
    return wheel_length(at,up,mm.quat_rotate(rotation,{1,0,0}),hit.point,hit.normal,wheel)
}
