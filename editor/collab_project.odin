package editor

import "base:runtime"
import "core:crypto"
import "core:crypto/ed25519"
import "core:fmt"
import "core:log"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import ka "mirai:cook/kai"
import vcs "mirai:kai"
import "mirai:kai/authority"
import "mirai:kai/remote"
import wire "mirai:net"
import "mirai:online"
import "mirai:std/base"
import "mirai:store"

// A session goes through the team's Kai server of the project: a session is
// a repository's, the host hosts it at the revision its working copy stands
// on, and guests build that revision in a disposable project before entering.
// The server keeps the session as long as the host's watching connection,
// lists it to the members with a role of their own in the repository,
// introduces each guest and its host (remote.live_join, Session_Meet) with
// their keys of the session and where each is reached. Only a guest that
// exhausted the direct routes asks Kai to carry its sealed datagrams.
//
// One thread of the session's own (Collab_Link) speaks with the server: it
// backs up the host's working commit as its device head and opens the
// session there, finds and joins the host for a guest, and hears what the
// server says of the team while the session lasts. The editor's thread reads
// what it found under its lock.
//
// Each end has a key of the session (wire.dh_key); the host's net.Host
// admits only the keys the server introduced, of a role of their own in the
// repository, whose claim is the Ed25519 signature of the guest's device
// key over both keys of the session (collab_claim), so the host records the
// edits of a guest under a key it proved.

COLLAB_PROTOCOL :: 0x4d49434c // of the hosts of sessions: datagrams of any other application are ignored
COLLAB_CLAIM :: vcs.NOISE_PROLOGUE+"-collab"
CONTROL_CHANNEL :: 0
PRESENCE_CHANNEL :: 1
CHUNK_CHANNEL :: 2            // the chunks of the files of the session (collab_chunks.odin)
COLLAB_GUESTS :: 32           // guests the server introduced to a host in one session
COLLAB_MAPPING_WAIT :: 3.0    // seconds a host waits for its router to map its port before it opens
COLLAB_PUNCH_EVERY :: 100*time.Millisecond
COLLAB_PUNCHES :: 5
COLLAB_LINK_SLICE :: 100*time.Millisecond
COLLAB_LINK_GRACE :: 5*time.Second
COLLAB_DIRECT_EVERY :: 5.0 // seconds between single-candidate path probes while relayed

@(private)
COLLAB_CHANNELS :: []wire.Channel_Desc{
    {kind=.Reliable,queue_bytes=256<<10},
    {kind=.Unreliable},
    {kind=.Reliable,queue_bytes=256<<10},
}

// What the server introduced to a host: a guest's device key, its role in
// the repository and the key of its session.
@(private)
Collab_Guest :: struct {key:vcs.Key,role:vcs.Role,dh:wire.Key}

// How far the thread of a session is.
@(private)
Collab_Step :: enum u8 {
    Working, // it asks the server
    Found,   // a guest: its disposable build is ready
    Met,     // a guest: the server introduced the host (link.peer)
    Open,    // a host: the session is open on the server at link.revision
    Failed,  // why says why
}

// The thread of a session that speaks with the team's server.
@(private)
Collab_Link :: struct {
    s:^store.Store,
    prepare:^Live_Open,
    seed:vcs.Tree_Export, // frozen personal index for a first join
    local_rev:vcs.Revision, // optional local workspace revision hint for pull_graph
    previous:^Live_Open, // borrowed until this job joins, before the window releases the old project
    engine,runs,build_root:string, // borrowed from the editor that is joining
    clone_folder:string, // owned (heap): when non-empty, pull the repository locally here before joining
    team:vcs.Team_Id,
    repo:vcs.Repo_Id,
    host:bool,
    virtual:bool,        // the network of a test: no echo
    dh:wire.Key,         // the public key of this end's session
    own:[vcs.SESSION_CANDIDATES-1]vcs.Session_Candidate,
    who:[128]u8,         // a guest: the host as asked (a name, or hex digits of its key)
    who_length:int,
    lu:^online.Live_Udp,
    stop:bool,           // atomic
    thread:^thread.Thread,
    lock:sync.Mutex,     // of what follows
    step:Collab_Step,
    why:[256]u8,
    why_length:int,
    probed:bool,         // the server's echo answered this end's UDP
    peer:remote.Live_Peer, // a guest: its host
    last_attempt:bool,    // keep this introduction until the last direct handshake ends
    decision:sync.Cond,
    direct,need_relay:bool,
    relay:wire.Address,
    host_key:vcs.Key,
    revision:vcs.Revision, // a host: what the session is open at
    offer:vcs.Revision,  // a host: a revision the editor asks the session to be open at; zero: none
    offered:vcs.Revision, // and the last it backed up and opened at, for the editor to tell the guests
    guests:[COLLAB_GUESTS]Collab_Guest, // a host: those the server introduced
    guest_count:int,
    roles_moved:u64,     // a host: a guest was introduced, or the roles of its guests were read again
    writes:bool,         // a host: it still writes in the repository
}

