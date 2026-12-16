package ui

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import "mirai:std/base"
import "mirai:std/serial"

@(test)
compiled_bindings_track_operands_and_reject_bad_programs :: proc(t:^testing.T) {
    State :: struct {hp,max:i32,items:[4]int,rows:[]i32,name:string,raw:[5]u8,label:[5]u8 `mirai:"text"`}
    state:=State{hp=3,max=4,rows=[]i32{1,2},name="Joe",label={65,66,0,0,0}}
    schema:serial.Schema
    serial.schema_init(&schema)
    defer serial.schema_destroy(&schema)
    schema.unsized=true
    index,ok:=serial.schema_add(&schema,State)
    if !testing.expect(t,ok) {return}
    h:Test_Host
    host:=test_host(&h,&schema,index,&state)
    for c in ([]struct{expr:string,want:f64}{
        {"1+2*3-4/2",5},{"-(1 + 2)*3",-9},{"Test.hp / Test.max",0.75},
        {"Test.hp / (Test.max-4)",0},{"!false && 3 >= 2 || false",1},
        {"2 < 1 || 1 > 0 && 3 <= 2",0},{"false ? 2 : true ? 4 : 5",4},
        {"Test.items.len + Test.rows.len + Test.name.len",9},{"Test.raw.len + Test.label.len",7},
        {"'abc'.len + (true ? 'x' : 'zz').len",4},
        {"Test.name == \"Joe\" && Test.hp != 0",1},
    }) {
        tree:Widget_Tree
        testing.expect(t,tree_init(&tree))
        defer tree_destroy(&tree)
        tree_node(&tree,-1,{kind=.Progress,bind_value=c.expr})
        inst:Tree_Instance
        if !testing.expectf(t,tree_instance_init(&inst,&tree,host),"%s: %s",c.expr,serial.text_field(inst.failure.reason[:])) {continue}
        defer tree_instance_destroy(&inst)
        tree_values_refresh(&inst,host,0)
        result:=expr_eval(&inst,raw_data(inst.values),inst.bounds[0].value,0)
        testing.expectf(t,result.number==c.want,"%s got %v",c.expr,result.number)
        same,_:=tree_values_refresh(&inst,host,0)
        testing.expect(t,!same)
    }
    for invalid in ([]string{"!","1+", "()", "1 ? 2", "1 ? : 2", "1 &&& 2", "Test..hp",
        "Test.hp.","Test.hp.len","Test.missing", "1 2", "1e", "1e999", "t(1)", "false ? 1 : \"x\"",
        "\"abc", "1 + \"x\"", "(2))", "!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!true"}) {
        tree:Widget_Tree
        testing.expect(t,tree_init(&tree))
        defer tree_destroy(&tree)
        tree_node(&tree,-1,{kind=.Text,bind_visible=invalid})
        inst:Tree_Instance
        accepted:=tree_instance_init(&inst,&tree,host)
        testing.expectf(t,!accepted && inst.failure.reason[0]!=0,"%s",invalid)
        if accepted {tree_instance_destroy(&inst)}
    }
}

