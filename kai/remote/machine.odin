package remote

import "base:runtime"
import "core:crypto"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import "mirai:kai"
import "mirai:kai/authority"
import "mirai:store"

// The Kai state of one machine, in its store: its device key and how its
// person and the machine are named (kai/machine.odin), the teams it is in with
// the server each lives on, what each server said last of the team and of its
// repositories (kai/told.odin), and the team repository each local repository
// is a workspace of. The server is the authority: what is kept here of it is
// a copy that lets the views, a pull of what an earlier one brought and a publish's
// checks work while the server is away, and every change of a team is asked
// of its server and read back. Each procedure that fails says in t.why what
// failed and how to fix it.

LINK_PREFIX :: "repo-" // + a local repository's hex: names the team (16 bytes) and repository (16 bytes) it is a workspace of
TEAM_PREFIX :: "org-"   // + a team's hex: its server and its document, as last read
REFS_PREFIX :: "refs-" // + a team's hex, '-', a repository's hex: its refs document, as last read
INVITE_MARK :: "kai8"  // what an invite's text begins with
TOKEN_MARK :: "kait"   // and a token's
INVITE_SECONDS :: 72*3600

Machine :: struct {
    store:^store.Store,
    identity:kai.Identity,
    name:string,       // of the person, "" until set
    device:string,     // of this machine
    why:string,        // what the last failure was and how to fix it, in the temp allocator
    generation:u64,    // atomic: moves whenever what a server said changes here
    cancel:^bool,      // set by another thread: ends the waits of the sessions the machine opens with no cancel of their own
    allocator:runtime.Allocator,
}

// A repository of a team a local repository is a workspace of.
Link :: struct {local:kai.Repo_Id,team:kai.Team_Id,repo:kai.Repo_Id}

// Opens the Kai state of the machine whose store is s, making its key the
// first time.
machine_open :: proc(t:^Machine,s:^store.Store,allocator:=context.allocator) -> kai.Error {
    t^={store=s,allocator=allocator}
    identity,e:=kai.machine_identity(s)
    if e!=.None {return machine_fail(t,e,"the device key at the root of the store does not read: give this user access to the store's folder")}
    t.identity=identity
    texts:=make([dynamic]string,context.temp_allocator)
    if kai.note_get(s,kai.PROFILE_NAME,&texts)==.None && len(texts)==2 {return machine_names(t,texts[0],texts[1])}
    return .None
}

@(private)
machine_names :: proc(t:^Machine,name,device:string) -> kai.Error {
    n,ne:=strings.clone(name,t.allocator)
    d,de:=strings.clone(device,t.allocator)
    if ne!=nil || de!=nil {
        delete(n,t.allocator)
        delete(d,t.allocator)
        return .Out_Of_Memory
    }
    delete(t.name,t.allocator)
    delete(t.device,t.allocator)
    t.name,t.device=n,d
    return .None
}

machine_close :: proc(t:^Machine) {
    delete(t.name,t.allocator)
    delete(t.device,t.allocator)
    crypto.zero_explicit(&t.identity,size_of(kai.Identity))
    t^={}
}

@(private)
machine_fail :: proc(t:^Machine,e:kai.Error,why:string) -> kai.Error {
    t.why=why
    return e
}

// What a call of a session failed with, as the machine says it.
machine_said :: proc(t:^Machine,l:^Session,e:kai.Error) -> kai.Error {
    if e!=.None {t.why=strings.clone(session_why(l,e),context.temp_allocator)}
    return e
}

// Names the person and this machine, which every team it makes or joins lists.
machine_profile_set :: proc(t:^Machine,name,device:string) -> kai.Error {
    if !kai.name_valid(name) || !kai.name_valid(device) {return machine_fail(t,.Invalid_Argument,"a name has 1 to 64 bytes of UTF-8 without control characters: type your name and this machine's")}
    kai.note_set(t.store,kai.PROFILE_NAME,{name,device}) or_return
    return machine_names(t,name,device)
}

@(private)
machine_named :: proc(t:^Machine) -> kai.Error {
    if t.name=="" || t.device=="" {return machine_fail(t,.Invalid_Argument,"name yourself and this machine first: "+kai.PROGRAM+" team me <your name> <this machine>")}
    return .None
}

