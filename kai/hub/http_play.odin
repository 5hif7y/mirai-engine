package hub

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "core:unicode/utf8"
import "mirai:kai"
import "mirai:kai/authority"
import "mirai:std/base"

@(private)
Play_Http :: struct {
    listener:net.TCP_Socket,
    port:int,
    accept:^thread.Thread,
    jobs:[16]Http_Job,
}

@(private)
Http_Job :: struct {
    sv:^Server,
    socket:net.TCP_Socket,
    ip:kai.Ip,
    worker:^thread.Thread,
}

@(private)
http_start :: proc(sv:^Server) -> bool {
    h:=&sv.http
    if sv.options.web_root!="" && !os.is_dir(sv.options.web_root) {return false}
    ep,ok:=net.parse_endpoint(sv.options.http_addr)
    if !ok || ep.port<0 {return false}
    if h.listener,ok=kai.socket_listen(ep);!ok {return false}
    bound,e:=net.bound_endpoint(h.listener)
    if e!=nil {net.close(h.listener);return false}
    h.port=bound.port
    h.accept=thread.create_and_start_with_poly_data(sv,http_accept,server_context(sv))
    if h.accept==nil {net.close(h.listener);return false}
    return true
}

@(private)
http_stop :: proc(sv:^Server) {
    h:=&sv.http
    if h.accept==nil {return}
    wake_listener(h.listener,h.port)
    connection_join(&h.accept)
    net.close(h.listener)
    for &j in h.jobs {connection_join(&j.worker)}
}

@(private)
http_accept :: proc(sv:^Server) {
    defer kai.thread_end()
    for {
        socket,ep,e:=net.accept_tcp(sv.http.listener)
        if sync.atomic_load(&sv.stopping) {
            if e==nil {net.close(socket)}
            return
        }
        if e!=nil {continue}
        started:=false
        for &j in sv.http.jobs {
            if j.worker!=nil && !thread.is_done(j.worker) {continue}
            connection_join(&j.worker)
            j={sv=sv,socket=socket,ip=kai.ip_of(ep.address)}
            j.worker=thread.create_and_start_with_poly_data(&j,http_run,server_context(sv))
            started=j.worker!=nil
            break
        }
        if !started {net.close(socket)}
    }
}

// One request per connection, no transfer codings or pipelining.
@(private)
Http_Request :: struct {post:bool,path,host:string,body:[]u8}

@(private)
http_read :: proc(socket:net.TCP_Socket,buf:[]u8) -> (q:Http_Request,ok:bool) {
    start:=time.tick_now()
    n,end:=0,-1
    for end<0 && n<8192 {
        if time.tick_since(start)>5*time.Second {return}
        count,e:=net.recv_tcp(socket,buf[n:8192])
        if e!=nil || count<=0 {return}
        n+=count
        end=strings.index(string(buf[:n]),"\r\n\r\n")
    }
    if end<0 {return}
    rest:=string(buf[:end])
    first,_:=strings.split_iterator(&rest,"\r\n")
    method,_:=strings.split_iterator(&first," ")
    q.path,_=strings.split_iterator(&first," ")
    q.post=method=="POST"
    if !q.post && method!="GET" || first!="HTTP/1.1" || !strings.has_prefix(q.path,"/") ||
       len(q.path)>512 || strings.contains(q.path,"..") {return}
    for c in q.path {
        if c<'!' || c>'~' || c=='%' || c=='\\' || c=='#' {return}
    }
    length:=-1
    for line in strings.split_iterator(&rest,"\r\n") {
        i:=strings.index_byte(line,':')
        if i<=0 {return}
        name:=line[:i]
        for c in name {
            if !(c>='a' && c<='z' || c>='A' && c<='Z' || c>='0' && c<='9' || c=='-') {return}
        }
        for c in line[i+1:] {if c<32 && c!='\t' || c==127 {return}}
        value:=strings.trim(line[i+1:]," \t")
        if strings.equal_fold(name,"Host") {
            if q.host!="" || len(value)==0 || len(value)>255 {return}
            for c in value {
                if !(c>='a' && c<='z' || c>='A' && c<='Z' || c>='0' && c<='9' ||
                     c=='-' || c=='.' || c=='[' || c==']' || c==':') {return}
            }
            q.host=value
        } else if strings.equal_fold(name,"Content-Length") {
            if length!=-1 || len(value)>5 || len(value)==0 {return}
            for c in value {if c<'0' || c>'9' {return}}
            size,valid:=strconv.parse_int(value,10)
            if !valid || size<0 || size>8192 {return}
            length=size
        } else if strings.equal_fold(name,"Transfer-Encoding") ||
                  strings.equal_fold(name,"Expect") {return}
    }
    if q.host=="" || q.post!=(length>0) {return}
    finish:=end+4+max(0,length)
    if n>finish {return}
    for n<finish {
        if time.tick_since(start)>5*time.Second {return}
        count,e:=net.recv_tcp(socket,buf[n:finish])
        if e!=nil || count<=0 {return}
        n+=count
    }
    q.body=buf[end+4:finish]
    return q,!strings.contains(string(q.body),"\x00")
}

