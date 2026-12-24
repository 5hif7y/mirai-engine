package online

import "core:testing"
import wire "mirai:net"

@(test)
a_full_or_closed_relay_leaves_room_for_direct_peers :: proc(t:^testing.T) {
    sim:wire.Sim_Network
    if !testing.expect(t,wire.sim_network_init(&sim,{})) {return}
    defer wire.sim_network_destroy(&sim)
    other:=wire.sim_endpoint_transport(&sim,1)
    lu:Live_Udp
    tr:=live_transport(&lu,wire.sim_endpoint_transport(&sim,0))
    r:=new(Relay)
    defer free(r)
    lu.relay,r.node=r,wire.address_loopback(7350)
    through,_:=wire.address_relay(r.node,{0=8})
    direct:=wire.address_memory(1)
    for _ in r.incoming.packets {
        testing.expect(t,packet_put(&r.incoming,through.peer,{1}))
        testing.expect(t,packet_put(&r.out,through.peer,{2}))
    }
    testing.expect(t,!packet_put(&r.incoming,through.peer,{1}))
    testing.expect_value(t,other.send(other.data,{{wire.address_memory(0),{3}}}),1)
    bytes:[2][wire.PACKET_BYTES]u8
    batch:=[2]wire.Datagram{{bytes=bytes[0][:]},{bytes=bytes[1][:]}}
    testing.expect_value(t,tr.receive(tr.data,batch[:]),2)
    testing.expect(t,batch[0].address==through && batch[0].bytes[0]==1)
    testing.expect(t,batch[1].address==direct && batch[1].bytes[0]==3)
    for _ in 0..<2 {
        testing.expect_value(t,tr.send(tr.data,{{through,{4}},{direct,{5}}}),1)
        batch[0].bytes=bytes[0][:]
        testing.expect_value(t,other.receive(other.data,batch[:1]),1)
        testing.expect(t,batch[0].bytes[0]==5)
        lu.relay=nil
    }
    testing.expect_value(t,live_relay_stats(&lu).dropped,u64(2))
}
