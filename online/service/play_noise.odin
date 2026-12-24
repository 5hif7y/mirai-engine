package service

import "core:crypto/ed25519"
import "core:net"
import "core:sync"
import "core:thread"
import "core:time"
import "mirai:kai"
import "mirai:kai/authority"
import "mirai:kai/hub"
import wire "mirai:net"

PLAY_JOBS :: 64
PLAY_CONNS_PER_IP :: 2
PLAY_CONN_LIFE :: 10*time.Second
PLAY_CONN_FRAMES :: 8
HTTP_JOBS :: 16

@(private)
Service_Listener :: struct {
    listener:net.TCP_Socket,
    port:int,
    accept:^thread.Thread,
    jobs:[PLAY_JOBS]Service_Job,
    sv:^Service,
    run:proc(j:^Service_Job),
}

@(private)
Service_Job :: struct {
    sv:^Service,
    socket:net.TCP_Socket,
    ip:kai.Ip,
    accepted:time.Tick,
    handed_off:bool,
    closing:bool,
    worker:^thread.Thread,
}

@(private)
service_start :: proc(h:^Service_Listener,sv:^Service,ep:net.Endpoint,
                      run:proc(j:^Service_Job)) -> bool {
    h.sv,h.run=sv,run
    ok:bool
    if h.listener,ok=kai.socket_listen(ep);!ok {return false}
    bound,e:=net.bound_endpoint(h.listener)
    if e!=nil {net.close(h.listener);return false}
    h.port=bound.port
    h.accept=thread.create_and_start_with_poly_data(h,service_accept,hub.server_context(sv))
    if h.accept==nil {net.close(h.listener);return false}
    return true
}

@(private)
service_stop :: proc(h:^Service_Listener) {
    if h.accept==nil {return}
    hub.wake_listener(h.listener,h.port)
    hub.connection_join(&h.accept)
    net.close(h.listener)
    for &j in h.jobs {hub.connection_join(&j.worker)}
}

@(private)
service_accept :: proc(h:^Service_Listener) {
    sv:=h.sv
    play:=h==&sv.play
    jobs:=h.jobs[:play?PLAY_JOBS:HTTP_JOBS]
    defer kai.thread_end()
    for {
        socket,ep,e:=net.accept_tcp(h.listener)
        if sync.atomic_load(&sv.stopping) {
            if e==nil {net.close(socket)}
            return
        }
        if e!=nil {continue}
        ip:=kai.ip_of(ep.address)
        bucket:=hub.rate_ip(ip)
        same:=0
        slot:^Service_Job
        for &j in jobs {
            if j.worker==nil || thread.is_done(j.worker) || play && sync.atomic_load(&j.closing) {
                slot=&j
                if !play {break}
            } else if play && hub.rate_ip(j.ip)==bucket {
                same+=1
            }
        }
        if slot==nil || same>=PLAY_CONNS_PER_IP {net.close(socket);continue}
        hub.connection_join(&slot.worker)
        slot^={sv=sv,socket=socket,ip=ip,accepted=time.tick_now()}
        slot.worker=thread.create_and_start_with_poly_data(slot,h.run,hub.server_context(sv))
        if slot.worker==nil {net.close(socket)}
    }
}

@(private)
play_run :: proc(j:^Service_Job) {
    defer kai.thread_end()
    sv:=j.sv
    key:ed25519.Private_Key
    defer ed25519.private_key_clear(&key)
    if !ed25519.private_key_set_bytes(&key,sv.identity.seed[:]) {net.close(j.socket);return}
    c:wire.Play_Conn
    kai.socket_tune(j.socket)
    budget :: proc(j:^Service_Job) -> time.Duration {
        return min(wire.PLAY_TIMEOUT,PLAY_CONN_LIFE-time.tick_since(j.accepted))
    }
    if !wire.play_accept(&c,j.socket,&key,budget(j)) {return}
    defer wire.play_close(&c)
    // A client can reconnect as soon as it sees EOF, before the worker has exited.
    defer sync.atomic_store(&j.closing,true)
    for _ in 0..<PLAY_CONN_FRAMES {
        if sync.atomic_load(&sv.stopping) {return}
        c.timeout=budget(j)
        f:wire.Play_Frame
        if !wire.play_recv(&c,&f) || sync.atomic_load(&sv.stopping) {return}
        if time.tick_since(j.accepted)>=PLAY_CONN_LIFE {return}
        f.status=play_status(play_dispatch(sv,&f,kai.Key(c.peer),j.ip))
        c.timeout=budget(j)
        if !wire.play_send(&c,&f) {return}
        free_all(context.temp_allocator)
    }
}

@(private)
play_dispatch :: proc(sv:^Service,f:^wire.Play_Frame,device:kai.Key,ip:kai.Ip) -> authority.Error {
    sync.rw_mutex_shared_lock(&sv.fence)
    defer sync.rw_mutex_shared_unlock(&sv.fence)
    switch f.msg {
    case .Echo_Token:
        if !echo_issue(sv,ip,&f.echo) {return .Busy}
    case .Inspect:
        status:=match_play(sv,{invite_token=f.invite_token},ip) or_return
        m:=&status.m
        match_admit_check(m,time.to_unix_seconds(time.now()),true) or_return
        f.preview={([16]u8)(m.game_id),([16]u8)(m.release_id),([16]u8)(m.match_id)}
    case .Join:
        _,e:=match_play(sv,f.join,ip,&f.admission,device)
        return e
    case .Announce,.Renew,.Poll,.Close:
        reply:=match_host(sv,f.msg,&f.lease,device,ip) or_return
        f.invite_token,f.expires_at,f.poll=reply.invite_token,reply.expires_at,reply.poll
    }
    return .None
}

@(private)
play_status :: proc(e:authority.Error) -> wire.Play_Status {
    #partial switch e {
    case .None: return .Ok
    case .Invalid_Argument: return .Invalid
    case .Unauthorized: return .Unauthorized
    case .Too_Large: return .Full
    case .Busy,.Conflict: return .Busy
    case .Missing: return .Missing
    case .Expired: return .Expired
    case .Gone: return .Gone
    case .Stale: return .Stale
    }
    return .Failed
}
