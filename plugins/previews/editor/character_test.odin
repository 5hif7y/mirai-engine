package previews_editor

import "base:runtime"
import "core:mem"
import "core:os"
import "core:testing"
import "mirai:core"
import "mirai:editor"
import "mirai:editor/kit"
import "mirai:host"
import "mirai:std/base"
import "mirai:ui"
import eanim "plugins:animation/runtime"

@(private="file")
SEEDS :: Row_Seeds{clip="Run",marker="step",span="swing",bone={path={0='h',1='i',2='p'}},mode=2}

@(private="file")
arena_begin :: proc(arena:^mem.Dynamic_Arena) -> runtime.Allocator {
    mem.dynamic_arena_init(arena)
    return mem.dynamic_arena_allocator(arena)
}

@(private="file")
named :: proc(set:^eanim.Character_Set,part:Character_Part,row:int) -> string {return base.text_get(row_name(set,part,row))}

@(test)
a_new_row_of_any_part_is_one_the_character_takes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    allocator:=arena_begin(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    set:=eanim.character_set_make({1,2})
    for part in Character_Part {
        _,owned:=part_owner(part)
        // Without a library a row of other libraries names none yet.
        if part==.Library {continue}
        row,problem:=row_add(&set,part,-1,0 if owned else -1,SEEDS,allocator)
        testing.expectf(t,row>=0 && problem=="" && eanim.character_check(set),"%v: %s",part,problem)
        // Without what it is made of it says so instead of adding one that cannot be saved.
        rows,_:=part_rows(&set,part)
        count:=rows.len
        if part==.Layer {continue}
        row,problem=row_add(&set,part,-1,0 if owned else -1,{},allocator)
        testing.expectf(t,row<0 && problem!="" && rows.len==count,"%v without seeds",part)
    }
    // Names stay apart.
    row_add(&set,.Action,-1,-1,SEEDS,allocator)
    testing.expect_value(t,named(&set,.Action,1),"Run_2")
}

@(test)
rows_that_belong_to_another_follow_it :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    allocator:=arena_begin(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    set:=eanim.character_set_make({1,2})
    seeds:=SEEDS
    for name in ([]string{"Draw","Slash","Sheathe"}) {seeds.clip=name;row_add(&set,.Action,-1,-1,seeds,allocator)}
    for name in ([]string{"in","loop","out"}) {seeds.span=name;row_add(&set,.Section,-1,1,seeds,allocator)}
    seeds.span="last"
    row_add(&set,.Section,-1,2,seeds,allocator)
    sections:=set.actions.sections
    sections[0].next,sections[1].next=1,2
    testing.expect(t,eanim.character_check(set))

    // Slash goes first with its sections; Sheathe keeps its own.
    testing.expect(t,row_raise(&set,.Action,1))
    testing.expect(t,named(&set,.Action,0)=="Slash" && set.actions.sections[0].action==0 && set.actions.sections[3].action==2)
    // Without its middle section the first one ends the action.
    row_remove(&set,.Section,1)
    testing.expect(t,len(set.actions.sections)==3 && set.actions.sections[0].next==-1 && named(&set,.Section,1)=="out")
    // An action takes its sections with it, and the ones after it move up.
    row_remove(&set,.Action,0)
    testing.expect(t,len(set.actions.sections)==1 && set.actions.sections[0].action==1 && named(&set,.Section,0)=="last")
    // One put before it moves it down.
    seeds.clip="Idle"
    at,_:=row_add(&set,.Action,0,-1,seeds,allocator)
    testing.expect(t,at==1 && set.actions.sections[0].action==2 && eanim.character_check(set))

    // The samples stay in the order of their spaces.
    row_add(&set,.Space,-1,-1,seeds,allocator)
    row_add(&set,.Space,-1,-1,seeds,allocator)
    row_add(&set,.Sample,-1,0,seeds,allocator)
    testing.expect(t,len(set.space_samples)==3 && set.space_samples[1].space==0 && set.space_samples[2].space==1 && eanim.character_check(set))
    row_remove(&set,.Space,0)
    testing.expect(t,len(set.space_samples)==1 && set.space_samples[0].space==0 && eanim.character_check(set))
}

