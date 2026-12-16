package hub

import "core:crypto"
import "core:crypto/hmac"
import "core:crypto/hash"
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
    host_device:kai.Key,
    ip:kai.Ip,
    game:kai.Game_Id,
    release:kai.Release_Id,
    epoch:u64le,
    expires:i64,
    routes:kai.Match_Routes,
    pending:[kai.MATCH_PENDING]struct {guest:kai.Match_Guest,expires:i64},
}

@(private)
Match_Service :: struct {
    lock:sync.Mutex,
    live:[]Match_Live,
    joins,announces:Rate_Table,
}

@(private)
Rate_Table :: struct {
    serial:u64,
    entries:[512]struct {key:[16]u8,until:i64,count:int,used:u64},
}

@(private)
rate_ip :: proc(ip:kai.Ip) -> kai.Ip {
    bucket:=ip
    if _,v6:=kai.address_of(ip).(net.IP6_Address);v6 {
        for i in 8..<16 {bucket[i]=0}
    }
    return bucket
}

// Callers serialize each table. Reuse expired slots before evicting the least recently used.
@(private)
rate_take :: proc(table:^Rate_Table,key:[16]u8,now,seconds:i64,limit:int) -> bool {
    oldest:=0
    table.serial+=1
    for &x,i in table.entries {
        if x.until<=now {oldest=i;continue}
        victim:=&table.entries[oldest]
        if victim.until>now && x.used<victim.used {oldest=i}
        if x.key!=key {continue}
        x.used=table.serial
        if x.count>=limit {return false}
        x.count+=1
        return true
    }
    table.entries[oldest]={key,now+seconds,1,table.serial}
    return true
}

@(private)
match_token :: proc(sv:^Server,id:kai.Match_Id,created:i64) -> (token:[32]u8) {
    domain :: "MIRAI_MATCH_INVITE_KEY_V1"
    input:[len(domain)+32]u8
    copy(input[:],domain)
    copy(input[len(domain):],sv.identity.seed[:])
    key:[32]u8
    hash.hash_bytes_to_buffer(.SHA256,input[:],key[:])
    crypto.zero_explicit(&input,size_of(input))
    // A new lease after terminal retention must not revive the earlier link.
    msg:=struct #packed {id:kai.Match_Id,created:i64le}{id,i64le(created)}
    hmac.sum(.SHA256,token[:],mem.ptr_to_bytes(&msg),key[:])
    crypto.zero_explicit(&key,size_of(key))
    return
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
match_host :: proc(sv:^Server,kind:kai.Msg,l:^kai.Match_Lease,device:kai.Key,peer:kai.Ip) -> (
    reply:kai.Match_Reply,error:authority.Error,
) {
    if _,revoked:=authority.resolve(sv.backing.accounts,l.host_key);revoked {return {},.Unauthorized}
    if !match_routes_valid(l.routes) {return {},.Invalid_Argument}
    s:=&sv.matches
    sync.mutex_lock(&s.lock)
    defer sync.mutex_unlock(&s.lock)
    now:=time.to_unix_seconds(time.now())
    live,spare:^Match_Live
    ip:=rate_ip(peer)
    by_ip,by_release:=0,0
    for &x in s.live {
        if x.id==l.match_id {live=&x;continue}
        if x.expires<=now {spare=&x;continue}
        if x.ip==ip {by_ip+=1}
        if x.game==l.game_id && x.release==l.release_id {by_release+=1}
    }
    if kind==.Match_Announce {
        if !rate_take(&s.announces,ip,now,60,16) || by_ip>=8 || by_release>=64 {
            return {},.Busy
        }
        if live==nil {live=spare}
        if live==nil {return {},.Busy}
        prior,_,e:=authority.match_read(sv.backing,l.match_id)
        if e!=.None && e!=.Missing {return {},e}
        reply.invite_token=match_token(sv,l.match_id,e==.Missing?now:i64(prior.created_at))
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
    if kind==.Match_Announce {
        live.host_device,live.ip,live.game,live.release=device,ip,m.game_id,m.release_id
    }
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
match_play :: proc(sv:^Server,q:kai.Match_Request,ip:kai.Ip,admit:^kai.Match_Admission=nil,device:=kai.Key{}) -> (
    status:Match_Status,error:authority.Error,
) {
    s:=&sv.matches
    sync.mutex_lock(&s.lock)
    defer sync.mutex_unlock(&s.lock)
    now:=time.to_unix_seconds(time.now())
    if admit!=nil && !rate_take(&s.joins,rate_ip(ip),now,60,12) {return {},.Busy}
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
        user,revoked:=authority.resolve(sv.backing.accounts,device)
        if revoked {return {},.Unauthorized}
        authority.match_admit_check(&m,now,user=={}) or_return
        {
            a:=&sv.accounts
            sync.mutex_lock(&a.lock)
            defer sync.mutex_unlock(&a.lock)
            for host in ([2]kai.Key{m.host_key,x.host_device}) {
                if host=={} {continue}
                owner,inactive:=device_binding(a.db,host) or_return
                if inactive || owner!={} && user!={} && (blocked(a.db,owner,user) or_return) {
                    return {},.Unauthorized
                }
            }
        }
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
            expires_at=i64le(expires),is_guest=u8(user=={}),account_id=([16]u8)(user)}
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
        _,e:=match_play(se.sv,q,kai.ip_of(se.c.remote.address),&a,se.key)
        if e==.Too_Large {return refuse(se,id,.Full,"match full")}
        return settle(se,id,e,mem.ptr_to_bytes(&a))
    }
    l:=kai.read_value(r,kai.Match_Lease)
    if !whole(r) {return false}
    reply,e:=match_host(se.sv,kind,&l,se.key,kai.ip_of(se.c.remote.address))
    return settle(se,id,e,mem.ptr_to_bytes(&reply))
}
