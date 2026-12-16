package multiplayer

import "core:crypto"
import "core:crypto/ed25519"
import "core:encoding/hex"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "mirai:host"
import "mirai:core"
import wire "mirai:net"
import "mirai:std/base"

@(private) ONLINE_LEASE_SECONDS :: 90.0
@(private) ONLINE_RENEW_SECONDS :: ONLINE_LEASE_SECONDS/3

@(private)
Online_Match :: struct {
    service:[257]u8,
    account_identity:[512]u8,
    game_id,release_id,match_id:[16]u8,
    hub_key,host_key,host_dh:wire.Key,
    token:wire.Key,
    signing:ed25519.Private_Key,
    epoch,seq:u64,
    expires_at:i64, // Hub timestamp for ticket admission only
    lease_until:f64, // session clock
    invite_status:wire.Play_Status,
    ledger:wire.Ticket_Ledger,
    code:[1024]u8,
    revoked,closed,announcing,joined:bool,
    next_poll,next_renew,retry,echo_until,probe_at:f64,
    observed:wire.Address,
    probing,probed:bool,

    worker:^thread.Thread,
    wake:sync.Sema,
    lock:sync.Mutex,
    pending:bool, // frame only
    done,stop:bool,
    job,final:Play_Job,
}

@(private)
Play_Job :: struct {
    msg:wire.Play_Msg,
    lease:wire.Play_Lease,
    port:int,
    dual:bool,
    mapped,observed,echo_server:wire.Address,
    result:wire.Play_Frame,
    ok,wrong_build:bool,
    code:[1024]u8,
}

@(private)
read_hex :: proc(text:string,dst:[]u8) -> bool {
    if len(text)!=len(dst)*2 {return false}
    _,ok:=hex.decode_into_buffer(transmute([]u8)text,dst)
    return ok
}

@(private)
online_flags :: proc(w:^Open_Request,launch:^host.Launch) -> bool {
    flags:=[6]string{"--account-identity","--play-service","--match-join",
                     "--guest-name","--game-id","--release-id"}
    for flag in flags {
        at,on:=host.launch_flag(launch,flag)
        if !on {continue}
        value,ok:=host.launch_value(launch,at)
        if !ok || value=="" {return false}
        switch flag {
        case "--account-identity": if !base.text_set(w.account_identity[:],value) {return false}
        case "--play-service": if !base.text_set(w.play_service[:],value) {return false}
        case "--match-join": if !base.text_set(w.match_join[:],value) {return false}
        case "--guest-name": w.guest_name=guest_profile(value,0).display_name
        case "--game-id": if !read_hex(value,w.game_id[:]) {return false}
        case "--release-id": if !read_hex(value,w.release_id[:]) {return false}
        }
    }
    return online_options_valid(w)
}

@(private)
online_options_valid :: proc(w:^Open_Request) -> bool {
    if w.account_identity[0]!=0 && !w.host_online && w.match_join[0]==0 {return false}
    if w.match_join[0]!=0 && (w.server || w.connect[0]!=0 || w.host_online) {return false}
    return !w.host_online || !w.invite && w.connect[0]==0 && w.game_id!={} && w.release_id!={}
}

// A configured pin always wins, including when a join code supplies its own service.
@(private)
join_read :: proc(w:^Open_Request) -> (code:wire.Play_Join_Code,ok:bool) {
    service:=base.text_get(w.play_service[:])
    if service!="" {
        at:=strings.index(service,"#")
        if at<=0 || !wire.play_service_valid(service[:at]) ||
           !base.text_set(code.service[:],service[:at]) ||
           !read_hex(service[at+1:],code.hub_key[:]) || code.hub_key=={} {return {},false}
    }
    if w.host_online {return code,service!=""}
    join,decoded:=wire.play_code_decode(strings.trim_space(base.text_get(w.match_join[:])))
    if !decoded || service!="" && join.hub_key!=code.hub_key {return {},false}
    if service!="" {join.service=code.service}
    return join,true
}

@(private)
account_read :: proc(key:^ed25519.Private_Key,path:string) -> bool {
    file,e:=os.open(path,{.Read})
    if e!=nil {return false}
    defer os.close(file)
    size,se:=os.file_size(file)
    seed:wire.Key
    if se!=nil || size!=len(seed) {return false}
    defer crypto.zero_explicit(&seed,size_of(seed))
    n,re:=os.read_full(file,seed[:])
    return re==nil && n==len(seed) && ed25519.private_key_set_bytes(key,seed[:])
}

