package kai_cache

import "core:crypto"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "mirai:kai"
import "mirai:kai/hub"
import "mirai:kai/remote"
import "mirai:std/base"
import "mirai:store"

// A client of a cache whose server goes away and comes back: while it is
// away a request fails at once and the server is dialed again only after a
// wait that doubles, what is given waits in the queue and never holds up
// whoever gave it, and once it is back the client takes and gives again,
// with the outputs that came whole taken although others did not.
@(test)
cache_client_recovers_after_outage :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"kai-cache-outage")
    root:=strings.concatenate({folder,"/server"},context.temp_allocator)
    sv:hub.Server
    if why,ok:=hub.server_start(&sv,{root=root,host="127.0.0.1",port=-1,open=true});!testing.expectf(t,ok,"the server starts: %s",why) {return}
    running:=true
    defer if running {hub.server_stop(&sv)}
    port:=sv.port
    server:=hub.server_name(&sv,fmt.tprintf("127.0.0.1:%d",port))
    s,se:=store.open(strings.concatenate({folder,"/machine"},context.temp_allocator))
    if !testing.expect_value(t,se,store.Error.None) {return}
    defer store.close(&s)
    team:remote.Team
    if !testing.expect_value(t,remote.team_open(&team,&s),kai.Error.None) {return}
    defer remote.team_close(&team)
    admin:remote.Session
    if !testing.expect_value(t,remote.session_open(&admin,server,kai.identity_make()),kai.Error.None) {return}
    org:=kai.random_id(kai.Org_Id)
    testing.expect_value(t,remote.org_create(&admin,org,"studio","ana","desk",{}),kai.Error.None)
    testing.expect_value(t,remote.org_plan_set(&admin,org,.Pro,sv.operator),kai.Error.None)
    secret,te:=remote.token_make(&admin,org,{.Cache_Read,.Cache_Write},"ci",3600)
    remote.session_close(&admin)
    if !testing.expect_value(t,te,kai.Error.None) {return}
    giver:mem.Arena
    mem.arena_init(&giver,make([]u8,1<<20))
    defer delete(giver.data)
    c:Client
    if !testing.expect(t,client_open_token(&c,&team,remote.invite_text(server,org,secret,remote.TOKEN_MARK)),"the token reads") {return}
    defer client_close(&c)

    output :: proc(s:^store.Store,seed:u8) -> store.Hash {
        bytes:=make([]u8,96<<10,context.temp_allocator)
        crypto.rand_bytes(bytes)
        bytes[0]=seed
        o,_:=store.put(s,bytes)
        store.commit(s)
        return o
    }
    keys:=[2]store.Hash{store.address_of_bytes({1}),store.address_of_bytes({2})}
    first:=output(&s,1)
    // The queue's thread keeps its temporary memory apart from the giver's.
    {
        context.temp_allocator=mem.arena_allocator(&giver)
        _=make([]u8,100,context.temp_allocator)
        testing.expect(t,give(&c,&s,keys[0],first),"the output is queued")
    }
    drain(&c)
    testing.expect_value(t,sync.atomic_load(&c.given),1)
    testing.expect_value(t,giver.offset,100)
    outputs:[2]store.Hash
    testing.expect(t,fetch(&c,&s,keys[:],outputs[:]) && outputs[0]==first && outputs[1]=={},"a hit and a miss in one ask")

    // The server goes away.
    hub.server_stop(&sv)
    running=false
    began:=time.tick_now()
    testing.expect(t,!fetch(&c,&s,keys[:],outputs[:]),"with the server away nothing is known of the keys")
    dials:=c.ask.dials
    for _ in 0..<20 {fetch(&c,&s,keys[:],outputs[:])}
    testing.expectf(t,c.ask.dials==dials,"within its wait the server is not dialed again: %d dials, then %d",dials,c.ask.dials)
    second:=output(&s,2)
    queued:=time.tick_now()
    testing.expect(t,give(&c,&s,keys[1],second),"what is given while the server is away is queued")
    testing.expectf(t,time.tick_since(queued)<100*time.Millisecond,"a give never waits on the server: %v",time.tick_since(queued))
    drain(&c)
    testing.expectf(t,time.tick_since(began)<5*time.Second,"nothing hangs on a server that is away: %v",time.tick_since(began))
    testing.expect_value(t,sync.atomic_load(&c.dropped),1)

    // It comes back on the same port: once the wait passes, the client takes and gives again.
    if why,ok:=hub.server_start(&sv,{root=root,host="127.0.0.1",port=port,open=true});!testing.expectf(t,ok,"the server starts again: %s",why) {return}
    running=true
    back:=time.tick_now()
    for !fetch(&c,&s,keys[:],outputs[:]) {
        if !testing.expect(t,time.tick_since(back)<10*time.Second,"the client asks again once its wait passed") {return}
        time.sleep(100*time.Millisecond)
    }
    testing.expect(t,outputs[0]==first && outputs[1]=={},"what the server kept is taken again")
    testing.expect(t,give(&c,&s,keys[1],second),"the output is queued")
    drain(&c)
    testing.expect_value(t,sync.atomic_load(&c.given),2)
    testing.expect(t,fetch(&c,&s,keys[:],outputs[:]) && outputs[0]==first && outputs[1]==second,"both keys are hits")
}

