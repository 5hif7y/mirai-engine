package physics

import "core:fmt"
import "core:math/linalg"
import "core:testing"
import "core:strings"
import "mirai:host"
import "mirai:asset"
import "mirai:core"
import scene "mirai:engine/scene"
import sim "plugins:physics/runtime/sim"
import "mirai:std/base"
import mm "mirai:std/math"

@(test)
reloading_a_scene_recreates_body_velocity_and_automatic_joint_frames :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"physics-reload")
    if folder=="" {return}
    file:=fmt.tprintf("%s/physics.scene",folder)
    types:asset.Types;asset.types_init(&types);defer asset.types_destroy(&types)
    authored:asset.Scene
    testing.expect_value(t,asset.scene_init(&authored,&types,{12,45}),asset.Error.None)
    defer asset.scene_destroy(&authored)
    _,added:=asset.scene_entity_add(&authored,1,0,"Driven body")
    testing.expect_value(t,added,asset.Error.None)
    pose:=core.Transform{{1,2,0},1,{1,1,1}}
    rigid:=RIGID_BODY_DYNAMIC;rigid.mass=1
    collider:=collider_box({.2,.2,.2})
    // Its joint to the world drives it there: frame b, where the body starts, ends at -(.5,.2,0) in the frame of the body.
    joint:=joint_fixed(core.NONE);joint_drive_pose(&joint,{-.5,-.2,0},1,4,1,500,500)
    testing.expect_value(t,asset.scene_set(&authored,1,"Transform",&pose),asset.Error.None)
    testing.expect_value(t,asset.scene_set(&authored,1,"Rigid_Body",&rigid),asset.Error.None)
    testing.expect_value(t,asset.scene_set(&authored,1,"Collider",&collider),asset.Error.None)
    testing.expect_value(t,asset.scene_set(&authored,1,"Joint",&joint),asset.Error.None)
    testing.expect_value(t,asset.scene_save(&authored,file),asset.Error.None)
    source:asset.Asset
    if !testing.expect_value(t,asset.asset_load(&source,file),asset.Error.None) {return}
    defer asset.asset_close(&source)
    f:=new(Physics_Test);defer free(f);if !physics_test_init(t,f) {return}
    defer physics_test_destroy(f)
    w:=test_world_ref(&f.w)
    previous:core.Entity
    previous_body:sim.Body_Handle
    for _ in 0..<3 {
        // The rows of the scene go and the state of physics stays: it follows them.
        core.entities_clear(&f.entities)
        core.table_clear(&f.transforms);core.table_clear(&f.names);core.table_clear(&f.rigids);core.table_clear(&f.colliders)
        core.table_clear(&f.joints);core.table_clear(&f.joint_states);core.table_clear(&f.bodies);core.table_clear(&f.parents)
        _,error:=scene.instantiate(w,&source,&types)
        core.world_settle(w)
        if !testing.expect_value(t,error,scene.Error.None) {return}
        e:=core.entity_at(&f.rigids,0)
        testing.expect(t,e!=previous && !core.alive(&f.entities,previous))
        testing.expect_value(t,physics_test_pose(f,e),pose)
        physics_test_step(f)
        body:=body_of(core.ref(&f.state),e)
        testing.expect(t,body!=previous_body && !sim.body_valid(&f.state.world,previous_body))
        testing.expect(t,linalg.length(physics_test_pose(f,e).position-pose.position)<.05)
        for _ in 0..<180 {physics_test_step(f)}
        testing.expect(t,linalg.length(physics_test_pose(f,e).position-(pose.position+[3]f32{.5,.2,0}))<.01)
        set_velocity(&f.requests,e,{10,0,0},{0,2,0})
        physics_test_step(f)
        apply_impulse(&f.requests,e,{100,0,0})
        previous,previous_body=e,body
    }
}

@(test)
scaled_chain_links_keep_their_adjacent_edge_anchors_together_after_launch :: proc(t:^testing.T) {
    f:=new(Physics_Test);defer free(f);if !physics_test_init(t,f) {return}
    defer physics_test_destroy(f)
    f.gravity={0,-9.81,0}
    links,joints:[7]core.Entity
    rigid:=RIGID_BODY_DYNAMIC;rigid.mass=2;rigid.bullet=true
    for &link,index in links {
        link=core.create(&f.entities)
        core.add(&f.transforms,link,core.Transform{{f32(index)*.42-1.26,3,0},1,{.4,.4,.4}})
        core.add(&f.colliders,link,collider_box({.5,.5,.5}));core.add(&f.rigids,link,rigid)
        joints[index]=physics_test_joint(f,link,{-.525,0,0},joint_spherical(links[index-1] if index>0 else core.NONE))
    }
    worst_anchor,worst_center:f32
    for tick in 0..<480 {
        if tick==240 {apply_impulse(&f.requests,links[len(links)-1],{0,10,15})}
        physics_test_step(f)
        if tick<60 {continue}
        for index in 1..<len(links) {
            a,b:=physics_test_pose(f,links[index-1]),physics_test_pose(f,links[index])
            state,_:=core.get(&f.joint_states,joints[index])
            testing.expect_value(t,state.error,Joint_Error.None)
            target:=a.position+mm.quat_rotate(a.rotation,state.b_anchor)
            own:=b.position+mm.quat_rotate(b.rotation,mm.Vec3{-.525,0,0}*b.scale)
            worst_anchor=max(worst_anchor,linalg.length(own-target))
            worst_center=max(worst_center,linalg.length(a.position-b.position))
        }
    }
    testing.expectf(t,worst_anchor<.015,"anchor separation %v",worst_anchor)
    testing.expectf(t,worst_center<.45,"center separation %v",worst_center)
}

