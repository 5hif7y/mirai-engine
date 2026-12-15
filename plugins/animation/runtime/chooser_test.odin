package anim

import "core:testing"
import "mirai:std/base"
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
    trace:Chooser_Trace
    for c in ([]struct {q:Chooser_Query,result:Chooser_Result}{
        {query,.Selected},{{GROUND,3,1,-1},.Selected},{{GROUND,3,1,-2},.Selected},
        {{AIR,3,2,-1},.Mode},{{GROUND,7,2,-1},.Exclude_Tags},{{GROUND,2,2,-1},.Tags},
        {{GROUND,3,.9,-1},.Min_Speed},{{GROUND,3,2.1,-1},.Max_Speed},{{GROUND,3,2,1},.Angle},
    }) {
        index,_,ok:=chooser_select(rows[:],c.q,trace=&trace)
        testing.expect(t,ok && index==(1 if c.result==.Selected else 2))
        testing.expect(t,trace.winner==index && trace.count==3 && trace.rows[1]==c.result &&
            trace.rows[0]==.Priority && trace.rows[2]==(.Earlier_Row if index==1 else .Selected))
    }
    fallback:=Chooser_Row{fallback=true,priority=10}
    testing.expect(t,!chooser_check({fallback,fallback}) && !chooser_check({{fallback=true,tags=1}}))
    for choices in ([][]Chooser_Row{{fallback,rows[1]},{rows[1],fallback}}) {
        testing.expect(t,chooser_check(choices))
        for q in ([]Chooser_Query{query,{}}) {
            index,row,ok:=chooser_select(choices,q)
            chooser_select(choices,q,trace=&trace)
            testing.expect(t,ok && row.fallback==(q=={}) && trace.winner==index &&
                trace.rows[index]==.Selected && trace.rows[1-index]==(.Mode if row.fallback else .Normal_Match))
        }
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

@(test)
chooser_matches_all_named_parameters_in_closed_ranges :: proc(t:^testing.T) {
    row:=CHOOSER_ROW_DEFAULT
    row.filters={{min=2,max=2},{min=0,max=.3}}
    base.text_set(row.filters[0].name[:],"weapon")
    base.text_set(row.filters[1].name[:],"health")
    testing.expect(t,chooser_check({row}))
    params:=[2]Stack_Parameter{{name=base.name_hash("health")},{name=base.name_hash("weapon")}}
    nan:=f32(0h7fc00000)
    for c in ([]struct {weapon,health:f32,expected:Chooser_Result}{
        {2,0,.Selected},{2,.3,.Selected},{2,.2,.Selected},{2,-.01,.Filter},
        {2,.31,.Filter},{1,.2,.Filter},{2.01,.2,.Filter},{2,nan,.Filter},
    }) {
        params[0].value,params[1].value=c.health,c.weapon
        trace:Chooser_Trace
        _,_,ok:=chooser_select({row},{},params[:],&trace)
        testing.expect_value(t,ok,c.expected==.Selected)
        testing.expect_value(t,trace.rows[0],c.expected)
        testing.expect(t,!params[0].used && !params[1].used)
    }
    _,_,missing:=chooser_select({row},{})
    testing.expect(t,!missing)
    row.filters[0]={}
    _,_,zero:=chooser_select({row},{})
    testing.expect(t,zero)
    row.fallback=true
    testing.expect(t,!chooser_check({row}))
    row.fallback=false
    for bounds in ([][2]f32{{1,0},{nan,1},{0,nan}}) {
        row.filters[1].min,row.filters[1].max=bounds[0],bounds[1]
        testing.expect(t,!chooser_check({row}))
    }
    row.filters[1]={}
    for &b in row.filters[1].name {b='a'}
    testing.expect(t,!chooser_check({row}))
}