@(private)
collab_link_say :: proc(link:^Collab_Link,step:Collab_Step,why:="") {
    sync.mutex_lock(&link.lock)
    link.step=step
    if why!="" {link.why_length=copy(link.why[:],why)}
    sync.mutex_unlock(&link.lock)
}

@(private)
collab_link_step :: proc(link:^Collab_Link) -> (step:Collab_Step,why:string) {
    sync.mutex_lock(&link.lock)
    defer sync.mutex_unlock(&link.lock)
    return link.step,strings.clone(string(link.why[:link.why_length]),context.temp_allocator)
}

@(private)
collab_link_start :: proc(link:^Collab_Link) -> bool {
    c:=runtime.default_context()
    c.allocator,c.logger=runtime.heap_allocator(),context.logger
    link.writes=true
    link.thread=thread.create_and_start_with_poly_data(link,collab_link_run,c)
    return link.thread!=nil
}

@(private)
collab_link_stop :: proc(link:^Collab_Link) {
    sync.atomic_store(&link.stop,true)
    if link.thread!=nil {
        sync.mutex_lock(&link.lock)
        sync.cond_signal(&link.decision)
        sync.mutex_unlock(&link.lock)
        thread.join(link.thread)
        thread.destroy(link.thread)
        link.thread=nil
    }
}

@(private)
collab_link_free :: proc(link:^Collab_Link) {
    collab_link_stop(link)
    vcs.export_free(&link.seed)
    delete(link.clone_folder,runtime.heap_allocator())
    free(link)
}

@(private)
collab_link_run :: proc(link:^Collab_Link) {
    defer vcs.thread_end()
    defer free_all(context.temp_allocator)
    machine:remote.Machine
    if remote.machine_open(&machine,link.s)!=.None {
        collab_link_say(link,.Failed,"the Kai state of this machine does not open")
        return
    }
    defer remote.machine_close(&machine)
    if link.host && link.host_key!={} && machine.identity.key!=link.host_key {
        collab_link_say(link,.Failed,"The Kai device changed. Host the session again.")
        return
    }
    se:remote.Session
    defer remote.session_close(&se)
    if e:=remote.machine_connect(&machine,link.team,&se,&link.stop);e!=.None {
        collab_link_say(link,.Failed,fmt.tprintf("the team's server: %s",machine.why!=""?machine.why:remote.session_why(&se,e)))
        return
    }
    switch {
    case link.host: collab_link_host(link,&machine,&se)
    case link.prepare!=nil: collab_link_find(link,&machine,&se)
    case: collab_link_guest(link,&se)
    }
}

// The echo of the server is asked where this end's UDP comes from.
@(private)
collab_link_probe :: proc(link:^Collab_Link,se:^remote.Session) {
    if link.virtual {return}
    token,e:=remote.echo_token(se,link.team)
    if e!=.None {return}
    probed:=online.live_probe(link.lu,online.live_echo_address(se),token,&link.stop)
    sync.mutex_lock(&link.lock)
    link.probed=probed
    sync.mutex_unlock(&link.lock)
}

