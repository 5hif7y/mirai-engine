package hub

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "mirai:kai"
import "mirai:kai/authority"
import "mirai:kai/remote"
import "mirai:std/base"
import "mirai:store"

@(private)
play_request :: proc(t:^testing.T,sv:^Server,path:string,body:="",want:=200,headers:="",
                     loc:=#caller_location) -> string {
    socket,e:=net.dial_tcp_from_endpoint({net.IP4_Loopback,sv.http.port})
    if !testing.expect(t,e==nil,loc=loc) {return ""}
    defer net.close(socket)
    net.set_option(socket,.Receive_Timeout,5*time.Second)
    request:=fmt.tprintf("%s %s HTTP/1.1\r\nHost: 127.0.0.1:%d\r\n%sContent-Length: %d\r\n\r\n%s",
        body==""?"GET":"POST",path,sv.http.port,headers,len(body),body)
    if !testing.expect(t,kai.raw_send(socket,transmute([]u8)request),loc=loc) {return ""}
    buf:=make([]u8,2*kai.RELEASE_CHUNK,context.temp_allocator)
    n:=0
    for n<len(buf) {
        count,re:=net.recv_tcp(socket,buf[n:])
        if re!=nil || count<=0 {break}
        n+=count
    }
    data:=string(buf[:n])
    head,_:=strings.split_iterator(&data,"\r\n\r\n")
    testing.expectf(t,strings.has_prefix(head,fmt.tprintf("HTTP/1.1 %d ",want)),
                    "expected %d, received %s",want,head,loc=loc)
    length:=fmt.tprintf("Content-Length: %d\r",len(data))
    testing.expect(t,strings.contains(fmt.tprintf("%s\r",head),length),loc=loc)
    for name in ([3]string{"Content-Security-Policy:","X-Content-Type-Options: nosniff",
                            "Referrer-Policy: no-referrer"}) {
        testing.expect(t,strings.contains(head,name),loc=loc)
    }
    if want==206 {
        testing.expect(t,strings.contains(head,"Accept-Ranges: bytes") &&
                       strings.contains(head,"Content-Range: bytes 1-4/"),loc=loc)
    }
    if want==200 && strings.contains(path,"/artifacts/") {
        digest:=store.address_of_bytes(transmute([]u8)data)
        testing.expect(t,strings.contains(head,"Content-Type: application/octet-stream") &&
            strings.contains(head,fmt.tprintf("X-Content-Digest: %s",id_text(digest))),loc=loc)
    }
    return data
}

