package multiplayer

import "core:crypto/ed25519"
import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "mirai:core"
import "mirai:host"
import wire "mirai:net"
import "mirai:std/base"

@(test)
guest_name_is_cosmetic :: proc(t:^testing.T) {
    for c in ([]struct {name,want:string}{
        {"  Alex\n\t  ","Alex"},{"\xff \x00","Guest"},{"   ","Guest"},
        {"  海\u202e島  ","海島"},
        {"abcdefghijklmnopqrstuvwxyz12345678","abcdefghijklmnopqrstuvwxyz123456"},
    }) {
        p:=guest_profile(c.name,0x4f2a)
        testing.expect_value(t,base.text_get(p.display_name[:]),c.want)
        testing.expect_value(t,string(p.discriminator[:]),"4F2A")
        testing.expect(t,p.is_guest && p.account_id=={})
    }
    w:=Open_Request{}
    args:=[]string{"--match-join","https://localhost:9000/play/Secret","--play-service",
                   "localhost:9000#"+
                   "0000000000000000000000000000000000000000000000000000000000000001",
                   "--guest-name"," Alex "}
    taken:[6]bool
    launch:=host.Launch{arguments=args,taken=taken[:]}
    testing.expect(t,online_flags(&w,&launch) && host.launch_untaken(&launch)=="")
    code,ok:=join_read(&w)
    testing.expect(t,ok && code.token=="Secret" && code.service=="localhost:9000")
    s:=Net_Session{wanted=w}
    text:=reason_text(&s,.Connect_Timeout)
    testing.expect(t,len(text)<200 && strings.contains(text,"NAT") &&
                   strings.contains(text,"dedicated server") && !strings.contains(text,"Secret"))
}

@(private="file")
test_sign :: proc(key:^ed25519.Private_Key,t:wire.Match_Ticket) -> wire.Match_Ticket {
    out:=t
    payload:=wire.ticket_payload(t)
    ed25519.sign(key,payload[:],out.signature[:])
    return out
}

@(test)
ticket_requires_live_epoch_proof_and_policy :: proc(t:^testing.T) {
    m:=Online_Match{match_id={0=1},game_id={0=2},release_id={0=3},epoch=1,
                    host_key={0=4},expires_at=time.time_to_unix(time.now())+60}
    seed:=wire.Key{0=5}
    key:ed25519.Private_Key
    if !testing.expect(t,ed25519.private_key_set_bytes(&key,seed[:])) {return}
    defer ed25519.private_key_clear(&key)
    ed25519.private_key_public_bytes(&key,m.hub_key[:])
    s:=Net_Session{mode=.Server,online=&m}
    guest:=wire.Match_Ticket{version=1,ticket_id={0=6},match_id=m.match_id,game_id=m.game_id,
        release_id=m.release_id,host_key=m.host_key,guest_session_key={0=7},epoch=1,
        expires_at=i64le(m.expires_at),is_guest=1}
    claim:=wire.ticket_bytes(test_sign(&key,guest))
    peer:=guest.guest_session_key
    testing.expect(t,!join_allowed(&s,false))
    testing.expect(t,match_authorize(&s,{0=8},claim[:]).verdict==.Refuse)
    host_joining_set(&s,false)
    testing.expect(t,match_authorize(&s,peer,claim[:]).verdict==.Refuse)
    host_joining_set(&s,true)
    host_guests_allowed_set(&s,false)
    testing.expect(t,match_authorize(&s,peer,claim[:]).verdict==.Refuse)
    account:=guest
    account.ticket_id,account.is_guest,account.account_id={0=8},0,{0=9}
    signed:=wire.ticket_bytes(test_sign(&key,account))
    testing.expect(t,match_authorize(&s,peer,signed[:]).class==.Member)
    testing.expect(t,match_authorize(&s,peer,signed[:]).verdict==.Refuse)
    host_guests_allowed_set(&s,true)
    testing.expect(t,host_revoke_invite(&s) && m.epoch==2)
    m.revoked=false
    testing.expect(t,match_authorize(&s,peer,claim[:]).verdict==.Refuse)
}

@(private="file")
Play_Stub :: struct {
    listener:net.TCP_Socket,
    hub:wire.Key,
    private:ed25519.Private_Key,
    ticket:wire.Match_Ticket,
    host_route,guest_route:string,
    announced,renewed,revoked,closed,stop:bool,
}

