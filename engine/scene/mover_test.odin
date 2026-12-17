package scene

import "base:runtime"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:testing"
import "mirai:core"
import mm "mirai:std/math"

@(private)
Mover_Host :: struct {problems:core.By_World(core.Problems)}

@(private)
@(test_world,shared="Mover_Host",steps="signals_dispatch mover_commands mover_step core.places_drop core.transforms_propagate")
Mover_World :: struct {
    using world:Test_World,
    movers:core.Table(Mover),
    states:core.Table(Mover_State),
    targets:core.Table(Mover_Target),
    transforms:core.Table(core.Transform),
    parents:core.Table(core.Parent),
    places:core.Places,
    jumps:core.Jumps,
    worlds:core.Table(core.World_Transform),
    hierarchy:core.Hierarchy,
    propagation:core.Propagation,
    frame:core.Frame_Time,
    bindings:core.Table(Signals),
    remotes:core.Table(core.Remote),
    poses:core.Table(core.Pose_Target),
    requests:Signal_Requests,
    events:Signal_Events,
    uses:Interaction_Events,
    id:core.World_Id,
    time:core.Time,
}

@(private)
mover_add :: proc(w:^Mover_World,m:Mover) -> core.Entity {
    e:=core.create(&w.entities)
    core.add(&w.transforms,e,core.TRANSFORM_IDENTITY)
    core.add(&w.movers,e,m)
    test_world_settle(w)
    w.time.dt,w.time.playing=0.125,true
    w.frame.phase=.Fixed
    return e
}

@(private)
mover_run :: proc(w:^Mover_World,ticks:=1) {
    shared:Mover_Host
    for _ in 0..<ticks {
        test_world_info(w).loops[.Game][.Fixed](w,&shared,nil,nil)
        core.world_events_age(test_world_ref(w))
        core.time_advance(&w.time)
    }
}

@(private)
mover_local :: proc(w:^Mover_World,e:core.Entity) -> core.Transform {
    local,_:=core.get(&w.transforms,e)
    return local
}

@(test)
a_sticky_door_rearms_only_on_reset_and_outputs_wait_for_the_next_tick :: proc(t:^testing.T) {
    w:Mover_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    m:=MOVER_DEFAULT
    m.sticky=true
    m.points[0].position.x=2
    door:=mover_add(&w,m)
    listener:=core.create(&w.entities)
    core.add(&w.bindings,door,Signals{outputs={
        0={event=.On_Started,target=listener,action=.Activate},
        1={event=.On_Point_Reached,target=listener,action=.Toggle},
        2={event=.On_Completed,target=listener,action=.Deactivate},
        3={event=.On_Reset,target=listener,action=.Reset},
    }})
    test_world_settle(&w)
    signal(&w.requests,door,.Activate)
    mover_run(&w)
    if !testing.expect_value(t,len(w.requests.items),1) {return}
    testing.expect_value(t,w.requests.items[0].action,Signal_Action.Activate)
    mover_run(&w,8)
    if !testing.expect_value(t,len(w.requests.items),2) {return}
    testing.expect(t,w.requests.items[0].action==.Toggle && w.requests.items[1].action==.Deactivate)
    signal(&w.requests,door,.Toggle)
    signal(&w.requests,door,.Deactivate)
    mover_run(&w,9)
    testing.expect_value(t,mover_local(&w,door).position.x,f32(2))
    signal(&w.requests,door,.Reset)
    mover_run(&w)
    testing.expect_value(t,mover_local(&w,door),core.TRANSFORM_IDENTITY)
    testing.expect(t,len(w.requests.items)==1 && w.requests.items[0].action==.Reset)
    signal(&w.requests,door,.Activate)
    mover_run(&w,5)
    testing.expect_value(t,mover_local(&w,door).position.x,f32(1))
}