@(test)
templates_watch_records_and_language_even_when_the_root_stamp_stays :: proc(t:^testing.T) {
    Ref :: struct {id:int}
    Key :: struct {key:[16]u8}
    Item :: struct {title:Key,count:i32,icon:base.Asset_Id}
    State :: struct {item:Ref,hp,max:i32,slots:[2]Ref}
    Fixture :: struct {using h:Test_Host,row:Item,revision,language:u64}
    s:=Fixture{revision=1,language=1}
    s.row.count=3
    s.row.icon={4,5}
    tree_text_set(s.row.title.key[:],"tea")
    state:=State{item={1},hp=2,max=4}
    schema:serial.Schema
    serial.schema_init(&schema)
    defer serial.schema_destroy(&schema)
    index,ok:=serial.schema_add(&schema,State)
    if !testing.expect(t,ok) {return}
    host:=test_host(&s.h,&schema,index,&state)
    host.user=&s
    host.edit=test_edit
    s.stamp=1
    host.text_type=Key
    host.record_type=proc(user:rawptr,ref:typeid) -> ^runtime.Type_Info {
        return type_info_of(Item) if ref==Ref else nil
    }
    host.record=proc(user:rawptr,ref:typeid,handle:rawptr) -> (rawptr,u64) {
        f:=(^Fixture)(user)
        return &f.row if (^Ref)(handle).id==1 else nil,f.revision
    }
    host.localize=proc(user:rawptr,key:string) -> (string,u64) {
        f:=(^Fixture)(user)
        return ("Tea" if f.language==1 else "Té") if key=="tea" else key,f.language
    }
    tree:Widget_Tree
    testing.expect(t,tree_init(&tree))
    defer tree_destroy(&tree)
    tree_node(&tree,-1,{kind=.Text,text="{t(Test.item.title)} {Test.item.count > 0 ? Test.hp/Test.max : 0:%0}"})
    tree_node(&tree,-1,{kind=.Image,bind_image="Test.item.icon"})
    tree_node(&tree,-1,{kind=.Text,text="{Test.hp+Test.max:0}"})
    tree_node(&tree,-1,{kind=.Text,text="Held: {t(Test.item.title)}"})
    slots:=tree_node(&tree,-1,{kind=.List,bind_items="Test.slots"})
    slot:=tree_node(&tree,slots,{kind=.Box,name="slot",flags={.Draggable}})
    hand:=tree_node(&tree,-1,{kind=.Box,bind_value="Test.item",flags={.Drop},drop_mode=.Swap})
    inst:Tree_Instance
    if !testing.expectf(t,tree_instance_init(&inst,&tree,host),"%s",serial.text_field(inst.failure.reason[:])) {return}
    defer tree_instance_destroy(&inst)
    ctx:Context
    if !testing.expect(t,test_context_init(&ctx,TEST_SMALL)) {return}
    defer context_destroy(&ctx)
    Run :: struct {tree:^Widget_Tree,inst:^Tree_Instance,host:^Bind_Host}
    run:=Run{&tree,&inst,host}
    build :: proc(ctx:^Context,user:rawptr) {
        r:=(^Run)(user)
        tree_values_refresh(r.inst,r.host,0)
        tree_build(ctx,r.tree,r.inst,{})
    }
    input:=test_input()
    for c in ([]struct{stamp,revision,language:u64,count,hp,max:i32,want,sum:string}{
        {1,1,1,3,2,4,"Tea 50%","6"},{1,1,2,3,2,4,"Té 50%","6"},
        {1,2,2,0,2,4,"Té 0%","6"},{2,3,2,1,3,4,"Té 75%","7"},
        {3,3,2,1,3,0,"Té 0%","3"},
    }) {
        s.stamp,s.revision,s.language,s.row.count,state.hp,state.max=c.stamp,c.revision,c.language,c.count,c.hp,c.max
        test_frame(&ctx,&input,build,&run)
        for want,i in ([2]string{c.want,c.sum}) {
            result,_:=tree_node_state(&tree,&inst,2*i)
            testing.expect_value(t,result.text,want)
            detail:=tree_inspect(&tree,&inst,2*i,ctx.size,"",ctx.game.language)
            if testing.expect_value(t,len(detail.bindings),1) {
                testing.expect_value(t,detail.bindings[0].value,want)
            }
        }
        testing.expect_value(t,bound_asset(raw_data(inst.values),inst.bounds[1].image),s.row.icon)
    }
    list:=tree_inspect(&tree,&inst,int(slots),ctx.size,"",ctx.game.language)
    if testing.expect_value(t,len(list.bindings),1) {
        testing.expect_value(t,list.bindings[0],Tree_Binding_Value{"bind_items","Test.slots","2"})
    }
    tracking:mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracking,context.allocator)
    defer mem.tracking_allocator_destroy(&tracking)
    {
        context.allocator=mem.tracking_allocator(&tracking)
        context.temp_allocator=context.allocator
        for _ in 0..<32 {test_frame(&ctx,&input,build,&run)}
    }
    testing.expect_value(t,tracking.total_allocation_count,i64(0))
    for want in ([2]string{"Held: ","Held: Té"}) {
        ok:=tree_commit_drop(&inst,&inst,{kind=.Dropped,node=hand,from_node=slot,from_item=0,
            from=base.name_hash("slot"),drop_mode=.Swap},host)
        testing.expect(t,ok)
        s.stamp+=1
        test_frame(&ctx,&input,build,&run)
        label,_:=tree_node_state(&tree,&inst,3)
        testing.expect_value(t,label.text,want)
        testing.expect_value(t,bound_asset(raw_data(inst.values),inst.bounds[1].image),s.row.icon if state.item.id==1 else base.Asset_Id{})
    }
}

