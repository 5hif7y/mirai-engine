package editor

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "mirai:asset"
import "mirai:cook/author"
import "mirai:core"
import "mirai:editor/api"
import "mirai:editor/history"
import "mirai:host"
import "mirai:platform"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:ui"

@(private)
documents_test_frame :: proc(s:^Session,input:ui.Input) -> ui.Frame {
    ctx:=s.gui.ctx
    s.gui.named_count=0
    ui.frame_begin(ctx,input)
    if ui.panel(ctx,ui.id(ctx,"documents_test_bar"),{width=ui.fixed(input.size.x),height=ui.fixed(ui.metric(ctx,"bar_height")),padding=0,gap=0}) {documents_build(s)}
    return ui.frame_end(ctx)
}

@(test)
document_tabs_hover_as_one_surface_and_close_independently :: proc(t:^testing.T) {
    ctx:ui.Context
    testing.expect(t,test_ui_init(&ctx,{}))
    defer ui.context_destroy(&ctx)
    gui:=Editor_Ui{ctx=&ctx}
    document:Document
    edits:history.Edits
    session:=Session{gui=&gui,document=&document,edits=&edits}
    document_name(&document,"scenes/Active.scene","")
    append(&session.documents,Document_Tab{})
    other:Document_Tab
    document_name(&other.document,"scenes/LongerDocument.scene","")
    append(&session.documents,other)
    defer delete(session.documents)
    shape_fill :: proc(frame:ui.Frame,rect:ui.Rect) -> [4]f32 {
        for shape in frame.shapes {
            if shape.bounds==([4]f32{rect.x,rect.y,rect.w,rect.h}) {return shape.fill}
        }
        return {}
    }
    input:=ui.Input{size={460,100},pointer_absent=true}
    frame:ui.Frame
    for _ in 0..<3 {frame=documents_test_frame(&session,input)}
    complete:=false
    for &leaf in ctx.layout.texts[:ctx.layout.text_count] {
        if leaf.spans_len<1 || leaf.shown!=1 {continue}
        if ctx.layout.spans[leaf.spans_first+leaf.spans_len-1].text==document_title(&other.document) {
            complete=leaf.ellipsis && !ctx.layout.lines[leaf.lines_first].cut
        }
    }
    testing.expect(t,complete,"a tab with room for its title shows the last glyph")
    active,_:=ui.widget_rect(&ctx,shell_id(&gui,"document_look",1))
    idle,_:=ui.widget_rect(&ctx,shell_id(&gui,"document_look",2))
    testing.expect(t,active.h==ui.metric(&ctx,"bar_height") && idle.y+idle.h<active.y+active.h,"the active document connects to the toolbar in front of the inactive tabs")
    surface,_:=ui.widget_rect(&ctx,shell_id(&gui,"document_surface",2))
    testing.expect(t,surface.y<=active.y && surface.h==ui.metric(&ctx,"bar_height"),"an inactive tab takes clicks up to the edge of the window")
    idle_fill:=shape_fill(frame,idle)
    tab,_:=ui.widget_rect(&ctx,shell_id(&gui,"document_tab",2))
    close,_:=ui.widget_rect(&ctx,shell_id(&gui,"document_close",2))
    input.pointer_absent=false
    input.pointer=ui.rect_center(tab)
    frame=documents_test_frame(&session,input)
    hovered:=shape_fill(frame,idle)
    testing.expect(t,hovered!=idle_fill && hovered[3]>0,"hovering the title lights the entire tab surface")
    testing.expect_value(t,shape_fill(frame,close),[4]f32{})
    input.pointer=ui.rect_center(close)
    frame=documents_test_frame(&session,input)
    testing.expect_value(t,shape_fill(frame,idle),hovered)
    testing.expect(t,shape_fill(frame,close)[3]>0,"hovering the close control adds its circular highlight")
    input.pressed,input.down={.Left},{.Left}
    documents_test_frame(&session,input)
    testing.expect(t,.Document_Close in session.requests && .Document_Switch not_in session.requests)
    testing.expect_value(t,session.document_request,1)
    testing.expect_value(t,ctx.stats.layout_errors,u32(0))
}