// A host: backs up the revision as this device's head, opens the session
// there, then hears the server until the session ends.
@(private)
collab_link_host :: proc(link:^Collab_Link,machine:^remote.Machine,se:^remote.Session) {
    if e:=remote.watch(se,link.team);e!=.None {
        collab_link_say(link,.Failed,fmt.tprintf("the team's server: %s",remote.session_why(se,e)))
        return
    }
    collab_link_probe(link,se)
    revision:=link.revision
    if why:=collab_link_open(link,machine,se,revision);why!="" {
        collab_link_say(link,.Failed,why)
        return
    }
    sync.mutex_lock(&link.lock)
    link.offered=revision
    sync.mutex_unlock(&link.lock)
    collab_link_say(link,.Open)
    defer online.live_relay_close(link.lu,se)
    // Introductions can overlap. Each guest keeps its own retry interval.
    punches:[COLLAB_GUESTS]struct {
        addresses:[vcs.SESSION_CANDIDATES]wire.Address,
        left:int,
        sent:time.Tick,
    }
    for !sync.atomic_load(&link.stop) {
        free_all(context.temp_allocator)
        sync.mutex_lock(&link.lock)
        offer:=link.offer
        link.offer={}
        sync.mutex_unlock(&link.lock)
        for &p in punches[:link.guest_count] {
            if p.left==0 || time.tick_since(p.sent)<COLLAB_PUNCH_EVERY {continue}
            online.live_punch(link.lu,p.addresses[:])
            p.left-=1
            p.sent=time.tick_now()
        }
        if offer!={} {
            // What the guests switch to comes from the server: the host backs it up first.
            if why:=collab_link_open(link,machine,se,offer);why!="" {
                collab_link_say(link,.Failed,why)
                return
            }
            sync.mutex_lock(&link.lock)
            link.offered=offer
            sync.mutex_unlock(&link.lock)
        }
        event,e:=remote.event_wait(se,COLLAB_LINK_SLICE,grace=COLLAB_LINK_GRACE)
        if e!=.None {
            collab_link_say(link,.Failed,"The connection to the team's server was lost. The session ended.")
            return
        }
        // The restored watch replays the announcement, but may have missed role changes.
        if event.lost {event.kind=.Team}
        #partial switch event.kind {
        case .Session_Data:
            if event.team!=link.team {continue}
            for g,k in link.guests[:link.guest_count] {
                if g.dh!=event.dh || g.role<.Reader {continue}
                if time.tick_since(punches[k].sent)>=10*time.Second {
                    online.live_punch(link.lu,punches[k].addresses[:])
                    punches[k].sent=time.tick_now()
                }
                online.live_relay_deliver(link.lu,se,&event)
                break
            }
        case .Session_Meet:
            g:=event.guest
            if g.repo!=link.repo {continue}
            sync.mutex_lock(&link.lock)
            at:=-1
            for x,k in link.guests[:link.guest_count] {
                if x.key==g.key {at=k}
            }
            if at<0 && link.guest_count<COLLAB_GUESTS {
                at=link.guest_count
                link.guest_count+=1
            }
            if at>=0 {link.guests[at]={key=g.key,role=g.role,dh=g.dh}}
            link.roles_moved+=1
            sync.mutex_unlock(&link.lock)
            if at<0 {continue}
            p:=&punches[at]
            p^={left=COLLAB_PUNCHES,sent=time.tick_now()}
            for c,i in g.candidates[:g.count] {p.addresses[i]=online.live_address(c)}
            online.live_punch(link.lu,p.addresses[:])
        case .Team:
            o,_,oe:=remote.team_read(se,link.team)
            if oe!=.None {
                collab_link_say(link,.Failed,remote.session_why(se,oe))
                return
            }
            sync.mutex_lock(&link.lock)
            for &x in link.guests[:link.guest_count] {
                x.role=authority.team_repo_peer(&o,link.repo,x.key)?authority.team_repo_role(&o,link.repo,x.key):.None
            }
            link.writes=authority.team_repo_role(&o,link.repo,machine.identity.key)>=.Writer
            link.roles_moved+=1
            sync.mutex_unlock(&link.lock)
        }
    }
    // Closing this watch ends its session after queued notices reach Kai.
}

// Backs up revision as this device's head and opens the session there: ""
// or why not.
@(private)
collab_link_open :: proc(link:^Collab_Link,machine:^remote.Machine,se:^remote.Session,revision:vcs.Revision) -> string {
    if _,e:=ka.backup(link.s,machine,{team=link.team,repo=link.repo},revision,cancel=&link.stop);e!=.None {
        return fmt.tprintf("the working copy did not go up to the team's server: %s",machine.why!=""?machine.why:vcs.error_text(e))
    }
    sync.mutex_lock(&link.lock)
    own,dh:=link.own,link.dh
    sync.mutex_unlock(&link.lock)
    count:=0
    for c in own {if c.port!=0 {count+=1}}
    if e:=remote.live_open(se,link.team,link.repo,revision,dh,own[:count]);e!=.None {
        return fmt.tprintf("the team's server did not open the session: %s",remote.session_why(se,e))
    }
    sync.mutex_lock(&link.lock)
    link.revision=revision
    sync.mutex_unlock(&link.lock)
    return ""
}

