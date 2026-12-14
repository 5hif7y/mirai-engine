package editor

import "core:os"
import "core:strings"
import "core:testing"
import "mirai:core"
import "mirai:editor/history"
import "mirai:editor/api"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:ui"

@(private) Panel_Test_Exposure :: struct {compensation:f32 `mirai:"unit=EV"`,auto:bool}
@(private) Panel_Test_Look :: struct {sky:[3]f32 `mirai:"color"`,tint:[3]f32 `mirai:"color"`,group:i32,exposure:Panel_Test_Exposure,secret:f32 `mirai:"hidden"`}
@(private) @(storage,setting) Panel_Test_Quality :: struct {level:i32 `mirai:"min=0,max=3"`,sharp:bool}
@(private) @(storage) Panel_Test_Status :: struct {count:i32}
@(private) PANEL_TEST_QUALITY_DEFAULT :: Panel_Test_Quality{level=1}
@(test_world) @(private) Panel_Test_World :: struct {
    using world:Test_World,
    ids:core.Table(core.Id),
    looks:core.Table(Panel_Test_Look) `mirai:"name=Look"`,
    quality:Panel_Test_Quality `mirai:"name=Quality"`,
    status:Panel_Test_Status `mirai:"name=Status"`,
}
@(private="file") Panel_Test_Fixture :: struct {
    world:Panel_Test_World,
    edits:history.Edits,
    selection:history.Selection,
    session:Session,
    panels:Project_Panels,
    viewport:Viewport,
    entities:[3]core.Entity, // ids 0x10, 0x20 and 0x30, of groups 1, 2 and 1
}

@(private="file")
panel_test_init :: proc(t:^testing.T,f:^Panel_Test_Fixture) -> bool {
    if !test_world_init(t,&f.world) {return false}
    for &e,i in f.entities {
        e=core.create(&f.world.entities)
        core.add(&f.world.ids,e,{value=base.Entity_Id(0x10*(i+1))})
        core.add(&f.world.looks,e,{sky={1,1,1},group=i==1?2:1})
    }
    test_world_settle(&f.world)
    f.session=Session{info=test_world_info(&f.world),edit_world=&f.world,edits=&f.edits,selection=&f.selection,panels=&f.panels,viewport=&f.viewport}
    history.edits_reset(&f.edits,edited_world(&f.session))
    return true
}

@(private="file")
panel_test_free :: proc(f:^Panel_Test_Fixture) {
    history.edits_free(&f.edits)
    panels_free(&f.panels)
    delete(f.selection.entities)
    test_world_destroy(&f.world)
}

@(private="file")
PANEL_TEST_TEXT :: `{"id":"0123456789abcdeffedcba9876543210","nodes":[
    {"name":"dusk","kind":"Button","text":"Dusk","width":140,"height":26,
     "set":{"Look.exposure.compensation":2,"Look.sky.1":0.25,"Quality.level":4}},
    {"name":"gain","kind":"Slider","bind_value":"Look.exposure.compensation","range":[0,10,1]},
    {"name":"auto","kind":"Checkbox","bind_value":"Look.exposure.auto"},
    {"name":"level","kind":"Number","bind_value":"Quality.level"},
    {"name":"group","kind":"Text","bind_text":"Look.group"},
    {"name":"count","kind":"Number","bind_value":"Status.count"}
]}`

@(private="file")
panel_test_load :: proc(t:^testing.T,f:^Panel_Test_Fixture) -> ^Project_Panel {
    at,why:=panel_load(&f.session,&f.panels,"lab",PANEL_TEST_TEXT,false)
    if !testing.expect_value(t,why,"") {return nil}
    panel_show(&f.session,&f.panels,at,true)
    return f.panels.list[at]
}

