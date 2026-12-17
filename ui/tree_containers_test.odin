package ui

import "core:testing"
import "mirai:std/base"
import "mirai:std/serial"

Test_Enemy :: struct {
    name:[16]u8 `mirai:"text"`,
    health:i32,
}
Test_Camp :: struct {
    tab:i32,
    open:bool,
    title:[16]u8 `mirai:"text"`,
    slots:[4]Test_Enemy,
}

// A world of one component Test_Camp (its source has a stamp) and a table
// Enemy of up to 128 rows.
Test_Containers :: struct {
    host:Bind_Host,
    schema:serial.Schema,
    camp_type,enemy_type:serial.Type_Index,
    camp:Test_Camp,
    camp_stamp:u64,
    enemies:[128]Test_Enemy,
    owners:[3]base.Entity,
    rows:int,
    rows_stamp:u64,
    tree:Widget_Tree,
    instance:Tree_Instance,
    events:[16]Tree_Event,
    log:[64]Tree_Event, // what every frame since the last test_containers_clear said
    logged:int,
    track:bool, // every container keeps its rectangle
    focus:int,  // the code gives the focus to the row of this element plus one before the build
}
test_containers_init :: proc(t:^testing.T,s:^Test_Containers) {
    serial.schema_init(&s.schema)
    s.camp_type,_=serial.schema_add(&s.schema,Test_Camp)
    s.enemy_type,_=serial.schema_add(&s.schema,Test_Enemy)
    testing.expect(t,tree_init(&s.tree,{max_nodes=64}))
    s.host={user=s,schema=&s.schema,
        source=proc(user:rawptr,name:u64) -> (type:serial.Type_Index,storage,ok:bool) {
            s:=(^Test_Containers)(user)
            switch name {
            case base.name_hash("Camp"):  return s.camp_type,false,true
            case base.name_hash("Enemy"): return s.enemy_type,false,true
            }
            return
        },
        fetch=proc(user:rawptr,name:u64,entity:base.Entity) -> (data:rawptr,stamp:u64) {
            s:=(^Test_Containers)(user)
            if name==base.name_hash("Camp") {return &s.camp,s.camp_stamp}
            return nil,0
        },
        row_entities=proc(user:rawptr,name:u64) -> []base.Entity {
            return (^Test_Containers)(user).owners[:]
        },
        rows=proc(user:rawptr,name:u64) -> (data:rawptr,count,stride:int,stamp:u64) {
            s:=(^Test_Containers)(user)
            if name!=base.name_hash("Enemy") || s.rows==0 {return}
            return &s.enemies[0],s.rows,size_of(Test_Enemy),s.rows_stamp
        },
    }
}
test_containers_destroy :: proc(s:^Test_Containers) {
    tree_instance_destroy(&s.instance);tree_destroy(&s.tree);serial.schema_destroy(&s.schema)
}
test_containers_build :: proc(ctx:^Context,user:rawptr) {
    s:=cast(^Test_Containers)user
    tree_values_refresh(&s.instance,&s.host,0)
    if s.focus>0 {focus_set(ctx,test_item_id(ctx,s.focus-1,"row"))}
    result:=tree_build(ctx,&s.tree,&s.instance,{events=s.events[:],track=s.track})
    for e in s.events[:result.count] {
        if s.logged<len(s.log) {s.log[s.logged]=e;s.logged+=1}
    }
}
test_containers_said :: proc(s:^Test_Containers,kind:Tree_Event_Kind,name:string) -> (found:Tree_Event,count:int) {
    for e in s.log[:s.logged] {
        if e.kind==kind && e.name==base.name_hash(name) {found=e;count+=1}
    }
    return
}
// The id of the node called name in element item of the List around it.
test_item_id :: proc(ctx:^Context,item:int,name:string) -> Id {
    id_push(ctx,id(ctx,"item",item+1))
    defer id_pop(ctx)
    return tree_element_id(ctx,name)
}

@(test)
a_list_that_clips_builds_only_what_is_in_sight_and_navigation_moves_it :: proc(t:^testing.T) {
    ctx:Context
    desc:=TEST_SMALL
    desc.navigation=true
    testing.expect(t,test_context_init(&ctx,desc))
    defer context_destroy(&ctx)
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    list:=tree_node(&s.tree,-1,{kind=.List,name="rows",clip=true,count=1000,layout={width=fixed(120),height=fixed(100),direction=.Column}})
    tree_node(&s.tree,list,{kind=.Button,name="row",text="Row",layout={width=GROW,height=fixed(20)}})
    testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host))
    input:=test_input()
    test_frame(&ctx,&input,test_containers_build,&s)
    slot:=int(s.instance.slots[list])
    testing.expect_value(t,s.instance.slot[slot].built,i32(TREE_LIST_PROBE))
    test_frame(&ctx,&input,test_containers_build,&s)
    // Five rows in sight and one more under them.
    testing.expect(t,s.instance.slot[slot].first==0 && s.instance.slot[slot].built==6)
    _,built:=widget_rect(&ctx,test_item_id(&ctx,6,"row"))
    testing.expect(t,!built)
    content:=test_rect(t,&ctx,scroll_content_id(&ctx,id(&ctx,"scroll",int(list)+1)))
    testing.expect(t,test_near(content.h,1000*20),"The room of every element is kept")
    s.instance.scrolls[slot].y=5000
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,s.instance.slot[slot].first==249 && s.instance.slot[slot].built==7)
    row:=test_rect(t,&ctx,test_item_id(&ctx,250,"row"))
    view:=test_rect(t,&ctx,id(&ctx,"scroll",int(list)+1))
    testing.expect(t,test_near(row.y,view.y),"An element is where it would be with all of them built")
    // Down from the last row in sight reaches the one under it, which comes into sight.
    focus_set(&ctx,test_item_id(&ctx,254,"row"))
    test_key(&input,.Down)
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect_value(t,ctx.focus,test_item_id(&ctx,255,"row"))
    test_frame(&ctx,&input,test_containers_build,&s)
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,test_near(s.instance.scrolls[slot].y,5020))
    _,built=widget_rect(&ctx,test_item_id(&ctx,256,"row"))
    testing.expect(t,built,"The row under it is built for the next move")
    // An element out of sight the code gives the focus to comes into sight.
    s.focus=11
    test_frame(&ctx,&input,test_containers_build,&s)
    s.focus=0
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,test_near(s.instance.scrolls[slot].y,10*20))
    _,built=widget_rect(&ctx,test_item_id(&ctx,10,"row"))
    testing.expect(t,built && ctx.focus==test_item_id(&ctx,10,"row"))
}

