package mirai_net

import "core:testing"
import "core:time"

@(test)
port_mapping_pcp_and_natpmp_codecs_reject_mismatched_or_truncated_replies :: proc(t:^testing.T) {
    nonce:=[12]u8{0=1,11=255}
    local:=address_ip4(192,168,2,4,0)
    external:=address_ip4(8,8,8,8,17950)
    request:=portmap_pcp_request(local,7950,external,nonce,3600)
    testing.expect(t,request[0]==2 && request[1]==1 && request[18]==255 && request[19]==255)
    testing.expect(t,portmap_get16(request[40:42])==7950 && portmap_get16(request[42:44])==17950 && portmap_get32(request[4:8])==3600)
    request[1]=0x81
    parsed,seconds,ok:=portmap_pcp_response(request[:],7950,nonce)
    testing.expect(t,ok && parsed==external && seconds==3600)
    for size in 0..<60 {_,_,ok=portmap_pcp_response(request[:size],7950,nonce);testing.expect(t,!ok)}
    _,_,ok=portmap_pcp_response(request[:],7951,nonce);testing.expect(t,!ok)
    request[24]=request[24]~1
    _,_,ok=portmap_pcp_response(request[:],7950,nonce);testing.expect(t,!ok)
    request[24]=request[24]~1;request[3]=2
    _,_,ok=portmap_pcp_response(request[:],7950,nonce);testing.expect(t,!ok)
    nat_request:=portmap_natpmp_request(7950,17950,3600)
    testing.expect(t,nat_request[0]==0 && nat_request[1]==1 && portmap_get16(nat_request[4:6])==7950 && portmap_get16(nat_request[6:8])==17950)
    nat:[16]u8;nat[1]=129
    portmap_put16(nat[8:10],7950);portmap_put16(nat[10:12],17950);portmap_put32(nat[12:16],3600)
    port,life,valid:=portmap_natpmp_response(nat[:],7950)
    testing.expect(t,valid && port==17950 && life==3600)
    for size in 0..<16 {_,_,ok=portmap_natpmp_response(nat[:size],7950);testing.expect(t,!ok)}
    _,_,ok=portmap_natpmp_response(nat[:],7951);testing.expect(t,!ok)
    nat[3]=1;_,_,ok=portmap_natpmp_response(nat[:],7950);testing.expect(t,!ok)
    // A TCP port (Kai's): PCP names protocol 6, NAT-PMP takes opcode 2 and answers 130, and a
    // reply for the other protocol is not taken.
    tcp:=portmap_pcp_request(local,7350,external,nonce,3600,.TCP)
    testing.expect_value(t,tcp[36],u8(6))
    tcp[1]=0x81
    _,_,ok=portmap_pcp_response(tcp[:],7350,nonce,.TCP);testing.expect(t,ok)
    _,_,ok=portmap_pcp_response(tcp[:],7350,nonce,.UDP);testing.expect(t,!ok)
    nat_tcp:=portmap_natpmp_request(7350,7350,3600,.TCP)
    testing.expect_value(t,nat_tcp[1],u8(2))
    nat={};nat[1]=130
    portmap_put16(nat[8:10],7350);portmap_put16(nat[10:12],7350);portmap_put32(nat[12:16],3600)
    _,_,ok=portmap_natpmp_response(nat[:],7350,.TCP);testing.expect(t,ok)
    _,_,ok=portmap_natpmp_response(nat[:],7350,.UDP);testing.expect(t,!ok)
}

@(test)
port_mapping_rejects_non_public_addresses :: proc(t:^testing.T) {
    m:Port_Mapping
    testing.expect(t,!mapping_start(&m,7950,gateway=address_loopback(5351),protocol=Port_Protocol(2)))
    defer mapping_close(&m)
    for a in ([]Address{address_ip4(10,0,0,1,7950),address_loopback(7950),address_ip4(100,64,0,1,7950),address_ip4(192,168,1,1,7950),address_ip4(224,0,0,1,7950)}) {testing.expect(t,!address_global(a))}
}

@(test)
port_mapping_worker_maps_renews_and_releases_pcp :: proc(t:^testing.T) {
    router:Udp
    if !testing.expect(t,udp_open(&router,address_loopback(0))) {return}
    defer udp_close(&router)
    m:Port_Mapping
    if !testing.expect(t,mapping_start(&m,7950,context.allocator,router.address)) {return}
    defer mapping_close(&m)
    packet:[1200]u8
    maps,releases:=0,0
    start:=time.tick_now()
    for portmap_seconds(start)<3 {
        size,from,got:=udp_receive(&router,packet[:])
        if got && size==60 && packet[0]==2 && packet[1]==1 {
            life:=portmap_get32(packet[4:8])
            if life==0 {releases+=1} else {
                maps+=1;packet[1]=0x81
                portmap_put32(packet[4:8],1)
                portmap_put16(packet[42:44],17950)
                for &byte in packet[44:60] {byte=0}
                packet[54]=255;packet[55]=255
                packet[56],packet[57],packet[58],packet[59]=8,8,8,8
                udp_send(&router,from,packet[:size])
            }
        }
        status:=mapping_poll(&m)
        if maps>=2 && status.phase==.Mapped {
            testing.expect(t,status.method==.PCP && status.external==address_ip4(8,8,8,8,17950))
            mapping_stop(&m)
        }
        if releases>0 && mapping_poll(&m).phase==.Closed {break}
        time.sleep(time.Millisecond)
    }
    testing.expectf(t,maps>=2 && releases>0,"maps %d releases %d status %v",maps,releases,mapping_poll(&m))
}

