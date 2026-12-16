package mirai_net

import "core:crypto"
import aead "core:crypto/chacha20poly1305"
import "core:crypto/ed25519"
import "core:crypto/mlkem"
import "core:encoding/base64"
import "core:encoding/endian"
import "core:mem"
import cnet "core:net"
import "core:strings"
import "core:time"
import "mirai:std/base"
import "mirai:std/serial"

PLAY_PROLOGUE :: "mirai-play/2"
PLAY_PENDING :: 16
PLAY_TIMEOUT :: 3*time.Second

Play_Msg :: enum u8 {Echo_Token,Announce,Renew,Poll,Close,Join,Inspect}
Play_Status :: enum u8 {Ok,Invalid,Unauthorized,Full,Busy,Missing,Expired,Gone,Stale,Failed}
Play_Observation :: struct {server,observed:Address,token:[16]u8}
Play_Echo_Token :: struct #packed {token:[16]u8,port:u16le}
Play_Routes :: struct {route_count:u8,routes:[ROUTE_CAPACITY]Address}
Play_Guest :: struct {guest_key:Key,using paths:Play_Routes}
Play_Poll :: struct {count:u8,pending_guests:[PLAY_PENDING]Play_Guest}
Play_Join :: struct {invite_token,guest_dh:Key,guest_routes:Play_Routes}
Play_Admission :: struct {ticket:Match_Ticket,host_dh:Key,host_routes:Play_Routes}

// Only the packed prefix before routes goes verbatim on the wire. Poll proves ownership
// with the same signed record as a mutation but does not advance durable state.
Play_Lease :: struct #packed {
    match_id,game_id,release_id:[16]u8,
    host_key,host_dh:Key,
    epoch,seq:u64le,
    max_players,current_players:u16le,
    guests_allowed,joining_open,revoke,route_count:u8,
    routes:[ROUTE_CAPACITY]Address,
    signature:[64]u8,
}

// Client sends msg and its request (lease or join). Server echoes msg and status followed
// on success by echo, invite_token + expires_at, expires_at, poll, nothing, or admission.
// The hub must verify host signatures and enforce increasing seq before applying mutations.
Play_Frame :: struct {
    msg:Play_Msg,
    status:Play_Status,
    preview:Play_Preview,
    lease:Play_Lease,
    join:Play_Join,
    echo:Play_Echo_Token,
    invite_token:Key,
    expires_at:i64le,
    poll:Play_Poll,
    admission:Play_Admission,
}

// Read-only resolution for launchers. No ticket or peer addresses before admission.
Play_Preview :: struct #packed {game_id,release_id,match_id:[16]u8}

Play_Join_Code :: struct {service:[257]u8,hub_key,token:Key}

play_service_valid :: proc(service:string) -> bool {
    if len(service)<3 || len(service)>256 {return false}
    at:=strings.last_index(service,":")
    if at<=0 || len(service)-at>6 {return false}
    for c in service[at+1:] {if c<'0' || c>'9' {return false}}
    name,port,ok:=cnet.split_port(service)
    if !ok || port<=0 || port>65535 || name=="" {return false}
    if service[0]=='[' {
        ep,valid:=cnet.parse_endpoint(service)
        _,ipv6:=ep.address.(cnet.IP6_Address)
        return valid && ipv6 && ep.port==port
    }
    for label in strings.split_iterator(&name,".") {
        if len(label)==0 || len(label)>63 || label[0]=='-' || label[len(label)-1]=='-' {
            return false
        }
        for c in label {
            if !(c>='a' && c<='z' || c>='A' && c<='Z' || c>='0' && c<='9' || c=='-') {
                return false
            }
        }
    }
    return service[at-1]!='.'
}

// Base64url(service ASCII || hub key || invitation token), no padding.
play_code_encode :: proc(code:Play_Join_Code,allocator:=context.allocator) -> string {
    c:=code
    name:=base.text_get(c.service[:])
    if !play_service_valid(name) || c.hub_key=={} || c.token=={} {return ""}
    raw:[320]u8
    n:=copy(raw[:],name)
    n+=copy(raw[n:],c.hub_key[:])
    n+=copy(raw[n:],c.token[:])
    text,e:=base64.encode(raw[:n],base64.ENC_URL_TABLE,allocator,{.No_Padding})
    return e==nil?text:""
}