@(test)
document_tabs_scroll_and_reveal_the_active_document_with_clipped_native_regions :: proc(t:^testing.T) {
    ctx:ui.Context
    testing.expect(t,test_ui_init(&ctx,{}))
    defer ui.context_destroy(&ctx)
    gui:=Editor_Ui{ctx=&ctx,documents_reveal=true}
    document:Document
    edits:history.Edits
    session:=Session{gui=&gui,document=&document,edits=&edits,active_document=19}
    for index in 0..<20 {
        tab:Document_Tab
        document_name(&tab.document,fmt.tprintf("scenes/Document_%02d.scene",index),"")
        append(&session.documents,tab)
    }
    defer delete(session.documents)
    document=session.documents[19].document
    for _ in 0..<3 {documents_test_frame(&session,{size={420,100},pointer_absent=true})}
    testing.expect_value(t,ctx.stats.layout_errors,u32(0))
    strip,found:=ui.widget_rect(&ctx,shell_id(&gui,"documents_strip"))
    testing.expect(t,found && gui.documents_scroll>0,"activating a clipped tab reveals it")
    last,_:=ui.widget_rect(&ctx,shell_id(&gui,"document_tab",20))
    testing.expect(t,last.x>=strip.x-0.01 && last.x+last.w<=strip.x+strip.w+0.01)
    next,next_found:=ui.widget_rect(&ctx,shell_id(&gui,"documents_next"))
    previous,previous_found:=ui.widget_rect(&ctx,shell_id(&gui,"documents_previous"))
    testing.expect(t,next_found && previous_found && next.w>0 && previous.w>0)
    before:=gui.documents_scroll
    documents_test_frame(&session,{size={420,100},pointer=ui.rect_center(previous),pressed={.Left},down={.Left},clicks=1})
    testing.expect(t,gui.documents_scroll<before,"the previous arrow scrolls without switching documents")
    documents_test_frame(&session,{size={420,100},pointer=ui.rect_center(previous),released={.Left}})
    before=gui.documents_scroll
    documents_test_frame(&session,{size={420,100},pointer=ui.rect_center(strip),wheel={2,0}})
    testing.expect(t,gui.documents_scroll<before,"horizontal wheel input moves the document strip")
    gui.documents_reveal=true
    documents_test_frame(&session,{size={420,100},pointer_absent=true})
    gui.documents_scroll-=107
    documents_test_frame(&session,{size={420,100},pointer_absent=true})
    gui.rects.bar={0,0,420,ui.metric(&ctx,"bar_height")}
    regions:[NAMED_CAPACITY+1]platform.Window_Region
    count:=shell_regions(&session,regions[:])
    for region in regions[:count] {
        if region.kind!=.Client {continue}
        testing.expect(t,region.rect.x>=0 && region.rect.x+region.rect.w<=420.01,"native client regions stay inside the displayed bar")
    }
    testing.expect(t,gui.named_count<=12,"clipped documents do not consume native hit regions")
    partial,_:=ui.widget_rect(&ctx,shell_id(&gui,"document_close",15))
    clipped:=ui.rect_intersect(partial,strip)
    testing.expect(t,clipped.w>0 && clipped.w<partial.w,"the fixture includes a partially visible tab control")
    clipped_region:=false
    for region in regions[:count] {
        if region.kind==.Client && abs(region.rect.x-clipped.x)<0.01 && abs(region.rect.w-clipped.w)<0.01 {clipped_region=true;break}
    }
    testing.expect(t,clipped_region,"the native window receives only the visible part of a clipped tab control")
    testing.expect_value(t,ctx.stats.layout_errors,u32(0))
}