// Pin the device key and revision before starting the potentially long local build.
@(private)
collab_link_find :: proc(link:^Collab_Link,machine:^remote.Machine,se:^remote.Session) {
    list:[]remote.Live_Session
    if link.prepare.host!={} && link.prepare.revision=={} {
        why:string
        list,why=live_reopen_wait(link,se)
        if why!="" {collab_link_say(link,.Failed,why);return}
    } else {
        e:vcs.Error
        list,e=remote.live_list(se,link.team,link.repo)
        if e!=.None {
            collab_link_say(link,.Failed,e==.Unauthorized?"the live sessions of a repository are for the members of its team with a role in it: ask an admin for one":fmt.tprintf("the team's server: %s",remote.session_why(se,e)))
            return
        }
    }
    o:authority.Team
    if link.prepare.host=={} {o,_,_=remote.team_read(se,link.team)}
    who:=string(link.who[:link.who_length])
    found:=-1
    matches:=0
    for x,k in list {
        if x.host==machine.identity.key || x.repo!=link.repo {continue}
        if link.prepare.host!={} {
            if x.host!=link.prepare.host {continue}
        } else if !collab_member_named(&o,x.host,who) {continue}
        found=k
        matches+=1
    }
    switch {
    case matches==0 && who=="": collab_link_say(link,.Failed,"nobody hosts a session of this project now")
    case matches==0: collab_link_say(link,.Failed,fmt.tprintf("%s hosts no session of this project now",who))
    case matches>1: collab_link_say(link,.Failed,"several members host a session of this project: name the host, by its name or the first hex digits of its key")
    }
    if matches!=1 {return}
    if list[found].revision=={} || list[found].dh=={} {
        collab_link_say(link,.Failed,"Kai returned an incomplete live session")
        return
    }
    link.prepare.host=list[found].host
    // A kept guest builds what its host named. A newer one arrives the same way.
    if !link.prepare.kept {link.prepare.revision=list[found].revision}
    link.prepare.session=list[found].dh
    live_download(link,machine,se)
}

@(private)
collab_link_guest :: proc(link:^Collab_Link,se:^remote.Session) {
    if link.last_attempt {
        if e:=remote.watch(se,link.team);e!=.None {
            collab_link_say(link,.Failed,remote.session_why(se,e))
            return
        }
    }
    if !link.need_relay {collab_link_probe(link,se)}
    count:=0
    for c in link.own {if c.port!=0 {count+=1}}
    peer,je:=remote.live_join(se,link.team,link.repo,link.host_key,link.dh,link.own[:count])
    if je!=.None {
        collab_link_say(link,.Failed,fmt.tprintf("the session could not be joined: %s",remote.session_why(se,je)))
        return
    }
    sync.mutex_lock(&link.lock)
    link.peer=peer
    if !link.need_relay || peer.revision!=link.revision {link.step=.Met}
    sync.mutex_unlock(&link.lock)
    if peer.revision!=link.revision {return}
    // The host punches toward this end as it connects: this one sends first too.
    addresses:=make([dynamic]wire.Address,context.temp_allocator)
    for c in peer.candidates[:peer.count] {append(&addresses,online.live_address(c))}
    online.live_punch(link.lu,addresses[:])
    if !link.last_attempt {return}
    sync.mutex_lock(&link.lock)
    for !link.direct && !link.need_relay && !sync.atomic_load(&link.stop) {
        sync.cond_wait(&link.decision,&link.lock)
    }
    relay:=link.need_relay
    sync.mutex_unlock(&link.lock)
    if !relay || sync.atomic_load(&link.stop) {return}
    if e:=online.live_relay_open(link.lu,se,link.team);e!=.None {
        collab_link_say(link,.Failed,fmt.tprintf("The direct connection failed and Kai could not relay it: %s",remote.session_why(se,e)))
        return
    }
    defer online.live_relay_close(link.lu,se)
    at,ok:=wire.address_relay(online.live_echo_address(se),peer.dh)
    if !ok {collab_link_say(link,.Failed,"The Kai relay address was invalid");return}
    sync.mutex_lock(&link.lock)
    link.relay,link.step=at,.Met
    sync.mutex_unlock(&link.lock)
    for !sync.atomic_load(&link.stop) {
        free_all(context.temp_allocator)
        event,e:=remote.event_wait(se,COLLAB_LINK_SLICE,grace=COLLAB_LINK_GRACE)
        sync.mutex_lock(&link.lock)
        direct:=link.direct
        sync.mutex_unlock(&link.lock)
        if direct {return}
        if e!=.None {
            collab_link_say(link,.Failed,"The connection to the Kai relay was lost. Join again.")
            return
        }
        // A host watch that reopens has a new hub slot. The hub drops
        // every relay to the old slot, even when this guest stayed online.
        if event.kind==.Sessions && event.repo==link.repo {
            next,join:=remote.live_join(se,link.team,link.repo,link.host_key,link.dh,link.own[:count])
            if join==.Missing || join==.Unreachable {continue}
            if join!=.None || next.dh!=peer.dh || online.live_relay_open(link.lu,se,link.team)!=.None {
                collab_link_say(link,.Failed,"The host's relay could not be restored. Join again.")
                return
            }
        }
        if event.kind==.Session_Data && event.team==link.team && event.dh==peer.dh {
            online.live_relay_deliver(link.lu,se,&event)
        }
    }
}