play_code_decode :: proc(text:string) -> (c:Play_Join_Code,ok:bool) {
    if len(text)<90 || len(text)>427 || len(text)%4==1 {return}
    for b in text {
        if !(b>='a' && b<='z' || b>='A' && b<='Z' || b>='0' && b<='9' || b=='-' || b=='_') {
            return
        }
    }
    raw:[321]u8
    data,e:=base64.decode_into_buf(raw[:],text,base64.DEC_URL_TABLE,{.Strict,.No_Padding})
    n:=len(data)-64
    if e!=nil || n<3 || n>256 || !play_service_valid(string(data[:n])) {return}
    copy(c.service[:],data[:n])
    copy(c.hub_key[:],data[n:][:32])
    copy(c.token[:],data[n+32:])
    return c,c.hub_key!={} && c.token!={}
}

@(private)
Play_Path :: struct #packed {ip:[16]u8,port:u16le}

@(private)
play_path :: proc(a:Address) -> (p:Play_Path,ok:bool) {
    if a.zone!=0 || a.port==0 || a!=route_normalize(a) {return}
    #partial switch a.kind {
    case .IP4:
        if a.ip[0]==0 || a.ip[0]>=224 {return}
        p.ip={10=255,11=255,12=a.ip[0],13=a.ip[1],14=a.ip[2],15=a.ip[3]}
    case .IP6:
        if a.ip[0]==255 || a.ip[0]==0xfe && a.ip[1]&0xc0==0x80 {return}
        p.ip=a.ip
    case: return
    }
    p.port=u16le(a.port)
    return p,true
}

// Reserve the observed endpoint in the request so the reply never amplifies it.
PLAY_ECHO_BYTES :: 22+size_of(Play_Path)

play_echo_probe :: proc(token:[16]u8) -> (out:[PLAY_ECHO_BYTES]u8) {
    copy(out[:],"MPLAYP")
    t:=token
    copy(out[6:],t[:])
    return
}

play_echo_probe_read :: proc(data:[]u8) -> (token:[16]u8,ok:bool) {
    if len(data)!=PLAY_ECHO_BYTES || string(data[:6])!="MPLAYP" {return}
    for b in data[22:] {if b!=0 {return}}
    copy(token[:],data[6:22])
    return token,token!={}
}

play_echo_reply :: proc(token:[16]u8,observed:Address) -> (out:[PLAY_ECHO_BYTES]u8,ok:bool) {
    p,valid:=play_path(observed)
    if !valid || token=={} {return}
    out=play_echo_probe(token)
    out[5]='E'
    copy(out[22:],mem.ptr_to_bytes(&p))
    return out,true
}

play_echo_reply_read :: proc(data:[]u8,token:[16]u8) -> (Address,bool) {
    if len(data)!=PLAY_ECHO_BYTES || string(data[:6])!="MPLAYE" || token=={} {return {},false}
    t:=token
    if string(data[6:22])!=string(t[:]) {return {},false}
    p:Play_Path
    copy(mem.ptr_to_bytes(&p),data[22:])
    a:=address_unmap(p.ip,u16(p.port))
    _,valid:=play_path(a)
    return a,valid
}

// One layout for encoding, decoding and the signed lease payload.
@(private)
Play_Codec :: struct {r:serial.Bit_Reader,w:serial.Bit_Writer,reading:bool}

@(private)
play_bytes :: proc(c:^Play_Codec,data:[]u8) -> bool {
    if c.reading {return serial.bit_read_bytes(&c.r,data)}
    serial.bit_write_bytes(&c.w,data)
    return !c.w.overflow
}

@(private)
play_paths :: proc(c:^Play_Codec,count:u8,paths:[]Address) -> bool {
    if int(count)>len(paths) {return false}
    for &a,i in paths[:count] {
        p:Play_Path
        if c.reading {
            if !play_bytes(c,mem.ptr_to_bytes(&p)) {return false}
            a=address_unmap(p.ip,u16(p.port))
        }
        path,ok:=play_path(a)
        if !ok {return false}
        for prev in paths[:i] {if a==prev {return false}}
        if !c.reading && !play_bytes(c,mem.ptr_to_bytes(&path)) {return false}
    }
    return true
}

@(private)
play_routes :: proc(c:^Play_Codec,r:^Play_Routes) -> bool {
    return play_bytes(c,mem.ptr_to_bytes(&r.route_count)) && play_paths(c,r.route_count,r.routes[:])
}

@(private)
play_lease_body :: proc(c:^Play_Codec,l:^Play_Lease) -> bool {
    return play_bytes(c,mem.ptr_to_bytes(l)[:offset_of(Play_Lease,routes)]) &&
           l.match_id!={} && l.game_id!={} && l.release_id!={} && l.host_key!={} &&
           l.host_dh!={} && l.epoch>0 && l.seq>0 && l.max_players>0 &&
           l.current_players<=l.max_players && l.guests_allowed<=1 && l.joining_open<=1 &&
           l.revoke<=1 && play_paths(c,l.route_count,l.routes[:])
}