// --- Teams ---

@(private)
team_name :: proc(team:kai.Team_Id) -> string {
    hex:[32]u8
    return strings.concatenate({TEAM_PREFIX,kai.team_ref_name(team,&hex)},context.temp_allocator)
}

@(private)
refs_name :: proc(team:kai.Team_Id,repo:kai.Repo_Id) -> string {
    a,b:[32]u8
    r:=repo
    return strings.concatenate({REFS_PREFIX,kai.team_ref_name(team,&a),"-",kai.hex_text(r[:],b[:])},context.temp_allocator)
}

// The teams this machine is in, in the temp allocator.
machine_team_ids :: proc(t:^Machine) -> []kai.Team_Id {
    out:=make([dynamic]kai.Team_Id,context.temp_allocator)
    refs,_:=store.ref_list(t.store,kai.SERVER_NAMESPACE,context.temp_allocator)
    for ref in refs {
        if !strings.has_prefix(ref.name,TEAM_PREFIX) {continue}
        id:kai.Team_Id
        if kai.hex_parse(ref.name[len(TEAM_PREFIX):],id[:]) {append(&out,id)}
    }
    return out[:]
}

// A team as its server said it last, and that server (host:port#key), in
// allocator: Missing when this machine is in no such team.
machine_team :: proc(t:^Machine,id:kai.Team_Id,allocator:=context.temp_allocator,
                 usage:^kai.Team_Usage=nil) -> (o:authority.Team,server:string,error:kai.Error) {
    _,doc,e:=kai.told_get(t.store,team_name(id),allocator)
    if e!=.None {return {},"",e}
    r:=kai.Reader{data=doc}
    server=kai.read_sized(&r)
    held:=kai.read_value(&r,kai.Team_Usage)
    if usage!=nil {usage^=held}
    if r.short {return {},"",.Corrupt}
    ae:authority.Error
    if o,ae=authority.team_of_bytes(doc[r.at:],allocator);ae!=.None {return {},"",.Corrupt}
    return o,server,.None
}

// The server of a team this machine is in (host:port#key), in the temp
// allocator. It is read alone, so a copy of the team another version of Kai
// kept still says whom to ask for a new one.
machine_server :: proc(t:^Machine,id:kai.Team_Id) -> (server:string,error:kai.Error) {
    _,doc:=kai.told_get(t.store,team_name(id)) or_return
    r:=kai.Reader{data=doc}
    server=kai.read_sized(&r)
    return server,r.short?.Corrupt:.None
}

// Asks again for the teams, and the refs of their repositories, whose copy here
// does not read: another version of Kai kept it.
machine_renew :: proc(t:^Machine) {
    told,_:=store.ref_list(t.store,kai.SERVER_NAMESPACE,context.temp_allocator)
    for id in machine_team_ids(t) {
        _,_,oe:=machine_team(t,id)
        repos:=make([dynamic]kai.Repo_Id,context.temp_allocator)
        hex:[32]u8
        prefix:=strings.concatenate({REFS_PREFIX,kai.team_ref_name(id,&hex),"-"},context.temp_allocator)
        for ref in told {
            repo:kai.Repo_Id
            if !strings.has_prefix(ref.name,prefix) || !kai.hex_parse(ref.name[len(prefix):],repo[:]) {continue}
            _,doc,_:=kai.told_get(t.store,ref.name)
            if _,re:=authority.refs_of_bytes(doc);re!=.None {append(&repos,repo)}
        }
        if oe!=.Corrupt && len(repos)==0 {continue}
        l:Session
        server,e:=machine_server(t,id)
        if e!=.None || machine_dial(t,server,&l,within=5*time.Second)!=.None {continue}
        if oe==.Corrupt {machine_team_refresh(t,&l,id,server)}
        for repo in repos {machine_refs_sync(t,&l,id,repo)}
        session_close(&l)
    }
}