@(test)
match_play_over_http_and_wire :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"kai-match")
    opts:=Server_Options{http_addr="127.0.0.1:0",web_root=folder,release_open=true,
                         public_play="play.example.org:9000"}
    sv:Server
    if !rig_start(t,&sv,folder,opts) {return}
    running:=true
    p:remote.Session
    defer {
        remote.session_close(&p)
        if running {server_stop(&sv)}
    }
    owner,host:=kai.identity_make(),kai.identity_make()
    if !testing.expect_value(t,remote.session_open(&p,rig_name(&sv),owner),kai.Error.None) {return}
    bytes:=transmute([]u8)rig_noise(kai.RELEASE_CHUNK+13)
    digest:=store.address_of_bytes(bytes)
    m:=kai.Release_Manifest{game_id={0=1},release_id={0=2},created_at=1,
        engine_version={0='1'},net_version=1,visibility=.Public,artifact_count=1}
    m.artifacts[0]={entry={0='a'},size=i64le(len(bytes)),digest=digest,archive_hash=digest}
    testing.expect_value(t,kai.release_manifest_sign(&m,&owner),kai.Error.None)
    if !testing.expect_value(t,remote.release_publish(&p,&m,{bytes}),kai.Error.None) {return}
    game:=fmt.tprintf("/api/v1/games/%s",id_text(m.game_id))
    manifest:=play_request(t,&sv,game)
    testing.expect(t,strings.contains(manifest,id_text(digest)))
    download:=fmt.tprintf("%s/releases/%s/artifacts/linux_x86_64",game,id_text(m.release_id))
    testing.expect(t,play_request(t,&sv,download)==string(bytes))
    testing.expect(t,os.write_entire_file(fmt.tprintf("%s/index.html",folder),"landing")==nil)
    testing.expect_value(t,play_request(t,&sv,"/play/sample"),"landing")
    play_request(t,&sv,"/games/../server/key","",400)
    play_request(t,&sv,"/play/%2e%2e","",400)
    play_request(t,&sv,"/server/key","",404)
    play_request(t,&sv,"/","",400,"Transfer-Encoding: chunked\r\n")
    play_request(t,&sv,"/","",400,"Content-Length: 0\r\n")
    l:=kai.Match_Lease{match_id={0=3},game_id=m.game_id,release_id=m.release_id,host_dh={0=4},
        epoch=1,max_players=2,current_players=1,joining_open=1,guests_allowed=1}
    l.routes[0]={kai.ip_of(net.IP4_Address{8,8,8,8}),9}
    l.routes[1]={kai.ip_of(net.parse_address("2001:db8::1")),9}
    kai.match_lease_sign(.Match_Announce,&l,&host)
    announced,err:=remote.match_host(&p,.Match_Announce,&l)
    if !testing.expect_value(t,err,kai.Error.None) {return}
    q:=kai.Match_Request{token=announced.invite_token,guest={guest_key={0=7}}}
    url:=fmt.tprintf("/api/v1/play/%s",id_text(q.token))
    for op in ([3]string{"announce","renew","close"}) {
        play_request(t,&sv,fmt.tprintf("/api/v1/matches/%s",op),"{}",400)
    }
    play_request(t,&sv,fmt.tprintf("%s/join",url),"{}",400)
    status:=play_request(t,&sv,url)
    pre:struct {
        active:bool,
        route_hints:struct {has_ipv4,has_ipv6,has_mapped:bool},
        join_code,hub_key,token:string,
    }
    testing.expect(t,json.unmarshal_string(status,&pre,.JSON,context.temp_allocator)==nil &&
        pre.active && pre.route_hints.has_ipv4 && pre.route_hints.has_ipv6 &&
        pre.route_hints.has_mapped && pre.token==id_text(q.token) &&
        pre.hub_key==id_text(sv.identity.key))
    data,_:=base64.decode(pre.join_code,base64.DEC_URL_TABLE,context.temp_allocator,
                         {.Strict,.No_Padding})
    code:struct {service,hub_key,token:string}
    testing.expect(t,json.unmarshal(data,&code,.JSON,context.temp_allocator)==nil &&
        code.hub_key==pre.hub_key && code.service==opts.public_play && code.token==pre.token)
    kai.match_lease_sign(.Match_Poll,&l,&host)
    poll,pe:=remote.match_host(&p,.Match_Poll,&l)
    testing.expect(t,pe==.None && poll.count==0)
    _,replayed:=remote.match_host(&p,.Match_Poll,&l)
    testing.expect_value(t,replayed,kai.Error.Stale)
    a,ae:=remote.match_join(&p,q)
    testing.expect(t,ae==.None && a.host_dh==l.host_dh && a.host_routes==l.routes)
    ticket:=a.ticket
    l.current_players=2
    kai.match_lease_sign(.Match_Renew,&l,&host)
    pending,re:=remote.match_host(&p,.Match_Renew,&l)
    testing.expect(t,re==.None && pending.count==1 &&
                   pending.pending_guests[0].guest_key==q.guest.guest_key)
    _,full:=remote.match_join(&p,q)
    testing.expect_value(t,full,kai.Error.No_Space)
    l.current_players,l.guests_allowed=1,0
    kai.match_lease_sign(.Match_Renew,&l,&host)
    _,re=remote.match_host(&p,.Match_Renew,&l)
    testing.expect_value(t,re,kai.Error.None)
    _,forbidden:=remote.match_join(&p,q)
    testing.expect_value(t,forbidden,kai.Error.Unauthorized)
    m.release_id={0=8}
    kai.release_manifest_sign(&m,&owner)
    testing.expect_value(t,remote.release_publish(&p,&m,{nil}),kai.Error.None)
    testing.expect(t,strings.contains(play_request(t,&sv,game),id_text(m.release_id)))
    testing.expect(t,strings.contains(play_request(t,&sv,url),id_text(l.release_id)))
    x,xe:=authority.release_get(sv.backing,m.game_id,{},l.release_id)
    testing.expect(t,xe==.None && i64(x.pinned_until)>=i64(ticket.expires_at)*1_000_000_000)
    restart :: proc(t:^testing.T,sv:^Server,p:^remote.Session,folder:string,opts:Server_Options,
                    running:^bool) -> bool {
        remote.session_close(p)
        server_stop(sv)
        running^=false
        verify_clean(t,folder)
        if !rig_start(t,sv,folder,opts) {return false}
        running^=true
        return testing.expect_value(t,remote.session_open_guest(p,rig_name(sv)),kai.Error.None)
    }
    if !restart(t,&sv,&p,folder,opts,&running) {return}
    play_request(t,&sv,url,"",404)
    kai.match_lease_sign(.Match_Announce,&l,&owner)
    _,wrong:=remote.match_host(&p,.Match_Announce,&l)
    testing.expect_value(t,wrong,kai.Error.Unauthorized)
    l.guests_allowed=1
    kai.match_lease_sign(.Match_Announce,&l,&host)
    recovered,ce:=remote.match_host(&p,.Match_Announce,&l)
    testing.expect(t,ce==.None && recovered.invite_token==q.token)
    play_request(t,&sv,url)
    l.revoke=1
    kai.match_lease_sign(.Match_Close,&l,&host)
    _,closed:=remote.match_host(&p,.Match_Close,&l)
    testing.expect_value(t,closed,kai.Error.None)
    play_request(t,&sv,url,"",404)
    if !restart(t,&sv,&p,folder,opts,&running) {return}
    kai.match_lease_sign(.Match_Announce,&l,&host)
    _,gone:=remote.match_host(&p,.Match_Announce,&l)
    testing.expect(t,gone!=.None)
    server_sweep(&sv,time.time_add(time.now(),2*time.Hour))
    _,_,swept:=authority.match_read(sv.backing,l.match_id)
    testing.expect_value(t,swept,authority.Error.Missing)
    testing.expect_value(t,authority.release_set_visibility(sv.backing,m.game_id,owner.key,
                          .Private),authority.Error.None)
    play_request(t,&sv,game,"",404)
    play_request(t,&sv,download,"",404)
    testing.expect_value(t,authority.release_set_visibility(sv.backing,m.game_id,owner.key,
                          .Public),authority.Error.None)
    file:=object_path(&sv,{owner.key,digest})
    bytes[0]~=1
    testing.expect(t,os.write_entire_file(file,bytes)==nil)
    testing.expect(t,play_request(t,&sv,download,"",206,"Range: bytes=1-4\r\n")==string(bytes[1:5]))
    play_request(t,&sv,download,"",416,"Range: bytes=8-2\r\n")
    testing.expect(t,os.write_entire_file(file,bytes[:4])==nil)
    play_request(t,&sv,download,"",404)
}

