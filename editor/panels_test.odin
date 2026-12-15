package editor

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "mirai:core"
import "mirai:editor/history"
import "mirai:editor/api"
import erender "mirai:engine/render"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:ui"

@(private) Panel_Test_Exposure :: struct {compensation:f32 `mirai:"unit=EV"`,auto:bool}
@(private) Panel_Test_Look :: struct {sky:[3]f32 `mirai:"color"`,tint:[3]f32 `mirai:"color"`,group:i32,exposure:Panel_Test_Exposure,secret:f32 `mirai:"hidden"`,emission:[4]f32 `mirai:"color"`}
@(private) @(storage,life="setting") Panel_Test_Quality :: struct {level:i32 `mirai:"min=0,max=3"`,sharp:bool}
@(private) PANEL_TEST_QUALITY_DEFAULT :: Panel_Test_Quality{level=1}
@(test_world) @(private) Panel_Test_World :: struct {
    using world:Test_World,
    ids:core.Table(core.Id),
    lights:core.Table(erender.Point_Light),
    looks:core.Table(Panel_Test_Look) `mirai:"name=Look"`,
    quality:Panel_Test_Quality `mirai:"name=Quality"`,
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
        core.add(&f.world.lights,e,{color={f32(i),1,0},shadows=i!=1})
        core.add(&f.world.looks,e,{sky={1,1,1},group=i==1?2:1})
    }
    test_world_settle(&f.world)
    f.session=Session{info=test_world_info(&f.world),edit_world=&f.world,edits=&f.edits,selection=&f.selection,panels=&f.panels,viewport=&f.viewport}
    history.edits_rebase(&f.edits,edited_world(&f.session))
    return true
}

@(private="file")
panel_test_free :: proc(f:^Panel_Test_Fixture) {
    history.edits_free(&f.edits)
    project_panels_free(&f.panels)
    delete(f.selection.entities)
    test_world_destroy(&f.world)
}

@(private="file")
PANEL_TEST_TEXT :: `{"title": "Lighting lab",
  "buttons": [
    {"name": "Red", "sets": [{"component": "Look", "field": "tint", "where": {"group": 1}, "value": [1, 0, 0]}, {"setting": "Quality", "field": "level", "value": 3}]},
    {"name": "Dusk", "sets": [{"component": "Look", "field": "exposure.compensation", "entity": "0000000000000020", "value": 2}, {"component": "Look", "field": "sky", "where": {}, "value": [0.5, 0.25, 0.1]}]}
  ],
  "rows": [{"heading": "Sky"}, {"component": "Look", "field": "sky", "label": "Sky"}, {"setting": "Quality", "field": "level"}]}`

@(private="file")
// A panel is some 80 KB: on the temp allocator, so a test can hold several.
panel_test_parse :: proc(t:^testing.T,text:string) -> (p:^Project_Panel,message:string) {
    p=new(Project_Panel,context.temp_allocator)
    message=panel_read(text,p)
    return
}

