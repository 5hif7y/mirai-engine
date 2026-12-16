package mirai_net

import "core:crypto/ed25519"
import cnet "core:net"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import "mirai:std/base"
import "mirai:std/serial"

@(test)
play_code_and_echo :: proc(t:^testing.T) {
    for service in ([]string{"host.example:3456","[::1]:7","127.0.0.1:65535"}) {
        c:=Play_Join_Code{hub_key={0=1},token={31=255}}
        base.text_set(c.service[:],service)
        text:=play_code_encode(c,context.temp_allocator)
        round,ok:=play_code_decode(text)
        testing.expect(t,ok && round==c && !strings.contains(text,"="))
        prefix:=text[:len(text)-1]
        for bad in ([]string{"","!",text[:10],
            strings.concatenate({prefix,"="},context.temp_allocator),
            strings.concatenate({prefix,"\n"},context.temp_allocator),
            strings.repeat("A",428,context.temp_allocator)}) {
            _,decoded:=play_code_decode(bad)
            testing.expect(t,!decoded)
        }
    }
    for bad in ([]string{"abc","a:0","a:65536","a/b:1","[xyz]:3","x\x00:1","x:1234567"}) {
        testing.expect(t,!play_service_valid(bad))
    }
    token:=[16]u8{0=1}
    probe:=play_echo_probe(token)
    got,valid:=play_echo_probe_read(probe[:])
    testing.expect(t,valid && got==token && string(probe[:6])=="MPLAYP")
    _,short:=play_echo_probe_read(probe[:22])
    testing.expect(t,!short)
    for a in ([]Address{address_loopback(4),address_loopback6(5)}) {
        reply,ok:=play_echo_reply(token,a)
        observed,read:=play_echo_reply_read(reply[:],token)
        testing.expect(t,ok && read && observed==a && len(reply)<=len(probe))
        for n in 0..<len(reply) {
            _,short:=play_echo_reply_read(reply[:n],token)
            testing.expect(t,!short)
        }
        reply[7]+=1
        _,wrong:=play_echo_reply_read(reply[:],token)
        testing.expect(t,!wrong)
    }
}

@(test)
play_signed_lease :: proc(t:^testing.T) {
    key:ed25519.Private_Key
    if !testing.expect(t,ed25519.private_key_generate(&key)) {return}
    defer ed25519.private_key_clear(&key)
    l:=Play_Lease{match_id={0=1},game_id={0=2},release_id={0=3},host_dh={0=4},epoch=1,
        seq=10,max_players=4,current_players=2,route_count=2,
        routes={0=address_loopback(6),1=address_loopback6(7)}}
    ed25519.private_key_public_bytes(&key,l.host_key[:])
    testing.expect(t,play_lease_sign(.Renew,&l,&key) && play_lease_verify(.Renew,&l))
    testing.expect(t,!play_lease_verify(.Poll,&l))
    out:Play_Codec
    buf:[512]u8
    serial.bit_writer_init(&out.w,buf[:])
    frame:=Play_Frame{msg=.Renew,lease=l}
    if !testing.expect(t,play_frame(&out,&frame,false)) {return}
    data:=serial.bit_writer_flush(&out.w)
    for n in 0..=len(data) {
        in_codec:=Play_Codec{reading=true}
        serial.bit_reader_init(&in_codec.r,data[:n])
        read:Play_Frame
        testing.expect(t,play_frame(&in_codec,&read,false)==(n==len(data)))
        if n==len(data) {testing.expect(t,play_lease_verify(.Renew,&read.lease))}
    }
    for bad in ([][]u8{{255},{u8(Play_Msg.Poll),255},{u8(Play_Msg.Poll),0,255}}) {
        in_codec:=Play_Codec{reading=true}
        serial.bit_reader_init(&in_codec.r,bad)
        read:Play_Frame
        testing.expect(t,!play_frame(&in_codec,&read,true))
    }
    for i in 0..<7 {
        edited:=l
        switch i {
        case 0: edited.seq+=1
        case 1: edited.current_players+=1
        case 2: edited.routes[0].port+=1
        case 3: edited.routes[1].zone=1
        case 4: edited.route_count=255
        case 5: edited.route_count=1
        case 6: edited.routes[1]=edited.routes[0]
        }
        testing.expect(t,!play_lease_verify(.Renew,&edited))
    }
}

@(test)
play_pins_and_proofs :: proc(t:^testing.T) {
    Stub :: struct {
        listener:cnet.TCP_Socket,
        key:ed25519.Private_Key,
        peer:Key,
        ok:bool,
    }
    s:Stub
    listener,e:=cnet.listen_tcp({cnet.IP4_Loopback,0})
    if !testing.expect(t,e==nil) {return}
    defer cnet.close(listener)
    ep,_:=cnet.bound_endpoint(listener)
    s.listener=listener
    account:ed25519.Private_Key
    if !testing.expect(t,ed25519.private_key_generate(&s.key) &&
                         ed25519.private_key_generate(&account)) {return}
    defer ed25519.private_key_clear(&s.key)
    defer ed25519.private_key_clear(&account)
    pin,device:Key
    ed25519.private_key_public_bytes(&s.key,pin[:])
    ed25519.private_key_public_bytes(&account,device[:])
    for i in 0..<3 {
        s.ok=false
        worker:=thread.create_and_start_with_poly_data(&s,proc(s:^Stub) {
            socket,_,err:=cnet.accept_tcp(s.listener)
            if err!=nil {return}
            c:Play_Conn
            if !play_accept(&c,socket,&s.key) {return}
            defer play_close(&c)
            s.peer=c.peer
            f:Play_Frame
            if !play_recv(&c,&f) || f.msg!=.Echo_Token {return}
            f.echo={token={0=1},port=42}
            s.ok=play_send(&c,&f)
        })
        c:Play_Conn
        expected:=pin
        if i==2 {expected=device}
        ok:=play_dial(&c,address_from_endpoint(ep),expected,i==1?&account:nil)
        testing.expect(t,ok==(i!=2))
        if ok {
            f:=Play_Frame{msg=.Echo_Token}
            testing.expect(t,play_send(&c,&f) && play_recv(&c,&f) && f.echo.port==42)
        }
        play_close(&c)
        thread.join(worker)
        thread.destroy(worker)
        testing.expect(t,s.ok==(i!=2))
        if i!=2 {testing.expect(t,s.peer!={} && (s.peer==device)==(i==1))}
    }
    // A relay terminating two exchanges cannot transplant a proof to its other transcript.
    a,b:Noise
    a.h[0],b.h[0]=1,2
    proof:[112]u8
    left,right:=a,b
    play_proof(&a,proof[:],&s.key,nil)
    testing.expect(t,noise_decrypt(&left,proof[:96],proof[96:]))
    noise_encrypt(&right,proof[:96],proof[96:])
    testing.expect(t,!play_proof(&b,proof[:],nil,&s.peer))
    start:=time.tick_now()
    c:Play_Conn
    testing.expect(t,!play_dial(&c,address_from_endpoint(ep),pin,nil,50*time.Millisecond))
    testing.expect(t,!c.open && time.tick_since(start)<time.Second)
}