@(test)
play_address_budgets :: proc(t:^testing.T) {
    proxy:=kai.ip_of(net.IP4_Loopback)
    other:=kai.ip_of(net.parse_address("192.0.2.3"))
    forwarded:="192.0.2.1, 2001:db8::1"
    ip:=http_client(proxy,proxy,forwarded)
    testing.expect_value(t,ip,kai.ip_of(net.parse_address("2001:db8::1")))
    testing.expect_value(t,http_client(other,proxy,forwarded),other)
    testing.expect_value(t,http_client(proxy,{},"192.0.2.3"),proxy)
    testing.expect_value(t,rate_ip(ip),rate_ip(kai.ip_of(net.parse_address("2001:db8::2"))))
    testing.expect(t,rate_ip(proxy)!=rate_ip(other))
    for invalid in ([4]string{"bytes=9-0","bytes=0-1,3-4","bytes=0-9999999999999999999999",
                              "bytes=-0"}) {
        _,_,ok:=http_range(invalid,8)
        testing.expect(t,!ok)
    }
    rates:Rate_Table
    for i in 0..<len(rates.entries) {
        testing.expect(t,rate_take(&rates,{0=u8(i),1=u8(i>>8)},i64(i),3600,1))
    }
    testing.expect(t,!rate_take(&rates,{},600,3600,1))
    testing.expect(t,rate_take(&rates,{0=3,1=9},601,3600,1))
    testing.expect(t,!rate_take(&rates,{},602,3600,1))
    testing.expect(t,rate_take(&rates,{0=1},603,3600,1))
}

