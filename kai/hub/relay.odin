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
RELAY_RATE :: 4<<20    // bytes a second one direction of a route takes, whatever the budget leaves
RELAY_BURST :: 128<<10 // and at once
RELAY_TOTAL :: 2<<20   // bytes a second of all routes together, as kai serve starts a server

relay_forget :: proc(sv:^Server,x:^Slot) {
    x.live.route={}
    if x.live.repo=={} {return}
    for &g in sv.slots {
        if g.live.route.host==x {g.live.route={}}
    }
}

@(private)
relay_allowed :: proc(o:^authority.Team,g:^Slot) -> bool {
    h:=g.live.route.host
    return h!=nil && h.watching && g.watching && h.watch_team==g.watch_team &&
        h.live.repo!={} && g.live.repo=={} && h.c!=nil && g.c!=nil &&
        authority.team_repo_role(o,h.live.repo,h.c.peer)>=.Writer &&
        authority.team_repo_peer(o,h.live.repo,g.c.peer)
}

@(private)
request_relay :: proc(se:^Caller,id:u32,team:kai.Team_Id,r:^kai.Reader) -> bool {
    if !whole(r) {return false}
    sv:=se.sv
    if sv.options.relay_rate==0 {
        return refuse(se,id,.Unauthorized,"editor relay is disabled on this server")
    }
    o,e:=authority.team_read(sv.backing,team)
    if e!=.None {return settle(se,id,e)}
    refusal:=kai.Refusal.None
    sync.mutex_lock(&sv.lock)
    g:=&sv.slots[se.slot]
    route:=&g.live.route
    if g.watch_team!=team || !relay_allowed(&o,g) {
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

// Takes a packet from the share one direction of a route has of
// options.relay_rate, which every direction of every active route has the same
// of, and from the whole: the shares add up to it, and the whole holds while
// routes come and go. Under sv.lock.
@(private)
relay_take :: proc(sv:^Server,due:^time.Tick,now:time.Tick,size:int) -> bool {
    routes:=0
    for &x in sv.slots {routes+=int(x.live.route.active)}
    shares:=2*max(1,routes)
    share:=clamp(sv.options.relay_rate/i64(shares),1,RELAY_RATE)
    own:=relay_due(due^,now,size,share,2*RELAY_BURST/shares) or_return
    whole:=relay_due(sv.relay_due,now,size,sv.options.relay_rate,2*RELAY_BURST) or_return
    due^,sv.relay_due=own,whole
    return true
}

// When what was taken by due, and a packet of size now, is paid at rate bytes
// a second; ok is false past burst bytes at once. At least 512 bytes per
// packet also bounds the cost of small datagrams.
@(private)
relay_due :: proc(due,now:time.Tick,size:int,rate:i64,burst:int) -> (next:time.Tick,ok:bool) {
    next=due=={} || time.tick_diff(due,now)>0?now:due
    next=time.tick_add(next,time.Duration(max(512,size))*time.Second/time.Duration(rate))
    return next,time.tick_diff(now,next)<=time.Duration(burst)*time.Second/time.Duration(rate)
}

// A crossing datagram after a close, revocation or route replacement is
// dropped like any late UDP packet. The sender never supplies its own key.
@(private)
relay_packet :: proc(se:^Caller,team:kai.Team_Id,r:^kai.Reader) -> bool {
    to:=kai.read_value(r,[32]u8)
    if r.short || to=={} || r.at==len(r.data) || len(r.data)-r.at>kai.SESSION_PACKET {return false}
    packet:=r.data[r.at:]
    sv:=se.sv
    sync.mutex_lock(&sv.lock)
    defer sync.mutex_unlock(&sv.lock)
    x:=&sv.slots[se.slot]
    if !x.watching || x.watch_team!=team {return true}
    if x.live.repo=={} {
        r:=&x.live.route
        if r.active && r.host.live.dh==to && relay_take(sv,&x.live.up,time.tick_now(),len(packet)) {
            event_put(r.host,team,.Session_Data,r.dh[:],packet)
        }
        return true
    }
    for &g in sv.slots {
        r:=&g.live.route
        if !r.active || r.host!=x || r.dh!=to {continue}
        if relay_take(sv,&g.live.down,time.tick_now(),len(packet)) {
            event_put(&g,team,.Session_Data,x.live.dh[:],packet)
        }
        break
    }
    return true
}