@(test)
port_mapping_worker_falls_back_to_natpmp_and_cancels_pending_work :: proc(t:^testing.T) {
    router:Udp
    if !testing.expect(t,udp_open(&router,address_loopback(0))) {return}
    defer udp_close(&router)
    m:Port_Mapping
    if !testing.expect(t,mapping_start(&m,7950,context.allocator,router.address)) {return}
    defer mapping_close(&m)
    packet:[1200]u8
    pcp,maps,releases:=0,0,0
    start:=time.tick_now()
    for portmap_seconds(start)<3 {
        size,from,got:=udp_receive(&router,packet[:])
        if got {
            if size==60 && packet[0]==2 {
                pcp+=1
                failure:[24]u8;failure[0]=2;failure[1]=0x81;failure[3]=1
                udp_send(&router,from,failure[:])
            } else if size==2 && packet[0]==0 && packet[1]==0 {
                reply:[12]u8;reply[1]=128;reply[8],reply[9],reply[10],reply[11]=8,8,4,4
                udp_send(&router,from,reply[:])
            } else if size==12 && packet[0]==0 && packet[1]==1 {
                if portmap_get32(packet[8:12])==0 {releases+=1} else {
                    maps+=1
                    reply:[16]u8;reply[1]=129
                    copy(reply[8:10],packet[4:6]);portmap_put16(reply[10:12],27950);portmap_put32(reply[12:16],3600)
                    udp_send(&router,from,reply[:])
                }
            }
        }
        status:=mapping_poll(&m)
        if status.phase==.Mapped {
            testing.expect(t,status.method==.NAT_PMP && status.external==address_ip4(8,8,4,4,27950))
            mapping_stop(&m)
        }
        if releases>0 && mapping_poll(&m).phase==.Closed {break}
        time.sleep(time.Millisecond)
    }
    testing.expectf(t,pcp>0 && maps>0 && releases>0,"pcp %d maps %d releases %d",pcp,maps,releases)
    mapping_close(&m)
    if !testing.expect(t,mapping_start(&m,7950,context.allocator,router.address)) {return}
    start=time.tick_now();mapping_close(&m)
    testing.expect(t,portmap_seconds(start)<1 && mapping_poll(&m).phase==.Closed)
}

@(test)
port_mapping_worker_leaves_natpmp_on_its_error_reply :: proc(t:^testing.T) {
    for protocol in Port_Protocol {
        router:Udp
        if !testing.expect(t,udp_open(&router,address_loopback(0))) {return}
        defer udp_close(&router)
        m:Port_Mapping
        if !testing.expect(t,mapping_start(&m,7950,context.allocator,router.address,protocol)) {return}
        defer mapping_close(&m)
        opcodes:=NATPMP_OPCODE
        packet:[1200]u8
        refused:=false
        refused_at:time.Tick
        unavailable:=-1.0
        start:=time.tick_now()
        for portmap_seconds(start)<4 && unavailable<0 {
            if size,from,got:=udp_receive(&router,packet[:]);got {
                if size==60 && packet[0]==2 {
                    failure:[24]u8;failure[0]=2;failure[1]=0x81;failure[3]=1
                    udp_send(&router,from,failure[:])
                } else if size==2 && packet[0]==0 && packet[1]==0 {
                    reply:[12]u8;reply[1]=128;reply[8],reply[9],reply[10],reply[11]=8,8,4,4
                    udp_send(&router,from,reply[:])
                } else if size==12 && packet[0]==0 && packet[1]==opcodes[protocol] && portmap_get32(packet[8:12])!=0 {
                    failure:[16]u8;failure[1]=128+opcodes[protocol];failure[3]=2
                    copy(failure[8:10],packet[4:6])
                    udp_send(&router,from,failure[:])
                    if !refused {refused,refused_at=true,time.tick_now()}
                }
            }
            if mapping_poll(&m).phase==.Unavailable && refused {
                unavailable=portmap_seconds(refused_at)
            }
            time.sleep(time.Millisecond)
        }
        testing.expectf(t,refused && unavailable>=0 && unavailable<PORTMAP_ANSWER_SECONDS,"%v: unavailable %.2f s after the NAT-PMP error",protocol,unavailable)
    }
}
