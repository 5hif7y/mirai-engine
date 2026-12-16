package mirai_net

import "core:math"
import "core:mem"
import "core:testing"

@(test)
smoothing_keeps_the_picture_still_through_a_correction_and_fades_it_out :: proc(t:^testing.T) {
    s:Smoothing
    smoothing_init(&s,0.1,4)
    turned:quaternion128=quaternion(w=math.cos(f32(0.4)),x=0,y=math.sin(f32(0.4)),z=0)
    straight:quaternion128=quaternion(w=1,x=0,y=0,z=0)
    // Where an object simulated at a pose is drawn: with what is left of the error.
    drawn :: proc(s:^Smoothing,position:[3]f32,rotation:quaternion128) -> ([3]f32,quaternion128) {return position+s.offset,s.rotation*rotation}
    smoothing_correct(&s,{1,0,0},{2,0,1},turned,straight)
    position,rotation:=drawn(&s,{2,0,1},straight)
    testing.expect(t,abs(position.x-1)<1e-5 && abs(position.z)<1e-5)
    testing.expect(t,abs(rotation.y-turned.y)<1e-5 && abs(rotation.w-turned.w)<1e-5)
    smoothing_update(&s,0.1)
    position,_=drawn(&s,{2,0,1},straight)
    testing.expect(t,abs(position.x-1.5)<1e-4 && abs(position.z-0.5)<1e-4)
    for _ in 0..<100 {smoothing_update(&s,0.05)}
    position,rotation=drawn(&s,{2,0,1},straight)
    testing.expect(t,abs(position.x-2)<1e-4 && abs(rotation.w-1)<1e-4 && abs(rotation.y)<1e-3)
    testing.expect_value(t,s.fading,f32(0))
    // An error that asks to fade slower slows the one under way, and a faster one after it does not speed it up.
    smoothing_correct(&s,{0,0,0},{1,0,0},straight,straight)
    smoothing_correct(&s,{0,0,0},{1,0,0},straight,straight,0.4)
    smoothing_correct(&s,{0,0,0},{1,0,0},straight,straight)
    smoothing_update(&s,0.4)
    testing.expect(t,abs(s.offset.x+1.5)<1e-4,"three meters of error halve in the longest half life asked")
    for _ in 0..<100 {smoothing_update(&s,0.4)}
    testing.expect_value(t,s.offset,[3]f32{0,0,0})
    smoothing_correct(&s,{0,0,0},{1,0,0},straight,straight)
    smoothing_update(&s,0.1)
    testing.expect(t,abs(s.offset.x+0.5)<1e-4,"once it is gone, the next fades at its own pace")
    for _ in 0..<100 {smoothing_update(&s,0.1)}
    // Too far to slide: show it where it is.
    smoothing_correct(&s,{0,0,0},{10,0,0},straight,straight)
    testing.expect_value(t,s.offset,[3]f32{0,0,0})
}

// A display held max(spacing-1,0) ticks behind, as a client holds a replica,
// reaches a snapshot as the next one arrives when the spacing is the cadence.
@(test)
interpolation_spacing_is_the_cadence_of_the_states_and_not_the_rest_between_them :: proc(t:^testing.T) {
    Case :: struct {
        name:string,
        head:[]u32,  // ticks between the first snapshots,
        cycle:[]u32, // and then between the rest, `cycles` times over
        cycles:int,
        peak:f32,           // the most the spacing ever says
        lowest,highest:f32, // what it says at the end
        late:f32,           // the most ticks that display runs past the newest snapshot in the later half of the cycles; negative: not looked at
    }
    cases:=[]Case{
        {"one rest",{1,1,1,300},{1},8,1,1,1,-1},
        {"two rests in a row",{1,1,1,300,300},{1},8,1,1,1,-1},
        {"two rests before any cadence",{300,300},{1},8,1,1,1,-1},
        {"a pause no cadence explains",{1,1,1,40},{1},8,1,1,1,-1},
        {"every third state lost",{},{1,2},20,2,1.8,2,0.25},
        {"two of every three states lost",{},{2,6},20,6,5.4,6,0.5},
        {"sixty a second",{},{1},20,1,1,1,0},
        {"twenty a second",{},{3},20,3,3,3,0},
        {"ten a second",{},{6},20,6,6,6,0},
        {"ten a second around a rest",{6,6,6,300},{6},8,6,6,6,-1},
        {"ten a second around a pause",{6,6,6,30},{6},8,6,6,6,-1},
        {"slower from now on",{1,1,1},{6},8,6,6,6,-1},
        {"faster from now on",{6,6,6},{1},24,6,1,1.3,-1},
    }
    for c in cases {
        i:Interpolation
        if !testing.expect_value(t,interpolation_init(&i,{state_size=1,capacity=1,rest=60}),Error.None) {return}
        defer interpolation_destroy(&i)
        slot,_:=interpolation_add(&i)
        tick:=u32(1)
        interpolation_push(&i,slot,tick,[]u8{0})
        peak,late:f32
        for n in 0..<len(c.head)+len(c.cycle)*c.cycles {
            gap:=n<len(c.head)?c.head[n]:c.cycle[(n-len(c.head))%len(c.cycle)]
            // Where the display is as this snapshot arrives, past the one before.
            if n>=len(c.head)+len(c.cycle)*c.cycles/2 {late=max(late,f32(gap-1)-max(interpolation_spacing(&i,slot)-1,0))}
            tick+=gap
            testing.expect(t,interpolation_push(&i,slot,tick,[]u8{0}))
            peak=max(peak,interpolation_spacing(&i,slot))
        }
        spacing:=interpolation_spacing(&i,slot)
        testing.expectf(t,peak<=c.peak,"%s: the spacing said %v ticks, over %v",c.name,peak,c.peak)
        testing.expectf(t,spacing>=c.lowest && spacing<=c.highest,"%s: the spacing ends at %v ticks, outside %v..%v",c.name,spacing,c.lowest,c.highest)
        if c.late>=0 {testing.expectf(t,late<=c.late+1e-4,"%s: the display ran %v ticks past the newest snapshot, over %v",c.name,late,c.late)}
        interpolation_clear(&i,slot)
        testing.expect_value(t,interpolation_spacing(&i,slot),f32(0))
    }
}

