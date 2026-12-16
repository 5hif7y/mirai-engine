package author

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "mirai:asset"
import "mirai:host/uitree"
import "mirai:host"
import "mirai:core"
import inp "mirai:engine/input"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:ui"

// A project whose .ui only the memory of the registry holds, as an editor
// has them until their step ends.
@(private="file")
Project :: struct {
    root:string,
    registry:asset.Registry,
    types:asset.Types,
    assets:Assets,
}

@(private="file")
project_init :: proc(t:^testing.T,p:^Project,name:string) -> bool {
    p.root=base.test_folder(t,fmt.tprintf("ui-inspector-%s",name))
    if p.root=="" {return false}
    asset.registry_init(&p.registry,p.root)
    asset.types_init(&p.types)
    p.assets={&p.registry,&p.types}
    return true
}

@(private="file")
project_destroy :: proc(p:^Project) {
    asset.registry_destroy(&p.registry)
    asset.types_destroy(&p.types)
}

// ---------------------------------------------------------------- widgets

@(private="file") THEME_FILE_ID :: base.Asset_Id{0xfe,1}
@(private="file") ROW_ID :: base.Asset_Id{0xa0,1}
@(private="file") OUTER_ID :: base.Asset_Id{0xa1,1}
@(private="file") SCREEN_FILE_ID :: base.Asset_Id{0xa2,1}


@(private="file")
project_doc :: proc(t:^testing.T,p:^Project,path:string,id:base.Asset_Id,text:string,loc:=#caller_location) -> (r:ui.Tree_Data,ok:bool) {
    _,exists:=asset.registry_find(&p.registry,id)
    written:Written
    bytes,_,why:=ui_apply(p.assets,nil,id,"",text,nil,&written,!exists,false)
    if !testing.expectf(t,why=="","%s: %s",path,why,loc=loc) {return}
    if !testing.expect_value(t,asset.registry_memory_set(&p.registry,path,bytes),asset.Error.None,loc=loc) {return}
    r,_,ok=uitree.read(&p.registry,&p.types,id)
    testing.expect(t,ok,"the file reads back",loc=loc)
    return
}

@(private="file")
doc_text :: proc(p:^Project,id:base.Asset_Id) -> string {
    w:serial.Writer
    serial.writer_init(&w,0,context.temp_allocator)
    if document_read(p.assets,id,"",&w,"en")!="" {return ""}
    return compact(serial.writer_bytes(&w))
}

@(private="file") WIDGET_THEME :: `{"tokens":{"ink":"#102030"},"styles":{"row":{"width":"grow","gap":22},"label":{"size":12,"color":"ink"},"knob":{"size":14,"color":"ink"}}}`
@(private="file") WIDGET_ROW :: `{"use":["ui/theme.ui"],"params":{"label":"label.text","options":"control.text","bind":"data"},"nodes":[{"name":"row","kind":"Box","style":"row","children":[{"name":"label","kind":"Text","style":"label"},{"name":"control","kind":"Selector","style":"knob","bind_value":"@"}]}]}`
@(private="file") WIDGET_OUTER :: `{"use":["ui/select_row.ui"],"params":{"heading":"inner.label","dim":"bind_visible"},"nodes":[{"name":"outer","kind":"Box","slot":true,"children":[{"name":"inner","kind":"select_row","options":"A|B","bind":"Game.a"}]}]}`
@(private="file") WIDGET_SCREEN :: `{"use":["ui/outer.ui","ui/select_row.ui"],"nodes":[{"name":"root","kind":"Box","children":[{"name":"first","kind":"outer","heading":"Hello","children":[{"name":"held","kind":"Button","text":"Ok"}]},{"name":"second","kind":"select_row","label":"Volume","options":"Low|High","bind":"Game.volume"}]}]}`