// The role of this device in a team, or in the repository repo of it when
// it names one, as its server said it last.
machine_role :: proc(t:^Machine,id:kai.Team_Id,repo:=kai.Repo_Id{}) -> (role:kai.Role,member:bool) {
    o,_,e:=machine_team(t,id)
    if e!=.None {return}
    role,member=authority.team_role(&o,t.identity.key)
    if repo!={} {role=authority.team_repo_role(&o,repo,t.identity.key)}
    return
}

@(private)
machine_team_keep :: proc(t:^Machine,id:kai.Team_Id,server:string,doc:[]u8,
                      usage:kai.Team_Usage) -> kai.Error {
    w:=kai.writer_make(context.temp_allocator)
    kai.write_sized(&w,server)
    kai.write_value(&w,usage)
    kai.write_bytes(&w,doc)
    if w.failed {return .Out_Of_Memory}
    kai.told_set(t.store,team_name(id),nil,w.data[:]) or_return
    sync.atomic_add(&t.generation,1)
    return .None
}

// Forgets a team on this machine: its server, what it said and the links of
// the workspaces that were of its repositories. The team and its repositories
// stay on the server.
machine_team_forget :: proc(t:^Machine,id:kai.Team_Id) -> kai.Error {
    refs,_:=store.ref_list(t.store,kai.SERVER_NAMESPACE,context.temp_allocator)
    hex:[32]u8
    prefix:=strings.concatenate({REFS_PREFIX,kai.team_ref_name(id,&hex),"-"},context.temp_allocator)
    for ref in refs {
        if strings.has_prefix(ref.name,prefix) {kai.told_remove(t.store,ref.name)}
    }
    for l in machine_links(t) {
        if l.team==id {machine_unlink(t,l.local)}
    }
    kai.told_remove(t.store,team_name(id)) or_return
    sync.atomic_add(&t.generation,1)
    return kai.store_error(store.commit(t.store))
}

// Opens a session to the server of a team this machine is in. within, when
// not zero, is how long a server that does not answer is waited for.
machine_connect :: proc(t:^Machine,team:kai.Team_Id,l:^Session,cancel:^bool=nil,within:time.Duration=0) -> kai.Error {
    server,e:=machine_server(t,team)
    if e!=.None {return machine_fail(t,e,"this machine is in no such team: "+kai.PROGRAM+" team lists its teams")}
    return machine_dial(t,server,l,cancel,within)
}

machine_dial :: proc(t:^Machine,server:string,l:^Session,cancel:^bool=nil,within:time.Duration=0) -> kai.Error {
    #partial switch e:=session_open(l,server,t.identity,cancel!=nil?cancel:t.cancel,t.allocator,within);e {
    case .None: return .None
    case .Invalid_Argument: return machine_fail(t,e,"a server is named host:port#key, as "+kai.PROGRAM+" serve prints it")
    case .Unauthorized: return machine_fail(t,e,fmt.tprintf("what answers at %s is not that server: check its name (host:port#key) with who runs it",server_host(server)))
    case .Version: return machine_fail(t,e,fmt.tprintf("the server at %s runs another version of Kai than this machine: update "+kai.PRODUCT+" on one of them, so both run the same",server_host(server)))
    case: return machine_fail(t,.Unreachable,fmt.tprintf("the server at %s does not answer: check the network; what needs no server (commit, undo, a pull of what an earlier one brought) goes on",server_host(server)))
    }
}

// The host:port of a server's name.
server_host :: proc(server:string) -> string {
    if cut:=strings.index_byte(server,'#');cut>=0 {return server[:cut]}
    return server
}

// Reads a team from its server and keeps what it said.
machine_team_refresh :: proc(t:^Machine,l:^Session,team:kai.Team_Id,server:string) -> (o:authority.Team,error:kai.Error) {
    doc:[]u8
    o,doc,error=team_read(l,team)
    if error!=.None {return {},machine_said(t,l,error)}
    usage:kai.Team_Usage
    if _,member:=authority.team_role(&o,t.identity.key);member {usage,_=team_usage(l,team)}
    machine_team_keep(t,team,server,doc,usage) or_return
    return o,.None
}