@(test)
a_changed_field_leaves_a_row_the_character_takes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    allocator:=arena_begin(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    set:=eanim.character_set_make({1,2})
    row_add(&set,.Layer,-1,-1,SEEDS,allocator)
    row_add(&set,.Mask,-1,-1,SEEDS,allocator)
    row_add(&set,.Space,-1,-1,SEEDS,allocator)
    row_add(&set,.Rule,-1,-1,SEEDS,allocator)
    row_add(&set,.Rule,-1,-1,SEEDS,allocator)
    row_add(&set,.Action,-1,-1,SEEDS,allocator)
    // A rule of another target drops the clip and takes a space; back, it takes a clip.
    rule:=&set.chooser[0]
    for target in ([]eanim.Chooser_Target{.Space,.Database,.Clip}) {
        before:=rule^
        rule.target=target
        row_settle(&set,.Rule,0,&before,SEEDS)
        testing.expectf(t,(rule.clip!={})==(target==.Clip) && (rule.space!={})==(target==.Space),"%v",target)
        if target!=.Database {testing.expect(t,eanim.character_check(set))}
    }
    // One rule is the fallback, and it has no conditions.
    set.chooser[1].fallback=true
    before:=rule^
    rule.fallback,rule.modes=true,3
    row_settle(&set,.Rule,0,&before,SEEDS)
    testing.expect(t,!set.chooser[1].fallback && rule.modes==0 && eanim.character_check(set))
    // An action out of its layer loses what only a layer has.
    action:=&set.actions.actions[0]
    action.layer=set.actions.layers[0].name
    action.mask,action.yields=set.actions.masks[0].mask,true
    testing.expect(t,eanim.character_check(set))
    // A layer with another name takes its actions along.
    layer:=&set.actions.layers[0]
    was:=layer^
    layer.name={}
    base.text_set(layer.name[:],"arms")
    row_settle(&set,.Layer,0,&was,SEEDS)
    testing.expect(t,base.text_get(action.layer[:])=="arms" && eanim.character_check(set))
    moved:=action^
    action.layer={}
    row_settle(&set,.Action,0,&moved,SEEDS)
    testing.expect(t,action.mask=={} && !action.yields && eanim.character_check(set))
}

@(test)
the_document_writes_the_character_when_it_is_whole_and_undoes_it :: proc(t:^testing.T) {
    root,_:=os.make_directory_temp("","mirai-character-document-*",context.allocator)
    defer {os.remove_all(root);delete(root)}
    assets:host.Assets
    if !testing.expect(t,host.assets_init(&assets,{root=root,capacity=8})) {return}
    defer host.assets_destroy(&assets)
    id:=base.Asset_Id{7,9}
    set:=eanim.character_set_make({1,2})
    path,_:=os.join_path({root,"hero.character"},context.temp_allocator)
    testing.expect(t,eanim.character_save(path,&assets.types,id,set)==.None)
    testing.expect(t,host.assets_scan(&assets))
    app:=host.App{assets=&assets,allocator=context.allocator}
    g:editor.Editor_Ui
    s:=new(editor.Session)
    defer free(s)
    s.app,s.gui,s.assets_root=&app,&g,root
    s.asset_documents=make([dynamic]editor.Asset_Document)
    append(&s.asset_documents,editor.Asset_Document{id=id,kind=eanim.CHARACTER_KIND})
    defer {editor.asset_history_free(&s.asset_documents[0].history);delete(s.asset_documents)}
    s.asset_shown=1
    d:=&s.asset_documents[0]
    c:Character
    defer character_close(&c)
    character_sync(s,&c,id)
    if !testing.expectf(t,c.open && c.problem=="","%s",c.problem) {return}
    row_add(&c.set,.Action,-1,-1,SEEDS,mem.dynamic_arena_allocator(&c.arena))
    c.changed=true
    character_write(s,&c,d)
    character_sync(s,&c,id)
    testing.expect(t,!c.changed && len(c.set.actions.actions)==1 && d.history.cursor==1)
    // One that lacks its clip waits, and what is written stays.
    c.set.actions.actions[0].clip={}
    c.changed=true
    character_write(s,&c,d)
    character_sync(s,&c,id)
    testing.expect(t,c.changed && c.lacking && c.set.actions.actions[0].clip=={} && d.history.cursor==1)
    base.text_set(c.set.actions.actions[0].clip[:],"Walk")
    character_write(s,&c,d)
    character_sync(s,&c,id)
    testing.expect(t,!c.changed && !c.lacking && d.history.cursor==2)
    testing.expect(t,editor.asset_history_undo(&d.history))
    character_sync(s,&c,id)
    testing.expect(t,base.text_get(c.set.actions.actions[0].clip[:])=="Run")
}