@(test)
a_node_inside_an_element_out_of_sight_the_code_gives_the_focus_to_comes_into_sight :: proc(t:^testing.T) {
    ctx:Context
    desc:=TEST_SMALL
    desc.navigation=true
    testing.expect(t,test_context_init(&ctx,desc))
    defer context_destroy(&ctx)
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    list:=tree_node(&s.tree,-1,{kind=.List,name="rows",clip=true,count=1000,layout={width=fixed(120),height=fixed(100),direction=.Column}})
    card:=tree_node(&s.tree,list,{kind=.Box,name="card",layout={width=GROW,height=fixed(20),direction=.Row}})
    tree_node(&s.tree,card,{kind=.Text,text="Row",layout={width=fixed(60),height=fixed(20)}})
    tree_node(&s.tree,card,{kind=.Button,name="row",text="Buy",layout={width=fixed(60),height=fixed(20)}})
    testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host))
    input:=test_input()
    test_frame(&ctx,&input,test_containers_build,&s)
    test_frame(&ctx,&input,test_containers_build,&s)
    slot:=int(s.instance.slots[list])
    s.focus=501
    test_frame(&ctx,&input,test_containers_build,&s)
    s.focus=0
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,test_near(s.instance.scrolls[slot].y,500*20-100+20),"It scrolls just as far as the element shows")
    _,built:=widget_rect(&ctx,test_item_id(&ctx,500,"row"))
    testing.expect(t,built && ctx.focus==test_item_id(&ctx,500,"row"))
}

@(test)
a_list_that_names_a_component_shows_the_rows_of_its_table :: proc(t:^testing.T) {
    ctx:Context
    testing.expect(t,test_context_init(&ctx,TEST_SMALL))
    defer context_destroy(&ctx)
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    list:=tree_node(&s.tree,-1,{kind=.List,name="enemies",bind_items="Enemy",count=8,layout={direction=.Column}})
    tree_node(&s.tree,list,{kind=.Text,name="name",text="{name}",layout={width=fixed(80),height=fixed(16)}})
    testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host))
    testing.expect_value(t,len(s.instance.states),1+8)
    names:=[3]string{"Orc","Bat","Imp"}
    for name,i in names {copy(s.enemies[i].name[:],name)}
    s.rows,s.rows_stamp=2,1
    input:=test_input()
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,test_paint(&ctx,"Orc")!=nil && test_paint(&ctx,"Bat")!=nil && test_paint(&ctx,"Imp")==nil)
    // A row that came shows; one written while the stamp stays is not looked at.
    s.rows,s.rows_stamp=3,2
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,test_paint(&ctx,"Imp")!=nil)
    copy(s.enemies[0].name[:],"Elf")
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,test_paint(&ctx,"Orc")!=nil)
    s.rows_stamp=3
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,test_paint(&ctx,"Elf")!=nil && test_paint(&ctx,"Orc")==nil)
    s.rows=1
    s.rows_stamp=4
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,test_paint(&ctx,"Bat")==nil)
}

@(test)
an_array_whose_source_did_not_change_is_not_copied_and_only_changed_texts_are_made_again :: proc(t:^testing.T) {
    ctx:Context
    testing.expect(t,test_context_init(&ctx,TEST_SMALL))
    defer context_destroy(&ctx)
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    root:=tree_node(&s.tree,-1,{kind=.Box,name="camp",layout={direction=.Column}})
    title:=tree_node(&s.tree,root,{kind=.Text,name="title",text="{Camp.title}"})
    tab:=tree_node(&s.tree,root,{kind=.Text,name="tab",text="{Camp.tab}"})
    list:=tree_node(&s.tree,root,{kind=.List,name="slots",bind_items="Camp.slots",layout={direction=.Column}})
    tree_node(&s.tree,list,{kind=.Text,name="slot",text="{name}"})
    testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host))
    copy(s.camp.title[:],"North")
    copy(s.camp.slots[0].name[:],"Axe")
    s.camp_stamp=1
    input:=test_input()
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,test_paint(&ctx,"North")!=nil && test_paint(&ctx,"Axe")!=nil && test_paint(&ctx,"0")!=nil)
    // The stamp did not move: neither the source nor the array in it is read.
    copy(s.camp.slots[0].name[:],"Bow")
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,test_paint(&ctx,"Axe")!=nil)
    // What reads a range that changed is made again; what kept its text keeps it.
    kept:=&s.instance.kept[s.instance.slots[title]]
    testing.expect(t,kept.valid)
    copy(s.instance.kept_bytes[kept.offset:],"Kept!")
    s.camp.tab=2
    s.camp_stamp=2
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,test_paint(&ctx,"2")!=nil && test_paint(&ctx,"Bow")!=nil)
    testing.expect(t,test_paint(&ctx,"Kept!")!=nil,"The title read nothing that changed")
    testing.expect(t,s.instance.kept[s.instance.slots[tab]].valid)
}

