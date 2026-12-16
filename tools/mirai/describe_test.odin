package main

import "core:os"
import "core:strings"
import "core:testing"
import "mirai:cook/build"
import "mirai:editor/api"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:std/subprocess"

@(test)
describe_search_prints_the_full_live_matches :: proc(t:^testing.T) {
    summary:=strings.repeat("Detail. ",20,context.temp_allocator)
    listing:=strings.concatenate({
        `{"server":{"name":"mirai","version":"1"},"methods":[`,
        `{"name":"play.audit","plugin":"playtest","summary":`,serial.text_quote(summary),
        `},{"name":"scene.inspect","plugin":"editor","summary":"Reads the scene."}]}`,
    },context.temp_allocator)
    testing.expect_value(t,describe_search_text(listing),strings.concatenate({
        "  play.audit: ",summary,"\n  scene.inspect: Reads the scene.\n",
    },context.temp_allocator))
    testing.expect_value(t,describe_search_text(`{"methods":[]}`),"")
}

@(test)
describe_prefers_a_running_editor_or_explicit_port_unless_offline :: proc(t:^testing.T) {
    root:=base.test_folder(t,"describe-route")
    if root=="" {return}
    connection:=Connection{project=root,named=true}
    testing.expect(t,!describe_live(connection,false))
    testing.expect(t,describe_live({port=8000},false))
    testing.expect(t,!describe_live({port=8000},true))
    folder:=project.path(root,".mirai",allocator=context.temp_allocator)
    if !testing.expect(t,os.make_directory_all(folder)==nil) {return}
    file:=api.Port_File{project=root,pid=os.get_pid(),port=8000}
    data,encoded:=serial.text_encode(file,.Line,context.temp_allocator)
    path:=project.path(folder,api.PORT_FILE,allocator=context.temp_allocator)
    if !testing.expect(t,encoded && os.write_entire_file(path,data)==nil) {return}
    testing.expect(t,describe_live(connection,false))
    testing.expect(t,!describe_live(connection,true))
}

@(test)
describe_keeps_the_editor_index_and_public_helpers_when_game_build_fails :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    root:=base.test_folder(t,"describe-broken")
    if root=="" {return}
    game:=project.path(root,"game")
    if !testing.expect(t,os.make_directory_all(game)==nil) {return}
    manifest:=`{"name":"Discovery","plugins":["physics"]}`
    if !testing.expect(t,os.write_entire_file(project.path(root,"project.mirai"),manifest)==nil) {return}
    if !testing.expect(t,os.write_entire_file(project.path(game,"score.odin"),`package game
@(component) Score :: struct {points:i32}
score_reset :: proc(s:^Score) {s.points=0}
@(private) score_private :: proc(s:^Score) {}
`)==nil) {return}
    engine:=project.path_absolute(#directory+"../..")
    cli:=project.path(engine,"bin","mirai"+project.EXECUTABLE_SUFFIX)
    for row in ([]struct {broken,query,want:string}{
        {"bad :: proc( {","Transform","core.place :: proc("},
        {"bad :: proc() {missing()}","Mover","scene.signal :: proc("},
        {"bad :: proc( {","Transform","physics.move_kinematic :: proc("},
        {"bad :: proc( {","Score","game.score_reset :: proc("},
        {"bad :: proc( {","scene.write","example: mirai rpc scene.write"},
    }) {
        file:=project.path(game,"broken.odin")
        if !testing.expect(t,os.write_entire_file(file,strings.concatenate({"package game\n",row.broken}))==nil) {return}
        state,out,err,problem:=subprocess.exec({working_dir=engine,
            command={cli,"rpc","describe",row.query,"--project",root,"--offline"}},context.allocator)
        testing.expectf(t,problem==nil && state.exit_code==0 &&
            strings.contains(string(err),"project library unavailable") &&
            strings.contains(string(out),row.want) && !strings.contains(string(out),"score_private"),
            "%s: %v %d %s %s",row.query,problem,state.exit_code,string(err),string(out))
    }

    // The offline helper is the program built for the lookups above.
    p,error:=project.open(root,engine,context.temp_allocator)
    if !testing.expect(t,error.code==.None) {return}
    paths:=build.project_engine(&p,.Dev,context.temp_allocator)
    state,_,err,problem:=subprocess.exec({working_dir=engine,
        command={paths.import_program,"describe","--unknown"}},context.temp_allocator)
    testing.expectf(t,problem==nil && state.exit_code==2 &&
        strings.contains(string(err),"--unknown") && strings.contains(string(err),"Usage: describe --project"),
        "%v %d %s",problem,state.exit_code,string(err))
}
