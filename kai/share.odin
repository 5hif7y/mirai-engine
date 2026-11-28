package kai

import "core:sync"

// Live session invitations between the members of an org: an editor that
// shares a repository's project offers its invitation code to a member
// connected to its agent, and the member answers with a decline or by joining.
// They travel as Share messages over the members' Noise connection, so the
// code is sealed on the way and the sender is the key the handshake proved.
// Both ends check the org record they hold: the sender and the receiver are
// members of the org who read the repository (any role but Node, the org's
// servers), and the repository is one of the org's. The agent keeps what
// arrives in a fixed inbox the editor drains (agent_share_take).

SHARE_NOTES_MAX :: 16 // notes the agent keeps until they are taken; past it the oldest goes
SHARE_CODE_MAX :: 255 // bytes of an invitation code

Share_Kind :: enum u8 {
    Offer,   // the code of a session to join
    Decline, // the receiver of the offer id said no
}

// A Share message as it arrives: who sent it and what for, with the names the
// receiver's own org record gives the sender and the repository.
Share_Note :: struct {
    kind:Share_Kind,
    from:Key,  // as its handshake proved
    org:Org_Id,
    repo:Repo_Id,
    id:u64,    // the sender's id of the offer; a decline names the offer's
    name:[NAME_MAX]u8, // of the sender, as the org record names the member
    name_len:int,
    repo_name:[NAME_MAX]u8,
    repo_name_len:int,
    code:[SHARE_CODE_MAX]u8, // an offer's; empty for a decline
    code_len:int,
}

// A connected member who may be offered a session of a repository.
Share_Peer :: struct {
    key:Key,
    name:[NAME_MAX]u8,
    name_len:int,
    device:[NAME_MAX]u8,
    device_len:int,
}

// Whether key takes part in sessions of repo in o: a member who reads it (any
// role but Node) of an org that lists repo.
share_allowed :: proc(o:^Org,repo:Repo_Id,key:Key) -> bool {
    role,member:=org_role(o,key)
    return member && role!=.Node && org_repo(o,repo)>=0
}

// The body of a Share message: kind, org, repo, id, then the code as a length
// byte and its bytes.
share_encode :: proc(kind:Share_Kind,org:Org_Id,repo:Repo_Id,id:u64,code:string,out:^[1+size_of(Org_Id)+size_of(Repo_Id)+8+1+SHARE_CODE_MAX]u8) -> (body:[]u8,ok:bool) {
    if len(code)>SHARE_CODE_MAX || kind==.Offer && len(code)==0 || kind==.Decline && len(code)>0 {return}
    w:=0
    put :: proc(out:[]u8,w:^int,bytes:[]u8) {
        copy(out[w^:],bytes)
        w^+=len(bytes)
    }
    o,r,i:=org,repo,transmute([8]u8)u64le(id)
    put(out[:],&w,{u8(kind)})
    put(out[:],&w,o[:])
    put(out[:],&w,r[:])
    put(out[:],&w,i[:])
    put(out[:],&w,{u8(len(code))})
    put(out[:],&w,transmute([]u8)code)
    return out[:w],true
}

// A Share message's body as a note from key, its names not yet set: ok false
// when it does not parse (a kind past Decline, a length past the body, bytes
// after the code, an offer without a code or a decline with one).
share_decode :: proc(body:[]u8,from:Key) -> (note:Share_Note,ok:bool) {
    r:=Reader{data=body}
    kind:=read_value(&r,u8)
    note.org=read_value(&r,Org_Id)
    note.repo=read_value(&r,Repo_Id)
    note.id=u64(read_value(&r,u64le))
    code:=tail_string(&r)
    if r.short || r.at!=len(body) || kind>u8(max(Share_Kind)) {return}
    note.kind,note.from=Share_Kind(kind),from
    if note.kind==.Offer && len(code)==0 || note.kind==.Decline && len(code)>0 {return}
    note.code_len=copy(note.code[:],code)
    return note,true
}

// The org record this machine holds of org, in the temporary allocator.
@(private)
agent_share_org :: proc(a:^Agent,org:Org_Id) -> (o:Org,ok:bool) {
    s,e:=team_store(&a.team,org)
    if e!=.None {return}
    he:Error
    o,_,he=org_effective_head(s,org,context.temp_allocator)
    return o,he==.None
}