@(private="file")
widgets_project :: proc(t:^testing.T,p:^Project,name:string) -> (screen:ui.Tree_Data,ok:bool) {
    if !project_init(t,p,name) {return}
    project_doc(t,p,"ui/theme.ui",THEME_FILE_ID,WIDGET_THEME) or_return
    project_doc(t,p,"ui/select_row.ui",ROW_ID,WIDGET_ROW) or_return
    project_doc(t,p,"ui/outer.ui",OUTER_ID,WIDGET_OUTER) or_return
    return project_doc(t,p,"ui/screen.ui",SCREEN_FILE_ID,WIDGET_SCREEN)
}

@(test)
a_file_has_one_row_and_stays_in_use_until_a_document_takes_it_away :: proc(t:^testing.T) {
    p:Project
    _,ok:=widgets_project(t,&p,"widget-use")
    if !ok {return}
    defer project_destroy(&p)
    // A file a use names and a style comes from is one row, called as the file.
    page:=base.Asset_Id{0xc4,1}
    r,made:=project_doc(t,&p,"ui/page.ui",page,`{"use":["ui/select_row.ui"],"nodes":[{"name":"root","kind":"Box","style":"row","children":[{"name":"use","kind":"select_row"}]}]}`)
    if !made {return}
    if !testing.expect_value(t,len(r.components),1) {return}
    testing.expect_value(t,serial.text_field(r.components[0].name[:]),"select_row")

    r,ok=project_doc(t,&p,"ui/page.ui",page,`{"nodes":[{"name":"root","kind":"Box"}]}`)
    if !ok {return}
    testing.expect_value(t,len(r.components),1)
    testing.expect(t,strings.contains(doc_text(&p,page),`"use":["ui/select_row.ui"]`))
    data,imports,imported:=uitree.read(&p.registry,&p.types,page)
    linked,linked_ok:=ui.tree_link(data,imports)
    testing.expect(t,imported && linked_ok)
    _,_,expanded:=ui.tree_expand(linked,context.temp_allocator)
    testing.expect(t,expanded,"a use no node makes still links")
    if _,ok=project_doc(t,&p,"ui/page.ui",page,`{"nodes":[{"name":"root","kind":"Box","children":[{"name":"use","kind":"select_row"}]}]}`);!ok {return}
    written:Written
    _,_,why:=ui_apply(p.assets,nil,page,"",`{"use":[]}`,nil,&written,false,false)
    testing.expect(t,strings.contains(why,"select_row"),why)
    r,ok=project_doc(t,&p,"ui/page.ui",page,`{"use":[],"nodes":[{"name":"root","kind":"Box"}]}`)
    if !ok {return}
    testing.expect_value(t,len(r.components),0)
    testing.expect_value(t,len(r.styles),1)
}

@(test)
a_widget_is_a_file_and_its_document_comes_back_the_same :: proc(t:^testing.T) {
    p:Project
    screen,ok:=widgets_project(t,&p,"widget-doc")
    if !ok {return}
    defer project_destroy(&p)
    files:=[?]struct{path:string,id:base.Asset_Id}{{"ui/select_row.ui",ROW_ID},{"ui/outer.ui",OUTER_ID},{"ui/screen.ui",SCREEN_FILE_ID}}
    for f in files {
        path,id:=f.path,f.id
        first:=doc_text(&p,id)
        if _,written:=project_doc(t,&p,path,id,first);!written {return}
        testing.expect_value(t,doc_text(&p,id),first)
    }
    text:=doc_text(&p,SCREEN_FILE_ID)
    for expected in ([]string{`"use":["ui/outer.ui","ui/select_row.ui"]`,`"kind":"select_row"`,`"kind":"outer"`,`"heading":"Hello"`,`"label":"Volume"`,`"bind":"Game.volume"`}) {
        testing.expectf(t,strings.contains(text,expected),"the document says %s: %s",expected,text)
    }
    testing.expect(t,!strings.contains(text,`"widget":`),"a use names no file but through use")
    testing.expect(t,strings.contains(doc_text(&p,ROW_ID),`"params":{"label":"label.text","options":"control.text","bind":"data"}`))
    imports,imported:=uitree.load_imports(&p.registry,&p.types,screen)
    linked,linked_ok:=ui.tree_link(screen,imports)
    if !testing.expect(t,imported && linked_ok) {return}
    expanded,pool,expanded_ok:=ui.tree_expand(linked,context.temp_allocator)
    if !testing.expect(t,expanded_ok) {return}
    // A parameter that reaches through a use, and a slot of a use.
    found:=false
    for &n in expanded {found||=serial.text_field(n.name[:])=="first/inner/label" && ui.tree_string(pool[:],n.text)=="Hello"}
    testing.expect(t,found,"a parameter of the widget a use holds reaches through it")
    held:=-1
    for &n,i in expanded {if serial.text_field(n.name[:])=="held" {held=i}}
    testing.expect(t,held>0 && serial.text_field(expanded[expanded[held].parent].name[:])=="first","what a use holds goes in its slot")
}

