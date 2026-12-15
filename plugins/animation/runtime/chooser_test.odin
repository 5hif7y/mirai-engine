package anim

import "core:testing"
import mm "mirai:std/math"

@(test)
chooser_filters_horizontal_motion_tags_and_signed_yaw_in_authoring_order :: proc(t:^testing.T) {
    GROUND,AIR :: u16(1),u16(0)
    rows:=[3]Chooser_Row{
        {priority=-1},
        {modes=1<<GROUND,tags=3,exclude_tags=4,min_speed=1,max_speed=2,min_angle=-2,max_angle=-1},
        {priority=0},
    }
    testing.expect(t,chooser_check(rows[:]))
    goal:=Match_Goal{mode=GROUND,tags=2,velocity={0,8,-2},desired={1,0,0}}
    query:=chooser_query(goal,1,mm.FORWARD)
    testing.expect(t,query.speed==2 && abs(query.angle+mm.PI/2)<1e-5)
    for q,i in ([]Chooser_Query{query,{GROUND,3,1,-1},{GROUND,3,1,-2},{AIR,3,2,-1},
        {GROUND,7,2,-1},{GROUND,2,2,-1},{GROUND,3,.9,-1},{GROUND,3,2.1,-1},{GROUND,3,2,1}}) {
        index,_,ok:=chooser_select(rows[:],q)
        testing.expect(t,ok && index==(1 if i<3 else 2))
    }
    rows[0].priority=1
    index,_,_:=chooser_select(rows[:],query)
    testing.expect_value(t,index,0)
    testing.expect_value(t,chooser_query({},0,mm.FORWARD).angle,f32(0))
    back:=CHOOSER_ROW_DEFAULT
    back.min_angle,back.max_angle=2.36,-2.36
    testing.expect(t,chooser_check({back}))
    for angle in ([?]f32{mm.PI,-mm.PI,2.36,-2.36,2,-2,0}) {
        _,_,matched:=chooser_select({back},{angle=angle})
        testing.expect(t,matched==(abs(angle)>=2.36))
    }
    nan:=f32(0h7fc00000)
    for row in ([]Chooser_Row{{min_speed=-1},{min_speed=2,max_speed=1},{min_angle=4},{max_angle=-4},
        {min_angle=-4},{max_angle=4},{min_angle=nan},{speed=nan},{fade=-.5},{fade=-2},{fade=nan},{interrupt=Chooser_Interrupt(5)},{target=.Clip},{target=Chooser_Target(9)},
        {target=.Clip,clip={0='x'}},{clip={0='x'}},{tags=1,exclude_tags=1}}) {
        testing.expect(t,!chooser_check({row}))
    }
    for invalid in ([]Chooser_Query{{mode=32},{speed=-1},{speed=nan},{angle=nan},
        {angle=-4},{angle=4}}) {
        index,_,matched:=chooser_select(rows[:],invalid)
        testing.expect(t,!matched && index== -1)
    }
    too_many:[CHOOSER_CAPACITY+1]Chooser_Row
    testing.expect(t,!chooser_check(too_many[:]))
    _,_,matched:=chooser_select(too_many[:],query)
    testing.expect(t,!matched)
}

@(test)
chooser_sources_share_the_character_library_capacity :: proc(t:^testing.T) {
    set:=character_set_make({1,1})
    choices:[ANIMATION_SOURCES]Chooser_Row
    for &row,i in choices {
        row=CHOOSER_ROW_DEFAULT
        row.target,row.clip,row.library=.Clip,{0='a'},{1,u64(i+2)}
    }
    set.chooser=choices[:]
    testing.expect(t,!character_check(set))
    choices[0].library=set.info.animation
    testing.expect(t,character_check(set))
    choices[0]=CHOOSER_ROW_DEFAULT
    testing.expect(t,!character_check(set))
}