@(test)
panels_are_kept_in_the_project_and_deleted_with_their_file :: proc(t:^testing.T) {
    f:Panel_Test_Fixture
    if !panel_test_init(t,&f) {return}
    defer panel_test_free(&f)
    folder:=base.test_folder(t,"editor-panels")
    if folder=="" {return}
    s:=&f.session
    s.project_root=project.path(folder,"game",allocator=context.temp_allocator)
    params:=Api_Panel_Write_Params{document=serial.Json(PANEL_TEST_TEXT),open=true}
    base.text_set(params.id[:],"lab")
    result:Api_Panel
    method:=api.Method{name="panel.write",params_id=Api_Panel_Write_Params,result_id=Api_Panel}
    call:=api.Call{method=&method,params=&params,result=&result,allocator=context.temp_allocator}
    api_panel_write(s,&call)
    if !testing.expect(t,!call.failed,call.error.message) {return}
    testing.expect(t,result.open && strings.has_suffix(result.file,"panels/lab.ui"))
    testing.expect_value(t,string(result.document),PANEL_TEST_TEXT)
    p:=panel_shown(&f.panels)
    for id in ([]string{"","../lab","Lab","lab.ui"}) {
        _,problem:=panel_load(s,&f.panels,id,PANEL_TEST_TEXT,true)
        testing.expect(t,problem!="",id)
    }
    for bad in ([]string{
        `{"title":"Lab","rows":[{"heading":"Sky"}]}`,`{"nodes":[]}`,`{`,
        `{"id":"0123456789abcdeffedcba9876543210","nodes":[{"name":"x","kind":"Bad"}]}`,
        `{"id":"0123456789abcdeffedcba9876543210","nodes":[{"name":"x","kind":"Number","bind_value":"Look.secret"}]}`,
        `{"id":"0123456789abcdeffedcba9876543210","nodes":[{"name":"x","kind":"Button","set":{"Look.group":"bad"}}]}`,
    }) {
        _,problem:=panel_load(s,&f.panels,"lab",bad,true)
        testing.expect(t,problem!="" && panel_shown(&f.panels)==p,bad)
    }
    text,err:=os.read_entire_file(result.file,context.temp_allocator)
    testing.expect(t,err==nil && string(text)==PANEL_TEST_TEXT)
    old:=project.path(panel_folder(s),"old.mirai",allocator=context.temp_allocator)
    testing.expect(t,os.write_entire_file(old,text)==nil)
    testing.expect(t,os.write_entire_file(panel_file(s,"broken"),transmute([]u8)string("{}"))==nil)
    panels_free(&f.panels)
    panels_sync(s,&f.panels)
    if !testing.expect_value(t,len(f.panels.list),1) {return}
    testing.expect(t,panel_shown(&f.panels)==nil)
    testing.expect_value(t,f.panels.list[0].document,PANEL_TEST_TEXT)
    panel_show(s,&f.panels,0,true)
    testing.expect(t,tool_panel_shown(s))
    escape_run(s,&Editor_Ui{},s.viewport,s.selection)
    testing.expect(t,!tool_panel_shown(s))
    panel_show(s,&f.panels,0,true)
    history.selection_set(s.selection,{f.entities[0]})
    panels_build(s,&Editor_Ui{begun=true},&f.panels)
    testing.expect(t,!tool_panel_shown(s))
    panel_show(s,&f.panels,0,true)
    testing.expect(t,panel_delete(s,&f.panels,0))
    testing.expect(t,!tool_panel_shown(s) && len(f.panels.list)==0 && !os.exists(result.file))
}

@(test)
panel_button_uses_the_editor_sheet_and_writes_the_selection_as_one_step :: proc(t:^testing.T) {
    f:Panel_Test_Fixture
    if !panel_test_init(t,&f) {return}
    defer panel_test_free(&f)
    ctx:ui.Context
    if !testing.expect(t,test_ui_init(&ctx,{})) {return}
    defer ui.context_destroy(&ctx)
    gui:=Editor_Ui{ctx=&ctx,tool_width=312}
    s:=&f.session
    s.gui=&gui
    history.selection_set(s.selection,{f.entities[1]})
    p:=panel_test_load(t,&f)
    if p==nil {return}
    testing.expect_value(t,p.tree.styles[p.tree.nodes[0].style].fill,ui.tone(&ctx,"field"))
    input:=ui.Input{size={800,600}}
    for phase in 0..<4 {
        if phase==2 {input.down,input.pressed={.Left},{.Left}}
        if phase==3 {input.down,input.pressed,input.released={},{},{.Left}}
        ui.frame_begin(&ctx,input)
        panel_build(s,p)
        frame:=ui.frame_end(&ctx)
        testing.expect(t,!frame.overflow && ctx.stats.layout_errors==0)
        ui.id_push(&ctx,ui.id_derive(&ctx,PANELS_SCOPE,"lab"))
        rect,found:=ui.widget_rect(&ctx,ui.tree_element_id(&ctx,"dusk"))
        ui.id_pop(&ctx)
        if !testing.expect(t,found && rect.w>0 && rect.h>0) {return}
        input.pointer=ui.rect_center(rect)
    }
    w:=edited_world(s)
    history.edits_flush(s.edits,w,s.selection)
    selected,_:=core.get(&f.world.looks,f.entities[1])
    first,_:=core.get(&f.world.looks,f.entities[0])
    testing.expect(t,selected.exposure.compensation==2 && selected.sky.y==0.25)
    testing.expect(t,first.exposure.compensation==0 && first.sky.y==1)
    testing.expect(t,s.settings_unsaved && f.world.quality.level==3)
    testing.expect(t,history.undo(s.edits,w,s.selection))
    testing.expect_value(t,panel_selection(s),f.panels.selection)
    selected,_=core.get(&f.world.looks,f.entities[1])
    testing.expect(t,selected.exposure.compensation==0 && selected.sky.y==1)
    testing.expect_value(t,f.world.quality.level,i32(3))
    testing.expect(t,!history.undo(s.edits,w,s.selection))
    testing.expect(t,history.redo(s.edits,w,s.selection))
}