// Child icons and badges share the tab button's hit area.
@(test)
tabs_set_the_switcher_value_and_show_the_selected_tab :: proc(t:^testing.T) {
    ctx:Context
    testing.expect(t,test_context_init(&ctx,TEST_SMALL))
    defer context_destroy(&ctx)
    ctx.release_activates=true
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    chosen:=Color{200,40,40,255}
    style,_:=tree_style(&s.tree,{text={size=12,color={255,255,255,255}},fill={40,40,40,255}})
    testing.expect(t,tree_style_variant(&s.tree,{style=style,states={.Selected},patch={fields={.Fill},values={fill=chosen}}}))
    badge,_:=tree_style(&s.tree,{text={size=8,color={255,255,255,255}},fill={250,200,0,255}})
    root:=tree_node(&s.tree,-1,{kind=.Box,name="root",layout={direction=.Column,gap=4}})
    strip:=tree_node(&s.tree,root,{kind=.Box,name="strip",layout={gap=4}})
    expressions:=[3]string{"Camp.tab == 0","Camp.tab == 1","Camp.tab == 2"}
    words:=[3]string{"0","1","2"}
    for name,i in ([3]string{"gear","map","quests"}) {
        tab:=tree_node(&s.tree,strip,{kind=.Button,name=name,style=style,text=name,bind_selected=expressions[i],
            layout={direction=.Column,align_x=.Center,padding={6,4,6,4},gap=2,width=fixed(80)}})
        test_set(&s.tree,tab,"Camp.tab",words[i])
        if name!="map" {continue}
        tree_node(&s.tree,tab,{kind=.Image,name="icon",layout={width=fixed(20),height=fixed(20)}})
        tree_node(&s.tree,tab,{kind=.Text,name="badge",style=badge,text="+5",float={to=.Parent,anchor=.Top_Right,pivot=.Center},layout={width=fixed(16),height=fixed(10)}})
    }
    pages:=tree_node(&s.tree,root,{kind=.Switcher,name="pages",bind_value="Camp.tab"})
    for page in ([3]string{"a page","the map","a quest"}) {tree_node(&s.tree,pages,{kind=.Text,text=page,layout={width=fixed(50),height=fixed(10)}})}
    testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host))
    input:=test_input()
    test_frame(&ctx,&input,test_containers_build,&s)
    test_frame(&ctx,&input,test_containers_build,&s)
    selected :: proc(ctx:^Context,fill:Color) -> (count:int) {
        for &p in ctx.paints[:ctx.paint_count] {if p.kind==.Box && p.fill==fill {count+=1}}
        return
    }
    testing.expect(t,test_paint(&ctx,"a page")!=nil && selected(&ctx,chosen)==1,"the tab the value holds is the one selected")
    tab:=test_rect(t,&ctx,tree_element_id(&ctx,"map"))
    icon:=test_rect(t,&ctx,tree_element_id(&ctx,"icon"))
    mark:=test_rect(t,&ctx,tree_element_id(&ctx,"badge"))
    testing.expect(t,rect_holds(tab,icon) && icon.y>=tab.y+4+12,"what a Button holds goes inside it, under its text")
    testing.expect(t,test_near(mark.x+mark.w*0.5,tab.x+tab.w) && test_near(mark.y+mark.h*0.5,tab.y),"a float of a Button hangs from it")
    test_click(&ctx,&input,test_containers_build,&s,tree_element_id(&ctx,"icon"))
    _,clicked:=test_containers_said(&s,.Clicked,"map")
    changed,_:=test_containers_said(&s,.Changed,"map")
    testing.expect(t,clicked==1 && changed.value==1,"the pointer on what a Button holds clicks it, and it sets the tab")
    s.camp.tab=1
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,test_paint(&ctx,"the map")!=nil && test_paint(&ctx,"a page")==nil && selected(&ctx,chosen)==1)
}

@(test)
a_popup_opens_from_its_parent_and_closes_outside_or_with_escape :: proc(t:^testing.T) {
    ctx:Context
    testing.expect(t,test_context_init(&ctx,TEST_SMALL))
    defer context_destroy(&ctx)
    ctx.release_activates=true
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    holder:=tree_node(&s.tree,-1,{kind=.Box,name="holder",layout={width=fixed(100),height=fixed(30)},float={to=.Surface,offset={20,560}}})
    popup:=tree_node(&s.tree,holder,{kind=.Popup,name="menu",layout={width=fixed(120),height=fixed(60)}})
    tree_node(&s.tree,popup,{kind=.Button,name="pick",text="Pick",layout={width=fixed(80),height=fixed(20)}})
    testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host))
    input:=test_input()
    test_frame(&ctx,&input,test_containers_build,&s)
    test_click(&ctx,&input,test_containers_build,&s,tree_element_id(&ctx,"holder"))
    _,opened:=test_containers_said(&s,.Opened,"menu")
    menu:=test_rect(t,&ctx,tree_element_id(&ctx,"menu"))
    testing.expect_value(t,opened,1)
    testing.expect_value(t,menu,Rect{20,560-4-60,120,60})
    // A press outside closes it, and opens nothing.
    input.pointer={600,100}
    test_press(&input)
    test_frame(&ctx,&input,test_containers_build,&s)
    test_release(&input)
    test_frame(&ctx,&input,test_containers_build,&s)
    _,closed:=test_containers_said(&s,.Closed,"menu")
    testing.expect_value(t,closed,1)
    _,shown:=widget_rect(&ctx,tree_element_id(&ctx,"menu"))
    testing.expect(t,!shown)
    test_click(&ctx,&input,test_containers_build,&s,tree_element_id(&ctx,"holder"))
    test_key(&input,.Escape)
    test_frame(&ctx,&input,test_containers_build,&s)
    test_frame(&ctx,&input,test_containers_build,&s)
    _,closed=test_containers_said(&s,.Closed,"menu")
    testing.expect_value(t,closed,2)
}