@(test)
indexed_activation_drives_three_stops_and_reverses_mid_segment :: proc(t:^testing.T) {
    w:Mover_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    m:=MOVER_DEFAULT
    m.point_count=2
    m.points[0].position.y=4
    m.points[1].position.y=8
    lift:=mover_add(&w,m)
    for floor in ([5]i32{0,1,2,0,2}) {
        signal(&w.requests,lift,.Activate,floor)
        mover_run(&w,20)
        testing.expect_value(t,mover_local(&w,lift).position.y,4*f32(floor))
    }
    signal(&w.requests,lift,.Activate,0)
    mover_run(&w,5)
    testing.expect_value(t,mover_local(&w,lift).position.y,f32(6))
    signal(&w.requests,lift,.Activate,2)
    mover_run(&w)
    testing.expect_value(t,mover_local(&w,lift).position.y,f32(6))
    mover_run(&w,4)
    testing.expect_value(t,mover_local(&w,lift).position.y,f32(8))
    signal(&w.requests,lift,.Activate,3)
    mover_run(&w,9)
    testing.expect_value(t,mover_local(&w,lift).position.y,f32(8))
}

@(test)
a_turn_of_720_degrees_visits_all_eight_quadrants_without_stamping_the_anchor :: proc(t:^testing.T) {
    w:Mover_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    m:=MOVER_DEFAULT
    m.auto_start=true
    m.points[0]={rotation_axis={0,1,0},rotation_angle_deg=720,scale={3,3,3}}
    fan:=mover_add(&w,m)
    mover_run(&w)
    anchor:=core.version(&w.states)
    for i in 1..=8 {
        mover_run(&w)
        local:=mover_local(&w,fan)
        want:=mm.quat_axis_angle({0,1,0},f32(i)*mm.PI/2)
        testing.expect(t,linalg.length(mm.quat_rotate(local.rotation,mm.FORWARD)-
                                       mm.quat_rotate(want,mm.FORWARD))<1e-5)
        testing.expect_value(t,local.scale.x,1+f32(i)/4)
        if i<8 {testing.expect_value(t,core.version(&w.states),anchor)}
    }
}

@(test)
deactivation_returns_one_way_movers_and_pauses_cycles_unless_overridden :: proc(t:^testing.T) {
    Case :: struct {loop,bounce:bool,mode:Mover_Deactivate,pause:bool}
    for c in ([]Case{
        {false,false,.Auto,false},{true,false,.Auto,true},{false,true,.Auto,true},
        {false,false,.Pause,true},{true,true,.Return,false},
    }) {
        w:Mover_World
        if !test_world_init(t,&w) {return}
        defer test_world_destroy(&w)
        m:=MOVER_DEFAULT
        m.loop,m.bounce,m.on_deactivate=c.loop,c.bounce,c.mode
        m.points[0].position.x=8
        door:=mover_add(&w,m)
        signal(&w.requests,door,.Activate)
        mover_run(&w,5)
        signal(&w.requests,door,.Deactivate)
        mover_run(&w,9)
        testing.expectf(t,mover_local(&w,door).position.x==(c.pause?4:0),"%v",c)
        signal(&w.requests,door,.Activate)
        mover_run(&w,3)
        testing.expectf(t,mover_local(&w,door).position.x==(c.pause?6:2),"%v",c)
    }
}

@(test)
a_lever_operates_several_direct_targets_with_independent_component_filters :: proc(t:^testing.T) {
    w:Mover_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    m:=MOVER_DEFAULT
    m.point_count=2
    m.points[0].position.y,m.points[1].position.y=3,6
    a,b,c:=mover_add(&w,m),mover_add(&w,m),mover_add(&w,m)
    lever:=core.create(&w.entities)
    core.add(&w.bindings,lever,Signals{outputs={
        0={target=a,action=.Activate},
        1={target=b,component=SIGNAL_MOVER,action=.Activate,indexed=true,index=1},
        2={target=c,component=Signal_Component(99),action=.Activate},
    }})
    test_world_settle(&w)
    interaction_update({},a,lever,0,INTERACTABLE_DEFAULT,{pressed=true},false,w.time,&w.uses,nil)
    mover_run(&w,17)
    testing.expect_value(t,mover_local(&w,a).position.y,f32(6))
    testing.expect_value(t,mover_local(&w,b).position.y,f32(3))
    testing.expect_value(t,mover_local(&w,c).position.y,f32(0))
}

