package scene

import "core:math/linalg"
import "core:math"
import "mirai:core"
import mm "mirai:std/math"

MOVER_POINTS :: 8

Mover_Point :: struct {
    position:[3]f32 `mirai:"unit=m"`, // offset from the origin in parent space
    rotation_axis:[3]f32, // in the frame of the previous point
    rotation_angle_deg:f32 `mirai:"unit=deg"`, // signed turn from the previous point
    scale:[3]f32, // factor of the original scale, zero vector keeps it
}

Mover_Deactivate :: enum u8 {Auto,Return,Pause}

@(component,description="Move from the initial transform through a sequence of relative points.")
Mover :: struct {
    points:[MOVER_POINTS]Mover_Point,
    point_count:u8 `mirai:"min=1,max=8"`, // excludes point zero, the origin
    duration:f32 `mirai:"unit=s,min=0"`, // per segment
    ease:mm.Ease,
    step:bool, // hold until the end of each segment
    auto_start:bool,
    start_delay:f32 `mirai:"unit=s,min=0"`,
    loop:bool,
    loop_delay:f32 `mirai:"unit=s,min=0"`,
    bounce:bool,
    bounce_delay:f32 `mirai:"unit=s,min=0"`,
    sticky:bool,
    on_deactivate:Mover_Deactivate,
}

MOVER_DEFAULT :: Mover{point_count=1,duration=1}

Mover_Status :: enum u8 {Idle,Playing,Paused,Completed}

// A segment and its offset in ticks are recorded only at a change of playback. The path
// itself lives in the scene or prefab on both ends.
@(component,life="save",replicated)
Mover_State :: struct {
    origin:core.Transform,
    anchor_tick:u64,
    progress:u32, // ticks past segment at anchor_tick
    delay:u32, // ticks to wait at the anchor
    segment:u8, // lower endpoint, or point_count at the end
    destination:u8,
    status:Mover_Status,
    reverse:bool,
    directed:bool, // an indexed trip or an explicit return stops at destination
    triggered:bool,
}

// Only for a locked Transform. Its owner consumes this local pose before simulation.
@(component,life="runtime")
Mover_Target :: struct {
    pose:core.Transform,
    release:bool,
}

@(private)
mover_span :: proc "contextless" (m:^Mover,time:core.Time) -> u64 {
    return clamp(core.ticks_of(time,m.duration),1,u64(max(u32)))
}

@(private)
mover_valid :: proc "contextless" (m:^Mover) -> bool {
    return m.point_count>0 && m.point_count<=MOVER_POINTS &&
           m.duration>0 && m.duration<=max(f32) && m.ease<=max(mm.Ease) &&
           m.start_delay>=0 && m.start_delay<=max(f32) &&
           m.loop_delay>=0 && m.loop_delay<=max(f32) &&
           m.bounce_delay>=0 && m.bounce_delay<=max(f32) &&
           m.on_deactivate<=max(Mover_Deactivate)
}

@(private)
mover_anchor :: proc "contextless" (s:^Mover_State,tick,at,span:u64,delay:u64=0) {
    s.anchor_tick=tick
    s.segment,s.progress=u8(at/span),u32(at%span)
    s.delay=u32(min(delay,u64(max(u32))))
}

// Tick distance along the path, including when a correction supplies a future anchor.
@(private)
mover_at :: proc "contextless" (m:^Mover,s:Mover_State,tick,span:u64) -> (at,waiting:u64) {
    last:=u64(m.point_count)*span
    at=min(u64(s.segment)*span+u64(s.progress),last)
    elapsed:=tick-min(tick,s.anchor_tick) if s.status==.Playing else 0
    waiting=u64(s.delay)-min(elapsed,u64(s.delay))
    if elapsed<=u64(s.delay) {return}
    travel:=elapsed-u64(s.delay)
    goal:=min(u64(s.destination)*span,last)
    if s.reverse {
        at-=min(travel,at-min(at,goal))
    } else {
        if at==last && !s.directed && m.loop {at=0}
        at+=min(travel,max(at,goal)-at)
    }
    return
}

