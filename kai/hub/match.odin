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
import wire "mirai:net"

@(private)
Match_Live :: struct {
    id:kai.Match_Id,
    token_hash:[32]u8,
    host_device:kai.Key,
    ip:kai.Ip,
    game:kai.Game_Id,
    release:kai.Release_Id,
    epoch,seq:u64le,
    expires:i64,
    routes:wire.Play_Routes,
    pending:[kai.MATCH_PENDING]struct {guest:wire.Play_Guest,expires:i64,anonymous:bool},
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
match_paths :: proc(routes:kai.Match_Routes) -> (out:wire.Play_Routes,error:authority.Error) {
    for r,i in routes {
        if r=={} {continue}
        if i!=int(out.route_count) || r.port==0 || r.ip=={} {return {},.Invalid_Argument}
        ep:=net.Endpoint{kai.address_of(r.ip),int(r.port)}
        switch a in ep.address {
        case net.IP4_Address: if a[0]==0 || a[0]>=224 {return {},.Invalid_Argument}
        case net.IP6_Address:
            if a[0]==0xff || a[0]==0xfe && a[1]&0xc0==0x80 {return {},.Invalid_Argument}
        }
        for j in 0..<i {if routes[j]==r {return {},.Invalid_Argument}}
        out.routes[i]=wire.address_from_endpoint(ep)
        out.route_count+=1
    }
    return
}

// Kai sessions carry fewer candidates than native Play. Keep the host's preference order.
@(private)
match_candidates :: proc(paths:wire.Play_Routes) -> (out:kai.Match_Routes) {
    for a,i in paths.routes {
        if i>=len(out) || i>=int(paths.route_count) {break}
        ep,_:=wire.address_to_endpoint(a)
        out[i]=echo_candidate(ep)
    }
    return
}

@(private)
Host_Reply :: struct {invite_token:wire.Key,expires_at:i64le,poll:wire.Play_Poll}

@(private)
match_host :: proc(sv:^Server,kind:kai.Msg,source:kai.Signed_Match,device:kai.Key,peer:kai.Ip) -> (
    reply:Host_Reply,error:authority.Error,
) {
    l:=kai.match_fields(source)
    if l.match_id=={} {return {},.Invalid_Argument}
    if _,revoked:=authority.resolve(sv.backing.accounts,l.host_key);revoked {return {},.Unauthorized}
    if device!=l.host_key {
        if _,revoked:=authority.resolve(sv.backing.accounts,device);revoked {
            return {},.Unauthorized
        }
    }
    play,native:=source.(^wire.Play_Lease)
    paths:wire.Play_Routes
    if native {paths={play.route_count,play.routes}}
    else {paths=match_paths(l.routes) or_return}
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
    if live!=nil && l.seq<=live.seq {return {},.Stale}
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
    m:=authority.match_update(sv.backing,kind,source,now,hash) or_return
    reply.expires_at=m.expires_at
    if kind==.Match_Close {
        if live!=nil {live^={}}
        return
    }
    // Poll advances only the in-memory replay guard. Native Renew has no guest payload.
    live.seq=l.seq
    if live.id!=m.match_id || live.epoch!=m.epoch || m.joining_open==0 {
        live.pending={}
    }
    live.id,live.epoch,live.expires=m.match_id,m.epoch,i64(m.expires_at)
    if kind==.Match_Announce {
        live.host_device,live.ip,live.game,live.release=device,ip,m.game_id,m.release_id
    }
    live.token_hash=m.invite_token_hash
    if kind!=.Match_Poll {live.routes=paths}
    if kind==.Match_Poll || !native && kind==.Match_Renew {
        for x in live.pending {
            if x.expires<=now || x.anonymous && m.guests_allowed==0 {continue}
            reply.poll.pending_guests[reply.poll.count]=x.guest
            reply.poll.count+=1
        }
        live.pending={}
    }
    return
}

@(private)
Match_Status :: struct {m:authority.Match,entry:authority.Release_Entry,routes:wire.Play_Routes}

// Resolve the durable lease again at admission. There is no route until the host reannounces.
@(private)
match_play :: proc(sv:^Server,q:wire.Play_Join,ip:kai.Ip,admit:^wire.Play_Admission=nil,
                   device:=kai.Key{}) -> (
    status:Match_Status,error:authority.Error,
) {
    s:=&sv.matches
    sync.mutex_lock(&s.lock)
    defer sync.mutex_unlock(&s.lock)
    now:=time.to_unix_seconds(time.now())
    if admit!=nil && !rate_take(&s.joins,rate_ip(ip),now,60,12) {return {},.Busy}
    hash:=authority.secret_hash(q.invite_token)
    for &x in s.live {
        if x.expires<=now || x.token_hash!=hash {continue}
        m,_:=authority.match_read(sv.backing,x.id) or_return
        if m.invite_token_hash!=hash || m.epoch!=x.epoch {return {},.Missing}
        authority.match_active(&m,now) or_return
        entry:=authority.public_release(sv.backing,m.game_id,m.release_id) or_return
        status={m,entry,x.routes}
        if admit==nil {return}
        if q.guest_dh=={} {return {},.Invalid_Argument}
        user:kai.Principal_Id
        {
            a:=&sv.accounts
            sync.mutex_lock(&a.lock)
            defer sync.mutex_unlock(&a.lock)
            bound,revoked:=device_binding(a.db,device) or_return
            if !revoked {user=bound}
            authority.match_admit_check(&m,now,user=={}) or_return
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
            if p.guest.guest_key==q.guest_dh {slot=i;break}
            if p.expires<=now {slot=i}
        }
        if slot<0 {return {},.Busy}
        expires:=min(i64(m.expires_at),now+kai.MATCH_TICKET_SECONDS)
        ticket:=kai.Match_Ticket{match_id=([16]u8)(m.match_id),game_id=([16]u8)(m.game_id),
            release_id=([16]u8)(m.release_id),host_key=([32]u8)(m.host_key),
            guest_session_key=([32]u8)(q.guest_dh),epoch=m.epoch,
            expires_at=i64le(expires),is_guest=u8(user=={}),account_id=([16]u8)(user)}
        crypto.rand_bytes(ticket.ticket_id[:])
        if kai.match_ticket_sign(&ticket,&sv.identity)!=.None {return {},.Io}
        x.pending[slot]={{q.guest_dh,q.guest_routes},expires,user=={}}
        admit^={ticket,wire.Key(m.host_dh),x.routes}
        return
    }
    return {},.Missing
}

@(private)
request_match :: proc(se:^Caller,kind:kai.Msg,id:u32,r:^kai.Reader) -> bool {
    if kind==.Match_Join {
        q:=kai.read_value(r,kai.Match_Request)
        if !whole(r) {return false}
        routes,err:=match_paths(q.guest.routes)
        if err!=.None {return settle(se,id,err)}
        join:=wire.Play_Join{q.token,wire.Key(q.guest.guest_key),routes}
        admitted:wire.Play_Admission
        _,e:=match_play(se.sv,join,kai.ip_of(se.c.remote.address),&admitted,se.key)
        a:=kai.Match_Admission{admitted.ticket,kai.Key(admitted.host_dh),
                               match_candidates(admitted.host_routes)}
        if e==.Too_Large {return refuse(se,id,.Full,"match full")}
        return settle(se,id,e,mem.ptr_to_bytes(&a))
    }
    l:=kai.read_value(r,kai.Match_Lease)
    if !whole(r) {return false}
    host,e:=match_host(se.sv,kind,&l,se.key,kai.ip_of(se.c.remote.address))
    reply:=kai.Match_Reply{invite_token=host.invite_token,expires_at=host.expires_at,
                           count=host.poll.count}
    for g,i in host.poll.pending_guests[:host.poll.count] {
        reply.pending_guests[i]={kai.Key(g.guest_key),match_candidates(g.paths)}
    }
    return settle(se,id,e,mem.ptr_to_bytes(&reply))
}