// A panel reads its buttons and rows, writes what it read, and says where a
// file is wrong.
@(test)
panels_read_back_what_they_write :: proc(t:^testing.T) {
    p,message:=panel_test_parse(t,PANEL_TEST_TEXT)
    if !testing.expect_value(t,message,"") {return}
    testing.expect_value(t,p.button_count,2)
    testing.expect_value(t,p.row_count,3)
    testing.expect_value(t,p.rows[0].kind,Panel_Row_Kind.Heading)
    red:=&p.buttons[0]
    testing.expect_value(t,red.set_count,2)
    testing.expect_value(t,base.text_get(red.sets[0].match[:]),`{"group": 1}`)
    testing.expect_value(t,base.text_get(red.sets[0].value[:]),"[1, 0, 0]")
    testing.expect_value(t,red.sets[1].kind,Panel_Row_Kind.Setting)
    testing.expect_value(t,p.buttons[1].sets[0].entity,base.Entity_Id(0x20))
    testing.expect_value(t,base.text_get(p.buttons[1].sets[1].match[:]),"{}")
    text,encoded:=serial.text_encode(panel_file_of(p),.Pretty,context.temp_allocator,sparse=true)
    testing.expect(t,encoded)
    again,again_message:=panel_test_parse(t,string(text))
    testing.expect_value(t,again_message,"")
    testing.expect(t,again^==p^,string(text))

    SET :: `{"setting": "Quality", "field": "level", "value": 1}`
    cases:=[?]struct{text,says:string}{
        {`{"rows": [{"heading": "A"}]}`,"title is missing"},
        {`{"title": "A"}`,"a panel has buttons, rows or both"},
        {`{"title": "A", "buttons": [{"sets": [` + SET + `]}]}`,"buttons[0]: name is missing"},
        {`{"title": "A", "buttons": [{"name": "B", "sets": []}]}`,"buttons[0]: sets is empty"},
        {`{"title": "A", "buttons": [{"name": "B", "sets": [{"setting": "Quality", "field": "level"}]}]}`,"buttons[0].sets[0]: value is missing"},
        {`{"title": "A", "buttons": [{"name": "B", "sets": [` + SET + `]}, {"name": "B", "sets": [` + SET + `]}]}`,`buttons[1]: "B" is the name of another button`},
        {`{"title": "A", "buttons": [{"name": "B", "sets": [{"component": "Look", "field": "tint", "entity": "0000000000000010", "where": {}, "value": 1}]}]}`,"entity and where name different entities"},
        {`{"title": "A", "buttons": [{"name": "B", "sets": [{"setting": "Quality", "field": "level", "where": {}, "value": 1}]}]}`,"a setting is of the project"},
        {`{"title": "A", "buttons": [{"name": "B", "sets": [{"component": "Look", "field": "tint", "where": 1, "value": 1}]}]}`,"where is an object"},
        {`{"title": "A", "rows": [{"component": "Look", "field": "tint", "value": 1}]}`,`"value" is not a field`},
        {`{"title": "A", "rows": [{"component": "Look"}]}`,"rows[0]: field is missing"},
        {`{"title": "A", "rows": [{"component": "Look", "setting": "Quality", "field": "x"}]}`,"one of heading, component or setting"},
        {`{"title": "A", "rows": [{"heading": "Sky", "field": "sky"}]}`,"a heading has only its text"},
        {`{"title": "A", "rows": [{"heading": "Sky"}], "nodes": []}`,`"nodes" is not a field`},
        {`{"title": "A", "rows": [{"heading": "Sky"}], "colour": 1}`,`"colour" is not a field`},
        {`{"title": "A", "rows": [{"heading": "Sky"},]}`,"line 1"},
    }
    for c in cases {
        _,says:=panel_test_parse(t,c.text)
        testing.expectf(t,strings.contains(says,c.says),"%s: %q",c.text,says)
    }
    _,with_id:=panel_test_parse(t,`{"id": "lab", "title": "A", "rows": [{"heading": "A"}]}`)
    testing.expect(t,strings.contains(with_id,`"id" is not a field`),"a file has no id: its name is it")
    testing.expect_value(t,panel_id_of("Lighting & Post FX!"),"lighting-post-fx")
    testing.expect(t,panel_id_check("Lab")!="" && panel_id_check("../lab")!="" && panel_id_check("lab-2_b")=="")
}

