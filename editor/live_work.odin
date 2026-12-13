package editor

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import "mirai:cook/workspace"
import "mirai:editor/api"
import vcs "mirai:kai"
import "mirai:kai/remote"
import "mirai:project"
import "mirai:std/base"
import "mirai:store"

// A turn edits sources on its own base. Validation combines the finished
// changes with a fresh snapshot on the host. Both run off the frame thread.
@(private)
Live_Work :: struct {
    storage:^store.Store,
    source,engine,runs:string,
    previous:vcs.Tree_Export,
    revision:vcs.Revision,
    checked:store.Hash,
    client:u64,
    role:Collab_Role,
    overlay:[dynamic]vcs.Overlay_File,
    gone:[]store.Hash,
    lock:workspace.Lock,
    stage:Live_Stage,
    changes:[dynamic]Live_Change,
    action:Live_Work_Action,
    thread:^thread.Thread,
    done,stop:bool,
    ticket:u64,
    problem:string,
}

@(private)
Live_Work_Action :: enum {Prepare,Build,Finish,Validate}

@(private)
live_work_create :: proc(s:^Session,st:^Collab_State) -> (w:^Live_Work,why:string) {
    if st==nil || st.phase!=.Joined {return nil,COLLAB_NOT_READY}
    if st.role==.Guest && st.role_in_repo<.Writer {return nil,COLLAB_READ_ONLY}
    if live_waiting(s) {return nil,"Wait for this editor to load the host's build"}
    // The running build is pinned for both host and guest. Taking a snapshot
    // of the host's scene here would serialize every open gesture.
    revision:=st.revision
    if revision=={} {return nil,"The session has no revision"}
    context.allocator=runtime.heap_allocator()
    w=new(Live_Work)
    if w==nil {return nil,"Cannot allocate the task workspace"}
    w.storage,w.source,w.engine=&s.store,s.project_root,s.engine_root
    w.previous=live_export_source(s)
    w.runs=strings.clone(engine_folder_here(s))
    w.revision,w.client,w.role=revision,collab_of(s).client,st.role
    if link,ok:=collab_link(s);ok {
        w.gone=slice.clone(remote.obliterated(w.storage,link.org,link.repo))
    }
    return w,""
}

@(private)
live_work_start :: proc(w:^Live_Work,action:Live_Work_Action) -> bool {
    if w.thread!=nil {return false}
    context.allocator=runtime.heap_allocator()
    delete(w.problem)
    w.action,w.done,w.problem=action,false,""
    c:=runtime.default_context()
    c.allocator,c.logger=runtime.heap_allocator(),context.logger
    w.thread=thread.create_and_start_with_poly_data(w,live_work_run,c)
    return w.thread!=nil
}

@(private)
live_work_poll :: proc(w:^Live_Work) -> bool {
    if w.thread==nil {return true}
    if !sync.atomic_load(&w.done) {return false}
    thread.join(w.thread)
    thread.destroy(w.thread)
    w.thread=nil
    return true
}

@(private)
live_work_destroy :: proc(w:^Live_Work) {
    if w==nil {return}
    context.allocator=runtime.heap_allocator()
    sync.atomic_store(&w.stop,true)
    if w.thread!=nil {
        thread.join(w.thread)
        thread.destroy(w.thread)
    }
    vcs.export_free(&w.previous)
    for f in w.overlay {delete(f.path);delete(f.data)}
    delete(w.overlay)
    delete(w.gone)
    delete(w.runs)
    delete(w.problem)
    live_stage_changes_free(&w.changes)
    live_checkout_release(w.stage.folder,&w.lock)
    w.stage.folder=""
    live_stage_close(&w.stage)
    free(w)
}

@(private)
live_work_run :: proc(w:^Live_Work) {
    defer runtime.default_temp_allocator_destroy(&runtime.global_default_temp_allocator_data)
    defer sync.atomic_store(&w.done,true)
    switch w.action {
    case .Prepare,.Validate:
        data,err:=os.user_data_dir(context.temp_allocator)
        if err!=nil || !os.is_absolute_path(data) {w.problem=strings.clone("Cannot locate the task folder");return}
        data,_=strings.replace_all(data,"\\","/",context.temp_allocator)
        root:=live_checkout_new(project.path(data,"Mirai/tasks",allocator=context.temp_allocator),&w.lock)
        if root=="" {w.problem=strings.clone("Cannot create a private task folder");return}
        w.stage.folder=root
        defer vcs.export_free(&w.previous)
        if e:=vcs.workspace_detach(w.storage,w.revision,root,w.overlay[:],w.gone,&w.stop,&w.previous);e!=.None {
            w.problem=fmt.aprintf("Cannot detach the task's revision (%v)",e)
            return
        }
        if w.problem=live_build_seed(w.source,root,&w.stop);w.problem!="" {return}
        if w.action==.Validate {
            w.problem=live_work_verify(w)
        } else if why:=live_stage_index(&w.stage);why!="" {w.problem=strings.clone(why)}
    case .Build:
        w.problem=live_compile(w.stage.folder,w.engine,w.runs,w.storage.root,&w.stop)
    case .Finish:
        live_stage_changes_free(&w.changes)
        skipped,removed:int
        problem:string
        w.changes,skipped,removed,problem=live_stage_changes(&w.stage,live_task_path)
        if problem!="" {w.problem=strings.clone(problem);return}
        if skipped+removed>0 {
            w.problem=strings.clone("Restore removed or unsupported files. Only changes to game/ and editor/ Odin sources can sync.")
            return
        }
        if len(w.changes)>LIVE_CHANGES {w.problem=fmt.aprintf("A task can propose up to %d files",LIVE_CHANGES);return}
        if len(w.changes)>0 {w.problem=live_work_verify(w)}
    }
}

