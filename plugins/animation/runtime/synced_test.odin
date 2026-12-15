package anim

import "core:testing"
import "mirai:core"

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