// The buttons and rows name what the project has, with the names there are
// when they do not; a button reads every value first, finds the entities its
// where matches when it is pressed, and sets the fields of the scene as one
// undo step and the settings in place.
@(test)
panel_buttons_set_their_fields_as_one_step :: proc(t:^testing.T) {
    f:Panel_Test_Fixture
    if !panel_test_init(t,&f) {return}
    defer panel_test_free(&f)
    s:=&f.session
    w:=edited_world(s)
    rows:=[?]struct{row,says:string}{
        {`{"component": "Looks", "field": "sky"}`,`Looks is not a component of this project; component.list lists the components`},
        {`{"component": "Look", "field": "skies"}`,`Look has no field "skies"; its fields are sky, tint, group, exposure`},
        {`{"component": "Look", "field": "secret"}`,`Look has no field "secret"`},
        {`{"component": "Look", "field": "exposure.speed"}`,`Look.exposure has no field "speed"; its fields are compensation, auto`},
        {`{"component": "Look", "field": "sky.r"}`,`Look.sky has no fields`},
        {`{"component": "Look", "field": "sky", "entity": "00000000000000ff"}`,`00000000000000ff is not an entity of the scene`},
        {`{"setting": "Qualities", "field": "level"}`,`Qualities is not a setting of this project; settings.get lists them`},
    }
    for c in rows {
        p,message:=panel_test_parse(t,fmt.tprintf(`{{"title": "A", "rows": [%s]}}`,c.row))
        if !testing.expectf(t,message=="","%s: %s",c.row,message) {continue}
        says:=panel_check(s,p)
        testing.expectf(t,strings.contains(says,c.says),"%s: %q",c.row,says)
    }
    pending,_:=panel_test_parse(t,`{"title":"A","rows":[{"component":"Look","field":"tint","where":{"group":7}}]}`)
    testing.expect_value(t,panel_check(s,pending),"")
    empty,field,issue:=panel_inspect(s,w,&pending.rows[0].place)
    testing.expect(t,issue=="" && empty.value==nil && len(empty.entities)==0 && field.field.name=="tint")
    base.text_set(pending.rows[0].field[:],"secret")
    testing.expect(t,strings.contains(panel_check(s,pending),`Look has no field "secret"`))
    sets:=[?]struct{set,says:string}{
        {`{"component": "Looks", "field": "tint", "value": 1}`,`buttons[0].sets[0]: Looks is not a component`},
        {`{"component": "Look", "field": "tints", "value": 1}`,`buttons[0].sets[0]: Look has no field "tints"`},
        {`{"component": "Look", "field": "tint", "value": "red"}`,`buttons[0].sets[0].value: Look.tint`},
        {`{"component": "Look", "field": "tint", "where": {"grp": 1}, "value": [1, 0, 0]}`,`buttons[0].sets[0].where: Look has no field "grp"`},
        {`{"component": "Look", "field": "tint", "where": {"group": "one"}, "value": [1, 0, 0]}`,`buttons[0].sets[0].where.group`},
        {`{"component": "Look", "field": "tint", "entity": "00000000000000ff", "value": [1, 0, 0]}`,`00000000000000ff is not an entity of the scene`},
        {`{"setting": "Quality", "field": "level", "value": 9}`,`buttons[0].sets[0].value`},
    }
    for c in sets {
        p,message:=panel_test_parse(t,fmt.tprintf(`{{"title": "A", "buttons": [{{"name": "B", "sets": [%s]}}]}}`,c.set))
        if !testing.expectf(t,message=="","%s: %s",c.set,message) {continue}
        says:=panel_check(s,p)
        testing.expectf(t,strings.contains(says,c.says),"%s: %q",c.set,says)
    }

    {
        off:=`{"name": "Off", "sets": [{"component": "Look", "field": "tint", "where": {}, "value": [0, 0, 0]}, {"component": "Look", "field": "group", "where": {}, "value": 0}]}`
        red:=`{"name": "Red", "sets": [{"component": "Look", "field": "tint", "where": {}, "value": [1, 0, 0]}]}`
        p,_:=panel_test_parse(t,fmt.tprintf(`{{"title": "A", "buttons": [%s, %s]}}`,red,off))
        testing.expect_value(t,panel_check(s,p),"buttons[0] (Red) sets Look but not its group, which buttons[1] (Off) sets: buttons are variants pressed in any order, so give it the value of group it should have")
    }

    p,_:=panel_test_parse(t,PANEL_TEST_TEXT)
    testing.expect_value(t,panel_check(s,p),"")
    tint :: proc(f:^Panel_Test_Fixture,e:core.Entity) -> [3]f32 {return core.at(&f.world.looks,core.row_of(&f.world.looks,e)).tint}
    changed,problem:=panel_press(s,p,0)
    testing.expect_value(t,problem,"")
    testing.expect_value(t,changed,3)
    history.edits_flush(&f.edits,w,&f.selection)
    testing.expect_value(t,tint(&f,f.entities[0]),[3]f32{1,0,0})
    testing.expect_value(t,tint(&f,f.entities[1]),[3]f32{0,0,0})
    testing.expect_value(t,tint(&f,f.entities[2]),[3]f32{1,0,0})
    testing.expect_value(t,f.world.quality.level,i32(3))
    testing.expect(t,history.undo(&f.edits,w,&f.selection))
    testing.expect_value(t,tint(&f,f.entities[0]),[3]f32{0,0,0})
    testing.expect_value(t,tint(&f,f.entities[2]),[3]f32{0,0,0})
    testing.expect(t,!history.undo(&f.edits,w,&f.selection),"a press is one step")

    changed,problem=panel_press(s,p,1)
    testing.expect_value(t,problem,"")
    testing.expect_value(t,changed,4)
    history.edits_flush(&f.edits,w,&f.selection)
    testing.expect_value(t,core.at(&f.world.looks,core.row_of(&f.world.looks,f.entities[1])).exposure.compensation,f32(2))
    testing.expect_value(t,core.at(&f.world.looks,core.row_of(&f.world.looks,f.entities[0])).exposure.compensation,f32(0))
    for e in f.entities {testing.expect_value(t,core.at(&f.world.looks,core.row_of(&f.world.looks,e)).sky,[3]f32{0.5,0.25,0.1})}
    testing.expect(t,history.undo(&f.edits,w,&f.selection))
    testing.expect_value(t,core.at(&f.world.looks,core.row_of(&f.world.looks,f.entities[1])).exposure.compensation,f32(0))
    testing.expect(t,history.redo(&f.edits,w,&f.selection))
    testing.expect_value(t,core.at(&f.world.looks,core.row_of(&f.world.looks,f.entities[1])).exposure.compensation,f32(2))

    // A where finds the entities when the button is pressed.
    late:=core.create(&f.world.entities)
    core.add(&f.world.ids,late,{value=0x40})
    core.add(&f.world.looks,late,{group=1})
    test_world_settle(&f.world)
    history.edits_flush(&f.edits,w,&f.selection)
    _,problem=panel_press(s,p,0)
    testing.expect_value(t,problem,"")
    history.edits_flush(&f.edits,w,&f.selection)
    testing.expect_value(t,tint(&f,late),[3]f32{1,0,0})

    // A where no entity matches changes nothing; a value that fails leaves
    // every field as it was.
    none,_:=panel_test_parse(t,`{"title": "A", "buttons": [{"name": "Blue", "sets": [{"component": "Look", "field": "tint", "where": {"group": 7}, "value": [0, 0, 1]}]}]}`)
    base.text_set(none.id[:],"none")
    changed,problem=panel_press(s,none,0)
    testing.expect(t,changed==0 && problem=="",problem)
    testing.expect_value(t,panel_kept_count(s,none),0)
    bad,_:=panel_test_parse(t,`{"title": "A", "buttons": [{"name": "Blue", "sets": [{"component": "Look", "field": "tint", "where": {}, "value": [0, 0, 1]}, {"setting": "Quality", "field": "level", "value": 7}]}]}`)
    _,problem=panel_press(s,bad,0)
    testing.expect(t,strings.contains(problem,"sets[1]"),problem)
    testing.expect_value(t,tint(&f,f.entities[1]),[3]f32{0,0,0})
}

