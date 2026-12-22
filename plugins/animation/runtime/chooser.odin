package anim

import "core:math"
import "core:math/linalg"
import "mirai:std/base"
import mm "mirai:std/math"

Chooser_Target :: enum u8 {Database,Clip,Space}
Chooser_Interrupt :: enum u8 {On_Change,Keep_Current,Force}
CHOOSER_CAPACITY :: 128
CHOOSER_FILTERS :: 6
// What the engine measures of the body a rig follows: parameters by these names in filters and in the
// axes of spaces, which set replaces when the game gives one itself.
Motion_Measure :: enum u8 {
    None,
    Speed, // m/s across the ground
    Angle, // radians from where it faces to where it is asked to go, or goes when it is asked nothing: positive to the left, +-pi behind
    Turn,  // radians per second it turns, positive to the left
    Climb, // m/s up
}
MOTION_MEASURES :: [Motion_Measure]string{.None="",.Speed="speed",.Angle="angle",.Turn="turn",.Climb="climb"}
// The name of a parameter as the runtime reads it.
Parameter_Name :: struct {hash:u64,measure:Motion_Measure}
Chooser_Filter_Names :: [CHOOSER_FILTERS]Parameter_Name

parameter_name :: proc(text:string) -> (name:Parameter_Name) {
    if text=="" {return}
    name.hash=base.name_hash(text)
    for measure,kind in MOTION_MEASURES {if measure==text {name.measure=kind}}
    return
}

// Both bounds are inclusive. An open end ignores its bound. For angle, min over max is the arc behind.
Chooser_Filter :: struct {
    name:[32]u8 `mirai:"text,optional"`,
    min,max:f32 `mirai:"optional"`,
    min_open,max_open:bool `mirai:"optional"`,
}

Chooser_Row :: struct {
    fallback:bool `mirai:"optional"`, // only when no regular row matched
    modes:u32 `mirai:"optional"`, // zero accepts every locomotion mode
    target:Chooser_Target `mirai:"optional"`,
    library:base.Asset_Id `mirai:"optional,kind=.anim"`,
    clip:[64]u8 `mirai:"text,optional"`,
    space:[32]u8 `mirai:"text,optional"`, // Space: the space of the set whose clips play in phase, at the place its axes are set to
    loop:bool `mirai:"optional"`,
    speed:f32 `mirai:"optional"`,
    interrupt:Chooser_Interrupt `mirai:"optional"`,
    fade:f32 `mirai:"optional,min=-1,unit=s"`,
    priority:i16 `mirai:"optional"`,
    filters:[CHOOSER_FILTERS]Chooser_Filter `mirai:"optional"`,
}
CHOOSER_ROW_DEFAULT :: Chooser_Row{loop=true,speed=1,fade=-1}
// What a row is chosen by besides what set gave: the mode of the body and its measures.
Chooser_Query :: struct {mode:u16,measures:[Motion_Measure]f32}

// The value of a parameter: what set gave it, else what the engine measures by that name; 0 for none.
@(private)
parameter_value :: proc "contextless" (params:[]Stack_Parameter,name:Parameter_Name,measures:[Motion_Measure]f32,mark_used:=true) -> f32 {
    if value,given:=stack_parameter(params,name.hash,mark_used);given {return value}
    measures:=measures
    return measures[name.measure]
}

chooser_check :: proc(rows:[]Chooser_Row) -> bool {
    if len(rows)>CHOOSER_CAPACITY {return false}
    fallback:=false
    for &row in rows {
        if row.fallback {
            if fallback || row.filters!={} || row.modes!=0 {return false}
            fallback=true
        }
        for &f in row.filters {
            if f.name[0]==0 {continue}
            if !blend_text_valid(f.name[:],false) || f.min_open && f.max_open ||
                !f.min_open && !finite(f.min) || !f.max_open && !finite(f.max) {return false}
            angle:=parameter_name(base.text_get(f.name[:])).measure==.Angle
            if angle && (!f.min_open && abs(f.min)>mm.PI || !f.max_open && abs(f.max)>mm.PI) ||
                !angle && !f.min_open && !f.max_open && f.min>f.max {return false}
        }
        if row.target>max(Chooser_Target) || row.interrupt>max(Chooser_Interrupt) ||
            !finite(row.fade) || row.fade<0 && row.fade!= -1 || !finite(row.speed) {return false}
        if row.target==.Clip {
            if !blend_text_valid(row.clip[:],false) || row.speed<=0 {return false}
        } else if row.clip!={} {return false}
        if row.target==.Space {if !blend_text_valid(row.space[:],false) || row.speed<=0 {return false}} else if row.space!={} {return false}
    }
    return true
}