// Whether the member key is who names: "" anyone, a name, person@device or
// at least 4 hex digits that begin its key.
@(private)
collab_member_named :: proc(o:^authority.Team,key:vcs.Key,who:string) -> bool {
    if who=="" {return true}
    digits:[64]u8
    k:=key
    hex:=vcs.hex_text(k[:],digits[:])
    if len(who)>=4 && strings.has_prefix(hex,strings.to_lower(who,context.temp_allocator)) {return true}
    for m in o.members {
        if m.key!=key {continue}
        if who==m.name || who==fmt.tprintf("%s@%s",m.name,m.device) {return true}
    }
    return false
}

// ---------------------------------------------------------------- the keys of a session

// What a guest signs with its device key: the domain and both keys of the session.
@(private)
collab_claim_message :: proc(host,guest:wire.Key) -> (message:[len(COLLAB_CLAIM)+64]u8) {
    h,g:=host,guest
    copy(message[:],COLLAB_CLAIM)
    copy(message[len(COLLAB_CLAIM):],h[:])
    copy(message[len(COLLAB_CLAIM)+32:],g[:])
    return
}

// A guest: the claim it presents to its host, signed with the device key of its store.
@(private)
collab_claim :: proc(s:^Session,host,guest:wire.Key) -> (claim:[size_of(vcs.Signature)]u8,ok:bool) {
    identity,e:=ka.identity_load(&s.store)
    defer crypto.zero_explicit(&identity,size_of(identity))
    if e!=.None {return}
    private:ed25519.Private_Key
    if !ed25519.private_key_set_bytes(&private,identity.seed[:]) {return}
    defer ed25519.private_key_clear(&private)
    message:=collab_claim_message(host,guest)
    ed25519.sign(&private,message[:],claim[:])
    return claim,true
}

// Whether claim is key's signature over both keys of the session.
@(private)
collab_claim_valid :: proc(key:vcs.Key,host,guest:wire.Key,claim:[]u8) -> bool {
    public:ed25519.Public_Key
    k:=key
    if len(claim)!=size_of(vcs.Signature) || !ed25519.public_key_set_bytes(&public,k[:]) {return false}
    message:=collab_claim_message(host,guest)
    return ed25519.verify(&public,message[:],claim)
}

// The host's net.Host admits the keys the server introduced, of a guest of a
// role of its own in the repository that proved its device key; a key it
// did not introduce yet waits for its introduction, which may come after the
// guest's handshake. On the worker of the host.
@(private)
collab_authorize :: proc(data:rawptr,peer:wire.Key,claim:[]u8) -> wire.Authorization {
    link:=(^Collab_Link)(data)
    sync.mutex_lock(&link.lock)
    defer sync.mutex_unlock(&link.lock)
    for x in link.guests[:link.guest_count] {
        if x.dh!=peer {continue}
        if x.role<.Reader || !collab_claim_valid(x.key,link.dh,peer,claim) {return {}}
        return {verdict=.Accept,class=.Member}
    }
    return {verdict=.Pending}
}