// A panel is a file of panels/ in the project: it is read again from there
// and its delete takes the file with it.
@(test)
panels_are_kept_in_the_project_and_deleted_with_their_file :: proc(t:^testing.T) {
    f:Panel_Test_Fixture
    if !panel_test_init(t,&f) {return}
    defer panel_test_free(&f)
    folder:=base.test_folder(t,"editor-panels")
    if folder=="" {return}
    s:=&f.session
    s.project_root=project.path(folder,"game",allocator=context.temp_allocator)
    panels:Project_Panels;defer project_panels_free(&panels)
    panels_sync(s,&panels)
    testing.expect_value(t,len(panels.list),0)
    p,_:=panel_test_parse(t,PANEL_TEST_TEXT)
    base.text_set(p.id[:],"lab")
    p.open=true
    at,problem:=panel_store(s,&panels,p^)
    testing.expect_value(t,problem,"")
    testing.expect_value(t,at,0)
    testing.expect(t,os.is_file(panel_file(s,"lab")))
    testing.expect(t,os.write_entire_file(panel_file(s,"broken"),transmute([]u8)string(`{"title": 1}`))==nil)

    other:=project.path(panel_folder(s),"other.ui",allocator=context.temp_allocator)
    valid,read_error:=os.read_entire_file(panel_file(s,"lab"),context.temp_allocator)
    if !testing.expect(t,read_error==nil && os.write_entire_file(other,valid)==nil) {return}
    panels.root=0
    panels_sync(s,&panels)
    if !testing.expect_value(t,len(panels.list),1) {return}
    read:=panels.list[0]
    testing.expect_value(t,base.text_get(read.id[:]),"lab")
    testing.expect(t,!read.open,"a panel opens when it is asked for, not when it is read")
    read.open=true
    testing.expect(t,read==p^)

    testing.expect(t,panel_delete(s,&panels,0))
    testing.expect_value(t,len(panels.list),0)
    testing.expect(t,!os.exists(panel_file(s,"lab")))
}

