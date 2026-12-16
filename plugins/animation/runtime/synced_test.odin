package anim

import "core:testing"
import "mirai:core"
import "mirai:host"
import "mirai:std/base"

@(test)
synced_rigs_follow_the_master_clock_and_stop_only_the_old_occurrence :: proc(t:^testing.T) {
    f:=new(Played_Fixture)
    defer free(f)
    defer played_fixture_free(f)
    if !played_fixture(t,f,"synced") {return}
    slave:=core.create(&f.entities)
    core.add(&f.transforms,slave,core.TRANSFORM_IDENTITY)
    core.add(&f.meshes,slave,{mesh=f.mesh})
    core.add(&f.animations,slave,core.at(&f.animations,0))
    core.add(&f.synced,slave,Synced_Rig{master=f.rig,enabled=true})
    test_world_settle(&f.w)
    for c in ([]struct {enabled,replace:bool}{{true,false},{true,true},{false,false}}) {
        core.edit(&f.synced,slave).enabled=true
        master:=play(&f.requests,f.rig,"Climb")
        played_tick(&f.w,&f.app)
        old,active:=action_serial(core.ref(&f.actions),slave,"Climb")
        if !testing.expect(t,active && old!=master) {return}
        elapsed,_,_:=action_playing(core.ref(&f.actions),slave,"Climb")
        testing.expect(t,abs(elapsed-f.time.dt)<1e-5)
        core.edit(&f.synced,slave).enabled=c.enabled
        stop(&f.requests,f.rig,serial=master)
        want:=u64(0) if c.enabled else old
        if c.replace {want=play(&f.requests,slave,"Climb")}
        played_tick(&f.w,&f.app)
        current,playing:=action_serial(core.ref(&f.actions),slave,"Climb")
        testing.expect(t,playing==(want!=0) && current==want)
        if playing {stop(&f.requests,slave,serial=current);played_tick(&f.w,&f.app)}
    }
}

@(test)
synced_rigs_switch_restart_and_seek_in_the_tick_of_the_master :: proc(t:^testing.T) {
    f:=new(Played_Fixture)
    defer free(f)
    defer played_fixture_free(f)
    if !played_fixture(t,f,"synced-switch",second_action=true) {return}
    follower:=core.create(&f.entities)
    core.add(&f.transforms,follower,core.TRANSFORM_IDENTITY)
    core.add(&f.meshes,follower,{mesh=f.mesh})
    core.add(&f.animations,follower,core.at(&f.animations,0))
    core.add(&f.synced,follower,{master=f.rig,enabled=true})
    test_world_settle(&f.w)
    prior:u64
    for c in ([]struct{name:string,at:f32}{
        {"Climb",-1},{"Reach",-1},{"Reach",.32},{"Reach",.1},{"Reach",-1},
    }) {
        if c.at<0 {play(&f.requests,f.rig,c.name)}
        else {play_at(&f.requests,f.rig,c.name,c.at,seek=true)}
        played_tick(&f.w,&f.app)
        runtime:=core.ref(&f.actions)
        master,_,active:=action_playing(runtime,f.rig,c.name)
        slave,_,following:=action_playing(runtime,follower,c.name)
        serial,ok:=action_serial(runtime,follower,c.name)
        testing.expectf(t,active && following && abs(master-slave)<1e-5,
            "%v: master %v, follower %v",c,master,slave)
        testing.expectf(t,ok && (serial!=prior)==(c.at<0),
            "%v: previous serial %v, follower %v",c,prior,serial)
        prior=serial
    }
}

