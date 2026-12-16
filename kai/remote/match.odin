package remote

import "core:mem"
import "core:time"
import "mirai:kai"

// The lease is signed by a match key, independent of the connection identity.
match_host :: proc(l:^Session,kind:kai.Msg,lease:^kai.Match_Lease) -> (
    reply:kai.Match_Reply,error:kai.Error,
) {
    kai.match_lease_verify(kind,lease) or_return
    bytes:=call(l,kind,mem.ptr_to_bytes(lease)) or_return
    r:=kai.Reader{data=bytes}
    reply=kai.read_value(&r,kai.Match_Reply)
    if r.short || r.at!=len(bytes) || reply.count>kai.MATCH_PENDING || reply.expires_at<=0 ||
       (kind==.Match_Announce)!=(reply.invite_token!={}) {return {},session_fail(l,.Corrupt)}
    return
}

match_join :: proc(l:^Session,q:kai.Match_Request) -> (a:kai.Match_Admission,error:kai.Error) {
    if q.token=={} || q.guest.guest_key=={} {return {},.Invalid_Argument}
    request:=q
    bytes:=call(l,.Match_Join,mem.ptr_to_bytes(&request)) or_return
    r:=kai.Reader{data=bytes}
    a=kai.read_value(&r,kai.Match_Admission)
    if r.short || r.at!=len(bytes) || a.host_dh=={} ||
       kai.Key(a.ticket.guest_session_key)!=q.guest.guest_key {return {},session_fail(l,.Corrupt)}
    if e:=kai.match_ticket_verify(&a.ticket,l.c.peer,time.to_unix_seconds(time.now()));e!=.None {
        return {},session_fail(l,e)
    }
    return
}