@(test)
state_is_local_to_each_widget_and_back_restores_the_page :: proc(t:^testing.T) {
    reading:=Reading{raw=`{"version":1,"id":"00000000000000010000000000000001",
        "state":{"page":"Home","open":false,"tab":1},
        "nodes":[{"kind":"Switcher","bind_value":"$page","width":200,"height":100,"children":[
            {"kind":"Box","name":"Home","children":[
                {"kind":"Button","name":"go","width":80,"height":26,"set":{"$page":"Audio","$tab":"$tab + 1"}}]},
            {"kind":"Box","name":"Audio","children":[
                {"kind":"Checkbox","name":"check","bind_value":"$open"},
                {"kind":"Button","name":"back","width":80,"height":26,"back":true},
                {"kind":"Text","name":"value","text":"{$page} {$tab:0}","bind_visible":"$open && $tab == 2"}]}]}]}`}
    widget,_,ok:=tree_source_read(&reading)
    if !testing.expect(t,ok,reading.problem) {return}
    names:=make([dynamic]u8,context.temp_allocator)
    component:=tree_component_record("menu",0,0)
    component.widget={1,1}
    nodes:=[2]Tree_Node{
        tree_node_record(&names,-1,{kind=.Component,name="first",component=1}),
        tree_node_record(&names,-1,{kind=.Component,name="second",component=1}),
    }
    linked,valid:=tree_link({text=names[:],nodes=nodes[:],components=[]Tree_Component{component}},[]Tree_Data{widget})
    if !testing.expect(t,valid) {return}
    s:Test_Kinds
    if !testing.expect(t,tree_load(&s.tree,linked,{})) {return}
    defer tree_destroy(&s.tree)
    if !testing.expectf(t,tree_instance_init(&s.instance,&s.tree,nil),"%s",serial.text_field(s.instance.failure.reason[:])) {return}
    defer tree_instance_destroy(&s.instance)
    ctx:Context
    if !testing.expect(t,test_context_init(&ctx,TEST_FONT)) {return}
    defer context_destroy(&ctx)
    ctx.navigation=true
    input:=test_input()
    test_frame(&ctx,&input,test_kinds_build,&s)
    for c in ([]struct{target,page:string}{{"first/go","Audio"},{"first/check","Audio"},{"first/back","Home"}}) {
        ctx.focus,ctx.focus_ring=tree_element_id(&ctx,c.target),true
        input.pad={.Accept}
        test_frame(&ctx,&input,test_kinds_build,&s)
        input.pad={}
        test_frame(&ctx,&input,test_kinds_build,&s)
        testing.expect_value(t,s.missing_page,0)
        for want,i in ([2]string{c.page,"Home"}) {
            field:=s.instance.bounds[i*len(widget.nodes)].value
            testing.expect_value(t,bound_bytes(nil,field),want)
            detail:=tree_inspect(&s.tree,&s.instance,i*len(widget.nodes),ctx.size,"","")
            if testing.expect_value(t,len(detail.bindings),1) {
                testing.expect_value(t,detail.bindings[0],Tree_Binding_Value{"bind_value","$page",want})
            }
            page:=""
            for local in detail.state {if local.name=="$page" {page=local.value}}
            testing.expect_value(t,page,want)
        }
        if c.target=="first/check" {
            shown,_:=tree_node_state(&s.tree,&s.instance,6)
            testing.expect_value(t,shown.text,"Audio 2")
        }
    }
}

