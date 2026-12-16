package hub

import "core:strings"
import "core:sync"
import "core:testing"
import "mirai:kai"
import "mirai:kai/remote"

@(test)
relay_enforces_the_org_cap_in_both_directions :: proc(t:^testing.T) {
    for enabled in ([2]bool{false,true}) {
        x:=new(Live_Org)
        defer free(x)
        ok:=live_org(t,x,enabled?"relay-cap":"relay-default",enabled,3)
        defer live_org_close(x)
        if !ok {return}
        org:=x.org
        host,guest:=&x.ana.l,&x.cai.l
        hh,gh:=[32]u8{0=1},[32]u8{0=2}
        for l in ([]^remote.Session{host,guest}) {
            if !testing.expect_value(t,remote.watch(l,org),kai.Error.None) {return}
        }
        testing.expect_value(t,remote.live_open(host,org,x.repo,{0=1},hh,nil),kai.Error.None)
        _,join:=remote.live_join(guest,org,x.repo,x.ana.identity.key,gh,nil)
        if !testing.expect_value(t,join,kai.Error.None) {return}
        lu:remote.Live_Udp
        defer remote.live_relay_close(&lu,guest)
        send :: proc(l:^remote.Session,org:kai.Org_Id,to:[32]u8,data:[]u8) -> i64 {
            id,dh:=org,to
            if !kai.conn_send(l.c,.Session_Data,{0,0,0,0},id[:],dh[:],data) {return -1}
            info,e:=remote.org_plan_get(l,org)
            return e==.None?i64(info.relay_bytes):-1
        }
        testing.expect_value(t,remote.live_relay_open(&lu,guest,org),kai.Error.Unauthorized)
        testing.expect(t,strings.contains(guest.why,enabled?"Kai Pro":"disabled"))
        testing.expect_value(t,send(guest,org,hh,{1}),0)
        testing.expect_value(t,remote.org_plan_set(host,org,.Pro,x.sv.operator),kai.Error.None)
        if !enabled {
            testing.expect_value(t,remote.live_relay_open(&lu,guest,org),kai.Error.Unauthorized)
            testing.expect_value(t,send(guest,org,hh,{1}),0)
            continue
        }
        if !testing.expect_value(t,remote.live_relay_open(&lu,guest,org),kai.Error.None) {return}
        testing.expect_value(t,send(guest,org,hh,{1}),1)
        testing.expect_value(t,send(host,org,gh,{2,3}),3)
        testing.expect_value(t,send(guest,org,hh,{4}),3)
        remote.live_relay_close(&lu,guest)
        testing.expect_value(t,remote.live_relay_open(&lu,guest,org),kai.Error.No_Space)
        testing.expect_value(t,guest.refusal,kai.Refusal.Quota)
        {
            sync.mutex_guard(&x.sv.lock)
            for &slot in x.sv.slots {testing.expect(t,!slot.live.route.active)}
            x.sv.orgs[org].relay_start-=30*86400
        }
        testing.expect_value(t,remote.live_relay_open(&lu,guest,org),kai.Error.None)
        testing.expect_value(t,send(host,org,gh,{1}),1)
        testing.expect_value(t,remote.org_plan_set(host,org,.Free,x.sv.operator),kai.Error.None)
        testing.expect_value(t,send(host,org,gh,{1}),1)
    }
}