@(test)
a_bound_popup_opens_with_its_value_and_stays_shut_once_the_player_closed_it :: proc(t:^testing.T) {
    ctx:Context
    testing.expect(t,test_context_init(&ctx,TEST_SMALL))
    defer context_destroy(&ctx)
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    holder:=tree_node(&s.tree,-1,{kind=.Box,name="holder",layout={width=fixed(100),height=fixed(30)}})
    tree_node(&s.tree,holder,{kind=.Popup,name="menu",bind_value="Camp.open",layout={width=fixed(120),height=fixed(60)}})
    testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host))
    input:=test_input()
    s.camp.open=true
    test_frame(&ctx,&input,test_containers_build,&s)
    test_frame(&ctx,&input,test_containers_build,&s)
    menu:=test_rect(t,&ctx,tree_element_id(&ctx,"menu"))
    testing.expect_value(t,menu,Rect{0,34,120,60})
    test_key(&input,.Escape)
    test_frame(&ctx,&input,test_containers_build,&s)
    test_frame(&ctx,&input,test_containers_build,&s)
    _,shown:=widget_rect(&ctx,tree_element_id(&ctx,"menu"))
    testing.expect(t,!shown,"Shut while the game still shows it")
    s.camp.open=false
    test_frame(&ctx,&input,test_containers_build,&s)
    s.camp.open=true
    test_frame(&ctx,&input,test_containers_build,&s)
    test_frame(&ctx,&input,test_containers_build,&s)
    _,shown=widget_rect(&ctx,tree_element_id(&ctx,"menu"))
    testing.expect(t,shown)
}

@(test)
a_modal_blocks_what_is_under_it_and_escape_says_closed :: proc(t:^testing.T) {
    ctx:Context
    desc:=TEST_SMALL
    desc.navigation=true
    testing.expect(t,test_context_init(&ctx,desc))
    defer context_destroy(&ctx)
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    root:=tree_node(&s.tree,-1,{kind=.Box,name="screen",layout={direction=.Column}})
    tree_node(&s.tree,root,{kind=.Button,name="under",text="Under",layout={width=fixed(80),height=fixed(20)}})
    modal:=tree_node(&s.tree,root,{kind=.Modal,name="dialog",layout={width=fixed(200),height=fixed(100)}})
    tree_node(&s.tree,modal,{kind=.Button,name="ok",text="OK",layout={width=fixed(80),height=fixed(20)}})
    testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host))
    input:=test_input()
    test_frame(&ctx,&input,test_containers_build,&s)
    test_frame(&ctx,&input,test_containers_build,&s)
    _,opened:=test_containers_said(&s,.Opened,"dialog")
    testing.expect_value(t,opened,1)
    testing.expect_value(t,test_rect(t,&ctx,tree_element_id(&ctx,"dialog")),Rect{300,250,200,100})
    test_point(&input,test_rect(t,&ctx,tree_element_id(&ctx,"under")))
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,ctx.hot==id_derive(&ctx,tree_element_id(&ctx,"dialog"),"backdrop"),"The backdrop takes the pointer")
    test_key(&input,.Tab)
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect_value(t,ctx.focus,tree_element_id(&ctx,"ok"))
    test_key(&input,.Tab)
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect_value(t,ctx.focus,tree_element_id(&ctx,"ok"))
    test_key(&input,.Escape)
    test_frame(&ctx,&input,test_containers_build,&s)
    _,closed:=test_containers_said(&s,.Closed,"dialog")
    testing.expect_value(t,closed,1)
}

@(test)
a_context_menu_opens_at_the_pointer_and_a_button_chosen_closes_it :: proc(t:^testing.T) {
    ctx:Context
    testing.expect(t,test_context_init(&ctx,TEST_SMALL))
    defer context_destroy(&ctx)
    ctx.release_activates=true
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    holder:=tree_node(&s.tree,-1,{kind=.Box,name="holder",layout={width=fixed(300),height=fixed(200)}})
    menu:=tree_node(&s.tree,holder,{kind=.Context_Menu,name="menu",layout={width=fixed(100),height=fixed(50)}})
    tree_node(&s.tree,menu,{kind=.Button,name="copy",text="Copy",layout={width=fixed(80),height=fixed(20)}})
    testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host))
    input:=test_input()
    test_frame(&ctx,&input,test_containers_build,&s)
    input.pointer={40,50}
    test_frame(&ctx,&input,test_containers_build,&s)
    input_button(&input,.Right,true)
    test_frame(&ctx,&input,test_containers_build,&s)
    input_button(&input,.Right,false)
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect_value(t,test_rect(t,&ctx,tree_element_id(&ctx,"menu")),Rect{40,50,100,50})
    test_click(&ctx,&input,test_containers_build,&s,tree_element_id(&ctx,"copy"))
    test_frame(&ctx,&input,test_containers_build,&s)
    _,clicked:=test_containers_said(&s,.Clicked,"copy")
    _,closed:=test_containers_said(&s,.Closed,"menu")
    testing.expect(t,clicked==1 && closed==1)
}

@(test)
a_radial_focuses_the_child_in_the_direction_of_the_stick :: proc(t:^testing.T) {
    ctx:Context
    desc:=TEST_SMALL
    desc.navigation=true
    testing.expect(t,test_context_init(&ctx,desc))
    defer context_destroy(&ctx)
    ctx.release_activates=true
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    radial:=tree_node(&s.tree,-1,{kind=.Radial,name="wheel",layout={width=fixed(200),height=fixed(200)}})
    names:=[4]string{"north","east","south","west"}
    for name in names {tree_node(&s.tree,radial,{kind=.Button,name=name,text=name,layout={width=fixed(40),height=fixed(40)}})}
    testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host))
    input:=test_input()
    test_frame(&ctx,&input,test_containers_build,&s)
    test_frame(&ctx,&input,test_containers_build,&s)
    east:=test_rect(t,&ctx,tree_element_id(&ctx,"east"))
    testing.expect_value(t,east,Rect{200-40,80,40,40})
    testing.expect_value(t,test_rect(t,&ctx,tree_element_id(&ctx,"north")),Rect{80,0,40,40})
    input.aim={0.9,0.2}
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect_value(t,ctx.focus,tree_element_id(&ctx,"east"))
    input.aim={}
    test_key(&input,.Down)
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect_value(t,ctx.focus,tree_element_id(&ctx,"south"))
    test_key(&input,.Enter)
    test_frame(&ctx,&input,test_containers_build,&s)
    _,clicked:=test_containers_said(&s,.Clicked,"south")
    testing.expect_value(t,clicked,1)
}