// Restore puts back every field a panel changed as it was before its first
// change, the entities a where found later included, as one undo step.
@(test)
panel_restore_puts_back_what_it_changed :: proc(t:^testing.T) {
    f:Panel_Test_Fixture
    if !panel_test_init(t,&f) {return}
    defer panel_test_free(&f)
    s:=&f.session
    w:=edited_world(s)
    p,_:=panel_test_parse(t,PANEL_TEST_TEXT)
    base.text_set(p.id[:],"lab")
    ctx:ui.Context
    if !testing.expect(t,test_ui_init(&ctx,{})) {return}
    defer ui.context_destroy(&ctx)
    gui:=Editor_Ui{ctx=&ctx,tool_width=312}
    s.gui=&gui
    s.inspector=new(Inspector,context.temp_allocator)
    defer {
        for entry in s.inspector.defaults {delete(entry.bytes)}
        delete(s.inspector.defaults)
    }
    has_restore :: proc(s:^Session,p:^Project_Panel) -> bool {
        ctx:=s.gui.ctx
        ui.frame_begin(ctx,{size={800,600},pointer_absent=true})
        panel_build(s,p)
        ui.frame_end(ctx)
        for &paint in ctx.paints[:ctx.paint_count] {if paint.text=="Restore" {return true}}
        return false
    }
    testing.expect(t,!has_restore(s,p))
    _,problem:=panel_press(s,p,0)
    testing.expect_value(t,problem,"")
    history.edits_flush(&f.edits,w,&f.selection)
    late:=core.create(&f.world.entities)
    core.add(&f.world.ids,late,{value=0x40})
    core.add(&f.world.looks,late,{tint={0,1,0},group=1})
    test_world_settle(&f.world)
    history.edits_flush(&f.edits,w,&f.selection)
    for button in 0..<2 {
        _,problem=panel_press(s,p,button)
        testing.expect_value(t,problem,"")
        history.edits_flush(&f.edits,w,&f.selection)
    }
    testing.expect_value(t,core.at(&f.world.looks,core.row_of(&f.world.looks,late)).tint,[3]f32{1,0,0})
    testing.expect(t,panel_kept_count(s,p)>0)
    testing.expect(t,has_restore(s,p))

    restored,message:=panel_restore(s,p)
    testing.expect_value(t,message,"")
    testing.expect_value(t,restored,panel_test_kept)
    history.edits_flush(&f.edits,w,&f.selection)
    for e in f.entities {
        look:=core.at(&f.world.looks,core.row_of(&f.world.looks,e))
        testing.expect_value(t,look.tint,[3]f32{0,0,0})
        testing.expect_value(t,look.sky,[3]f32{1,1,1})
        testing.expect_value(t,look.exposure.compensation,f32(0))
    }
    testing.expect_value(t,core.at(&f.world.looks,core.row_of(&f.world.looks,late)).tint,[3]f32{0,1,0})
    testing.expect_value(t,f.world.quality.level,i32(1))
    testing.expect_value(t,panel_kept_count(s,p),0)
    testing.expect(t,!has_restore(s,p))
    testing.expect(t,history.undo(&f.edits,w,&f.selection))
    testing.expect_value(t,core.at(&f.world.looks,core.row_of(&f.world.looks,late)).tint,[3]f32{1,0,0})
    testing.expect_value(t,core.at(&f.world.looks,core.row_of(&f.world.looks,f.entities[1])).exposure.compensation,f32(2))
}

// Kept: the tint of 0x10, 0x30 and 0x40, the level, the compensation of 0x20
// and the sky of the four.
@(private="file") panel_test_kept :: 3+1+1+4

