package main

import "core:slice"
import "core:strings"
import "mirai:cook/build"
import "mirai:cook/workspace"
import "mirai:project"
import "core:testing"

// mirai ui and mirai scene hand the author program of the engine the project
// and the engine before what the command was given, in its order.
@(test)
the_author_program_is_told_the_project_and_the_engine_it_works_with :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    folder,rest,ok:=author_project_take({"write","hud/hud.ui","--project","games/arena","hud.json"})
    testing.expect(t,ok && folder=="games/arena" && slice.equal(rest,[]string{"write","hud/hud.ui","hud.json"}))
    folder,rest,ok=author_project_take({"check"})
    testing.expect(t,ok && folder=="." && slice.equal(rest,[]string{"check"}))
    _,_,ok=author_project_take({"check","--project"})
    testing.expect(t,!ok,"--project without a folder is a misuse")
    command:=author_command("/m/.mirai/engine/dev/mirai-author","/m","/p","scene",{"read","arena/main.scene","--out","main.json"})
    testing.expect(t,slice.equal(command[:],[]string{"/m/.mirai/engine/dev/mirai-author","--project","/p","--engine","/m","scene","read","arena/main.scene","--out","main.json"}))
}

@(test)
author_reflection_is_limited_to_runtime_checks_and_binding_queries :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    for kind in ([]string{"ui","scene","records","texts"}) {
        for verb in ([]string{"read","write","patch","set","import","create","list"}) {
            testing.expect(t,!workspace.author_runtime(kind,verb))
        }
        testing.expect_value(t,workspace.author_runtime(kind,"check"),kind!="texts")
    }
    testing.expect(t,workspace.author_runtime("ui","paths"))
    testing.expect_value(t,author_library_problem(.Current,"/p",true),"")
    for state in ([]build.Target_State{.Missing,.Stale}) {
        problem:=author_library_problem(state,"/p",true)
        testing.expect(t,strings.contains(problem,`mirai build editor "/p"`),problem)
    }
}

@(test)
author_revision_is_one_explicit_condition_on_a_scene_edit :: proc(t:^testing.T) {
    for verb in ([]string{"write","patch"}) {
        token,dry,rest,ok:=workspace.author_options_take("scene",{verb,"a.scene","--revision","r1","a.json"})
        testing.expect(t,ok && !dry && token=="r1" && slice.equal(rest,[]string{verb,"a.scene","a.json"}))
    }
    token,dry,rest,valid:=workspace.author_options_take("scene",{"patch","--dry-run","a.scene","--revision","r1","-"})
    testing.expect(t,valid && dry && token=="r1" && slice.equal(rest,[]string{"patch","a.scene","-"}))
    for args in ([][]string{
        {"read","--revision","r1"},{"patch","--revision"},{"write","--revision",""},
        {"write","--revision","r1","--revision","r2"},{"patch","--revision","--out"},
        {"write","--dry-run"},{"patch","--dry-run","--dry-run"},
    }) {
        _,_,_,ok:=workspace.author_options_take("scene",args)
        testing.expect(t,!ok)
    }
    _,_,_,ok:=workspace.author_options_take("ui",{"write","--revision","r1"})
    testing.expect(t,!ok)
}

@(test)
author_documents_accept_file_options_in_each_pair :: proc(t:^testing.T) {
    for verb in ([]string{"write","patch"}) {
        for kind in ([]string{"ui","scene","records"}) {
            _,_,args,ok:=workspace.author_options_take(kind,
                {verb,"menu","--file","menu.json","a","-","b","--file","b.json"})
            testing.expect(t,ok && slice.equal(args,[]string{verb,"menu",project.path_absolute("menu.json",context.temp_allocator),
                "a","-","b",project.path_absolute("b.json",context.temp_allocator)}))
        }
    }
    for source in ([]string{` {"nodes":[]}`,`[{"node":"n","set":{"text":"go"}}]`,`{"entities":[]}`,`{"rows":[]}`}) {
        text,read:=workspace.author_document_read(source)
        testing.expect(t,read && string(text)==source)
    }
    for args in ([][]string{
        {"write","a.ui","--file"},{"patch","--file","a.json"},
        {"write","a.ui","--file","--file","a.json"},{"read","a.ui","--file","a.json"},
    }) {
        _,_,_,ok:=workspace.author_options_take("ui",args)
        testing.expectf(t,!ok,"%v",args)
    }
}

@(test)
ui_checks_keep_the_registered_action_source_and_file_selection :: proc(t:^testing.T) {
    for files in ([][]string{nil,{"hud.ui"},{"input.ui","hud.ui"}}) {
        args:=make([dynamic]string,context.temp_allocator)
        append(&args,"check","--project","arena")
        append(&args,..files)
        root,rest,ok:=author_project_take(args[:])
        if !testing.expect(t,ok && root=="arena" && len(rest)>0) {continue}
        testing.expect(t,workspace.author_runtime("ui",rest[0]))
        command:=author_command("mirai-author","engine",root,"ui",rest)
        testing.expect(t,slice.equal(command[1:7],[]string{
            "--project","arena","--engine","engine","ui","check"}))
        testing.expect(t,slice.equal(command[7:],files))
    }
}