Chooser_Result :: enum u8 {
    Selected, Mode, Filter,
    Priority, Earlier_Row, Normal_Match,
}

Chooser_Trace :: struct {
    winner:int, // -1 when none matched
    count:int,
    rows:[CHOOSER_CAPACITY]Chooser_Result,
}

// Whether a value is in the range of a filter; a range of an angle whose min is over its max wraps
// through +-pi.
@(private)
filter_passes :: proc "contextless" (f:Chooser_Filter,value:f32) -> bool {
    above,below:=f.min_open || value>=f.min,f.max_open || value<=f.max
    return above || below if !f.min_open && !f.max_open && f.min>f.max else above && below
}

// Equal priorities keep the first matching row in authoring order.
// Tracing replays selection without changing the live parameter diagnostics.
chooser_select :: proc(rows:[]Chooser_Row,query:Chooser_Query,params:[]Stack_Parameter=nil,
    trace:^Chooser_Trace=nil,filter_names:[]Chooser_Filter_Names=nil) ->
    (index:int,row:Chooser_Row,ok:bool) {
    index=-1
    if trace!=nil {trace^={winner=-1}}
    if len(filter_names)!=0 && len(filter_names)!=len(rows) {return}
    if len(rows)>CHOOSER_CAPACITY || query.mode>31 {return}
    for value in query.measures {if !finite(value) {return}}
    fallback:=-1
    for &candidate,i in rows {
        if candidate.fallback {fallback=i;continue}
        // A set value must persist even while mode, priority or another filter rules out its row.
        matches:=true
        for &f,j in candidate.filters {
            if f.name[0]==0 {continue}
            name:=filter_names[i][j] if len(filter_names)>0 else parameter_name(base.text_get(f.name[:]))
            if !filter_passes(f,parameter_value(params,name,query.measures,mark_used=trace==nil)) {matches=false}
        }
        if trace==nil && index>=0 && candidate.priority<=rows[index].priority {continue}
        result:Chooser_Result=.Selected if matches else .Filter
        if candidate.modes!=0 && candidate.modes&(u32(1)<<query.mode)==0 {result=.Mode}
        if trace!=nil {trace.rows[i]=result}
        if result==.Selected && (index<0 || candidate.priority>rows[index].priority) {index=i}
    }
    if index<0 {index=fallback}
    if index>=0 {row,ok=rows[index],true}
    if trace!=nil {
        trace.winner,trace.count=index,len(rows)
        for &result,i in trace.rows[:trace.count] {
            if i==index || result!=.Selected {continue}
            if rows[i].fallback {result=.Normal_Match}
            else {result=.Earlier_Row if rows[i].priority==row.priority else .Priority}
        }
    }
    return
}

// before: the measures of the last tick, which a tick without time keeps the turn of; yaw: where the
// rig faced then, nil in its first.
@(private)
chooser_query :: proc "contextless" (goal:Match_Goal,facing:mm.Vec3,dt:f32,before:Chooser_Query,yaw:^Maybe(f32)) -> (query:Chooser_Query) {
    velocity:=mm.Vec3{goal.velocity.x,0,goal.velocity.z}
    travel:=mm.Vec3{goal.desired.x,0,goal.desired.z}
    if travel=={} {travel=velocity}
    forward:=mm.Vec3{facing.x,0,facing.z}
    query.mode=goal.mode
    query.measures[.Speed]=linalg.length(velocity)
    query.measures[.Climb]=goal.velocity.y
    if forward=={} {return}
    if travel!={} {query.measures[.Angle]=math.atan2(linalg.cross(forward,travel).y,linalg.dot(forward,travel))}
    now:=mm.yaw_of_direction(forward)
    if was,faced:=yaw^.?;faced {query.measures[.Turn]=mm.angle_delta(was,now)/dt if dt>0 else before.measures[.Turn]}
    yaw^=now
    return
}