@(test)
hosted_dial_outlasts_peer_budget :: proc(t:^testing.T) {
    Slow_Hub :: struct {listener:net.TCP_Socket,identity:kai.Identity}
    listener,e:=net.listen_tcp({net.IP4_Loopback,0})
    if !testing.expect(t,e==nil) {return}
    defer net.close(listener)
    bound,_:=net.bound_endpoint(listener)
    h:=Slow_Hub{listener,kai.identity_make()}
    server:=kai.server_text(fmt.tprintf("127.0.0.1:%d",bound.port),h.identity.key)
    team:=remote.Team{identity=kai.identity_make(),allocator=context.allocator}
    c:Client
    token:=remote.invite_text(server,{0=1},{0=2},remote.TOKEN_MARK)
    if !testing.expect(t,client_open_token(&c,&team,token,{toolchain={0=1},metered=true})) {
        return
    }
    defer client_close(&c)
    worker:=thread.create_and_start_with_poly_data(&h,proc(h:^Slow_Hub) {
        defer kai.thread_end()
        socket,peer,err:=net.accept_tcp(h.listener)
        if err!=nil {return}
        time.sleep(remote.DDC_PEER_TIMEOUT+250*time.Millisecond)
        conn,ce:=kai.conn_accept(socket,peer,h.identity)
        if ce!=.None {net.close(socket);return}
        defer kai.conn_free(conn)
        buffer:[256]u8
        kind,body,ok:=kai.conn_receive(conn,buffer[:],wait=2*time.Second)
        if ok && kind==.Token_Use && len(body)>=4 {kai.conn_send(conn,.Ok,body[:4],{1})}
    })
    if !testing.expect(t,worker!=nil) {return}
    testing.expect(t,reach(&c,&c.send))
    thread.join(worker)
    thread.destroy(worker)
}

