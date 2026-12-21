package anim

import "core:math"
import "core:math/linalg"
import "mirai:core"
import "mirai:std/base"
import mm "mirai:std/math"

Chooser_Target :: enum u8 {Database,Clip,Space}
Chooser_Interrupt :: enum u8 {On_Change,Keep_Current,Force}
CHOOSER_CAPACITY :: 128
CHOOSER_FILTERS :: 4
Chooser_Filter_Names :: [CHOOSER_FILTERS]u64

// Active bounds are inclusive. An open end ignores its bound.
Chooser_Filter :: struct {
    name:[32]u8 `mirai:"text,optional"`,
    min,max:f32 `mirai:"optional"`,
    min_open,max_open:bool `mirai:"optional"`,
}

Chooser_Row :: struct {
    fallback:bool `mirai:"optional"`, // only when no regular row matched
    modes:u32 `mirai:"optional"`, // zero accepts every locomotion mode
    tags,exclude_tags:u64 `mirai:"optional"`,
    min_speed,max_speed:f32 `mirai:"optional,unit=m/s"`, // zero maximum is unbounded
    min_angle,max_angle:f32 `mirai:"optional,angle"`, // signed yaw, both zero accept any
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
Chooser_Query :: struct {mode:u16,tags:u64,speed,angle:f32}
Chooser_Tags_Request :: struct {rig:core.Entity,tags:u64}

// Replaces the persistent tags of this rig. A goal can add tags for just one tick.
chooser_tags :: proc(requests:^Animation_Requests,rig:core.Entity,tags:u64) {
    if requests==nil {return}
    if rig==core.NONE {core.refuse(&requests.chooser_tags);return}
    core.offer(&requests.chooser_tags,Chooser_Tags_Request{rig,tags})
}

@(private)
chooser_tags_take :: proc(requests:^Animation_Requests,animations:^core.Table(Animation,.Read),
    playback:^Playback,problems:^core.Problems) {
    for request in core.take(&requests.chooser_tags) {
        if !core.has(animations,request.rig) {continue}
        if state:=state_get(playback,request.rig);state!=nil {
            state.program.match.tags=request.tags
        } else {memory_problem(problems,request.rig,"its chooser tags")}
    }
}

chooser_check :: proc(rows:[]Chooser_Row) -> bool {
    if len(rows)>CHOOSER_CAPACITY {return false}
    fallback:=false
    for &row in rows {
        if row.fallback {
            if fallback || row.filters!={} || row.modes!=0 || row.tags!=0 || row.exclude_tags!=0 ||
                row.min_speed!=0 || row.max_speed!=0 || row.min_angle!=0 || row.max_angle!=0 {return false}
            fallback=true
        }
        for &f in row.filters {
            if f.name[0]==0 {continue}
            if !blend_text_valid(f.name[:],false) || f.min_open && f.max_open ||
                !f.min_open && !finite(f.min) || !f.max_open && !finite(f.max) ||
                !f.min_open && !f.max_open && f.min>f.max {return false}
        }
        if row.target>max(Chooser_Target) || row.interrupt>max(Chooser_Interrupt) ||
            row.tags&row.exclude_tags!=0 ||
            !finite(row.min_speed) || !finite(row.max_speed) || row.min_speed<0 ||
            row.max_speed!=0 && row.max_speed<row.min_speed ||
            !finite(row.min_angle) || !finite(row.max_angle) || abs(row.min_angle)>mm.PI ||
            abs(row.max_angle)>mm.PI ||
            !finite(row.fade) || row.fade<0 && row.fade!= -1 || !finite(row.speed) {return false}
        if row.target==.Clip {
            if !blend_text_valid(row.clip[:],false) || row.speed<=0 {return false}
        } else if row.clip!={} {return false}
        if row.target==.Space {if !blend_text_valid(row.space[:],false) || row.speed<=0 {return false}} else if row.space!={} {return false}
    }
    return true
}

Chooser_Result :: enum u8 {
    Selected, Mode, Tags, Exclude_Tags, Min_Speed, Max_Speed, Angle, Filter,
    Priority, Earlier_Row, Normal_Match,
}

Chooser_Trace :: struct {
    winner:int, // -1 when none matched
    count:int,
    rows:[CHOOSER_CAPACITY]Chooser_Result,
}

@(private)
chooser_condition :: proc(row:^Chooser_Row,q:Chooser_Query) -> Chooser_Result {
    if row.modes!=0 && row.modes&(u32(1)<<q.mode)==0 {return .Mode}
    if q.tags&row.tags!=row.tags {return .Tags}
    if q.tags&row.exclude_tags!=0 {return .Exclude_Tags}
    if q.speed<row.min_speed {return .Min_Speed}
    if row.max_speed>0 && q.speed>row.max_speed {return .Max_Speed}
    low,high:=row.min_angle,row.max_angle
    if low>high {
        if q.angle<low && q.angle>high {return .Angle}
    } else if (low!=0 || high!=0) && (q.angle<low || q.angle>high) {return .Angle}
    return .Selected
}

// Equal priorities keep the first matching row in authoring order.
// Tracing replays selection without changing the live parameter diagnostics.
chooser_select :: proc(rows:[]Chooser_Row,query:Chooser_Query,params:[]Stack_Parameter=nil,
    trace:^Chooser_Trace=nil,filter_names:[]Chooser_Filter_Names=nil) ->
    (index:int,row:Chooser_Row,ok:bool) {
    index=-1
    if trace!=nil {trace^={winner=-1}}
    if len(filter_names)!=0 && len(filter_names)!=len(rows) {return}
    if len(rows)>CHOOSER_CAPACITY || query.mode>31 || !finite(query.speed) || query.speed<0 ||
        !finite(query.angle) || abs(query.angle)>mm.PI {return}
    fallback:=-1
    for &candidate,i in rows {
        if candidate.fallback {fallback=i;continue}
        // A set value must persist even while mode, priority or another filter rules out its row.
        matches:=true
        for &f,j in candidate.filters {
            if f.name[0]==0 {continue}
            name:=filter_names[i][j] if len(filter_names)>0 else base.name_hash(base.text_get(f.name[:]))
            value,_:=stack_parameter(params,name,mark_used=trace==nil)
            if !(f.min_open || value>=f.min) || !(f.max_open || value<=f.max) {matches=false}
        }
        if trace==nil && index>=0 && candidate.priority<=rows[index].priority {continue}
        result:=chooser_condition(&candidate,query)
        if result==.Selected && !matches {result=.Filter}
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

@(private)
chooser_query :: proc(goal:Match_Goal,tags:u64,facing:mm.Vec3) -> Chooser_Query {
    velocity:=mm.Vec3{goal.velocity.x,0,goal.velocity.z}
    travel:=mm.Vec3{goal.desired.x,0,goal.desired.z}
    if travel=={} {travel=velocity}
    forward:=mm.Vec3{facing.x,0,facing.z}
    angle:f32
    if travel!={} && forward!={} {
        angle=math.atan2(linalg.cross(forward,travel).y,linalg.dot(forward,travel))
    }
    return {goal.mode,tags|goal.tags,linalg.length(velocity),angle}
}
