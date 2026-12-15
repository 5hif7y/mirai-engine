package physics

import "core:mem"
import "core:testing"
import "mirai:core"
import input "mirai:engine/input"
import scene "mirai:engine/scene"

@(private)
@(test_world)
Interaction_World :: struct {
    using world:Test_World,
    using physics:Test_Physics,
    queries:core.World_Queries,
    targets:core.Table(scene.Interactable),
    actors:core.Table(scene.Interactor),
    states:core.Table(scene.Interaction_State),
    interactions:scene.Interaction_Events,
    seats:core.Table(input.Seat),
    seat_state:input.Seats,
    runtime:input.Seat_States,
}

@(test)
aim_focuses_the_panel_on_a_compound_body_at_its_surface :: proc(t:^testing.T) {
    Case :: struct {
        name:string,
        x:f32, // panel center, half width 1 m
        reach,angle:f32,
        collider,wall,focused:bool,
    }
    for c in ([]Case{
        {"edge at reach",0.95,1.75,1,true,false,true},
        {"beyond reach",0.95,1.74,1,true,false,false},
        {"outside edge and cone",1.05,2.5,1,true,false,false},
        {"sibling wall before edge",0.95,2,1,true,true,false},
        {"sibling wall before point",0,2.5,1,true,true,false},
        {"grazing cone sees own shape",1.05,2.5,30,true,false,true},
        {"point in cone",0.1,2.5,5,false,false,true},
        {"point outside cone",0.1,2.5,1,false,false,false},
    }) {
        w:=new(Interaction_World)
        defer free(w)
        if !test_world_init(t,w) {return}
        defer test_world_destroy(w)
        h:=new(Test_Physics_Host)
        defer free(h)
        defer test_host_destroy(h)
        w.settings={bodies=8,shapes=8,contacts=16}
        actor:=core.create(&w.entities)
        seat:=core.create(&w.entities)
        core.add(&w.actors,actor,scene.INTERACTOR_DEFAULT)
        core.add(&w.worlds,actor,core.World_Transform{transform={rotation=1,scale=1}})
        core.add(&w.seats,seat,input.Seat{body=actor})
        input.seat_runtime_edit(&w.runtime,seat).view={kind=.Apart,eye={0,0,1}}
        ship:=core.create(&w.entities)
        core.add(&w.transforms,ship,core.Transform{rotation=1,scale=1})
        core.add(&w.rigids,ship,RIGID_BODY_KINEMATIC)
        panel:=core.create(&w.entities)
        core.add(&w.parents,panel,core.Parent{entity=ship})
        pose:=core.Transform{{c.x,0,-2},1,1}
        core.add(&w.transforms,panel,pose)
        core.add(&w.worlds,panel,core.World_Transform{transform=core.to_math(pose)})
        item:=scene.INTERACTABLE_DEFAULT
        item.mode,item.reach,item.look_angle=.Look,c.reach,c.angle
        core.add(&w.targets,panel,item)
        if c.collider {
            face:=core.create(&w.entities)
            core.add(&w.parents,face,core.Parent{entity=panel})
            core.add(&w.transforms,face,core.Transform{rotation=1,scale=1})
            core.add(&w.colliders,face,collider_box({1,1,0.25}))
        }
        if c.wall {
            wall:=core.create(&w.entities)
            core.add(&w.parents,wall,core.Parent{entity=ship})
            core.add(&w.transforms,wall,core.Transform{{0,0,-1},1,1})
            core.add(&w.colliders,wall,collider_box({1,1,0.1}))
        }
        test_world_settle(w)
        input.input_seat_index(core.ref(&w.entities),core.read(&w.seats),&w.seat_state,nil)
        physics_prepare(&w.state,core.ref(&w.settings),&w.queries,&h.app.jobs,&h.problems)
        test_step(&w.physics,h,0)
        test_world_settle(w)
        test_world_info(w).world_query_open=world_query_open
        view:=scene.Interaction_View{
            aims={core.ref(&w.seat_state),core.ref(&w.runtime),core.read(&w.worlds),nil},
            parents=core.read(&w.parents),world=core.world_read(test_world_ref(w)),
            queries=core.ref(&w.queries),
        }
        tracker:mem.Tracking_Allocator
        mem.tracking_allocator_init(&tracker,context.allocator)
        defer mem.tracking_allocator_destroy(&tracker)
        for tick in u64(1)..=2 {
            context.allocator=tick==2?mem.tracking_allocator(&tracker):context.allocator
            scene.interaction_step(core.read(&w.targets),core.read(&w.actors),&w.states,
                &w.interactions,view,{tick=tick,playing=true},&h.problems)
            core.table_settle(&w.states,&w.entities)
        }
        state,_:=core.get(&w.states,actor)
        testing.expectf(t,state.target==(c.focused?panel:core.NONE),"%s: %v",c.name,state.target)
        testing.expect_value(t,tracker.total_allocation_count,i64(0))
        testing.expect_value(t,h.problems.count,0)
    }
}
