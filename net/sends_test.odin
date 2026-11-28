package mirai_net

import "base:runtime"
import "core:testing"
import "mirai:std/base"
import "mirai:std/jobs"

// Where each datagram a host hands its transport goes and how long it is, in order, in front of the transport
// it had.
@(private="file")
Send_Log :: struct {
    inner:Transport,
    back:^Back,
    to:[8192]u64,     // the slot of the connection it goes to, all ones for none
    length:[8192]u16,
    count:int,
    overflow:bool,
}
@(private="file")
send_log_install :: proc(log:^Send_Log,h:^Host) {
    log.inner,log.back=h.desc.transport,&h.back
    h.desc.transport.data=log
    h.desc.transport.send=proc(data:rawptr,batch:[]Datagram) -> int {
        log:=(^Send_Log)(data)
        for datagram in batch {
            if log.count==len(log.to) {log.overflow=true;break}
            peer:=peer_find(log.back,datagram.address)
            log.to[log.count],log.length[log.count]=peer!=nil?u64(peer.index):max(u64),u16(len(datagram.bytes))
            log.count+=1
        }
        return log.inner.send(log.inner.data,batch)
    }
    h.desc.transport.receive=proc(data:rawptr,batch:[]Datagram) -> int {
        log:=(^Send_Log)(data)
        return log.inner.receive(log.inner.data,batch)
    }
    h.desc.transport.wait,h.desc.transport.wake=nil,nil
}

// Requests an allocator serves, of any size.
@(private="file")
Alloc_Count :: struct {owner:runtime.Allocator,count:int}
@(private="file")
alloc_count_proc :: proc(data:rawptr,mode:runtime.Allocator_Mode,size,alignment:int,old_memory:rawptr,old_size:int,loc:=#caller_location) -> ([]byte,runtime.Allocator_Error) {
    c:=(^Alloc_Count)(data)
    if mode==.Alloc || mode==.Alloc_Non_Zeroed || mode==.Resize || mode==.Resize_Non_Zeroed {c.count+=1}
    return c.owner.procedure(c.owner.data,mode,size,alignment,old_memory,old_size,loc)
}

// What one run of a crowd towards many clients leaves to compare: the datagrams of the server, a digest of
// what each client was told, and the counters of the server.
@(private="file")
Send_Run :: struct {
    log:Send_Log,
    told:[16]u64,
    stats:[16]Connection_Stats,
    types:[2]Type_Stats,
    parallel_updates:u64,
    held:int,         // connections that stopped or waited at the end of an update that wrote at once
    allocations:int,  // by the server and the thread of the run, once the crowd moves
    converged,counted:bool,
}

@(private="file")
SEND_CLIENTS :: 12

// A crowd of 180 actors that changes every tick, sent by a server to SEND_CLIENTS clients over a lossy network,
// with its connections written at once on a job system of 3 threads (threaded) or on the thread alone; outbox:
// the datagrams each worker's outbox holds, 0 for SEND_OUTBOX.
@(private="file")
send_run :: proc(t:^testing.T,run:^Send_Run,threaded:bool,outbox:=0) {
    js:jobs.Job_System
    on:jobs.Worker_Ref
    if threaded {
        if !testing.expect(t,jobs.system_init(&js,{threads=3})) {return}
        on={&js,jobs.OWNER,nil}
    }
    defer if threaded {jobs.system_destroy(&js)}
    counter:=Alloc_Count{owner=context.allocator}
    counting:=runtime.Allocator{alloc_count_proc,&counter}
    s:=new(Scene);defer free(s)
    {
        context.allocator=counting
        scene_init(s,SEND_CLIENTS,{max_objects=256,max_updates=64,budget_bytes=2400},seed=31,on=on)
    }
    defer scene_destroy(s)
    if !testing.expect(t,s.server!=nil && s.count==SEND_CLIENTS) {return}
    for i in 0..<SEND_CLIENTS {
        if !testing.expectf(t,s.on_server[i]!=0,"client %v connects",i) {return}
    }
    outboxes:[dynamic][][PACKET_BYTES]u8
    defer delete(outboxes)
    if outbox>0 {
        for &send in s.server.back.sends {
            append(&outboxes,send.outbox)
            send.outbox=send.outbox[:outbox]
        }
    }
    defer for &send,i in s.server.back.sends[:len(outboxes)] {send.outbox=outboxes[i]}
    send_log_install(&run.log,s.server)
    lossy:=Sim_Conditions{latency=0.03,jitter=0.01,loss=0.1,reorder=0.1,reorder_delay=0.02}
    for endpoint in 0..=SEND_CLIENTS {sim_endpoint_conditions(&s.w.sim,endpoint,lossy)}
    c:=new(Crowd);defer free(c)
    state:=u64(17)
    for i in 0..<180 {testing.expect_value(t,crowd_spawn(s,c,i,&state,i%3!=0),Error.None)}
    Told :: struct {run:^Send_Run}
    told:=Told{run}
    visit :: proc(client:int,command:^Command,user:rawptr) {
        digest:=&(^Told)(user).run.told[client]
        digest^=base.hash_combine(digest^,u64(command.kind)|u64(command.tick)<<8|u64(command.mask)<<40)
        digest^=base.hash_combine(digest^,u64(command.object))
        for word in command.words {digest^=base.hash_combine(digest^,u64(word))}
    }
    tick:=u32(0)
    for step in 0..<240 {
        if step<200 {
            for _ in 0..<40 {crowd_mutate(s,c,int(base.splitmix_next(&state)%180),&state)}
        }
        if step==60 {counter.count=0}
        context.allocator=counting
        scene_tick(s,&tick,visit,&told)
        context.allocator=counter.owner
        if step==59 {s.server.desc.allocator=counting;s.server.allocator=counting}
        if s.server.back.send_updates>run.parallel_updates {
            for &peer in s.server.back.peers {run.held+=int(peer.state==.Connected && peer.send_end!=.Done)}
        }
        run.parallel_updates=s.server.back.send_updates
    }
    run.allocations=counter.count
    run.converged=crowd_matches(t,s,c)
    run.counted=test_baselines_counted(s.server)
    for i in 0..<SEND_CLIENTS {run.stats[i],_=connection_stats(s.server,s.on_server[i])}
    run.types={s.server.back.repl.type_stats[s.tp.actor],s.server.back.repl.type_stats[s.tp.prop]}
}