// The guest the host admitted as dh: its device key and role.
@(private)
collab_guest_of :: proc(link:^Collab_Link,dh:[]u8) -> (key:vcs.Key,role:vcs.Role,found:bool) {
    if len(dh)!=size_of(wire.Key) {return}
    sync.mutex_lock(&link.lock)
    defer sync.mutex_unlock(&link.lock)
    for &x in link.guests[:link.guest_count] {
        if string(x.dh[:])==string(dh) {return x.key,x.role,true}
    }
    return
}

// ---------------------------------------------------------------- the session and the project

@(private)
collab_own :: proc(st:^Collab_State) -> (own:[vcs.SESSION_CANDIDATES-1]vcs.Session_Candidate) {
    if st.virtual {return}
    invite:=wire.invite_make({},st.port,st.mapping_on?&st.mapping:nil)
    return collab_candidates(invite)
}

@(private)
collab_candidates :: proc(invite:wire.Invitation) -> (
    own:[vcs.SESSION_CANDIDATES-1]vcs.Session_Candidate,
) {
    routes:wire.Route_Collector
    wire.invite_routes(&routes,invite)
    for a,i in routes.addresses[:min(len(own),routes.diagnostics.collected)] {
        own[i]=online.live_candidate(a)
    }
    return
}

// Starts the thread of the session.
@(private)
collab_link_begin :: proc(s:^Session,st:^Collab_State,host:bool) -> bool {
    link:=st.link
    link^={s=&s.store,team=st.team,repo=st.repo,host=host,virtual=st.virtual,dh=st.dh.public,lu=&st.lu}
    link.own=collab_own(st)
    link.revision,link.host_key=st.revision,st.host_key
    // On a rebuild the previous route is still the best known one. A
    // fresh introduction and keys are mandatory even when reusing it.
    link.need_relay=!host && s.live!=nil && s.live.relayed
    link.last_attempt=st.rebound || st.virtual || link.need_relay
    return collab_link_start(link)
}

// Each frame of a host: the session opens once its router answered, and
// what the server says of its guests and of its revision is taken.
@(private)
collab_host_poll :: proc(s:^Session,st:^Collab_State,now:f64) {
    link:=st.link
    if link.thread==nil && link.step==.Working {
        if st.mapping_on && wire.mapping_poll(&st.mapping).phase==.Pending && now-st.started<COLLAB_MAPPING_WAIT {return}
        if !collab_link_begin(s,st,true) {collab_end(st,"no thread could be started to speak with the team's server")}
        return
    }
    step,why:=collab_link_step(link)
    #partial switch step {
    case .Failed:
        collab_end(st,why)
        return
    case .Open:
    case:
        return
    }
    sync.mutex_lock(&link.lock)
    moved,writes,offered:=link.roles_moved,link.writes,link.offered
    st.probed=link.probed
    sync.mutex_unlock(&link.lock)
    if !writes {
        collab_end(st,"this device writes in the repository no more: the session ended")
        return
    }
    // Losing write access requires a fresh snapshot. A local edit may still be in flight.
    if moved!=st.roles_seen {
        st.roles_seen=moved
        wire.host_authorize(&st.host)
        for &peer,i in st.peers {
            if i==0 || !peer.used || !peer.admitted {continue}
            key,role,found:=collab_guest_of(link,peer.dh[:])
            if !found {
                collab_disconnect(st,peer.connection,.Replaced)
                collab_peer_free(&peer)
                collab_roster_send(st)
                continue
            }
            if key!=peer.key || role<.Reader || peer.role>=.Writer && role==.Reader {
                peer.obsolete=true
                collab_disconnect(st,peer.connection,key==peer.key && role==.Reader?.Kicked:.Revoked)
                continue
            }
            if peer.role==role {continue}
            peer.role=role
            if peer.client!=0 {collab_welcome(&peer,i)}
        }
    }
    if st.phase==.Updating && offered==st.asked {
        kept:=false
        if offered!=st.revision {
            copy(st.live.bases[1:],st.live.bases[:])
            st.live.bases[0]=st.revision
            st.revision=offered
            st.publish_ms=time.duration_milliseconds(time.tick_since(st.publish_at))
            for &peer,i in st.peers {
                if i==0 || !peer.used || !peer.admitted {continue}
                collab_project_send(&peer,offered,peer.behind)
                kept|=peer.behind
            }
        }
        // Kept guests hold this World: what changed while the revision went up still travels.
        if kept {st.phase=.Joined} else {collab_host_ready(s,st)}
    }
    if st.phase==.Joined && st.built_late {live_built(s)}
}