@(test)
set_commits_each_storage_destination_and_rejects_invalid_writes :: proc(t:^testing.T) {
    Page :: enum u8 {Pause,Playing=7}
    Shell :: struct {page:Page,on:bool,tab:i8,pos:[2]f32,color:[3]f32,locked:i8 `mirai:"readonly"`}
    shell:Shell
    schema:serial.Schema
    serial.schema_init(&schema)
    defer serial.schema_destroy(&schema)
    index,ok:=serial.schema_add(&schema,Shell)
    if !testing.expect(t,ok) {return}
    h:Test_Host
    host:=test_host(&h,&schema,index,&shell)
    host.source=proc(user:rawptr,name:u64) -> (serial.Type_Index,bool,bool) {
        return (^Test_Host)(user).type,true,name==base.name_hash("Test")
    }
    host.edit=test_edit
    prefix :: `{"version":1,"id":"00000000000000010000000000000001","nodes":[{"kind":"Button","set":`
    suffix :: `}]}`
    for c in ([]struct{raw:string,valid:bool}{
        {`{"Test.page":"Playing","Test.on":"!Test.on","Test.tab":"Test.tab - 2","Test.pos":[-5,23],"Test.color":[1,0.8,0.5]}`,true},
        {`{"Test.color":[1,0,0,1]}`,false},{`{"Test.color":[0,"x",0]}`,false},
        {`{"Test.tab":"!Test.on"}`,false},{`{"Test.on":"Test.tab + 1"}`,false},
        {`{"Test.locked":2}`,false},{`{"Test.page":"Missing"}`,false},{`{"Test.tab":999}`,false},{`{"Test.on":1}`,false},
        {`{"$missing":true}`,false},{`{"Test.on":{}}`,false},{`{}`,false},
    }) {
        raw:=strings.concatenate({prefix,c.raw,suffix},context.temp_allocator)
        reading:=Reading{raw=raw}
        data,_,read:=tree_source_read(&reading)
        tree:Widget_Tree
        inst:Tree_Instance
        loaded:=read && tree_load(&tree,data,{})
        defer if loaded {tree_destroy(&tree)}
        accepted:=loaded && tree_instance_init(&inst,&tree,host)
        testing.expectf(t,accepted==c.valid,"%s: %s %s read=%v loaded=%v",c.raw,reading.problem,serial.text_field(inst.failure.reason[:]),read,loaded)
        if !accepted {continue}
        defer tree_instance_destroy(&inst)
        tree_values_refresh(&inst,host,0)
        events:[5]Tree_Event
        b:=Tree_Build{tree=&tree,instance=&inst,desc={events=events[:]}}
        actions_apply(&b,0,0,-1,0,raw_data(inst.values))
        testing.expect_value(t,b.count,5)
        for &e in events[:b.count] {testing.expect(t,tree_commit_event(&inst,&e,host))}
        testing.expect(t,shell==Shell{.Playing,true,-2,{-5,23},{1,0.8,0.5},0})
    }
}

// A use names its value keys with one flag: those it leaves unset keep what the root of its
// widget has, whichever of them it sets.
@(test)
a_use_that_sets_one_value_keeps_the_others_of_its_widget :: proc(t:^testing.T) {
    reading:=Reading{raw=`{"version":1,"id":"00000000000000010000000000000001",
        "nodes":[{"kind":"Progress","name":"meter","range":[0,22,0],"segments":4}]}`}
    widget,_,ok:=tree_source_read(&reading)
    if !testing.expect(t,ok,reading.problem) {return}
    for c in ([]struct{segments:u8,range:[3]f32,fields:Node_Fields,want_segments:u8,want_range:[3]f32}{
        {0,{},{},4,{0,22,0}},
        {22,{},{.Values},22,{0,22,0}},
        {0,{0,100,0},{.Values},4,{0,100,0}},
        {1,{5,9,0},{.Values},1,{5,9,0}},
        {0,{},{.Values},4,{0,22,0}},
    }) {
        texts:=make([dynamic]u8,context.temp_allocator)
        nodes:=[1]Tree_Node{tree_node_record(&texts,-1,{kind=.Component,name="hull",component=1,
            segments=c.segments,range=c.range,component_fields=c.fields})}
        component:=tree_component_record("meter",0,0)
        component.widget={1,1}
        linked,valid:=tree_link({text=texts[:],nodes=nodes[:],components=[]Tree_Component{component}},[]Tree_Data{widget})
        if !testing.expectf(t,valid,"%v does not link",c) {continue}
        tree:Widget_Tree
        if !testing.expectf(t,tree_load(&tree,linked,{}),"%v does not load",c) {continue}
        testing.expectf(t,tree.nodes[0].kind==.Progress && tree.nodes[0].segments==c.want_segments && tree.nodes[0].range==c.want_range,
            "%v gives %d segments over %v",c,tree.nodes[0].segments,tree.nodes[0].range)
        tree_destroy(&tree)
    }
    // Every key of the group alone, over a node that has them all.
    texts:=make([dynamic]u8,context.temp_allocator)
    full:=tree_node_record(&texts,-1,{kind=.Box,index=3,count=4,segments=5,value="on",back=true,limit=6,delay=0.5,range={1,2,0},particle={7,8},draw="map"})
    full.set_first,full.set_count=2,3
    for key in 0..<11 {
        v:Tree_Node
        want:=full
        switch key {
        case 0: v.index=9;want.index=9
        case 1: v.count=9;want.count=9
        case 2: v.segments=9;want.segments=9
        case 3: v.value={1,1};want.value={1,1}
        case 4: v.limit=9;want.limit=9
        case 5: v.delay=9;want.delay=9
        case 6: v.range={0,9,0};want.range={0,9,0}
        case 7: v.particle={9,9};want.particle={9,9}
        case 8: v.draw={2,1};want.draw={2,1}
        case 9:
            v.set_first,v.set_count,v.locals[LOCAL_VALUES]=5,1,{first=1,count=2,owner=3}
            want.set_first,want.set_count,want.locals[LOCAL_VALUES]=5,1,{first=1,count=2,owner=3}
        case 10: // nothing set
        }
        node:=full
        tree_node_patch(&node,{.Values},&v)
        testing.expectf(t,node==want,"key %d: the patch changed more than it set",key)
    }
}