// Details draws the fields of a row of each part, and of the set, inside its width; the box of a
// condition changes the rule.
@(test)
details_show_every_part_and_change_a_rule :: proc(t:^testing.T) {
    ctx:ui.Context
    if !testing.expect(t,ui.context_init(&ctx,{}) && kit.theme_set(&ctx)) {return}
    defer ui.context_destroy(&ctx)
    g:=editor.Editor_Ui{ctx=&ctx}
    inspector:editor.Inspector
    defer delete(inspector.folded)
    assets:host.Assets
    app:=host.App{assets=&assets,allocator=context.allocator}
    info:core.World_Info
    s:=new(editor.Session)
    defer free(s)
    s.gui,s.inspector,s.app,s.info=&g,&inspector,&app,&info
    c:=Character{id={3,4},open=false}
    mem.dynamic_arena_init(&c.arena)
    defer mem.dynamic_arena_destroy(&c.arena)
    allocator:=mem.dynamic_arena_allocator(&c.arena)
    c.set=eanim.character_set_make({1,2})
    for part in Character_Part {
        _,owned:=part_owner(part)
        row_add(&c.set,part,-1,0 if owned else -1,SEEDS,allocator)
    }
    base.text_set(c.set.chooser[0].filters[0].name[:],"speed")
    c.set.chooser[0].filters[0].max=3
    p:Animation
    frame :: proc(t:^testing.T,ctx:^ui.Context,s:^editor.Session,c:^Character,p:^Animation,input:ui.Input) {
        input:=input
        input.size,input.dt={400,2400},1.0/60
        ui.frame_begin(ctx,input)
        if ui.box(ctx,{width=ui.fixed(300),height=ui.FIT,direction=.Column}) {character_details(s,c,p,"",300,2300)}
        output:=ui.frame_end(ctx)
        stats:=ctx.stats
        testing.expectf(t,!output.overflow && stats.layout_errors==0 && stats.dropped_elements==0 && stats.dropped_widgets==0 && stats.dropped_text==0,"%v: overflow %v, layout %v, dropped %v elements, %v widgets, %v text",c.picked,output.overflow,stats.layout_errors,stats.dropped_elements,stats.dropped_widgets,stats.dropped_text)
    }
    character_pick(&c,.Rule,-1)
    c.settings_folded={}
    for _ in 0..<2 {frame(t,&ctx,s,&c,&p,{pointer_absent=true})}
    for part in Character_Part {
        character_pick(&c,part,0)
        for _ in 0..<2 {frame(t,&ctx,s,&c,&p,{pointer_absent=true})}
        testing.expectf(t,!c.changed,"%v changes nothing by being shown",part)
    }
    character_pick(&c,.Rule,0)
    for _ in 0..<2 {frame(t,&ctx,s,&c,&p,{pointer_absent=true})}
    id:ui.Id
    {
        ui.id_push(&ctx,ui.id(&ctx,"filter",1))
        defer ui.id_pop(&ctx)
        id=ui.id_derive(&ctx,ui.id(&ctx,"least"),"has")
    }
    rect,found:=ui.widget_rect(&ctx,id)
    if !testing.expect(t,found) {return}
    at:=ui.rect_center(rect)
    frame(t,&ctx,s,&c,&p,{pointer=at})
    frame(t,&ctx,s,&c,&p,{pointer=at,down={.Left},pressed={.Left}})
    frame(t,&ctx,s,&c,&p,{pointer=at,released={.Left}})
    testing.expect(t,c.changed && c.set.chooser[0].filters[0].min_open && !c.set.chooser[0].filters[0].max_open)
}
