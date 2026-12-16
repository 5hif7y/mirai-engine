package main

import "core:fmt"
import "core:strings"
import "mirai:cook/build"
import "mirai:editor/api"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:std/subprocess"

// A lookup can read the method index before asking for the matching schemas.
// Prepare the offline command once, even when the project fails to compile.
Describe_Target :: struct {
    connection:Connection,
    offline:bool,
    command:[dynamic]string,
    notice:string,
}

describe_live :: proc(connection:Connection,offline:bool) -> bool {
    return !offline && connection_editor(connection).port!=0
}

describe_call :: proc(target:^Describe_Target,params:string) ->
    (result:string,err:api.Error,called:bool) {
    connection:=target.connection
    if len(target.command)==0 {
        if describe_live(connection,target.offline) {
            // Never start an editor if the session closed after discovery.
            connection.named=false
            return rpc_call_waiting(connection,"engine.describe",params,1)
        }
        owner:=project_of(connection.project if connection.project!="" else ".")
        if owner=="" {return "",{api.UNREACHABLE,"describe needs a project (--project)",""},false}
        p,problem:=project.open(owner,connection.root,context.temp_allocator)
        if problem.code!=.None {
            return "",{api.UNREACHABLE,project_error_text(owner,problem),""},false
        }
        mode:=build.engine_mode_resolve(connection.root,.Dev)
        paths:=build.project_engine(&p,mode,context.temp_allocator)
        target.command.allocator=context.temp_allocator
        append(&target.command,paths.import_program,"describe","--project",owner,
               "--engine",connection.root)
        if code,_,_:=build_project(connection.root,.Editor,{owner},mode,library_only=true);code!=0 {
            append(&target.command,"--sources")
        }
    }
    n:=len(target.command)
    append(&target.command,"--params",params)
    defer resize(&target.command,n)
    state,stdout,stderr,error:=subprocess.exec({command=target.command[:]},context.temp_allocator)
    message:=strings.trim_space(string(stderr))
    if error!=nil || state.exit_code!=0 {
        refused:struct {error:struct {code:int,message:string}}
        last:=message[strings.last_index_byte(message,'\n')+1:]
        if serial.text_decode(last,&refused,context.temp_allocator,skip_unknown=true)=="" &&
           refused.error.code!=0 {
            return "",{refused.error.code,refused.error.message,""},false
        }
        return "",{api.SERVER_ERROR,fmt.tprintf("offline describe failed (%v): %s",error,message),""},false
    }
    if message!="" && message!=target.notice {fmt.eprintln(message);target.notice=message}
    return string(stdout),{},true
}

describe_search_text :: proc(listing:string) -> string {
    d:=rpc_describe_read(listing)
    b:=strings.builder_make(context.temp_allocator)
    for &method in d.methods {
        fmt.sbprintfln(&b,"  %s: %s",base.text_get(method.name[:]),base.text_get(method.summary[:]))
    }
    strings.write_string(&b,d.related)
    return strings.to_string(b)
}

describe_search :: proc(target:^Describe_Target,words:[]string) -> int {
    query:=strings.trim_space(strings.join(words," ",context.temp_allocator))
    if query=="" {
        fmt.eprintln("mirai rpc describe --search: give words of what you look for, as spawn enemy")
        return 2
    }
    params:=fmt.tprintf(`{{"search":%s}}`,serial.text_quote(query))
    listing,err,called:=describe_call(target,params)
    if !called {return rpc_fail(err)}
    text:=describe_search_text(listing)
    if text=="" {
        fmt.eprintfln("No matches for %q. Try mirai docs --search.",query)
        return 1
    }
    fmt.print(text)
    return 0
}