@(private)
play_routes :: proc(j:^Play_Job) -> wire.Play_Routes {
    r:wire.Route_Collector
    if j.observed.kind!=.None {
        wire.route_add(&r,{j.observed,j.observed.kind==.IP4?.Observed_Ip4:.Global_Ip6})
    }
    invite:=wire.invite_make({},j.port,nil,j.dual)
    invite.public=j.mapped
    wire.invite_routes(&r,invite)
    return {u8(r.diagnostics.collected),r.addresses}
}

@(private)
punch_routes :: proc(udp:^wire.Udp,paths:^wire.Play_Routes) -> (r:wire.Route_Collector) {
    transport:=wire.udp_transport(udp)
    batch:[wire.ROUTE_CAPACITY]wire.Datagram
    marker:=[1]u8{0}
    for a in paths.routes[:paths.route_count] {
        if udp.dual || a.kind==.IP4 {wire.route_add(&r,{a,.Manual})}
    }
    n:=r.diagnostics.collected
    for a,i in r.addresses[:n] {batch[i]={a,marker[:]}}
    if n>0 {transport.send(transport.data,batch[:n])}
    return
}

@(private)
play_request :: proc(m:^Online_Match,j:^Play_Job,peer:wire.Address,
                     identity:^ed25519.Private_Key) -> bool {
    req:=wire.Play_Frame{msg=j.msg}
    switch j.msg {
    case .Inspect: return false
    case .Echo_Token:
    case .Join: req.join={m.token,m.host_dh,play_routes(j)}
    case .Announce,.Renew,.Poll,.Close:
        req.lease=j.lease
        if j.msg==.Announce || j.msg==.Renew {
            r:=play_routes(j)
            req.lease.routes,req.lease.route_count=r.routes,r.route_count
        }
        if !wire.play_lease_sign(j.msg,&req.lease,&m.signing) {return false}
    }
    c:wire.Play_Conn
    if !wire.play_dial(&c,peer,m.hub_key,identity) {return false}
    defer wire.play_close(&c)
    out:=&j.result
    if !wire.play_send(&c,&req) || !wire.play_recv(&c,out) || out.msg!=j.msg {return false}
    if out.status!=.Ok {return true}
    switch j.msg {
    case .Echo_Token:
        j.echo_server=peer
        j.echo_server.port=u16(out.echo.port)
    case .Join:
        t:=out.admission.ticket
        if t.guest_session_key!=m.host_dh || m.account_identity[0]!=0 && t.is_guest!=0 ||
           !wire.ticket_verify(t,m.hub_key,t.host_key,t.game_id,t.release_id,1,
                              time.to_unix_seconds(time.now())) {return false}
        j.wrong_build=m.game_id!={} && m.game_id!=t.game_id ||
                      m.release_id!={} && m.release_id!=t.release_id
        if j.wrong_build {return false}
    case .Announce:
        text:=wire.play_code_encode({m.service,m.hub_key,out.invite_token},context.temp_allocator)
        if text=="" || !base.text_set(j.code[:],text) {return false}
    case .Inspect: return false
    case .Poll,.Close,.Renew:
    }
    return true
}

// Only the worker resolves names, loads credentials, enumerates interfaces and uses TCP.
// The mailbox lock never spans I/O. A final close follows any in-flight operation.
@(private)
play_worker :: proc(t:^thread.Thread) {
    m:=(^Online_Match)(t.data)
    device:ed25519.Private_Key
    defer ed25519.private_key_clear(&device)
    identity:=&m.signing
    valid:=true
    if m.account_identity[0]!=0 {
        valid=account_read(&device,base.text_get(m.account_identity[:]))
        identity=&device
    }
    peer:wire.Address
    for {
        sync.sema_wait(&m.wake)
        sync.mutex_lock(&m.lock)
        stop:=m.stop
        j:=stop?m.final:m.job
        sync.mutex_unlock(&m.lock)
        if stop && j.msg!=.Close {return}
        if valid && peer.kind==.None {
            a,b,_:=net.resolve(base.text_get(m.service[:]))
            if a.address!=nil {peer=wire.address_from_endpoint(a)}
            else if b.address!=nil && j.dual {peer=wire.address_from_endpoint(b)}
        }
        j.ok=valid && peer.kind!=.None && play_request(m,&j,peer,identity)
        free_all(context.temp_allocator)
        if stop {return}
        if !j.ok {peer={}}
        sync.mutex_lock(&m.lock)
        m.job,m.done=j,true
        sync.mutex_unlock(&m.lock)
        if j.msg==.Join {return}
    }
}