// One request per TCP connection. Keep the test hub independent of the engine-time service.
@(private="file")
stub_post :: proc(f:^Play_Stub,socket:net.TCP_Socket) {
    defer net.close(socket)
    net.set_option(socket,.Receive_Timeout,2*time.Second)
    buffer:[8192]u8
    used,offset,size:=0,0,0
    for offset==0 || used<offset+size {
        if used==len(buffer) {return}
        n,e:=net.recv_tcp(socket,buffer[used:])
        if e!=nil || n<=0 {return}
        used+=n
        request:=string(buffer[:used])
        if end:=strings.index(request,"\r\n\r\n");end>=0 {
            offset=end+4
            at:=strings.index(request,"Content-Length: ")
            if at<0 {return}
            line:=request[at+16:]
            k:=strings.index(line,"\r\n")
            if k<=0 {return}
            size,_=strconv.parse_int(line[:k],10)
        }
    }
    req:struct {
        match_id,game_id,release_id,host_key,host_dh,guest_key,guest_name,signature:string,
        epoch:u64,
        routes,client_routes:[]string,
        current_players,max_players:int,
        guests_allowed,joining_open,revoke:bool,
    }
    if json.unmarshal(buffer[offset:used],&req,allocator=context.temp_allocator)!=nil {return}
    path:=strings.split(string(buffer[:offset])," ",context.temp_allocator)[1]
    ticket:=&f.ticket
    until:=time.time_to_unix(time.now())+60
    answer:string
    switch path {
    case "/api/v1/matches/announce":
        if len(req.routes)==0 || req.epoch==0 || !read_hex(req.host_key,ticket.host_key[:]) ||
           !read_hex(req.game_id,ticket.game_id[:]) ||
           !read_hex(req.release_id,ticket.release_id[:]) ||
           !read_hex(req.match_id,ticket.match_id[:]) {return}
        msg:=fmt.tprintf("MIRAI_MATCH_ANNOUNCE_V1\n%s\n%s\n%s\n%s\n%d\n%d\n1\n1",
            req.match_id,req.game_id,req.release_id,req.host_dh,req.epoch,req.max_players)
        sig:[64]u8
        public:ed25519.Public_Key
        if !read_hex(req.signature,sig[:]) ||
           !ed25519.public_key_set_bytes(&public,ticket.host_key[:]) ||
           !ed25519.verify(&public,transmute([]u8)msg,sig[:]) ||
           req.host_dh!=hex_text(match_dh(ticket.host_key)) {return}
        ticket.epoch=u64le(req.epoch)
        _,port,_:=net.split_port(req.routes[0])
        f.host_route=fmt.tprintf("127.0.0.1:%d",port)
        body,_:=json.marshal(struct {
            invite_token,match_id,hub_key:string,epoch:u64,expires_at:i64,
        }{"code",req.match_id,hex_text(f.hub),req.epoch,until},allocator=context.temp_allocator)
        answer=string(body)
        f.announced=true
    case "/api/v1/play/code/join":
        if req.guest_name!="Alex" || len(req.client_routes)==0 ||
           !read_hex(req.guest_key,ticket.guest_session_key[:]) {return}
        _,port,_:=net.split_port(req.client_routes[0])
        f.guest_route=fmt.tprintf("127.0.0.1:%d",port)
        ticket.version,ticket.ticket_id,ticket.expires_at,ticket.is_guest=1,{0=8},i64le(until),1
        signed:=test_sign(&f.private,ticket^)
        r:=Join_Reply{ticket=wire.ticket_encode(signed,context.temp_allocator),
            match_id=hex_text(ticket.match_id),game_id=hex_text(ticket.game_id),
            release_id=hex_text(ticket.release_id),host_key=hex_text(ticket.host_key),
            host_dh=hex_text(match_dh(ticket.host_key)),hub_key=hex_text(f.hub),
            host_routes={f.host_route},epoch=u64(ticket.epoch),expires_at=until}
        data,_:=json.marshal(r,allocator=context.temp_allocator)
        answer=string(data)
    case "/api/v1/matches/renew":
        Pending :: struct {guest_key:string,routes:[]string}
        body,_:=json.marshal(struct {expires_at:i64,pending_guests:[]Pending}{
            until,{{hex_text(ticket.guest_session_key),{f.guest_route}}},
        },allocator=context.temp_allocator)
        answer=string(body)
        f.renewed=true
    case "/api/v1/matches/close":
        if req.revoke {f.revoked=true} else {f.closed=true}
        answer=`{"closed":true}`
    case: return
    }
    header:=fmt.tprintf("HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n",len(answer))
    play_send(socket,transmute([]u8)header)
    play_send(socket,transmute([]u8)answer)
}