@(test)
caller_set_and_widget_binding_keep_their_declaring_scopes :: proc(t:^testing.T) {
    reading:=Reading{raw=`{"version":1,"id":"00000000000000010000000000000001","state":{"enabled":true},
        "nodes":[{"kind":"Button","bind_visible":"$enabled"}]}`}
    widget,_,ok:=tree_source_read(&reading)
    if !testing.expect(t,ok,reading.problem) {return}
    outer:=Reading{raw=`{"version":1,"id":"00000000000000010000000000000002","state":{"enabled":false},
        "nodes":[{"kind":"Button","name":"button","set":{"$enabled":true},"bind_disabled":"$enabled"},
            {"kind":"Text","bind_visible":"$enabled"}]}`}
    data,_,read:=tree_source_read(&outer)
    if !testing.expect(t,read,outer.problem) {return}
    component:=tree_component_record("control",0,0)
    component.widget={1,1}
    data.components=[]Tree_Component{component}
    data.nodes[0].kind,data.nodes[0].component,data.nodes[0].component_fields=.Component,1,{.Values,.Bindings}
    linked,valid:=tree_link(data,[]Tree_Data{widget})
    if !testing.expect(t,valid) {return}
    tree:Widget_Tree
    if !testing.expect(t,tree_load(&tree,linked,{})) {return}
    defer tree_destroy(&tree)
    inst:Tree_Instance
    if !testing.expect(t,tree_instance_init(&inst,&tree,nil)) {return}
    defer tree_instance_destroy(&inst)
    testing.expect_value(t,expr_eval(&inst,nil,inst.bounds[0].visible,0).number,f64(1))
    testing.expect_value(t,expr_eval(&inst,nil,inst.bounds[0].disabled,0).number,f64(0))
    testing.expect_value(t,expr_eval(&inst,nil,inst.bounds[1].visible,0).number,f64(0))
    build:=Tree_Build{tree=&tree,instance=&inst}
    actions_apply(&build,0,0,-1,0,nil)
    testing.expect_value(t,expr_eval(&inst,nil,inst.bounds[0].disabled,0).number,f64(1))
    testing.expect_value(t,expr_eval(&inst,nil,inst.bounds[1].visible,0).number,f64(1))
}

@(test)
component_copies_in_a_list_have_separate_state_slots :: proc(t:^testing.T) {
    reading:=Reading{raw=`{"version":1,"id":"00000000000000010000000000000001","state":{"color":"plain"},
        "nodes":[{"kind":"Button","name":"pick","bind_variant":"$color","set":{"$color":"gold"}}]}`}
    widget,_,ok:=tree_source_read(&reading)
    if !testing.expect(t,ok,reading.problem) {return}
    names:=make([dynamic]u8,context.temp_allocator)
    component:=tree_component_record("card",0,0)
    component.widget={1,1}
    nodes:=[2]Tree_Node{
        tree_node_record(&names,-1,{kind=.List,name="cards",count=3}),
        tree_node_record(&names,0,{kind=.Component,name="card",component=1}),
    }
    linked,valid:=tree_link({text=names[:],nodes=nodes[:],components=[]Tree_Component{component}},[]Tree_Data{widget})
    if !testing.expect(t,valid) {return}
    tree:Widget_Tree
    if !testing.expect(t,tree_load(&tree,linked,{})) {return}
    defer tree_destroy(&tree)
    inst:Tree_Instance
    if !testing.expect(t,tree_instance_init(&inst,&tree,nil)) {return}
    defer tree_instance_destroy(&inst)
    b:=Tree_Build{tree=&tree,instance=&inst}
    actions_apply(&b,1,1,1,0,nil)
    for want,i in ([3]string{"plain","gold","plain"}) {
        testing.expect_value(t,tree_node_variant(&b,&tree.nodes[1],1,nil,i),style_variant(want))
    }
    tree_element_reset(&b,0,1,true)
    testing.expect_value(t,tree_node_variant(&b,&tree.nodes[1],1,nil,1),style_variant("plain"))
}