@(private)
http_header :: proc(j:^Http_Job,status:int,mime:string,size:i64,digest:="") -> bool {
    reason:="Bad Request"
    switch status {
    case 200: reason="OK"
    case 403: reason="Forbidden"
    case 404: reason="Not Found"
    case 409: reason="Conflict"
    case 429: reason="Too Many Requests"
    case 500: reason="Internal Server Error"
    }
    extra:=digest==""?"":fmt.tprintf("X-Content-Digest: %s\r\n",digest)
    header:=fmt.tprintf("HTTP/1.1 %d %s\r\nConnection: close\r\nCache-Control: no-store\r\n"+
        "Referrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n"+
        "Content-Type: %s\r\nContent-Length: %d\r\n%s\r\n",status,reason,mime,size,extra)
    return kai.raw_send(j.socket,transmute([]u8)header)
}

@(private)
http_json :: proc(j:^Http_Job,data:any,status:=200) -> int {
    bytes,e:=json.marshal(data,{},context.temp_allocator)
    if e!=nil {return 500}
    if http_header(j,status,"application/json",i64(len(bytes))) {kai.raw_send(j.socket,bytes)}
    return 0
}

@(private)
http_run :: proc(j:^Http_Job) {
    defer kai.thread_end()
    defer net.close(j.socket)
    kai.socket_tune(j.socket)
    if net.set_option(j.socket,.Receive_Timeout,3*time.Second)!=nil ||
       net.set_option(j.socket,.Send_Timeout,3*time.Second)!=nil {return}
    buf:[16384]u8
    q,ok:=http_read(j.socket,buf[:])
    status:=ok?http_dispatch(j,q):400
    if status!=0 {http_json(j,struct {active:bool}{false},status)}
}

@(private)
http_dispatch :: proc(j:^Http_Job,q:Http_Request) -> int {
    path:=q.path[1:]
    prefix,_:=strings.split_iterator(&path,"/")
    if prefix!="api" {
        root:=j.sv.options.web_root
        if q.post || root=="" {return 404}
        file,mime:="index.html","text/html; charset=utf-8"
        switch q.path {
        case "/":
        case "/play.js": file,mime="play.js","text/javascript; charset=utf-8"
        case "/styles.css": file,mime="styles.css","text/css; charset=utf-8"
        case:
            if prefix!="games" && prefix!="play" || path=="" || strings.contains(path,"/") {
                return 404
            }
        }
        // Only fixed basenames reach the filesystem. Never follow an asset symlink.
        name:=fmt.tprintf("%s/%s",root,file)
        info,e:=os.lstat(name,context.temp_allocator)
        if e!=nil || info.type!=.Regular || info.size<0 || info.size>2<<20 {return 404}
        bytes,re:=os.read_entire_file(name,context.temp_allocator)
        if re!=nil {return 404}
        if http_header(j,200,mime,i64(len(bytes))) {kai.raw_send(j.socket,bytes)}
        return 0
    }
    if !strings.has_prefix(path,"v1/") || strings.has_suffix(path,"/") {return 404}
    path=path[3:]
    category,_:=strings.split_iterator(&path,"/")
    id,_:=strings.split_iterator(&path,"/")
    switch category {
    case "games":
        game:kai.Game_Id
        if q.post || !kai.hex_parse(id,game[:]) || game=={} {return 404}
        if path!="" {return http_download(j,game,path)}
        x,e:=authority.public_release(j.sv.backing,game)
        if e!=.None {return 404}
        Game :: struct {
            game_id,release_id,publisher,visibility,engine_version:string,
            net_version:u32,
            artifacts:[]Http_Artifact,
        }
        return http_json(j,Game{id_text(game),id_text(x.release_id),id_text(x.publisher),
            "public",base.text_get(x.engine_version[:]),u32(x.net_version),http_artifacts(&x)})
    case "matches":
        if !q.post || path!="" {return 404}
        return http_lease(j,id,q.body)
    case "play":
        if path!=(q.post?"join":"") {return 404}
        return http_play(j,q,id)
    }
    return 404
}

@(private)
Http_Artifact :: struct {target:string,size:i64,digest,entry:string}