// The two runs sent the same datagrams in the same order and their clients were told the same.
@(private="file")
send_runs_match :: proc(t:^testing.T,a,b:^Send_Run) {
    testing.expect(t,!a.log.overflow && !b.log.overflow)
    if testing.expect_value(t,b.log.count,a.log.count) {
        for i in 0..<a.log.count {
            if a.log.to[i]!=b.log.to[i] || a.log.length[i]!=b.log.length[i] {
                testing.expectf(t,false,"datagram %v differs: %v bytes to %x, then %v bytes to %x",i,a.log.length[i],a.log.to[i],b.log.length[i],b.log.to[i])
                break
            }
        }
    }
    for i in 0..<SEND_CLIENTS {
        testing.expectf(t,a.told[i]==b.told[i],"client %v is told the same",i)
        testing.expectf(t,a.stats[i].packets_sent==b.stats[i].packets_sent && a.stats[i].bytes_sent==b.stats[i].bytes_sent &&
            a.stats[i].objects_sent==b.stats[i].objects_sent,"connection %v counts the same",i)
    }
    testing.expect(t,a.types==b.types)
}

// Connections written at once on the workers of a job system send the datagrams one thread sends, in its
// order, and their clients converge as with one thread, the shared baselines counted.
@(test)
connections_written_at_once_send_what_one_thread_sends :: proc(t:^testing.T) {
    alone:=new(Send_Run);defer free(alone)
    apart:=new(Send_Run);defer free(apart)
    send_run(t,alone,false)
    send_run(t,apart,true)
    testing.expect_value(t,alone.parallel_updates,0)
    testing.expect(t,apart.parallel_updates>100)
    testing.expect(t,alone.converged && apart.converged && alone.counted && apart.counted)
    testing.expect(t,alone.log.count>1000)
    send_runs_match(t,alone,apart)
    testing.expect_value(t,apart.allocations,0)
}

// With an outbox of two datagrams a worker stops in the middle of a connection and the ones it takes after
// wait: they go on alone afterwards, to the same datagrams.
@(test)
a_full_outbox_leaves_the_rest_of_its_connections_to_go_on_alone :: proc(t:^testing.T) {
    alone:=new(Send_Run);defer free(alone)
    apart:=new(Send_Run);defer free(apart)
    send_run(t,alone,false)
    send_run(t,apart,true,outbox=2)
    testing.expect(t,apart.parallel_updates>100 && apart.held>0)
    testing.expect(t,apart.converged && apart.counted)
    send_runs_match(t,alone,apart)
    testing.expect_value(t,apart.allocations,0)
}

// A server takes only a worker of its job system, and a client none.
@(test)
a_host_takes_the_worker_that_calls_it :: proc(t:^testing.T) {
    js:jobs.Job_System
    if !testing.expect(t,jobs.system_init(&js,{threads=1})) {return}
    defer jobs.system_destroy(&js)
    tp:Test_Protocol;test_protocol_init(&tp);defer test_protocol_destroy(&tp)
    w:Test_World;test_world_init(&w,2);defer test_world_destroy(&w)
    transport:=sim_endpoint_transport(&w.sim,0)
    for worker in ([?]int{-1,2}) {
        h:Host
        testing.expect_value(t,host_init(&h,{mode=.Server,protocol=&tp.protocol,transport=transport,jobs={&js,worker,nil}}),Error.Invalid)
    }
    server:Host
    if testing.expect_value(t,host_init(&server,{mode=.Server,protocol=&tp.protocol,transport=transport,jobs={&js,jobs.OWNER,nil}}),Error.None) {
        testing.expect_value(t,len(server.back.sends),2)
        testing.expect(t,len(server.back.sends[1].outbox)==SEND_OUTBOX && len(server.back.sends[1].keys)==server.desc.replication.max_updates)
        testing.expect(t,!worker_start(&server))
        host_destroy(&server)
    }
    client:Host
    if testing.expect_value(t,host_init(&client,{mode=.Client,protocol=&tp.protocol,transport=transport,jobs={&js,jobs.OWNER,nil}}),Error.None) {
        testing.expect(t,len(client.back.sends)==1 && client.back.sends[0].outbox==nil)
        host_destroy(&client)
    }
}