@(test)
renaming_a_path_only_changes_expression_operands :: proc(t:^testing.T) {
    for c in ([]struct{input,want:string,template:bool}{
        {"Old.x + Old.y * Other.Old + Oldest","New.x + New.y * Other.Old + Oldest",false},
        {"Old {Old.x:0} {t('Old')} {{Old}}","Old {New.x:0} {t('Old')} {{Old}}",true},
    }) {
        result,ok:=tree_expression_replace(c.input,"Old","New",c.template)
        testing.expectf(t,ok && result==c.want,"%s",result)
    }
    result,ok:=tree_expression_replace("{@hp + @stats.hp + @ability.health}","@","Hero",true,roots={"ability"})
    testing.expect(t,ok && result=="{Hero.hp + Hero.stats.hp + @ability.health}")
}

@(test)
predicates_reuse_each_copy_until_an_operand_or_local_changes :: proc(t:^testing.T) {
    Model :: struct {hp:i32,pad:i32,other:i32}
    values:=Model{hp=1}
    schema:serial.Schema
    serial.schema_init(&schema)
    defer serial.schema_destroy(&schema)
    index,ok:=serial.schema_add(&schema,Model)
    if !testing.expect(t,ok) {return}
    h:Test_Host
    host:=test_host(&h,&schema,index,&values)
    reads:=0
    host.localize_user=&reads
    host.localize=proc(user:rawptr,key:string) -> (string,u64) {
        if key!="" {(^int)(user)^+=1}
        return key,1
    }
    r:=Reading{raw=`{"version":1,"id":"00000000000000010000000000000001",
      "state":{"open":false},"nodes":[
        {"kind":"Button","name":"toggle","width":60,"height":24,"set":{"$open":"!$open"}},
        {"kind":"Box","bind_visible":"Test.hp > 0 && t('a') == 'a'",
         "bind_disabled":"Test.other > 0 && t('b') == 'b'",
         "bind_selected":"$open && t('c') == 'c'"}]}`}
    data,_,read:=tree_source_read(&r)
    if !testing.expect(t,read,r.problem) {return}
    tree:Widget_Tree
    if !testing.expect(t,tree_load(&tree,data,{})) {return}
    defer tree_destroy(&tree)
    inst:Tree_Instance
    if !testing.expect(t,tree_instance_init(&inst,&tree,host)) {return}
    defer tree_instance_destroy(&inst)
    ctx:Context
    if !testing.expect(t,test_context_init(&ctx,TEST_SMALL)) {return}
    defer context_destroy(&ctx)
    input:=test_input()
    for expected,pass in ([5]int{3,3,4,5,6}) {
        switch pass {
        case 2:
            test_point(&input,test_rect(t,&ctx,tree_element_id(&ctx,"toggle")))
            test_press(&input);test_release(&input)
        case 3: values.other=1
        case 4: values.hp=0
        }
        tree_values_refresh(&inst,host,0)
        frame_begin(&ctx,input)
        tree_build(&ctx,&tree,&inst,{})
        frame_end(&ctx)
        input=test_input()
        testing.expect_value(t,reads,expected)
        testing.expect_value(t,inst.slot[1].shown,pass!=4)
        if pass<4 {
            testing.expect_value(t,.Selected in inst.slot[1].plain.states,pass>=2)
            testing.expect_value(t,.Disabled in inst.slot[1].plain.states,pass>=3)
        }
    }
}