// A scene that waits for the question about the open one does not drop what
// was asked in the same frame.
@(test)
the_question_before_opening_a_scene_keeps_the_other_requests_of_the_frame :: proc(t:^testing.T) {
    gui:Editor_Ui
    document:Document
    edits:history.Edits
    // An agent at work in the open scene is asked about before it changes.
    ai:=new(Ai);defer free(ai)
    ai.task_count=1
    s:=Session{gui=&gui,document=&document,edits=&edits,ai=ai}
    append(&s.documents,Document_Tab{})
    defer delete(s.documents)
    s.open_length=copy(s.open_path[:],"scenes/other.scene")
    s.requests={.Open,.Quit}
    requests_run(&s)
    testing.expect(t,gui.modal==.Confirm && gui.pending==.Open_Scene)
    testing.expect(t,s.quit)
}

// Escape closes a dialog as its Cancel does: nothing of what it asked about stays.
@(test)
escape_closes_a_dialog_with_what_it_asks_about :: proc(t:^testing.T) {
    gui:Editor_Ui
    viewport:Viewport
    selection:history.Selection
    edits:history.Edits
    s:=Session{gui=&gui,edits=&edits,selection=&selection,viewport=&viewport}
    for modal in ([]Modal{.Confirm,.Delete_Asset}) {
        gui.modal=modal
        if modal==.Confirm {
            gui.pending=.New
            escape_run(&s,&gui,&viewport,&selection)
            testing.expect(t,gui.modal==.None && gui.pending==.None && .New not_in s.requests,"what the question waited for does not go on")
            continue
        }
        gui.delete_asset={1,2}
        escape_run(&s,&gui,&viewport,&selection)
        testing.expectf(t,gui.modal==.None && gui.delete_asset=={},"%v",modal)
    }
}

// Whether the scene of a file has an entity named name.
@(private="file")
documents_test_has :: proc(f:^Prefab_Fixture,file,name:string) -> bool {
    loaded:asset.Scene
    if asset.scene_load(&loaded,&f.assets.types,file,context.temp_allocator)!=.None {return false}
    defer asset.scene_destroy(&loaded)
    for &held in asset.scene_names(&loaded) {
        if base.text_get(held[:])==name {return true}
    }
    return false
}

// A document without a file writes nothing; once it has one, every step that
// ends reaches it, undo too, and an open gesture waits for its end.
@(test)
the_steps_of_a_document_reach_its_file_once_it_has_one :: proc(t:^testing.T) {
    f:=prefab_open(t,"document-flush");if f==nil {return}
    s:=&f.s
    w:=edited_world(s)
    entity_create(s,{name="Rock",named=true})
    core.world_settle(w)
    prefab_fixture_step(f)
    testing.expect(t,files_flush(s,true))
    testing.expect_value(t,asset.registry_scan(&f.assets.registry),asset.Error.None)
    testing.expect(t,len(f.assets.registry.files)==0 && document_file(s.document)=="","no file is made for it")

    testing.expect_value(t,document_file_give(s,"level.scene"),Document_Error.None)
    file:=scene_file(s,"level.scene")
    testing.expect(t,!os.exists(file),"the file is written by the next flush")
    testing.expect(t,files_flush(s,true) && documents_test_has(f,file,"Rock"))

    tree:=entity_create(s,{name="Tree",named=true})
    core.world_settle(w)
    prefab_fixture_step(f)
    testing.expect(t,files_flush(s,true) && documents_test_has(f,file,"Tree"))
    testing.expect(t,history.undo(&f.edits,w,&f.selection))
    testing.expect(t,files_flush(s,true) && !documents_test_has(f,file,"Tree") && documents_test_has(f,file,"Rock"))
    testing.expect(t,history.redo(&f.edits,w,&f.selection))
    testing.expect(t,files_flush(s,true) && documents_test_has(f,file,"Tree"))

    tree=api_entity(w,api_entity_id(w,tree))
    opened,ready:=edit_open(s,"Rename")
    testing.expect(t,ready && entity_rename(s,tree,"Oak"))
    testing.expect(t,!files_flush(s,true) && !documents_test_has(f,file,"Oak"),"an open gesture is no step yet")
    edit_close(s,opened)
    prefab_fixture_step(f)
    testing.expect(t,files_flush(s,true) && documents_test_has(f,file,"Oak"))
}

