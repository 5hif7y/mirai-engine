package hub

import "core:sync"
import "core:time"
import "mirai:kai"
import "mirai:kai/authority"

// A guest holds at most one introduction on its watching connection. The
// host is the actual slot that received Session_Meet, never a network address.
// Under sv.lock. A slot loses its routes before it can be reused.
@(private)
Route :: struct {
    host:^Slot,
    dh:[32]u8,
    active:bool,
}

RELAY_ROUTES :: 32
RELAY_PER_HOST :: 8
RELAY_RATE :: 4<<20 // bytes per second per direction
RELAY_BURST :: 128<<10

@(private)
relay_forget :: proc(sv:^Server,x:^Slot) {
    x.live.route={}
    if x.live.repo=={} {return}
    for &g in sv.slots {
        if g.live.route.host==x {g.live.route={}}
    }
}

@(private)
relay_allowed :: proc(o:^authority.Org,g:^Slot) -> bool {
    h:=g.live.route.host
    return h!=nil && h.watching && g.watching && h.watch_org==g.watch_org &&
        h.live.repo!={} && g.live.repo=={} && h.c!=nil && g.c!=nil &&
        authority.org_repo_role(o,h.live.repo,h.c.peer)>=.Writer &&
        authority.org_repo_peer(o,h.live.repo,g.c.peer)
}

@(private)
request_relay :: proc(se:^Caller,id:u32,org:kai.Org_Id,r:^kai.Reader) -> bool {
    if !whole(r) {return false}
    sv:=se.sv
    o,e:=authority.org_read(sv.backing,org)
    if e!=.None {return settle(se,id,e)}
    refusal:=kai.Refusal.None
    sync.mutex_lock(&sv.lock)
    g:=&sv.slots[se.slot]
    route:=&g.live.route
    if g.watch_org!=org || !relay_allowed(&o,g) {
        refusal=.Unauthorized
    } else if !route.active {
        total,hosted:=0,0
        for &other in sv.slots {
            x:=&other.live.route
            if !x.active {continue}
            total+=1
            if x.host!=route.host {continue}
            hosted+=1
            if x.dh==route.dh || other.c.peer==g.c.peer {refusal=.Busy}
        }
        if total>=RELAY_ROUTES || hosted>=RELAY_PER_HOST {refusal=.Busy}
        route.active=refusal==.None
    }
    sync.mutex_unlock(&sv.lock)
    if refusal==.Busy {return refuse(se,id,.Busy,"the relay is full or already in use by this device: try again later")}
    if refusal!=.None {return refuse(se,id,refusal,"a relay needs a current introduction on this connection: join the live session again")}
    return answer(se,id)
}

// At least 512 bytes per packet also bounds the cost of small datagrams.
@(private)
relay_take :: proc(due:^time.Tick,now:time.Tick,size:int) -> bool {
    if due^=={} || time.tick_diff(due^,now)>0 {due^=now}
    next:=time.tick_add(due^,time.Duration(max(512,size))*time.Second/RELAY_RATE)
    if time.tick_diff(now,next)>RELAY_BURST*time.Second/RELAY_RATE {return false}
    due^=next
    return true
}

// A crossing datagram after a close, revocation or route replacement is
// dropped like any late UDP packet. The sender never supplies its own key.
@(private)
relay_packet :: proc(se:^Caller,org:kai.Org_Id,r:^kai.Reader) -> bool {
    to:=kai.read_value(r,[32]u8)
    if r.short || to=={} || r.at==len(r.data) || len(r.data)-r.at>kai.SESSION_PACKET {return false}
    packet:=r.data[r.at:]
    sv:=se.sv
    sync.mutex_lock(&sv.lock)
    defer sync.mutex_unlock(&sv.lock)
    x:=&sv.slots[se.slot]
    if !x.watching || x.watch_org!=org {return true}
    if x.live.repo=={} {
        r:=&x.live.route
        if r.active && r.host.live.dh==to && relay_take(&x.live.up,time.tick_now(),len(packet)) {
            event_put(r.host,org,.Session_Data,r.dh[:],packet)
        }
        return true
    }
    for &g in sv.slots {
        r:=&g.live.route
        if !r.active || r.host!=x || r.dh!=to {continue}
        if relay_take(&g.live.down,time.tick_now(),len(packet)) {
            event_put(&g,org,.Session_Data,x.live.dh[:],packet)
        }
        break
    }
    return true
}
