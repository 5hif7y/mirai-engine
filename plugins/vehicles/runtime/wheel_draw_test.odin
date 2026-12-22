package vehicles

import "core:math/linalg"
import "core:mem"
import "core:testing"
import "mirai:core"
import inp "mirai:engine/input"
import "mirai:engine/render"
import mm "mirai:std/math"
import phys "plugins:physics/runtime"

@(private="file")
Drawn :: struct {
    propagation:core.Propagation,
    jumps:core.Jumps,
    poses:Wheel_Poses,
    draws:render.Draw_Transforms,
    tick:u64,
}

@(private="file")
drawn_free :: proc(d:^Drawn) {
    core.value_free(&d.propagation,type_info_of(core.Propagation))
    wheel_poses_free(&d.poses)
    render.draw_transforms_free(&d.draws)
}

// The transforms of a tick, then a frame at alpha between it and the one before.
@(private="file")
drawn_frame :: proc(f:^Wheeled_Test,d:^Drawn,alpha:f32,tick:=true) {
    test_world_settle(&f.w)
    if tick {
        d.tick+=1
        core.transforms_propagate(core.read(&f.transforms),core.ref(&f.hierarchy),&f.worlds,&d.propagation,&d.jumps,{phase=.Fixed})
        test_world_settle(&f.w)
    }
    render.draw_transforms_begin(&d.draws)
    wheels_draw({core.read(&f.wheeled),core.read(&f.remotes)},core.read(&f.wheels),core.read(&f.wheel_states),
        {core.read(&f.inputs),core.read(&f.bodies),core.read(&f.transforms),core.read(&f.worlds),core.ref(&f.hierarchy),core.ref(&f.state)},
        &d.poses,&d.draws,{dt=1.0/60,playing=true,tick=d.tick},{alpha=alpha,phase=.Late},&f.host.problems)
}

@(private="file")
drawn_pose :: proc(f:^Wheeled_Test,d:^Drawn,e:core.Entity,alpha:f32) -> mm.Transform {
    world,_:=core.get(&f.worlds,e)
    return render.drawn_entity(world,{alpha=alpha},core.read(&f.parents),core.read(&f.worlds),e,core.ref(&d.draws),core.read(&f.transforms))
}

// A car driven here and the same one seen from another end, 20 m to its right, of which only the pose, the
// motion and the input are known: the wheels of both, with what hangs from them, are drawn resting on the
// ground, steered in front and turned by the way the car goes. Their Transforms stay the mounts.
@(test)
wheels_are_drawn_on_their_suspension_steered_and_rolling_for_who_drives_and_who_watches :: proc(t:^testing.T) {
    f:=new(Wheeled_Test)
    defer free(f)
    if !wheeled_test_init(t,f) {return}
    defer wheeled_test_destroy(f)
    d:Drawn
    defer drawn_free(&d)
    wheeled_test_ground(f,{0,-0.5,0},{80,0.5,80})
    cars:[2]core.Entity
    wheels:[2][4]core.Entity
    tires:[2]core.Entity // hang from the front right wheels
    for &car,i in cars {
        car,wheels[i]=wheeled_test_car(f,{f32(i)*20,0.7,0})
        tires[i]=core.create(&f.entities)
        core.add(&f.transforms,tires[i],core.TRANSFORM_IDENTITY)
        core.add(&f.parents,tires[i],core.Parent{entity=wheels[i][1]})
    }
    test_world_settle(&f.w)
    core.add(&f.remotes,cars[1],core.Remote{})
    core.remove(&f.rigids,cars[1]);core.remove(&f.colliders,cars[1])
    tick :: proc(f:^Wheeled_Test,cars:[2]core.Entity) {
        wheeled_test_tick(f)
        pose,_:=core.get(&f.transforms,cars[0])
        pose.position.x+=20
        core.edit(&f.transforms,cars[1])^=pose
        motion,_:=core.get(&f.bodies,cars[0])
        if row:=core.edit(&f.bodies,cars[1]);row!=nil {row^=motion} else {core.add(&f.bodies,cars[1],motion)}
        input,_:=core.get(&f.inputs,cars[0])
        core.edit(&f.inputs,cars[1])^=input
    }
    for _ in 0..<60 {tick(f,cars);drawn_frame(f,&d,1)}
    // A little forward, less than a quarter of a turn: the top of a wheel goes forward.
    core.edit(&f.inputs,cars[0]).move={0,0,-1}
    travelled:f32
    start,_:=core.get(&f.transforms,cars[0])
    for travelled<0.25 {
        tick(f,cars);drawn_frame(f,&d,1)
        now,_:=core.get(&f.transforms,cars[0])
        travelled=linalg.length(now.position-start.position)
    }
    for i in 0..<2 {
        top:=mm.quat_rotate(drawn_pose(f,&d,wheels[i][0],1).rotation,{0,1,0})
        testing.expectf(t,top.z< -0.4 && top.y>0.3,"car %d: %v m forward its wheel turned its top to %v",i,travelled,top)
    }
    core.edit(&f.inputs,cars[0]).move={0.6,0,-0.6}
    for i in 0..<90 {
        tick(f,cars)
        drawn_frame(f,&d,0.5)
        drawn_frame(f,&d,1,tick=false)
        for car in 0..<2 {
            for wheel in 0..<4 {
                center:=drawn_pose(f,&d,wheels[car][wheel],1)
                if !testing.expectf(t,abs(center.position.y-WHEEL_DEFAULT.radius)<0.03,"tick %d, car %d: wheel %d is drawn at %v over the ground",i,car,wheel,center.position.y) {return}
            }
            testing.expect_value(t,drawn_pose(f,&d,tires[car],1),drawn_pose(f,&d,wheels[car][1],1))
        }
    }
    chassis:=drawn_pose(f,&d,cars[0],1)
    for wheel in 0..<4 {
        axles:[2][3]f32
        for car in 0..<2 {axles[car]=mm.quat_rotate(drawn_pose(f,&d,wheels[car][wheel],1).rotation,{1,0,0})}
        steered:=linalg.length(axles[0]-mm.quat_rotate(chassis.rotation,{1,0,0}))
        testing.expectf(t,(steered>0.05)==(wheel<2),"wheel %d steers by %v",wheel,steered)
        testing.expectf(t,linalg.length(axles[0]-axles[1])<0.02,"wheel %d: axle %v where it is driven, %v where it is seen",wheel,axles[0],axles[1])
        mount,_:=core.get(&f.transforms,wheels[0][wheel])
        testing.expect(t,mount.position.y==-0.1 && mount.rotation==1,"its Transform is its mount")
    }
    // Held by the handbrake a wheel slides without turning.
    core.edit(&f.inputs,cars[0]).move={0,1,0}
    tick(f,cars);drawn_frame(f,&d,1)
    held:=core.entity_map_get(&d.poses.wheels,wheels[1][2]).spin
    // A steady tick allocates nothing.
    track:mem.Tracking_Allocator
    mem.tracking_allocator_init(&track,context.allocator)
    defer mem.tracking_allocator_destroy(&track)
    {
        context.allocator=mem.tracking_allocator(&track)
        for _ in 0..<5 {tick(f,cars);drawn_frame(f,&d,1)}
    }
    testing.expect_value(t,track.total_allocation_count,0)
    testing.expect_value(t,core.entity_map_get(&d.poses.wheels,wheels[1][2]).spin,held)
    core.destroy(&f.entities,wheels[0][0])
    drawn_frame(f,&d,1)
    testing.expect_value(t,len(d.poses.wheels.entities),7)
    testing.expect_value(t,f.host.problems.count,0)
}

