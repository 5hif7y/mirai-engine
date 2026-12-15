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
        stop(&f.requests,f.rig,serial=master)
        played_tick(&f.w,&f.app)
        old,active:=action_serial(core.ref(&f.actions),slave,"Climb")
        if !testing.expect(t,active && old!=master) {return}
        elapsed,_,_:=action_playing(core.ref(&f.actions),slave,"Climb")
        testing.expect(t,abs(elapsed-2*f.time.dt)<1e-5)
        core.edit(&f.synced,slave).enabled=c.enabled
        want:=u64(0) if c.enabled else old
        if c.replace {want=play(&f.requests,slave,"Climb")}
        played_tick(&f.w,&f.app)
        current,playing:=action_serial(core.ref(&f.actions),slave,"Climb")
        testing.expect(t,playing==(want!=0) && current==want)
        if playing {stop(&f.requests,slave,serial=current);played_tick(&f.w,&f.app)}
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
    for resume in ([2]bool{false,true}) {
        if resume {animation_command(&f.requests,f.rig,.Resume)}
        played_tick(&f.w,&f.app)
        for e in ([2]core.Entity{f.rig,follower}) {
            now,_,active:=action_playing(core.ref(&f.actions),e,"Climb")
            want:=f.time.dt if resume else 0
            testing.expectf(t,active && abs(now-want)<1e-5,"rig %v: %v, want %v",e,now,want)
        }
    }
}
