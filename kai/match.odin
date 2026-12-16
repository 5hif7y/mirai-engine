package kai

import "core:mem"
import wire "mirai:net"

Match_Id :: distinct [16]u8
Ticket_Id :: distinct [16]u8
MATCH_TICKET_VERSION :: wire.TICKET_VERSION
MATCH_TICKET_SECONDS :: 30
MATCH_LEASE_SECONDS :: 90
MATCH_PENDING :: wire.PLAY_PENDING
Match_Routes :: [SESSION_CANDIDATES]Session_Candidate
Match_Ticket :: wire.Match_Ticket
Ticket_Ledger :: wire.Ticket_Ledger

match_ticket_verify :: proc(t:^Match_Ticket,hub:Key,now:i64) -> Error {
    if t==nil || hub=={} || now<0 {return .Invalid_Argument}
    if t.version!=MATCH_TICKET_VERSION {return .Version}
    if t.ticket_id=={} || t.match_id=={} || t.game_id=={} || t.release_id=={} ||
       t.host_key=={} || t.guest_session_key=={} || t.epoch==0 || t.is_guest>1 ||
       (t.is_guest==1)!=(t.account_id=={}) {return .Corrupt}
    if i64(t.expires_at)<=now {return .Expired}
    if !wire.ticket_verify(t^,wire.Key(hub),t.host_key,t.game_id,t.release_id,u64(t.epoch),now) {
        return .Unauthorized
    }
    return .None
}

match_ticket_sign :: proc(t:^Match_Ticket,hub:^Identity) -> Error {
    if t==nil || hub==nil {return .Invalid_Argument}
    t.version=MATCH_TICKET_VERSION
    payload:=wire.ticket_payload(t^)
    t.signature=([64]u8)(sign(hub,payload[:]))
    return match_ticket_verify(t,hub.key,0)
}

match_ticket_consume :: proc(t:^Match_Ticket,hub:Key,now:i64,lease:^Match_Lease,guest:Key,
                             ledger:^Ticket_Ledger) -> Error {
    match_ticket_verify(t,hub,now) or_return
    if lease==nil || ledger==nil || ([16]u8)(lease.match_id)!=t.match_id ||
       wire.Key(lease.host_key)!=t.host_key || ([16]u8)(lease.game_id)!=t.game_id ||
       ([16]u8)(lease.release_id)!=t.release_id || lease.epoch!=t.epoch ||
       wire.Key(guest)!=t.guest_session_key || lease.joining_open!=1 ||
       t.is_guest==1 && lease.guests_allowed!=1 {return .Unauthorized}
    if lease.current_players>=lease.max_players {return .No_Space}
    if !wire.ticket_consume(ledger,t.ticket_id,i64(t.expires_at),now) {return .Unauthorized}
    return .None
}

Match_Lease :: struct #packed {
    match_id:Match_Id,
    game_id:Game_Id,
    release_id:Release_Id,
    host_key:Key,
    host_dh:Key,
    epoch,seq:u64le,
    max_players,current_players:u16le,
    guests_allowed,joining_open,revoke:u8,
    routes:Match_Routes,
    signature:Signature,
}

Match_Guest :: struct #packed {guest_key:Key,routes:Match_Routes}
Match_Request :: struct #packed {token:[32]u8,guest:Match_Guest}
Match_Admission :: struct #packed {ticket:Match_Ticket,host_dh:Key,host_routes:Match_Routes}
Match_Reply :: struct #packed {
    invite_token:[32]u8,
    expires_at:i64le,
    count:u8,
    pending_guests:[MATCH_PENDING]Match_Guest,
}

@(private)
LEASE_DOMAIN :: "MIRAI_MATCH_LEASE_V2"

// Packed little-endian fields, including the entire ordered, zero-padded route array.
@(private)
match_payload :: proc(kind:Msg,l:^Match_Lease) -> (
    bytes:[len(LEASE_DOMAIN)+1+offset_of(Match_Lease,signature)]u8,
) {
    copy(bytes[:],LEASE_DOMAIN)
    bytes[len(LEASE_DOMAIN)]=u8(kind)
    copy(bytes[len(LEASE_DOMAIN)+1:],mem.ptr_to_bytes(l))
    return
}

// The two transports attest different encodings of the same durable fields.
// Keep the original signed record through the authority boundary.
Signed_Match :: union {^Match_Lease,^wire.Play_Lease}

match_fields :: proc(source:Signed_Match) -> Match_Lease {
    switch l in source {
    case ^Match_Lease: if l!=nil {return l^}
    case ^wire.Play_Lease:
        if l!=nil {
            return {match_id=Match_Id(l.match_id),game_id=Game_Id(l.game_id),
                release_id=Release_Id(l.release_id),host_key=Key(l.host_key),host_dh=Key(l.host_dh),
                epoch=l.epoch,seq=l.seq,max_players=l.max_players,current_players=l.current_players,
                guests_allowed=l.guests_allowed,joining_open=l.joining_open,revoke=l.revoke}
        }
    }
    return {}
}

PLAY_HOST_MSG :: [wire.Play_Msg]Msg{
    .Announce=.Match_Announce,.Renew=.Match_Renew,.Poll=.Match_Poll,.Close=.Match_Close,
    .Echo_Token=.None,.Join=.None,
}

match_lease_verify :: proc(kind:Msg,source:Signed_Match) -> Error {
    if play,ok:=source.(^wire.Play_Lease);ok {
        for mapped,msg in PLAY_HOST_MSG {
            if mapped==kind && wire.play_lease_verify(msg,play) {return .None}
        }
        return .Unauthorized
    }
    l,_:=source.(^Match_Lease)
    if l==nil || l.host_key=={} || l.match_id=={} || l.epoch==0 || l.seq==0 || l.guests_allowed>1 ||
       l.joining_open>1 || l.revoke>1 {return .Invalid_Argument}
    if kind==.Match_Announce && (l.game_id=={} || l.release_id=={} || l.host_dh=={} ||
       l.max_players==0 || l.current_players>l.max_players) {return .Invalid_Argument}
    payload:=match_payload(kind,l)
    if kind!=.Match_Announce && kind!=.Match_Renew && kind!=.Match_Poll && kind!=.Match_Close {
        return .Invalid_Argument
    }
    if !signature_valid(l.host_key,payload[:],l.signature) {
        return .Unauthorized
    }
    return .None
}

match_lease_sign :: proc(kind:Msg,l:^Match_Lease,host:^Identity) -> Error {
    if l==nil || host==nil {return .Invalid_Argument}
    if u64(l.seq)==max(u64) {return .Invalid_Argument}
    l.seq+=1
    l.host_key=host.key
    payload:=match_payload(kind,l)
    l.signature=sign(host,payload[:])
    return match_lease_verify(kind,l)
}
