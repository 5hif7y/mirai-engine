package navigation

import "core:testing"
import "mirai:core"
import volume "mirai:engine/volume"
import "mirai:std/jobs"

// Drive asks on tick 31. A job that finishes between live execution and replay
// must remain in flight, then publish on the same tick on both paths.
@(test)
navigation_replays_worker_launches_publications_and_crossings :: proc(t:^testing.T) {
    f:=new(Nav_Test)
    defer free(f)
    if !nav_test_init(t,f,2) {return}
    defer nav_test_destroy(f)
    f.unasked=true
    f.nav_settings.max_tiles,f.nav_settings.max_links,f.nav_settings.builds=64,16,2
    f.nav_settings.path_iterations=1
    nav_test_box(f,{-4,-0.5,0},{2.5,0.5,3})
    nav_test_box(f,{4,0,0},{2.5,0.5,3})
    nav_test_box(f,{20,-0.5,0},{8,0.5,4})
    nav_test_step(f,3)
    testing.expect(t,f.nav.ready && f.nav.stats.built==0)
    f.tick=31
    builds_want(&f.builds)
    snapshot,stage:=new(Nav_World),new(Nav_World)
    defer free(snapshot)
    defer free(stage)
    if !test_world_init(t,snapshot) {return}
    defer test_world_destroy(snapshot)
    if !test_world_init(t,stage) {return}
    defer test_world_destroy(stage)
    info:=test_world_info(&f.w)
    marks:=make([]core.Copy_Mark,core.copy_marks_count(info),context.temp_allocator)
    trace:=make([]u64,1+len(marks),context.temp_allocator)
    launched,published,moving,crossing:=false,false,false,false
    walker,jumper:=core.NONE,core.NONE
    carved,zone:=false,false
    for tick in u64(31)..<90 {
        if tick==32 {
            jump:=core.create(&f.entities)
            core.add(&f.transforms,jump,core.Transform{{-2,0,0},1,{1,1,1}})
            core.add(&f.links,jump,Nav_Link{enabled=true,end={4,0.5,0},kind=LINK_JUMP,
                     two_way=true,area=AREA_WALKABLE,capacity=1})
        }
        if tick==36 {
            jumper=agents_test_walker(f,{-2.2,0,0})
            walker=bodyless_walker(f,{14,0,0})
            nav_test_settle(f)
            core.edit(&f.agents,jumper).drop=1
            nav_move_to(&f.nav_requests,jumper,{5,0.5,0})
            nav_move_to(&f.nav_requests,walker,{26,0,0})
        }
        if tick==42 {
            gate:=core.create(&f.entities)
            core.add(&f.transforms,gate,core.Transform{{22,0,1},1,{1,1,1}})
            core.add(&f.volumes,gate,volume.box({0.5,2,0.5}))
            core.add(&f.obstacles,gate,Nav_Obstacle{})
            air:=core.create(&f.entities)
            core.add(&f.transforms,air,core.Transform{{4,5,4},1,{1,1,1}})
            core.add(&f.volumes,air,volume.box({3,3,3}))
            core.add(&f.bounds,air,Nav_Bounds{air=true})
        }
        nav_test_settle(f)
        // The hand-stepped fixture writes its storages without generated call wrappers.
        for &revision in f.storage_revisions {revision+=1}
        if !testing.expect(t,core.world_copy_changed(info,snapshot,&f.w,marks)) {return}
        for &revision in f.storage_revisions {revision+=1}
        before:=f.nav.stats.built
        agents_test_step(f)
        nav_test_settle(f)
        expected,_:=core.world_state_hash_trace(&f.w,info,trace)
        live_path,has_path:=core.get(&f.paths,jumper)
        live_route:=agent_route(&f.run,jumper)
        route:Nav_Route
        if live_route!=nil {route=live_route^}
        if tick==31 {launched=builds_busy(&f.builds)}
        if tick==32 {testing.expect(t,builds_busy(&f.builds) && f.nav.stats.built==0)}
        if tick==35 {published=f.nav.stats.built>before}
        carved|=f.nav.stats.carved>0
        for &item in f.builds.replay.published {zone|=item.air && item.status==.Built}
        if p,ok:=core.get(&f.paths,walker);ok {moving|=p.state==.Moving}
        if p,ok:=core.get(&f.paths,jumper);ok {crossing|=p.state==.Crossing}
        for build in f.builds.builds {
            if build.busy {jobs.wait(&f.app.jobs,jobs.OWNER,&build.counter)}
        }
        if ok,_:=core.world_restore(info,&f.w,snapshot,stage,marks);!testing.expect(t,ok) {return}
        f.tick=tick
        agents_test_step(f,replay=true)
        nav_test_settle(f)
        actual,first:=core.world_state_hash_trace(&f.w,info,trace)
        if !testing.expectf(t,expected==actual,"tick %d differs at %s (%x vs %x)",
                            tick,first,expected,actual) {return}
        if has_path {
            path,found:=core.get(&f.paths,jumper)
            replayed:=agent_route(&f.run,jumper)
            testing.expectf(t,found && live_path==path && replayed!=nil && replayed^==route,
                            "tick %d changed the jumping agent",tick)
        }
        if crossing && moving && tick>48 {break}
    }
    testing.expect(t,launched && published)
    testing.expect(t,moving && crossing)
    testing.expect(t,carved && zone)
    testing.expect_value(t,f.problems.count,0)
}