// A Share message from p: kept in the inbox when both ends take part in the
// repository's sessions by the record held here, dropped otherwise. False
// when it does not parse, which ends the connection.
@(private)
agent_share_receive :: proc(a:^Agent,p:^Peer,body:[]u8) -> bool {
    note,ok:=share_decode(body,p.conn.peer)
    if !ok {return false}
    o,held:=agent_share_org(a,note.org)
    if !held || !share_allowed(&o,note.repo,note.from) || !share_allowed(&o,note.repo,a.team.identity.key) {
        agent_event(a,"%s sent a session invitation for a repository both do not share: dropped",peer_text(p))
        return true
    }
    note.name_len=copy(note.name[:],o.members[org_member(&o,note.from)].name)
    note.repo_name_len=copy(note.repo_name[:],o.repos[org_repo(&o,note.repo)].name)
    sync.mutex_lock(&a.lock)
    if a.share_count==SHARE_NOTES_MAX {
        copy(a.shares[:],a.shares[1:])
        a.share_count-=1
    }
    a.shares[a.share_count]=note
    sync.atomic_store(&a.share_count,a.share_count+1)
    sync.mutex_unlock(&a.lock)
    agent_moved(a)
    return true
}

// Takes the notes that arrived since the last call, oldest first, into out;
// how many. Those out has no room for wait for the next call. Without a note
// it takes no lock.
agent_share_take :: proc(a:^Agent,out:[]Share_Note) -> int {
    if sync.atomic_load(&a.share_count)==0 {return 0}
    sync.mutex_lock(&a.lock)
    defer sync.mutex_unlock(&a.lock)
    n:=min(len(out),a.share_count)
    copy(out,a.shares[:n])
    copy(a.shares[:],a.shares[n:a.share_count])
    sync.atomic_store(&a.share_count,a.share_count-n)
    return n
}

// Sends a Share message to the member to, at every connection to it: an offer
// of code for repo of org, or the decline of the offer id. Unauthorized when
// this machine or to takes no part in the repository's sessions by the record
// held here, Unreachable when to is not connected, Invalid_Argument for a
// code past SHARE_CODE_MAX, an offer with none or a decline with one.
agent_share_send :: proc(a:^Agent,to:Key,kind:Share_Kind,org:Org_Id,repo:Repo_Id,id:u64,code:string) -> Error {
    buffer:[1+size_of(Org_Id)+size_of(Repo_Id)+8+1+SHARE_CODE_MAX]u8
    body,encoded:=share_encode(kind,org,repo,id,code,&buffer)
    if !encoded {return .Invalid_Argument}
    o,held:=agent_share_org(a,org)
    if !held || !share_allowed(&o,repo,a.team.identity.key) || !share_allowed(&o,repo,to) {return .Unauthorized}
    peers:=peers_live(a)
    defer peers_unpin(a,peers)
    sent:=false
    for p in peers {
        if p.conn.peer!=to {continue}
        sent=conn_send(p.conn,.Share,body) || sent
    }
    return sent?.None:.Unreachable
}

// The connected members who take part in repo's sessions of org, each once,
// with the names the org record gives them, into out; how many. This machine
// is not one of them.
agent_share_peers :: proc(a:^Agent,org:Org_Id,repo:Repo_Id,out:[]Share_Peer) -> int {
    o,held:=agent_share_org(a,org)
    if !held || !share_allowed(&o,repo,a.team.identity.key) {return 0}
    peers:=peers_live(a)
    defer peers_unpin(a,peers)
    n:=0
    next: for p in peers {
        key:=p.conn.peer
        if n==len(out) || key==a.team.identity.key || !share_allowed(&o,repo,key) {continue}
        for x in out[:n] {
            if x.key==key {continue next}
        }
        m:=&o.members[org_member(&o,key)]
        out[n]={key=key}
        out[n].name_len=copy(out[n].name[:],m.name)
        out[n].device_len=copy(out[n].device[:],m.device)
        n+=1
    }
    return n
}
