package behavior_editor

import "core:fmt"
import "core:strings"
import "core:testing"
import "mirai:core"
import "mirai:editor"
import "mirai:editor/api"
import "mirai:editor/history"
import "mirai:host"
import "mirai:platform"
import "mirai:std/ai"
import "mirai:std/base"
import mm "mirai:std/math"
import "mirai:std/serial"
import behavior "plugins:behavior/runtime"
import nav "plugins:navigation/runtime"
import phys "plugins:physics/runtime"

// A guard walks until tick HISTORY_RUN_FROM, when running scores above walking and interrupts it.
@(private) Guard_Action :: enum u16 {Walk,Run}
@(private="file") HISTORY_RUN_FROM :: 10

@(private)
@(test_world,shared="History_Test_Shared",editor="History_Test_Editor")
History_Test_World :: struct {
    using world:Test_World,
    ids:core.Table(core.Id),transforms:core.Table(core.Transform),parents:core.Table(core.Parent),worlds:core.Table(core.World_Transform),
    names:core.Table(core.Name),agents:core.Table(behavior.Mind_Agent),
    mind_states:core.Table(behavior.Mind_State),objects:core.Table(behavior.Smart_Object),
    states:core.Table(behavior.Smart_State),claims:behavior.Claims,
    disabled:core.Table(core.Disabled),fars:core.Table(nav.Nav_Far),paths:core.Table(nav.Nav_Path),
    perceivers:core.Table(behavior.Perceiver),perceptions:core.Table(behavior.Perception),
    characters:core.Table(phys.Character_State),navigation:nav.Navigation,
    hierarchy:core.Hierarchy,propagation:core.Propagation,jumps:core.Jumps,
    time:core.Time,frame:core.Frame_Time,input:core.Input,world_id:core.World_Id,
}
@(private) History_Test_Shared :: struct {
    minds:behavior.Minds,
    explain:core.By_World(behavior.Mind_Explain),
    problems:core.By_World(core.Problems),
}
@(private) History_Test_Editor :: struct {api:editor.Api,behavior:Behavior_Api}

@(private="file")
guard_act :: proc(a:^ai.Act(Guard_Action)) -> ai.Status {return .Running}

@(private="file")
guard_think :: proc(t:^ai.Think(Guard_Action)) {
    ai.propose_factors(t,Guard_Action.Walk,1,ai.factor("pace",2,0.5))
    if t.tick>=HISTORY_RUN_FROM {ai.propose(t,Guard_Action.Run,2)}
}

// The fixed server step for the guard.
@(private="file")
history_test_tick :: proc(data,shared,editor_data,app_data:rawptr) {
    w:=(^History_Test_World)(data)
    acts:=[Guard_Action]proc(a:^ai.Act(Guard_Action)) -> ai.Status{.Walk=guard_act,.Run=guard_act}
    host_data:=(^History_Test_Shared)(shared)
    minds:=Mind_World_Test{world={minds=&host_data.minds,agents=&w.agents,mind_states=&w.mind_states,
        explain=core.by_world_get(&host_data.explain,w.world_id),time=w.time}}
    behavior.minds_run(&minds,"guard",&acts,guard_think)
    core.settle((^host.App)(app_data).info,w,nil)
}

@(private="file") Mind_World_Test :: struct {world:behavior.Mind_World}

// An editor without a window over a world with the guard, whose Play keeps its past.
@(private="file")
History_Test :: struct {
    root:string,
    assets:host.Assets,
    app:host.App,
    session:editor.Session,
    out:serial.Writer,
    p:^platform.Platform,
    info:core.World_Info,
    shared:History_Test_Shared,
    data:rawptr,
    tools:History_Test_Editor,
    edits:history.Edits,
    selection:history.Selection,
    viewport:editor.Viewport,
    gui:editor.Editor_Ui,
    document:editor.Document,
    build:editor.Build_State,
    settings:editor.Play_History,
}

