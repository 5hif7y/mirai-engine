package hub

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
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
    opts:=Server_Options{http_addr="127.0.0.1:0",web_root=folder}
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
    kai.match_lease_sign(.Match_Announce,&l,&host)
    announce:=fmt.tprintf(`{{"match_id":"%s","game_id":"%s","release_id":"%s","host_key":"%s",`+
        `"host_dh":"%s","epoch":1,"max_players":2,"current_players":1,"guests_allowed":true,`+
        `"joining_open":true,"routes":["8.8.8.8:9","[2001:db8::1]:9"],"signature":"%s"}}`,
        id_text(l.match_id),id_text(l.game_id),id_text(l.release_id),id_text(l.host_key),
        id_text(l.host_dh),id_text(l.signature))
    result:=play_request(t,&sv,"/api/v1/matches/announce",announce)
    link:struct {invite_token,hub_key:string}
    q:kai.Match_Request
    if !testing.expect(t,json.unmarshal_string(result,&link,.JSON,context.temp_allocator)==nil &&
       link.hub_key==id_text(sv.identity.key) &&
       kai.hex_parse(link.invite_token,q.token[:])) {return}
    url:=fmt.tprintf("/api/v1/play/%s",link.invite_token)
    join:=fmt.tprintf("%s/join",url)
    status:=play_request(t,&sv,url)
    pre:struct {active:bool,route_hints:struct {has_ipv4,has_ipv6,has_mapped:bool}}
    testing.expect(t,json.unmarshal_string(status,&pre,.JSON,context.temp_allocator)==nil &&
        pre.active && pre.route_hints.has_ipv4 && pre.route_hints.has_ipv6 &&
        pre.route_hints.has_mapped)
    q.guest.guest_key={0=7}
    body:=fmt.tprintf(`{{"guest_name":"Ada","guest_key":"%s","client_routes":["10.0.0.1:9"]}`,
                      id_text(q.guest.guest_key))
    play_request(t,&sv,join,`{"guest_key":"broken","client_routes":[]}`,400)
    play_request(t,&sv,join,`{"guest_key":null,"guest_key":null}`,400)
    joined:=play_request(t,&sv,join,body)
    reply:struct {ticket,join_code,hub_key:string,host_routes:[]string}
    testing.expect(t,json.unmarshal_string(joined,&reply,.JSON,context.temp_allocator)==nil &&
        reply.hub_key==link.hub_key && len(reply.host_routes)==2)
    decode :: proc(s:string) -> []u8 {
        data,_:=base64.decode(s,base64.DEC_URL_TABLE,context.temp_allocator,{.Strict,.No_Padding})
        return data
    }
    code:struct {service,hub_key,token:string}
    testing.expect(t,http_parse(decode(reply.join_code),&code) && code.hub_key==link.hub_key &&
        code.service==fmt.tprintf("127.0.0.1:%d",sv.http.port) && code.token==link.invite_token)
    r:=kai.Reader{data=decode(reply.ticket)}
    ticket:=kai.read_value(&r,kai.Match_Ticket)
    testing.expect(t,!r.short && len(r.data)==227 && kai.Key(ticket.guest_session_key)==q.guest.guest_key &&
        kai.match_ticket_verify(&ticket,sv.identity.key,time.to_unix_seconds(time.now()))==.None)
    kai.match_lease_sign(.Match_Poll,&l,&host)
    poll,pe:=remote.match_host(&p,.Match_Poll,&l)
    testing.expect(t,pe==.None && poll.count==1 && poll.pending_guests[0].routes[0].port==9)
    a,ae:=remote.match_join(&p,q)
    testing.expect(t,ae==.None && a.ticket.ticket_id!=ticket.ticket_id && a.host_dh==l.host_dh)
    l.current_players=2
    kai.match_lease_sign(.Match_Renew,&l,&host)
    renew:=fmt.tprintf(`{{"match_id":"%s","host_key":"%s","epoch":1,"current_players":2,`+
        `"guests_allowed":true,"joining_open":true,"routes":["8.8.8.8:9"],"signature":"%s"}}`,
        id_text(l.match_id),id_text(l.host_key),id_text(l.signature))
    pending:=play_request(t,&sv,"/api/v1/matches/renew",renew)
    testing.expect(t,strings.contains(pending,id_text(q.guest.guest_key)))
    play_request(t,&sv,join,body,409)
    l.current_players,l.guests_allowed=1,0
    kai.match_lease_sign(.Match_Renew,&l,&host)
    _,re:=remote.match_host(&p,.Match_Renew,&l)
    testing.expect_value(t,re,kai.Error.None)
    play_request(t,&sv,join,body,403)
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
    close:=fmt.tprintf(`{{"match_id":"%s","host_key":"%s","epoch":1,"revoke":true,`+
        `"signature":"%s"}}`,id_text(l.match_id),id_text(l.host_key),id_text(l.signature))
    play_request(t,&sv,"/api/v1/matches/close",close)
    play_request(t,&sv,url,"",404)
    play_request(t,&sv,join,body,404)
    if !restart(t,&sv,&p,folder,opts,&running) {return}
    play_request(t,&sv,"/api/v1/matches/announce",announce,404)
    for _ in 0..<JOIN_LIMIT {play_request(t,&sv,join,body,404)}
    play_request(t,&sv,join,body,429)
    testing.expect_value(t,authority.release_set_visibility(sv.backing,m.game_id,owner.key,
                          .Private),authority.Error.None)
    play_request(t,&sv,game,"",404)
    play_request(t,&sv,download,"",404)
    testing.expect_value(t,authority.release_set_visibility(sv.backing,m.game_id,owner.key,
                          .Public),authority.Error.None)
    file:=object_path(&sv,{owner.key,digest})
    bytes[0]~=1
    testing.expect(t,os.write_entire_file(file,bytes)==nil)
    play_request(t,&sv,download,"",404)
}