@(test)
restoring_a_delayed_bouncing_mover_replays_every_pose_and_anchor :: proc(t:^testing.T) {
    w,saved:Mover_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    if !test_world_init(t,&saved) {return}
    defer test_world_destroy(&saved)
    m:=MOVER_DEFAULT
    m.loop,m.bounce,m.auto_start=true,true,true
    m.start_delay,m.bounce_delay,m.loop_delay=0.25,0.25,0.375
    m.ease=.Quad_In
    m.points[0]={position={8,0,0},rotation_axis={1,1,0},rotation_angle_deg=540}
    e:=mover_add(&w,m)
    mover_run(&w,3)
    testing.expect_value(t,mover_local(&w,e),core.TRANSFORM_IDENTITY)
    mover_run(&w,4)
    testing.expect_value(t,mover_local(&w,e).position.x,f32(2))
    if !testing.expect(t,test_world_copy(&saved,&w)) {return}
    poses:[48]core.Transform
    anchors:[48]Mover_State
    for replay in ([2]bool{false,true}) {
        if replay && !testing.expect(t,test_world_copy(&w,&saved)) {return}
        w.time.resimulating=replay
        for i in 0..<len(poses) {
            if i==19 || i==24 {signal(&w.requests,e,.Toggle)}
            mover_run(&w)
            pose:=mover_local(&w,e)
            state,_:=core.get(&w.states,e)
            if !replay {
                poses[i],anchors[i]=pose,state
            } else {
                testing.expect_value(t,pose,poses[i])
                testing.expect_value(t,state,anchors[i])
            }
        }
    }
    testing.expect(t,poses[3].position.x==8 && poses[5].position.x==8 && poses[6].position.x<8)
    testing.expect(t,poses[13].position.x==0 && poses[16].position.x==0 && poses[17].position.x>0)
}

@(test)
toggle_reverses_a_door_and_pauses_a_loop_independently_of_deactivate :: proc(t:^testing.T) {
    w:Mover_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    m:=MOVER_DEFAULT
    m.on_deactivate=.Pause
    m.points[0].position.x=8
    door:=mover_add(&w,m)
    m.loop,m.on_deactivate=true,.Return
    loop:=mover_add(&w,m)
    for e in ([2]core.Entity{door,loop}) {signal(&w.requests,e,.Toggle)}
    mover_run(&w,5)
    for e in ([2]core.Entity{door,loop}) {signal(&w.requests,e,.Toggle)}
    mover_run(&w,3)
    testing.expect_value(t,mover_local(&w,door).position.x,f32(2))
    testing.expect_value(t,mover_local(&w,loop).position.x,f32(4))
    for e in ([2]core.Entity{door,loop}) {signal(&w.requests,e,.Toggle)}
    mover_run(&w,6)
    testing.expect_value(t,mover_local(&w,door).position.x,f32(7))
    testing.expect_value(t,mover_local(&w,loop).position.x,f32(1))
}

