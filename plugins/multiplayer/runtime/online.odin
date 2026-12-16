package multiplayer

import "core:crypto"
import "core:crypto/ed25519"
import field "core:crypto/_fiat/field_curve25519"
import "core:crypto/sha2"
import "core:encoding/base64"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "mirai:host"
import "mirai:core"
import wire "mirai:net"
import "mirai:std/base"

@(private)
Join_Code :: struct {
    service,hub_key,token:string,
    direct:string `json:"direct,omitempty"`,
}

@(private)
Online_Match :: struct {
    service:[257]u8,
    game_id,release_id,match_id:[16]u8,
    hub_key,host_key,host_dh:wire.Key,
    signing:ed25519.Private_Key,
    epoch:u64,
    expires_at:i64,
    ledger:wire.Ticket_Ledger,
    code:[1024]u8,
    revoked,closed:bool,
    next_poll:f64,
    worker:^thread.Thread,
    wake:sync.Sema,
    busy,stop:bool, // atomic, one request at a time
    pending:bool,
    job:Lease_Job,
}

@(private)
Lease_Job :: struct {
    action:enum {Announce,Renew,Close},
    epoch:u64,
    guests_allowed,joining_open,revoke,dual:bool,
    max_players,current_players,port:int,
    mapped:wire.Address,
    expires_at:i64,
    code:[1024]u8,
    punch:wire.Route_Collector,
    success:bool,
}

@(private)
read_hex :: proc(text:string,dst:[]u8) -> bool {
    if len(text)!=len(dst)*2 {return false}
    _,ok:=hex.decode_into_buffer(transmute([]u8)text,dst)
    return ok
}

@(private)
hex_text :: proc(value:[$N]u8) -> string {
    bytes:=value
    encoded,err:=hex.encode(bytes[:],context.temp_allocator)
    return err==nil?string(encoded):""
}

@(private)
online_flags :: proc(w:^Open_Request,launch:^host.Launch) -> bool {
    flags:=[5]string{"--play-service","--match-join","--guest-name","--game-id","--release-id"}
    for flag in flags {
        at,on:=host.launch_flag(launch,flag)
        if !on {continue}
        value,ok:=host.launch_value(launch,at)
        if !ok || value=="" {return false}
        switch flag {
        case "--play-service": if !base.text_set(w.play_service[:],value) {return false}
        case "--match-join": if !base.text_set(w.match_join[:],value) {return false}
        case "--guest-name": w.guest_name=guest_profile(value,0).display_name
        case "--game-id": if !read_hex(value,w.game_id[:]) {return false}
        case "--release-id": if !read_hex(value,w.release_id[:]) {return false}
        }
    }
    return online_options_valid(w)
}

@(private)
online_options_valid :: proc(w:^Open_Request) -> bool {
    if w.match_join[0]!=0 && (w.server || w.connect[0]!=0 || w.host_online) {return false}
    return !w.host_online || !w.invite && w.connect[0]==0 && w.game_id!={} && w.release_id!={}
}

@(private)
token_valid :: proc(token:string) -> bool {
    if len(token)==0 || len(token)>256 {return false}
    for c in token {
        if !(c>='a' && c<='z' || c>='A' && c<='Z' || c>='0' && c<='9' || c=='-' || c=='_') {
            return false
        }
    }
    return true
}

@(private)
service_valid :: proc(service:string) -> bool {
    if len(service)>256 {return false}
    for c in service {
        if !(c>='a' && c<='z' || c>='A' && c<='Z' || c>='0' && c<='9' ||
             c=='.' || c=='-' || c==':' || c=='[' || c==']') {return false}
    }
    name,port,ok:=net.split_port(service)
    return ok && name!="" && port>0 && port<=65535
}