@(test)
a_document_says_what_is_wrong_with_what_it_uses :: proc(t:^testing.T) {
    p:Project
    _,ok:=widgets_project(t,&p,"widget-errors")
    if !ok {return}
    defer project_destroy(&p)
    cases:=[?]struct{id:base.Asset_Id,document,message:string}{
        {{0xb0,1},`{"use":["ui/none.ui"],"nodes":[]}`,"use[0]"},
        {OUTER_ID,`{"use":["ui/screen.ui"],"nodes":[{"name":"outer","kind":"Box","children":[{"name":"s","kind":"screen"}]}]}`,"uses this file back"},
        {{0xb0,1},`{"components":{}}`,"document has no 'components'"},
        {{0xb0,1},`{"use":["ui/select_row.ui"],"nodes":[{"name":"s","kind":"select_row","colour":"x"}]}`,"has no parameter 'colour'"},
        {{0xb0,1},`{"nodes":[{"name":"s","kind":"select_row"}]}`,"nodes[0]: kind 'select_row' is no Node_Kind and no widget"},
        {{0xb0,1},`{"params":{"x":"nope.text"},"nodes":[{"name":"s","kind":"Box"}]}`,"params.x: this file has no node 'nope'"},
        {{0xb0,1},`{"params":{"text":"s.text"},"nodes":[{"name":"s","kind":"Box"}]}`,"A node has a key of that name"},
        {{0xb0,1},`{"params":{"x":"s.text"},"nodes":[{"name":"s","kind":"Box"},{"name":"t","kind":"Box"}]}`,"it has one root"},
        {{0xb0,1},`{"use":["ui/select_row.ui"],"params":{"x":"s.volume"},"nodes":[{"name":"s","kind":"select_row"}]}`,"no parameter of 's'"},
    }
    for c in cases {
        written:Written
        _,_,why:=ui_apply(p.assets,nil,c.id,"",c.document,nil,&written,true,false)
        testing.expectf(t,strings.contains(why,c.message),"%s gave '%s'",c.document,why)
    }
    testing.expect_value(t,asset.registry_memory_remove(&p.registry,"ui/select_row.ui"),asset.Error.None)
    _,_,why:=uitree.read_checked(&p.registry,&p.types,SCREEN_FILE_ID)
    testing.expect(t,strings.contains(why,"use[0]") && strings.contains(why,"select_row"),why)
}

@(test)
a_commit_settles_what_a_style_gives_nodes_that_take_it :: proc(t:^testing.T) {
    p:Project
    if !project_init(t,&p,"commit") {return}
    defer project_destroy(&p)
    r,ok:=project_doc(t,&p,"ui/panel.ui",{0xc0,1},`{"styles":{"base":{"gap":6},"child":{"extends":"base","size":12}},"nodes":[{"name":"root","kind":"Box","style":"child"}]}`)
    if !ok {return}
    r,ok=project_doc(t,&p,"ui/panel.ui",{0xc0,1},`{"styles":{"base":{"gap":30}}}`)
    if !ok {return}
    testing.expect_value(t,r.style_infos[r.nodes[0].style].layout.gap,f32(30))
    testing.expect_value(t,r.nodes[0].layout.gap,f32(30))
}

