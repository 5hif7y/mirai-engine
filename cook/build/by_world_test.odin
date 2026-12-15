package build

import "core:os"
import "core:strings"
import "core:testing"
import "mirai:project"
import "mirai:std/base"

@(test)
by_world_storages_give_each_function_the_value_of_its_world :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"by-world")
    if folder=="" {return}
    engine:=project.path(folder,"engine",allocator=context.temp_allocator)
    game:=project.path(folder,"project",allocator=context.temp_allocator)
    for path in ([]string{project.path(engine,"core",allocator=context.temp_allocator),project.path(game,"game",allocator=context.temp_allocator)}) {
        if !testing.expect(t,base.make_directory_all(path)==nil) {return}
    }
    core_file:=project.path(engine,"core","session.odin",allocator=context.temp_allocator)
    source:=`package core
@(storage,life="transient") World_Id :: struct {index,generation:u32}
@(storage,life="world_host") Session :: struct {open:bool}
session_free :: proc(s:^Session) {}
@(step="input") session_open :: proc(s:^Session) {}
@(step="frame") session_look :: proc(s:Ref(Session)) {}
`
    testing.expect_value(t,os.write_entire_file(core_file,source),nil)
    p:=project.Project{root=game,engine_root=engine}
    output:=world_generate(&p,context.temp_allocator)
    if !testing.expect_value(t,len(output.errors),0) {return}
    for text in ([]string{output.game_world,output.editor_world}) {
        testing.expect(t,strings.contains(text,"session:p_core.By_World(p_core.Session),"))
        testing.expect(t,strings.contains(text,"p_core.session_open(p_core.by_world_get(&s.session,w.world_id))"))
        testing.expect(t,strings.contains(text,"p_core.session_look(p_core.ref(p_core.by_world_get(&s.session,w.world_id)))"))
        // core.world_attach gives each World its value, and core.world_detach frees it with its free.
        testing.expect(t,strings.contains(text,"free_session :: proc(value:rawptr) {p_core.session_free(cast(^p_core.Session)value)}"),text)
        testing.expect(t,strings.contains(text,`,false,nil,false,false,"",false,true,{},false}`+"\n") && strings.contains(text,`p_core.Session),offset_of(Shared,session),.Shared,.None,nil,true,nil,false,false,"",false,false,{free=free_session},false}`),text)
    }
    // A value for each World is of the application, and a function takes it by pointer.
    wrong:=`package core
@(storage,life="transient") World_Id :: struct {index,generation:u32}
@(storage,life="local") Local :: struct {}
@(storage,life="world_host") Session :: struct {open:bool}
@(step="frame") session_read :: proc(s:Session) {}
`
    testing.expect_value(t,os.write_entire_file(core_file,wrong),nil)
    output=world_generate(&p,context.temp_allocator)
    local,by_value:=false,false
    for message in output.errors {
        local||=strings.contains(message,"Local has life=")
        by_value||=strings.contains(message,"session_read receives Session")
    }
    testing.expect(t,local && by_value)
    testing.expect(t,!strings.contains(CUSTOM_ATTRIBUTES,"presentation"))
    guarded:=`package core
@(storage) Time :: struct {resimulating:bool}
@(storage,life="host") Hits :: struct {count:int,items:[dynamic]int}
@(storage,life="transient") World_Id :: struct {index,generation:u32}
@(storage,life="world_host",replay_driver) History :: struct {count:int}
@(step="fixed") replay :: proc(h:^History) {h.count+=1}
@(storage,life="host",shared,replay_driver="cache") Cache :: struct {key:int}
@(step="fixed") fill :: proc(c:^Cache) {c.key=2}
@(params) Outputs :: struct {hits:^Hits,time:Time}
apply :: proc(out:^Hits) {out.count+=1}
update :: proc(out:^Hits,time:Time) {if !time.resimulating {apply(out)}}
@(step="fixed") guarded :: proc(out:Outputs) {update(out.hits,out.time)}
@(step="fixed") check :: proc(out:Outputs) {
    if out.time.resimulating {return}
    append(&out.hits.items,42)
}
@(step="fixed") pass :: proc(out:Outputs) {apply(out.hits)}
forward :: proc(group:Outputs) {apply(group.hits)}
@(step="fixed") bundle :: proc(out:Outputs) {forward(out)}
write_live :: proc(group:Outputs) {if group.time.resimulating {return};apply(group.hits)}
@(step="fixed") bundle_live :: proc(out:Outputs) {write_live(out)}
@(step="fixed") grow :: proc(h:^Hits) {append((&h.items),1)}
@(step="fixed") ref_guard :: proc(h:^Hits,t:Ref(Time)) {if t.ptr.resimulating {return};apply(h)}
snapshot :: proc(value:Hits) {}
@(step="fixed") value :: proc(h:^Hits) {snapshot(h^)}
@(step="fixed") set :: proc(h:^Hits) {h.items[0]=7}
@(step="fixed") named :: proc(h:^Hits) {apply(out=h)}
S :: struct {h:^Hits,other:int}
@(step="fixed") alias_write :: proc(host:^Hits) {g:=host;g.count=1}
@(step="fixed") pointer_write :: proc(h:^Hits) {x:=&h.count;x^=1}
@(step="fixed") range_write :: proc(h:^Hits) {for &x in h.items {x+=1}}
@(step="fixed") slice_write :: proc(h:^Hits) {for &x in h.items[:] {x=1}}
@(step="fixed") field_call :: proc(host:^Hits) {s:=S{h=host};apply(s.h)}
@(step="fixed") struct_call :: proc(h:^Hits) {s:=S{h=h};forward_s(&s)}
@(step="fixed") literal_call :: proc(h:^Hits) {forward_s(&S{h=h})}
forward_s :: proc(s:^S) {s.h.count=1}
@(step="fixed") alias_guard :: proc(h:^Hits,t:Time) {x:=h;update(x,t)}
@(step="fixed") local_only :: proc(h:^Hits) {
    s:=S{h=h}
    s.other=1
    copy:=h^
    copy.count+=1
    {x:=h;s.other=x.count}
    x:=&copy
    x.count=0
}
again :: proc(h:^Hits,t:Time) {
    if h.count>0 {again(h,t)}
    h.count=0
}
@(step="fixed") recursive_write :: proc(h:^Hits,t:Time) {again(h,t)}
walk :: proc(h:^Hits,t:Time) {
    if h.count>0 {walk(h,t)}
    if !t.resimulating {apply(h)}
}
@(step="fixed") recursive_guard :: proc(h:^Hits,t:Time) {walk(h,t)}
@(step="fixed") branch :: proc(h:^Hits,t:Time) {
    if t.resimulating && h.count>0 {return}
    h.count=0
}
@(step="frame") show :: proc(h:^Hits) {h.count+=1}
@(step="fixed") skip :: proc(h:^Hits,clock:Time) {if clock.resimulating {return};h.count+=1}
@(step="fixed") count :: proc(h:^Hits,time:Time) {if !time.resimulating {h.count+=1}}
@(step="fixed") read :: proc(h:Ref(Hits)) {}
@(step="fixed") leak :: proc(h:^Hits,time:Time) {
    // if time.resimulating {return}
    h.count+=1
}
`
    testing.expect_value(t,os.write_entire_file(core_file,guarded),nil)
    output=world_generate(&p,context.temp_allocator)
    testing.expectf(t,len(output.errors)==0,"%v",output.errors)
    bad:=[]string{"leak","pass","grow","set","named","branch","bundle",
        "alias_write","pointer_write","range_write","slice_write","field_call","struct_call",
        "literal_call","recursive_write"}
    testing.expectf(t,len(output.rollback)==len(bad),"%v",output.rollback)
    for name in bad {
        testing.expectf(t,errors_have(output.rollback,name,"Hits","time.resimulating"),"%s in %v",name,output.rollback)
    }
    testing.expect_value(t,os.write_entire_file(core_file,`package core
@(component) Bag :: struct {items:[dynamic]int}
Cell :: struct {items:[dynamic]int}
Cells :: [4]Cell
@(component) Pack :: struct {contents:Cells}
@(component) Slots :: struct {outer:struct {inner:struct {keys:[]u32}}}
Index :: map[int]int
Box :: struct($T:typeid) {value:T}
@(component) Boxed :: struct {value:Box([]u8)}
@(component,life="save") Saved :: struct {by_id:Index}
@(component) Rows :: struct {count:int,items:[4]int}
@(component,life="saved") Unneeded :: struct {}
@(storage,life="save") Storage :: struct {}
@(storage,life="host",replay_driver) Global :: struct {}
@(storage,life="host",shared,replay_driver) Shared :: struct {}
@(storage,life="host",replay_driver="cache") Private :: struct {}
@(storage) Pool :: struct {items:[dynamic]int}
`),nil)
    output=world_generate(&p,context.temp_allocator)
    invalid:=[][2]string{
        {"Bag.items","[dynamic]"},{"Pack.contents.items","[dynamic]"},{"Slots.outer.inner.keys","slice"},
        {"Boxed.value","slice"},{"Saved.by_id","map"},{"Unneeded","has life"},{"Storage","has life"},
        {"Global","world_host"},{"Shared","world_host"},{"Private","shared"},
    }
    testing.expectf(t,len(output.errors)==len(invalid),"%v",output.errors)
    for item in invalid {testing.expectf(t,errors_have(output.errors,item[0],item[1]),"%v in %v",item,output.errors)}
}
