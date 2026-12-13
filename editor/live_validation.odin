package editor

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "mirai:asset"
import vcs "mirai:kai"
import "mirai:std/serial"
import "mirai:store"

LIVE_CHANGED :: "it changed since the task started"

// A conflict never writes markers to the host. Replace the proposal only
// when every file merged. Both the compiler and the installer use these bytes.
@(private)
live_rebase :: proc(s:^Session,st:^Collab_State,p:^Live_Proposal) -> string {
    changes:=slice.clone(p.files,context.temp_allocator)
    merged:=false
    for &f in changes {
        old,why:=live_stale(s,.Code,f)
        defer delete(old)
        if why=="" {continue}
        if why!=LIVE_CHANGED || len(f.base_data)==0 {return fmt.tprintf("%s: %s",f.path,why)}
        input:=vcs.Driver_Input{path=f.path,has_base=true,base=f.base_data,ours=old,theirs=f.data}
        out:=make([dynamic]u8,context.temp_allocator)
        if vcs.drivers_merge(nil,&input,&out)!=.Resolved {
            return fmt.tprintf("Conflicting edits in %s. The host project is unchanged.",f.path)
        }
        f.before,f.base_data,f.data=store.address_of_bytes(old),slice.clone(old,context.temp_allocator),out[:]
        merged=true
    }
    if !merged {return ""}
    bytes,why:=live_encode(s,p.their,p.kind,changes)
    if why!="" {return why}
    defer delete(bytes)
    if len(bytes)-len(p.message)>LIVE_HELD_BYTES-st.live.held {return "The combined proposal is too large"}
    next,problem:=live_parse(s,bytes)
    if problem!="" {return problem}
    st.live.held+=len(next.message)-len(p.message)
    delete(p.message)
    delete(p.files)
    p.message,p.files=next.message,next.files
    return ""
}

// One candidate at a time. Imports never block the code queue. The writer
// may be reconnecting to the previous build when this one reaches the front.
// A restart that a waiting API call holds back still loads the candidate.
@(private)
live_validation_poll :: proc(s:^Session,st:^Collab_State) {
    if st.built_late || len(st.live.pending)==0 || s.build==nil || s.build.phase==.Running || build_busy(s.build) || s.build.reload {return}
    if st.build_pending {
        calls:=api_state(s)
        if .Restart not_in s.requests && (calls==nil || !calls.restart) {
            live_activation_end(s,st,"The host could not load the checked build")
        }
        return
    }
    for &p,i in st.live.pending {
        if p.kind!=.Code {continue}
        if p.work!=nil && !live_work_poll(p.work) {return}
        if live_author(st,&p)<0 {
            now:=collab_now(st)
            if p.away_until==0 {p.away_until=now+COLLAB_ASKED_WAIT}
            if now>=p.away_until {live_resolve(s,st,i,"The author left or lost write access")}
            return
        }
        p.away_until=0
        if p.work!=nil {
            if p.work.problem!="" {live_resolve(s,st,i,p.work.problem);return}
            p.checked,p.validation=p.work.checked,.Passed
            live_work_destroy(p.work)
            p.work=nil
        }
        if p.validation==.Unchecked {
            if why:=live_validate(s,st,&p);why!="" {live_resolve(s,st,i,why)}
            return
        }
        if playing(s) || import_busy(s)!="" || kai_job_holds_project(s) || !kai_files_settled(s) {return}
        if why:=live_install(s,&p);why!="" {live_resolve(s,st,i,why);return}
        if !build_start(s) {live_activation_end(s,st,"The host build could not start")}
        return
    }
}