@(test)
a_parameter_of_a_style_can_give_one_of_a_file_it_uses :: proc(t:^testing.T) {
    p:Project
    _,ok:=widgets_project(t,&p,"widget-style")
    if !ok {return}
    defer project_destroy(&p)
    tone:=base.Asset_Id{0xc1,1}
    if _,written:=project_doc(t,&p,"ui/tone.ui",tone,`{"use":["ui/theme.ui"],"params":{"accent":"label.style"},"nodes":[{"name":"tone","kind":"Box","children":[{"name":"label","kind":"Text","style":"label"}]}]}`);!written {return}
    id:=base.Asset_Id{0xc2,1}
    source :: `{"use":["ui/theme.ui","ui/tone.ui"],"nodes":[{"name":"page","kind":"Box","children":[{"name":"use","kind":"tone","accent":"knob"}]}]}`
    r,made:=project_doc(t,&p,"ui/page.ui",id,source)
    if !made || !testing.expect_value(t,len(r.overrides),1) {return}
    testing.expect_value(t,serial.text_field(r.style_infos[r.overrides[0].values.style].name[:]),"knob")
    written:Written
    _,_,why:=ui_apply(p.assets,nil,id,"",`{"node":"use","set":{"accent":"nothing"}}`,nil,&written,false,true)
    testing.expect(t,strings.contains(why,"nothing"),why)
}

@(test)
a_parameter_moved_in_a_widget_moves_what_its_uses_give :: proc(t:^testing.T) {
    p:Project
    _,ok:=widgets_project(t,&p,"widget-follow")
    if !ok {return}
    defer project_destroy(&p)
    before:=doc_text(&p,SCREEN_FILE_ID)
    if _,ok=project_doc(t,&p,"ui/select_row.ui",ROW_ID,`{"params":{"label":"label.text","options":"control.text","bind":"control.bind_value"}}`);!ok {return}
    screen,_,loaded:=uitree.read(&p.registry,&p.types,SCREEN_FILE_ID)
    if !testing.expect(t,loaded) {return}
    found:=false
    for &o in screen.overrides {
        if serial.text_field(o.node[:])=="control" {
            found=ui.tree_string(screen.text,o.values.bind_value)=="Game.volume" && ui.tree_string(screen.text,o.values.text)=="Low|High"
        }
    }
    testing.expect(t,found && screen.nodes[3].data.length==0)
    testing.expect_value(t,doc_text(&p,SCREEN_FILE_ID),before)
    put :: proc(user:rawptr,id:base.Asset_Id,bytes:[]u8) -> bool {
        p:=(^Project)(user)
        return asset.registry_memory_set(&p.registry,doc_path(p.assets,id),bytes)==.None
    }
    for rename in ([2]bool{true,false}) {
        params:=`{"params":{"options":"control.text","bind":"control.bind_value"}}`
        if rename {params=`{"params":{"caption":"label.text","options":"control.text","bind":"control.bind_value"}}`}
        written:Written
        bytes,changes,why:=ui_apply(p.assets,nil,ROW_ID,"",params,nil,&written,false,false)
        if !testing.expect(t,why=="" && put(&p,ROW_ID,bytes),why) {return}
        testing.expect_value(t,len(changes),2)
        for change in changes {testing.expect(t,put(&p,change.id,change.bytes))}
        testing.expect_value(t,strings.contains(doc_text(&p,OUTER_ID),"inner.caption"),rename)
        testing.expect_value(t,strings.contains(doc_text(&p,SCREEN_FILE_ID),`"caption":"Volume"`),rename)
        testing.expect_value(t,strings.contains(doc_text(&p,SCREEN_FILE_ID),`"heading":"Hello"`),rename)
    }
}