@(private)
online_start :: proc(s:^Net_Session,code:wire.Play_Join_Code,desc:^wire.Host_Desc) -> bool {
    if s.desc.max_clients>int(max(u16)) {return false}
    online_reap(s,true)
    m,err:=new(Online_Match,s.allocator)
    if err!=nil {return false}
    s.online=m
    m.service,m.hub_key,m.token=code.service,code.hub_key,code.token
    m.account_identity=s.wanted.account_identity
    m.game_id,m.release_id,m.epoch=s.wanted.game_id,s.wanted.release_id,1
    made:bool
    desc.identity,made=wire.dh_key()
    if !made || !ed25519.private_key_generate(&m.signing) {return false}
    m.host_dh=desc.identity.public
    ed25519.private_key_public_bytes(&m.signing,m.host_key[:])
    if s.mode==.Server {
        desc.authorize={data=s,check=match_authorize}
        desc.connected_claim=true
        crypto.rand_bytes(m.match_id[:])
        if !s.invite_lan {s.mapping_on=wire.mapping_start(&s.mapping,u16(s.port),s.allocator)}
    }
    context.allocator=s.allocator
    m.worker=thread.create(play_worker)
    if m.worker==nil {return false}
    m.worker.data=m
    thread.start(m.worker)
    return true
}

@(private)
play_snapshot :: proc(s:^Net_Session,msg:wire.Play_Msg) -> (j:Play_Job) {
    m:=s.online
    j.msg,j.port,j.dual,j.observed=msg,int(s.udp.address.port),s.udp.dual,m.observed
    if msg==.Echo_Token || msg==.Join {return}
    m.seq+=1
    j.lease={
        match_id=m.match_id,game_id=m.game_id,release_id=m.release_id,
        host_key=m.host_key,host_dh=m.host_dh,epoch=u64le(m.epoch-u64(m.revoked)),
        seq=u64le(m.seq),max_players=u16le(s.desc.max_clients),current_players=u16le(s.connections),
        guests_allowed=u8(!s.account_only),joining_open=u8(!s.joining_closed),revoke=u8(m.revoked),
    }
    if s.mapping_on && (msg==.Announce || msg==.Renew) {
        if status:=wire.mapping_poll(&s.mapping);status.phase==.Mapped {j.mapped=status.external}
    }
    return
}

@(private)
play_submit :: proc(s:^Net_Session,msg:wire.Play_Msg) {
    m:=s.online
    m.job=play_snapshot(s,msg)
    m.done,m.pending=false,true
    if msg==.Announce {m.announcing=true}
    sync.sema_post(&m.wake)
}

@(private)
play_closed :: proc(m:^Online_Match,status:=wire.Play_Status.Ok) {
    m.closed,m.code,m.invite_status=true,{},status
    m.expires_at,m.lease_until,m.probing,m.announcing=0,0,false,false
}

@(private)
play_apply :: proc(s:^Net_Session,j:^Play_Job) -> bool {
    m:=s.online
    reply:=&j.result
    status:=j.ok?reply.status:wire.Play_Status.Failed
    if j.msg==.Echo_Token {
        if m.revoked {return true}
        if status!=.Ok {
            m.probed,m.observed=true,{}
            return true
        }
        s.host.play_echo={server=j.echo_server,token=reply.echo.token}
        m.probing,m.echo_until,m.probe_at=true,s.now+0.75,0
        return true
    }
    if j.msg==.Join {
        if status!=.Ok {return false}
        a:=&reply.admission
        routes:=punch_routes(&s.udp,&a.host_routes)
        n:=routes.diagnostics.collected
        claim:=wire.ticket_bytes(a.ticket)
        m.joined=n>0 && wire.host_connect_identity(&s.host,a.host_dh,claim[:],
                                                   ..routes.addresses[:n])==.None
        return m.joined
    }
    if status==.Expired || status==.Gone || j.msg==.Close && (status==.Ok || status==.Missing) {
        play_closed(m,status)
    } else if status!=.Ok {
        if j.msg==.Announce && !m.revoked {
            play_closed(m,status)
            core.report(s.problems,core.NONE,"net.invite",
                        "Could not create an invite (%v). Check the play service and retry.",status)
            return true
        }
        if status==.Missing {m.announcing=true}
        m.retry=s.now+1.5
    } else if !m.revoked {
        if j.msg==.Poll {
            if !s.joining_closed {
                for &g in reply.poll.pending_guests[:reply.poll.count] {
                    punch_routes(&s.udp,&g.paths)
                }
            }
        } else {
            m.expires_at=i64(reply.expires_at)
            m.lease_until=s.now+ONLINE_LEASE_SECONDS
            if j.msg==.Announce {m.code,m.announcing=j.code,false}
            m.next_renew=s.now+ONLINE_RENEW_SECONDS
            if j.lease.guests_allowed!=u8(!s.account_only) ||
               j.lease.joining_open!=u8(!s.joining_closed) {m.next_renew=0}
        }
        m.next_poll=s.now+1.5
    }
    return true
}