// A configured pin always wins. Never downgrade a failed service admission to direct access.
@(private)
join_read :: proc(w:^Open_Request) -> (code:Join_Code,ok:bool) {
    service:=base.text_get(w.play_service[:])
    if at:=strings.index(service,"#");at>=0 {
        code.hub_key,service=service[at+1:],service[:at]
        if len(code.hub_key)!=64 {return {},false}
    }
    code.service=service
    if w.host_online {return code,service_valid(service) && code.hub_key!=""}
    text:=strings.trim_space(base.text_get(w.match_join[:]))
    if _,why:=wire.invite_decode(text);why==.None {return {direct=text},true}
    if strings.has_prefix(text,"https://") || strings.has_prefix(text,"http://") {
        rest:=text[strings.index(text,"://")+3:]
        slash:=strings.index(rest,"/")
        if slash<=0 || !strings.has_prefix(rest[slash:],"/play/") {return {},false}
        if service!="" && service!=rest[:slash] {return {},false}
        code.service,code.token=rest[:slash],rest[slash+6:]
    } else {
        buf:[768]u8
        bytes,err:=base64.decode_into_buf(buf[:],text,base64.DEC_URL_TABLE,{.Strict,.No_Padding})
        if err==nil && len(bytes)>0 && bytes[0]=='{' {
            bundle:Join_Code
            if json.unmarshal(bytes,&bundle,.JSON,allocator=context.temp_allocator)!=nil {
                return {},false
            }
            if bundle.token=="" && bundle.direct!="" {
                _,why:=wire.invite_decode(bundle.direct)
                return bundle,why==.None
            }
            if service!="" && bundle.service!=service ||
               code.hub_key!="" && !strings.equal_fold(code.hub_key,bundle.hub_key) {
                return {},false
            }
            code=bundle
        } else {code.token=text}
    }
    return code,service_valid(code.service) && token_valid(code.token) && len(code.hub_key)==64
}

@(private)
play_send :: proc(socket:net.TCP_Socket,data:[]u8) -> bool {
    sent:=0
    for sent<len(data) {
        n,err:=net.send_tcp(socket,data[sent:])
        if err!=nil || n<=0 {return false}
        sent+=n
    }
    return true
}

// The play API sends one bounded JSON document with an explicit Content-Length.
@(private)
play_post :: proc(service,path:string,request:any,response:^$T) -> bool {
    if !service_valid(service) {return false}
    body,err:=json.marshal(request,allocator=context.temp_allocator)
    if err!=nil || len(body)>16384 {return false}
    socket,dial:=net.dial_tcp(service)
    if dial!=nil {return false}
    defer net.close(socket)
    limit:=3*time.Second
    if net.set_option(socket,.Send_Timeout,limit)!=nil {return false}
    header:=fmt.tprintf("POST %s HTTP/1.1\r\nHost: %s\r\nContent-Type: application/json\r\n"+
                       "Content-Length: %d\r\nConnection: close\r\n\r\n",path,service,len(body))
    if !play_send(socket,transmute([]u8)header) || !play_send(socket,body) {return false}
    buf,allocation:=make([]u8,65536,context.temp_allocator)
    if allocation!=nil {return false}
    start:=time.tick_now()
    used,offset,size:=0,0,-1
    for used<len(buf) {
        remaining:=limit-time.tick_since(start)
        if remaining<time.Millisecond || net.set_option(socket,.Receive_Timeout,remaining)!=nil {
            return false
        }
        n,read:=net.recv_tcp(socket,buf[used:])
        if read!=nil || n<=0 {return false}
        used+=n
        if offset==0 {
            end:=strings.index(string(buf[:used]),"\r\n\r\n")
            if end<0 && used<8192 {continue}
            if end<0 || end>8192 {return false}
            offset=end+4
            lines:=string(buf[:end])
            status,_:=strings.split_iterator(&lines,"\r\n")
            if !strings.has_prefix(status,"HTTP/1.1 200 ") {return false}
            for line in strings.split_iterator(&lines,"\r\n") {
                at:=strings.index(line,":")
                if at<=0 || strings.equal_fold(line[:at],"Transfer-Encoding") {return false}
                if strings.equal_fold(line[:at],"Content-Length") {
                    if size>=0 {return false}
                    parsed,ok:=strconv.parse_int(strings.trim_space(line[at+1:]),10)
                    if !ok || parsed<=0 || parsed>len(buf)-offset {return false}
                    size=parsed
                }
            }
            if size<=0 {return false}
        }
        if used>=offset+size {
            return used==offset+size && json.unmarshal(buf[offset:used],response,.JSON,
                allocator=context.temp_allocator,flags={.Disallow_Integer_Wrap})==nil
        }
    }
    return false
}

// The hub signature covers host_key. Authenticate the advertised Noise responder too,
// using the Montgomery coordinate u=(1+y)/(1-y) of the same Ed25519 public key.
@(private)
match_dh :: proc(host_key:wire.Key) -> (dh:wire.Key) {
    public:ed25519.Public_Key
    bytes:=host_key
    if !ed25519.public_key_set_bytes(&public,bytes[:]) {return}
    bytes[31]&=0x7f
    y,one,inverse,u:field.Tight_Field_Element
    num,den:field.Loose_Field_Element
    field.fe_from_bytes(&y,&bytes)
    field.fe_one(&one)
    field.fe_add(&num,&one,&y)
    field.fe_sub(&den,&one,&y)
    field.fe_carry_inv(&inverse,&den)
    field.fe_carry_mul(&u,&num,field.fe_relax_cast(&inverse))
    field.fe_to_bytes(&dh,&u)
    return
}