@(test)
an_old_scene_reports_its_version_and_leaves_the_open_document_alone :: proc(t:^testing.T) {
    f:=prefab_open(t,"document-version");if f==nil {return}
    s:=&f.s
    if !testing.expect_value(t,test_document_write(s,"level.scene"),Document_Error.None) {return}
    file:=scene_file(s,"old.scene")
    old:asset.Scene
    if !testing.expect_value(t,asset.scene_init(&old,&f.assets.types,{42,7}),asset.Error.None) {return}
    defer asset.scene_destroy(&old)
    old.doc.kind_version=asset.SCENE_VERSION-1
    if !testing.expect_value(t,asset.scene_save(&old,file),asset.Error.None) {return}
    error:=scene_open(s,file)
    testing.expect_value(t,error,Document_Error.Version)
    expected:=fmt.tprintf("scene version mismatch: expected v%d, got v%d",asset.SCENE_VERSION,old.doc.kind_version)
    testing.expect_value(t,document_error_text(error,file),expected)
    testing.expect_value(t,document_path(s.document),"level.scene")
}

@(test)
external_changes_keep_the_document_gestures_and_undo_history :: proc(t:^testing.T) {
    f:=prefab_open(t,"document-follow");if f==nil {return}
    s:=&f.s
    w:=edited_world(s)
    rock:=entity_create(s,{name="Rock",named=true})
    core.world_settle(w)
    prefab_fixture_step(f)
    id:=api_entity_id(w,rock)
    if !testing.expect_value(t,test_document_write(s,"level.scene"),Document_Error.None) {return}
    file:=document_file(s.document)
    steps:=len(f.edits.steps)
    testing.expect(t,steps>0)
    s.document.source_stamp[1]-=1
    testing.expect(t,files_flush(s,true))
    testing.expect_value(t,len(f.edits.steps),steps)

    outside:asset.Scene
    if !testing.expect_value(t,asset.scene_load(&outside,&f.assets.types,file),asset.Error.None) {return}
    asset.scene_entity_rename(&outside,id,"Boulder")
    testing.expect_value(t,asset.scene_save(&outside,file),asset.Error.None)
    asset.scene_destroy(&outside)
    // No watch event has arrived when the gesture ends.
    s.document.stale=true
    for mode in ([]Mode{.Play,.Edit}) {
        s.mode=mode
        s.edits.open=mode==.Edit
        testing.expect(t,!files_flush(s,true))
        testing.expect_value(t,s.edits.open,mode==.Edit)
        testing.expect_value(t,s.mode,mode)
        testing.expect_value(t,len(f.edits.steps),steps)
    }
    s.edits.open=false
    testing.expect(t,!files_flush(s,true))
    testing.expect_value(t,s.flush.told,Document_Error.External_Change)
    testing.expect_value(t,entity_name(w,api_entity(w,id)),"Rock")
    testing.expect_value(t,len(f.edits.steps),steps)
    testing.expect(t,documents_test_has(f,file,"Boulder"))
    replacement,read:=os.read_entire_file(file,context.temp_allocator)
    if !testing.expect(t,read==nil && os.write_entire_file(file,"broken")==nil) {return}
    testing.expect(t,document_reload(s)!=.None)
    testing.expect_value(t,entity_name(w,api_entity(w,id)),"Rock")
    testing.expect_value(t,len(f.edits.steps),steps)
    if !testing.expect(t,os.write_entire_file(file,replacement)==nil) {return}
    method:=api.Method{result_id=Api_File_Result}
    result:Api_File_Result
    call:=api.Call{method=&method,result=&result,allocator=context.temp_allocator}
    api_document_reload(s,&call)
    if !testing.expect(t,!call.failed,call.error.message) {return}
    testing.expect_value(t,entity_name(edited_world(s),api_entity(edited_world(s),id)),"Boulder")
    testing.expect_value(t,len(f.edits.steps),0)
    testing.expect(t,!s.document.stale && !document_file_conflict(s) && files_flush(s,true))
    testing.expect_value(t,s.flush.told,Document_Error.None)
    testing.expect(t,documents_test_has(f,file,"Boulder"))
}