@(test)
synced_rigs_skip_unsupported_actions_and_respect_master_pace :: proc(t:^testing.T) {
    f:=new(Played_Fixture)
    defer free(f)
    defer played_fixture_free(f)
    if !played_fixture(t,f,"synced-pace") {return}
    // Give the slave a .character that lacks Climb so unsupported master actions are skipped.
    slave_char:=base.Asset_Id{3,5}
    other:=ACTION_DEFINITION_DEFAULT
    base.text_set(other.name[:],"Other")
    base.text_set(other.clip[:],"walk")
    other.fade_in,other.fade_out=0,0
    set:=character_set_make(f.walk)
    set.actions.actions={other}
    if !test_character_save(t,f.app.assets.registry.root,"follower",&f.app.assets.types,slave_char,set) ||
        !testing.expect(t,host.assets_scan(f.app.assets)) {return}
    unsupported:=core.create(&f.entities)
    core.add(&f.transforms,unsupported,core.TRANSFORM_IDENTITY)
    core.add(&f.meshes,unsupported,{mesh=f.mesh})
    unsupported_anim:=core.at(&f.animations,0)
    unsupported_anim.asset=slave_char
    core.add(&f.animations,unsupported,unsupported_anim)
    core.add(&f.synced,unsupported,Synced_Rig{master=f.rig,enabled=true})

    // Second follower shares Climb and must match the master's Own_Pace and playing state.
    paced:=core.create(&f.entities)
    core.add(&f.transforms,paced,core.TRANSFORM_IDENTITY)
    core.add(&f.meshes,paced,{mesh=f.mesh})
    core.add(&f.animations,paced,core.at(&f.animations,0))
    core.add(&f.synced,paced,Synced_Rig{master=f.rig,enabled=true})
    core.add(&f.paces,f.rig,core.Own_Pace{rate=0.5})
    test_world_settle(&f.w)

    play(&f.requests,f.rig,"Climb")
    played_tick(&f.w,&f.app)
    played_tick(&f.w,&f.app)
    problems:=core.by_world_get(&f.shared.problems,f.id)
    for &entry in problems.entries[:problems.count] {
        testing.expectf(t,base.text_get(entry.code[:])!="animation.action_missing","unexpected problem: %s",base.text_get(entry.text[:]))
    }
    master_elapsed,_,master_playing:=action_playing(core.ref(&f.actions),f.rig,"Climb")
    paced_elapsed,_,paced_playing:=action_playing(core.ref(&f.actions),paced,"Climb")
    testing.expect(t,master_playing && paced_playing)
    testing.expectf(t,abs(master_elapsed-paced_elapsed)<1e-5,"master=%v paced=%v",master_elapsed,paced_elapsed)

    for command in ([4]Timeline_Command{.Pause,.Resume,.Pause,.Play}) {
        animation_command(&f.requests,f.rig,command)
        for tick in 1..=2 {
            played_tick(&f.w,&f.app)
            now,_,active:=action_playing(core.ref(&f.actions),f.rig,"Climb")
            followed,_,following:=action_playing(core.ref(&f.actions),paced,"Climb")
            if command!=.Pause {master_elapsed+=.5*f.time.dt}
            testing.expectf(t,active && following && abs(now-master_elapsed)<1e-5 &&
                abs(followed-now)<1e-5,"%v tick %d: master=%v paced=%v",command,tick,now,followed)
        }
    }
}

@(test)
synced_rigs_keep_world_seconds_when_either_pace_changes :: proc(t:^testing.T) {
    f:=new(Played_Fixture)
    defer free(f)
    defer played_fixture_free(f)
    if !played_fixture(t,f,"synced-world",.World) {return}
    follower:=core.create(&f.entities)
    core.add(&f.transforms,follower,core.TRANSFORM_IDENTITY)
    core.add(&f.meshes,follower,{mesh=f.mesh})
    core.add(&f.animations,follower,core.at(&f.animations,0))
    core.add(&f.synced,follower,{master=f.rig,enabled=true})
    core.add(&f.paces,f.rig,{rate=.6})
    core.add(&f.paces,follower,{rate=1})
    test_world_settle(&f.w)
    play(&f.requests,f.rig,"Climb")
    played_tick(&f.w,&f.app)
    want:=f.time.dt
    for c in ([]struct{master,slave:f32,command:Timeline_Command}{
        {.6,1,.Resume},{1.5,.5,.Resume},{1,2,.Pause},{.25,2,.Resume},
    }) {
        core.edit(&f.paces,f.rig).rate=c.master
        core.edit(&f.paces,follower).rate=c.slave
        animation_command(&f.requests,f.rig,c.command)
        played_tick(&f.w,&f.app)
        if c.command!=.Pause {want+=f.time.dt}
        for e in ([2]core.Entity{f.rig,follower}) {
            now,_,active:=action_playing(core.ref(&f.actions),e,"Climb")
            testing.expectf(t,active && abs(now-want)<1e-5,
                "pace %v, rig %v at %v, expected %v",c,e,now,want)
        }
    }
}