@(test)
interpolation_returns_the_two_snapshots_around_a_tick :: proc(t:^testing.T) {
    i:Interpolation
    testing.expect_value(t,interpolation_init(&i,{state_size=0,capacity=2}),Error.Invalid)
    testing.expect_value(t,interpolation_init(&i,{state_size=size_of(Test_Transform),capacity=2,depth=4}),Error.None)
    defer interpolation_destroy(&i)
    a,_:=interpolation_add(&i)
    b,_:=interpolation_add(&i)
    _,third:=interpolation_add(&i)
    testing.expect(t,!third && a!=b)
    snapshot :: proc(x:f32,angle:f32) -> Test_Transform {
        return {position={x,0,0},rotation=quaternion(w=math.cos(angle*0.5),x=0,y=math.sin(angle*0.5),z=0)}
    }
    _,_,_,empty:=interpolation_sample(&i,a,5)
    testing.expect_value(t,empty,Interpolation_Status.Empty)
    for tick,n in ([?]u32{10,12,16}) {
        state:=snapshot(f32(tick),f32(n))
        testing.expect(t,interpolation_push(&i,a,tick,mem.ptr_to_bytes(&state)))
    }
    stale:=snapshot(0,0)
    testing.expect(t,!interpolation_push(&i,a,12,mem.ptr_to_bytes(&stale)))
    testing.expect(t,!interpolation_push(&i,a,17,mem.ptr_to_bytes(&stale)[:8]))
    from,to,alpha,status:=interpolation_sample(&i,a,13)
    testing.expect_value(t,status,Interpolation_Status.Between)
    testing.expect(t,abs(alpha-0.25)<1e-6)
    testing.expect(t,(^Test_Transform)(raw_data(from)).position.x==12 && (^Test_Transform)(raw_data(to)).position.x==16)
    _,_,_,status=interpolation_sample(&i,a,11)
    testing.expect_value(t,status,Interpolation_Status.Between)
    from,_,_,status=interpolation_sample(&i,a,3)
    testing.expect(t,status==.Before && (^Test_Transform)(raw_data(from)).position.x==10)
    from,_,alpha,status=interpolation_sample(&i,a,16.5)
    testing.expect(t,status==.After && (^Test_Transform)(raw_data(from)).position.x==16 && alpha==0.5)
    // The first two gaps say it: the shorter of them.
    testing.expect_value(t,interpolation_spacing(&i,a),f32(2))
    newest,newest_tick,_:=interpolation_newest(&i,a)
    testing.expect(t,newest_tick==16 && (^Test_Transform)(raw_data(newest)).position.x==16)
    // Only the last four are kept.
    for tick in u32(17)..=20 {
        state:=snapshot(f32(tick),0)
        interpolation_push(&i,a,tick,mem.ptr_to_bytes(&state))
    }
    from,_,_,status=interpolation_sample(&i,a,12)
    testing.expect(t,status==.Before && (^Test_Transform)(raw_data(from)).position.x==17)
    // Gaps of one tick bring it down an eighth of the way each.
    testing.expect(t,interpolation_spacing(&i,a)<2 && interpolation_spacing(&i,a)>1)
    _,_,_,status=interpolation_sample(&i,b,12)
    testing.expect_value(t,status,Interpolation_Status.Empty)
    interpolation_clear(&i,a)
    _,_,_,status=interpolation_sample(&i,a,18)
    testing.expect_value(t,status,Interpolation_Status.Empty)
    interpolation_remove(&i,a)
    again,ok:=interpolation_add(&i)
    testing.expect(t,ok && again==a)
}
