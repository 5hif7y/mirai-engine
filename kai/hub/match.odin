package hub

import "core:crypto"
import "core:crypto/hmac"
import "core:mem"
import "core:net"
import "core:sync"
import "core:time"
import "mirai:kai"
import "mirai:kai/authority"

@(private)
Match_Live :: struct {
    id:kai.Match_Id,
    token_hash:[32]u8,
    epoch:u64le,
    expires:i64,
    routes:kai.Match_Routes,
    pending:[kai.MATCH_PENDING]struct {guest:kai.Match_Guest,expires:i64},
}

@(private)
Match_Service :: struct {
    lock:sync.Mutex,
    live:[]Match_Live,
    rates:[512]struct {ip:kai.Ip,until:i64,joins:int},
}

@(private)
JOIN_LIMIT :: 12

@(private)
join_allowed :: proc(s:^Match_Service,ip:kai.Ip,now:i64) -> bool {
    free_slot:=-1
    for &x,i in s.rates {
        if x.until<=now {free_slot=i;continue}
        if x.ip!=ip {continue}
        if x.joins>=JOIN_LIMIT {return false}
        x.joins+=1
        return true
    }
    if free_slot<0 {return false}
    s.rates[free_slot]={ip,now+60,1}
    return true
}

@(private)
match_routes_valid :: proc(routes:kai.Match_Routes) -> bool {
    ended:=false
    for r,i in routes {
        if r=={} {ended=true;continue}
        if ended || r.port==0 || r.ip=={} {return false}
        switch a in kai.address_of(r.ip) {
        case net.IP4_Address: if a[0]==0 || a[0]>=224 {return false}
        case net.IP6_Address: if a[0]==0xff {return false}
        }
        for j in 0..<i {if routes[j]==r {return false}}
    }
    return true
}

@(private)
match_host :: proc(sv:^Server,kind:kai.Msg,l:^kai.Match_Lease) -> (
    reply:kai.Match_Reply,error:authority.Error,
) {
    if !match_routes_valid(l.routes) {return {},.Invalid_Argument}
    s:=&sv.matches
    sync.mutex_lock(&s.lock)
    defer sync.mutex_unlock(&s.lock)
    now:=time.to_unix_seconds(time.now())
    live,spare:^Match_Live
    for &x in s.live {
        if x.id==l.match_id {live=&x;break}
        if x.expires<=now {spare=&x}
    }
    if kind==.Match_Announce {
        if live==nil {live=spare}
        if live==nil {return {},.Busy}
        // Regenerate the same opaque link after restart without retaining its secret.
        domain :: "MIRAI_MATCH_INVITE_V1"
        msg:[len(domain)+16]u8
        copy(msg[:],domain)
        copy(msg[len(domain):],l.match_id[:])
        hmac.sum(.SHA256,reply.invite_token[:],msg[:],sv.identity.seed[:])
    } else if kind!=.Match_Close && live==nil {return {},.Missing}
    hash:=authority.secret_hash(reply.invite_token)
    m:=authority.match_update(sv.backing,kind,l,now,hash) or_return
    reply.expires_at=m.expires_at
    if kind==.Match_Close {
        if live!=nil {live^={}}
        return
    }
    if live.id!=m.match_id || live.epoch!=m.epoch || m.guests_allowed==0 || m.joining_open==0 {
        live.pending={}
    }
    live.id,live.epoch,live.expires=m.match_id,m.epoch,i64(m.expires_at)
    live.token_hash=m.invite_token_hash
    if kind!=.Match_Poll {live.routes=l.routes}
    if kind!=.Match_Announce {
        for x in live.pending {
            if x.expires<=now {continue}
            reply.pending_guests[reply.count]=x.guest
            reply.count+=1
        }
        live.pending={}
    }
    return
}

@(private)
Match_Status :: struct {m:authority.Match,entry:authority.Release_Entry,routes:kai.Match_Routes}

// Resolve the durable lease again at admission. There is no route until the host reannounces.
@(private)
match_play :: proc(sv:^Server,q:kai.Match_Request,ip:kai.Ip,admit:^kai.Match_Admission=nil) -> (
    status:Match_Status,error:authority.Error,
) {
    s:=&sv.matches
    sync.mutex_lock(&s.lock)
    defer sync.mutex_unlock(&s.lock)
    now:=time.to_unix_seconds(time.now())
    if admit!=nil && !join_allowed(s,ip,now) {return {},.Busy}
    hash:=authority.secret_hash(q.token)
    for &x in s.live {
        if x.expires<=now || x.token_hash!=hash {continue}
        m,_:=authority.match_read(sv.backing,x.id) or_return
        if m.invite_token_hash!=hash || m.epoch!=x.epoch {return {},.Missing}
        authority.match_active(&m,now) or_return
        entry:=authority.public_release(sv.backing,m.game_id,m.release_id) or_return
        status={m,entry,x.routes}
        if admit==nil {return}
        if q.guest.guest_key=={} || !match_routes_valid(q.guest.routes) {
            return {},.Invalid_Argument
        }
        authority.match_admit_check(&m,now,true) or_return
        slot:=-1
        for p,i in x.pending {
            if p.guest.guest_key==q.guest.guest_key {slot=i;break}
            if p.expires<=now {slot=i}
        }
        if slot<0 {return {},.Busy}
        expires:=min(i64(m.expires_at),now+kai.MATCH_TICKET_SECONDS)
        ticket:=kai.Match_Ticket{match_id=([16]u8)(m.match_id),game_id=([16]u8)(m.game_id),
            release_id=([16]u8)(m.release_id),host_key=([32]u8)(m.host_key),
            guest_session_key=([32]u8)(q.guest.guest_key),epoch=m.epoch,
            expires_at=i64le(expires),is_guest=1}
        crypto.rand_bytes(ticket.ticket_id[:])
        if kai.match_ticket_sign(&ticket,&sv.identity)!=.None {return {},.Io}
        x.pending[slot]={q.guest,expires}
        admit^={ticket,m.host_dh,x.routes}
        return
    }
    return {},.Missing
}

@(private)
request_match :: proc(se:^Caller,kind:kai.Msg,id:u32,r:^kai.Reader) -> bool {
    if kind==.Match_Join {
        q:=kai.read_value(r,kai.Match_Request)
        if !whole(r) {return false}
        a:kai.Match_Admission
        _,e:=match_play(se.sv,q,kai.ip_of(se.c.remote.address),&a)
        if e==.Too_Large {return refuse(se,id,.Full,"match full")}
        return settle(se,id,e,mem.ptr_to_bytes(&a))
    }
    l:=kai.read_value(r,kai.Match_Lease)
    if !whole(r) {return false}
    reply,e:=match_host(se.sv,kind,&l)
    return settle(se,id,e,mem.ptr_to_bytes(&reply))
}