@(private)
play_lease_payload :: proc(msg:Play_Msg,l:^Play_Lease,buf:[]u8) -> []u8 {
    if l==nil || msg<.Announce || msg>.Close || msg!=.Close && l.revoke!=0 {
        return nil
    }
    c:Play_Codec
    serial.bit_writer_init(&c.w,buf)
    serial.bit_write_bytes(&c.w,transmute([]u8)string(PLAY_PROLOGUE+" lease "))
    serial.bit_write(&c.w,u64(msg),8)
    if !play_lease_body(&c,l) {return nil}
    return serial.bit_writer_flush(&c.w)
}

play_lease_sign :: proc(msg:Play_Msg,l:^Play_Lease,key:^ed25519.Private_Key) -> bool {
    if key==nil || key^=={} || l==nil {return false}
    public:Key
    ed25519.private_key_public_bytes(key,public[:])
    if public!=l.host_key {return false}
    buf:[512]u8
    body:=play_lease_payload(msg,l,buf[:])
    if len(body)==0 {return false}
    ed25519.sign(key,body,l.signature[:])
    return true
}

@(private)
play_verify :: proc(key:Key,body,sig:[]u8) -> bool {
    public:ed25519.Public_Key
    bytes:=key
    return key!={} && ed25519.public_key_set_bytes(&public,bytes[:]) &&
           ed25519.verify(&public,body,sig)
}

play_lease_verify :: proc(msg:Play_Msg,l:^Play_Lease) -> bool {
    buf:[512]u8
    body:=play_lease_payload(msg,l,buf[:])
    return len(body)>0 && play_verify(l.host_key,body,l.signature[:])
}

@(private)
play_frame :: proc(c:^Play_Codec,f:^Play_Frame,reply:bool) -> bool {
    if !play_bytes(c,mem.ptr_to_bytes(&f.msg)) || f.msg>max(Play_Msg) {return false}
    if !reply {
        switch f.msg {
        case .Echo_Token: return true
        case .Inspect: return play_bytes(c,f.invite_token[:]) && f.invite_token!={}
        case .Join:
            j:=&f.join
            return play_bytes(c,j.invite_token[:]) && play_bytes(c,j.guest_dh[:]) &&
                   j.invite_token!={} && j.guest_dh!={} && play_routes(c,&j.guest_routes)
        case .Announce,.Renew,.Poll,.Close:
            return play_lease_body(c,&f.lease) && play_bytes(c,f.lease.signature[:])
        }
    }
    if !play_bytes(c,mem.ptr_to_bytes(&f.status)) || f.status>max(Play_Status) {return false}
    if f.status!=.Ok {return true}
    switch f.msg {
    case .Echo_Token:
        return play_bytes(c,mem.ptr_to_bytes(&f.echo)) && f.echo.token!={} && f.echo.port!=0
    case .Announce,.Renew:
        if f.msg==.Announce && (!play_bytes(c,f.invite_token[:]) || f.invite_token=={}) {
            return false
        }
        return play_bytes(c,mem.ptr_to_bytes(&f.expires_at)) && f.expires_at>0
    case .Poll:
        p:=&f.poll
        if !play_bytes(c,mem.ptr_to_bytes(&p.count)) || p.count>PLAY_PENDING {return false}
        for &g in p.pending_guests[:p.count] {
            if !play_bytes(c,g.guest_key[:]) || g.guest_key=={} || !play_routes(c,&g.paths) {
                return false
            }
        }
        return true
    case .Join:
        a:=&f.admission
        return play_bytes(c,mem.ptr_to_bytes(&a.ticket)) && ticket_valid(a.ticket) &&
               play_bytes(c,a.host_dh[:]) && a.host_dh!={} && play_routes(c,&a.host_routes)
    case .Inspect:
        p:=&f.preview
        return play_bytes(c,mem.ptr_to_bytes(p)) && p.game_id!={} && p.release_id!={} &&
               p.match_id!={}
    case .Close: return true
    }
    return false
}

Play_Conn :: struct {
    socket:cnet.TCP_Socket,
    peer:Key,
    open,client:bool,
    send_key,recv_key:Key,
    sent,received:u64,
    timeout:time.Duration,
}

play_close :: proc(c:^Play_Conn) {
    if c==nil {return}
    if c.open {cnet.close(c.socket)}
    crypto.zero_explicit(c,size_of(Play_Conn))
}