// The procedure a Draw names is one the game declares: one it lacks, or no
// procedure at all, is a problem that says what to write, before it runs.
@(test)
draws_the_game_lacks_are_problems_before_it_runs :: proc(t:^testing.T) {
    p:Project
    if !project_init(t,&p,"draw-names") {return}
    defer project_destroy(&p)
    screen,ok:=project_doc(t,&p,"screen.ui",SCREEN_FILE_ID,`{"nodes":[{"name":"menu","kind":"Box","children":[
        {"name":"map","kind":"Draw","draw":"minimap","width":40,"height":40},{"name":"blank","kind":"Draw"},
        {"name":"rows","kind":"Custom","draw":"list"}]}]}`)
    if !ok {return}
    found:[4]Bind_Problem
    declared:=[2]core.Draw_Info{{name="minimap"},{name="list",build=true}}
    info:=core.World_Info{draws=declared[:]}
    testing.expect_value(t,draw_names_check(nil,&screen,found[:]),0)
    if testing.expect_value(t,draw_names_check(&info,&screen,found[:]),1) {
        text:=bind_problem_text(p.assets,&found[0])
        testing.expectf(t,strings.contains(text,"Draw 'blank' has no draw"),"%s",text)
    }
    declared[1].build=false
    testing.expect_value(t,draw_names_check(&info,&screen,found[:]),2)
    testing.expect(t,strings.contains(bind_problem_text(p.assets,&found[1]),`@(ui="list")`))
    info.draws=nil
    if testing.expect_value(t,draw_names_check(&info,&screen,found[:]),3) {
        text:=bind_problem_text(p.assets,&found[0])
        testing.expectf(t,strings.contains(text,"Draw 'map' names 'minimap'") && strings.contains(text,`@(draw="minimap")`),"%s",text)
    }
    testing.expect_value(t,draw_names_check(&info,&screen,found[:1]),1)
}

@(test)
inspecting_a_subtree_carries_its_animation_parts_and_writes_back_unchanged :: proc(t:^testing.T) {
    p:Project
    if !project_init(t,&p,"subtree") {return}
    defer project_destroy(&p)
    source :: `{"animations":{"pop":{"opacity":[0,1]},"fade":{"opacity":[1,0]},
        "intro":{"kind":"Sequence","parts":["pop"]}},
        "nodes":[{"kind":"Box","children":[{"kind":"Text","events":{"shown":"intro"}},
        {"kind":"Text","events":{"hidden":"fade"}}]}]}`
    if _,ok:=project_doc(t,&p,"ui/screen.ui",SCREEN_FILE_ID,source);!ok {return}
    before:=doc_text(&p,SCREEN_FILE_ID)
    w:serial.Writer
    serial.writer_init(&w,0,context.temp_allocator)
    why:=document_read(p.assets,SCREEN_FILE_ID,"#1",&w,"en")
    if !testing.expect_value(t,why,"") {return}
    part:=string(serial.writer_bytes(&w))
    animations:=ui_json_items(ui_json_parse(part),"animations")
    if !testing.expect_value(t,len(animations),2) {return}
    testing.expect(t,animations[0].key=="pop" && animations[1].key=="intro")
    written:Written
    bytes,_,issue:=ui_apply(p.assets,nil,SCREEN_FILE_ID,"#1",part,nil,&written,false,false)
    if !testing.expect_value(t,issue,"") {return}
    testing.expect_value(t,compact(bytes),before)
    testing.expect(t,written.made==0 && written.removed==0)
}

