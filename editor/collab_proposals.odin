package editor

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "mirai:asset"
import ka "mirai:cook/kai"
import "mirai:editor/api"
import "mirai:editor/history"
import vcs "mirai:kai"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:store"
import "mirai:ui"

// Imports wait for the host. Code from any writer, including the host,
// goes through the same automatic integration queue.

LIVE_CHANGES :: 64              // files in one proposal
LIVE_PATH_BYTES :: 256
LIVE_PROPOSAL_BYTES :: 64<<20   // the bytes of the files of one proposal
LIVE_MESSAGE_BYTES :: LIVE_PROPOSAL_BYTES+LIVE_CHANGES*(LIVE_PATH_BYTES+64)+64
LIVE_DRAFT_BYTES :: 6+2*size_of(vcs.Revision)+1+len("live/")+64
LIVE_PROPOSALS :: 16            // proposals the host holds waiting
LIVE_PROPOSALS_EACH :: 4        // of them, from one author
LIVE_HELD_BYTES :: 256<<20      // the bytes the host holds waiting
LIVE_SENT :: 16                 // a guest: its last proposals and their answers
LIVE_REASON_BYTES :: 200
LIVE_DIFF_BYTES :: 64<<10       // of one file in Session and collab.proposals
// A marked line needs at least two bytes.
LIVE_DIFF_TEXT :: ka.Detail_Text{rows=LIVE_DIFF_BYTES/2,line=LIVE_DIFF_BYTES,lines=128<<10}

// Unknown is local. The host may have applied a change before disconnecting.
Live_State :: enum u8 {Waiting,Accepted,Rejected,Unknown}
Live_Answer :: enum u8 {Accept,Reject}
Live_Validation :: enum u8 {Unchecked,Checking,Passed,Loading}

@(private)
Live_Proposal :: struct {
    id:int,              // the host's, which the popup and collab.review name
    their:u32,           // the author's, which its answer carries
    kind:Live_Kind,
    key:vcs.Key,         // the author's device key, as the host admitted it
    client:u64,
    name:[COLLAB_NAME_BYTES]u8,
    name_length:int,
    files:[]Live_Change,
    message:[]u8,        // owns the bytes of an import or the fixed code envelope
    draft:Live_Draft,
    code:[dynamic]Live_Change, // owns the verified code diff
    local:bool,
    validation:Live_Validation,
    work:^Live_Work,
    checked:store.Hash, // digest of the host sources the candidate was checked against
    previous:[][]u8, // contents to restore if activating a checked build fails
    away_until:f64, // wait for the same writer across a host build
}

@(private)
Live_Sent :: struct {
    id:u32,
    revision:vcs.Revision,
    kind:Live_Kind,
    files:int,
    state:Live_State,
    reason:[LIVE_REASON_BYTES]u8,
    reason_length:int,
}

// In Collab_State: the host's proposals waiting, a guest's last ones.
@(private)
Live_Proposals :: struct {
    pending:[dynamic]Live_Proposal,
    proposing:^Live_Work,
    bases:[LIVE_SENT]vcs.Revision, // published bases of turns still in flight
    dropping:[LIVE_SENT]^Live_Work,
    accepted:[dynamic]Live_Saved_Proposal,
    preview:Live_Preview,
    held:int,            // bytes of pending
    ids:int,
    using outbox:Live_Outbox,
}

@(private)
Live_Outbox :: struct {
    sent:[LIVE_SENT]Live_Sent,
    sent_count:int,
    sent_ids:u32,
}

@(private)
Live_Preview :: struct {
    id,file:int,
    diff:string,
    problem:[LIVE_PATH_BYTES+LIVE_REASON_BYTES]u8,
    scroll:[2]f32,
}

@(private)
live_proposals_free :: proc(l:^Live_Proposals) {
    live_work_destroy(l.proposing)
    for w in l.dropping {live_work_destroy(w)}
    delete(l.preview.diff)
    for &p in l.pending {live_proposal_free(&p)}
    delete(l.pending)
    delete(l.accepted)
    l^={}
}

@(private)
live_proposal_free :: proc(p:^Live_Proposal) {
    live_work_destroy(p.work)
    for data in p.previous {delete(data)}
    delete(p.previous)
    if p.kind==.Code {live_stage_changes_free(&p.code,runtime.heap_allocator())}
    else {delete(p.files)}
    delete(p.message)
    p^={}
}

// ---------------------------------------------------------------- paths

@(private)
live_has_suffix :: proc(path:string,suffixes:..string) -> bool {
    lower:=strings.to_lower(path,context.temp_allocator)
    for x in suffixes {if strings.has_suffix(lower,x) {return true}}
    return false
}

