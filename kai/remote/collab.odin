package remote

import "core:mem"
import "mirai:kai"

// What a machine asks of a server about the live sessions of its editor
// (kai/hub/sessions.odin): who hosts one, where, and who meets whom. What the
// two ends then say to each other is the program's own transport.

// A session open in a repository, as Session_List says it.
Live_Session :: struct #packed {
    repo:kai.Repo_Id,
    host:kai.Key,
    revision:kai.Revision,
    dh:[32]u8,
}

// One end of a live session as the server introduces it: the host to a guest
// (live_join), or a guest to its host (Event Session_Meet).
Live_Peer :: struct {
    repo:kai.Repo_Id,
    key:kai.Key,      // a guest's; zero for a host, which the guest named
    role:kai.Role,    // the guest's in the repository
    revision:kai.Revision, // the host's
    dh:[32]u8,        // the key of its session
    candidates:[kai.SESSION_CANDIDATES]kai.Session_Candidate,
    count:int,
}

// A token of the echo: what this connection's UDP carries to the server.
echo_token :: proc(l:^Session,team:kai.Team_Id) -> (token:[kai.ECHO_TOKEN]u8,error:kai.Error) {
    w:=body_make(team)
    answer:=send(l,.Session_Echo_Token,&w) or_return
    if len(answer)!=kai.ECHO_TOKEN {return {},session_fail(l,.Corrupt)}
    copy(token[:],answer)
    return token,.None
}

@(private)
candidates_write :: proc(w:^kai.Writer,own:[]kai.Session_Candidate) {
    n:=min(len(own),kai.SESSION_CANDIDATES-1)
    kai.write_value(w,u8(n))
    kai.write_bytes(w,mem.slice_to_bytes(own[:n]))
}

// The last successful introduction or host announcement on a watch.
@(private)
Announcement :: struct {
    repo:kai.Repo_Id,
    revision:kai.Revision,
    host:kai.Key, // zero for a host announcement
    dh,peer:[32]u8,
    own:[kai.SESSION_CANDIDATES-1]kai.Session_Candidate,
    count:int,
}

// Hosts a session of repo at revision on l, which watches team: it lives as
// long as l. own: where this machine says it is reached (its network first).
live_open :: proc(l:^Session,team:kai.Team_Id,repo:kai.Repo_Id,revision:kai.Revision,dh:[32]u8,own:[]kai.Session_Candidate) -> kai.Error {
    w:=body_make(team)
    kai.write_value(&w,repo)
    kai.write_value(&w,revision)
    kai.write_value(&w,dh)
    candidates_write(&w,own)
    answer:=send(l,.Session_Open,&w) or_return
    if len(answer)!=0 {return session_fail(l,.Corrupt)}
    if h:=l.held;h!=nil && h.team==team {
        h.live={repo=repo,revision=revision,dh=dh}
        h.live.count=copy(h.live.own[:],own)
    }
    return .None
}

live_close :: proc(l:^Session,team:kai.Team_Id) -> kai.Error {
    w:=body_make(team)
    answer:=send(l,.Session_Close,&w) or_return
    if len(answer)!=0 {return session_fail(l,.Corrupt)}
    if h:=l.held;h!=nil && h.team==team {h.live={}}
    return .None
}

// The sessions open in repo (zero: in every repository of team this device has
// a role of its own in), in allocator.
live_list :: proc(l:^Session,team:kai.Team_Id,repo:kai.Repo_Id,allocator:=context.temp_allocator) -> (list:[]Live_Session,error:kai.Error) {
    w:=body_make(team)
    kai.write_value(&w,repo)
    answer:=send(l,.Session_List,&w) or_return
    if len(answer)<1 || len(answer)!=1+int(answer[0])*size_of(Live_Session) {return nil,session_fail(l,.Corrupt)}
    out,me:=make([]Live_Session,int(answer[0]),allocator)
    if me!=nil {return nil,.Out_Of_Memory}
    copy(mem.slice_to_bytes(out),answer[1:])
    return out,.None
}