// A scene asked to open, by a person or by the start of a window, shows its
// tab and the line of the load from the frame of the request, before it is
// read, and until a frame drew it resident. The selection the start asked for
// comes once the scene is open.
@(test)
the_tab_of_a_scene_that_opens_loads_from_the_first_frame_until_it_is_resident :: proc(t:^testing.T) {
    f:=prefab_open(t,"document-loading");if f==nil {return}
    s:=&f.s
    rock:=entity_create(s,{name="Rock",named=true})
    core.world_settle(edited_world(s))
    prefab_fixture_step(f)
    if !testing.expect_value(t,test_document_write(s,"level.scene"),Document_Error.None) {return}
    history.selection_add(s.selection,rock)
    selected:=selected_ids(s)
    file:=document_file(s.document)
    scene_new(s)
    testing.expect_value(t,document_loading_tab(s),-1)
    s.start_select=strings.clone(selected)
    // An agent that already drives the editor does not make the start ask first.
    working:=&f.ai.tasks[0];working.id=1;working.world=s.edit_world;working.state=.Running
    f.ai.task_count=1
    testing.expect_value(t,ai_working_count(s),1)
    start_open(s,"level.scene")
    defer documents_free(s)
    buffer:[SCENE_LOAD_TEXT]u8
    for frame in 0..<2 {
        testing.expectf(t,document_file(s.document)!=file && .Open in s.requests,"frame %d: the scene is read at the end of the second frame",frame)
        testing.expect_value(t,document_loading_tab(s),s.active_document)
        name,waits,loading:=scene_load_status(s,buffer[:])
        testing.expect(t,loading && strings.contains(name,"level") && waits!="",name)
        testing.expect_value(t,len(s.selection.entities),0)
        requests_run(s)
    }
    testing.expect(t,document_file(s.document)==file && .Open not_in s.requests)
    testing.expect(t,len(s.selection.entities)==1 && s.start_select=="","the selection of the start comes with the scene")
    testing.expect_value(t,document_loading_tab(s),s.active_document)
    // Once it is the document, the line says what it waits for.
    waits:=scene_load_waits(buffer[:],{.Uploads,.Pipelines},{programs=1,pipelines=2,assets=3},false)
    testing.expect(t,strings.contains(waits,"3 ") && strings.contains(waits,"3 shaders"),waits)
    host.load_profile_frame(&f.app,true)
    testing.expect_value(t,document_loading_tab(s),-1)
    _,_,loading:=scene_load_status(s,buffer[:])
    testing.expect(t,!loading)
    testing.expect(t,start_deferred({}) && !start_deferred({headless=true}) && !start_deferred({hidden=true}) && !start_deferred({frames=3}),"a window a person looks at draws before the scene is read")
}