// The assets folder relative to the project's root, "" when outside it.
@(private)
live_assets_prefix :: proc(s:^Session) -> string {
    root,assets:=s.project_root,s.assets_root
    if root=="" || len(assets)<=len(root)+1 || !strings.has_prefix(assets,root) || assets[len(root)]!='/' {return ""}
    return assets[len(root)+1:]
}

// Apply the same portable names and source roots as the project and the guest stage.
@(private)
live_path_check :: proc(s:^Session,kind:Live_Kind,path:string) -> string {
    if len(path)>LIVE_PATH_BYTES || !live_stage_path_valid(path) {return "invalid project path"}
    prefix:=live_assets_prefix(s)
    inside:=prefix!="" && len(path)>len(prefix)+1 && strings.has_prefix(path,prefix) && path[len(prefix)]=='/'
    code:=live_has_suffix(path,".odin",".slang")
    switch kind {
    case .Code:
        if !live_code_path(path,prefix) {return "only Odin sources under game or editor can sync as code"}
    case .Import:
        if code || !inside {return "an import writes files inside the assets folder, and no code"}
    }
    return ""
}

// The folder a file of kind is relative to, and the file relative to it.
@(private)
live_place :: proc(s:^Session,kind:Live_Kind,path:string) -> (root,relative:string) {
    if kind==.Code {return s.project_root,path}
    return s.assets_root,path[len(live_assets_prefix(s))+1:]
}

// Whether the file at relative under root is there, and why it cannot be
// written: a folder on the way that is a link or a file, or a target that is
// no plain file. Links are never followed.
@(private)
live_target :: proc(root,relative:string) -> (here:bool,why:string) {
    for i in 1..<len(relative) {
        if relative[i]!='/' {continue}
        info,e:=os.lstat(fmt.tprintf("%s/%s",root,relative[:i]),context.temp_allocator)
        if e==.Not_Exist {return false,""}
        if e!=nil {return false,"cannot inspect the source path"}
        if info.type==.Symlink {return false,"a folder on its way is a link"}
        if info.type!=.Directory {return false,"a folder on its way is a file"}
    }
    info,e:=os.lstat(fmt.tprintf("%s/%s",root,relative),context.temp_allocator)
    if e==.Not_Exist {return false,""}
    if e!=nil {return false,"cannot inspect the source path"}
    if info.type!=.Regular {return true,"it is a link or a folder"}
    return true,""
}

// The caller owns the current bytes. A registry edit not flushed yet
// takes precedence over what the disk holds.
@(private)
live_stale :: proc(s:^Session,kind:Live_Kind,f:Live_Change) -> (data:[]u8,why:string) {
    if why=live_path_check(s,kind,f.path);why!="" {return}
    root,relative:=live_place(s,kind,f.path)
    path:=fmt.tprintf("%s/%s",root,relative)
    r:^asset.Registry
    if root==s.assets_root {
        r=files_registry(s)
        if !collab_file_path(r,relative) {return nil,"invalid project asset path"}
        path=asset.registry_file_path(r,relative,context.temp_allocator)
        if path=="" {return nil,"invalid project asset path"}
    } else if _,why=live_target(root,relative);why!="" {return}
    here,read:bool
    data,here,read=history.file_contents(r,path)
    switch {
    case !read: why="it could not be read"
    case f.before=={}: if here {why="it was created since the guest last checked"}
    case !here: why="it was removed since the guest last checked"
    case store.address_of_bytes(data)!=f.before: why=LIVE_CHANGED
    }
    return
}

// Local code goes through the same decoder, limits and verification.
live_submit :: proc(s:^Session,kind:Live_Kind,changes:[]Live_Change,draft:=Live_Draft{}) -> string {
    st:=collab_state(s)
    if st==nil || st.phase!=.Joined {return "there is no live session"}
    if st.role==.Guest && st.role_in_repo<.Writer {return "you only read this repository: the host takes no files from you"}
    if st.role!=.Guest && (st.role!=.Host || kind!=.Code) {return "only a guest proposes imports"}
    id:=st.live.sent_ids+1
    data,why:=live_encode(s,id,kind,changes,draft)
    if why!="" {return why}
    st.live.sent_ids=id
    if st.role==.Host {
        defer delete(data)
        why=live_hold(s,st,0,id,data)
        if why!="" {live_draft_drop(s,st,draft.revision)}
        return why
    }
    if st.live.sent_count==LIVE_SENT {
        copy(st.live.sent[:],st.live.sent[1:])
        st.live.sent_count-=1
    }
    if _,err:=append(&st.peers[0].out,data);err!=nil {
        delete(data)
        live_draft_drop(s,st,draft.revision)
        return "Out of memory"
    }
    st.live.sent[st.live.sent_count]={id=id,kind=kind,files=len(changes),revision=draft.revision}
    st.live.sent_count+=1
    return ""
}