@(private="file")
history_test_open :: proc(t:^testing.T,f:^History_Test) -> bool {
    f.root=base.test_folder(t,"behavior-history")
    if f.root=="" {return false}
    if !testing.expect(t,host.assets_init(&f.assets,{root=f.root,capacity=8,error_capacity=8})) {return false}
    serial.writer_init(&f.out,1<<20)
    error:platform.Error
    f.p,error=platform.create({headless=true,fixed_dt=1.0/60,pacing=platform.Frame_Pacing{}})
    if !testing.expect_value(t,error,platform.Error.None) || f.p==nil {return false}
    described:bool
    f.info,described=test_info(t,History_Test_World)
    if !described {return false}
    f.info.loops[.Game][.Fixed]=history_test_tick
    if !testing.expect(t,core.world_init(&f.info,.Shared,&f.shared,context.allocator)) {return false}
    testing.expect(t,behavior.mind_register(&f.shared.minds,"guard",Guard_Action))
    app:=&f.app
    app.assets,app.allocator=&f.assets,context.allocator
    app.info,app.shared,app.platform,app.tick_dt,app.max_ticks=&f.info,&f.shared,f.p,1.0/60,8
    f.data=host.app_world_create(app)
    w:=(^History_Test_World)(f.data)
    guard:=core.create(&w.entities)
    core.add(&w.ids,guard,{value=17});core.add(&w.names,guard,core.name_make("Guard"))
    core.add(&w.transforms,guard,core.Transform{rotation=1,scale={1,1,1}})
    core.add(&w.agents,guard,behavior.Mind_Agent{mind=behavior.name_make("guard") or_else {}})
    core.settle(&f.info,f.data,nil)
    f.viewport={orbit=editor.ORBIT_DEFAULT}
    f.gui={layout={left_open=true,right_open=true,library_tab=.Content,bottom_open=true}}
    f.settings=editor.PLAY_HISTORY_DEFAULT
    f.settings.on=true
    s:=&f.session
    s.app,s.assets_root,s.mode=&f.app,f.root,.Edit
    s.info,s.edit_world,s.editor_world=&f.info,f.data,&f.tools
    s.edits,s.selection,s.viewport,s.gui,s.document,s.build,s.play_history=&f.edits,&f.selection,&f.viewport,&f.gui,&f.document,&f.build,&f.settings
    history.edits_rebase(&f.edits,editor.edited_world(s))
    opened,problem:=editor.api_open(s,0,true,listen=false)
    if !testing.expectf(t,opened==.None,"%v: %s",opened,problem) {return false}
    editor.api_state(s).poll_temp=context.temp_allocator
    editor.api_state(s).step_frame=history_test_frame
    return true
}

@(private="file")
history_test_close :: proc(f:^History_Test) {
    s:=&f.session
    if f.data!=nil {
        editor.runs_stop(s)
        editor.api_close(s)
        history.edits_free(&f.edits)
        delete(f.selection.entities)
        delete(s.edit_selection.entities)
        host.app_world_scratch_free(&f.app)
        host.app_world_free(&f.app,f.data)
        behavior.minds_free(&f.shared.minds)
        core.world_destroy(&f.info,.Shared,&f.shared)
    }
    delete(f.app.worlds)
    host.app_content_destroy(&f.app)
    serial.writer_destroy(&f.out)
    host.assets_destroy(&f.assets)
    if f.info.sizes[.World]>0 {test_info_destroy(&f.info)}
    if f.p!=nil {platform.destroy(f.p)}
}

@(private="file")
history_test_call :: proc(f:^History_Test,name,params:string) -> (text:string,error:api.Error) {
    st:=editor.api_state(&f.session)
    base.arena_reset(&st.server.scratch);serial.writer_reset(&f.out)
    method:=api.method_find(&st.server,name)
    if method==nil {return "",{api.METHOD_NOT_FOUND,"Missing test method",name}}
    error,_=api.method_execute(&st.server,method,params,&f.out)
    return strings.clone(string(serial.writer_bytes(&f.out)),context.temp_allocator),error
}

// A frame of the editor as a step runs it, without the window.
@(private="file")
history_test_frame :: proc(s:^editor.Session) -> bool {
    platform.frame_begin(s.app.platform)
    editor.play_input_update(s)
    editor.game_frame(s)
    return true
}

// What the mind of the guard ran, proposed and left at each tick, by playing the ticks again:
// the tick running interrupts walking shows the exit once, with its cause and what interrupted it.
// With a keyframe every tick, or one every few ticks of a world too big to
// keep more, which the ticks between are played again from.
@(test)
history_reads_what_a_mind_ran_proposed_and_left_at_each_tick :: proc(t:^testing.T) {
    for interval in ([]u64{1,4}) {history_reads_a_mind(t,interval)}
}