@(test)
direct_ddc_hits_before_hosted_and_rebuild :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"kai-direct-ddc")
    sv:hub.Server
    why,ok:=hub.server_start(&sv,{root=fmt.tprintf("%s/server",folder),
                                 host="127.0.0.1",port=-1,open=true})
    if !testing.expectf(t,ok,"%s",why) {return}
    defer hub.server_stop(&sv)
    server:=hub.server_name(&sv,fmt.tprintf("127.0.0.1:%d",sv.port))
    stores:[3]store.Store
    teams:[3]remote.Team
    defer {
        for &x in teams {remote.team_close(&x)}
        for &s in stores {store.close(&s)}
    }
    for &x,i in teams {
        name:=fmt.tprintf("machine%d",i)
        stores[i],_=store.open(fmt.tprintf("%s/%s",folder,name))
        if !testing.expect_value(t,remote.team_open(&x,&stores[i]),kai.Error.None) {return}
        testing.expect_value(t,remote.team_profile_set(&x,name,"desk"),kai.Error.None)
    }
    org,oe:=remote.team_org_create(&teams[0],server,"studio",sv.operator)
    if !testing.expect_value(t,oe,kai.Error.None) {return}
    for &x in teams[1:] {
        invite,_:=remote.team_invite(&teams[0],org,.Writer,x.name)
        _,e:=remote.team_join(&x,invite)
        if !testing.expect_value(t,e,kai.Error.None) {return}
    }
    tool:=store.Hash{0=1}
    producer,reader,cloud:Client
    client_open(&producer,&teams[0],org,{toolchain=tool})
    open:=true
    defer if open {client_close(&producer)}
    client_open(&reader,&teams[1],org,{toolchain=tool,metered=true})
    defer client_close(&reader)
    client_open(&cloud,&teams[2],org,{toolchain=tool,metered=true})
    defer client_close(&cloud)
    testing.expect(t,reader.watcher==nil && cloud.watcher==nil)
    start:=time.tick_now()
    for !sync.atomic_load(&producer.advertised) && time.tick_since(start)<3*time.Second {
        thread.yield()
    }
    if !testing.expect(t,sync.atomic_load(&producer.advertised),"producer advertises") {return}

    keys:=[5]store.Hash{{0=1},{0=2},{0=3},{0=4},{0=5}}
    bytes:=make([]u8,300<<10,context.temp_allocator)
    crypto.rand_bytes(bytes)
    bytes[0]=1
    first,_:=store.put(&stores[0],bytes)
    exe,_:=store.put(&stores[0],transmute([]u8)string("\x7fELFprogram"))
    declined,_:=store.put(&stores[0],{1,2,3})
    store.commit(&stores[0])
    // Failed hosted writes leave these objects only on the producer.
    away(&producer)
    for a,i in ([3]store.Hash{first,exe,declined}) {
        testing.expect(t,give(&producer,&stores[0],keys[i],a))
    }
    drain(&producer)
    testing.expect_value(t,sync.atomic_load(&producer.given),0)
    admin:remote.Session
    if !testing.expect_value(t,remote.team_connect(&teams[0],org,&admin),kai.Error.None) {return}
    testing.expect_value(t,remote.org_plan_set(&admin,org,.Pro,sv.operator),kai.Error.None)
    remote.session_close(&admin)
    hosted_only,_:=store.put(&stores[2],{4,5,6})
    store.commit(&stores[2])
    testing.expect(t,give(&cloud,&stores[2],keys[3],hosted_only))
    drain(&cloud)
    testing.expect_value(t,sync.atomic_load(&cloud.given),1)
    accept :: proc(user:rawptr,i:int,s:^store.Store,a:store.Hash) -> bool {return i!=2}
    out:[5]store.Hash
    reader.options.toolchain={0=2}
    testing.expect(t,fetch(&reader,&stores[1],keys[:1],out[:1]))
    testing.expect_value(t,out[0],store.Hash{})
    reader.options.toolchain=tool
    testing.expect(t,fetch(&reader,&stores[1],keys[:],out[:],accept))
    testing.expect_value(t,out,([5]store.Hash{first,{},{},hosted_only,{}}))
    testing.expect(t,reader.ask.l.deadline=={} && cloud.send.l.deadline=={})
    testing.expect(t,sync.atomic_load(&producer.counts.sent)>0)
    testing.expect(t,kai.object_whole(&stores[1],first,kai.scratch_make()))
    local,_:=store.put(&stores[1],bytes)
    testing.expect_value(t,local,first)
    // An object on the producer, outside the requested output's closure.
    private,_:=store.put(&stores[0],{99,98,97})
    store.commit(&stores[0])
    sources:[kai.SOURCES_MAX]kai.Cache_Source
    n,err:=remote.cache_sources(&reader.ask.l,org,tool,false,&sources)
    if !testing.expect(t,n==1 && err==.None) {return}
    x:remote.Session
    deadline:=time.tick_add(time.tick_now(),remote.DDC_PEER_TIMEOUT)
    err=remote.cache_peer_open(&x,&reader.ask.l,sources[0],deadline,n)
    if !testing.expect_value(t,err,kai.Error.None) {return}
    defer remote.session_close(&x)
    testing.expect_value(t,remote.cache_get(&x,org,keys[:1],out[:1]),kai.Error.None)
    lacking:=make([dynamic]store.Hash,context.temp_allocator)
    testing.expect(t,remote.get(&x,&stores[1],org,kai.CACHE,{private},&lacking)!=.None)
    testing.expect(t,!store.chunk_here(&stores[1],private))
    client_close(&producer)
    open=false
    testing.expect(t,fetch(&reader,&stores[1],keys[:],out[:]))
    testing.expect_value(t,out,([5]store.Hash{{},{},{},hosted_only,{}}))
}

@(test)
peer_outputs_reject_native_and_shader_code :: proc(t:^testing.T) {
    for h in ([]string{"MZ","PE\x00\x00","\x7fELF","\xfe\xed\xfa\xce","\xcf\xfa\xed\xfe",
                        "\xca\xfe\xba\xbe","DXBC","MTLB","\x03\x02\x23\x07","\x00asm"}) {
        testing.expect(t,executable(transmute([]u8)h))
    }
}