@(test)
panel_play_keeps_only_explicit_adjustments_in_one_undo_step :: proc(t:^testing.T) {
    doc,game:Panel_Test_Fixture
    if !panel_test_init(t,&doc) {return}
    defer panel_test_free(&doc)
    if !panel_test_init(t,&game) {return}
    defer panel_test_free(&game)
    s:=&doc.session
    p,_:=panel_test_parse(t,PANEL_TEST_TEXT)
    s.runs[0]={world=&game.world,id=1}
    s.mode=.Paused
    _,why:=panel_press(s,p,0)
    testing.expect(t,why!="","a mixed settings preset must not leak into Edit")
    local:=core.edit(&game.world.looks,game.entities[1])
    testing.expect(t,local.exposure.compensation==0 && !s.settings_unsaved && len(s.panels.tweaks)==0)
    local.exposure.compensation=5
    for _ in 0..<2 {
        _,problem:=panel_press(s,p,1)
        if !testing.expect_value(t,problem,"") {return}
        testing.expect_value(t,local.exposure.compensation,f32(2))
        local.exposure.compensation=7
    }
    testing.expect_value(t,len(s.panels.tweaks),4)
    testing.expect_value(t,panel_finish_preview(s,false),"")
    testing.expect_value(t,local.exposure.compensation,f32(5))
    testing.expect_value(t,len(s.panels.tweaks),0)
    changed,message:=panel_press(s,p,1)
    if !testing.expect_value(t,message,"") {return}
    testing.expect_value(t,changed,4)
    testing.expect_value(t,local.exposure.compensation,f32(2))
    local.exposure.compensation=9
    target:=core.edit(&doc.world.looks,doc.entities[1])
    testing.expect_value(t,target.exposure.compensation,f32(0))
    target.exposure.compensation=3
    testing.expect(t,panel_finish_preview(s,true)!="")
    target.exposure.compensation=0
    testing.expect_value(t,panel_finish_preview(s,true),"")
    testing.expect_value(t,target.exposure.compensation,f32(2))
    testing.expect_value(t,len(s.panels.tweaks),0)
    history.edits_flush(s.edits,edited_world(s),&s.edit_selection)
    testing.expect(t,history.undo(s.edits,edited_world(s),&s.edit_selection))
    testing.expect_value(t,core.at(&doc.world.looks,core.row_of(&doc.world.looks,doc.entities[1])).exposure.compensation,f32(0))
    delete(s.edit_selection.entities)
}

