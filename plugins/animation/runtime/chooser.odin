package anim

import "core:math"
import "core:math/linalg"
import "mirai:core"
import "mirai:std/base"
import mm "mirai:std/math"

Chooser_Target :: enum u8 {Database,Clip}
Chooser_Interrupt :: enum u8 {On_Change,Keep_Current,Force}
CHOOSER_CAPACITY :: 128

Chooser_Row :: struct {
    modes:u32 `mirai:"optional"`, // zero accepts every locomotion mode
    tags,exclude_tags:u64 `mirai:"optional"`,
    min_speed,max_speed:f32 `mirai:"optional,unit=m/s"`, // zero maximum is unbounded
    min_angle,max_angle:f32 `mirai:"optional,angle"`, // signed yaw, both zero accept any
    target:Chooser_Target `mirai:"optional"`,
    library:base.Asset_Id `mirai:"optional,kind=.anim"`,
    clip:[64]u8 `mirai:"text,optional"`,
    loop:bool `mirai:"optional"`,
    speed:f32 `mirai:"optional"`,
    interrupt:Chooser_Interrupt `mirai:"optional"`,
    fade:f32 `mirai:"optional,min=-1,unit=s"`,
    priority:i16 `mirai:"optional"`,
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
    for &row in rows {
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
    }
    return true
}

// Equal priorities keep the first matching row in authoring order.
chooser_select :: proc(rows:[]Chooser_Row,query:Chooser_Query) -> (index:int,row:Chooser_Row,ok:bool) {
    index=-1
    if len(rows)>CHOOSER_CAPACITY || query.mode>31 || !finite(query.speed) || query.speed<0 ||
        !finite(query.angle) || abs(query.angle)>mm.PI {return}
    for &candidate,i in rows {
        if ok && candidate.priority<=row.priority ||
            candidate.modes!=0 && candidate.modes&(u32(1)<<query.mode)==0 ||
            query.tags&candidate.tags!=candidate.tags || query.tags&candidate.exclude_tags!=0 ||
            query.speed<candidate.min_speed ||
            candidate.max_speed>0 && query.speed>candidate.max_speed {continue}
        low,high:=candidate.min_angle,candidate.max_angle
        if low>high {
            if query.angle<low && query.angle>high {continue}
        } else if (low!=0 || high!=0) && (query.angle<low || query.angle>high) {continue}
        index,row,ok=i,candidate,true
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