@(private="file")
saw_punch :: proc(u:^wire.Udp,port:u16) -> bool {
    transport:=wire.udp_transport(u)
    buf:[wire.PACKET_BYTES]u8
    batch:=[1]wire.Datagram{{bytes=buf[:]}}
    transport.wait(transport.data,1)
    return transport.receive(transport.data,batch[:])==1 && batch[0].address.port==port &&
           len(batch[0].bytes)==1
}

@(private="file")
poll_lease :: proc(server:^Net_Session) {
    online_poll(server)
    start:=time.tick_now()
    for server.online.pending && time.tick_since(start)<3*time.Second {
        online_poll(server)
        thread.yield()
    }
}

@(test)
paste_join_punch_admit_revoke_and_kick :: proc(t:^testing.T) {
    listener,e:=net.listen_tcp({net.IP4_Loopback,0})
    if !testing.expect(t,e==nil) {return}
    defer net.close(listener)
    ep,_:=net.bound_endpoint(listener)
    seed:=wire.Key{0=11}
    f:=Play_Stub{listener=listener}
    if !testing.expect(t,ed25519.private_key_set_bytes(&f.private,seed[:])) {return}
    defer ed25519.private_key_clear(&f.private)
    ed25519.private_key_public_bytes(&f.private,f.hub[:])
    worker:=thread.create_and_start_with_poly_data(&f,proc(f:^Play_Stub) {
        for {
            socket,_,err:=net.accept_tcp(f.listener)
            if err!=nil {return}
            if sync.atomic_load(&f.stop) {net.close(socket);return}
            stub_post(f,socket)
        }
    })
    defer {
        sync.atomic_store(&f.stop,true)
        if wake,err:=net.dial_tcp(ep);err==nil {net.close(wake)}
        thread.join(worker)
        thread.destroy(worker)
        testing.expect(t,f.announced && f.renewed && f.revoked && f.closed)
    }
    info,ok:=net_test_info(t)
    if !ok {return}
    defer test_info_destroy(&info)
    sessions:=new([2]Net_Session)
    defer free(sessions)
    server,client:=&sessions[0],&sessions[1]
    worlds:=new([2]Net_Test_World)
    defer free(worlds)
    for &s,i in sessions {
        world:=&worlds[i]
        if !testing.expect(t,net_test_init(world,&info)) {return}
        app:=host.App{info=&info,allocator=context.allocator,tick_dt=1.0/60}
        s.mode,s.info,s.allocator=i==0?.Server:.Client,&info,context.allocator
        s.desc=settings_resolve({max_clients=4,max_objects=16},app.tick_dt)
        if i==0 {
            s.invite_lan=true
            s.wanted={server=true,host_online=true,game_id={0=2},release_id={0=3}}
            base.text_set(s.wanted.play_service[:],
                          fmt.tprintf("127.0.0.1:%d#%s",ep.port,hex_text(f.hub)))
        } else {
            base.text_set(s.wanted.match_join[:],join_code(core.ref(server)))
            base.text_set(s.wanted.guest_name[:],"Alex")
        }
        err,_:=session_open(&s,core.world_ref(world,&info),&app,0)
        if !testing.expect_value(t,err,Open_Error.None) {
            for k in 0..=i {
                session_destroy(&sessions[k])
                core.world_destroy(&info,.World,&worlds[k])
            }
            return
        }
    }
    defer for &s,i in sessions {
        session_destroy(&s)
        core.world_destroy(&info,.World,&worlds[i])
    }
    testing.expect(t,saw_punch(&server.udp,client.udp.address.port))
    poll_lease(server)
    testing.expect(t,saw_punch(&client.udp,server.udp.address.port))
    connection:Connection
    kicked:=false
    for i in 0..<60 {
        if i==20 {
            testing.expect(t,connection!=0)
            host_joining_set(server,false)
            old:=server.online.match_id
            testing.expect(t,host_revoke_invite(server) && join_code(core.ref(server))=="")
            poll_lease(server)
            testing.expect(t,server.online.closed && host_invite_create(server))
            host_joining_set(server,true)
            poll_lease(server)
            testing.expect(t,server.online.match_id!=old && server.online.epoch==2 &&
                           join_code(core.ref(server))!="")
        }
        if i==40 {testing.expect(t,server.connections==1 && host_kick(server,connection))}
        wire.host_update(&client.host,f64(i)/60)
        wire.host_update(&server.host,f64(i)/60)
        commands:=wire.host_poll(&server.host)
        for c in commands {if c.kind==.Connected {connection=c.connection}}
        server_commands(server,core.world_ref(&worlds[0],&info),nil,commands,&worlds[0].remote)
        for c in wire.host_poll(&client.host) {
            if c.kind==.Disconnected && c.reason==.Kicked {kicked=true}
        }
    }
    testing.expect(t,kicked && server.connections==0)
}
