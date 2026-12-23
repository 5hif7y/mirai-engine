package main

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:time"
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
        // Checking that the engine and the library are current reads every source: over two seconds.
        // While no file of theirs changed, the last check that found them so stands.
        stamp:=project.path(project.folder_path(p.root,.Generated,context.temp_allocator),"build","describe.stamp",allocator=context.temp_allocator)
        key,found:=describe_key(&p,connection.root,paths.folder)
        if !found || !describe_stamped(stamp,key) {
            if code,_,_:=build_project(connection.root,.Editor,{owner},mode,library_only=true);code!=0 {
                append(&target.command,"--sources")
            } else if after,ok:=describe_key(&p,connection.root,paths.folder);found && ok && after==key {
                // It built nothing, and no source changed while it looked.
                _=serial.file_write_atomic(stamp,mem.ptr_to_bytes(&key))
            }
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

// What says that a check of the engine and of the editor library of p would find what the last one
// found: the paths, sizes and times of the files of the engine and of the project, of their
// libraries, of the tools and of the compiler. Not found when a folder cannot be read.
@(private)
describe_key :: proc(p:^project.Project,root,binaries:string) -> (key:u64,ok:bool) {
    context.allocator=context.temp_allocator
    tree :: proc(key:^u64,folder:string,deep:bool) -> bool {
        entries,error:=base.folder_list(folder,context.temp_allocator)
        if error!=nil {return false}
        slice.sort_by(entries,proc(a,b:base.Folder_Entry) -> bool {return a.name<b.name})
        for e in entries {
            // The time of a folder moves with what it holds, hidden or not: its files say what changed.
            if e.kind==.Other || deep && base.name_hidden(e.name) {continue}
            key^=base.name_hash(e.name,key^)
            if e.kind==.File {key^=base.hash_mix(base.hash_mix(key^,e.size),u64(e.modified))}
            if e.kind==.Folder && deep && !tree(key,project.path(folder,e.name),true) {return false}
        }
        return true
    }
    key=base.name_hash(p.root,base.name_hash(root))
    if !tree(&key,root,true) || !tree(&key,p.root,true) {return 0,false}
    for folder in ([]string{binaries,project.folder_path(p.root,.Generated)}) {
        if !tree(&key,folder,false) {return 0,false}
    }
    if deps:=project.path(root,".deps");base.is_folder(deps) && !tree(&key,deps,false) {return 0,false}
    compiler,found:=build.compiler_find(root)
    if !found {return 0,false}
    state,error:=base.file_state(compiler)
    key=base.hash_mix(base.name_hash(compiler,key),u64(time.to_unix_nanoseconds(state.modified)))
    return key,error==nil
}

@(private)
describe_stamped :: proc(path:string,key:u64) -> bool {
    data,error:=serial.file_read(path,context.temp_allocator)
    key:=key
    return error==.None && slice.equal(data,mem.ptr_to_bytes(&key))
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