@(private)
live_encode :: proc(s:^Session,id:u32,kind:Live_Kind,changes:[]Live_Change,draft:Live_Draft) -> ([]u8,string) {
    if kind!=.Code && kind!=.Import {return nil,"the kind of the files is unknown"}
    if len(changes)==0 || len(changes)>LIVE_CHANGES {return nil,fmt.tprintf("a proposal holds 1 to %d files",LIVE_CHANGES)}
    if kind==.Code {
        if draft.parent=={} || draft.revision=={} {return nil,"Missing Kai revision"}
        draft:=draft
        bytes,e:=make([]u8,LIVE_DRAFT_BYTES)
        if e!=nil {return nil,"Out of memory"}
        w:serial.Writer
        serial.writer_init_fixed(&w,bytes)
        serial.write_scalar(&w,u8(Collab_Message.Proposal))
        serial.write_scalar(&w,id)
        serial.write_scalar(&w,u8(kind))
        serial.write_bytes(&w,draft.parent[:])
        serial.write_bytes(&w,draft.revision[:])
        serial.write_string(&w,live_ref(draft.revision))
        if w.overflow>0 {delete(bytes);return nil,"Cannot encode the draft"}
        return bytes[:w.count],""
    }
    total,capacity:=0,16
    for c,i in changes {
        if why:=live_path_check(s,kind,c.path);why!="" {return nil,fmt.tprintf("%s: %s",c.path,why)}
        for o in changes[:i] {if strings.equal_fold(o.path,c.path) {return nil,fmt.tprintf("%s is twice in the proposal",c.path)}}
        if len(c.data)>LIVE_PROPOSAL_BYTES-total {return nil,fmt.tprintf("a proposal holds up to %d MiB",LIVE_PROPOSAL_BYTES>>20)}
        total+=len(c.data)
        capacity+=30+len(c.path)+len(c.before)+len(c.data)
    }
    bytes,e:=make([]u8,capacity)
    if e!=nil {return nil,"there is no memory for the proposal"}
    w:serial.Writer
    serial.writer_init_fixed(&w,bytes)
    serial.write_scalar(&w,u8(Collab_Message.Proposal))
    serial.write_scalar(&w,id)
    serial.write_scalar(&w,u8(kind))
    serial.write_scalar(&w,u16(len(changes)))
    for c in changes {
        before:=c.before
        serial.write_string(&w,c.path)
        serial.write_bytes(&w,before[:])
        serial.write_varint(&w,u64(len(c.data)))
        serial.write_bytes(&w,c.data)
    }
    if w.overflow>0 {delete(bytes);return nil,"the proposal could not be written"}
    return bytes[:w.count],""
}

// ---------------------------------------------------------------- the messages

LIVE_UNCONFIRMED :: "Connection lost before confirmation. Check the shared files before resubmitting."

@(private)
live_disconnected :: proc(s:^Session,st:^Collab_State) {
    unanswered:=false
    for &x in st.live.sent[:st.live.sent_count] {
        if x.state!=.Waiting {continue}
        x.state=.Unknown
        x.reason_length=copy(x.reason[:],LIVE_UNCONFIRMED)
        unanswered=true
    }
    if unanswered {notify(s,LIVE_UNCONFIRMED)}
}

@(private)
live_receive :: proc(s:^Session,st:^Collab_State,from:int,kind:Collab_Message,data:[]u8,r:^serial.Reader) {
    if st.phase!=.Joined {return}
    if kind==.Proposal_Answer {
        if st.role!=.Guest {return}
        id:=serial.read_u32(r)
        state:=Live_State(serial.read_u8(r))
        reason:=serial.read_string(r)
        if r.failed || state!=.Accepted && state!=.Rejected {return}
        for &x in st.live.sent[:st.live.sent_count] {
            if x.id!=id || x.state!=.Waiting {continue}
            x.state=state
            live_draft_drop(s,st,x.revision)
            x.reason_length=copy(x.reason[:],reason)
            if x.kind==.Code {
                notify(s,"The host loaded your code" if state==.Accepted else fmt.tprintf("Code did not sync: %s",reason))
            } else {
                notify(s,"The host accepted your import" if state==.Accepted else fmt.tprintf("The host rejected your import: %s",reason))
            }
        }
        return
    }
    if st.role!=.Host || from<=0 {return}
    peer:=&st.peers[from]
    if !peer.joined {return}
    their:=serial.read_u32(r)
    if r.failed {return}
    if !collab_writes(peer) {
        live_answer_send(st,from,their,.Rejected,"you only read this repository")
        return
    }
    if why:=live_hold(s,st,from,their,data);why!="" {live_answer_send(st,from,their,.Rejected,why)}
}