@(test)
spawn_requests_wait_for_the_prefab_and_replay_on_the_first_body_step :: proc(t:^testing.T) {
    Case :: enum {Warm,Cold,Cancelled,Missing_Body,Kinematic,Warm_Batch,Cold_Batch}
    BOX :: base.Asset_Id{0x4b,1}
    for outcome in Case {
        folder:=base.test_folder(t,fmt.tprintf("physics-prefab-%v",outcome))
        if folder=="" {return}
        types:asset.Types
        asset.types_init(&types)
        defer asset.types_destroy(&types)
        doc:asset.Scene
        asset.scene_init(&doc,&types,BOX)
        defer asset.scene_destroy(&doc)
        doc.doc.kind=asset.KIND_PREFAB
        asset.scene_entity_add(&doc,1,0,"Box")
        if outcome!=.Missing_Body {
            rigid:=RIGID_BODY_DYNAMIC
            rigid.mass=2
            if outcome==.Kinematic {rigid=RIGID_BODY_KINEMATIC}
            collider:=collider_box({0.5,0.5,0.5})
            asset.scene_set(&doc,1,"Rigid_Body",&rigid)
            asset.scene_set(&doc,1,"Collider",&collider)
        }
        file:=fmt.tprintf("%s/Box.prefab",folder)
        if !testing.expect_value(t,asset.scene_save(&doc,file),asset.Error.None) {return}
        assets:host.Assets
        if !testing.expect(t,host.assets_init(&assets,{root=folder,capacity=16})) {return}
        defer host.assets_destroy(&assets)
        testing.expect(t,host.assets_scan(&assets))
        f:=new(Physics_Test)
        defer free(f)
        if !physics_test_init(t,f) {return}
        defer physics_test_destroy(f)
        w:=test_world_ref(&f.w)
        f.app.info,f.app.assets,f.app.allocator=w.info,&assets,context.allocator
        defer host.app_assets_releases_stop(&f.app)
        warms:scene.Prefab_Warms
        defer scene.prefab_warms_free(&warms)
        spawner:=scene.Spawner{core.commands_of(w),&assets,nil}
        warm:=outcome==.Warm || outcome==.Warm_Batch
        batch:=outcome==.Warm_Batch || outcome==.Cold_Batch
        if batch {f.settings.shapes=BODIES_PER_TICK+8}
        if warm {testing.expect(t,host.assets_scene(&assets,BOX)!=nil)}
        box:=scene.spawn(spawner,"Box.prefab",transient=true)
        if !testing.expect(t,box!=core.NONE) {return}
        if outcome==.Kinematic {
            move_kinematic(&f.requests,box,{1,0,0})
        } else {
            set_velocity(&f.requests,box,{1,0,0})
            apply_impulse(&f.requests,box,{4,0,0})
            apply_force(&f.requests,box,{outcome==.Cold?12:120,0,0})
        }
        physics_test_settle(f)
        if !warm {
            physics_test_step(f)
            testing.expect_value(t,len(f.state.deferred),outcome==.Kinematic?1:3)
            if outcome==.Cold {
                for tick in 2..=10 {
                    apply_force(&f.requests,box,{12*f32(tick),0,0})
                    physics_test_step(f)
                    testing.expect_value(t,len(f.state.deferred),3)
                }
            }
            testing.expect_value(t,f.problems.count,0)
            scene.spawns_fill(w,&f.app,&warms,&f.problems)
            if outcome==.Cancelled {
                core.destroy(spawner.commands,box)
                physics_test_step(f)
                replacement:=physics_test_box(f,{},{0.5,0.5,0.5},RIGID_BODY_DYNAMIC)
                physics_test_step(f)
                testing.expect_value(t,len(f.state.deferred),0)
                testing.expect_value(t,physics_test_pose(f,replacement).position,[3]f32{})
                testing.expect_value(t,f.problems.count,0)
                continue
            }
            f.state.pass+=REQUEST_WAIT_TICKS
            physics_test_step(f)
            testing.expect_value(t,f.problems.count,0)
        }
        saved:=new(Physics_Test_World)
        defer free(saved)
        if !test_world_init(t,saved) {return}
        defer test_world_destroy(saved)
        if !testing.expect(t,test_world_copy(saved,&f.w)) {return}
        hash:u64
        for replay in ([2]bool{false,true}) {
            if replay && !testing.expect(t,test_world_copy(&f.w,saved)) {return}
            scene.spawns_fill(w,&f.app,&warms,&f.problems,all=true)
            physics_test_settle(f)
            testing.expect(t,scene.ready(spawner,box))
            if batch {
                for i in 0..<BODIES_PER_TICK {
                    physics_test_box(f,{f32(i)*3,-5,0},{1,0.1,1})
                }
                physics_test_step(f)
                testing.expect_value(t,len(f.state.deferred),3)
                testing.expect_value(t,f.problems.count,0)
            }
            test_step(&f.physics,&f.host,1.0/60,resimulating=replay,world=w)
            physics_test_settle(f)
            testing.expect_value(t,len(f.state.deferred),0)
            if outcome==.Missing_Body {
                problem:=core.problem_find(&f.problems,box,"physics.request_body")
                testing.expect(t,problem!=nil && strings.contains(core.problem_text(problem),"Rigid_Body"))
                continue
            }
            testing.expect_value(t,f.problems.count,0)
            if outcome==.Kinematic {
                testing.expect(t,abs(physics_test_pose(f,box).position.x-1)<1e-5)
            } else {
                motion,found:=core.get(&f.bodies,box)
                testing.expectf(t,found && abs(motion.linear.x-4)<0.01,"%v motion %v",outcome,motion)
            }
            if replay {testing.expect_value(t,sim.world_hash(&f.state.world),hash)}
            else {hash=sim.world_hash(&f.state.world)}
        }
    }
}
