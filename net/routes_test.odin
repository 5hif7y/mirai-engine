package mirai_net

import "core:testing"

@(test)
routes_normalize_and_preserve_the_first_source :: proc(t:^testing.T) {
    r:Route_Collector
    local:=address_loopback(6300)
    v6:=Address{kind=.IP6,port=6300,ip={0=0x20,1=1,15=1}}
    mapped:=Address{kind=.IP6,port=6300,ip={10=255,11=255,12=127,15=1}}
    dirty:=local
    dirty.zone,dirty.ip[9],dirty.peer[0]=4,1,2
    for c in ([]Route_Candidate{
        {local,.Manual},{mapped,.Lan},{dirty,.Observed_Ip4},
        {v6,.Global_Ip6},{v6,.Manual},
        {{},.Manual},{address_loopback(0),.Lan},{address_any6(90),.Global_Ip6},
        {address_ip4(0,0,0,0,1),.Mapped_Pcp},
        {{kind=.IP6,port=1,ip={10=255,11=255}},.Manual},
    }) {route_add(&r,c)}
    testing.expect_value(t,r.diagnostics,
        Route_Diagnostics{collected=2,duplicates=3,invalid=5,ipv4=1,ipv6=1})
    testing.expect(t,r.addresses[0]==local && r.sources[0]==.Manual)
    testing.expect(t,r.addresses[1]==v6 && r.sources[1]==.Global_Ip6)
}

@(test)
routes_keep_both_families_even_at_capacity :: proc(t:^testing.T) {
    for ip6_first in ([2]bool{false,true}) {
        for count in ([3]int{CANDIDATES,CANDIDATES+1,ROUTE_CAPACITY+2}) {
            r:Route_Collector
            v4,v6:=address_loopback(1),address_loopback6(1)
            for i in 0..<count {
                a:=ip6_first?v6:v4
                a.port=u16(i+1)
                route_add(&r,{a,.Manual})
            }
            other:=ip6_first?v4:v6
            testing.expect(t,route_add(&r,{other,.Manual}))
            d:=r.diagnostics
            testing.expect_value(t,d.collected,min(count+1,ROUTE_CAPACITY))
            testing.expect_value(t,d.truncated,count+1-d.collected)
            testing.expect_value(t,d.overflow,d.collected-CANDIDATES)
            testing.expect(t,min(d.ipv4,d.ipv6)==1 && d.ipv4+d.ipv6==d.collected)
            testing.expect_value(t,r.addresses[CANDIDATES-1],other)
            for a,i in r.addresses[:d.collected] {
                if a!=other {testing.expect_value(t,int(a.port),i<CANDIDATES?i+1:i)}
            }
        }
    }
    // Additional addresses of a single interface cannot crowd out another source.
    crowded:Route_Collector
    for i in 0..<ROUTE_CAPACITY {route_add(&crowded,{address_loopback(i+1),.Lan})}
    for source in Candidate_Source {
        if source!=.Lan {route_add(&crowded,{address_loopback(100+int(source)),source})}
    }
    active:bit_set[Candidate_Source]
    for source in crowded.sources[:CANDIDATES] {active+={source}}
    for source in Candidate_Source {testing.expect(t,source in active)}
    testing.expect(t,size_of(Route_Collector)<=1024 && size_of(Attempt)<=4096)
}

// Translate the client's real candidates to Sim_Network slots. The server is endpoint zero.
@(private="file")
Route_Link :: struct {inner:Transport,addresses:[7]Address}