@(test)
a_replica_samples_the_anchor_without_echoing_signals_or_overwriting_a_follow_target :: proc(t:^testing.T) {
    w:Mover_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    m:=MOVER_DEFAULT
    m.points[0].position.x=8
    e:=mover_add(&w,m)
    anchor:=Mover_State{origin=core.TRANSFORM_IDENTITY,anchor_tick=10,destination=1,status=.Playing}
    core.add(&w.states,e,anchor)
    core.add(&w.remotes,e,core.Remote{})
    core.add(&w.bindings,e,Signals{outputs={0={event=.On_Completed,target=e,action=.Reset}}})
    test_world_settle(&w)
    w.time.tick=14
    signal(&w.requests,e,.Reset)
    mover_run(&w)
    testing.expect_value(t,mover_local(&w,e).position.x,f32(4))
    mover_run(&w,4)
    testing.expect_value(t,mover_local(&w,e).position.x,f32(8))
    testing.expect(t,len(w.requests.items)==0 && core.at(&w.states,0)==anchor)
    core.add(&w.poses,e,core.Pose_Target{follow=true})
    core.edit(&w.transforms,e).position.x=12
    test_world_settle(&w)
    mover_run(&w)
    testing.expect_value(t,mover_local(&w,e).position.x,f32(12))
}

@(test)
a_stepped_loop_and_its_outputs_allocate_nothing_after_warmup :: proc(t:^testing.T) {
    w:Mover_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    m:=MOVER_DEFAULT
    m.step,m.loop,m.auto_start=true,true,true
    m.points[0].position.x=1
    e:=mover_add(&w,m)
    listener:=core.create(&w.entities)
    core.add(&w.bindings,e,Signals{outputs={0={event=.On_Completed,target=listener,action=.Toggle}}})
    test_world_settle(&w)
    mover_run(&w,8)
    testing.expect_value(t,mover_local(&w,e).position.x,f32(0))
    mover_run(&w)
    testing.expect_value(t,mover_local(&w,e).position.x,f32(1))
    mover_run(&w,9)
    tracker:mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracker,context.allocator)
    defer mem.tracking_allocator_destroy(&tracker)
    {
        context.allocator=mem.tracking_allocator(&tracker)
        mover_run(&w,80)
    }
    testing.expect_value(t,tracker.total_allocation_count,i64(0))
    testing.expect_value(t,w.events.lost,u64(0))
}

@(test)
invalid_movers_and_requests_cannot_index_outside_their_bounded_tables :: proc(t:^testing.T) {
    w:Mover_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    m:=MOVER_DEFAULT
    m.auto_start,m.point_count=true,255
    e:=mover_add(&w,m)
    testing.expect(t,!signal(&w.requests,e,.Activate,-2))
    testing.expect(t,!signal(&w.requests,e,.Reset,1))
    testing.expect(t,!signal(&w.requests,core.NONE,.Activate))
    testing.expect_value(t,w.requests.refused,3)
    mover_run(&w,10)
    testing.expect(t,!core.has(&w.states,e))
    m.point_count=1
    m.points[0].rotation_angle_deg=360
    core.edit(&w.movers,e)^=m
    listener:=core.create(&w.entities)
    core.add(&w.bindings,e,Signals{outputs={0={event=.On_Started,target=listener}}})
    test_world_settle(&w)
    for _ in 0..<2 {
        mover_run(&w)
        testing.expect_value(t,len(w.requests.items),0)
        testing.expect(t,!core.has(&w.states,e))
    }
    testing.expect_value(t,mover_local(&w,e),core.TRANSFORM_IDENTITY)
    m.points[0].rotation_axis.y=1
    m.point_count=2
    m.points[1].position.x=math.nan_f32()
    core.edit(&w.movers,e)^=m
    signal(&w.requests,e,.Activate)
    mover_run(&w)
    testing.expect_value(t,len(w.requests.items),0)
    testing.expect(t,!core.has(&w.states,e))
    core.edit(&w.movers,e).points[1].position.x=2
    mover_run(&w)
    testing.expect_value(t,len(w.requests.items),1)
}