@(test)
match_announce_capacity_and_expiry :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"kai-announce")
    sv:Server
    if !rig_start(t,&sv,folder) {return}
    defer server_stop(&sv)
    host:=kai.identity_make()
    m:=kai.Release_Manifest{game_id={0=1},release_id={0=1},created_at=1,
        engine_version={0='1'},net_version=1,visibility=.Public,artifact_count=1}
    m.artifacts[0]={entry={0='a'},size=1,digest={0=1},archive_hash={0=1}}
    testing.expect_value(t,kai.release_manifest_sign(&m,&host),kai.Error.None)
    testing.expect_value(t,authority.release_publish(sv.backing,host.key,&m,{{0=1}}),
                         authority.Error.None)
    l:=kai.Match_Lease{game_id=m.game_id,release_id=m.release_id,host_dh={0=1},
                       epoch=1,max_players=2,joining_open=1}
    for i in 0..<64 {
        l.match_id={0=u8(i+1)}
        kai.match_lease_sign(.Match_Announce,&l,&host)
        ip:=kai.ip_of(net.IP4_Address{192,0,2,u8(i/8+1)})
        _,e:=match_host(&sv,.Match_Announce,&l,host.key,ip)
        if !testing.expect_value(t,e,authority.Error.None) {return}
        if i==7 {
            l.match_id={0=99}
            kai.match_lease_sign(.Match_Announce,&l,&host)
            _,busy:=match_host(&sv,.Match_Announce,&l,host.key,ip)
            testing.expect_value(t,busy,authority.Error.Busy)
        }
    }
    l.match_id={0=99}
    kai.match_lease_sign(.Match_Announce,&l,&host)
    _,full:=match_host(&sv,.Match_Announce,&l,host.key,kai.ip_of(net.IP4_Loopback))
    testing.expect_value(t,full,authority.Error.Busy)
    now:=time.to_unix_seconds(time.now())
    sweep_online(&sv,now+100)
    _,_,kept:=authority.match_read(sv.backing,{0=1})
    testing.expect_value(t,kept,authority.Error.None)
    sweep_online(&sv,now+4000)
    _,_,gone:=authority.match_read(sv.backing,{0=1})
    testing.expect_value(t,gone,authority.Error.Missing)
    for i in 0..<16 {
        l.match_id={0=100}
        kai.match_lease_sign(.Match_Announce,&l,&host)
        reply,e:=match_host(&sv,.Match_Announce,&l,host.key,kai.ip_of(net.IP4_Loopback))
        if i==0 && e==.None {
            stalled_downloads(t,&sv,m.game_id,m.release_id,reply.invite_token)
        }
        testing.expect_value(t,e,i==15?authority.Error.Busy:authority.Error.None)
    }
}

// Hold all object reads after the response headers have reached their clients.
@(private)
stalled_downloads :: proc(t:^testing.T,sv:^Server,game:kai.Game_Id,release:kai.Release_Id,
                          token:[32]u8) {
    sv.objects.head=proc(data:rawptr,key:Object_Key) -> (i64,kai.Error) {return 1,.None}
    sv.objects.get=proc(data:rawptr,key:Object_Key,offset:i64,out:[]u8) -> kai.Error {
        sv:=(^Server)(data)
        sync.mutex_lock(&sv.release_lock)
        sync.mutex_unlock(&sv.release_lock)
        out[0]=1
        return .None
    }
    sv.options.http_addr="127.0.0.1:0"
    sv.options.public_play="example.org:9000"
    if !testing.expect(t,http_start(sv)) {return}
    sync.mutex_lock(&sv.release_lock)
    defer sync.mutex_unlock(&sv.release_lock)
    path:=fmt.tprintf("/api/v1/games/%s/releases/%s/artifacts/linux_x86_64",
                      id_text(game),id_text(release))
    req:=fmt.tprintf("GET %s HTTP/1.1\r\nHost: example.org\r\n\r\n",path)
    sockets:[len(sv.http.downloads)]net.TCP_Socket
    n:=0
    defer {for s in sockets[:n] {net.close(s)}}
    for &socket in sockets {
        s,e:=net.dial_tcp_from_endpoint({net.IP4_Loopback,sv.http.port})
        if !testing.expect(t,e==nil) {return}
        socket=s
        n+=1
        net.set_option(s,.Receive_Timeout,3*time.Second)
        if !testing.expect(t,kai.raw_send(s,transmute([]u8)req)) {return}
        header:[1]u8
        count,re:=net.recv_tcp(s,header[:])
        if !testing.expect(t,re==nil && count==1) {return}
    }
    play_request(t,sv,path,"",503)
    play_request(t,sv,fmt.tprintf("/api/v1/play/%s",id_text(token)))
}