@(test)
a_tooltip_waits_its_delay_and_stays_inside_the_surface :: proc(t:^testing.T) {
    ctx:Context
    testing.expect(t,test_context_init(&ctx,TEST_SMALL))
    defer context_destroy(&ctx)
    s:Test_Containers
    test_containers_init(t,&s)
    s.track=true
    defer test_containers_destroy(&s)
    holder:=tree_node(&s.tree,-1,{kind=.Box,name="holder",layout={width=fixed(60),height=fixed(30)},float={to=.Surface,offset={760,570}}})
    tip:=tree_node(&s.tree,holder,{kind=.Tooltip,name="tip",delay=1,layout={width=fixed(100),height=fixed(20)}})
    tree_node(&s.tree,tip,{kind=.Text,text="Says what it is",layout={width=fixed(90),height=fixed(16)}})
    testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host))
    input:=test_input()
    input.dt=0.25
    test_frame(&ctx,&input,test_containers_build,&s)
    input.pointer={780,580}
    for _ in 0..<3 {test_frame(&ctx,&input,test_containers_build,&s)}
    _,shown:=widget_rect(&ctx,tree_element_id(&ctx,"tip"))
    testing.expect(t,!shown,"It waits its own delay")
    for _ in 0..<3 {test_frame(&ctx,&input,test_containers_build,&s)}
    // No room under its node nor right of it: over the node, inside the surface.
    testing.expect_value(t,test_rect(t,&ctx,tree_element_id(&ctx,"tip")),Rect{700,570-6-20,100,20})
    // With a float of its own it hangs where that says: left of its node, a label beside an icon.
    s.tree.nodes[tip].float={to=.Parent,anchor=.Center_Left,pivot=.Center_Right,offset={-8,0}}
    s.tree.nodes[holder].float.offset={300,300}
    for _ in 0..<2 {test_frame(&ctx,&input,test_containers_build,&s)}
    input.pointer={320,310}
    for _ in 0..<6 {test_frame(&ctx,&input,test_containers_build,&s)}
    testing.expect_value(t,test_rect(t,&ctx,tree_element_id(&ctx,"tip")),Rect{300-8-100,315-10,100,20})
}

@(test)
a_tree_gives_its_grids_the_tracks_it_holds :: proc(t:^testing.T) {
    ctx:Context
    testing.expect(t,test_context_init(&ctx,TEST_SMALL))
    defer context_destroy(&ctx)
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    append(&s.tree.grid_sizes,fixed(30),GROW,fixed(24),fixed(40))
    s.tree.grid_tracks[0]={0,2}
    s.tree.grid_tracks[1]={2,2}
    s.tree.grid_track_count=2
    grid:=tree_node(&s.tree,-1,{kind=.Box,name="grid",layout={width=GROW,height=FIT,direction=.Grid,tracks=1,row_tracks=2,gap=10}})
    tree_node(&s.tree,grid,{kind=.Box,name="label",layout={width=GROW,height=GROW,row_span=2}})
    tree_node(&s.tree,grid,{kind=.Box,name="value",layout={width=GROW,height=fixed(10)}})
    testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host))
    input:=test_input()
    build :: proc(ctx:^Context,user:rawptr) {
        // Tracks of the frame before the tree's: its rows still name its own.
        grid_tracks_add(ctx,[]Size{fixed(5)})
        s:=cast(^Test_Containers)user
        tree_build(ctx,&s.tree,&s.instance,{track=true})
    }
    for width in ([?]f32{200,1280,1920,320}) {
        input.size.x=width
        test_frame(&ctx,&input,build,&s)
        label:=test_rect(t,&ctx,tree_element_id(&ctx,"label"))
        testing.expect(t,label.w==30 && label.h==74)
        value:=test_rect(t,&ctx,tree_element_id(&ctx,"value"))
        testing.expect(t,test_near(value.x,40) && test_near(value.w,width-40))
    }
}