// Sample the authored path in segment units, with zero at the origin.
mover_sample :: proc "contextless" (m:^Mover,origin:core.Transform,point:f64) -> (core.Transform,bool) {
    if m==nil || !mover_valid(m) || !(point>=0 && point<=f64(m.point_count)) {
        return origin,false
    }
    SPAN :: 1<<24
    return mover_pose(m,origin,u64(point*SPAN+0.5),SPAN)
}

@(private)
mover_axis_length :: proc "contextless" (point:Mover_Point) -> (f32,bool) {
    length:=linalg.length(point.rotation_axis)
    return length,length>1e-12 && length<=max(f32) && abs(point.rotation_angle_deg)<=max(f32)
}

@(private)
mover_finite :: proc "contextless" (position,scale:[3]f32) -> bool {
    for value in position {if !(abs(value)<=max(f32)) {return false}}
    for value in scale {if !(abs(value)<=max(f32)) {return false}}
    return true
}

// The start tick samples only the origin, before any segment is evaluated.
@(private)
mover_path_valid :: proc "contextless" (m:^Mover) -> bool {
    for point in m.points[:m.point_count] {
        if !mover_finite(point.position,point.scale) {return false}
        if point.rotation_angle_deg==0 {continue}
        if _,ok:=mover_axis_length(point);!ok {return false}
    }
    return true
}

// The angle is interpolated before it becomes a quaternion, preserving every full revolution.
@(private)
mover_pose :: proc "contextless" (m:^Mover,origin:core.Transform,at,span:u64) -> (pose:core.Transform,ok:bool) {
    pose=origin
    if at==0 {return pose,true}
    segment:=int((at-1)/span)
    if segment>=len(m.points) {return}
    t:=f32(at-u64(segment)*span)/f32(span)
    if m.step && t<1 {t=0} else {t=mm.ease_apply_det(m.ease,t)}
    for point,i in m.points[:segment+1] {
        if point.rotation_angle_deg==0 {continue}
        length,valid:=mover_axis_length(point)
        if !valid {return}
        angle:=f64(point.rotation_angle_deg)
        if i==segment {angle*=f64(t)}
        sine,cosine:=mm.sincos_det(f32(math.mod(angle,720))*(mm.RAD_PER_DEG*0.5))
        v:=point.rotation_axis*(sine/length)
        pose.rotation*=quaternion(w=cosine,x=v.x,y=v.y,z=v.z)
    }
    a:Mover_Point
    if segment>0 {a=m.points[segment-1]}
    b:=m.points[segment]
    if a.scale=={} {a.scale=1}
    if b.scale=={} {b.scale=1}
    pose.position+=a.position+(b.position-a.position)*t
    pose.scale*=a.scale+(b.scale-a.scale)*t
    return pose,mover_finite(pose.position,pose.scale)
}

@(private)
mover_command :: proc(m:^Mover,s:^Mover_State,item:Signal,time:core.Time) -> (started:bool) {
    if item.action==.Reset {
        s^={origin=s.origin,anchor_tick=time.tick}
        return
    }
    if m.sticky && s.triggered {return}
    action:=item.action
    repeating:=m.loop || m.bounce
    if action==.Toggle {
        active:=s.status==.Playing if repeating else
                (s.status==.Playing && !s.reverse || s.status==.Completed && s.segment!=0)
        action=.Deactivate if active else .Activate
    }
    span:=mover_span(m,time)
    // A reversal or pause starts at the pose already reached by the preceding tick.
    at,waiting:=mover_at(m,s^,max(time.tick,1)-1,span)
    index:=item.index
    if action==.Deactivate {
        pause:=m.on_deactivate==.Pause || m.on_deactivate==.Auto && repeating
        if item.action==.Toggle {pause=repeating}
        if pause {
            if s.status==.Playing {
                mover_anchor(s,time.tick,at,span,waiting)
                s.status=.Paused
            }
            return
        }
        index=0
    } else if index<0 && s.status==.Paused {
        s.status,s.anchor_tick=.Playing,time.tick
        return true
    } else if index<0 && s.status==.Playing && !s.directed {
        return
    }
    goal:=u8(index) if index>=0 else m.point_count
    if s.status==.Playing && goal==s.destination && s.directed==(index>=0) {return}
    if at==u64(goal)*span {
        if s.status==.Playing || s.status==.Paused {
            mover_anchor(s,time.tick,at,span)
            s.status=.Completed
        }
        return
    }
    delay:=core.ticks_of(time,m.start_delay) if s.status!=.Playing && action==.Activate else 0
    mover_anchor(s,time.tick,at,span,delay)
    s.status,s.destination,s.reverse=.Playing,goal,at>u64(goal)*span
    s.directed,s.triggered=index>=0,true
    return true
}