@(test)
panel_light_rows_stay_open_across_selection_and_restore_each_match_and_setting :: proc(t:^testing.T) {
    f:Panel_Test_Fixture
    if !panel_test_init(t,&f) {return}
    defer panel_test_free(&f)
    s:=&f.session
    s.project_root=base.test_folder(t,"panel-lights")
    if s.project_root=="" {return}
    ctx:ui.Context
    if !testing.expect(t,test_ui_init(&ctx,{})) {return}
    defer ui.context_destroy(&ctx)
    gui:=Editor_Ui{ctx=&ctx,tool_width=312,begun=true}
    s.gui=&gui
    s.inspector=new(Inspector,context.temp_allocator)
    defer {
        for entry in s.inspector.defaults {delete(entry.bytes)}
        delete(s.inspector.defaults)
    }

    text:=`{"title":"House lights",
        "rows":[{"component":"Point_Light","field":"color","where":{"shadows":true}},
                {"component":"Point_Light","field":"range","entity":"0000000000000020"},
                {"setting":"Quality","field":"level"}],
        "buttons":[{"name":"Warm","sets":[
            {"component":"Point_Light","field":"color","where":{"shadows":true},"value":[1,0.5,0]},
            {"setting":"Quality","field":"level","value":3}]}]}`
    save:=Api_Panel_Save_Params{open=true}
    if !testing.expect_value(t,serial.text_decode(text,&save.file,context.temp_allocator),"") {return}
    saved:Api_Panel
    method:=api.Method{name="panel.save",params_id=Api_Panel_Save_Params,result_id=Api_Panel}
    call:=api.Call{method=&method,params=&save,result=&saved,allocator=context.temp_allocator}
    api_panel_save(s,&call)
    if !testing.expect(t,!call.failed,call.error.message) {return}
    testing.expect(t,saved.open && strings.has_suffix(saved.file,"panels/house-lights.mirai"))
    testing.expect_value(t,base.text_get(saved.title[:]),"House lights")
    draw :: proc(s:^Session) -> (mixed:bool) {
        ctx:=s.gui.ctx
        ui.frame_begin(ctx,{size={900,720},pointer_absent=true})
        panels_build(s,s.gui,s.panels)
        ui.frame_end(ctx)
        for &paint in ctx.paints[:ctx.paint_count] {
            if strings.contains(paint.text,"(mixed)") {return true}
        }
        return false
    }
    history.selection_set(s.selection,{f.entities[1]})
    testing.expect(t,draw(s))
    testing.expect(t,tool_panel_shown(s))
    stamp:=panel_settings_stamp(s)
    f.world.quality.sharp=true
    testing.expect_value(t,panel_settings_stamp(s),stamp)
    history.selection_set(s.selection,{f.entities[0],f.entities[2]})
    testing.expect(t,draw(s))
    testing.expect(t,tool_panel_shown(s))

    apply:=Api_Panel_Apply_Params{id=saved.id}
    base.text_set(apply.button[:],"Warm")
    applied:Api_Panel_Applied
    method={name="panel.apply",params_id=Api_Panel_Apply_Params,result_id=Api_Panel_Applied}
    call={method=&method,params=&apply,result=&applied,allocator=context.temp_allocator}
    api_panel_apply(s,&call)
    if !testing.expect(t,!call.failed,call.error.message) {return}
    testing.expect_value(t,applied.changed,3)
    testing.expect_value(t,core.at(&f.world.lights,0).color,[3]f32{1,0.5,0})
    testing.expect_value(t,core.at(&f.world.lights,1).color,[3]f32{1,1,0})
    testing.expect_value(t,core.at(&f.world.lights,2).color,[3]f32{1,0.5,0})
    testing.expect_value(t,f.world.quality.level,i32(3))
    testing.expect(t,panel_settings_stamp(s)!=stamp)
    testing.expect(t,!draw(s) && tool_panel_shown(s))

    restore:=Api_Panel_Params{id=saved.id}
    restored:Api_Panel_Restored
    method={name="panel.restore",params_id=Api_Panel_Params,result_id=Api_Panel_Restored}
    call={method=&method,params=&restore,result=&restored,allocator=context.temp_allocator}
    api_panel_restore(s,&call)
    if !testing.expect(t,!call.failed,call.error.message) {return}
    testing.expect_value(t,restored.restored,3)
    for i in 0..<3 {testing.expect_value(t,core.at(&f.world.lights,i).color,[3]f32{f32(i),1,0})}
    testing.expect_value(t,f.world.quality.level,i32(1))
    testing.expect(t,f.world.quality.sharp && panel_settings_stamp(s)==stamp)
    testing.expect(t,draw(s))
    escape_run(s,s.gui,s.viewport,s.selection)
    testing.expect(t,!tool_panel_shown(s))
}

@(test)
panel_play_keeps_the_last_channel_edit_over_a_four_channel_preset :: proc(t:^testing.T) {
    doc,game:Panel_Test_Fixture
    if !panel_test_init(t,&doc) {return}
    defer panel_test_free(&doc)
    if !panel_test_init(t,&game) {return}
    defer panel_test_free(&game)
    s:=&doc.session
    defer delete(s.edit_selection.entities)
    s.runs[0]={world=&game.world,id=1}
    s.mode=.Paused
    p,why:=panel_test_parse(t,`{"title":"Glow","buttons":[{"name":"Bright","sets":[
        {"component":"Look","field":"emission","value":[4,2,1,0.5]}]}],
        "rows":[{"component":"Look","field":"emission"}]}`)
    if !testing.expect_value(t,why,"") {return}
    if !testing.expect_value(t,panel_check(s,p),"") {return}
    row,field,problem:=panel_inspect(s,shown_world(s),&p.rows[0].place)
    if !testing.expect_value(t,problem,"") {return}
    row.project_panel=p
    local:=core.edit(&game.world.looks,game.entities[0])
    for keep in ([]bool{false,true}) {
        local.emission={3,1,2,1}
        red:=f32(6)
        inspect_write(&row,int(field.offset),mem.ptr_to_bytes(&red))
        _,problem=panel_press(s,p,0)
        if !testing.expect_value(t,problem,"") {return}
        testing.expect_value(t,local.emission,[4]f32{4,2,1,0.5})
        red=8
        inspect_write(&row,int(field.offset),mem.ptr_to_bytes(&red))
        local.emission={1,1,1,1}
        testing.expect_value(t,panel_finish_preview(s,keep),"")
        if !keep {testing.expect_value(t,local.emission,[4]f32{3,1,2,1})}
        expected:=[4]f32{8,2,1,0.5} if keep else [4]f32{}
        testing.expect_value(t,core.at(&doc.world.looks,0).emission,expected)
    }
}

