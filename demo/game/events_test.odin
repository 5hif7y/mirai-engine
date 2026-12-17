package game

import "core:testing"
import "mirai:core"
import "mirai:engine/scene"
import "mirai:std/base"
import anim "plugins:animation/runtime"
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

@(test)
showcase_sign_controls_its_lift_and_counts_only_its_arrivals :: proc(t:^testing.T) {
    entities:core.Entities;core.entities_init(&entities);defer core.entities_destroy(&entities)
    shown:core.Table(Showcase);defer core.table_destroy(&shown)
    sign,lift,other:=core.create(&entities),core.create(&entities),core.create(&entities)
    core.add(&shown,sign,{lift=lift})
    core.table_settle(&shown,&entities)
    playback:anim.Playback
    requests:anim.Animation_Requests
    markers:anim.Animation_Events
    signals:scene.Signal_Events
    defer {
        delete(playback.states);delete(playback.rows);delete(requests.timeline.items)
        delete(markers.items);delete(signals.items)
    }
    resize(&playback.rows,core.entity_index(lift)+1)
    playback.rows[core.entity_index(lift)]=1
    append(&playback.states,anim.Playing{entity=lift,playing=true,time=3,duration=6})
    for e in ([2]core.Entity{other,lift}) {
        append(&markers.items,anim.Animation_Event{entity=e,kind=.Marker,name=base.name_hash("top")})
    }
    append(&signals.items,scene.Signal{target=other,action=.Toggle},
           scene.Signal{target=sign,action=.Toggle,component=scene.SIGNAL_MOVER})
    append(&signals.items,scene.Signal{target=sign,action=.Toggle})
    for command,i in ([2]anim.Timeline_Command{.Pause,.Resume}) {
        game_showcase(&shown,core.ref(&playback),&requests,core.ref(&markers),core.ref(&signals))
        display,_:=core.get(&shown,sign)
        testing.expect_value(t,display.trips,i32(1))
        testing.expect_value(t,display.charge,f32(1))
        testing.expect_value(t,display.running,i==0)
        if testing.expect_value(t,len(requests.timeline.items),1) {
            testing.expect_value(t,requests.timeline.items[0].entity,lift)
            testing.expect_value(t,requests.timeline.items[0].command,command)
        }
        playback.states[0].playing=false
        clear(&markers.items);clear(&requests.timeline.items)
    }
    append(&signals.items,scene.Signal{target=sign,action=.Toggle})
    game_showcase(&shown,core.ref(&playback),&requests,core.ref(&markers),core.ref(&signals))
    testing.expect_value(t,len(requests.timeline.items),0)
}