@(private)
TARGETS :: [kai.Release_Target]string{
    .Linux_X86_64="linux_x86_64",.Windows_X86_64="windows_x86_64",.Darwin_Arm64="darwin_arm64",
}

@(private)
http_artifacts :: proc(x:^authority.Release_Entry) -> []Http_Artifact {
    out,e:=make([]Http_Artifact,int(x.artifact_count),context.temp_allocator)
    if e!=nil {return nil}
    targets:=TARGETS
    for &a,i in x.artifacts[:x.artifact_count] {
        out[i]={targets[a.target],i64(a.size),id_text(a.digest),base.text_get(a.entry[:])}
    }
    return out
}

@(private)
http_download :: proc(j:^Http_Job,game:kai.Game_Id,suffix:string) -> int {
    rest:=suffix
    releases,_:=strings.split_iterator(&rest,"/")
    release,_:=strings.split_iterator(&rest,"/")
    artifacts,_:=strings.split_iterator(&rest,"/")
    id:kai.Release_Id
    if releases!="releases" || artifacts!="artifacts" ||
       !kai.hex_parse(release,id[:]) || id=={} {return 404}
    x,e:=authority.public_release(j.sv.backing,game,id)
    if e!=.None {return 404}
    targets:=TARGETS
    for a in x.artifacts[:x.artifact_count] {
        if rest!=targets[a.target] {continue}
        s:=&j.sv.objects
        key:=Object_Key{x.signing_key,a.digest}
        size:=i64(a.size)
        if object_verify(s,key,size)!=.None {return 404}
        buf:[kai.RELEASE_CHUNK]u8
        if !http_header(j,200,"application/octet-stream",size,id_text(a.digest)) {return 0}
        for offset:i64=0;offset<size; {
            bytes:=buf[:min(i64(len(buf)),size-offset)]
            if sync.atomic_load(&j.sv.stopping) || s.get(s.data,key,offset,bytes)!=.None ||
               !kai.raw_send(j.socket,bytes) {return 0}
            offset+=i64(len(bytes))
            free_all(context.temp_allocator)
        }
        return 0
    }
    return 404
}

@(private)
http_routes :: proc(values:[]string,routes:^kai.Match_Routes) -> bool {
    if len(values)>len(routes) {return false}
    for value,i in values {
        if len(value)>64 {return false}
        ep,ok:=net.parse_endpoint(value)
        if !ok || ep.port<=0 {return false}
        routes[i]={kai.ip_of(ep.address),u16le(ep.port)}
    }
    return true
}

@(private)
route_text :: proc(routes:kai.Match_Routes) -> []string {
    values,e:=make([]string,len(routes),context.temp_allocator)
    if e!=nil {return nil}
    for r,i in routes {
        if r.port==0 {return values[:i]}
        values[i]=net.endpoint_to_string(net.Endpoint{kai.address_of(r.ip),int(r.port)})
    }
    return values
}

@(private)
http_failure :: proc(e:authority.Error) -> int {
    #partial switch e {
    case .Invalid_Argument: return 400
    case .Unauthorized: return 403
    case .Too_Large,.Stale,.Conflict: return 409
    case .Busy: return 429
    case .Missing,.Expired,.Gone: return 404
    }
    return 500
}

@(private)
http_parse :: proc(body:[]u8,data:^$T) -> bool {
    return utf8.valid_string(string(body)) &&
           json.unmarshal(body,data,.JSON,context.temp_allocator,
                          {.Disallow_Integer_Wrap,.Disallow_Unknown_Fields})==nil
}