// Absolute deadline across partial transfers, including slow peers sending one byte at a time.
@(private)
play_io :: proc(c:^Play_Conn,bytes:[]u8,write:bool,start:time.Tick) -> bool {
    for i:=0;i<len(bytes); {
        if time.tick_since(start)>=c.timeout {return false}
        if write {
            n,e:=cnet.send_tcp(c.socket,bytes[i:])
            i+=n
            if e==nil && n>0 {continue}
            if e!=.Would_Block {return false}
        } else {
            n,e:=cnet.recv_tcp(c.socket,bytes[i:])
            i+=n
            if e==nil && n>0 {continue}
            if e!=.Would_Block {return false}
        }
        time.sleep(time.Millisecond)
    }
    return true
}

@(private)
play_proof :: proc(n:^Noise,bytes:[]u8,signing:^ed25519.Private_Key,peer:^Key) -> bool {
    label :: PLAY_PROLOGUE+" handshake "
    msg:[len(label)+32]u8
    copy(msg[:],label)
    copy(msg[len(label):],n.h[:])
    if signing!=nil {
        ed25519.private_key_public_bytes(signing,bytes[:32])
        ed25519.sign(signing,msg[:],bytes[32:96])
        noise_encrypt(n,bytes[:96],bytes[96:])
        return true
    }
    if !noise_decrypt(n,bytes[:96],bytes[96:]) {return false}
    copy(peer[:],bytes[:32])
    return play_verify(peer^,msg[:],bytes[32:96])
}

// Fixed-size NNhfs flights: e + e1, e + ee + ekem1 + responder proof, initiator proof.
// Authenticate the pinned responder before revealing even the client's public identity.
@(private)
play_handshake :: proc(c:^Play_Conn,identity:^ed25519.Private_Key,pin:Key,start:time.Tick) -> bool {
    if cnet.set_blocking(c.socket,false)!=nil {return false}
    n:Noise
    defer crypto.zero_explicit(&n,size_of(n))
    noise_init(&n,"Noise_NNhfs_25519+MLKEM768_ChaChaPoly_SHA256",
               transmute([]u8)string(PLAY_PROLOGUE))
    e,made:=dh_key()
    if !made {return false}
    defer crypto.zero_explicit(&e,size_of(e))
    kem:mlkem.Decapsulation_Key
    defer mlkem.decapsulation_key_clear(&kem)
    first:[32+1184]u8
    second:[32+1088+16+112]u8
    last:[112]u8
    if c.client {
        copy(first[:32],e.public[:])
        if !mlkem.decapsulation_key_generate(&kem,.ML_KEM_768) {return false}
        mlkem.decapsulation_key_encaps_bytes(&kem,first[32:])
    }
    if !play_io(c,first[:],c.client,start) {return false}
    noise_mix_hash(&n,first[:32])
    noise_mix_hash(&n,first[32:])
    noise_mix_hash(&n,nil)
    remote,shared:Key
    defer crypto.zero_explicit(&shared,size_of(shared))
    if c.client {
        if !play_io(c,second[:],false,start) {return false}
        copy(remote[:],second[:32])
    } else {
        copy(remote[:],first[:32])
        copy(second[:32],e.public[:])
    }
    noise_mix_hash(&n,second[:32])
    if !secure_exchange(&shared,&e.private,&remote) {return false}
    noise_mix_key(&n,shared[:])
    ct,tag,proof:=second[32:1120],second[1120:1136],second[1136:]
    if c.client {
        if !noise_decrypt(&n,ct,tag) || !mlkem.decaps(&kem,ct,shared[:]) {return false}
    } else {
        if !mlkem.encaps_ek_raw_bytes(.ML_KEM_768,first[32:],shared[:],ct) {return false}
        noise_encrypt(&n,ct,tag)
    }
    noise_mix_key(&n,shared[:])
    if c.client {
        if !play_proof(&n,proof,nil,&c.peer) || c.peer!=pin ||
           !play_proof(&n,last[:],identity,nil) || !play_io(c,last[:],true,start) {return false}
        noise_split(&n,&c.send_key,&c.recv_key)
    } else {
        if !play_proof(&n,proof,identity,nil) || !play_io(c,second[:],true,start) ||
           !play_io(c,last[:],false,start) || !play_proof(&n,last[:],nil,&c.peer) {return false}
        noise_split(&n,&c.recv_key,&c.send_key)
    }
    return true
}