@(test)
a_variable_list_keeps_measured_offsets_and_focus_by_key :: proc(t:^testing.T) {
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    s.rows,s.rows_stamp=len(s.enemies),1
    for &enemy,i in s.enemies {enemy.health=i32(i+1)}
    tree_style(&s.tree,{})
    moving,_:=tree_style(&s.tree,{layout_transition=0.12})
    list:=tree_node(&s.tree,-1,{kind=.List,clip=true,count=128,bind_items="Enemy",
        bind_key="health",layout={direction=.Column,gap=2,width=fixed(120),height=fixed(86)}})
    card:=tree_node(&s.tree,list,{kind=.Box,style=moving,layout={direction=.Column,width=GROW}})
    row:=tree_node(&s.tree,card,{kind=.Button,name="row",layout={width=GROW,height=fixed(10)}})
    tree_node(&s.tree,card,{kind=.Custom,layout={width=GROW}})
    owned,ambient,scratch:Test_Counter
    desc:=TEST_SMALL
    desc.navigation=true
    desc.allocator=test_counter(&owned,context.allocator)
    desc.draw_user_data=&s
    desc.draw_user=proc(user:rawptr,ctx:^Context,node:Draw_Node) {
        if (^Test_Containers)(user).enemies[node.item].health%2==0 {spacer(ctx,1,20)}
    }
    ctx:Context
    if !testing.expect(t,test_context_init(&ctx,desc)) {return}
    defer context_destroy(&ctx)
    if !testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host,allocator=desc.allocator)) {return}
    input:=test_input()
    view:=id(&ctx,"scroll",int(list)+1)
    state,scroll:=&s.instance.slot[0],&s.instance.scrolls[0]
    for _ in 0..<3 {test_frame(&ctx,&input,test_containers_build,&s)}
    testing.expect_value(t,test_rect(t,&ctx,scroll_content_id(&ctx,view)).h,f32(2814))
    // A 10 and a 30, with two 2-unit gaps per pair. Visit every row so
    // subsequent jumps must be exact, including the uneven middle of a pair.
    for page in 0..<32 {
        scroll.y=f32(page*88)
        for _ in 0..<2 {test_frame(&ctx,&input,test_containers_build,&s)}
        testing.expect(t,state.built<=8 && state.built>0)
    }
    for c in ([?]struct{element:int,at:f32}{{65,1420},{124,2728},{1,12},{0,0}}) {
        scroll.y=c.at
        frame:=test_frame(&ctx,&input,test_containers_build,&s)
        identifier:=tree_node_element(&ctx,&s.tree,&s.instance,int(row),c.element)
        testing.expect_value(t,test_rect(t,&ctx,identifier).y,test_rect(t,&ctx,view).y)
        testing.expect_value(t,test_rect(t,&ctx,scroll_content_id(&ctx,view)).h,f32(2814))
        testing.expect(t,!frame.overflow && !frame.transitioning)
        testing.expect_value(t,state.first,i32(max(0,c.element-1)))
    }
    target:=tree_node_element(&ctx,&s.tree,&s.instance,int(row),65)
    frame_begin(&ctx,input)
    focus_set(&ctx,target)
    test_containers_build(&ctx,&s)
    frame_end(&ctx)
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,rect_holds(test_rect(t,&ctx,view),test_rect(t,&ctx,target)))
    place:=tree_node_copy(&s.tree,&s.instance,int(card),65).slot
    s.enemies[64],s.enemies[65]=s.enemies[65],s.enemies[64]
    s.rows_stamp+=1
    moved:=test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect(t,moved.transitioning && ctx.focus==target)
    testing.expect_value(t,tree_node_copy(&s.tree,&s.instance,int(card),64).slot,place)
    testing.expect_value(t,s.instance.keys[place].extent,f32(30))
    for _ in 0..<12 {test_frame(&ctx,&input,test_containers_build,&s)}
    // Move the focused item outside the old window.
    s.enemies[64],s.enemies[8]=s.enemies[8],s.enemies[64]
    s.rows_stamp+=1
    for _ in 0..<3 {test_frame(&ctx,&input,test_containers_build,&s)}
    testing.expect(t,ctx.focus==target && rect_holds(test_rect(t,&ctx,view),test_rect(t,&ctx,target)))
    owned.requests=0
    {
        context.allocator=test_counter(&ambient,context.allocator)
        context.temp_allocator=test_counter(&scratch,context.temp_allocator)
        for _ in 0..<20 {test_frame(&ctx,&input,test_containers_build,&s)}
    }
    testing.expect_value(t,owned.requests+ambient.requests+scratch.requests,0)
}

@(test)
scroll_builds_only_whole_visible_grid_and_wrap_rows :: proc(t:^testing.T) {
    for direction in ([]Direction{.Grid,.Wrap}) {
        s:Test_Containers
        test_containers_init(t,&s)
        defer test_containers_destroy(&s)
        parent:=tree_node(&s.tree,-1,{kind=.Scroll,layout={
            direction=.Column,width=fixed(130),height=fixed(60)}})
        list:=tree_node(&s.tree,parent,{kind=.List,count=401,
            layout={direction=direction,width=GROW,columns=4,gap=2}})
        tree_node(&s.tree,list,{kind=.Box,name="tile",layout={width=fixed(28),height=fixed(18)}})
        if !testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host)) {return}
        ctx:Context
        if !testing.expect(t,test_context_init(&ctx,TEST_SMALL)) {return}
        defer context_destroy(&ctx)
        input:=test_input()
        for _ in 0..<3 {test_frame(&ctx,&input,test_containers_build,&s)}
        view:=id(&ctx,"scroll",int(parent)+1)
        state:=&s.instance.slot[s.instance.slots[list]]
        for c in ([?]struct{at:f32,first,built:i32}{{0,0,16},{1000,196,20},{3000,388,13}}) {
            s.instance.scrolls[0].y=c.at
            frame:=test_frame(&ctx,&input,test_containers_build,&s)
            testing.expect(t,!frame.overflow)
            testing.expect_value(t,state.first,c.first)
            testing.expect_value(t,state.built,c.built)
            testing.expect_value(t,test_rect(t,&ctx,scroll_content_id(&ctx,view)).h,f32(2018))
            _,outside:=widget_rect(&ctx,test_item_id(&ctx,100,"tile"))
            testing.expect(t,!outside)
        }
    }
}

@(test)
a_horizontal_list_uses_widths_and_reveals_a_distant_item :: proc(t:^testing.T) {
    ctx:Context
    desc:=TEST_SMALL
    desc.draw_user=proc(user:rawptr,ctx:^Context,node:Draw_Node) {
        spacer(ctx,10 if node.item%2==0 else 30,20)
    }
    if !testing.expect(t,context_init(&ctx,desc)) {return}
    defer context_destroy(&ctx)
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    list:=tree_node(&s.tree,-1,{kind=.List,count=128,clip=true,
        layout={direction=.Row,width=fixed(80),height=fixed(40)}})
    tree_node(&s.tree,list,{kind=.Custom,name="item",layout={height=GROW}})
    if !testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host)) {return}
    input:=test_input()
    for _ in 0..<3 {test_frame(&ctx,&input,test_containers_build,&s)}
    view:=id(&ctx,"scroll",1)
    testing.expect_value(t,test_rect(t,&ctx,scroll_content_id(&ctx,view)).w,f32(2560))
    s.instance.scrolls[0].x=210
    test_frame(&ctx,&input,test_containers_build,&s)
    testing.expect_value(t,test_rect(t,&ctx,test_item_id(&ctx,11,"item")).x,f32(0))
    ctx.reveal_next=test_item_id(&ctx,99,"item")
    for _ in 0..<3 {test_frame(&ctx,&input,test_containers_build,&s)}
    item:=test_rect(t,&ctx,test_item_id(&ctx,99,"item"))
    testing.expect(t,item.w==30 && rect_holds(test_rect(t,&ctx,view),item))
    testing.expect(t,s.instance.slot[0].built<=7)
}

