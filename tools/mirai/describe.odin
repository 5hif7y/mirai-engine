package main

import "core:fmt"
import "core:strings"
import "mirai:cook/build"
import "mirai:editor/api"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:std/subprocess"

// mirai rpc describe without an open editor: the import program of the engine
// registers the methods of the project as its editor would, over the library
// of the project (built first when it is not current), and answers
// engine.describe, or a search by words (editor.describe_command).

describe_live :: proc(connection:Connection,offline:bool) -> bool {
    return !offline && connection_editor(connection).port!=0
}

describe_call :: proc(connection:Connection,params:string) -> (result:string,err:api.Error,called:bool) {
    if !describe_live(connection,false) {return describe_offline(connection,{"--params",params})}
    return describe_rpc(connection,params)
}

@(private="file")
describe_rpc :: proc(connection:Connection,params:string) -> (result:string,err:api.Error,called:bool) {
    // If the session closed after discovery, never start another one just to read its index.
    target:=connection
    target.named=false
    return rpc_call_waiting(target,"engine.describe",params,1)
}

// What the import program answers of the project of connection, with no
// editor; err says why it could not.
describe_offline :: proc(connection:Connection,args:[]string) -> (result:string,err:api.Error,called:bool) {
    owner:=project_of(connection.project if connection.project!="" else ".")
    if owner=="" {return "",{api.UNREACHABLE,"no project is named (--project) nor holds the current folder: describe reads the methods of a project",""},false}
    mode:=build.engine_mode_resolve(connection.root,.Dev)
    if code,_,_:=build_project(connection.root,.Editor,{owner},mode,library_only=true);code!=0 {
        return "",{api.UNREACHABLE,fmt.tprintf("the library of %s did not build, and describe reads its methods from it: what the build said is above",owner),""},false
    }
    command:=make([dynamic]string,context.temp_allocator)
    append(&command,build.engine_paths(connection.root,mode,context.temp_allocator).import_program,"describe","--project",owner,"--engine",connection.root)
    append(&command,..args)
    state,stdout,stderr,error:=subprocess.exec({command=command[:]},context.allocator)
    if error!=nil || state.exit_code!=0 {
        // What engine.describe refused, as an editor would have answered it.
        refused:struct {error:struct {code:int,message:string}}
        if serial.text_decode(strings.trim_space(string(stderr)),&refused,context.temp_allocator,skip_unknown=true)=="" && refused.error.code!=0 {
            return "",{refused.error.code,refused.error.message,""},false
        }
        return "",{api.SERVER_ERROR,fmt.tprintf("describe with no editor failed: %s",strings.trim_space(string(stderr))),""},false
    }
    return string(stdout),{},true
}

// Search the live index with the same word ranking as offline describe.
describe_search_text :: proc(listing,query:string) -> string {
    d:=rpc_describe_read(listing)
    methods:=make([dynamic]api.Method,context.temp_allocator)
    for &brief in d.core {
        append(&methods,api.Method{name=base.text_get(brief.name[:]),summary=base.text_get(brief.summary[:]),flags={.Core}})
    }
    for &group in d.others {
        for name in strings.fields(base.text_get(group.methods[:]),context.temp_allocator) {
            append(&methods,api.Method{name=name,plugin=base.text_get(group.plugin[:])})
        }
    }
    index:=api.Server{methods=methods[:],method_count=len(methods)}
    b:=strings.builder_make(context.temp_allocator)
    for method in api.methods_doing(&index,query,12,context.temp_allocator) {
        if method.summary!="" {fmt.sbprintfln(&b,"  %s: %s",method.name,method.summary)}
        else {fmt.sbprintfln(&b,"  %s (%s)",method.name,method.plugin)}
    }
    words:=strings.fields(strings.to_lower(query,context.temp_allocator),context.temp_allocator)
    for active in ([]bool{true,false}) {
        for &name in (active?d.active_plugins:d.other_plugins) {
            plugin:=base.text_get(name[:])
            lower:=strings.to_lower(plugin,context.temp_allocator)
            for word in words {
                if strings.contains(lower,word) {
                    fmt.sbprintfln(&b,"  %s (%s plugin)",plugin,active?"active":"inactive")
                    break
                }
            }
        }
    }
    return strings.to_string(b)
}

describe_search :: proc(connection:Connection,words:[]string) -> int {
    args:=make([dynamic]string,context.temp_allocator)
    append(&args,"--search")
    offline:=false
    for word in words {
        if word=="--offline" {offline=true;continue}
        append(&args,word)
    }
    if len(args)==1 {
        fmt.eprintln("mirai rpc describe --search: give words of what you look for, as spawn enemy")
        return 2
    }
    if describe_live(connection,offline) {
        listing,err,called:=describe_rpc(connection,"{}")
        if !called {return rpc_fail(err)}
        query:=strings.join(args[1:]," ",context.temp_allocator)
        text:=describe_search_text(listing,query)
        if text=="" {
            fmt.eprintfln("No live methods match %q. Use describe --search %s --offline to search project types and presets too.",query,query)
            return 1
        }
        fmt.print(text)
        return 0
    }
    text,err,called:=describe_offline(connection,args[:])
    if !called {return rpc_fail(err)}
    fmt.print(text)
    return 0
}