@(test)
ui_paths_and_check_follow_record_types_in_reactive_sources :: proc(t:^testing.T) {
    Item :: struct {title:core.Text,icon:base.Asset_Id,rarity:i32}
    Slot :: struct {item:core.Record(Item),count:i32,cap:i32 `mirai:"readonly"`}
    Page :: enum u8 {Menu,Playing}
    Shell :: struct {page:Page}
    info:=core.World_Info{
        records=[]core.Record_Info{{type=Item,ref=core.Record(Item),info=type_info_of(Item)}},
        tables=[]core.Table_Info{{name="Slot",type=Slot,info=type_info_of(Slot)}},
        storages=[]core.Storage_Info{{name="Shell",type=Shell,info=type_info_of(Shell)}},
    }
    p:Project
    if !project_init(t,&p,"reactive") {return}
    defer project_destroy(&p)
    data,ok:=project_doc(t,&p,"ui/card.ui",ROW_ID,`{"state":{"open":true},"nodes":[
        {"kind":"Text","name":"title","text":"{t(Slot.item.title)}",
         "bind_visible":"$open && Slot.item.rarity >= 2 && Slot.count > 0"},
        {"kind":"Image","name":"icon","bind_image":"Slot.item.icon"},
        {"kind":"Number","name":"count","bind_value":"Slot.count"},
        {"kind":"Button","name":"play","set":{"Shell.page":"Playing","Slot.count":2,"$open":false}}]}`)
    if !ok {return}
    types:Bind_Types
    defer bind_types_free(&types)
    problems:[BIND_PROBLEMS]Bind_Problem
    count:=bind_check(&types,context.allocator,p.assets,&info,data,nil,true,problems[:])
    testing.expectf(t,count==0,"%s",serial.text_field(problems[0].reason[:]))
    for c in ([]struct{prefix,path,write:string}{
        {"Slot","Slot.count","Direct"},{"Slot","Slot.cap","Changed"},{"Slot.item","Slot.item.rarity","Changed"},
    }) {
        result,problem:=ui_paths(p.assets,&info,ROW_ID,"count","Value",c.prefix)
        found:=false
        for e in result.entries {found||=e.path==c.path && e.write==c.write}
        testing.expectf(t,found,"%s expected %s: %s",c.path,c.write,problem)
    }
    for c in ([]struct{node,binding,prefix,path:string}{
        {"icon","Image","Slot.item","Slot.item.icon"},
        {"title","Text","Slot.item","Slot.item.title"},
        {"title","Visible","","$open"},
    }) {
        result,problem:=ui_paths(p.assets,&info,ROW_ID,c.node,c.binding,c.prefix)
        found:=false
        for e in result.entries {found||=e.fits && e.path==c.path}
        testing.expectf(t,found,"%s missing: %s",c.path,problem)
    }
    for path in ([]string{"Slot.item.missing > 0","Slot.count >","$unknown"}) {
        pool:=make([dynamic]u8,context.temp_allocator)
        append(&pool,..data.text)
        data.nodes[0].bind_visible=ui.tree_string_add(&pool,path)
        data.text=pool[:]
        testing.expect_value(t,bind_check(&types,context.allocator,p.assets,&info,data,nil,true,problems[:]),1)
    }
}

@(test)
semantic_paths_are_checked_before_widget_data_is_supplied :: proc(t:^testing.T) {
    Provider :: struct {provider:host.UI_Bind_Provider}
    storage:=core.Storage_Info{place=.Shared,info=type_info_of(Provider),
        default=proc(dst:rawptr) {
            (^Provider)(dst).provider={namespace="stats",
                resolve=proc(_:^core.World_Info,path:string) -> (host.UI_Bind,bool) {
                    return {read=proc(_:core.World_Read,_:core.Entity,_:int,_:^core.Record_Set) -> (host.UI_Bind_Value,bool) {
                        return {},true
                    }},path=="health"
                },
            }
        },
    }
    info:=core.World_Info{storages=[]core.Storage_Info{storage}}
    direct:=true
    _,leaf,ok:=path_walk(&info,{},"@stats.health",direct=&direct)
    testing.expect(t,ok && !direct && leaf==type_info_of(f32))
    types:Bind_Types
    defer bind_types_free(&types)
    problems:[BIND_PROBLEMS]Bind_Problem
    for c in ([]struct{expr:string,failures:int}{
        {"@stats.health / 2",0},{"@stats.unknown",1},{"@stats.health.",1},
        {"@missing.health + 2",1},{"@value",0},{"@stats..health",1},
        {"@value + @stats.health",0},{"@.nested.value",0},
    }) {
        pool:=make([dynamic]u8,context.temp_allocator)
        text:=strings.concatenate({"{",c.expr,"}"},context.temp_allocator)
        node:=ui.tree_node_record(&pool,-1,{kind=.Text,text=text})
        data:=ui.Tree_Data{nodes=[]ui.Tree_Node{node},text=pool[:]}
        n:=bind_check(&types,context.allocator,{},&info,data,nil,true,problems[:])
        testing.expectf(t,n==c.failures,"%s: %d problems",c.expr,n)
    }
    for location in ([]core.Place{.World,.Editor}) {
        info.storages[0].place=location
        _,_,walked:=path_walk(&info,{},"@stats.health")
        testing.expect(t,!walked)
    }
    info.storages=[]core.Storage_Info{storage,storage}
    _,_,duplicate:=path_walk(&info,{},"@stats.health")
    testing.expect(t,!duplicate)
}