@(test)
panel_controls_find_the_first_component_and_reject_partial_changes :: proc(t:^testing.T) {
    f:Panel_Test_Fixture
    if !panel_test_init(t,&f) {return}
    defer panel_test_free(&f)
    p:=panel_test_load(t,&f)
    if p==nil {return}
    h:=panel_host(p)
    _,missing:=ui.tree_values_refresh(&p.instance,&h,core.NONE)
    testing.expect_value(t,missing,u64(0))
    testing.expect(t,!panel_refresh(&f.session,p))
    f.world.status.count=17
    testing.expect(t,panel_refresh(&f.session,p),"the idle panel observes a storage change")
    testing.expect(t,panel_commit(p,{{node=5,kind=.Changed,value=4}})!="")
    testing.expect_value(t,f.world.status.count,i32(17))
    first:=core.at(&f.world.looks,0)
    events:=[]ui.Tree_Event{{node=2,kind=.Changed,value=1},{node=3,kind=.Changed,value=2.5}}
    testing.expect(t,panel_commit(p,events)!="")
    testing.expect(t,!first.exposure.auto && !f.session.settings_unsaved)
    testing.expect_value(t,panel_commit(p,events[:1]),"")
    testing.expect(t,core.at(&f.world.looks,0).exposure.auto)
    history.edits_flush(&f.edits,edited_world(&f.session),&f.selection)
    testing.expect(t,history.undo(&f.edits,edited_world(&f.session),&f.selection))
    testing.expect(t,!core.at(&f.world.looks,0).exposure.auto)
}

@(test)
panel_play_keeps_only_explicit_adjustments_in_one_undo_step :: proc(t:^testing.T) {
    doc,game:Panel_Test_Fixture
    if !panel_test_init(t,&doc) {return}
    defer panel_test_free(&doc)
    if !panel_test_init(t,&game) {return}
    defer panel_test_free(&game)
    s:=&doc.session
    s.runs[0]={world=&game.world,id=1}
    s.mode=.Paused
    history.selection_set(s.selection,{game.entities[1]})
    p:=panel_test_load(t,&doc)
    if p==nil {return}
    h:=panel_host(p)
    ui.tree_values_refresh(&p.instance,&h,core.NONE)
    events:=[]ui.Tree_Event{{node=1,kind=.Changed,value=2},{node=3,kind=.Changed,value=3}}
    testing.expect(t,panel_commit(p,events)!="")
    local:=core.edit(&game.world.looks,game.entities[1])
    testing.expect(t,local.exposure.compensation==0 && !s.settings_unsaved)
    if !testing.expect_value(t,panel_commit(p,events[:1]),"") {return}
    testing.expect_value(t,local.exposure.compensation,f32(2))
    testing.expect_value(t,panel_finish_preview(s,false),"")
    testing.expect(t,local.exposure.compensation==0 && len(s.panels.tweaks)==0)
    testing.expect_value(t,panel_commit(p,events[:1]),"")
    local.exposure.compensation=9
    target:=core.edit(&doc.world.looks,doc.entities[1])
    testing.expect_value(t,target.exposure.compensation,f32(0))
    target.exposure.compensation=3
    testing.expect(t,panel_finish_preview(s,true)!="")
    target.exposure.compensation=0
    testing.expect_value(t,panel_finish_preview(s,true),"")
    testing.expect_value(t,target.exposure.compensation,f32(2))
    history.edits_flush(s.edits,edited_world(s),&s.edit_selection)
    testing.expect(t,history.undo(s.edits,edited_world(s),&s.edit_selection))
    testing.expect_value(t,core.at(&doc.world.looks,core.row_of(&doc.world.looks,doc.entities[1])).exposure.compensation,f32(0))
    delete(s.edit_selection.entities)
}