@(private)
live_validate :: proc(s:^Session,st:^Collab_State,p:^Live_Proposal) -> string {
    if why:=live_rebase(s,st,p);why!="" {return why}
    if why:=live_check(s,p);why!="" {return why}
    w,why:=live_work_create(s,st)
    if why!="" {return why}
    defer if p.work==nil {live_work_destroy(w)}
    context.allocator=runtime.heap_allocator()
    for f in p.files {
        append(&w.overlay,vcs.Overlay_File{path=strings.clone(f.path),data=slice.clone(f.data)})
    }
    if !live_work_start(w,.Validate) {return "Cannot start the project check"}
    p.work,p.validation=w,.Checking
    return ""
}

// Recheck the complete candidate immediately before any write. A second
// writer might have changed an unrelated file while the tests were running.
@(private)
live_install :: proc(s:^Session,p:^Live_Proposal) -> string {
    st:=collab_state(s)
    if live_author(st,p)<0 {return "its author is no longer in the session with write access"}
    before:=make([][]u8,len(p.files))
    defer if p.previous==nil {
        for data in before {delete(data)}
        delete(before)
    }
    if why:=live_check(s,p,before=before);why!="" {return why}
    if p.kind==.Code {
        if p.validation!=.Passed {return "The combined code has not passed verification"}
        if hash,ok:=live_code_hash(s.project_root,p.files);!ok || hash!=p.checked {
            return "The host sources changed during verification"
        }
    }
    if why:=live_apply(s,p,before);why!="" {return why}
    if p.kind==.Code {
        p.previous,p.validation,st.build_pending=before,.Loading,true
    }
    return ""
}

// The revision guests build must already credit the writer. Only a successful
// snapshot can finish activation, even when loading requires another process.
@(private)
live_build_revision :: proc(s:^Session,st:^Collab_State) -> (vcs.Revision,Collab_Error) {
    if st.build_pending {
        for &p in st.live.pending {
            if p.validation==.Loading && !p.local {kai_coauthor(s,p.key)}
        }
    }
    return collab_revision(s)
}

// Keep the old bytes through activation. A failed reload must not undo an
// unrelated edit made from outside the editor during the final build.
@(private)
live_activation_end :: proc(s:^Session,st:^Collab_State,why:string) {
    st.build_pending=false
    problem:=why
    for &p,i in st.live.pending {
        if p.validation!=.Loading {continue}
        if why!="" {
            for f,j in p.files {
                now,changed:=live_stale(s,.Code,Live_Change{path=f.path,before=store.address_of_bytes(f.data)})
                delete(now)
                if changed!="" || !live_apply_file(s,.Code,f.path,p.previous[j],f.before=={}) {
                    problem=fmt.tprintf("%s. Could not restore %s",problem,f.path)
                }
            }
        }
        live_resolve(s,st,i,problem)
        return
    }
}

@(private)
live_apply_file :: proc(s:^Session,kind:Live_Kind,path:string,data:[]u8,remove:bool) -> bool {
    root,relative:=live_place(s,kind,path)
    if root==s.assets_root {
        r:=files_registry(s)
        return r!=nil && file_set(s,asset.registry_file_path(r,relative,context.temp_allocator),data,remove)
    }
    target:=fmt.tprintf("%s/%s",root,relative)
    folder:=target[:strings.last_index_byte(target,'/')]
    if !remove && !os.is_dir(folder) && os.make_directory_all(folder)!=nil {return false}
    if _,why:=live_target(root,relative);why!="" {return false}
    if remove {return os.remove(target)==nil}
    return serial.file_write_atomic(target,data)==.None
}

@(private)
live_apply :: proc(s:^Session,p:^Live_Proposal,before:[][]u8) -> (why:string) {
    written:=0
    defer if why!="" {
        for i:=written-1;i>=0;i-=1 {
            f:=p.files[i]
            if !live_apply_file(s,p.kind,f.path,before[i],f.before=={}) {
                why=fmt.tprintf("%s. Could not restore %s",why,f.path)
            }
        }
    }
    for f in p.files {
        if !live_apply_file(s,p.kind,f.path,f.data,false) {
            return fmt.tprintf("Could not write %s",f.path)
        }
        written+=1
    }
    return ""
}