@(test)
a_focus_request_on_the_probe_frame_reaches_an_unbuilt_row :: proc(t:^testing.T) {
    ctx:Context
    desc:=TEST_SMALL
    desc.navigation=true
    if !testing.expect(t,test_context_init(&ctx,desc)) {return}
    defer context_destroy(&ctx)
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    list:=tree_node(&s.tree,-1,{kind=.List,clip=true,count=128,
        layout={width=fixed(100),height=fixed(80),direction=.Column}})
    tree_node(&s.tree,list,{kind=.Button,name="row",layout={width=GROW,height=fixed(20)}})
    if !testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host)) {return}
    input:=test_input()
    s.focus=128
    test_frame(&ctx,&input,test_containers_build,&s)
    s.focus=0
    for _ in 0..<3 {test_frame(&ctx,&input,test_containers_build,&s)}
    testing.expect_value(t,ctx.focus,test_item_id(&ctx,127,"row"))
    testing.expect_value(t,s.instance.scrolls[0].y,f32(2480))
    testing.expect_value(t,test_rect(t,&ctx,ctx.focus).y,f32(60))
}

@(test)
arrows_keep_the_nearest_column_or_row_between_a_grid_and_floating_lists :: proc(t:^testing.T) {
    ctx:Context
    desc:=TEST_SMALL
    desc.navigation=true
    testing.expect(t,test_context_init(&ctx,desc))
    defer context_destroy(&ctx)
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    grid:=tree_node(&s.tree,-1,{kind=.List,name="bag",count=6,
        layout={width=fixed(158),height=FIT,direction=.Grid,columns=3,gap=4}})
    tree_node(&s.tree,grid,{kind=.Button,name="cell",layout={width=GROW,height=fixed(30)}})
    bar:=tree_node(&s.tree,-1,{kind=.List,name="bar",count=3,float={to=.Surface,offset={8,72}},
        layout={width=fixed(158),height=fixed(30),direction=.Row,gap=4}})
    tree_node(&s.tree,bar,{kind=.Button,name="slot",layout={width=fixed(50),height=fixed(30)}})
    side:=tree_node(&s.tree,-1,{kind=.List,name="side",count=2,float={to=.Surface,offset={170,0}},
        layout={width=fixed(50),height=fixed(64),direction=.Column,gap=4}})
    tree_node(&s.tree,side,{kind=.Button,name="tool",layout={width=fixed(50),height=fixed(30)}})
    testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host))
    input:=test_input()
    input.pointer_absent=true
    for offset in ([]f32{-8,0,8}) {
        s.tree.nodes[bar].float.offset.x=offset
        s.tree.nodes[side].float.offset.y=offset
        test_frame(&ctx,&input,test_containers_build,&s)
        for c in ([]struct{cell,item:int,name:string,out,back:Key}{
            {3,0,"slot",.Down,.Up},{4,1,"slot",.Down,.Up},{5,2,"slot",.Down,.Up},
            {2,0,"tool",.Right,.Left},{5,1,"tool",.Right,.Left},
        }) {
            cell:=test_item_id(&ctx,c.cell,"cell")
            item:=test_item_id(&ctx,c.item,c.name)
            for key in ([]Key{c.out,c.back}) {
                focus_set(&ctx,cell if key==c.out else item)
                test_key(&input,key)
                test_frame(&ctx,&input,test_containers_build,&s)
                testing.expectf(t,ctx.focus==(item if key==c.out else cell),
                    "%v between cell %d and %s %d with offset %v",key,c.cell,c.name,c.item,offset)
            }
        }
    }
}

@(test)
arrows_rank_forward_edges_by_gap_and_cross_span :: proc(t:^testing.T) {
    ctx:Context
    desc:=TEST_SMALL
    desc.navigation=true
    if !testing.expect(t,test_context_init(&ctx,desc)) {return}
    defer context_destroy(&ctx)
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    tree_node(&s.tree,-1,{kind=.Checkbox,name="check",layout={width=fixed(40),height=fixed(30)}})
    tree_node(&s.tree,-1,{kind=.Slider,name="slider",range={0,1,.1},
        layout={width=fixed(400),height=fixed(30)}})
    tree_node(&s.tree,-1,{kind=.Button,name="button",layout={width=fixed(40),height=fixed(30)}})
    if !testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host)) {return}
    input:=test_input()
    test_frame(&ctx,&input,test_containers_build,&s)
    check:=tree_element_id(&ctx,"check")
    slider:=tree_element_id(&ctx,"slider")
    button:=tree_element_id(&ctx,"button")
    for c in ([]struct{key:Key,check,slider,button:Rect,want:Id}{
        {.Down, {0,0,40,30},  {0,40,400,30}, {0,100,40,30},slider},
        {.Right,{0,0,400,30}, {380,0,40,30}, {460,0,40,30},button},
        {.Down, {0,0,40,30},  {35,40,10,30}, {0,65,40,30}, button},
    }) {
        widget_previous(&ctx,check).rect=c.check
        widget_previous(&ctx,slider).rect=c.slider
        widget_previous(&ctx,button).rect=c.button
        focus_set(&ctx,check)
        test_key(&input,c.key)
        test_frame(&ctx,&input,test_containers_build,&s)
        testing.expectf(t,ctx.focus==c.want,"%v from %v with slider %v",c.key,c.check,c.slider)
    }
}