@(private)
live_hold :: proc(s:^Session,st:^Collab_State,from:int,their:u32,data:[]u8) -> string {
    peer:=&st.peers[from]
    p,why:=live_parse(s,data)
    if why!="" {return why}
    each:=0
    for &x in st.live.pending {
        if x.client!=peer.client {continue}
        each+=1
        if x.their==their || p.kind==.Code && x.draft.revision==p.draft.revision {
            why="it is waiting already"
        }
    }
    switch {
    case why!="":
    case p.kind==.Code && p.draft.parent!=st.revision && !slice.contains(st.live.bases[:],p.draft.parent):
        why="The base revision is outside this session"
    case len(st.live.pending)>=LIVE_PROPOSALS: why="the host has too many proposals waiting"
    case each>=LIVE_PROPOSALS_EACH:            why=fmt.tprintf("you have %d proposals waiting already",each)
    case len(p.message)>LIVE_HELD_BYTES-st.live.held: why="the host holds too many bytes of proposals"
    }
    if why!="" {
        live_proposal_free(&p)
        return why
    }
    p.local=from==0
    st.live.ids+=1
    p.id,p.key,p.client=st.live.ids,peer.key,peer.client
    if p.local {p.key=st.host_key}
    p.name,p.name_length=peer.name,peer.name_length
    if _,e:=append(&st.live.pending,p);e!=nil {
        live_proposal_free(&p)
        return "Out of memory"
    }
    st.live.held+=len(p.message)
    if p.kind==.Import {
        notify(s,fmt.tprintf("%s proposes %d imported files: review them in Session",string(p.name[:p.name_length]),len(p.files)))
    }
    return ""
}

// A Proposal whole and checked, its files views into its own copy of data.
@(private)
live_parse :: proc(s:^Session,data:[]u8) -> (p:Live_Proposal,why:string) {
    if len(data)>LIVE_MESSAGE_BYTES {return {},"the proposal is too large"}
    if len(data)<6 || data[0]!=u8(Collab_Message.Proposal) ||
       data[5]==u8(Live_Kind.Code) && len(data)!=LIVE_DRAFT_BYTES {return {},"Invalid proposal"}
    message,err:=slice.clone(data)
    if err!=nil {return {},"Out of memory"}
    p.message=message
    r:=serial.reader_init(p.message)
    serial.read_u8(&r)
    p.their=serial.read_u32(&r)
    kind:=serial.read_u8(&r)
    p.kind=Live_Kind(kind)
    if p.kind==.Code {
        d:=&p.draft
        copy(d.parent[:],serial.read_bytes(&r,len(d.parent)))
        copy(d.revision[:],serial.read_bytes(&r,len(d.revision)))
        name:=serial.read_string(&r)
        if r.failed || serial.reader_remaining(&r)!=0 || d.parent=={} || d.revision=={} ||
           name!=live_ref(d.revision) || p.their==0 {
            live_proposal_free(&p)
            return {},"Invalid code proposal"
        }
        return
    }
    count:=int(serial.read_u16(&r))
    switch {
    case r.failed:                             why="the proposal is cut"
    case kind>u8(max(Live_Kind)):              why="the kind of the files is unknown"
    case count==0 || count>LIVE_CHANGES:       why=fmt.tprintf("a proposal holds 1 to %d files",LIVE_CHANGES)
    }
    if why!="" {
        live_proposal_free(&p)
        return
    }
    p.files,err=make([]Live_Change,count)
    if err!=nil {live_proposal_free(&p);return {},"Out of memory"}
    total:=0
    for &f,i in p.files {
        f.path=serial.read_string(&r)
        copy(f.before[:],serial.read_bytes(&r,len(f.before)))
        size:=serial.read_count(&r,1)
        f.data=serial.read_bytes(&r,size)
        total+=size
        if r.failed {why="the proposal is cut";break}
        if total>LIVE_PROPOSAL_BYTES {why="the proposal is too large";break}
        if why=live_path_check(s,p.kind,f.path);why!="" {why=fmt.tprintf("%s: %s",f.path,why);break}
        for o in p.files[:i] {if strings.equal_fold(o.path,f.path) {why=fmt.tprintf("%s is twice in the proposal",f.path)}}
        if why!="" {break}
    }
    if why=="" && serial.reader_remaining(&r)>0 {why="the proposal has bytes past its files"}
    if why!="" {live_proposal_free(&p)}
    return
}

@(private)
live_answer_send :: proc(st:^Collab_State,to:int,their:u32,state:Live_State,reason:string) {
    if to<=0 || to>=COLLAB_PEERS || !st.peers[to].used {return}
    w:serial.Writer
    collab_begin(&w,.Proposal_Answer,64+len(reason))
    serial.write_scalar(&w,their)
    serial.write_scalar(&w,u8(state))
    serial.write_string(&w,reason[:min(len(reason),LIVE_REASON_BYTES)])
    collab_queue(&st.peers[to],serial.writer_bytes(&w))
}