@(private)
http_lease :: proc(j:^Http_Job,op:string,body:[]u8) -> int {
    kind:kai.Msg
    switch op {
    case "announce": kind=.Match_Announce
    case "renew": kind=.Match_Renew
    case "close": kind=.Match_Close
    case: return 404
    }
    input:struct {
        match_id,game_id,release_id,host_key,host_dh,signature:string,
        epoch:u64,
        max_players:u16,
        current_players:union{u16},
        guests_allowed,joining_open,revoke:union{bool},
        routes:[]string,
    }
    l:kai.Match_Lease
    if !http_parse(body,&input) || !kai.hex_parse(input.match_id,l.match_id[:]) ||
       !kai.hex_parse(input.host_key,l.host_key[:]) ||
       !kai.hex_parse(input.signature,l.signature[:]) {return 400}
    l.epoch=u64le(input.epoch)
    if kind==.Match_Announce {
        if !kai.hex_parse(input.game_id,l.game_id[:]) ||
           !kai.hex_parse(input.release_id,l.release_id[:]) ||
           !kai.hex_parse(input.host_dh,l.host_dh[:]) {return 400}
        l.max_players=u16le(input.max_players)
    }
    if kind==.Match_Close {
        if input.revoke==nil {return 400}
        l.revoke=u8(input.revoke.(bool))
    } else {
        if input.current_players==nil || input.guests_allowed==nil || input.joining_open==nil ||
           !http_routes(input.routes,&l.routes) {return 400}
        l.current_players=u16le(input.current_players.(u16))
        l.guests_allowed=u8(input.guests_allowed.(bool))
        l.joining_open=u8(input.joining_open.(bool))
    }
    sync.rw_mutex_shared_lock(&j.sv.fence)
    reply,e:=match_host(j.sv,kind,&l)
    sync.rw_mutex_shared_unlock(&j.sv.fence)
    if e!=.None {return http_failure(e)}
    if kind==.Match_Close {return http_json(j,struct {closed:bool}{true})}
    if kind==.Match_Announce {
        Announced :: struct {invite_token,match_id:string,epoch:u64,expires_at:i64,hub_key:string}
        return http_json(j,Announced{id_text(reply.invite_token),id_text(l.match_id),
                         input.epoch,i64(reply.expires_at),id_text(j.sv.identity.key)})
    }
    Guest :: struct {guest_key:string,routes:[]string}
    Renewed :: struct {expires_at:i64,pending_guests:[]Guest}
    guests:[kai.MATCH_PENDING]Guest
    for p,i in reply.pending_guests[:reply.count] {
        guests[i]={id_text(p.guest_key),route_text(p.routes)}
    }
    return http_json(j,Renewed{i64(reply.expires_at),guests[:reply.count]})
}

@(private)
http_play :: proc(j:^Http_Job,q:Http_Request,token:string) -> int {
    req:kai.Match_Request
    if !kai.hex_parse(token,req.token[:]) || req.token=={} {return 404}
    admission:kai.Match_Admission
    if q.post {
        body:struct {guest_name,guest_key:string,client_routes:[]string}
        if !http_parse(q.body,&body) || len(body.guest_name)>128 ||
           strings.trim_space(body.guest_name)=="" ||
           !kai.hex_parse(body.guest_key,req.guest.guest_key[:]) ||
           !http_routes(body.client_routes,&req.guest.routes) {return 400}
        for c in body.guest_name {if c<32 || c==127 {return 400}}
    }
    sync.rw_mutex_shared_lock(&j.sv.fence)
    // HTTP supplies a session key, never proof of an account.
    status,e:=match_play(j.sv,req,j.ip,q.post?&admission:nil)
    sync.rw_mutex_shared_unlock(&j.sv.fence)
    if e!=.None {return e==.Unauthorized && !q.post?404:http_failure(e)}
    m:=&status.m
    if !q.post {
        Hints :: struct {has_ipv4,has_ipv6,has_mapped:bool}
        Status :: struct {
            active:bool,
            game_id,release_id,publisher:string,
            guests_allowed,joining_open:bool,
            current_players,max_players:u16,
            epoch:u64,
            route_hints:Hints,
            artifacts:[]Http_Artifact,
        }
        hints:Hints
        for a in status.routes {
            if a.port==0 {break}
            switch _ in kai.address_of(a.ip) {
            case net.IP4_Address:
                hints.has_ipv4=true
                hints.has_mapped||=!kai.ip_own(a.ip)
            case net.IP6_Address: hints.has_ipv6=true
            }
        }
        return http_json(j,Status{true,id_text(m.game_id),id_text(m.release_id),
            id_text(status.entry.publisher),m.guests_allowed==1,m.joining_open==1,
            u16(m.current_players),u16(m.max_players),u64(m.epoch),hints,
            http_artifacts(&status.entry)})
    }
    Code :: struct {service,hub_key,token:string}
    Joined :: struct {
        ticket,join_code,match_id,game_id,release_id,host_key,host_dh,hub_key:string,
        epoch:u64,
        host_routes:[]string,
        expires_at:i64,
    }
    hub:=id_text(j.sv.identity.key)
    bytes,je:=json.marshal(Code{q.host,hub,token},{},context.temp_allocator)
    if je!=nil {return 500}
    encode :: proc(data:[]u8) -> string {
        return base64.encode(data,base64.ENC_URL_TABLE,context.temp_allocator,{.No_Padding})
    }
    ticket:=encode(mem.ptr_to_bytes(&admission.ticket))
    code:=encode(bytes)
    if ticket=="" || code=="" {return 500}
    return http_json(j,Joined{ticket,code,id_text(m.match_id),id_text(m.game_id),
        id_text(m.release_id),id_text(m.host_key),id_text(m.host_dh),hub,u64(m.epoch),
        route_text(admission.host_routes),i64(admission.ticket.expires_at)})
}
