package physics

import "core:testing"
import "mirai:core"

@(test)
requests_reach_new_bodies_on_their_first_step :: proc(t:^testing.T) {
    Case :: struct {floors:int,later,missing:bool}
    for c in ([?]Case{
        {0,false,false},
        {BODIES_PER_TICK,false,false},
        {2*BODIES_PER_TICK,true,false},
        {BODIES_PER_TICK,false,true},
    }) {
        f:=new(Physics_Test)
        defer free(f)
        if !physics_test_init(t,f) {return}
        defer physics_test_destroy(f)
        f.settings.shapes=2*BODIES_PER_TICK+8
        for i in 0..<c.floors {physics_test_box(f,{f32(i)*3,-5,0},{1,0.1,1})}
        if c.later {physics_test_step(f)}
        e:core.Entity
        if c.missing {
            e=core.create(&f.entities)
            core.add(&f.transforms,e,core.Transform{rotation=1,scale={1,1,1}})
        } else {
            e=physics_test_box(f,{},{0.5,0.5,0.5},RIGID_BODY_KINEMATIC)
        }
        move_kinematic(&f.requests,e,{0.25,0,0})
        physics_test_step(f)
        testing.expect_value(t,len(f.requests.queue.items),0)
        if c.missing {
            testing.expect_value(t,f.problems.count,1)
            testing.expect(t,core.problem_find(&f.problems,e,"physics.request_body")!=nil)
        } else {
            testing.expect_value(t,f.problems.count,0)
            testing.expectf(t,abs(physics_test_pose(f,e).position.x-0.25)<1e-5,
                "new kinematic body missed its first move in %v",c)
            if c.floors>0 {
                testing.expect_value(t,int(f.state.stats.shapes_created),c.floors)
                testing.expect(t,f.state.pending_links)
                physics_test_step(f)
                testing.expect(t,!f.state.pending_links)
                testing.expect_value(t,int(f.state.stats.shapes_created),c.floors+1)
            }
        }
    }
}

// A section that brings more colliders than a tick makes, and takes them away
// in one settle: they come over the next ticks, what does not move first,
// and leave over ticks too. The static ones are shapes of the static body of
// the world, not bodies.
@(test)
bodies_come_and_go_a_part_of_each_tick :: proc(t:^testing.T) {
    f:=new(Physics_Test)
    defer free(f)
    if !physics_test_init(t,f) {return}
    defer physics_test_destroy(f)
    COUNT :: BODIES_PER_TICK*2+10
    f.settings.bodies,f.settings.shapes=COUNT+8,COUNT+8
    floors:[COUNT]core.Entity
    for &e,i in floors {e=physics_test_box(f,{f32(i)*3,0,0},{1,0.1,1})}
    box:=physics_test_box(f,{0,1,0},{0.5,0.5,0.5},RIGID_BODY_DYNAMIC)
    made :: proc(f:^Physics_Test,entities:[]core.Entity) -> (count:int) {
        for e in entities {
            if l:=link_find(&f.state,e);l!=nil && l.kind!=.None {count+=1}
        }
        return
    }
    physics_test_step(f)
    testing.expect_value(t,made(f,floors[:]),BODIES_PER_TICK)
    testing.expect_value(t,made(f,{box}),0)
    physics_test_step(f)
    testing.expect_value(t,made(f,floors[:]),BODIES_PER_TICK*2)
    physics_test_step(f)
    testing.expect_value(t,made(f,floors[:]),COUNT)
    testing.expect_value(t,made(f,{box}),1)
    testing.expect_value(t,int(f.state.stats.bodies_created),1)

    for e in floors {core.disable(&f.colliders,e)}
    // Removals take two whole batches before the new body has a slot.
    platform:=physics_test_box(f,{0,5,0},{1,0.1,1},RIGID_BODY_KINEMATIC)
    move_kinematic(&f.requests,platform,{0,5.25,0})
    physics_test_step(f)
    testing.expect_value(t,made(f,floors[:]),COUNT-BODIES_PER_TICK)
    testing.expect_value(t,len(f.requests.queue.items),1)
    physics_test_step(f)
    physics_test_step(f)
    testing.expect_value(t,len(f.requests.queue.items),0)
    testing.expect_value(t,f.problems.count,0)
    testing.expect(t,abs(physics_test_pose(f,platform).position.y-5.25)<1e-5)
    testing.expect_value(t,made(f,floors[:]),0)
    testing.expect_value(t,made(f,{box}),1)
}
