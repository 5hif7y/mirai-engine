package kai

import "core:fmt"
import "core:mem"

Match_Id :: distinct [16]u8
Ticket_Id :: distinct [16]u8
MATCH_TICKET_VERSION :: 1
MATCH_TICKET_SECONDS :: 30
MATCH_LEASE_SECONDS :: 90
MATCH_PENDING :: 16
Match_Routes :: [SESSION_CANDIDATES]Session_Candidate

Match_Ticket :: struct #packed {
    version:u16le,
    ticket_id:Ticket_Id,
    match_id:Match_Id,
    game_id:Game_Id,
    release_id:Release_Id,
    host_key:Key,
    guest_session_key:Key,
    epoch:u64le,
    expires_at:i64le, // Unix seconds
    is_guest:u8,
    account_id:Principal_Id,
    signature:Signature,
}

#assert(size_of(Match_Ticket)==227)
@(private)
TICKET_DOMAIN :: "MIRAI_MATCH_TICKET_V1"
@(private)
Ticket_Message :: [len(TICKET_DOMAIN)+offset_of(Match_Ticket,signature)]u8

@(private)
ticket_message :: proc(t:^Match_Ticket) -> (message:Ticket_Message) {
    copy(message[:],TICKET_DOMAIN)
    copy(message[len(TICKET_DOMAIN):],mem.ptr_to_bytes(t))
    return
}

match_ticket_verify :: proc(t:^Match_Ticket,hub:Key,now:i64) -> Error {
    if t==nil || hub=={} || now<0 {return .Invalid_Argument}
    if t.version!=MATCH_TICKET_VERSION {return .Version}
    if t.ticket_id=={} || t.match_id=={} || t.game_id=={} || t.release_id=={} ||
       t.host_key=={} || t.guest_session_key=={} || t.epoch==0 || t.is_guest>1 ||
       (t.is_guest==1)!=(t.account_id=={}) {return .Corrupt}
    if i64(t.expires_at)<=now {return .Expired}
    message:=ticket_message(t)
    if !signature_valid(hub,message[:],t.signature) {return .Unauthorized}
    return .None
}

match_ticket_sign :: proc(t:^Match_Ticket,hub:^Identity) -> Error {
    if t==nil || hub==nil {return .Invalid_Argument}
    t.version=MATCH_TICKET_VERSION
    message:=ticket_message(t)
    t.signature=sign(hub,message[:])
    return match_ticket_verify(t,hub.key,0)
}

// The host keeps this bounded set for the life of an epoch. Never evict a live ticket.
Match_Use :: struct {id:Ticket_Id,expires_at:i64}
match_ticket_consume :: proc(t:^Match_Ticket,hub:Key,now:i64,lease:^Match_Lease,guest:Key,
                             used:[]Match_Use) -> Error {
    match_ticket_verify(t,hub,now) or_return
    if lease==nil || lease.match_id!=t.match_id || lease.host_key!=t.host_key ||
       lease.game_id!=t.game_id || lease.release_id!=t.release_id || lease.epoch!=t.epoch ||
       guest!=t.guest_session_key || lease.joining_open!=1 ||
       t.is_guest==1 && lease.guests_allowed!=1 {return .Unauthorized}
    if lease.current_players>=lease.max_players {return .No_Space}
    free_slot:=-1
    for x,i in used {
        if x.id==t.ticket_id {return .Unauthorized}
        if x.expires_at<=now {free_slot=i}
    }
    if free_slot<0 {return .No_Space}
    used[free_slot]={t.ticket_id,i64(t.expires_at)}
    return .None
}

Match_Lease :: struct #packed {
    match_id:Match_Id,
    game_id:Game_Id,
    release_id:Release_Id,
    host_key:Key,
    host_dh:Key,
    epoch:u64le,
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
match_payload :: proc(kind:Msg,l:^Match_Lease) -> string {
    id,game,release,dh:[64]u8
    mid:=hex_text(l.match_id[:],id[:])
    #partial switch kind {
    case .Match_Announce:
        return fmt.tprintf("MIRAI_MATCH_ANNOUNCE_V1\n%s\n%s\n%s\n%s\n%d\n%d\n%d\n%d",mid,
            hex_text(l.game_id[:],game[:]),hex_text(l.release_id[:],release[:]),
            hex_text(l.host_dh[:],dh[:]),u64(l.epoch),u16(l.max_players),
            l.guests_allowed,l.joining_open)
    case .Match_Renew:
        return fmt.tprintf("MIRAI_MATCH_RENEW_V1\n%s\n%d\n%d\n%d\n%d",mid,u64(l.epoch),
                           u16(l.current_players),l.guests_allowed,l.joining_open)
    case .Match_Close:
        return fmt.tprintf("MIRAI_MATCH_CLOSE_V1\n%s\n%d\n%d",mid,u64(l.epoch),l.revoke)
    case .Match_Poll:
        return fmt.tprintf("MIRAI_MATCH_POLL_V1\n%s\n%d",mid,u64(l.epoch))
    }
    return ""
}

match_lease_verify :: proc(kind:Msg,l:^Match_Lease) -> Error {
    if l==nil || l.host_key=={} || l.match_id=={} || l.epoch==0 || l.guests_allowed>1 ||
       l.joining_open>1 || l.revoke>1 {return .Invalid_Argument}
    if kind==.Match_Announce && (l.game_id=={} || l.release_id=={} || l.host_dh=={} ||
       l.max_players==0 || l.current_players>l.max_players) {return .Invalid_Argument}
    payload:=match_payload(kind,l)
    if payload=="" || !signature_valid(l.host_key,transmute([]u8)payload,l.signature) {
        return .Unauthorized
    }
    return .None
}

match_lease_sign :: proc(kind:Msg,l:^Match_Lease,host:^Identity) -> Error {
    if l==nil || host==nil {return .Invalid_Argument}
    l.host_key=host.key
    payload:=match_payload(kind,l)
    if payload=="" {return .Invalid_Argument}
    l.signature=sign(host,transmute([]u8)payload)
    return match_lease_verify(kind,l)
}