@(private)
match_identity :: proc(m:^Online_Match) -> (id:wire.Dh_Key,ok:bool) {
    seed,scalar:wire.Key
    digest:[64]u8
    hash:sha2.Context_512
    defer crypto.zero_explicit(&seed,size_of(seed))
    defer crypto.zero_explicit(&scalar,size_of(scalar))
    defer crypto.zero_explicit(&digest,size_of(digest))
    defer crypto.zero_explicit(&hash,size_of(hash))
    crypto.rand_bytes(seed[:])
    if !ed25519.private_key_set_bytes(&m.signing,seed[:]) {return}
    ed25519.private_key_public_bytes(&m.signing,m.host_key[:])
    sha2.init_512(&hash)
    sha2.update(&hash,seed[:])
    sha2.final(&hash,digest[:])
    copy(scalar[:],digest[:32])
    id=wire.dh_key_from(&scalar)
    m.host_dh=id.public
    return id,id.public==match_dh(m.host_key)
}

@(private)
local_routes :: proc(port:int,dual:bool,mapped:wire.Address={}) -> []string {
    routes:wire.Route_Collector
    invite:=wire.invite_make({},port,nil,dual)
    invite.public=mapped
    wire.invite_routes(&routes,invite)
    list,err:=make([]string,routes.diagnostics.collected,context.temp_allocator)
    if err!=nil {return nil}
    for &text,i in list {
        ep,_:=wire.address_to_endpoint(routes.addresses[i])
        text=net.endpoint_to_string(ep)
    }
    return list
}

@(private)
collect_routes :: proc(routes:^wire.Route_Collector,texts:[]string,dual:bool) {
    for text in texts[:min(len(texts),wire.ROUTE_CAPACITY)] {
        a,ok:=wire.address_parse(text)
        if !ok || !dual && a.kind==.IP6 || a.ip[0]==255 ||
           a.kind==.IP4 && a.ip[0]>=224 {continue}
        wire.route_add(routes,{a,.Manual})
    }
}

@(private)
punch_routes :: proc(udp:^wire.Udp,routes:^wire.Route_Collector) {
    transport:=wire.udp_transport(udp)
    batch:[wire.ROUTE_CAPACITY]wire.Datagram
    marker:=[1]u8{0}
    n:=routes.diagnostics.collected
    for a,i in routes.addresses[:n] {batch[i]={a,marker[:]}}
    if n>0 {transport.send(transport.data,batch[:n])}
}

@(private)
Join_Reply :: struct {
    ticket,match_id,game_id,release_id,host_key,host_dh,hub_key:string,
    epoch:u64,
    host_routes:[]string,
    expires_at:i64,
}

@(private)
online_join :: proc(s:^Net_Session,code:Join_Code,routes:^wire.Route_Collector,
                    desc:^wire.Host_Desc) -> (ticket:wire.Match_Ticket,ok:bool) {
    id,made:=wire.dh_key()
    if !made {return}
    defer crypto.zero_explicit(&id,size_of(id))
    name:=guest_profile(base.text_get(s.wanted.guest_name[:]),0)
    preview:=base.text_get(name.display_name[:])
    req:=struct {guest_name,guest_key:string,client_routes:[]string}{
        preview[:base.text_fit(preview,64)],hex_text(id.public),
        local_routes(int(s.udp.address.port),s.udp.dual),
    }
    reply:Join_Reply
    path:=fmt.tprintf("/api/v1/play/%s/join",code.token)
    hub:wire.Key
    if !read_hex(code.hub_key,hub[:]) || hub=={} ||
       !play_post(code.service,path,req,&reply) {return}
    t,decoded:=wire.ticket_decode(reply.ticket)
    now:=time.time_to_unix(time.now())
    if !decoded || reply.hub_key!=hex_text(hub) || reply.match_id!=hex_text(t.match_id) ||
       reply.game_id!=hex_text(t.game_id) || reply.release_id!=hex_text(t.release_id) ||
       reply.host_key!=hex_text(t.host_key) || reply.epoch!=u64(t.epoch) ||
       t.guest_session_key!=id.public || reply.expires_at<=now ||
       s.wanted.game_id!={} && s.wanted.game_id!=t.game_id ||
       s.wanted.release_id!={} && s.wanted.release_id!=t.release_id ||
       !wire.ticket_verify(t,hub,t.host_key,t.game_id,t.release_id,reply.epoch,now) ||
       reply.host_dh!=hex_text(match_dh(t.host_key)) {return}
    collect_routes(routes,reply.host_routes,s.udp.dual)
    if routes.diagnostics.collected==0 {return}
    desc.identity=id
    punch_routes(&s.udp,routes)
    return t,true
}