@(private)
online_poll :: proc(s:^Net_Session) {
    if s.retiring!=nil {online_reap(s,false)}
    m:=s.online
    if m==nil || m.worker==nil || m.closed || m.joined {return}
    if m.pending {
        if !sync.mutex_try_lock(&m.lock) {return}
        ready:=m.done
        sync.mutex_unlock(&m.lock)
        if !ready {return}
        m.pending=false
        if !play_apply(s,&m.job) {
            why:=wire.play_problem(m.job.result.status)
            if m.job.wrong_build {
                why="Different game or version. Paste this code in Mirai Multiplayer "+
                    "to install the matching build."
            } else if !m.job.ok {
                why="Cannot verify the match. Check your connection to Play and retry."
            }
            session_fail(s,s.allocator,why)
            return
        }
        if m.closed || m.joined {return}
    }
    if m.lease_until!=0 && s.now>=m.lease_until {
        play_closed(m,.Expired)
        return
    }
    if s.now<m.retry {return}
    if m.revoked {
        if !m.announcing && m.lease_until==0 {play_closed(m)}
        else {play_submit(s,.Close)}
        return
    }
    if !m.probed {
        if !m.probing {play_submit(s,.Echo_Token);return}
        echo:=&s.host.play_echo
        if echo.observed.kind==.None && s.now<m.echo_until {
            if s.now>=m.probe_at {
                probe:=wire.play_echo_probe(echo.token)
                udp:=wire.udp_transport(&s.udp)
                batch:=[1]wire.Datagram{{echo.server,probe[:]}}
                udp.send(udp.data,batch[:])
                m.probe_at=s.now+0.25
            }
            return
        }
        m.observed,m.probed,m.probing=echo.observed,true,false
        echo^={}
    }
    if s.mode==.Client {play_submit(s,.Join)}
    else if m.lease_until==0 || m.announcing {play_submit(s,.Announce)}
    else if s.now>=m.next_renew {play_submit(s,.Renew)}
    else if s.now>=m.next_poll {play_submit(s,.Poll)}
}

host_revoke_invite :: proc(s:^Net_Session) -> bool {
    if s==nil || s.mode!=.Server || s.online==nil || s.online.revoked || s.online.closed {
        return false
    }
    m:=s.online
    m.epoch+=1
    m.revoked,m.retry,m.code=true,0,{}
    s.host.play_echo={}
    return true
}

host_invite_create :: proc(s:^Net_Session) -> bool {
    if s==nil || s.mode!=.Server || s.online==nil || !s.online.closed {return false}
    m:=s.online
    crypto.rand_bytes(m.match_id[:])
    if !m.revoked {m.epoch+=1}
    m.closed,m.revoked,m.retry,m.invite_status=false,false,0,.Ok
    m.probed,m.observed=false,{}
    s.host.play_echo={}
    return true
}

join_code :: proc(s:core.Ref(Net_Session)) -> string {
    if s.ptr==nil || s.online==nil {return ""}
    return base.text_get(s.online.code[:])
}

// Frame-side close leaves a self-contained final job for teardown or the next online start.
@(private)
online_end :: proc(s:^Net_Session) {
    m:=s.online
    if m==nil {return}
    if m.worker!=nil {
        if s.mode==.Server && !m.closed && (m.announcing || m.lease_until!=0) {
            m.final=play_snapshot(s,.Close)
        }
        sync.mutex_lock(&m.lock)
        m.stop=true
        sync.mutex_unlock(&m.lock)
        sync.sema_post(&m.wake)
    }
    s.retiring,s.online=m,nil
    online_reap(s,false)
}

@(private)
online_reap :: proc(s:^Net_Session,wait:bool) {
    m:=s.retiring
    if m==nil {return}
    if m.worker!=nil {
        if !wait && !thread.is_done(m.worker) {return}
        thread.join(m.worker)
        thread.destroy(m.worker)
    }
    crypto.zero_explicit(m,size_of(Online_Match))
    free(m,s.allocator)
    s.retiring=nil
}