@(private="file")
history_reads_a_mind :: proc(t:^testing.T,interval:u64) {
    f:=new(History_Test);defer free(f)
    defer history_test_close(f)
    if !history_test_open(t,f) {return}
    if !testing.expect(t,editor.play_start(&f.session)) {return}
    _,error:=history_test_call(f,"play.step",`{"for":1}`)
    if !testing.expectf(t,error.code==0,"%s",error.message) {return}
    run:=editor.run_find(&f.session,0)
    if !testing.expect(t,run!=nil && run.history!=nil) {return}
    run.history.interval=interval
    _,error=history_test_call(f,"play.step",`{"for":19}`)
    if !testing.expectf(t,error.code==0,"%s",error.message) {return}
    testing.expectf(t,run.history.count==(interval==1?20:5),"interval %d: %d keyframes",interval,run.history.count)
    Exit :: struct {action,cause,interrupted_by:string,tick:u64}
    Row :: struct {tick:u64,missing,mind:string,running:struct {action:string},proposals:[]Proposal_Result,exits:[]Exit}
    Result :: struct {next:u64,rows:[]Row}
    read :: proc(t:^testing.T,f:^History_Test,params:string) -> (out:Result) {
        text,error:=history_test_call(f,"behavior.history",params)
        if !testing.expectf(t,error.code==0,"%s: %s %s",params,error.message,error.data) {return}
        problem:=serial.text_decode(text,&out,context.temp_allocator,skip_unknown=true)
        testing.expect(t,problem=="",problem)
        return
    }
    whole:=read(t,f,`{"entity":"Guard"}`)
    if !testing.expectf(t,len(whole.rows)>=15,"%v",whole) {return}
    interrupted:=0
    for row in whole.rows {
        testing.expect_value(t,row.mind,"guard")
        // The tick that ran before the time of the row decided what it shows.
        ran:=row.tick-1
        want:="Run" if ran>=HISTORY_RUN_FROM else "Walk"
        testing.expectf(t,row.running.action==want,"interval %d: tick %d runs %s, not %s",interval,row.tick,want,row.running.action)
        if len(row.proposals)>0 {testing.expect_value(t,row.proposals[0].action,want)}
        testing.expectf(t,(len(row.proposals)==2)==(ran>=HISTORY_RUN_FROM),"tick %d: %v",row.tick,row.proposals)
        for exit in row.exits {
            interrupted+=1
            testing.expectf(t,exit.action=="Walk" && exit.cause=="Aborted" && exit.interrupted_by=="Run" && exit.tick==HISTORY_RUN_FROM && row.tick==HISTORY_RUN_FROM+1,"tick %d: %v",row.tick,exit)
        }
    }
    testing.expect_value(t,interrupted,1)
    some:=read(t,f,fmt.tprintf(`{{"entity":"Guard","from":%d,"to":%d}}`,HISTORY_RUN_FROM-1,HISTORY_RUN_FROM+3))
    if testing.expect_value(t,len(some.rows),5) {
        testing.expect(t,some.rows[0].tick==HISTORY_RUN_FROM-1 && some.rows[4].tick==HISTORY_RUN_FROM+3)
        testing.expect(t,len(some.rows[2].exits)==1 && len(some.rows[1].exits)==0 && len(some.rows[3].exits)==0,fmt.tprint(some.rows))
    }
    _,error=history_test_call(f,"behavior.history",`{"entity":"Nobody"}`)
    testing.expectf(t,error.code==api.INVALID_PARAMS && strings.contains(error.message,"Nobody"),"%v",error)
}