// The peer the author of a proposal is now, while it writes in the
// repository: -1 when it left or lost write access.
@(private)
live_author :: proc(st:^Collab_State,p:^Live_Proposal) -> int {
    if p.local && st.role==.Host {return 0}
    for &peer,i in st.peers {
        if i>0 && peer.used && peer.joined && !peer.obsolete && peer.client==p.client && peer.key==p.key && collab_writes(&peer) {return i}
    }
    return -1
}

@(private)
live_find :: proc(st:^Collab_State,id:int) -> int {
    if st==nil {return -1}
    for &p,i in st.live.pending {if p.id==id {return i}}
    return -1
}

// ---------------------------------------------------------------- review

// Imports may create assets and update their source, but must preserve
// existing identities and leave the shared document to the scene journal.
@(private)
live_asset_check :: proc(s:^Session,f:Live_Change,old:[]u8,ids:[]base.Asset_Id) -> (id:base.Asset_Id,why:string) {
    _,path:=live_place(s,.Import,f.path)
    r:=files_registry(s)
    a:asset.Asset
    if e:=asset.asset_open(&a,f.data);e!=.None {return {},asset.error_text(e)}
    defer asset.asset_close(&a)
    h:=a.blob.header
    if h.id=={} {return {},"missing asset id"}
    if h.flags-{.Cooked,.Prefab}!={} || .Prefab in h.flags && h.kind!=asset.KIND_SCENE {
        return {},"invalid asset flags"
    }
    if collab_shared_scene(s,path,h.id) {return {},"the session is editing this scene"}
    if slice.contains(ids,h.id) {return {},"duplicate asset id in this import"}
    if file,found:=asset.registry_find(r,h.id);found && file.path!=path {
        return {},"another asset already has this id"
    }
    if f.before!={} {
        previous,e:=asset.header_read(old)
        if e!=.None || previous.id!=h.id || previous.kind!=h.kind {
            return {},"an import must keep the asset's id and kind"
        }
    }
    if info,known:=asset.kind_info(h.kind);known {
        if !strings.has_suffix(path,info.extension) {return {},"wrong asset extension"}
    } else if plugin:=asset_plugin_kind(s,h.kind);plugin==nil || plugin.extension=="" || !strings.has_suffix(path,plugin.extension) {
        return {},"unknown asset kind or extension"
    }
    if _,why:=collab_asset_verify(s,&a);why!="" {return {},why}
    return h.id,""
}

@(private)
live_check :: proc(s:^Session,p:^Live_Proposal,preview:^Live_Preview=nil,before:[][]u8=nil) -> (problem:string) {
    ids:[LIVE_CHANGES]base.Asset_Id
    for f,i in p.files {
        old,why:=live_stale(s,p.kind,f)
        if before!=nil {before[i]=old}
        defer if before==nil {delete(old)}
        if preview!=nil && i==preview.file {
            preview.diff=strings.clone(live_diff(old,f.data,context.temp_allocator))
        }
        if why!="" {
            if problem=="" {problem=fmt.tprintf("Stale proposal. %s: %s",f.path,why)}
            if preview==nil {return}
        } else if preview==nil && p.kind==.Import {
            if ids[i],why=live_asset_check(s,f,old,ids[:i]);why!="" {
                return fmt.tprintf("%s: %s",f.path,why)
            }
        }
    }
    return
}

// An import is the only manual decision in a session.
live_review :: proc(s:^Session,id:int,answer:Live_Answer,reason:="") -> string {
    st:=collab_state(s)
    if st==nil || st.role!=.Host || st.phase==.Ended {return "this editor hosts no session"}
    at:=live_find(st,id)
    if at<0 {return fmt.tprintf("no proposal %d waits",id)}
    p:=&st.live.pending[at]
    if p.kind!=.Import {return "Code syncs automatically after verification. Only imports need review."}
    if answer==.Reject {
        live_resolve(s,st,at,reason if reason!="" else "the host rejected it")
        return ""
    }
    if answer!=.Accept {return "Unknown review action"}
    if st.phase!=.Joined {return "Wait for the session to connect"}
    if why:=import_busy(s);why!="" {return why}
    if s.build!=nil && (build_busy(s.build) || s.build.reload) {return "Wait for the build to finish"}
    if playing(s) {return "Stop the game first"}
    if why:=live_install(s,p);why!="" {return why}
    live_resolve(s,st,at,"")
    return ""
}