@(private)
lease_signature :: proc(m:^Online_Match,payload:string) -> string {
    signature:[64]u8
    ed25519.sign(&m.signing,transmute([]u8)payload,signature[:])
    return hex_text(signature)
}

@(private)
lease_request :: proc(m:^Online_Match,j:^Lease_Job) -> bool {
    service:=base.text_get(m.service[:])
    id,key:=hex_text(m.match_id),hex_text(m.host_key)
    epoch:=j.epoch
    guests,open:=j.guests_allowed,j.joining_open
    switch j.action {
    case .Announce:
        game,release,dh:=hex_text(m.game_id),hex_text(m.release_id),hex_text(m.host_dh)
        text:=fmt.tprintf("MIRAI_MATCH_ANNOUNCE_V1\n%s\n%s\n%s\n%s\n%d\n%d\n%d\n%d",
                          id,game,release,dh,epoch,j.max_players,int(guests),int(open))
        req:=struct {
            match_id,game_id,release_id,host_key,host_dh:string,
            epoch:u64,
            max_players,current_players:int,
            guests_allowed,joining_open:bool,
            routes:[]string,
            signature:string,
        }{id,game,release,key,dh,epoch,j.max_players,j.current_players,guests,open,
          local_routes(j.port,j.dual,j.mapped),lease_signature(m,text)}
        reply:struct {invite_token,match_id,hub_key:string,epoch:u64,expires_at:i64}
        posted:=play_post(service,"/api/v1/matches/announce",req,&reply)
        if !posted ||
           reply.match_id!=id || reply.epoch!=epoch || reply.hub_key!=hex_text(m.hub_key) ||
           !token_valid(reply.invite_token) {return false}
        code:=Join_Code{service=service,hub_key=reply.hub_key,token=reply.invite_token}
        raw,err:=json.marshal(code,allocator=context.temp_allocator)
        if err!=nil {return false}
        _,encoded:=base64.encode_into_buf(j.code[:],raw,base64.ENC_URL_TABLE,{.No_Padding})
        if encoded!=nil {return false}
        j.expires_at=reply.expires_at
    case .Renew:
        text:=fmt.tprintf("MIRAI_MATCH_RENEW_V1\n%s\n%d\n%d\n%d\n%d",
                          id,epoch,j.current_players,int(guests),int(open))
        req:=struct {
            match_id,host_key:string,
            epoch:u64,
            current_players:int,
            guests_allowed,joining_open:bool,
            routes:[]string,
            signature:string,
        }{id,key,epoch,j.current_players,guests,open,local_routes(j.port,j.dual,j.mapped),
          lease_signature(m,text)}
        reply:struct {
            expires_at:i64,
            pending_guests:[]struct {guest_key:string,routes:[]string},
        }
        if !play_post(service,"/api/v1/matches/renew",req,&reply) {return false}
        j.expires_at=reply.expires_at
        for guest in reply.pending_guests {
            guest_key:wire.Key
            if !read_hex(guest.guest_key,guest_key[:]) || guest_key=={} {continue}
            collect_routes(&j.punch,guest.routes,j.dual)
            if j.punch.diagnostics.collected==wire.ROUTE_CAPACITY {break}
        }
    case .Close:
        text:=fmt.tprintf("MIRAI_MATCH_CLOSE_V1\n%s\n%d\n%d",id,epoch,int(j.revoke))
        req:=struct {match_id,host_key:string,epoch:u64,revoke:bool,signature:string}{
            id,key,epoch,j.revoke,lease_signature(m,text),
        }
        reply:struct {closed:bool}
        return play_post(service,"/api/v1/matches/close",req,&reply) && reply.closed
    }
    return j.expires_at>time.time_to_unix(time.now())
}

@(private)
lease_snapshot :: proc(s:^Net_Session) -> (j:Lease_Job) {
    j.epoch=s.online.epoch
    j.port,j.dual=s.port,s.udp.dual
    j.guests_allowed,j.joining_open=!s.account_only,!s.joining_closed
    j.max_players,j.current_players=s.desc.max_clients,s.connections
    if s.mapping_on {
        if status:=wire.mapping_poll(&s.mapping);status.phase==.Mapped {j.mapped=status.external}
    }
    return
}