@(test)
auto_start_requires_room_for_playback_before_signalling :: proc(t:^testing.T) {
    w:Mover_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    m:=MOVER_DEFAULT
    m.auto_start=true
    e:=mover_add(&w,m)
    listener:=core.create(&w.entities)
    core.add(&w.bindings,e,Signals{outputs={0={event=.On_Started,target=listener}}})
    test_world_settle(&w)
    w.states.added=make([dynamic]Mover_State,runtime.nil_allocator())
    mover_run(&w)
    testing.expect(t,!core.has(&w.states,e))
    testing.expect_value(t,len(w.requests.items),0)
}

@(test)
every_fixed_tick_delivers_a_full_batch_without_frame_aging :: proc(t:^testing.T) {
    saved:Mover_World
    if !test_world_init(t,&saved) {return}
    defer test_world_destroy(&saved)
    door:=mover_add(&saved,MOVER_DEFAULT)
    listener:=core.create(&saved.entities)
    signal(&saved.requests,listener,.Activate,0)
    for replay in ([2]bool{false,true}) {
        w:Mover_World
        if !test_world_init(t,&w) {return}
        defer test_world_destroy(&w)
        if !testing.expect(t,test_world_copy(&w,&saved)) {return}
        shared:Mover_Host
        cursor:u64
        w.frame.phase=.Fixed
        w.time.resimulating=replay
        for _ in 0..<5 {
            for i in len(w.requests.items)..<SIGNALS_PER_TICK-1 {
                signal(&w.requests,listener,.Activate,i32(i))
            }
            signal(&w.requests,door,.Reset)
            test_world_info(&w).loops[.Game][.Fixed](&w,&shared,nil,nil)
            batch,missed:=core.log_since(w.events.log,&cursor)
            if !testing.expect(t,!missed && len(batch)==SIGNALS_PER_TICK) {return}
            testing.expect(t,batch[0].index==0 && batch[len(batch)-1].target==door)
            state,ok:=core.get(&w.states,door)
            testing.expect(t,ok && state.anchor_tick==w.time.tick)
            core.time_advance(&w.time)
        }
        core.world_events_age(test_world_ref(&w))
        testing.expect_value(t,w.events.lost,u64(0))
    }
}

@(test)
signals_to_a_remote_target_report_server_authority_once :: proc(t:^testing.T) {
    w:Mover_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    remote:=mover_add(&w,MOVER_DEFAULT)
    local:=mover_add(&w,MOVER_DEFAULT)
    core.add(&w.remotes,remote,core.Remote{})
    test_world_settle(&w)
    problems:core.Problems
    for e in ([3]core.Entity{remote,local,remote}) {signal(&w.requests,e,.Toggle)}
    signals_dispatch(&w.requests,&w.events,core.read(&w.bindings),core.ref(&w.uses),
                     core.ref(&w.entities),core.read(&w.remotes),&problems)
    problem:=core.problem_find(&problems,remote,"scene.signal_authority")
    testing.expect(t,problem!=nil && problem.count==1)
    testing.expect(t,len(w.events.items)==1 && w.events.items[0].target==local)
}

@(test)
a_trip_to_a_removed_point_completes_once_at_the_new_end :: proc(t:^testing.T) {
    w:Mover_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    m:=MOVER_DEFAULT
    m.point_count=2
    m.points[0].position.x=4
    m.points[1].position.x=8
    e:=mover_add(&w,m)
    listener:=core.create(&w.entities)
    core.add(&w.bindings,e,Signals{outputs={
        0={event=.On_Point_Reached,target=listener,action=.Toggle},
        1={event=.On_Completed,target=listener,action=.Deactivate},
    }})
    test_world_settle(&w)
    signal(&w.requests,e,.Activate,2)
    mover_run(&w,11)
    core.edit(&w.movers,e).point_count=1
    mover_run(&w)
    testing.expect_value(t,mover_local(&w,e).position.x,f32(4))
    testing.expect_value(t,core.at(&w.states,0).status,Mover_Status.Completed)
    testing.expect_value(t,len(w.requests.items),2)
    mover_run(&w,4)
    testing.expect_value(t,len(w.requests.items),0)
}
