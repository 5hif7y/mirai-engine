package game

import "core:testing"
import "mirai:core"
import abilities "plugins:abilities/runtime"
import loco "plugins:locomotion/runtime"
import multiplayer "plugins:multiplayer/runtime"
import portals "plugins:portals/runtime"
import terrain "plugins:terrain/runtime"

@(test)
single_channel_items_borrow_only_the_unread_events :: proc(t:^testing.T) {
    check :: proc(t:^testing.T,$S:typeid) {
        source:S
        defer delete(source.items)
        seen:u64
        for n in ([?]int{0,2,0,1}) {
            start:=len(source.items)
            for _ in 0..<n {core.events_push(&source.queue,{})}
            view:=source
            core.events_read(&view.queue,&seen)
            reader:=core.ref(&view)
            testing.expect_value(t,len(reader.items),n)
            if n>0 {testing.expect(t,raw_data(reader.items)==&source.items[start])}
            testing.expect_value(t,len(source.items),start+n)
            core.events_age(&source.queue)
        }
    }
    check(t,Grill_Passes)
    check(t,portals.Portal_Crossings)
    check(t,abilities.Ability_Events)
    check(t,loco.Locomotion_Events)
    check(t,multiplayer.Net_Connections)
    check(t,terrain.Terrain_Digs)
    check(t,terrain.Terrain_Replay_Events)
    check(t,core.Births)
}