@(test)
five_routes_race_and_only_an_authentic_response_wins :: proc(t:^testing.T) {
    for method in ([2]Candidate_Source{.Mapped_Pcp,.Mapped_Natpmp}) {
        w:Test_World;test_world_init(&w,7);defer test_world_destroy(&w)
        key:=test_key(17)
        server:=test_host(&w,{mode=.Server,invite=key,channels={{kind=.Reliable}}})
        client:=test_host(&w,{mode=.Client,invite=test_invited(key),channels={{kind=.Reliable}}})
        v6:=Address{kind=.IP6,port=27500,ip={0=0x20,1=1,15=1}}
        link:=Route_Link{inner=client.desc.transport,addresses={
            v6,{},address_ip4(10,1,1,1,27500),address_ip4(192,168,1,1,27500),
            address_ip4(203,0,113,7,31000),address_ip4(203,0,113,7,41500),
            address_ip4(203,0,113,7,42800),
        }}
        client.desc.transport={data=&link,
            send=proc(data:rawptr,batch:[]Datagram) -> int {
                link:=(^Route_Link)(data)
                for &packet in batch {
                    for address,i in link.addresses {
                        if packet.address==address {packet.address=address_memory(i);break}
                    }
                }
                return link.inner.send(link.inner.data,batch)
            },
            receive=proc(data:rawptr,batch:[]Datagram) -> int {
                link:=(^Route_Link)(data)
                count:=link.inner.receive(link.inner.data,batch)
                for &packet in batch[:count] {packet.address=link.addresses[packet.address.port]}
                return count
            },
        }
        r:Route_Collector
        for source,i in ([4]Candidate_Source{.Manual,.Lan,.Observed_Ip4,method}) {
            route_add(&r,{link.addresses[2+i],source})
        }
        route_add(&r,{v6,.Global_Ip6})
        testing.expect_value(t,r.diagnostics.collected,5)
        testing.expect_value(t,host_connect(client,..r.addresses[:5]),Error.None)
        host_update(client,0)
        for slot in ([5]int{0,2,3,4,5}) {testing.expect_value(t,w.sim.endpoints[slot].count,1)}
        // The mapping is silent. A decoy sends a damaged Response with a correct checksum.
        host_update(server,0)
        packet:[PACKET_BYTES]u8
        size,_,ok:=test_receive_one(link.inner,packet[:])
        if !testing.expect(t,ok && size==RESPONSE_BYTES) {return}
        bad:=packet
        bad[9]~=1
        checksum_write(bad[:size],client.back.key)
        test_send_one(sim_endpoint_transport(&w.sim,2),address_memory(1),bad[:size])
        test_send_one(server.desc.transport,address_memory(1),packet[:size])
        host_update(client,0)
        joined:=host_poll(client)
        testing.expect(t,len(joined)==1 && joined[0].kind==.Connected)
        testing.expect_value(t,host_stats(client).packets_invalid,u64(1))
        testing.expect_value(t,client.back.peers[0].address,v6)
        test_step(&w,2)
        server.desc.transport=sim_endpoint_transport(&w.sim,6)
        message_send(server,0,0,{1})
        host_publish(server,1)
        test_step(&w,4)
        testing.expect_value(t,client.back.peers[0].address,link.addresses[6])
    }
}

@(test)
overflow_and_refresh_share_one_connect_deadline :: proc(t:^testing.T) {
    Mode :: enum {Silent,Denied,Refresh,Refresh_Timeout,Unreachable}
    for mode in Mode {
        w:Test_World;test_world_init(&w,ROUTE_CAPACITY+2);defer test_world_destroy(&w)
        key:=test_key(29)
        server:=test_host(&w,{mode=.Server,invite=key,channels={{kind=.Reliable}}})
        client:=test_host(&w,{mode=.Client,invite=test_invited(key),channels={{kind=.Reliable}},
                             connect_timeout=0.6})
        targets:[ROUTE_CAPACITY]Address
        for &target,i in targets {target=address_memory(i+2)}
        if mode==.Silent || mode==.Denied {targets[ROUTE_CAPACITY-1]=address_memory(0)}
        testing.expect_value(t,host_connect(client,..targets[:]),Error.None)
        message_send(client,0,0,{7})
        host_update(client,0)
        testing.expect_value(t,w.sim.stats.sent,u64(CANDIDATES))
        testing.expect_value(t,w.sim.endpoints[0].count,0)
        if mode==.Denied {
            for i in 0..<CANDIDATES {
                server.desc.transport=sim_endpoint_transport(&w.sim,2+i)
                handshake_deny(server,address_memory(1),client.back.peers[0].salt,.Denied_Version)
                transport_flush(server)
            }
            server.desc.transport=sim_endpoint_transport(&w.sim,0)
        }
        if mode==.Refresh || mode==.Refresh_Timeout {
            next:=mode==.Refresh?address_memory(0):address_memory(2)
            testing.expect_value(t,host_refresh_routes(client,next),Error.None)
            testing.expect_value(t,host_refresh_routes(client,address_memory(3)),Error.None)
            w.now=0.05
            host_update(client,w.now)
            testing.expect_value(t,w.sim.stats.sent,u64(CANDIDATES))
        }
        early:=0
        joined:=false
        reason:Disconnect_Reason
        for _ in 0..<45 {
            test_step(&w)
            for command in host_poll(server) {if command.kind==.Message {early+=1}}
            for command in host_poll(client) {
                if command.kind==.Connected {joined=true}
                if command.kind==.Disconnected {reason=command.reason}
            }
            if joined || reason!=.None {break}
        }
        switch mode {
        case .Silent: testing.expect(t,w.now>=0.3 && w.now<0.5)
        case .Denied: testing.expect(t,w.now<0.1)
        case .Refresh: testing.expect(t,w.now>=0.2 && w.now<0.3)
        case .Refresh_Timeout,.Unreachable:
            testing.expect(t,!joined && reason==.Connect_Timeout && w.now<=0.6+TEST_STEP)
            count:=mode==.Unreachable?4*CANDIDATES:CANDIDATES+2
            testing.expect_value(t,w.sim.stats.sent,u64(count))
            continue
        }
        testing.expectf(t,joined && reason==.None && early==1,"%v, %v, early %d",mode,reason,early)
    }
}
