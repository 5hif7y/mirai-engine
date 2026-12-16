package kai

import "core:fmt"
import wire "mirai:net"

Match_Id :: distinct [16]u8
Ticket_Id :: distinct [16]u8
MATCH_TICKET_VERSION :: wire.TICKET_VERSION
MATCH_TICKET_SECONDS :: 30
MATCH_LEASE_SECONDS :: 90
MATCH_PENDING :: 16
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