@(private)
@(test_world)
Drive_World :: struct {
    using world:Test_World,
    seats:core.Table(inp.Seat),
    runtime:inp.Seat_States,
    seat_state:inp.Seats,
    inputs:core.Table(inp.Move_Input),
    vehicles:core.Table(Vehicle),
    wheeled:core.Table(Wheeled_Vehicle),
    remotes:core.Table(core.Remote),
}

// Each in its context, the triggers accelerate and brake a car, and raise and lower a boat.
@(test)
the_triggers_drive_a_car_and_raise_a_vehicle :: proc(t:^testing.T) {
    CAR :: inp.Action(len(Vehicle_Action))
    m:inp.Input_Map
    for action,i in vehicle_action_defaults() {
        inp.input_map_action(&m,inp.Action(i),action.kind)
        m.actions[int(i)]=action
    }
    for action,i in wheeled_action_defaults() {
        inp.input_map_action(&m,CAR+inp.Action(i),action.kind)
        m.actions[int(CAR)+int(i)]=action
    }
    inp.input_map_compile(&m)
    Case :: struct {name:string,left,right:f32,button:bit_set[core.Gamepad_Button;u32],keys:type_of(core.Input{}.keys_down),car,boat:[3]f32}
    for c in ([]Case{
        {name="right trigger",right=1,car={0,0,-1},boat={0,1,0}},
        {name="left trigger",left=1,car={0,0,1},boat={0,-1,0}},
        {name="the button",button={.South},car={0,1,0}},
        {name="W",keys={.W},car={0,0,-1},boat={0,0,-1}},
        {name="D",keys={.D},car={1,0,0},boat={1,0,0}},
        {name="space",keys={.Space},car={0,1,0},boat={0,1,0}},
    }) {
        w:Drive_World
        if !test_world_init(t,&w) {return}
        defer test_world_destroy(&w)
        device:=core.Input{keys_down=c.keys}
        device.gamepads[0]={connected=true,down=c.button}
        device.gamepads[0].axes[.Left_Trigger],device.gamepads[0].axes[.Right_Trigger]=c.left,c.right
        car,boat:=core.create(&w.entities),core.create(&w.entities)
        core.add(&w.wheeled,car,WHEELED_VEHICLE_DEFAULT)
        core.add(&w.vehicles,boat,VEHICLE_DEFAULT)
        for body,slot in ([2]core.Entity{car,boat}) {
            core.add(&w.inputs,body,inp.Move_Input{frame=.Body})
            seat:=core.create(&w.entities)
            core.add(&w.seats,seat,inp.Seat{slot=u8(slot),body=body})
            state:=inp.seat_runtime_edit(&w.runtime,seat)
            state.contexts={layers={0=CAR_CONTEXT if body==car else VEHICLE_CONTEXT},count=1}
            inp.actions_update(&state.actions,&m,&device,1.0/60,&state.contexts)
        }
        test_world_settle(&w)
        problems:core.Problems
        inp.input_seat_index(core.ref(&w.entities),core.read(&w.seats),&w.seat_state,&problems)
        actions:=inp.Input_Of(Vehicle_Action){core.ref(&w.seat_state),core.ref(&w.runtime),core.read(&w.seats),0}
        remotes:=core.read(&w.remotes)
        wheeled_vehicles_input({core.read(&w.wheeled),remotes},&w.inputs,{actions.state,actions.runtime,actions.seats,CAR})
        vehicles_input({core.read(&w.vehicles),remotes},&w.inputs,actions)
        got_car,_:=core.get(&w.inputs,car)
        got_boat,_:=core.get(&w.inputs,boat)
        testing.expectf(t,got_car.move==c.car,"%s asks %v of a car",c.name,got_car.move)
        testing.expectf(t,got_boat.move==c.boat,"%s asks %v of a boat",c.name,got_boat.move)
    }
}