@(test)
widget_fields_and_named_provider_rows_share_the_same_project_check :: proc(t:^testing.T) {
    Stats :: struct {hp:f32}
    Hero :: struct {stats:Stats}
    Item :: struct {value:i32}
    Provider :: struct {provider:host.UI_Bind_Provider}
    info:=core.World_Info{
        tables={{name="Hero",type=Hero,info=type_info_of(Hero)}},
        records={{name="Item",type=Item,ref=core.Record(Item),info=type_info_of(Item)}},
        storages={{place=.Shared,info=type_info_of(Provider),default=proc(dst:rawptr) {
            (^Provider)(dst).provider={namespace="inventory",
                paths=proc(_:^core.World_Info) -> []host.UI_Bind_Path {
                    paths:=make([]host.UI_Bind_Path,1,context.temp_allocator)
                    paths[0]={"count",core.Record(Item)}
                    return paths
                },
                resolve=proc(_:^core.World_Info,path:string) -> (host.UI_Bind,bool) {
                    if !strings.has_prefix(path,"count.") {return {},false}
                    return {record=core.Record(Item),name=base.name_hash(path[6:]),
                        read=proc(_:core.World_Read,_:core.Entity,_:int,_:^core.Record_Set) -> (host.UI_Bind_Value,bool) {
                            return {},true
                        },
                    },true
                },
            }
        }}},
    }
    p:Project
    if !project_init(t,&p,"provider-rows") {return}
    defer project_destroy(&p)
    schema:serial.Schema
    serial.schema_init(&schema,context.temp_allocator)
    defer serial.schema_destroy(&schema)
    index,_:=serial.schema_add(&schema,Item)
    rows:=[1]Item{{1}}
    desc:=asset.Records_Desc{id={5,6},ids={7},names={{}},schema=&schema,value_type=index,
        images=mem.slice_to_bytes(rows[:])}
    base.text_set(desc.info.type[:],"Item")
    base.text_set(desc.names[0][:],"Green Tea-II")
    bytes,error:=asset.records_bytes(&p.types,desc,context.temp_allocator)
    if !testing.expect_value(t,error,asset.Error.None) {return}
    if !testing.expect_value(t,asset.registry_memory_set(&p.registry,"items.records",bytes),asset.Error.None) {return}
    if _,ok:=project_doc(t,&p,"ui/card.ui",ROW_ID,`{"params":{"source":"data"},"nodes":[
        {"kind":"Text","name":"label","text":"{@stats.hp} {@inventory.count.'Green Tea-II'}"}]}`);!ok {return}
    if _,ok:=project_doc(t,&p,"ui/plain.ui",THEME_FILE_ID,`{"nodes":[
        {"kind":"Text","name":"hp","text":"{@stats.hp}"}]}`);!ok {return}
    if _,ok:=project_doc(t,&p,"ui/screen.ui",SCREEN_FILE_ID,`{"use":["ui/card.ui","ui/plain.ui"],"nodes":[
        {"kind":"card","name":"stats","source":"Hero"},{"kind":"plain","name":"health","data":"Hero"},
        {"kind":"Text","name":"amount"}]}`);!ok {return}
    _,leaf,walked:=path_walk(&info,{},"@stats.hp",{kind=.Struct,info=type_info_of(Hero)})
    testing.expect(t,walked && leaf==type_info_of(f32))
    for c in ([]struct{prefix,path:string,more:bool}{
        {"","@inventory",true},{"@inventory","@inventory.count.'Green Tea-II'",false},
    }) {
        result,why:=ui_paths(p.assets,&info,SCREEN_FILE_ID,"amount","Text",c.prefix)
        found:=false
        for e in result.entries {found||=e.path==c.path && e.navigable==c.more && e.fits!=c.more}
        testing.expectf(t,found,"%s: %s",c.path,why)
    }
    types:Bind_Types
    defer bind_types_free(&types)
    problems:=make([dynamic]Bind_Problem,context.temp_allocator)
    bind_check_all(&problems,&types,context.allocator,p.assets,&info)
    if len(problems)>0 {testing.expect(t,false,bind_problem_text(p.assets,&problems[0]));return}
    if _,ok:=project_doc(t,&p,"ui/typo.ui",OUTER_ID,`{"nodes":[
        {"kind":"Text","name":"typo","text":"{@inventory.count.'Green Tea-III'}"}]}`);!ok {return}
    bind_check_all(&problems,&types,context.allocator,p.assets,&info)
    if testing.expect_value(t,len(problems),1) {
        testing.expect(t,strings.contains(bind_problem_text(p.assets,&problems[0]),"Green Tea-III"))
    }
    desc.id={6,7}
    bytes,error=asset.records_bytes(&p.types,desc,context.temp_allocator)
    if !testing.expect_value(t,error,asset.Error.None) {return}
    asset.registry_memory_set(&p.registry,"duplicates.records",bytes)
    clear(&problems)
    bind_check_file(&problems,&types,context.allocator,p.assets,&info,SCREEN_FILE_ID)
    testing.expect_value(t,len(problems),1)
}