@(private)
live_resolve :: proc(s:^Session,st:^Collab_State,at:int,why:string) {
    p:=&st.live.pending[at]
    if p.local {live_draft_drop(s,st,p.draft.revision)}
    if why=="" && p.kind==.Import && !p.local {kai_coauthor(s,p.key)}
    live_answer_send(st,live_author(st,p),p.their,.Accepted if why=="" else .Rejected,why)
    name:=string(p.name[:p.name_length])
    if p.kind==.Code {
        if why!="" {notify(s,fmt.tprintf("Code from %s did not sync: %s",name,why))}
        else {notify(s,fmt.tprintf("Loaded code from %s",name))}
    } else if why=="" {notify(s,fmt.tprintf("Accepted %d files from %s",len(p.files),name))}
    live_drop(st,at)
}

@(private)
live_drop :: proc(st:^Collab_State,at:int) {
    p:=&st.live.pending[at]
    if st.live.preview.id==p.id {
        delete(st.live.preview.diff)
        st.live.preview={}
    }
    st.live.held-=live_bytes(p)
    live_proposal_free(p)
    ordered_remove(&st.live.pending,at)
}

@(private)
live_diff :: proc(old,new:[]u8,allocator:runtime.Allocator) -> string {
    detail:ka.File_Detail
    #partial switch ka.detail_bytes({old,new},LIVE_DIFF_TEXT,&detail) {
    case .None:
    case .Too_Large: return strings.clone("(too many lines to compare)",allocator)
    case: return strings.clone("(could not be compared)",allocator)
    }
    b:=strings.builder_make(allocator)
    marks:=ka.DETAIL_MARKS
    switch detail.kind {
    case .Oversized: return strings.clone("(too large to compare)",allocator)
    case .Binary: return strings.clone("(binary)",allocator)
    case .Asset:
        for row,i in detail.rows {
            if strings.builder_len(b)+len(row.name)+len(row.text)+32>LIVE_DIFF_BYTES {
                detail.cut+=len(detail.rows)-i
                break
            }
            fmt.sbprintf(&b,"%s ",marks[row.kind])
            if row.name!="" {fmt.sbprintf(&b,"%s  ",row.name)}
            fmt.sbprintf(&b,"%s\n",row.text)
        }
        if detail.cut>0 {fmt.sbprintf(&b,"... (%d more)\n",detail.cut)}
        if strings.builder_len(b)==0 {strings.write_string(&b,"(no changed fields)")}
    case .Text:
        for row in detail.rows {
            bytes:=len(row.text)+2 if row.kind!=.Fold else 32
            if strings.builder_len(b)+bytes+len("... (cut)\n")>LIVE_DIFF_BYTES {
                strings.write_string(&b,"... (cut)\n")
                break
            }
            if row.kind==.Fold {fmt.sbprintf(&b,"@@ %d lines @@\n",row.skipped)}
            else {fmt.sbprintf(&b,"%s%s\n",marks[row.kind],row.text)}
        }
    }
    return strings.to_string(b)
}

// ---------------------------------------------------------------- API

Api_Live_File :: struct {
    path:string `mirai:"label=Relative to the project's root"`,
    size:int,
    new:bool `mirai:"label=The file is not there yet"`,
    stale:string `mirai:"label=Why accepting would overwrite what its author did not see; empty: it still holds what they saw"`,
    diff:string `mirai:"label=With id: its asset fields, text diff, or (binary)"`,
}

Api_Live_Proposal :: struct {
    id:int `mirai:"label=What collab.review takes"`,
    kind:Live_Kind `mirai:"label=Code syncs automatically. Only imports wait for the host."`,
    local:bool `mirai:"label=A task by the host's own agent"`,
    validation:Live_Validation `mirai:"label=For code: progress of the automatic host check and reload"`,
    author:[COLLAB_NAME_BYTES]u8 `mirai:"text"`,
    key:[64]u8 `mirai:"text,label=The author's device key in hex"`,
    author_here:bool `mirai:"label=The author is in the session with write access: it can be accepted"`,
    bytes:int,
    files:[]Api_Live_File,
}

Api_Live_Sent :: struct {
    kind:Live_Kind,
    files:int,
    state:Live_State,
    reason:string `mirai:"label=Why it was rejected, or why its outcome is Unknown"`,
}

Api_Collab_Proposals_Params :: struct {
    id:int `mirai:"optional,min=0,label=A proposal of pending whose files come with their diff; 0: none"`,
}

Api_Collab_Proposals :: struct {
    pending:[]Api_Live_Proposal `mirai:"label=The host: proposals waiting for an answer, oldest first"`,
    sent:[]Api_Live_Sent `mirai:"label=A guest: its last proposals and their answers, oldest first"`,
}