// A member with a role of its own in a repository, as Presence says it.
Presence :: struct #packed {
    key:kai.Key,
    connections:u8, // of its device that watch the team now; 0: offline
}

// The members with a role of their own in repo but this device, and how many
// connections of each watch team now, in allocator: Unauthorized when this
// device has no role of its own there. A watching session is told when one
// goes online or offline (Event Presence) and reads this again.
presence :: proc(l:^Session,team:kai.Team_Id,repo:kai.Repo_Id,allocator:=context.temp_allocator) -> (list:[]Presence,error:kai.Error) {
    w:=body_make(team)
    kai.write_value(&w,repo)
    answer:=send(l,.Presence,&w) or_return
    if len(answer)<2 {return nil,session_fail(l,.Corrupt)}
    count:=int(answer[0])|int(answer[1])<<8
    if len(answer)!=2+count*size_of(Presence) {return nil,session_fail(l,.Corrupt)}
    out,me:=make([]Presence,count,allocator)
    if me!=nil {return nil,.Out_Of_Memory}
    copy(mem.slice_to_bytes(out),answer[2:])
    return out,.None
}

// Joins the session host keeps in repo as dh: the server tells the host of
// this machine (Session_Meet), and this machine of the host.
live_join :: proc(l:^Session,team:kai.Team_Id,repo:kai.Repo_Id,host:kai.Key,dh:[32]u8,own:[]kai.Session_Candidate) -> (p:Live_Peer,error:kai.Error) {
    w:=body_make(team)
    kai.write_value(&w,repo)
    kai.write_value(&w,host)
    kai.write_value(&w,dh)
    candidates_write(&w,own)
    answer:=send(l,.Session_Join,&w) or_return
    r:=kai.Reader{data=answer}
    role:=kai.read_value(&r,u8)
    p.revision=kai.read_value(&r,kai.Revision)
    p.dh=kai.read_value(&r,[32]u8)
    if role>u8(max(kai.Role)) || !live_candidates_read(&r,&p) {return {},session_fail(l,.Corrupt)}
    p.repo,p.role=repo,kai.Role(role)
    if h:=l.held;h!=nil && h.team==team && (h.live.repo=={} || h.live.host!={}) {
        h.live={repo=repo,host=host,dh=dh,peer=p.dh}
        h.live.count=copy(h.live.own[:],own)
    }
    return p,.None
}

// The guest of an Event Session_Meet: false when the bytes are not one.
live_meet_parse :: proc(bytes:[]u8,p:^Live_Peer) -> bool {
    r:=kai.Reader{data=bytes}
    p^={}
    p.repo=kai.read_value(&r,kai.Repo_Id)
    p.key=kai.read_value(&r,kai.Key)
    role:=kai.read_value(&r,u8)
    p.dh=kai.read_value(&r,[32]u8)
    if r.short || role>u8(max(kai.Role)) || p.key=={} || p.dh=={} {return false}
    p.role=kai.Role(role)
    return live_candidates_read(&r,p)
}

@(private)
live_candidates_read :: proc(r:^kai.Reader,p:^Live_Peer) -> bool {
    count:=int(kai.read_value(r,u8))
    if r.short || count>kai.SESSION_CANDIDATES {return false}
    for k in 0..<count {p.candidates[k]=kai.read_value(r,kai.Session_Candidate)}
    p.count=count
    return !r.short && r.at==len(r.data)
}

@(private)
live_packet_read :: proc(e:^Event,bytes:[]u8) -> bool {
    header :: 1+size_of(kai.Team_Id)+size_of([32]u8)
    if len(bytes)<=header || len(bytes)>header+kai.SESSION_PACKET {return false}
    copy(e.dh[:],bytes[1+size_of(kai.Team_Id):])
    e.packet=bytes[header:]
    return e.dh!={}
}