@(test)
arrows_align_facing_edges_across_fractional_rows_and_wraps :: proc(t:^testing.T) {
    ctx:Context
    desc:=TEST_SMALL
    desc.navigation=true
    if !testing.expect(t,test_context_init(&ctx,desc)) {return}
    defer context_destroy(&ctx)
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    grid:=tree_node(&s.tree,-1,{kind=.Box,name="grid",flags={.Wrap_X,.Wrap_Y},
        layout={width=fixed(160),height=fixed(160),direction=.Grid,columns=2}})
    for name in ([]string{"first","aligned","from"}) {
        tree_node(&s.tree,grid,{kind=.Button,name=name,layout={width=fixed(40),height=fixed(40)}})
    }
    if !testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host)) {return}
    input:=test_input()
    test_frame(&ctx,&input,test_containers_build,&s)
    first:=widget_previous(&ctx,tree_element_id(&ctx,"first"))
    aligned:=widget_previous(&ctx,tree_element_id(&ctx,"aligned"))
    from:=widget_previous(&ctx,tree_element_id(&ctx,"from"))
    if !testing.expect(t,first!=nil && aligned!=nil && from!=nil) {return}
    for offset in ([]f32{0,.0001,.001,.5}) {
        from.rect={40,100,40,40}
        first.rect={10,0,40,40}
        aligned.rect={50,offset,40,40}
        testing.expect_value(t,focus_neighbor(&ctx,from.id,{0,1}),aligned.id)
        aligned.rect.y=-offset
        testing.expect_value(t,focus_neighbor(&ctx,from.id,{0,-1}),aligned.id)
        from.rect={100,40,40,40}
        first.rect={0,10,40,40}
        aligned.rect={offset,50,40,40}
        testing.expect_value(t,focus_neighbor(&ctx,from.id,{1,0}),aligned.id)
        aligned.rect.x=-offset
        testing.expect_value(t,focus_neighbor(&ctx,from.id,{-1,0}),aligned.id)
    }
    // The longer widget has the farther center but its incoming edge is nearer.
    first.rect={40,40,20,40}
    aligned.rect={0,40,90,40}
    testing.expect_value(t,focus_neighbor(&ctx,from.id,{-1,0}),aligned.id)
}

@(test)
table_changes_invalidate_equal_rows :: proc(t:^testing.T) {
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    list:=tree_node(&s.tree,-1,{kind=.List,bind_items="Enemy",count=3})
    tree_node(&s.tree,list,{kind=.Text,text="{health}"})
    if !testing.expect(t,tree_instance_init(&s.instance,&s.tree,&s.host)) {return}

    Case :: struct {rows:int,owners:[3]base.Entity,changed:bool}
    for c in ([]Case{
        {2,{},true},{3,{},true},{2,{},true},{2,{},false},
        {3,{1,2,3},true},{2,{3,2,0},true},{2,{2,3,0},true},{2,{2,3,0},false},
    }) {
        s.rows=c.rows
        s.rows_stamp+=1
        s.owners=c.owners
        tree_kept_invalidate(&s.tree,&s.instance,false)
        changed,_:=tree_values_refresh(&s.instance,&s.host,0)
        testing.expectf(t,changed==c.changed,"%v",c)
        if c.owners!={} {testing.expectf(t,s.instance.dirty_any==c.changed,"%v",c)}
        idle,_:=tree_values_refresh(&s.instance,&s.host,0)
        testing.expect(t,!idle)
    }
}

@(test)
only_contiguous_list_items_can_be_reordered :: proc(t:^testing.T) {
    s:Test_Containers
    test_containers_init(t,&s)
    defer test_containers_destroy(&s)
    s.rows,s.owners=3,{1,2,3}
    s.host.edit=proc(user:rawptr,name:u64,entity:base.Entity) -> rawptr {
        s:=(^Test_Containers)(user)
        if name==base.name_hash("Camp") {return &s.camp}
        for owner,i in s.owners {if entity==owner {return &s.enemies[i]}}
        return nil
    }
    for i in 0..<3 {s.camp.slots[i].health,s.enemies[i].health=i32(i+1),i32(i+1)}
    list:=tree_node(&s.tree,-1,{kind=.List,bind_items="Camp.slots"})
    slot:=tree_node(&s.tree,list,{kind=.Box,name="slot",
        flags={.Draggable,.Drop},drop_mode=.Reorder})
    table:=tree_node(&s.tree,-1,{kind=.List,bind_items="Enemy",count=3})
    row:=tree_node(&s.tree,table,{kind=.Number,name="row",bind_value="health",
        flags={.Draggable,.Drop},drop_mode=.Swap})
    inst:=&s.instance
    if !testing.expect(t,tree_instance_init(inst,&s.tree,&s.host)) {return}
    tree_values_refresh(inst,&s.host,0)
    move:=Tree_Event{kind=.Dropped,from_item=0,item=2,from=base.name_hash("slot"),
        node=slot,from_node=slot,drop_mode=.Reorder}
    testing.expect(t,tree_commit_drop(inst,inst,move,&s.host))
    testing.expect(t,s.camp.slots[0].health==2 && s.camp.slots[2].health==1)
    move.node,move.from_node,move.from,move.drop_mode=row,row,base.name_hash("row"),.Swap
    testing.expect(t,tree_commit_drop(inst,inst,move,&s.host))
    testing.expect(t,s.enemies[0].health==3 && s.enemies[2].health==1)

    // Give the whole row the same write access as a slot to isolate the storage check.
    inst.bounds[row].value={}
    inst.scopes[row].access=inst.scopes[slot].access
    s.tree.nodes[row].drop_mode=.Reorder
    testing.expect(t,!drop_plan(inst,&s.tree.nodes[row],int(row)))
    inst.bounds[row].drop_mode,move.drop_mode=.Reorder,.Reorder
    testing.expect(t,!tree_commit_drop(inst,inst,move,&s.host))
    testing.expect(t,s.enemies[0].health==3 && s.enemies[2].health==1)
}