@(private)
collab_publish :: proc(st:^Collab_State,working:vcs.Revision) {
    st.asked=working
    sync.mutex_lock(&st.link.lock)
    st.link.offer=working
    sync.mutex_unlock(&st.link.lock)
}

// Tells a guest which backed-up revision to build. keep: the World layout is
// the one it has, so it builds behind this connection and no scene follows.
@(private)
collab_project_send :: proc(peer:^Collab_Peer,revision:vcs.Revision,keep:=false) {
    m:[2+size_of(vcs.Revision)]u8
    m[0]=u8(Collab_Message.Project)
    r:=revision
    copy(m[1:],r[:])
    m[len(m)-1]=u8(keep)
    collab_queue(peer,m[:])
}

// Every route used the same source port. Reserve a different one before
// releasing it, then ask Kai to introduce this build on the new port.
@(private)
collab_guest_rebind :: proc(s:^Session,st:^Collab_State) {
    next:wire.Udp
    if !wire.udp_open(&next,wire.address_any6(0)) {
        collab_end(st,collab_error_text(.Transport))
        return
    }
    collab_link_stop(st.link)
    wire.worker_stop(&st.host)
    // The transport points at this socket across worker restarts.
    wire.udp_close(&s.live.udp)
    s.live.udp=next
    log.warnf("The host did not answer on UDP port %d. Retrying from %d.",st.port,next.address.port)
    st.port=int(next.address.port)
    st.rebound=true
    st.connect_asked,st.probed=false,false
    st.host_addresses={}
    st.role_in_repo=.None
    if !wire.worker_start(&st.host) || !collab_link_begin(s,st,false) {
        collab_end(st,"The guest connection could not restart")
    }
}

// Called only for silence from every candidate, never a denial or a
// disconnect after admission. A virtual network has no UDP port to rebind.
@(private)
collab_guest_retry :: proc(s:^Session,st:^Collab_State) -> bool {
    if st.phase!=.Connecting || !st.connect_asked {return false}
    if !st.rebound && !st.virtual && s.live!=nil && !st.link.need_relay {
        collab_guest_rebind(s,st)
        return true
    }
    link:=st.link
    sync.mutex_guard(&link.lock)
    if !link.last_attempt || link.step!=.Met || link.need_relay || link.direct {return false}
    link.step,link.need_relay,st.connect_asked=.Working,true,false
    sync.cond_signal(&link.decision)
    return true
}

// Only a confirmed direct datagram moves the connection. Once it did,
// release the guest watch and its route on the server.
@(private)
collab_guest_probe :: proc(st:^Collab_State,now:f64) {
    link:=st.link
    if !link.need_relay || link.direct || st.phase!=.Joined {return}
    connection:=st.peers[0].connection
    stats,ok:=wire.connection_stats(&st.host,connection)
    if !ok {return}
    if stats.address.kind!=.Relay {
        sync.mutex_guard(&link.lock)
        link.direct=true
        return
    }
    if now<st.probe_at {return}
    st.probe_at=now+COLLAB_DIRECT_EVERY
    for _ in st.host_addresses {
        a:=st.host_addresses[st.probe_index]
        st.probe_index=(st.probe_index+1)%len(st.host_addresses)
        if a.kind==.None {continue}
        wire.host_probe(&st.host,connection,a)
        break
    }
}