@(test)
inspection_follows_the_guard_from_a_wall_to_a_pending_route_in_the_far_field :: proc(t:^testing.T) {
    f:=new(History_Test);defer free(f)
    defer history_test_close(f)
    if !history_test_open(t,f) {return}
    w:=(^History_Test_World)(f.data)
    e:=w.agents.entities[0]
    core.add(&w.perceivers,e,{})
    core.add(&w.perceptions,e,{})
    core.add(&w.paths,e,{state=.Moving,velocity={2,0,0}})
    core.add(&w.characters,e,{wall_normal={-1,0,0}})
    core.settle(&f.info,f.data,nil)
    inspect_guard :: proc(t:^testing.T,f:^History_Test) -> (out:struct {
        mind:string,
        navigation:struct {state:string,far,wall_against_motion:bool},
        perception:struct {subject:struct {sight:string}},
    }) {
        text,error:=history_test_call(f,"behavior.inspect",`{"entity":"Guard","subject":"Guard"}`)
        if !testing.expectf(t,error.code==0,"%s %s",error.message,error.data) {return}
        problem:=serial.text_decode(text,&out,context.temp_allocator,skip_unknown=true)
        testing.expect(t,problem=="",problem)
        return
    }
    w.navigation.count,w.navigation.ready=1,true
    copy(w.navigation.classes[0].class.name[:],"Human")
    // The temporary world of a history row goes away before the API writes the response.
    before:=navigation(editor.edited_world(&f.session),e)
    w.navigation.classes[0].class.name[0]='X'
    testing.expect_value(t,base.text_get(before.class[:]),"Human")
    near:=inspect_guard(t,f)
    testing.expect(t,near.mind=="guard" && near.navigation.state=="Moving" && near.navigation.wall_against_motion)
    testing.expect_value(t,near.perception.subject.sight,"Unseeable")
    core.edit(&w.paths,e).state=.Waiting
    core.add(&w.fars,e,{})
    core.add(&w.disabled,e,{})
    core.settle(&f.info,f.data,nil)
    testing.expect(t,!core.has(&w.agents,e))
    far:=inspect_guard(t,f)
    testing.expect(t,far.mind=="guard" && far.navigation.state=="Waiting" && far.navigation.far && !far.navigation.wall_against_motion)
    text,error:=history_test_call(f,"behavior.perception",`{"entity":"Guard","subject":"Guard"}`)
    testing.expectf(t,error.code==0 && strings.contains(text,"Unseeable"),"%s %s",text,error.message)
    core.disable(&w.perceivers,e)
    core.settle(&f.info,f.data,nil)
    _,error=history_test_call(f,"behavior.perception",`{"entity":"Guard"}`)
    testing.expect_value(t,error.code,api.INVALID_PARAMS)
}

@(test)
the_step_counter_only_appears_for_a_plan :: proc(t:^testing.T) {
    buffer:[48]u8
    for c in ([]struct {plan:ai.Mind_Sequence,want:string}{
        {{},"Walk"},{{index=1,count=3},"2/3  Walk"},{{index=2,count=2},"Walk"},
    }) {testing.expect_value(t,step_text(buffer[:],"Walk",c.plan),c.want)}
}

@(test)
inspect_watches_the_next_live_decision_and_reads_its_factors :: proc(t:^testing.T) {
    f:=new(History_Test);defer free(f)
    defer history_test_close(f)
    if !history_test_open(t,f) || !testing.expect(t,editor.play_start(&f.session)) {return}
    params :: `{"entity":"Guard","explain":true}`
    _,error:=history_test_call(f,"play.step",`{"for":1}`)
    if !testing.expectf(t,error.code==0,"%s",error.message) {return}
    before,text:string
    before,error=history_test_call(f,"behavior.inspect",params)
    if !testing.expectf(t,error.code==0 && strings.contains(before,"Waiting"),"%s %s",error.message,before) {return}
    _,error=history_test_call(f,"play.step",`{"for":1}`)
    if !testing.expectf(t,error.code==0,"%s",error.message) {return}
    text,error=history_test_call(f,"behavior.inspect",params)
    if !testing.expectf(t,error.code==0,"%s",error.message) {return}
    out:struct {explain:Decision_Explain_Result}
    problem:=serial.text_decode(text,&out,context.temp_allocator,skip_unknown=true)
    if !testing.expectf(t,problem=="" && len(out.explain.proposals)==1,"%s %s",problem,text) {return}
    x:=out.explain
    testing.expect(t,x.chosen=="Walk" && !x.interrupted && x.threshold==1+behavior.MIND_KEEP)
    p:=x.proposals[0]
    testing.expect(t,p.action=="Walk" && p.score==1 && len(p.factors)==1 && p.factors[0]=={"pace",2,0.5})
    _,error=history_test_call(f,"play.step",`{"for":10}`)
    if !testing.expect_value(t,error.code,0) {return}
    text,error=history_test_call(f,"behavior.inspect",params)
    if !testing.expect_value(t,error.code,0) {return}
    problem=serial.text_decode(text,&out,context.temp_allocator,skip_unknown=true)
    recent:=out.explain.recent
    if !testing.expect(t,problem=="" && len(recent)==behavior.MIND_EXPLAIN_HISTORY) {return}
    for row,i in recent {
        testing.expect_value(t,row.tick,11-u64(i))
        testing.expect_value(t,row.interrupted,row.tick==HISTORY_RUN_FROM)
    }
    testing.expect(t,recent[1].chosen=="Run" && recent[1].score==2 && recent[1].threshold==1+behavior.MIND_KEEP)
    testing.expect(t,recent[1].alternative=={"Walk",1} && recent[2].chosen=="Walk")
}