// The worker sees immutable host credentials and a single snapshot. The frame
// hands it work by semaphore and owns the game socket throughout.
@(private)
lease_worker :: proc(t:^thread.Thread) {
    m:=(^Online_Match)(t.data)
    for {
        sync.sema_wait(&m.wake)
        if sync.atomic_load(&m.stop) {return}
        m.job.success=lease_request(m,&m.job)
        free_all(context.temp_allocator)
        sync.atomic_store(&m.busy,false)
    }
}

@(private)
online_host :: proc(s:^Net_Session,code:Join_Code,desc:^wire.Host_Desc) -> bool {
    m,err:=new(Online_Match,s.allocator)
    if err!=nil {return false}
    s.online=m
    m.game_id,m.release_id,m.epoch=s.wanted.game_id,s.wanted.release_id,1
    if !base.text_set(m.service[:],code.service) || !read_hex(code.hub_key,m.hub_key[:]) ||
       m.hub_key=={} {return false}
    identity,made:=match_identity(m)
    defer crypto.zero_explicit(&identity,size_of(identity))
    if !made {return false}
    desc.identity=identity
    desc.authorize={data=s,check=match_authorize}
    desc.connected_claim=true
    crypto.rand_bytes(m.match_id[:])
    if !s.invite_lan {s.mapping_on=wire.mapping_start(&s.mapping,u16(s.port),s.allocator)}
    j:=lease_snapshot(s)
    if !lease_request(m,&j) {return false}
    m.code,m.expires_at=j.code,j.expires_at
    context.allocator=s.allocator
    m.worker=thread.create(lease_worker)
    if m.worker==nil {return false}
    m.worker.data=m
    thread.start(m.worker)
    return true
}

@(private)
online_poll :: proc(s:^Net_Session) {
    m:=s.online
    if m==nil || m.worker==nil || sync.atomic_load(&m.busy) {return}
    if m.pending {
        m.pending=false
        if m.job.action==.Close {
            m.closed=m.job.success
        } else if m.job.success && !m.revoked {
            m.expires_at=m.job.expires_at
            if m.job.action==.Announce {m.code=m.job.code}
            if !s.joining_closed {punch_routes(&s.udp,&m.job.punch)}
        }
    }
    if m.closed || s.now<m.next_poll {return}
    retry_announce:=m.job.action==.Renew && !m.job.success
    m.job=lease_snapshot(s)
    if m.revoked {
        m.job.action,m.job.revoke,m.job.epoch=.Close,true,m.epoch-1
    } else if m.expires_at!=0 && time.time_to_unix(time.now())>=m.expires_at {
        m.code={}
        return
    } else if m.expires_at!=0 && !retry_announce {
        m.job.action=.Renew
    }
    m.pending,m.next_poll=true,s.now+1
    sync.atomic_store(&m.busy,true)
    sync.sema_post(&m.wake)
}

host_revoke_invite :: proc(s:^Net_Session) -> bool {
    if s==nil || s.online==nil || s.online.revoked {return false}
    m:=s.online
    m.epoch+=1
    m.revoked,m.next_poll,m.code=true,0,{}
    return true
}

// After the hub acknowledges revocation, publish a fresh match on the next poll.
host_invite_create :: proc(s:^Net_Session) -> bool {
    if s==nil || s.online==nil || !s.online.closed {return false}
    m:=s.online
    crypto.rand_bytes(m.match_id[:])
    m.closed,m.revoked,m.next_poll,m.expires_at=false,false,0,0
    return true
}

join_code :: proc(s:core.Ref(Net_Session)) -> string {
    if s.ptr==nil || s.online==nil {return ""}
    return base.text_get(s.online.code[:])
}

@(private)
online_end :: proc(s:^Net_Session) {
    m:=s.online
    if m==nil {return}
    if m.worker!=nil {
        sync.atomic_store(&m.stop,true)
        sync.sema_post(&m.wake)
        thread.join(m.worker)
        thread.destroy(m.worker)
    }
    if !m.closed && !(m.pending && m.job.action==.Close && m.job.success) &&
       (m.expires_at!=0 || m.worker!=nil) {
        j:=Lease_Job{action=.Close,epoch=m.epoch-u64(m.revoked),revoke=m.revoked}
        lease_request(m,&j)
    }
    crypto.zero_explicit(m,size_of(Online_Match))
    free(m,s.allocator)
    s.online=nil
}
