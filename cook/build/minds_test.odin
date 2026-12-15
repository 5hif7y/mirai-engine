package build

import "core:strings"
import "core:testing"
import "mirai:std/base"

@(test)
callbacks_are_package_procedures_and_only_the_step_is_bound :: proc(t:^testing.T) {
    for attribute in strings.split(CUSTOM_ATTRIBUTES,",",context.temp_allocator) {
        switch attribute {
        case "host","by_world","keep","persist","transient","setting","save","derived",
             "mind","act","require","with","copy","copy_kept","swap","diff","free","reset","save_prepare":
            testing.expectf(t,false,"%s is not a world attribute",attribute)
        }
    }
    folder:=base.test_folder(t,"minds")
    if folder=="" {return}
    p,ok:=contracts_project(t,folder,`package core
@(storage,life="keep") Network :: struct {role:u8}
@(component,shared) Mind_Agent :: struct {state:u8}
@(params) Mind_World :: struct {agents:^Table(Mind_Agent)}
`,`package game
import "mirai:core"
import "mirai:std/ai"
@(params) Guard_World :: struct {world:core.Mind_World}
Guard_Act :: enum u8 {Patrol}
guard_propose :: proc(t:^ai.Think(Guard_Act)) {ai.propose(t,.Patrol,1)}
guard_patrol :: proc(a:^ai.Act(Guard_Act)) -> ai.Status {return .Success}
@(step="fixed",server)
guard_think :: proc(params:Guard_World) {
    w:=params
    acts:=[Guard_Act]proc(a:^ai.Act(Guard_Act)) -> ai.Status{.Patrol=guard_patrol}
    core.minds_run(&w,"guard",&acts,guard_propose)
}
`)
    if !ok {return}
    out:=world_generate(&p,context.temp_allocator)
    if !testing.expectf(t,len(out.errors)==0,"%v",out.errors) {return}
    for text in ([]string{out.game_world,out.editor_world}) {
        testing.expect(t,strings.contains(text,"if w.network.role==.Client {return}"))
        testing.expect(t,strings.contains(text,"p_game.guard_think(p_game.Guard_World{world=p_core.Mind_World{agents=&w.mind_agent}})"))
        testing.expect(t,strings.contains(text,"p_core.table_settle(&w.mind_agent,&w.entities)"))
        testing.expect(t,strings.contains(step_written(text,"guard_think"),"call=call_guard_think"))
        for name in ([]string{"gen_ai","minds_run","guard_propose","guard_patrol"}) {
            testing.expectf(t,!strings.contains(text,name),"world generation bound %s",name)
        }
    }
}