quota_warning :: proc(used,limit:i64) -> string {
    if limit<=0 {return ""}
    if used>limit {return "Over quota"}
    if used==limit {return "Quota reached"}
    if used>=limit-limit/10 {return "90% used"}
    if used>=limit-(limit/10*3+limit%10*3/10) {return "70% used"}
    return ""
}

// Makes a team on server (host:port#key) with this device its first admin.
// operator: the secret of who runs the server; zero on a server open to anyone.
machine_team_create :: proc(t:^Machine,server,name:string,operator:[32]u8) -> (id:kai.Team_Id,error:kai.Error) {
    machine_named(t) or_return
    if !kai.name_valid(name) {return {},machine_fail(t,.Invalid_Argument,"a team's name has 1 to 64 bytes of UTF-8 without control characters")}
    l:Session
    machine_dial(t,server,&l) or_return
    defer session_close(&l)
    id=kai.random_id(kai.Team_Id)
    if e:=team_create(&l,id,name,t.name,t.device,operator);e!=.None {return {},machine_said(t,&l,e)}
    _,error=machine_team_refresh(t,&l,id,server)
    return id,error
}

// The text of an invite: its server, its team and its secret, all a machine
// needs to join.
invite_text :: proc(server:string,team:kai.Team_Id,secret:[32]u8,mark:=INVITE_MARK) -> string {
    o,x:=team,secret
    bytes:=make([dynamic]u8,context.temp_allocator)
    append(&bytes,..o[:])
    append(&bytes,..x[:])
    append(&bytes,..transmute([]u8)server)
    return strings.concatenate({mark,kai.base32_encode(bytes[:])},context.temp_allocator)
}

// What invite_text wrote; ok false for a text that is none.
invite_parse :: proc(text:string,mark:=INVITE_MARK) -> (server:string,team:kai.Team_Id,secret:[32]u8,ok:bool) {
    trimmed:=strings.trim_space(text)
    if !strings.has_prefix(trimmed,mark) {return}
    bytes,decoded:=kai.base32_decode(trimmed[len(mark):])
    if !decoded || len(bytes)<=48 {return}
    copy(team[:],bytes[:16])
    copy(secret[:],bytes[16:48])
    server=string(bytes[48:])
    if _,_,valid:=kai.server_parse(server);!valid {return "",{},{},false}
    return server,team,secret,true
}

// Makes an invite of role to team for person, good for seconds: its text,
// which admits one device, once. An admin's.
machine_invite :: proc(t:^Machine,team:kai.Team_Id,role:kai.Role,person:string,seconds:u32=INVITE_SECONDS) -> (text:string,error:kai.Error) {
    server,e:=machine_server(t,team)
    if e!=.None {return "",machine_fail(t,e,"this machine is in no such team: "+kai.PROGRAM+" team lists its teams")}
    l:Session
    machine_dial(t,server,&l) or_return
    defer session_close(&l)
    secret,ie:=invite_make(&l,team,role,person,seconds)
    if ie!=.None {return "",machine_said(t,&l,ie)}
    machine_team_refresh(t,&l,team,server)
    return invite_text(server,team,secret),.None
}

// Joins the team of an invite's text: this device becomes the member the
// invite names, on the invite's server.
machine_join :: proc(t:^Machine,text:string) -> (team:kai.Team_Id,error:kai.Error) {
    machine_named(t) or_return
    server,id,secret,ok:=invite_parse(text)
    if !ok {return {},machine_fail(t,.Invalid_Argument,"that is no Kai invite: copy all of it, it begins with " + INVITE_MARK)}
    l:Session
    machine_dial(t,server,&l) or_return
    defer session_close(&l)
    if _,e:=invite_redeem(&l,id,secret,t.name,t.device);e!=.None {
        if e==.Missing || e==.Expired {return {},machine_fail(t,.Expired,"the invite is used or past its time: ask an admin of the team for a new one")}
        return {},machine_said(t,&l,e)
    }
    _,error=machine_team_refresh(t,&l,id,server)
    return id,error
}