@(test)
behavior_overlays_share_a_view_and_stay_off_during_play :: proc(t:^testing.T) {
    f:=new(History_Test);defer free(f)
    defer history_test_close(f)
    if !history_test_open(t,f) {return}
    s:=&f.session
    modes:editor.View_Modes
    s.view_modes=&modes
    w:=(^History_Test_World)(f.data)
    e:=w.agents.entities[0]
    target:=core.create(&w.entities)
    core.add(&w.worlds,e,{transform={rotation=1,scale=1}})
    core.add(&w.worlds,target,{transform={position={3,0,0},rotation=1,scale=1}})
    core.add(&w.perceivers,e,behavior.PERCEIVER_DEFAULT)
    core.add(&w.perceivers,target,behavior.PERCEIVER_DEFAULT)
    core.add(&w.objects,target,{offers={0={use=1,uses=1,at={0,0,1},enter={0,0,2}}}})
    core.add(&w.states,target,{})
    core.add(&w.mind_states,e,{
        state={main={action=1,gen=1},sequence={steps={1=1},count=2,index=1}},
        main={gen=1,entities={0={behavior.mind_name("target"),target}}},
    })
    core.settle(&f.info,f.data,nil)
    text,error:=history_test_call(f,"behavior.inspect",`{"entity":"Guard"}`)
    if !testing.expectf(t,error.code==0,"%s",error.message) {return}
    out:struct {sequence:Sequence_Result}
    problem:=serial.text_decode(text,&out,context.temp_allocator,skip_unknown=true)
    if !testing.expectf(t,problem=="" && len(out.sequence.steps)==2,"%s %s",problem,text) {return}
    testing.expect(t,out.sequence.index==1 && out.sequence.count==2)
    testing.expect(t,out.sequence.steps[0]=="Walk" && out.sequence.steps[1]=="Run")
    core.add(&w.agents,target,{mind=behavior.mind_name("guard")})
    core.add(&w.mind_states,target,{
        state={main={action=1,gen=2}},main={gen=2,entities={0={behavior.mind_name("target"),e}}},
    })
    core.settle(&f.info,f.data,nil)
    behavior_overlays(s)
    for name in OVERLAYS {testing.expect(t,editor.view_overlay_set(s,name,true))}
    for mode in ([]editor.Mode{.Edit,.Paused,.Simulate,.Play,.Edit}) {
        s.mode=mode
        for name in OVERLAYS {testing.expect(t,editor.view_overlay_enabled(s,name)==(mode!=.Play))}
    }
    view:Behavior_View
    defer behavior_view_free(&view)
    extras:=new(host.Frame_Extras);defer free(extras)
    behavior_view_lines(s,&view,extras)
    if !testing.expect_value(t,extras.debug_count,1) {return}
    all:=extras.debug[0].count
    // Each arrow has one shaft and four lines at its head.
    v:=extras.debug[0].vertices
    if !testing.expect(t,all>20 && v[all-19].position=={3,0.5,0} &&
                         v[all-9].position=={0,0.5,0}) {return}
    object_count:=2*PERCEPTION_VIEW_ARC+10+2
    testing.expect(t,v[all-20-object_count].color==mm.rgba8_pack(FREE_COLOR))
    key:=ai.Reservation_Key{u64(target),1}
    testing.expect(t,ai.reserve_take(&w.claims.reservations,key,u64(e),1,0))
    append(&s.selection.entities,e)
    for color,i in ([3]mm.Vec4{CLAIMED_COLOR,OCCUPIED_COLOR,CLOSED_COLOR}) {
        if i==1 {ai.reserve_use(&w.claims.reservations,key,u64(e))}
        if i==2 {core.edit(&w.states,target).used[0]=1}
        extras.debug_count=0
        behavior_view_lines(s,&view,extras)
        count:=extras.debug[0].count
        if !testing.expect(t,extras.debug_count==1 && 2*count==all+object_count) {return}
        testing.expect(t,v[count-10-object_count].color==mm.rgba8_pack(color))
        testing.expect(t,v[count-10].position=={0,0.5,0} && v[count-9].position=={3,0.5,0})
    }
    s.mode=.Play
    extras.debug_count=0
    behavior_view_lines(s,&view,extras)
    testing.expect_value(t,extras.debug_count,0)
    s.mode=.Edit
}