@(test)
library_reload_preserves_panel_views_by_file_name :: proc(t:^testing.T) {
    f:Panel_Test_Fixture
    if !panel_test_init(t,&f) {return}
    defer panel_test_free(&f)
    s,panels:=&f.session,&f.panels
    s.project_root=base.test_folder(t,"panel-reload")
    if s.project_root=="" {return}
    _=os.make_directory_all(panel_folder(s))
    data:=transmute([]u8)string(PANEL_TEST_TEXT)
    for id in ([2]string{"lights","sky"}) {
        if !testing.expect(t,os.write_entire_file(panel_file(s,id),data)==nil) {return}
    }
    panels_sync(s,panels)
    if !testing.expect_value(t,len(panels.list),2) {return}
    panel_show(s,panels,1,true)
    panels.list[0].scroll={2,12}
    panels.list[1].scroll={4,36}
    if !testing.expect(t,os.write_entire_file(panel_file(s,"audio"),data)==nil) {return}
    s.library_generation+=1
    panels_sync(s,panels)
    if !testing.expect_value(t,len(panels.list),3) {return}
    testing.expect(t,panel_shown(panels)==&panels.list[2])
    testing.expect_value(t,panels.list[0].scroll,[2]f32{})
    testing.expect_value(t,panels.list[1].scroll,[2]f32{2,12})
    testing.expect_value(t,panels.list[2].scroll,[2]f32{4,36})
    if !testing.expect(t,os.remove(panel_file(s,"sky"))==nil) {return}
    s.library_generation+=1
    panels_sync(s,panels)
    testing.expect(t,panel_shown(panels)==nil)
}

@(test)
restore_only_resolves_persistent_ids_in_the_original_document :: proc(t:^testing.T) {
    a,b:Panel_Test_Fixture
    if !panel_test_init(t,&a) {return}
    defer panel_test_free(&a)
    if !panel_test_init(t,&b) {return}
    defer panel_test_free(&b)
    p,_:=panel_test_parse(t,PANEL_TEST_TEXT)
    base.text_set(p.id[:],"lab")
    s:=&a.session
    _,why:=panel_press(s,p,0)
    if !testing.expect_value(t,why,"") {return}
    history.edits_flush(&a.edits,edited_world(s),&a.selection)

    // The other tab shares the panel list and has identical handles and persistent ids.
    b.session.panels=&a.panels
    b.world.quality.level=2
    core.edit(&b.world.looks,b.entities[0]).tint={0,1,0}
    testing.expect_value(t,panel_kept_count(&b.session,p),0)
    restored,problem:=panel_restore(&b.session,p)
    testing.expect_value(t,problem,"")
    testing.expect_value(t,restored,0)
    testing.expect_value(t,b.world.quality.level,i32(2))
    other,_:=core.get(&b.world.looks,b.entities[0])
    testing.expect_value(t,other.tint,[3]f32{0,1,0})

    _,why=panel_press(&b.session,p,0)
    if !testing.expect_value(t,why,"") {return}
    history.edits_flush(&b.edits,edited_world(&b.session),&b.selection)

    // One original is gone and the other now has a different handle.
    core.destroy(&a.world.entities,a.entities[0])
    core.destroy(&a.world.entities,a.entities[2])
    test_world_settle(&a.world)
    replacement:=core.create(&a.world.entities)
    core.add(&a.world.ids,replacement,{value=0x10})
    core.add(&a.world.looks,replacement,{tint={1,0,0}})
    test_world_settle(&a.world)
    history.edits_flush(&a.edits,edited_world(s),&a.selection)
    restored,problem=panel_restore(s,p)
    testing.expect_value(t,problem,"")
    testing.expect_value(t,restored,2)
    testing.expect_value(t,a.world.quality.level,i32(1))
    look,_:=core.get(&a.world.looks,replacement)
    testing.expect_value(t,look.tint,[3]f32{})

    restored,problem=panel_restore(&b.session,p)
    testing.expect_value(t,problem,"")
    testing.expect_value(t,restored,3)
    testing.expect_value(t,b.world.quality.level,i32(2))
    other,_=core.get(&b.world.looks,b.entities[0])
    testing.expect_value(t,other.tint,[3]f32{0,1,0})
}