@(params)
Mover_Tables :: struct {
    movers:^core.Table(Mover,.Read),
    states:^core.Table(Mover_State),
    bindings:^core.Table(Signals,.Read),
    requests:^Signal_Requests,
    problems:^core.Problems,
}

@(private)
mover_store :: proc(t:Mover_Tables,e:core.Entity,s:Mover_State,exists:bool) -> bool {
    if exists {core.staged(t.states,e)^=s;return true}
    if core.add(t.states,e,s) {return true}
    core.report(t.problems,e,"scene.mover_state","out of memory for mover playback")
    return false
}

@(step="fixed",stage="apply",after="signals_dispatch")
mover_commands :: proc(t:Mover_Tables,events:core.Ref(Signal_Events),
    transforms:^core.Table(core.Transform,.Read),time:core.Time,
) {
    if !time.playing || !(time.dt>0) {return}
    for item in events.items {
        if item.component!=SIGNAL_ANY && item.component!=SIGNAL_MOVER {continue}
        e:=item.target
        row:=core.row_of(t.movers,e)
        if row<0 {continue}
        m:=&t.movers.values[row]
        if !mover_valid(m) {continue}
        if item.index>i32(m.point_count) {
            core.report(t.problems,e,"scene.mover_index","choose a Mover point from 0 to %d",m.point_count)
            continue
        }
        was,exists:=core.peek(t.states,e)
        next:=was
        if !exists {next.origin=core.get(transforms,e) or_continue}
        started:=mover_command(m,&next,item,time)
        if started && !mover_path_valid(m) {
            core.report(t.problems,e,"scene.mover_point","use finite poses and a nonzero axis for each turn")
            continue
        }
        if exists && was==next || !mover_store(t,e,next,exists) {continue}
        if started {emit(t.requests,t.bindings,e,.On_Started)}
        if item.action==.Reset {emit(t.requests,t.bindings,e,.On_Reset)}
    }
}

Mover_Tick :: struct {
    pose:core.Transform,
    at,span:u64, // ticks along the path and per segment
    reached,completed:bool,
    snap,ok:bool,
}

// Advance one tick without writing tables or dispatching the resulting events.
// A fresh playback starts at s.origin, with the same delays as an activation.
mover_tick :: proc(m:^Mover,s:^Mover_State,time:core.Time,start,owned:bool) -> (r:Mover_Tick) {
    if m==nil || s==nil || !mover_valid(m) || !(time.dt>0) {return}
    if start {
        if !mover_path_valid(m) {return}
        mover_command(m,s,{action=.Activate,index=-1},time)
    }
    if s.destination>m.point_count {
        s.destination,s.directed=m.point_count,true
    }
    r.span=mover_span(m,time)
    r.at,_=mover_at(m,s^,time.tick,r.span)
    r.pose,r.ok=mover_pose(m,s.origin,r.at,r.span)
    r.snap=s.status==.Idle || m.step
    if !r.ok || s.status!=.Playing || time.tick<=s.anchor_tick ||
       time.tick-s.anchor_tick<=u64(s.delay) {return}
    // A closed loop (including complete turns) keeps carrying its riders across zero.
    if !s.reverse && !s.directed && s.segment==m.point_count &&
       time.tick-s.anchor_tick==u64(s.delay)+1 {
        last,_:=mover_pose(m,s.origin,u64(m.point_count)*r.span,r.span)
        delta:=last.rotation*conj(s.origin.rotation)
        r.snap||=last.position!=s.origin.position || abs(delta.w)<1-1e-6
    }
    if !owned || r.at%r.span!=0 {return}
    r.reached=true
    if r.at!=u64(s.destination)*r.span {return}
    if !s.directed && !s.reverse && m.bounce {
        s.destination,s.reverse=0,true
        mover_anchor(s,time.tick,r.at,r.span,core.ticks_of(time,m.bounce_delay))
        return
    }
    r.completed=true
    if !s.directed && m.loop {
        s.destination,s.reverse=m.point_count,false
        mover_anchor(s,time.tick,r.at,r.span,core.ticks_of(time,m.loop_delay))
    } else {
        s.status=.Completed
        mover_anchor(s,time.tick,r.at,r.span)
    }
    return
}