@(test)
author_requests_target_the_open_world_at_one_revision_in_one_undo_step :: proc(t:^testing.T) {
    f:=prefab_open(t,"author-revision");if f==nil {return}
    s:=&f.s
    state:Api_State
    f.api.state=&state
    api_schema_build(s,&state)
    defer api_schema_free(&state)
    s.project_root=f.root
    if !testing.expect(t,os.write_entire_file(fmt.tprintf("%s/project.mirai",f.root),`{"name":"Proof"}`)==nil) {return}
    prefab:asset.Scene
    if !testing.expect(t,asset.scene_init(&prefab,&f.assets.types,{42,7},kind=asset.KIND_PREFAB)==.None) {return}
    defer asset.scene_destroy(&prefab)
    asset.scene_entity_add(&prefab,1,0,"Crate")
    asset.scene_entity_add(&prefab,2,1,"Lid")
    if !testing.expect(t,asset.scene_save(&prefab,scene_file(s,"crate.prefab"))==.None) {return}
    if !testing.expect(t,asset.registry_scan(&f.assets.registry)==.None) {return}
    if !testing.expect_value(t,test_document_write(s,"level.scene"),Document_Error.None) {return}
    w:=edited_world(s)
    read_method:=api.Method{params_id=api.Author_Read,result_id=api.Author_Read_Result}
    params:=api.Author_Read{asset="level.scene"}
    result:api.Author_Read_Result
    read:=api.Call{method=&read_method,params=&params,result=&result,allocator=context.temp_allocator}
    api_author_read(s,&read)
    snapshot:struct {revision:string}
    if !testing.expect(t,!read.failed && serial.text_decode(string(result.document),&snapshot,context.temp_allocator,skip_unknown=true)=="" && snapshot.revision==author_revision(s),read.error.message) {return}
    request:=api.Author_Apply{kind="scene",verb="patch",expected=snapshot.revision,edits={
        {asset="level.scene",text=`{"entities":[{"name":"First"}]}`},
        {asset="level.scene",text=`{"entities":[{"name":"Second"}]}`},
    }}
    apply :: proc(s:^Session,request:^api.Author_Apply) -> string {
        method:=api.Method{params_id=api.Author_Apply,result_id=author.Apply_Result}
        result:author.Apply_Result
        call:=api.Call{method=&method,params=request,result=&result,allocator=context.temp_allocator}
        api_author_apply(s,&call)
        return call.error.message if call.failed else ""
    }
    steps:=len(f.edits.steps)
    before:=len(core.world_table_of(w,core.Id).entities)
    request.dry_run=true
    method:=api.Method{name="author.apply",params_id=api.Author_Apply,result_id=author.Apply_Result}
    preview:author.Apply_Result
    trial:=api.Call{method=&method,params=&request,result=&preview,allocator=context.temp_allocator}
    testing.expect(t,!api_call_edits(&trial))
    seed,cursor:=s.id_state,f.edits.cursor
    api_author_apply(s,&trial)
    if !testing.expect(t,!trial.failed && preview.dry_run && preview.revision==snapshot.revision,trial.error.message) {return}
    testing.expect(t,len(preview.created)==2 && preview.created[0].path=="First" && preview.created[1].path=="Second")
    testing.expect(t,len(preview.updated)==0 && len(preview.deleted)==0)
    cache:=prefabs_of(s)
    bases,stamps,serial_before:=len(cache.bases),len(cache.stamps),cache.bases_serial
    place:=api.Author_Apply{kind="scene",verb="patch",expected=snapshot.revision,dry_run=true,
        edits={{asset="level.scene",text=`{"entities":[{"name":"Box","prefab":"crate.prefab"}]}`}}}
    trial.params=&place
    api_author_apply(s,&trial)
    testing.expect(t,!trial.failed && preview.dry_run && len(preview.created)==2 &&
        preview.created[1].path=="Box/Lid",trial.error.message)
    testing.expect_value(t,cache.bases_serial,serial_before)
    testing.expect_value(t,len(cache.bases),bases)
    testing.expect_value(t,len(cache.stamps),stamps)
    arena:base.Arena
    if !testing.expect(t,base.arena_init(&arena,64<<10)) {return}
    defer base.arena_destroy(&arena)
    inactive:=api.Author_Apply{kind="scene",verb="patch",expected=snapshot.revision,dry_run=true,
        edits={{asset="crate.prefab",text=`{"entities":[{"name":"Crate","position":[2,0,0]}]}`}}}
    other:=api.Call{method=&method,params=&inactive,result=&preview,allocator=base.arena_allocator(&arena)}
    api_author_apply(s,&other)
    if !testing.expect(t,!other.failed && len(preview.updated)==1,other.error.message) {return}
    start:=uintptr(raw_data(arena.arena.data))
    testing.expect(t,uintptr(raw_data(preview.updated))-start<uintptr(base.arena_mark(&arena)))
    testing.expect(t,uintptr(raw_data(preview.revision))-start<uintptr(base.arena_mark(&arena)))
    testing.expect_value(t,preview.revision,snapshot.revision)
    original:=result.document
    api_author_read(s,&read)
    testing.expect(t,!read.failed && result.document==original,read.error.message)
    testing.expect_value(t,s.id_state,seed)
    testing.expect_value(t,f.edits.cursor,cursor)
    testing.expect_value(t,len(f.edits.steps),steps)
    testing.expect_value(t,len(core.world_table_of(w,core.Id).entities),before)
    testing.expect_value(t,author_revision(s),snapshot.revision)
    invalid:=api.Author_Apply{kind="scene",verb="patch",expected=snapshot.revision,dry_run=true,
        edits={{asset="level.scene",text=`{"entities":[{"name":"New"},{"name":"Bad","components":{"Missing":{}}}]}`}}}
    testing.expect(t,strings.contains(apply(s,&invalid),"Missing"))
    testing.expect_value(t,len(core.world_table_of(w,core.Id).entities),before)
    testing.expect_value(t,author_revision(s),snapshot.revision)
    request.dry_run=false
    if !testing.expect_value(t,apply(s,&request),"") {return}
    testing.expect_value(t,len(f.edits.steps),steps+1)
    testing.expect_value(t,len(core.world_table_of(w,core.Id).entities),before+2)
    update:=api.Author_Apply{kind="scene",verb="patch",expected=author_revision(s),dry_run=true,
        edits={{asset="level.scene",text=`{"entities":[{"name":"First","position":[1,2,3]},{"name":"Second","delete":true}]}`}}}
    trial.params=&update
    api_author_apply(s,&trial)
    testing.expect(t,!trial.failed && len(preview.updated)==1 && preview.updated[0].path=="First" &&
        len(preview.deleted)==1 && preview.deleted[0].path=="Second" &&
        len(preview.components_changed)==1 && preview.components_changed[0]=="Transform",trial.error.message)
    testing.expect_value(t,len(f.edits.steps),steps+1)
    testing.expect_value(t,len(core.world_table_of(w,core.Id).entities),before+2)
    testing.expect_value(t,author_revision(s),update.expected)
    live:Live_Open
    s.live=&live
    testing.expect(t,strings.contains(apply(s,&request),"Live"))
    s.live=nil
    testing.expect(t,strings.contains(apply(s,&request),"workspace changed"))
    testing.expect(t,history.undo(&f.edits,w,&f.selection))
    testing.expect_value(t,len(core.world_table_of(w,core.Id).entities),before)
    request.expected=author_revision(s)
    request.edits[1].text="{}"
    testing.expect(t,apply(s,&request)!="")
    testing.expect_value(t,len(core.world_table_of(w,core.Id).entities),before)
    // A prefab the open scene places changes by its file: its instances follow in the same step.
    box:=api.Author_Apply{kind="scene",verb="patch",expected=author_revision(s),edits={{asset="level.scene",text=`{"entities":[{"name":"Box","prefab":"crate.prefab"}]}`}}}
    if !testing.expect_value(t,apply(s,&box),"") {return}
    steps=len(f.edits.steps)
    lid:=api.Author_Apply{kind="scene",verb="patch",expected=author_revision(s),edits={{asset="crate.prefab",text=`{"root":"Crate/Lid","entities":[{"position":[0,3,0]}]}`}}}
    if !testing.expect_value(t,apply(s,&lid),"") {return}
    lid_height :: proc(w:core.World_Ref) -> f32 {
        e:=core.entity_named(core.read(core.world_table_of(w,core.Name)),"Lid")
        local,_:=core.get(core.world_table_of(w,core.Transform),e)
        return local.position.y
    }
    testing.expect_value(t,lid_height(w),3)
    testing.expect_value(t,len(f.edits.steps),steps+1)
    testing.expect(t,history.undo(&f.edits,w,&f.selection))
    testing.expect_value(t,lid_height(w),0)
}