// Asks the server of a team one change of it and keeps what the team is after.
@(private)
machine_change :: proc(t:^Machine,team:kai.Team_Id,data:rawptr,change:proc(l:^Session,team:kai.Team_Id,data:rawptr) -> kai.Error) -> kai.Error {
    server,e:=machine_server(t,team)
    if e!=.None {return machine_fail(t,e,"this machine is in no such team: "+kai.PROGRAM+" team lists its teams")}
    l:Session
    machine_dial(t,server,&l) or_return
    defer session_close(&l)
    if ce:=change(&l,team,data);ce!=.None {return machine_said(t,&l,ce)}
    _,error:=machine_team_refresh(t,&l,team,server)
    return error
}

// Adds a member to a team or changes its role and names: an admin's.
machine_member_set :: proc(t:^Machine,team:kai.Team_Id,member:authority.Member) -> kai.Error {
    m:=member
    return machine_change(t,team,&m,proc(l:^Session,team:kai.Team_Id,data:rawptr) -> kai.Error {return member_set(l,team,(^authority.Member)(data)^)})
}

// Removes a member from a team: an admin's, or the member's own.
machine_member_remove :: proc(t:^Machine,team:kai.Team_Id,key:kai.Key) -> kai.Error {
    k:=key
    return machine_change(t,team,&k,proc(l:^Session,team:kai.Team_Id,data:rawptr) -> kai.Error {return member_remove(l,team,(^kai.Key)(data)^)})
}

// Adds a repository to a team, or renames it or changes who reads it: a writer's.
machine_repo_set :: proc(t:^Machine,team:kai.Team_Id,repo:authority.Repo) -> kai.Error {
    r:=repo
    return machine_change(t,team,&r,proc(l:^Session,team:kai.Team_Id,data:rawptr) -> kai.Error {return repo_set(l,team,(^authority.Repo)(data)^)})
}

// Takes a repository out of a team: an admin's.
machine_repo_remove :: proc(t:^Machine,team:kai.Team_Id,repo:kai.Repo_Id) -> kai.Error {
    r:=repo
    return machine_change(t,team,&r,proc(l:^Session,team:kai.Team_Id,data:rawptr) -> kai.Error {
        return repo_remove(l,team,(^kai.Repo_Id)(data)^)
    })
}

// --- Refs ---

// The branches and device heads of a repository as its server said them
// last, in allocator: Missing when this machine never read them, or keeps them
// as another version of Kai did (machine_renew).
machine_refs :: proc(t:^Machine,team:kai.Team_Id,repo:kai.Repo_Id,allocator:=context.temp_allocator) -> (refs:authority.Refs,error:kai.Error) {
    _,doc,e:=kai.told_get(t.store,refs_name(team,repo),allocator)
    if e!=.None {return {},e}
    ae:authority.Error
    if refs,ae=authority.refs_of_bytes(doc,allocator);ae!=.None {return {},.Missing}
    return refs,.None
}

// Where the branch name of a repository is, as its server said last.
machine_branch :: proc(t:^Machine,team:kai.Team_Id,repo:kai.Repo_Id,name:string) -> (target:kai.Revision,ok:bool) {
    refs,e:=machine_refs(t,team,repo)
    if e!=.None {return}
    target=authority.refs_branch(&refs,name)
    return target,target!={}
}

// Reads the refs of a repository from its server, brings the history of what
// they name (every commit and folder, no file) and keeps what it said: after
// it a log, a status against main and a pull's merge need no server.
machine_refs_sync :: proc(t:^Machine,l:^Session,team:kai.Team_Id,repo:kai.Repo_Id) -> (refs:authority.Refs,error:kai.Error) {
    doc:[]u8
    refs,doc,error=refs_read(l,team,repo)
    if error!=.None {return {},machine_said(t,l,error)}
    have:=make([dynamic]kai.Revision,context.temp_allocator)
    if held,_,e:=kai.told_get(t.store,refs_name(team,repo));e==.None {
        for r in held {
            if store.chunk_has(t.store,r) {append(&have,r)}
        }
    }
    targets:=make([dynamic]kai.Revision,context.temp_allocator)
    for b in refs.branches {append(&targets,b.target)}
    for h in refs.heads {append(&targets,h.target)}
    for target in targets {
        span:=kai.span_make()
        kai.span_skip(t.store,&span,have[:])
        kai.span_history(t.store,&span,{target})
        if len(span.missing)>0 {
            if e:=pull_graph(l,t.store,team,repo,target,have[:]);e!=.None {return {},machine_said(t,l,e)}
        }
        append(&have,target)
    }
    kai.told_set(t.store,refs_name(team,repo),targets[:],doc) or_return
    sync.atomic_add(&t.generation,1)
    return refs,.None
}