@(test)
synced_rig_holds_an_initially_paused_master_until_resume :: proc(t:^testing.T) {
    f:=new(Played_Fixture)
    defer free(f)
    defer played_fixture_free(f)
    if !played_fixture(t,f,"synced-still") {return}
    follower:=core.create(&f.entities)
    core.add(&f.transforms,follower,core.TRANSFORM_IDENTITY)
    core.add(&f.meshes,follower,{mesh=f.mesh})
    core.add(&f.animations,follower,core.at(&f.animations,0))
    core.add(&f.synced,follower,{master=f.rig,enabled=true})
    core.edit(&f.animations,f.rig).playing=false
    test_world_settle(&f.w)
    play(&f.requests,f.rig,"Climb")
    played_tick(&f.w,&f.app)
    for tick in 0..<3 {
        resume:=tick==2
        if resume {animation_command(&f.requests,f.rig,.Resume)}
        if tick!=0 {played_tick(&f.w,&f.app)}
        for e in ([2]core.Entity{f.rig,follower}) {
            now,_,active:=action_playing(core.ref(&f.actions),e,"Climb")
            want:=f.time.dt if resume else 0
            testing.expectf(t,active && abs(now-want)<1e-5,"rig %v: %v, want %v",e,now,want)
        }
    }
}

// A chain of followers is driven from its first master down within one tick, whatever the
// order of their rows: the weapon that follows the arms that follow the body plays, seeks
// and stops with the body, not a tick per link later. Rigs that follow each other in a
// circle have no first one: they share a depth and each tick still drives them once.
@(test)
chained_synced_rigs_follow_the_first_master_in_its_tick_in_any_row_order :: proc(t:^testing.T) {
    for order,at in ([][3]int{{0,1,2},{2,1,0},{1,2,0},{2,0,1}}) {
        f:=new(Played_Fixture)
        defer free(f)
        defer played_fixture_free(f)
        names:=[4]string{"synced-chain-0","synced-chain-1","synced-chain-2","synced-chain-3"}
        if !played_fixture(t,f,names[at]) {return}
        // chain[i] follows chain[i-1], the first of them the rig of the fixture.
        chain:[3]core.Entity
        for &e in chain {
            e=core.create(&f.entities)
            core.add(&f.transforms,e,core.TRANSFORM_IDENTITY)
            core.add(&f.meshes,e,{mesh=f.mesh})
            core.add(&f.animations,e,core.at(&f.animations,0))
        }
        for link in order {
            core.add(&f.synced,chain[link],Synced_Rig{master=chain[link-1] if link>0 else f.rig,enabled=true})
        }
        test_world_settle(&f.w)
        for link,row in order {
            testing.expect_value(t,core.entity_at(&f.synced,row),chain[link])
            testing.expect_value(t,synced_depth(core.read(&f.synced),row),link)
        }
        master:=play(&f.requests,f.rig,"Climb")
        for tick in 1..=3 {
            // The last tick seeks the master: every link lands where it does.
            if tick==3 {play_at(&f.requests,f.rig,"Climb",.32,seek=true)}
            played_tick(&f.w,&f.app)
            want,_,active:=action_playing(core.ref(&f.actions),f.rig,"Climb")
            testing.expect(t,active && (tick!=1 || abs(want-f.time.dt)<1e-5))
            for e,link in chain {
                now,_,following:=action_playing(core.ref(&f.actions),e,"Climb")
                testing.expectf(t,following && abs(now-want)<1e-5,
                    "rows %v, tick %d: link %d at %v, master at %v",order,tick,link,now,want)
            }
        }
        if current,ok:=action_serial(core.ref(&f.actions),f.rig,"Climb");ok {master=current}
        stop(&f.requests,f.rig,serial=master)
        played_tick(&f.w,&f.app)
        for e,link in chain {
            _,following:=action_serial(core.ref(&f.actions),e,"Climb")
            testing.expectf(t,!following,"rows %v: link %d plays on after the master stopped",order,link)
        }
        // The first link now follows the last: a circle, behind which nothing waits forever.
        core.edit(&f.synced,chain[0]).master=chain[2]
        for row in 0..<3 {testing.expect_value(t,synced_depth(core.read(&f.synced),row),2)}
        play(&f.requests,chain[2],"Climb")
        for _ in 0..<3 {played_tick(&f.w,&f.app)}
    }
}