// Never accept a test run that altered the sources it was supposed to verify.
@(private)
live_work_verify :: proc(w:^Live_Work) -> string {
    root:=w.stage.folder
    packages:=make([dynamic]string,context.temp_allocator)
    before,ok:=live_code_hash(root,packages=&packages)
    if !ok {return strings.clone("Cannot read the project sources")}
    if why:=live_compile(root,w.engine,w.runs,w.storage.root,&w.stop);why!="" {return why}
    for folder in packages {
        path:=project.path(root,folder,allocator=context.temp_allocator)
        if why:=live_compile(root,w.engine,w.runs,w.storage.root,&w.stop,test_package=path);why!="" {return why}
    }
    if after,read:=live_code_hash(root);!read || before!=after {
        return strings.clone("The sources changed during verification. Check again.")
    }
    w.checked=before
    return ""
}

// The ordinary editor handlers operate on the shared World. Only the
// source build and the end-of-turn check run in the private directory.
@(private)
live_work_call :: proc(s:^Session,task:^Ai_Task,call:^api.Call) -> bool {
    name:=call.method.name
    if strings.has_prefix(name,"agent.") || name=="chat.note" || name=="memory.search" || name=="memory.read" {return false}
    if strings.has_prefix(name,"kai.") || strings.has_prefix(name,"collab.") && name!="collab.status" ||
        strings.has_prefix(name,"ai.") || name=="engine.shutdown" || name=="editor.show" ||
        name=="scene.open" || name=="asset.delete" || name=="asset.move" || name=="asset.detach" ||
        name=="material.program.edit" || name=="panel.save" || name=="panel.delete" || name=="panel.restore" {
        api.call_fail(call,api.NOT_NOW,"This operation is unavailable in a live task")
        return true
    }
    w:=task.work
    c:=collab_of(s)
    if c==nil || c.client!=w.client || c.state==nil || c.state.role!=w.role || s.live_return {
        api.call_fail(call,api.NOT_NOW,"The live session ended before this task finished")
        return true
    }
    if c.pending!=nil || s.live_next!=nil || c.state.phase!=.Joined && c.state.phase!=.Ended {
        if call.can_wait {call.waits=true} else {api.call_fail(call,api.NOT_NOW,"Wait for the live session to reconnect")}
        return true
    }
    if c.state.phase==.Ended {
        api.call_fail(call,api.NOT_NOW,"The live session ended before this task finished")
        return true
    }
    action:Live_Work_Action
    switch name {
    case "finish":
        action=.Finish
    case "build.start":
        p:=api.call_params(call,Api_Build_Params)
        if target:=base.text_get(p.target[:]);target!="" && target!="editor" || p.out[0]!=0 {
            api.call_fail(call,api.INVALID_PARAMS,"A live task builds only its private editor project")
            return true
        }
        action=.Build
    case:
        return false
    }
    if !call.can_wait {
        api.call_fail(call,api.NOT_NOW,"Run this task operation on its own")
        return true
    }
    if call.kept==0 {
        if w.ticket!=0 && api.kept_waits(call.server,w.ticket) || !live_work_poll(w) {
            call.waits=true
            return true
        }
        if !live_work_start(w,action) {
            api.call_fail(call,api.SERVER_ERROR,"Cannot start the task operation")
            return true
        }
        call.server.ticket+=1
        w.ticket,call.kept=call.server.ticket,call.server.ticket
    }
    if w.ticket!=call.kept || w.action!=action {
        api.call_fail(call,api.NOT_NOW,"The task operation is no longer available")
        return true
    }
    if !live_work_poll(w) {call.waits=true;return true}
    call.server.running.kept,w.ticket=0,0
    if w.problem!="" {
        api.call_fail(call,api.SERVER_ERROR,w.problem)
        return true
    }
    if action==.Finish {return false}
    result:=api.call_result(call,Api_Build_Result)
    result.phase=.Built
    base.text_set(result.target[:],"editor")
    base.text_set(result.message[:],"Private build only. Finish to synchronize checked code.")
    return true
}