// Each frame of a guest: it finds the host, stands on its revision, then
// connects to it where the server said it is.
@(private)
collab_guest_poll :: proc(s:^Session,st:^Collab_State,now:f64) {
    link:=st.link
    step,why:=collab_link_step(link)
    switch step {
    case .Working,.Open:
    case .Failed:
        collab_end(st,why)
    case .Found:
    case .Met:
        if st.connect_asked {collab_guest_probe(st,now);return}
        st.connect_asked=true
        sync.mutex_lock(&link.lock)
        peer:=link.peer
        probed:=link.probed
        relay:=link.relay
        sync.mutex_unlock(&link.lock)
        if l:=s.live;l!=nil {
            if peer.revision=={} || peer.dh=={} || l.session!={} && l.session!=peer.dh {
                collab_end(st,"The host session changed while joining. Join again.")
                return
            }
            l.session=peer.dh
        }
        if live_guest(s) && peer.revision!=st.revision {
            // The same host published again during our build. Never connect
            // this World to a different revision.
            live_rejoin(s,st,peer.revision)
            return
        }
        st.probed,st.role_in_repo=probed,peer.role
        #assert(wire.CANDIDATES>=1+vcs.SESSION_CANDIDATES)
        addresses:[wire.CANDIDATES]wire.Address
        n:=0
        if st.at.kind!=.None {
            addresses[0]=st.at
            n=1
        }
        for c in peer.candidates[:peer.count] {
            if c.port==0 {continue}
            addresses[n]=online.live_address(c)
            n+=1
        }
        st.host_addresses=addresses
        if relay.kind==.Relay {
            addresses[0],n=relay,1
            st.probe_at=now+COLLAB_DIRECT_EVERY
        } else if n==0 && collab_guest_retry(s,st) {return}
        claim,signed:=collab_claim(s,peer.dh,st.dh.public)
        if !signed {
            collab_end(st,"the device key of this machine could not be read: join again")
            return
        }
        if n==0 || wire.host_connect_identity(&st.host,peer.dh,claim[:],..addresses[:n])!=.None {
            collab_end(st,collab_unreachable(st))
            return
        }
        st.peers[0].connected_at=now
    }
}

// ---------------------------------------------------------------- asked at the start

COLLAB_ASKED_WAIT :: 30.0 // seconds the editor waits for its project's team before what it was asked fails

// What --share or --join asked, which waits for the project's workspace to
// know its team: the watch of the team reads it after the first frames.
@(private)
Collab_Asked :: struct {
    role:Collab_Role,
    port:int,
    host:[64]u8,
    host_length:int,
    since:time.Tick,
    reopen:Live_Reopen,
    tried:time.Tick,
}

@(private)
collab_start_asked :: proc(s:^Session,options:Options) {
    c:=collab_of(s)
    if c==nil {return}
    reopen:=options.reopen
    if reopen.device!={} {
        if c.failure[0]!=0 {return}
        collab_name_set(s,base.text_get(reopen.name[:]))
    } else if options.name!="" {collab_name_set(s,options.name)}
    if options.share!=0 {
        c.asked={role=.Host,port=max(options.share,0),since=time.tick_now(),reopen=reopen}
    } else if options.join!="" {
        c.asked={role=.Guest,since=time.tick_now()}
        if options.join!="-" {c.asked.host_length=copy(c.asked.host[:],options.join)}
    }
}

// Each frame: what was asked starts once the project's team is known.
@(private)
collab_asked_poll :: proc(s:^Session,c:^Collab) {
    a:=&c.asked
    if a.role==.None {return}
    // The previous editor releases the workspace only after spawning this one.
    if k:=s.kai;a.reopen.device!={} && k!=nil && k.error==.Locked &&
       time.tick_since(a.tried)>=250*time.Millisecond {
        a.tried=time.tick_now()
        _=kai_attach(s,false)
    }
    if _,linked:=collab_link(s);!linked {
        if time.duration_seconds(time.tick_since(a.since))<COLLAB_ASKED_WAIT {return}
        why:=collab_error_text(.No_Team)
        if s.kai==nil || s.kai.state==nil {why=kai_missing(s)}
        if a.reopen.device!={} {live_reopen_failed(s,why)}
        else {log.errorf("the session could not start: %s",why)}
        a^={}
        return
    }
    error:Collab_Error
    if a.role==.Host {error=collab_host(s,a.port,"",reopen=a.reopen)} else {error=collab_join(s,string(a.host[:a.host_length]),"")}
    if error!=.None {
        if a.reopen.device!={} {live_reopen_failed(s,collab_error_text(error))}
        else {log.errorf("the session could not start: %s",collab_error_text(error))}
    }
    a^={}
}
