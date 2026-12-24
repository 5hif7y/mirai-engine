package hub

import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "mirai:kai"
import "mirai:kai/remote"

@(test)
relay_carries_both_directions_only_when_enabled :: proc(t:^testing.T) {
    for enabled in ([2]bool{false,true}) {
        x:=new(Live_Team)
        defer free(x)
        ok:=live_team(t,x,enabled?"relay-on":"relay-off",enabled)
        defer live_team_close(x)
        if !ok {return}
        team:=x.team
        host,guest:=&x.ana.l,&x.cai.l
        hh,gh:=[32]u8{0=1},[32]u8{0=2}
        for l in ([]^remote.Session{host,guest}) {
            if !testing.expect_value(t,remote.watch(l,team),kai.Error.None) {return}
        }
        testing.expect_value(t,remote.live_open(host,team,x.repo,{0=1},hh,nil),kai.Error.None)
        _,join:=remote.live_join(guest,team,x.repo,x.ana.identity.key,gh,nil)
        if !testing.expect_value(t,join,kai.Error.None) {return}
        opened:=relay_ask(guest,team)
        if !enabled {
            testing.expect(t,opened==.Unauthorized && strings.contains(guest.why,"disabled"))
            sync.mutex_guard(&x.sv.lock)
            for &slot in x.sv.slots {testing.expect(t,!slot.live.route.active)}
            continue
        }
        testing.expect_value(t,opened,kai.Error.None)
        id:=team
        testing.expect(t,kai.conn_send(guest.c,.Session_Data,{0,0,0,0},id[:],hh[:],{1}))
        up,came:=live_event(host,.Session_Data)
        testing.expect(t,came && up.dh==gh && string(up.packet)=="\x01")
        testing.expect(t,kai.conn_send(host.c,.Session_Data,{0,0,0,0},id[:],gh[:],{2,3}))
        down,went:=live_event(guest,.Session_Data)
        testing.expect(t,went && down.dh==hh && string(down.packet)=="\x02\x03")
    }
}

// Whatever the routes ask, the relay carries no more than its budget, evenly
// between those that ask for more than their share, and never at the cost of
// one that asks for less; no direction passes its own limit.
@(test)
relay_budget_is_shared_by_every_direction :: proc(t:^testing.T) {
    SECONDS :: 20
    PACKET :: kai.SESSION_PACKET
    cases:=[?]struct{routes:int,budget:i64}{
        {1,64<<10},{3,1<<20},{RELAY_ROUTES,1<<20},{RELAY_ROUTES,32<<20},{1,64<<20},
    }
    for c in cases {
        slots:=make([]Slot,c.routes+1,context.temp_allocator)
        for &x in slots[1:] {x.live.route.active=true}
        sv:=new(Server,context.temp_allocator)
        sv.slots,sv.options.relay_rate=slots,c.budget
        share:=min(c.budget/i64(2*c.routes),RELAY_RATE)
        // The first direction asks for half its share, the others for twice theirs.
        carried:=make([]i64,2*c.routes,context.temp_allocator)
        asked:=make([]time.Duration,2*c.routes,context.temp_allocator)
        step:=time.Duration(PACKET)*time.Second/time.Duration(2*share)
        denied:=0
        start:=time.tick_now()
        for at:=time.Duration(0);at<SECONDS*time.Second;at+=step {
            for &total,i in carried {
                if at<asked[i] {continue}
                asked[i]+=i==0?4*step:step
                live:=&slots[1+i/2].live
                due:=i%2==0?&live.up:&live.down
                if relay_take(sv,due,time.tick_add(start,at),PACKET) {total+=PACKET} else if i==0 {denied+=1}
            }
        }
        sum:i64
        for total,i in carried {
            sum+=total
            fair:=i==0?share/2:share
            testing.expectf(t,abs(total-fair*SECONDS)<=fair*SECONDS/20+RELAY_BURST,"%v: direction %d took %d of %d",c,i,total,fair*SECONDS)
        }
        testing.expectf(t,denied==0,"%v: %d packets within a share were dropped",c,denied)
        testing.expectf(t,sum<=c.budget*SECONDS+2*RELAY_BURST,"%v: %d in all",c,sum)
    }
}

// A route that opens again and again gets nothing past the budget.
@(test)
relay_budget_holds_while_routes_come_and_go :: proc(t:^testing.T) {
    sv:=new(Server,context.temp_allocator)
    sv.slots=make([]Slot,2,context.temp_allocator)
    sv.options.relay_rate=256<<10
    start:=time.tick_now()
    sum:=0
    for ms in 0..<10_000 {
        x:=&sv.slots[1].live
        x^={}
        x.route.active=true
        for _ in 0..<8 {
            if relay_take(sv,&x.up,time.tick_add(start,time.Duration(ms)*time.Millisecond),1024) {sum+=1024}
        }
    }
    testing.expectf(t,sum>9*256<<10 && sum<=10*256<<10+2*RELAY_BURST,"%d bytes in ten seconds",sum)
}