Api_Collab_Review_Params :: struct {
    id:int `mirai:"min=1,label=A proposal of pending of collab.proposals"`,
    answer:Live_Answer `mirai:"label=Accept or reject an import"`,
    reason:[LIVE_REASON_BYTES]u8 `mirai:"text,optional,label=What a rejection tells the author"`,
}

@(private)
live_api_register :: proc(s:^Session,st:^Api_State) {
    api_register(s,st,{name="collab.proposals",summary="Lists automatic code checks and pending imports for the host, including a diff with id. Guests see their own proposals and answers.",params=type_info_of(Api_Collab_Proposals_Params),result=type_info_of(Api_Collab_Proposals),flags={.Read_Only},run=api_collab_proposals})
    api_register(s,st,{name="collab.review",summary="The host accepts or rejects an import from a guest. Code syncs automatically after the combined build and project tests pass.",params=type_info_of(Api_Collab_Review_Params),result=type_info_of(Api_Collab_Proposals),flags={.Destructive},run=api_collab_review})
}

@(private)
api_collab_proposals_result :: proc(s:^Session,call:^api.Call,diff_of:int) {
    r:=api.call_result(call,Api_Collab_Proposals)
    st:=collab_state(s)
    if st==nil {return}
    a:=call.allocator
    r.pending=make([]Api_Live_Proposal,len(st.live.pending),a)
    for &p,i in st.live.pending {
        o:=&r.pending[i]
        o.id,o.kind,o.bytes=p.id,p.kind,live_bytes(&p)
        o.local,o.validation=p.local,p.validation
        base.text_set(o.author[:],string(p.name[:p.name_length]))
        key:=p.key
        vcs.hex_text(key[:],o.key[:])
        o.author_here=live_author(st,&p)>=0
        o.files=make([]Api_Live_File,len(p.files),a)
        for f,j in p.files {
            x:=&o.files[j]
            x.path,x.size,x.new=strings.clone(f.path,a),len(f.data),f.before=={}
            old,why:=live_stale(s,p.kind,f)
            defer delete(old)
            x.stale=strings.clone(why,a)
            if p.id==diff_of {
                x.diff=live_diff(old,f.data,a)
            }
        }
    }
    r.sent=make([]Api_Live_Sent,st.live.sent_count,a)
    for &x,i in st.live.sent[:st.live.sent_count] {
        r.sent[i]={kind=x.kind,files=x.files,state=x.state,reason=strings.clone(string(x.reason[:x.reason_length]),a)}
    }
}

@(private)
api_collab_proposals :: proc(s:^Session,call:^api.Call) {
    params:=api.call_params(call,Api_Collab_Proposals_Params)
    if params.id>0 && live_find(collab_state(s),params.id)<0 {
        api.call_fail(call,api.INVALID_PARAMS,fmt.tprintf("no proposal %d waits",params.id))
        return
    }
    api_collab_proposals_result(s,call,params.id)
}

@(private)
api_collab_review :: proc(s:^Session,call:^api.Call) {
    params:=api.call_params(call,Api_Collab_Review_Params)
    if why:=live_review(s,params.id,params.answer,base.text_get(params.reason[:]));why!="" {
        api.call_fail(call,api.SERVER_ERROR,why)
        return
    }
    api_collab_proposals_result(s,call,0)
}

// ---------------------------------------------------------------- the Session popup

// A snapshot on demand. Drawing the popup never reads files or recomputes a diff.
@(private)
live_preview :: proc(s:^Session,p:^Live_Proposal,v:^Live_Preview,file:int) {
    delete(v.diff)
    v^={id=p.id,file=file}
    base.text_set(v.problem[:],live_check(s,p,v))
}

@(private)
share_preview_build :: proc(s:^Session,p:^Live_Proposal,v:^Live_Preview) {
    ctx:=s.gui.ctx
    label:=ui.metric(ctx,"font_label")
    text:=ui.tone(ctx,"text")
    height:=ui.metric(ctx,"control")
    if len(p.files)>1 {
        ui.box_begin(ctx,{width=ui.GROW,height=ui.fixed(height),gap=6,align_y=.Center})
        if ui.button(ctx,ui.id(ctx,"previous"),{label="Previous",width=-1,height=height,size=label,center=true,disabled=v.file==0}).clicked {
            live_preview(s,p,v,v.file-1)
        }
        ui.label(ctx,fmt.tprintf("%d / %d",v.file+1,len(p.files)),label,text)
        if ui.button(ctx,ui.id(ctx,"next"),{label="Next",width=-1,height=height,size=label,center=true,disabled=v.file+1==len(p.files)}).clicked {
            live_preview(s,p,v,v.file+1)
        }
        ui.box_end(ctx,{})
    }
    f:=p.files[v.file]
    ui.text(ctx,fmt.tprintf("%s (%s, %d bytes)",f.path,f.before=={}?"new":"changed",len(f.data)),ui.prose(ctx,label,text),ui.GROW)
    if v.problem[0]!=0 {
        ui.text(ctx,base.text_get(v.problem[:]),ui.prose(ctx,label,ui.tone(ctx,"danger_soft")),ui.GROW)
    }
    if v.diff!="" {
        area:=ui.id(ctx,"changes",v.file)
        ui.scroll_begin(ctx,area,&v.scroll,{height=ui.FIT,max_height=180,axes=.Both})
        ui.text(ctx,v.diff,{size=label,font=ui.FONT_MONO,color=text})
        ui.scroll_end(ctx,area,&v.scroll)
    }
}

