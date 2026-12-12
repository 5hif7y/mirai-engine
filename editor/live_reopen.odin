package editor

import "core:fmt"
import "core:log"
import "core:mem"
import "core:sync"
import "core:time"
import vcs "mirai:kai"
import "mirai:kai/remote"
import "mirai:std/base"
import "mirai:store"

// One build restart only. Public identifiers bind the new offer to this
// project and device. Kai issues new introductions and the transport new keys.
@(private)
Live_Reopen :: struct #packed {
    org:vcs.Org_Id,
    repo:vcs.Repo_Id,
    device:vcs.Key,
    code:store.Hash,
    name:[COLLAB_NAME_BYTES]u8,
    port:u16le,
}

@(private)
live_reopen_read :: proc(r:^Live_Reopen,text:string) -> bool {
    return vcs.hex_parse(text,mem.ptr_to_bytes(r)) && r.org!={} && r.repo!={} &&
           r.device!={} && r.code!={} && r.port!=0 && r.name[len(r.name)-1]==0
}

@(private)
live_reopen_matches :: proc(r:Live_Reopen,link:remote.Link,device:vcs.Key,code:store.Hash) -> bool {
    return r.org==link.org && r.repo==link.repo && r.device==device && r.code==code
}

@(private)
live_reopening :: proc(c:^Collab) -> bool {
    return c.asked.role==.Host && c.asked.reopen.device!={}
}

@(private)
live_reopen_pass :: proc(s:^Session,extra:[]string,command:^[dynamic]string) -> bool {
    if len(extra)!=1 || extra[0]!="--built" || !collab_hosting(s) {return false}
    st:=collab_state(s)
    sync.mutex_lock(&st.link.lock)
    open:=st.link.step==.Open && st.link.writes
    sync.mutex_unlock(&st.link.lock)
    if !open || st.host_key=={} || st.port<=0 || st.port>65535 {return false}
    code,ok:=live_code_hash(s.project_root)
    if !ok || code_fingerprint(s.project_root)!=s.build.started_sources {
        log.warn("The sources changed during the build. Build again before sharing.")
        return false
    }
    r:=Live_Reopen{
        org=st.org,repo=st.repo,device=st.host_key,code=code,
        port=u16le(st.port),
    }
    c:=collab_of(s)
    copy(r.name[:],c.name[:c.name_length])
    buffer,e:=make([]u8,2*size_of(r),context.temp_allocator)
    if e!=nil || reserve(command,len(command^)+2)!=nil {return false}
    append(command,"--resume-live",vcs.hex_text(mem.ptr_to_bytes(&r),buffer))
    return true
}

@(private)
live_reopen_failed :: proc(s:^Session,why:string) {
    message:=fmt.tprintf("The live session could not reopen. %s",why)
    base.text_set(collab_of(s).failure[:],message)
    log.error(message)
    notify(s,message)
}

LIVE_REOPEN_WAIT :: 90*time.Second

// The old session can still be listed when its final datagrams arrive.
// A build can restart the editor without changing the project's revision.
@(private)
live_reopened :: proc(list:[]remote.Live_Session,previous:^Live_Open) -> bool {
    fresh:=false
    for x in list {
        if x.repo!=previous.link.repo || x.host!=previous.host {continue}
        if x.dh==previous.session || x.dh=={} {return false}
        fresh=true
    }
    return fresh
}

@(private)
live_reopen_wait :: proc(link:^Collab_Link,se:^remote.Session) -> (list:[]remote.Live_Session,why:string) {
    previous:=link.previous
    if previous==nil || previous.session=={} || previous.host!=link.prepare.host ||
       previous.link.org!=link.org || previous.link.repo!=link.repo {
        return nil,"The previous session is unknown. Join again."
    }
    TIMEOUT :: "The host did not reopen the session in time. Join again."
    REVOKED :: "The host or this device lost access to the live session."
    budget :: proc(se:^remote.Session,started:time.Tick) -> bool {
        left:=LIVE_REOPEN_WAIT-time.tick_since(started)
        se.patience=min(left,remote.REQUEST_SECONDS*time.Second)
        return left>0
    }
    patience:=se.patience
    defer se.patience=patience
    started:=link.prepare.started
    if !budget(se,started) {return nil,TIMEOUT}
    if e:=remote.watch(se,link.org);e!=.None {return nil,remote.session_why(se,e)}
    for !sync.atomic_load(&link.stop) {
        free_all(context.temp_allocator)
        if !budget(se,started) {return nil,TIMEOUT}
        // Presence is authoritative for both members. Org_Read hides the
        // host's per-repository grants from guests who aren't admins.
        peers,e:=remote.presence(se,link.org,link.repo)
        if e==.Unauthorized {return nil,REVOKED}
        if e!=.None {return nil,remote.session_why(se,e)}
        member:=false
        for p in peers {if p.key==previous.host {member=true;break}}
        if !member {return nil,REVOKED}
        if !budget(se,started) {return nil,TIMEOUT}
        list,e=remote.live_list(se,link.org,link.repo)
        if e!=.None {return nil,remote.session_why(se,e)}
        if !budget(se,started) {return nil,TIMEOUT}
        if live_reopened(list,previous) {return list,""}
        for {
            event,e:=remote.event_wait(se,min(se.patience,time.Second))
            if e!=.None {return nil,remote.session_why(se,e)}
            if !budget(se,started) {return nil,TIMEOUT}
            if event.kind==.None || event.lost || event.kind==.Org ||
               event.kind==.Sessions && event.repo==link.repo {break}
        }
    }
    return nil,"The live join was cancelled."
}