@(test)
variant_and_prompt_bindings_are_typed_and_follow_changes :: proc(t:^testing.T) {
    for c in ([]struct{variant,action:string}{
        {"Test.level",""},{"Test.missing ? 'yes' : 'no'",""},
        {"true ? 'yes' : typo",""},{"true ? 'yes' : 3",""},
        {"Test.level < 1 ? 'x' :",""},{"Test.level < 'bad' ? 'x' : 'y'",""},
        {"!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!true ? 'x' : 'y'",""},
        {"","Test.level"},{"","Test.missing"},{"","Test.mood + 1"},
    }) {
        s:Test_Game
        test_game_init(t,&s)
        defer test_game_destroy(&s)
        tree_node(&s.tree,-1,{kind=.Prompt,bind_variant=c.variant,bind_action=c.action,
            action="use" if c.action=="" else ""})
        testing.expectf(t,!test_game_instance(&s),"%v",c)
    }
    s:Test_Game
    test_game_init(t,&s)
    defer test_game_destroy(&s)
    tree_node(&s.tree,-1,{kind=.Prompt,bind_action="Test.mood",hold=1,
        bind_variant="Test.level / Test.team < 0.2 ? 'danger' : Test.level == 2 ? 'low' : 'normal'",
        layout={width=fixed(40),height=fixed(20)}})
    if !testing.expect(t,test_game_instance(&s)) {return}
    ctx:Context
    test_game_context(t,&ctx,&s)
    defer context_destroy(&ctx)
    ctx.game.prompts=proc(user:rawptr,action:u64,family:Prompt_Family,out:[]Prompt) -> int {
        if action==base.name_hash("use") {out[0]={input=.Mouse_Left};return 1}
        if action==base.name_hash("jump") {out[0]={input=.South,family=family};return 1}
        return 0
    }
    ctx.game.action=proc(user:rawptr,action:u64) -> (bool,bool,f32) {
        if action==base.name_hash("use") {return true,false,0.5}
        return false,false,0
    }
    input:=test_input()
    for c in ([]struct{level,team:i32,name,variant:string,glyph:Prompt_Input,bar:bool}{
        {1,0,"use","danger",.Mouse_Left,false},{1,10,"use","danger",.Mouse_Left,true},
        {2,10,"jump","low",.South,false},{9,10,"","normal",.Key,false},
    }) {
        s.values.level,s.values.team=c.level,c.team
        tree_text_set(s.values.mood[:],c.name)
        s.host.stamp+=1
        test_frame(&ctx,&input,test_game_build,&s)
        testing.expect_value(t,tree_visible(&s.tree,&s.instance),c.name!="")
        testing.expect_value(t,s.result.present,c.name!="")
        testing.expect_value(t,tree_inspect(&s.tree,&s.instance,0,ctx.size,"","").variant,c.variant)
        glyph,bar:=false,false
        for p in ctx.paints[:ctx.paint_count] {
            if p.kind==.Prompt {glyph=true;testing.expect_value(t,p.prompt.input,c.glyph)}
            if p.kind==.Rect {bar=true}
        }
        testing.expect_value(t,glyph,c.name!="")
        testing.expect_value(t,bar,c.bar)
    }
}

@(test)
reactive_clips_follow_value_direction_and_threshold_edges_without_allocating :: proc(t:^testing.T) {
    s:Test_Game
    test_game_init(t,&s)
    defer test_game_destroy(&s)
    lib:=&s.tree.anims
    tween:=anim_tween(lib,.Value,{},{1,0,0,0},1,.Linear)
    flash:=anim_tween(lib,.Opacity,{},{1,0,0,0},1,.Linear)
    change,_:=tree_anim_set(&s.tree,{on_change=tween,on_increase=flash})
    threshold,_:=tree_anim_set(&s.tree,{on_decrease=flash})
    tree_node(&s.tree,-1,{kind=.Progress,bind_value="Test.level",anims=change,range={0,100,0}})
    tree_node(&s.tree,-1,{kind=.Box,bind_watch="Test.level >= 50",anims=threshold})
    if !testing.expect(t,test_game_instance(&s)) {return}
    ctx:Context
    test_game_context(t,&ctx,&s)
    defer context_destroy(&ctx)
    input:=test_input()
    input.dt=0.25
    tracking:mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracking,context.allocator)
    defer mem.tracking_allocator_destroy(&tracking)
    for c in ([]struct{level:i32,clip:Anim,value,elapsed:f32}{
        {100,0,0,0},{60,tween,90,0},{20,tween,72.5,0.25},{20,tween,55,0.5},
        {30,flash,0,0.75},{30,flash,0,0},{30,flash,0,0},{30,0,0,0},
    }) {
        s.values.level=c.level
        s.host.stamp+=1
        {
            context.allocator=mem.tracking_allocator(&tracking)
            context.temp_allocator=context.allocator
            test_frame(&ctx,&input,test_game_build,&s)
        }
        testing.expect_value(t,s.instance.states[0].anim,c.clip)
        testing.expect_value(t,s.instance.states[0].value.value,c.value)
        testing.expect_value(t,s.instance.states[1].time,c.elapsed)
        testing.expect_value(t,s.result.animating,c.clip!=0)
    }
    testing.expect_value(t,tracking.total_allocation_count,i64(0))
}


