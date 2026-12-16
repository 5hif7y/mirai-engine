package hub

import "core:crypto"
import "core:fmt"
import "core:net"
import "core:sync"
import "core:thread"
import "core:time"
import "mirai:kai"
import wire "mirai:net"

// The Kai TCP port also serves UDP observation. Live sessions store the endpoint
// on their connection slot. Play returns it to the probing socket. Both protocols
// share the response budget and never send more bytes than the request contained.

ECHO_RATE :: 16    // datagrams of one address answered in a second
ECHO_SOURCES :: 64 // addresses whose rate is kept; the oldest goes for a new one

@(private)
Echo_Source :: struct {address:net.Address,second:time.Tick,count:int}

@(private)
Echo :: struct {
    socket:net.UDP_Socket,
    open:bool,
    thread:^thread.Thread,
    lock:sync.Mutex,
    play:[256]struct {token:[16]u8,ip:kai.Ip,issued:time.Tick},
    sources:[ECHO_SOURCES]Echo_Source, // the thread's
}

// Binds the echo on the port of the server's TCP, at its host.
@(private)
echo_start :: proc(sv:^Server,address:net.Address) -> (why:string,ok:bool) {
    socket,e:=net.make_bound_udp_socket(address,sv.port)
    if e!=nil {return fmt.tprintf("UDP port %d is taken: choose another --port, or free it for the echo of live sessions",sv.port),false}
    return echo_start_socket(sv,socket)
}

@(private)
echo_start_socket :: proc(sv:^Server,socket:net.UDP_Socket) -> (why:string,ok:bool) {
    net.set_option(socket,.Receive_Timeout,RECEIVE_SLICE)
    sv.echo.socket,sv.echo.open=socket,true
    sv.echo.thread=thread.create_and_start_with_poly_data(sv,echo_run,server_context(sv))
    if sv.echo.thread==nil {
        echo_stop(sv)
        return "the server's thread does not start: memory ran out",false
    }
    return "",true
}

// Once the server stops: the thread sees it within RECEIVE_SLICE.
@(private)
echo_stop :: proc(sv:^Server) {
    if sv.echo.thread!=nil {
        thread.join(sv.echo.thread)
        thread.destroy(sv.echo.thread)
    }
    if sv.echo.open {net.close(sv.echo.socket)}
    sv.echo={}
}

@(private)
PLAY_ECHO_LIFE :: 5*time.Second
@(private)
PLAY_ECHO_PER_IP :: 4

@(private)
echo_issue :: proc(sv:^Server,ip:kai.Ip,out:^wire.Play_Echo_Token) -> bool {
    ec:=&sv.echo
    sync.mutex_lock(&ec.lock)
    defer sync.mutex_unlock(&ec.lock)
    now:=time.tick_now()
    bucket:=rate_ip(ip)
    slot,count:=0,0
    for &x,i in ec.play {
        if x.token=={} || time.tick_diff(x.issued,now)>=PLAY_ECHO_LIFE {
            slot=i
            continue
        }
        if rate_ip(x.ip)==bucket {
            count+=1
            if count>=PLAY_ECHO_PER_IP {return false}
        }
        victim:=&ec.play[slot]
        if victim.token!={} && time.tick_diff(x.issued,victim.issued)>0 {slot=i}
    }
    crypto.rand_bytes(out.token[:])
    if out.token=={} {return false}
    ec.play[slot]={out.token,ip,now}
    out.port=u16le(sv.port)
    return true
}

@(private)
echo_valid :: proc(ec:^Echo,ip:kai.Ip,token:[16]u8) -> bool {
    sync.mutex_lock(&ec.lock)
    defer sync.mutex_unlock(&ec.lock)
    // A lost reply can be retried from the same host during observation.
    for x in ec.play {
        if x.token==token && x.ip==ip {return time.tick_since(x.issued)<PLAY_ECHO_LIFE}
    }
    return false
}

@(private)
echo_run :: proc(sv:^Server) {
    defer kai.thread_end()
    ec:=&sv.echo
    buffer:[64]u8
    for !sync.atomic_load(&sv.stopping) {
        n,from,e:=net.recv_udp(ec.socket,buffer[:])
        if e!=nil {continue}
        if token,ok:=wire.play_echo_probe_read(buffer[:n]);ok {
            if !echo_allowed(ec,from.address) || !echo_valid(ec,kai.ip_of(from.address),token) {
                continue
            }
            reply,valid:=wire.play_echo_reply(token,wire.address_from_endpoint(from))
            if valid {net.send_udp(ec.socket,reply[:],from)}
            continue
        }
        if n!=kai.ECHO_BYTES || string(buffer[:5])!=kai.ECHO_PROBE {continue}
        token:[kai.ECHO_TOKEN]u8
        copy(token[:],buffer[5:n])
        if token=={} || !echo_allowed(ec,from.address) {continue}
        seen:=echo_candidate(from)
        found:=false
        sync.mutex_lock(&sv.lock)
        for &x in sv.slots {
            if !x.open || !x.proved || x.live.token!=token {continue}
            if time.tick_diff(time.tick_now(),x.live.token_until)>0 {
                x.live.echoed=seen
                found=true
            }
            break
        }
        sync.mutex_unlock(&sv.lock)
        if !found {continue}
        copy(buffer[:5],kai.ECHO_REPLY)
        net.send_udp(ec.socket,buffer[:n],from)
    }
}

// Whether one more datagram of address is answered this second.
@(private)
echo_allowed :: proc(ec:^Echo,address:net.Address) -> bool {
    now:=time.tick_now()
    oldest:=0
    for &x,k in ec.sources {
        if x.count>0 && x.address==address {
            if time.tick_diff(x.second,now)>=time.Second {x.second,x.count=now,0}
            x.count+=1
            return x.count<=ECHO_RATE
        }
        if x.count==0 || time.tick_diff(x.second,ec.sources[oldest].second)>0 {oldest=k}
    }
    ec.sources[oldest]={address,now,1}
    return true
}

// An endpoint as a candidate of a live session: IPv4 as ::ffff:a.b.c.d.
@(private)
echo_candidate :: proc(from:net.Endpoint) -> (c:kai.Session_Candidate) {
    return {kai.ip_of(from.address),u16le(from.port)}
}