@(step="fixed",stage="apply",after="mover_commands")
mover_step :: proc(t:Mover_Tables,targets:^core.Table(Mover_Target),
    placer:core.Placer,remotes:^core.Table(core.Remote,.Read),
    poses:^core.Table(core.Pose_Target,.Read),time:core.Time,
) {
    if !time.playing || !(time.dt>0) {return}
    transforms:=placer.transforms
    for e in t.states.entities {
        if core.raw_row(core.raw(t.movers),e)<0 && core.owned(remotes,e) {core.remove(t.states,e)}
    }
    for e in targets.entities {
        if !core.has(t.movers,e) {core.remove(targets,e)}
    }
    it:=core.rows(t.movers)
    for e,mover in core.each(&it) {
        m:=mover.ptr
        held:=core.has(targets,e)
        keep:=false
        defer if held && !keep {core.remove(targets,e)}
        // Network interpolation owns the display clock of a following replica.
        if target,has:=core.get(poses,e);has && target.follow {continue}
        if !mover_valid(m) {
            core.report(t.problems,e,"scene.mover","set 1 to %d points, positive duration and nonnegative delays",MOVER_POINTS)
            continue
        }
        was,exists:=core.get(t.states,e)
        s:=was
        owned:=core.owned(remotes,e)
        if !exists {
            if !owned || !m.auto_start {continue}
            s.origin=core.get(transforms,e) or_continue
        } else if (s.status==.Idle || s.status==.Completed) && s.anchor_tick!=time.tick {
            continue
        }
        tick:=mover_tick(m,&s,time,!exists,owned)
        if !tick.ok {
            core.report(t.problems,e,"scene.mover_point","use finite poses and a nonzero axis for each turn")
            continue
        }
        if owned && (!exists || was!=s) && !mover_store(t,e,s,exists) {continue}
        if !exists {emit(t.requests,t.bindings,e,.On_Started)}
        if tick.reached {emit(t.requests,t.bindings,e,.On_Point_Reached)}
        if tick.completed {emit(t.requests,t.bindings,e,.On_Completed)}
        pose,snap:=tick.pose,tick.snap
        current:=core.get(transforms,e) or_continue
        if snap && owned && current!=pose {
            parent,_:=core.get(placer.parents,e)
            frame,_:=core.world_of(transforms,placer.parents,parent.entity)
            world:=mm.transform_compose(frame,core.to_math(pose))
            if !core.place(placer,e,world.position,world.rotation,at_rest=true) {
                core.report(t.problems,e,"scene.mover_place","check the scale of the mover's parents")
                continue
            }
        }
        if core.owner(transforms,e)==0 {
            if current!=pose {core.free(transforms,e)^=pose}
            continue
        }
        target:=Mover_Target{pose,s.status==.Idle || s.status==.Completed}
        if held {
            old,_:=core.get(targets,e)
            if old!=target {core.edit(targets,e)^=target}
        } else if !core.add(targets,e,target) {
            core.report(t.problems,e,"scene.mover_target","out of memory for a mover target")
        }
        keep=true
    }
}
