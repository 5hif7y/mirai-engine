package service

import "core:crypto"
import "core:crypto/hmac"
import "core:crypto/hash"
import "core:mem"
import "core:sync"
import "core:time"
import "mirai:kai"
import "mirai:kai/authority"
import "mirai:kai/hub"
import wire "mirai:net"
import "mirai:online"

@(private)
Match_Live :: struct {
    id:online.Match_Id,
    token_hash:[32]u8,
    host_device:kai.Key,
    account:kai.Principal_Id,
    ip:kai.Ip,
    game:online.Game_Id,
    release:online.Release_Id,
    epoch,seq:u64le,
    expires:i64,
    routes:wire.Play_Routes,
    pending:[online.MATCH_PENDING]struct {guest:wire.Play_Guest,expires:i64,anonymous:bool},
}

@(private)
Match_Service :: struct {
    lock:sync.Mutex,
    live:[]Match_Live,
    joins,announces:hub.Rate_Table,
}

@(private)
match_token :: proc(sv:^Service,id:online.Match_Id,created:i64) -> (token:[32]u8) {
    domain :: "MIRAI_MATCH_INVITE_KEY_V1"
    input:[len(domain)+32]u8
    copy(input[:],domain)
    copy(input[len(domain):],sv.identity.seed[:])
    key:[32]u8
    hash.hash_bytes_to_buffer(.SHA256,input[:],key[:])
    crypto.zero_explicit(&input,size_of(input))
    // A new lease after terminal retention must not revive the earlier link.
    msg:=struct #packed {id:online.Match_Id,created:i64le}{id,i64le(created)}
    hmac.sum(.SHA256,token[:],mem.ptr_to_bytes(&msg),key[:])
    crypto.zero_explicit(&key,size_of(key))
    return
}

@(private)
Host_Reply :: struct {invite_token:wire.Key,expires_at:i64le,poll:wire.Play_Poll}

@(private)
match_host :: proc(sv:^Service,kind:wire.Play_Msg,l:^wire.Play_Lease,device:kai.Key,peer:kai.Ip) -> (
    reply:Host_Reply,error:authority.Error,
) {
    id:=online.Match_Id(l.match_id)
    if id=={} {return {},.Invalid_Argument}
    account,revoked:=authority.resolve(sv.backing.accounts,device)
    if revoked {return {},.Unauthorized}
    if host:=kai.Key(l.host_key);device!=host {
        if _,inactive:=authority.resolve(sv.backing.accounts,host);inactive {
            return {},.Unauthorized
        }
    }
    s:=&sv.matches
    sync.mutex_lock(&s.lock)
    defer sync.mutex_unlock(&s.lock)
    now:=time.to_unix_seconds(time.now())
    live,spare:^Match_Live
    ip:=hub.rate_ip(peer)
    by_ip,by_account,by_release:=0,0,0
    for &x in s.live {
        if x.id==id {live=&x;continue}
        if x.expires<=now {spare=&x;continue}
        if kind!=.Announce {continue}
        if x.account==account {by_account+=1}
        if x.ip==ip {by_ip+=1}
        if x.game==online.Game_Id(l.game_id) && x.release==online.Release_Id(l.release_id) {by_release+=1}
    }
    if live!=nil && l.seq<=live.seq {return {},.Stale}
    if kind==.Announce {
        if !hub.rate_take(&s.announces,ip,now,60,16) || by_release>=512 ||
           by_ip>=(account=={}?2:4) || account!={} && by_account>=4 {
            return {},.Busy
        }
        if live==nil {live=spare}
        if live==nil {return {},.Busy}
        prior,_,e:=match_read(sv.backing,id)
        if e!=.None && e!=.Missing {return {},e}
        reply.invite_token=match_token(sv,id,e==.Missing?now:i64(prior.created_at))
    } else if kind!=.Close && live==nil {return {},.Missing}
    hash:=authority.secret_hash(reply.invite_token)
    m:=match_update(sv.backing,kind,l,now,hash) or_return
    reply.expires_at=m.expires_at
    if kind==.Close {
        if live!=nil {live^={}}
        return
    }
    // Poll advances only the in-memory replay guard. Native Renew has no guest payload.
    live.seq=l.seq
    if live.id!=m.match_id || live.epoch!=m.epoch || m.joining_open==0 {
        live.pending={}
    }
    live.id,live.epoch,live.expires=m.match_id,m.epoch,i64(m.expires_at)
    if kind==.Announce {
        live.host_device,live.account,live.ip=device,account,ip
        live.game,live.release=m.game_id,m.release_id
    }
    live.token_hash=m.invite_token_hash
    if kind!=.Poll {live.routes={l.route_count,l.routes}}
    if kind==.Poll {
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
Match_Status :: struct {m:Match,entry:Release_Entry,routes:wire.Play_Routes}

// Resolve the durable lease again at admission. There is no route until the host reannounces.
@(private)
match_play :: proc(sv:^Service,q:wire.Play_Join,ip:kai.Ip,admit:^wire.Play_Admission=nil,
                   device:=kai.Key{}) -> (
    status:Match_Status,error:authority.Error,
) {
    s:=&sv.matches
    sync.mutex_lock(&s.lock)
    defer sync.mutex_unlock(&s.lock)
    now:=time.to_unix_seconds(time.now())
    if admit!=nil && !hub.rate_take(&s.joins,hub.rate_ip(ip),now,60,12) {return {},.Busy}
    hash:=authority.secret_hash(q.invite_token)
    for &x in s.live {
        if x.expires<=now || x.token_hash!=hash {continue}
        m,_:=match_read(sv.backing,x.id) or_return
        if m.invite_token_hash!=hash || m.epoch!=x.epoch {return {},.Missing}
        match_active(&m,now) or_return
        entry:=public_release(sv.backing,m.game_id,m.release_id) or_return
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
            match_admit_check(&m,now,user=={}) or_return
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
        expires:=min(i64(m.expires_at),now+online.MATCH_TICKET_SECONDS)
        ticket:=online.Match_Ticket{match_id=([16]u8)(m.match_id),game_id=([16]u8)(m.game_id),
            release_id=([16]u8)(m.release_id),host_key=([32]u8)(m.host_key),
            guest_session_key=([32]u8)(q.guest_dh),epoch=m.epoch,
            expires_at=i64le(expires),is_guest=u8(user=={}),account_id=([16]u8)(user)}
        crypto.rand_bytes(ticket.ticket_id[:])
        if online.match_ticket_sign(&ticket,&sv.identity)!=.None {return {},.Io}
        x.pending[slot]={{q.guest_dh,q.guest_routes},expires,user=={}}
        admit^={ticket,wire.Key(m.host_dh),x.routes}
        return
    }
    return {},.Missing
}
