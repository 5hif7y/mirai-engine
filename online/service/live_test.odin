package service

import "core:net"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "mirai:kai"
import "mirai:kai/hub"
import "mirai:kai/remote"
import wire "mirai:net"
import "mirai:online"

@(test)
a_reconnected_guest_rejoins_before_resuming_relay_traffic :: proc(t:^testing.T) {
    x:=new(hub.Live_Team)
    defer free(x)
    ok:=hub.live_team(t,x,"kai-watch-resume",true)
    defer hub.live_team_close(x)
    if !ok {return}
    host,guest:=&x.ana.l,&x.cai.l
    team,repo:=x.team,x.repo
    for s in ([]^remote.Session{host,guest}) {
        if !testing.expect_value(t,remote.watch(s,team),kai.Error.None) {return}
    }
    hh,gh:=[32]u8{0=1},[32]u8{0=2}
    if !testing.expect_value(t,remote.live_open(host,team,repo,{0=1},hh,nil),kai.Error.None) {return}
    _,e:=remote.live_join(guest,team,repo,x.ana.identity.key,gh,nil)
    if !testing.expect_value(t,e,kai.Error.None) {return}
    lu:online.Live_Udp
    defer online.live_relay_close(&lu,guest)
    if !testing.expect_value(t,online.live_relay_open(&lu,guest,team),kai.Error.None) {return}
    kai.conn_close(guest.c)
    for {
        event,err:=remote.event_wait(guest,time.Second,3*time.Second)
        if !testing.expect_value(t,err,kai.Error.None) {return}
        if event.lost {break}
        if !testing.expect(t,event.kind!=.None) {return}
    }
    tr:=online.live_transport(&lu,{})
    target,_:=wire.address_relay(online.live_echo_address(guest),hh)
    testing.expect_value(t,tr.send(tr.data,{{target,{42}}}),1)
    received,seen:=hub.live_event(host,.Session_Data)
    testing.expect(t,seen && received.dh==gh && len(received.packet)==1 && received.packet[0]==42)

    // The host answers over the relay it was reached by, and what it sent last
    // reaches the guest though its session closes.
    sender:online.Live_Udp
    if !testing.expect_value(t,online.live_relay_deliver(&sender,host,&received),kai.Error.None) {return}
    back:=online.live_transport(&sender,{})
    target,_=wire.address_relay(online.live_echo_address(host),gh)
    testing.expect_value(t,back.send(back.data,{{target,{7}}}),1)
    online.live_relay_drain(&sender)
    online.live_relay_close(&sender,host)
    testing.expect_value(t,remote.live_close(host,team),kai.Error.None)
    received,seen=hub.live_event(guest,.Session_Data)
    testing.expect(t,seen && received.dh==hh && len(received.packet)==1 && received.packet[0]==7)
}

@(test)
a_session_hears_the_echo_through_its_own_udp :: proc(t:^testing.T) {
    x:=new(hub.Live_Team)
    defer free(x)
    ok:=hub.live_team(t,x,"kai-live-udp")
    defer hub.live_team_close(x)
    if !ok {return}
    socket,se:=net.make_bound_udp_socket(net.IP4_Loopback,0)
    if !testing.expect(t,se==nil) {return}
    defer net.close(socket)
    bound,_:=net.bound_endpoint(socket)
    // The probe of a session's transport hears the echo through the UDP of that session.
    token,te:=remote.echo_token(&x.ben.l,x.team)
    udp:wire.Udp
    if !testing.expect(t,wire.udp_open(&udp,wire.address_ip4(127,0,0,1,0))) {return}
    defer wire.udp_close(&udp)
    lu:online.Live_Udp
    tr:=online.live_transport(&lu,wire.udp_transport(&udp))
    Reader :: struct {tr:wire.Transport,stop:bool,other:int}
    reader:=Reader{tr=tr}
    th:=thread.create_and_start_with_poly_data(&reader,proc(r:^Reader) {
        incoming:[4][wire.PACKET_BYTES]u8
        for !sync.atomic_load(&r.stop) {
            batch:[4]wire.Datagram
            for &d,k in batch {d.bytes=incoming[k][:]}
            sync.atomic_add(&r.other,r.tr.receive(r.tr.data,batch[:]))
            time.sleep(time.Millisecond)
        }
    })
    echoed:=online.live_probe(&lu,online.live_echo_address(&x.ben.l),token)
    sync.atomic_store(&reader.stop,true)
    thread.join(th)
    thread.destroy(th)
    testing.expect(t,echoed,"the session's transport hears the echo")
    // A peer sees the punch from the very port the session uses for the echo and handshake.
    online.live_punch(&lu,{wire.address_from_endpoint(bound)})
    punch:[64]u8
    size,source,err:=net.recv_udp(socket,punch[:])
    testing.expect(t,err==nil && string(punch[:size])==online.LIVE_PUNCH && wire.address_from_endpoint(source)==udp.address)
    testing.expect_value(t,sync.atomic_load(&reader.other),0)
    testing.expect_value(t,te,kai.Error.None)
}