@(test)
change_events_require_a_scalar_and_reject_unbounded_programs :: proc(t:^testing.T) {
    long:=strings.builder_make(context.temp_allocator)
    for _ in 0..<130 {strings.write_string(&long,"1+")}
    strings.write_string(&long,"1")
    for watch in ([]string{"","Test.mood","Test.missing","Test.level /",strings.to_string(long)}) {
        s:Test_Game
        test_game_init(t,&s)
        defer test_game_destroy(&s)
        clip:=anim_tween(&s.tree.anims,.Opacity,{},{1,0,0,0},1)
        set,_:=tree_anim_set(&s.tree,{on_change=clip})
        tree_node(&s.tree,-1,{kind=.Box,anims=set,bind_watch=watch})
        testing.expectf(t,!test_game_instance(&s) && s.instance.failure.binding==.Watch,"%s",watch)
    }
}

@(test)
fill_programs_follow_each_copy_and_release_animation_overrides :: proc(t:^testing.T) {
    s:Test_Game
    test_game_init(t,&s)
    defer test_game_destroy(&s)
    tree_style(&s.tree,{})
    look:=Node_Style{fill=WHITE,program_values={0.75,0.2,3,0.8}}
    tree_text_set(look.program[:],"Ui_Hologram")
    style,_:=tree_style(&s.tree,look)
    sheet,_:=tree_image(&s.tree,{quad={.Image,4,{0,0,1,1}}})
    tween:=anim_tween(&s.tree.anims,.Value,{},{1,0,0,0},1,.Linear)
    change,_:=tree_anim_set(&s.tree,{on_change=tween})
    root:=tree_node(&s.tree,-1,{kind=.Box,layout={direction=.Column}})
    size:=Layout{width=fixed(40),height=fixed(20)}
    tree_node(&s.tree,root,{kind=.Box,style=style,layout=size,bind_value="Test.ratio"})
    tree_node(&s.tree,root,{kind=.Image,style=style,layout=size,image=sheet,
                            bind_value="Test.volume / 2",anims=change})
    tree_node(&s.tree,root,{kind=.Box,style=style,layout=size})
    tree_programs_set(&s.tree,{0,9})
    if !testing.expect(t,test_game_instance(&s)) {return}
    ctx:Context
    test_game_context(t,&ctx,&s)
    defer context_destroy(&ctx)
    input:=test_input()
    input.dt=0.25

    tracking:mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracking,context.allocator)
    defer mem.tracking_allocator_destroy(&tracking)
    for c in ([]struct{sample,box,image:f32}{
        {0.5,0.5,0},{-1,0,0.25},{2,1,0.5},{0h7fc00000,0,0.75},{0.2,0.2,1},
    }) {
        s.values.ratio=c.sample
        s.values.volume=2 if c.image>0 else 0
        s.host.stamp+=1
        frame:Frame
        {
            context.allocator=mem.tracking_allocator(&tracking)
            context.temp_allocator=context.allocator
            frame=test_frame(&ctx,&input,test_game_build,&s)
        }
        if !testing.expect_value(t,len(frame.shapes),3) {continue}
        for want,i in ([3]f32{c.box,c.image,0.75}) {
            testing.expect_value(t,frame.shapes[i].params,[4]f32{want,0.2,3,0.8})
        }
    }
    testing.expect_value(t,tracking.total_allocation_count,i64(0))
}

@(test)
prompt_requires_an_explicit_action :: proc(t:^testing.T) {
    for c in ([]struct{fields:string,valid:bool}{
        {"",false},{`,"action":""`,false},{`,"bind_action":""`,false},
        {`,"action":"dash"`,true},{`,"bind_action":"Test.mood"`,true},
    }) {
        reading:=Reading{raw=strings.join({`{"version":1,"id":"00000000000000010000000000000001",
            "nodes":[{"kind":"Prompt"`,c.fields,`}]}`},"",context.temp_allocator)}
        _,_,ok:=tree_source_read(&reading)
        testing.expectf(t,ok==c.valid,"%s: %s",c.fields,reading.problem)
    }
}