// Takes the heads of this device at ended, and the branch name, out of what
// the server said last: before it is asked to end them, since its answer and
// the reading after it may be lost. Only machine_refs_sync brings back one it
// still keeps.
machine_refs_end :: proc(t:^Machine,team:kai.Team_Id,repo:kai.Repo_Id,ended:[]kai.Revision,branch:="") -> kai.Error {
    named,_,e:=kai.told_get(t.store,refs_name(team,repo))
    if e!=.None {return e==.Missing?.None:e}
    refs:=machine_refs(t,team,repo) or_return
    #reverse for h,i in refs.heads {
        if h.key==t.identity.key && slice.contains(ended,h.target) {ordered_remove(&refs.heads,i)}
    }
    #reverse for b,i in refs.branches {
        if b.name==branch {ordered_remove(&refs.branches,i)}
    }
    doc,ae:=authority.refs_bytes(&refs)
    if ae!=.None {return .Out_Of_Memory}
    kai.told_set(t.store,refs_name(team,repo),named,doc) or_return
    sync.atomic_add(&t.generation,1)
    return .None
}

// --- Links ---

// Makes the local repository a workspace of a repository of team.
machine_link :: proc(t:^Machine,l:Link) -> kai.Error {
    name:[len(LINK_PREFIX)+32]u8
    value:store.Hash
    team,repo:=l.team,l.repo
    copy(value[:16],team[:])
    copy(value[16:],repo[:])
    if e:=store.ref_set(t.store,kai.MACHINE_NAMESPACE,link_name(l.local,&name),value);e!=.None {return machine_fail(t,kai.store_error(e),"the store refused the link: give this user access to the store")}
    return kai.store_error(store.commit(t.store))
}

// Ends the link of the local repository to a repository of a team, as its
// last workspace leaves this machine; nothing when it had none.
machine_unlink :: proc(t:^Machine,local:kai.Repo_Id) -> kai.Error {
    name:[len(LINK_PREFIX)+32]u8
    if e:=store.ref_remove(t.store,kai.MACHINE_NAMESPACE,link_name(local,&name));e!=.None && e!=.Missing {return machine_fail(t,kai.store_error(e),"the store refused to drop the link: give this user access to the store")}
    return kai.store_error(store.commit(t.store))
}

// The repository of a team the local repository is a workspace of.
machine_link_of :: proc(t:^Machine,local:kai.Repo_Id) -> (l:Link,ok:bool) {
    name:[len(LINK_PREFIX)+32]u8
    value,e:=store.ref_get(t.store,kai.MACHINE_NAMESPACE,link_name(local,&name))
    if e!=.None {return}
    l.local=local
    copy(l.team[:],value[:16])
    copy(l.repo[:],value[16:])
    return l,true
}

// Every link of this machine, in the temp allocator.
machine_links :: proc(t:^Machine) -> []Link {
    out:=make([dynamic]Link,context.temp_allocator)
    refs,_:=store.ref_list(t.store,kai.MACHINE_NAMESPACE,context.temp_allocator)
    for ref in refs {
        if !strings.has_prefix(ref.name,LINK_PREFIX) {continue}
        l:Link
        if !kai.hex_parse(ref.name[len(LINK_PREFIX):],l.local[:]) {continue}
        value:=ref.hash
        copy(l.team[:],value[:16])
        copy(l.repo[:],value[16:])
        append(&out,l)
    }
    return out[:]
}

@(private)
link_name :: proc(local:kai.Repo_Id,buffer:^[len(LINK_PREFIX)+32]u8) -> string {
    copy(buffer[:],LINK_PREFIX)
    r:=local
    kai.hex_text(r[:],buffer[len(LINK_PREFIX):])
    return string(buffer[:])
}
