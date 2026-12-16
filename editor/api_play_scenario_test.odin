package editor

import "core:fmt"
import "core:strings"
import "core:testing"

// A step that answered holds unless its answer says passed false or it is a
// play.step with until that ran out of ticks before they held.
@(test)
a_scenario_step_holds_unless_its_check_fails_or_its_until_runs_out :: proc(t:^testing.T) {
    cases:=[?]struct{params,answer:string,held:bool,says:string}{
        {`{"conditions":[{}]}`,`{"passed":true,"tick":3,"results":[]}`,true,""},
        {`{"conditions":[{}]}`,`{"passed":false,"tick":3,"results":[]}`,false,"did not hold"},
        {`{"for":5}`,`{"ran":5,"met":false}`,true,""},
        {`{"for":5,"until":[{}]}`,`{"ran":5,"met":false}`,false,"until did not hold"},
        {`{"for":5,"until":[{}]}`,`{"ran":2,"met":true}`,true,""},
        {`{"conditions":[{}]}`,`{"passed":false,"failure":"expected == 1, got 2"}`,
         false,"expected == 1, got 2"},
        {`{"for":5,"until":[{}]}`,`{"ran":5,"met":false,"failure":"expected > 7, got 6"}`,
         false,"timed out: expected > 7, got 6"},
        {`{}`,`null`,true,""},
    }
    for c in cases {
        held,why:=scenario_step_held(c.params,c.answer)
        testing.expectf(t,held==c.held && strings.contains(why,c.says),"%s %s: %v %s",c.params,c.answer,held,why)
    }
}

@(test)
scenario_network_maps_peers_and_one_way_latency_to_play_start :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    for c in ([]struct{header,start:string}{
        {`"network":{"clients":1}`,`{"players":1,"online":1,"ping_ms":0}`},
        {`"network":{"clients":3,"dedicated":true,"latency_ms":500}`,
            `{"players":0,"online":3,"ping_ms":1000}`},
        {`"network":{"clients":1,"loss_percent":2.5,"jitter_ms":10}`,
            `{"players":1,"online":1,"ping_ms":0}`},
        {`"start":{"players":2}`,`{"players":2}`},
    }) {
        sc,why:=scenario_parse(fmt.tprintf(`{{%s,"steps":[{{"method":"play.step"}}]}}`,c.header))
        testing.expectf(t,why=="" && string(sc.start)==c.start,"%s: %s %s",c.header,why,sc.start)
    }
    for header in ([]string{
        `{}`,`null`,`[]`,`{"clients":0}`,`{"clients":4}`,`{"clients":-1}`,
        `{"clients":1,"dedicated":"yes"}`,`{"clients":1,"latency_ms":-1}`,
        `{"clients":1,"latency_ms":501}`,`{"clients":1,"ping_ms":10}`,
        `{"clients":1,"loss_percent":-1}`,`{"clients":1,"loss_percent":100.1}`,
        `{"clients":1,"jitter_ms":-1}`,`{"clients":1,"jitter_ms":10001}`,
        `{"clients":1},"start":{}`,
    }) {
        _,why:=scenario_parse(fmt.tprintf(`{{"network":%s,"steps":[{{"method":"play.step"}}]}}`,header))
        testing.expect(t,why!="",header)
    }
}