@(test)
ui_checks_static_actions_after_widget_expansion :: proc(t:^testing.T) {
    p:Project
    if !project_init(t,&p,"actions") {return}
    defer project_destroy(&p)
    info:=core.World_Info{names={{type=inp.Action,name="use",value=2},
        {type=inp.Action,name="overflow",value=inp.ACTION_CAPACITY},
        {type=i32,name="unrelated",value=1}}}
    if _,ok:=project_doc(t,&p,"ui/key.ui",ROW_ID,`{"params":{"key_name":"action"},
        "nodes":[{"kind":"Prompt","action":"use"}]}`);!ok {return}
    types:Bind_Types
    defer bind_types_free(&types)
    problems:=make([dynamic]Bind_Problem,context.temp_allocator)
    for c in ([]struct{node,missing:string}{
        {`"kind":"Prompt","action":"use"`,""},
        {`"kind":"Prompt","action":"Use"`,"Use"},
        {`"kind":"Prompt","bind_action":"$key"`,""},
        {`"kind":"Button","action":"unrelated"`,"unrelated"},
        {`"kind":"key","key_name":"typo"`,"typo"},
        {`"kind":"Rich_Text","text":"<prompt=use> <prompt=overflow>"`,"overflow"},
    }) {
        raw:=fmt.tprintf(`{{"use":["ui/key.ui"],"state":{{"key":"use"}},"nodes":[
            {{"kind":"Box","children":[{{"name":"hint",%s}},{{"kind":"Action_Bar"}}]}}]}}`,c.node)
        if _,ok:=project_doc(t,&p,"ui/screen.ui",SCREEN_FILE_ID,raw);!ok {return}
        clear(&problems)
        bind_check_file(&problems,&types,context.allocator,p.assets,&info,SCREEN_FILE_ID)
        if !testing.expectf(t,len(problems)==int(c.missing!=""),"%s",c.node) {continue}
        if c.missing=="" {continue}
        what:=bind_problem_text(p.assets,&problems[0])
        testing.expect(t,strings.contains(what,"hint") && strings.contains(what,c.missing) &&
            strings.contains(what,"screen") && strings.contains(what,"@(actions)"),what)
    }
}