// Only imports need action. A guest also sees the outcome of each code sync.
@(private)
share_proposals_build :: proc(s:^Session,st:^Collab_State) {
    if st.phase!=.Joined {return}
    g:=s.gui
    ctx:=g.ctx
    muted:=ui.tone(ctx,"text_muted")
    label:=ui.metric(ctx,"font_label")
    if st.role==.Guest {
        if st.live.sent_count==0 {return}
        share_caption(ctx,"YOUR CHANGES")
        for &x in st.live.sent[:st.live.sent_count] {
            word:=x.kind==.Code?"Code":"Import"
            title:=fmt.tprintf("%s, %d %s",word,x.files,x.files==1?"file":"files")
            text:=fmt.tprintf("%s, waiting",title)
            switch x.state {
            case .Waiting:
            case .Accepted: text=fmt.tprintf("%s, %s",title,x.kind==.Code?"loaded":"accepted")
            case .Rejected: text=fmt.tprintf("%s, rejected, %s",title,string(x.reason[:x.reason_length]))
            case .Unknown:  text=fmt.tprintf("%s, %s",title,string(x.reason[:x.reason_length]))
            }
            ui.text(ctx,text,ui.prose(ctx,label,x.state==.Rejected?ui.tone(ctx,"danger_soft"):muted))
        }
        return
    }
    if len(st.live.pending)==0 {return}
    share_caption(ctx,"INCOMING CHANGES")
    for &p in st.live.pending {
        name:=string(p.name[:p.name_length])
        if p.kind==.Code {
            status:="Waiting to check"
            #partial switch p.validation {
            case .Checking: status="Building and testing"
            case .Passed:   status="Waiting to load"
            case .Loading:  status="Loading"
            }
            ui.text(ctx,fmt.tprintf("%s code from %s",status,name),ui.prose(ctx,label,muted))
            continue
        }
        ui.id_push(ctx,ui.id(ctx,"share_proposal",p.id))
        ui.text(ctx,fmt.tprintf("%s proposes an import (%d %s)",name,len(p.files),len(p.files)==1?"file":"files"),ui.prose(ctx,11,ui.tone(ctx,"text")))
        v:=&st.live.preview
        reviewing:=v.id==p.id
        if reviewing {
            share_preview_build(s,&p,v)
        } else {
            for f,j in p.files {
                if j==4 {
                    ui.label(ctx,fmt.tprintf("and %d more",len(p.files)-4),label,muted,0)
                    break
                }
                ui.text(ctx,fmt.tprintf("%s (%s)",f.path,f.before=={}?"new":"changed"),ui.prose(ctx,label,muted))
            }
        }
        answer:Maybe(Live_Answer)
        if ui.box(ctx,{width=ui.GROW,height=ui.fixed(26),gap=6,align_y=.Center}) {
            height:=ui.metric(ctx,"control")
            if ui.button(ctx,ui.id(ctx,"review"),{label=reviewing?"Refresh":"Review",variant="field",width=-1,height=height,size=label,center=true}).clicked {
                live_preview(s,&p,v,v.file if reviewing else 0)
            }
            blocked:=live_author(st,&p)<0 || reviewing && v.problem[0]!=0
            if ui.button(ctx,ui.id(ctx,"accept"),{label="Accept",variant="accent",width=-1,height=height,size=label,center=true,disabled=blocked}).clicked {
                answer=.Accept
            }
            if ui.button(ctx,ui.id(ctx,"reject"),{label="Reject",variant="field",width=-1,height=height,size=11,center=true}).clicked {answer=.Reject}
        }
        ui.id_pop(ctx)
        if a,ok:=answer.?;ok {
            id:=p.id
            if why:=live_review(s,id,a);why!="" {
                if live_find(st,id)>=0 {
                    live_preview(s,&p,v,v.file if reviewing else 0)
                    base.text_set(v.problem[:],why)
                }
                notify(s,why)
            }
            break
        }
    }
    ui.spacer(ctx,-1,2)
}