// Takes ownership of an already accepted socket, including on handshake failure.
play_accept :: proc(c:^Play_Conn,socket:cnet.TCP_Socket,identity:^ed25519.Private_Key,
                    timeout:=PLAY_TIMEOUT) -> bool {
    if c==nil || c.open {cnet.close(socket);return false}
    c^={socket=socket,open=true,timeout=timeout}
    if identity!=nil && identity^!={} && timeout>0 &&
       play_handshake(c,identity,{},time.tick_now()) {return true}
    play_close(c)
    return false
}

// Resolution is separate so the caller can retain the exact endpoint for UDP observation.
play_dial :: proc(c:^Play_Conn,address:Address,hub_key:Key,identity:^ed25519.Private_Key=nil,
                  timeout:=PLAY_TIMEOUT) -> bool {
    if c==nil || c.open || hub_key=={} || timeout<=0 {return false}
    ep,ok:=address_to_endpoint(address)
    if !ok || address.port==0 {return false}
    temporary:ed25519.Private_Key
    defer ed25519.private_key_clear(&temporary)
    key:=identity
    if key!=nil && key^=={} {return false}
    if key==nil {
        if !ed25519.private_key_generate(&temporary) {return false}
        key=&temporary
    }
    start:=time.tick_now()
    socket,e:=cnet.create_socket(cnet.family_from_endpoint(ep),.TCP)
    if e!=nil {return false}
    c^={socket=socket.(cnet.TCP_Socket),client=true,open=true,timeout=timeout}
    if cnet.set_blocking(c.socket,false)==nil && socket_connect(cnet.Socket(c.socket),address) {
        for time.tick_since(start)<timeout {
            ready,connected:=socket_connected(cnet.Socket(c.socket))
            if ready {
                if connected && play_handshake(c,key,hub_key,start) {return true}
                break
            }
            time.sleep(time.Millisecond)
        }
    }
    play_close(c)
    return false
}

@(private)
PLAY_MAX :: 2+1+PLAY_PENDING*(32+1+ROUTE_CAPACITY*size_of(Play_Path))

// Authenticated u16le length, ciphertext, tag. A failed transfer ends the stream.
@(private)
play_transfer :: proc(c:^Play_Conn,f:^Play_Frame,send:bool) -> bool {
    if c==nil || !c.open || f==nil {return false}
    key,seq:=&c.send_key,&c.sent
    if !send {key,seq=&c.recv_key,&c.received}
    if seq^==max(u64) {return false}
    start:=time.tick_now()
    buf:[2+PLAY_MAX+16]u8
    head:=buf[:2]
    codec:=Play_Codec{reading=!send}
    ctx:aead.Context
    aead.init(&ctx,key[:])
    defer aead.reset(&ctx)
    iv:=noise_iv(seq^)
    seq^+=1
    if send {
        serial.bit_writer_init(&codec.w,buf[2:][:PLAY_MAX])
        if !play_frame(&codec,f,!c.client) {return false}
        body:=serial.bit_writer_flush(&codec.w)
        endian.unchecked_put_u16le(head,u16(len(body)))
        tag:=buf[2+len(body):][:16]
        aead.seal(&ctx,body,tag,iv[:],head,body)
        return play_io(c,buf[:2+len(body)+16],true,start)
    }
    if !play_io(c,head,false,start) {return false}
    n:=int(head[0])|int(head[1])<<8
    if n==0 || n>PLAY_MAX || !play_io(c,buf[2:][:n+16],false,start) {return false}
    body:=buf[2:][:n]
    if !aead.open(&ctx,body,iv[:],head,body,buf[2+n:][:16]) {return false}
    serial.bit_reader_init(&codec.r,body)
    f^={}
    return play_frame(&codec,f,c.client) && codec.r.position==codec.r.size && !codec.r.error
}

play_send :: proc(c:^Play_Conn,f:^Play_Frame) -> bool {
    if play_transfer(c,f,true) {return true}
    play_close(c)
    return false
}

play_recv :: proc(c:^Play_Conn,f:^Play_Frame) -> bool {
    if play_transfer(c,f,false) {return true}
    play_close(c)
    return false
}

play_problem :: proc(status:Play_Status) -> string {
    switch status {
    case .Missing,.Expired,.Gone,.Stale: return "Match ended or code expired. Ask for a new code."
    case .Unauthorized: return "Joining is closed or this match requires an account."
    case .Full: return "Match full. Wait for a player to leave."
    case .Busy: return "Play is busy. Try again in a minute."
    case .Invalid: return "Invalid match. Check the game version and code."
    case .Ok,.Failed: return "Cannot reach Play. Check your connection and retry."
    }
    return ""
}
