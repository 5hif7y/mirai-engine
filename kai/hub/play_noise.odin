package hub

import "core:crypto/ed25519"
import "core:net"
import "core:sync"
import "core:thread"
import "mirai:kai"
import "mirai:kai/authority"
import wire "mirai:net"

@(private)
Service_Listener :: struct {
    listener:net.TCP_Socket,
    port:int,
    accept:^thread.Thread,
    jobs:[16]Service_Job,
    sv:^Server,
    run:proc(j:^Service_Job),
}

@(private)
Service_Job :: struct {
    sv:^Server,
    socket:net.TCP_Socket,
    ip:kai.Ip,
    handed_off:bool,
    worker:^thread.Thread,
}

@(private)
service_start :: proc(h:^Service_Listener,sv:^Server,ep:net.Endpoint,
                      run:proc(j:^Service_Job)) -> bool {
    h.sv,h.run=sv,run
    ok:bool
    if h.listener,ok=kai.socket_listen(ep);!ok {return false}
    bound,e:=net.bound_endpoint(h.listener)
    if e!=nil {net.close(h.listener);return false}
    h.port=bound.port
    h.accept=thread.create_and_start_with_poly_data(h,service_accept,server_context(sv))
    if h.accept==nil {net.close(h.listener);return false}
    return true
}

@(private)
service_stop :: proc(h:^Service_Listener) {
    if h.accept==nil {return}
    wake_listener(h.listener,h.port)
    connection_join(&h.accept)
    net.close(h.listener)
    for &j in h.jobs {connection_join(&j.worker)}
}

@(private)
service_accept :: proc(h:^Service_Listener) {
    sv:=h.sv
    defer kai.thread_end()
    for {
        socket,ep,e:=net.accept_tcp(h.listener)
        if sync.atomic_load(&sv.stopping) {
            if e==nil {net.close(socket)}
            return
        }
        if e!=nil {continue}
        started:=false
        for &j in h.jobs {
            if j.worker!=nil && !thread.is_done(j.worker) {continue}
            connection_join(&j.worker)
            j={sv=sv,socket=socket,ip=kai.ip_of(ep.address)}
            j.worker=thread.create_and_start_with_poly_data(&j,h.run,server_context(sv))
            started=j.worker!=nil
            break
        }
        if !started {net.close(socket)}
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
    if !wire.play_accept(&c,j.socket,&key) {return}
    defer wire.play_close(&c)
    for !sync.atomic_load(&sv.stopping) {
        f:wire.Play_Frame
        if !wire.play_recv(&c,&f) || sync.atomic_load(&sv.stopping) {return}
        f.status=play_status(play_dispatch(sv,&f,kai.Key(c.peer),j.ip))
        if !wire.play_send(&c,&f) {return}
        free_all(context.temp_allocator)
    }
}

@(private)
play_dispatch :: proc(sv:^Server,f:^wire.Play_Frame,device:kai.Key,ip:kai.Ip) -> authority.Error {
    sync.rw_mutex_shared_lock(&sv.fence)
    defer sync.rw_mutex_shared_unlock(&sv.fence)
    switch f.msg {
    case .Echo_Token:
        if !echo_issue(sv,ip,&f.echo) {return .Busy}
    case .Join:
        _,e:=match_play(sv,f.join,ip,&f.admission,device)
        return e
    case .Announce,.Renew,.Poll,.Close:
        kinds:=kai.PLAY_HOST_MSG
        reply:=match_host(sv,kinds[f.msg],&f.lease,device,ip) or_return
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
