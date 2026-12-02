package ragdoll

import "core:mem"
import "core:math/linalg"
import "core:strings"
import "core:testing"
import "mirai:core"
import phys "plugins:physics/runtime"
import mm "mirai:std/math"
import lib "mirai:std/anim"
import "mirai:std/base"
import anim "plugins:animation/runtime"

@(test)
physical_animation_rejects_a_stale_parent_binding_and_invalid_parent_offsets :: proc(t:^testing.T) {
    f:Ragdoll_Fixture
    if !ragdoll_fixture_init(t,&f) {return}
    defer ragdoll_fixture_free(&f)
    core.edit(&f.configs,f.rig).mode=.Driven
    ragdoll_fixture_step(&f)
    child,_:=core.get(&f.states,f.lower)
    testing.expect(t,child.active && child.error==.None)
    core.edit(&f.bones,f.upper).bone=anim.bone_ref("missing")
    ragdoll_fixture_step(&f)
    child,_=core.get(&f.states,f.lower)
    driven,_:=core.get(&f.joints,f.joint)
    testing.expect(t,!child.active && child.error==.Missing_Bone && .Disabled in driven.angular[2].drive)
    core.edit(&f.bones,f.upper).bone=anim.bone_ref("upper")
    ragdoll_fixture_step(&f)
    child,_=core.get(&f.states,f.lower)
    testing.expect(t,child.active && child.error==.None)
    core.edit(&f.bones,f.upper).offset.rotation=0
    ragdoll_fixture_step(&f)
    child,_=core.get(&f.states,f.lower)
    driven,_=core.get(&f.joints,f.joint)
    testing.expect(t,!child.active && child.error==.Invalid_Settings && .Disabled in driven.angular[2].drive)
}

@(private)
@(test_world)
Ragdoll_World :: struct {
    using world:Test_World,
    using physics:phys.Test_Physics,
    configs:core.Table(Ragdoll),
    bones:core.Table(Ragdoll_Bone),
    states:core.Table(Ragdoll_State),
    reads:core.Table(anim.Pose_Read),
    playback:anim.Playback,
    ragdoll:Ragdoll_Runtime,
}

// A rig of two bodies, one under the other, in a world without gravity.
@(private)
Ragdoll_Fixture :: struct {
    using w:Ragdoll_World,
    using host:phys.Test_Physics_Host,
    poses:anim.Rig_Poses,
    rig,upper,lower,joint:core.Entity,
}

@(private)
ragdoll_fixture_settle :: proc(f:^Ragdoll_Fixture) {test_world_settle(&f.w)}

@(private)
ragdoll_fixture_init :: proc(t:^testing.T,f:^Ragdoll_Fixture) -> bool {
    if !test_world_init(t,&f.w) {return false}
    f.whole=true
    f.rig,f.upper,f.lower=core.create(&f.entities),core.create(&f.entities),core.create(&f.entities)
    core.add(&f.transforms,f.rig,core.from_math(mm.TRANSFORM_IDENTITY))
    for entity,i in ([2]core.Entity{f.upper,f.lower}) {
        core.add(&f.transforms,entity,{{0,2-f32(i),0},1,{1,1,1}})
        core.add(&f.rigids,entity,phys.RIGID_BODY_DYNAMIC)
        collider:=phys.collider_box({.1,.4,.1});collider.group=f.rig
        core.add(&f.colliders,entity,collider)
        binding:=RAGDOLL_BONE_DEFAULT;binding.rig=f.rig;binding.bone=anim.bone_ref("upper" if i==0 else "lower")
        core.add(&f.bones,entity,binding)
    }
    // The joint of lower, on it half a meter over it, meets upper half a meter under it.
    joint:=phys.joint_fixed(f.upper);joint.b_frame,joint.b_anchor,joint.b_rotation=true,{0,-.5,0},1
    joint.a_anchor,joint.a_rotation={0,.5,0},1
    joint.angular[0]={motion=.Limited,lower=-1,upper=1}
    joint.angular[1],joint.angular[2]={motion=.Limited,lower=-1,upper=1},{motion=.Limited,lower=-1,upper=1}
    f.joint=f.lower
    core.add(&f.joints,f.joint,joint)
    config:=RAGDOLL_DEFAULT;config.mode=.Animated;config.max_torque=1000
    core.add(&f.configs,f.rig,config)
    f.settings={bodies=32,shapes=32,contacts=128,joints=8,characters=1}
    f.playback.frame=1
    state:=anim.Playing{entity=f.rig,bound=1,seen=1,pose_ready=true}
    append(&state.parents,-1,0,1)
    append(&state.targets,base.name_hash("actor"),base.name_hash("upper"),base.name_hash("lower"))
    append(&state.aliases,base.name_hash("actor"),base.name_hash("upper"),base.name_hash("lower"))
    append(&state.rest,mm.TRANSFORM_IDENTITY,mm.Transform{{0,2,0},1,{1,1,1}},mm.Transform{{0,-1,0},1,{1,1,1}})
    if !anim.playing_pose_resize(&state,len(state.rest)) {anim.playing_free(&state);return false}
    copy(anim.playing_pose(&state,.Local),state.rest[:])
    copy(anim.playing_pose(&state,.Sampled),state.rest[:])
    state.finished=f.playback.frame
    append(&f.playback.states,state)
    resize(&f.playback.rows,core.entity_index(f.rig)+1);f.playback.rows[core.entity_index(f.rig)]=1
    ragdoll_fixture_settle(f)
    return true
}

@(private)
ragdoll_fixture_free :: proc(f:^Ragdoll_Fixture) {
    phys.test_host_destroy(&f.host)
    anim.rig_poses_free(&f.poses)
    test_world_destroy(&f.w)
}

// A tick of a rig whose animation runs as animation_constraints leaves it: its bodies take the
// pose it sampled, then set their bones in the pose it finished.
@(private)
ragdoll_fixture_step :: proc(f:^Ragdoll_Fixture) {
    settings:=RAGDOLL_SETTINGS_DEFAULT
    time:=core.Time{dt=1.0/60,playing=true}
    ragdoll_prepare(core.read(&f.configs),core.read(&f.bones),&f.states,core.read(&f.rigids),core.read(&f.joints),core.read(&f.transforms),core.read(&f.parents),core.ref(&f.playback),&f.ragdoll,core.ref(&settings),&f.requests,&f.joint_requests,time,&f.reads,&f.problems)
    ragdoll_fixture_settle(f)
    phys.test_step(&f.physics,&f.host,time.dt)
    ragdoll_fixture_settle(f)
    if anim.rig_poses_layout(&f.poses,&f.playback) && len(f.poses.rigs)==1 {
        state:=&f.playback.states[0]
        f.poses.rigs[0].parent,f.poses.rigs[0].posed,f.poses.rigs[0].tick=mm.TRANSFORM_IDENTITY,true,f.playback.frame
        lib.pose_world(state.parents[:],anim.playing_pose(state,.Local),anim.playing_pose(state,.World))
    }
    ragdoll_pose(core.read(&f.configs),core.read(&f.bones),core.read(&f.states),core.read(&f.transforms),core.read(&f.parents),&f.playback,&f.poses,&f.ragdoll,time,&f.problems)
}

@(test)
ragdolls_follow_current_animation_preserve_handoff_velocity_and_drive_real_joints :: proc(t:^testing.T) {
    f:Ragdoll_Fixture
    if !ragdoll_fixture_init(t,&f) {return}
    defer ragdoll_fixture_free(&f)
    ragdoll_fixture_step(&f)
    testing.expect(t,core.has(&f.reads,f.rig),"its rig is posed in full in every tick, at any distance, from the tick it is a ragdoll")
    anim.playing_pose(&f.playback.states[0],.Sampled)[1].position.x=.1
    ragdoll_fixture_step(&f)
    upper,_:=core.get(&f.transforms,f.upper)
    testing.expect(t,abs(upper.position.x-.1)<.001)
    velocity,_:=core.get(&f.bodies,f.upper)
    testing.expect(t,velocity.linear.x>5)
    core.edit(&f.configs,f.rig).mode=.Simulated
    ragdoll_fixture_step(&f)
    upper,_=core.get(&f.transforms,f.upper)
    testing.expect(t,upper.position.x>.15)
    world,_,_,posed:=anim.world_slice(core.ref(&f.poses),f.rig)
    for body,i in ([2]core.Entity{f.upper,f.lower}) {
        at,_:=core.world_of(&f.transforms,core.read(&f.parents),body)
        testing.expectf(t,posed && linalg.length(world[1+i].position-at.position)<1e-4,"bone %d is where its simulated body is",1+i)
    }
    core.edit(&f.configs,f.rig).mode=.Driven
    anim.playing_pose(&f.playback.states[0],.Sampled)[2].rotation=mm.quat_axis_angle({0,0,1},.4)
    for tick in 0..<120 {ragdoll_fixture_step(&f)}
    child,_:=core.get(&f.transforms,f.lower)
    upper,_=core.get(&f.transforms,f.upper)
    relative:=mm.quat_inverse(upper.rotation)*child.rotation
    testing.expect(t,mm.quat_angle(relative,anim.playing_pose(&f.playback.states[0],.Sampled)[2].rotation)<.08)
    driven,_:=core.get(&f.joints,f.joint)
    testing.expect(t,.Position in driven.angular[2].drive && driven.angular[2].motion==.Limited)
    core.edit(&f.configs,f.rig).hertz=0
    ragdoll_fixture_step(&f)
    driven,_=core.get(&f.joints,f.joint)
    testing.expect(t,.Disabled in driven.angular[2].drive)
    core.edit(&f.configs,f.rig).hertz=5
    ragdoll_fixture_step(&f)
    driven,_=core.get(&f.joints,f.joint)
    testing.expect(t,.Disabled not_in driven.angular[2].drive)
    core.edit(&f.configs,f.rig).mode=.Simulated
    ragdoll_fixture_step(&f)
    driven,_=core.get(&f.joints,f.joint)
    testing.expect(t,.Disabled in driven.angular[2].drive)
    testing.expect_value(t,f.problems.count,0)
}

// The joint a Driven body moves is the one on it now, read each tick, never kept.
@(test)
a_driven_body_drives_the_joint_it_holds_now :: proc(t:^testing.T) {
    f:Ragdoll_Fixture
    if !ragdoll_fixture_init(t,&f) {return}
    defer ragdoll_fixture_free(&f)
    core.edit(&f.configs,f.rig).mode=.Driven
    ragdoll_fixture_step(&f)
    first,_:=core.get(&f.joints,f.joint)
    testing.expect(t,.Position in first.angular[2].drive)
    // Without its Joint the body drives nothing; given one again, it drives that one.
    moved:=first
    moved.angular[2].drive={}
    core.remove(&f.joints,f.lower)
    ragdoll_fixture_settle(&f)
    ragdoll_fixture_step(&f)
    testing.expect(t,!core.has(&f.joints,f.lower))
    core.add(&f.joints,f.lower,moved)
    ragdoll_fixture_settle(&f)
    ragdoll_fixture_step(&f)
    now,_:=core.get(&f.joints,f.lower)
    testing.expect(t,.Position in now.angular[2].drive,"the joint the body holds now is driven")
}

@(test)
invalid_bindings_and_removed_configuration_release_kinematic_bodies :: proc(t:^testing.T) {
    f:Ragdoll_Fixture
    if !ragdoll_fixture_init(t,&f) {return}
    defer ragdoll_fixture_free(&f)
    ragdoll_fixture_step(&f)
    core.edit(&f.bones,f.lower).bone=anim.bone_ref("missing")
    ragdoll_fixture_step(&f)
    state,_:=core.get(&f.states,f.lower)
    testing.expect(t,state.error==.Missing_Bone && !state.active)
    missing:=core.problem_find(&f.problems,f.lower,"ragdoll.bone")
    testing.expect(t,missing!=nil && strings.contains(core.problem_text(missing),"bone 'missing' of this Ragdoll_Bone"),"the body names the bone it could not find")
    testing.expect(t,core.has(&f.reads,f.rig))
    core.remove(&f.configs,f.rig);ragdoll_fixture_settle(&f)
    ragdoll_fixture_step(&f)
    ragdoll_fixture_settle(&f)
    testing.expect_value(t,core.count(&f.states),0)
    testing.expect(t,!core.has(&f.reads,f.rig),"a rig that is no ragdoll any more is posed as its distance asks again")
    testing.expect(t,!ragdoll_valid(Ragdoll{weight=2}))
    bone:=RAGDOLL_BONE_DEFAULT;bone.rig=f.rig;bone.bone=anim.bone_ref("upper");bone.offset.rotation=0
    testing.expect(t,!ragdoll_bone_valid(bone))
}

@(test)
physical_animation_uses_current_auto_frames_and_reuses_world_buffers :: proc(t:^testing.T) {
    track:mem.Tracking_Allocator
    mem.tracking_allocator_init(&track,context.allocator);defer mem.tracking_allocator_destroy(&track)
    previous_context:=context;context.allocator=mem.tracking_allocator(&track)
    defer context=previous_context
    f:Ragdoll_Fixture
    if !ragdoll_fixture_init(t,&f) {return}
    defer ragdoll_fixture_free(&f)
    // After the world is made: making it reads its sources into the temporary allocator.
    context.temp_allocator=context.allocator
    core.edit(&f.configs,f.rig).mode=.Driven
    core.edit(&f.joints,f.joint).b_frame=false
    turn:=mm.quat_axis_angle({0,1,0},.4)
    core.edit(&f.transforms,f.lower).rotation=turn
    anim.playing_pose(&f.playback.states[0],.Sampled)[2].rotation=turn
    ragdoll_fixture_step(&f)
    joint,_:=core.get(&f.joints,f.joint)
    testing.expect(t,.Position in joint.angular[0].drive && abs(joint.angular[1].position)<.001)
    for tick in 0..<10 {ragdoll_fixture_step(&f)}
    joint,_=core.get(&f.joints,f.joint)
    testing.expect(t,abs(joint.angular[0].position)<.001 && abs(joint.angular[1].position)<.001 && abs(joint.angular[2].position)<.001)
    allocations:=track.total_allocation_count
    for tick in 0..<60 {ragdoll_fixture_step(&f)}
    testing.expect_value(t,track.total_allocation_count,allocations)
    testing.expect_value(t,f.problems.count,0)
}

// The bodies of a rig that has not posed yet (its mesh still arrives, or it became a rig in this
// tick) wait for its first pose; those of an entity that is no rig are a problem.
@(test)
bodies_wait_for_the_first_pose_of_their_rig :: proc(t:^testing.T) {
    f:Ragdoll_Fixture
    if !ragdoll_fixture_init(t,&f) {return}
    defer ragdoll_fixture_free(&f)
    f.playback.states[0].pose_ready=false
    f.playback.frame=2 // the pose it has is of no tick: none is sampled
    append(&f.playback.rigs,anim.Rig{entity=f.rig})
    ragdoll_fixture_step(&f)
    testing.expect(t,core.problem_find(&f.problems,f.upper,"ragdoll.rig")==nil && core.count(&f.states)==0,"the bodies wait for the rig")
    clear(&f.playback.rigs)
    ragdoll_fixture_step(&f)
    testing.expect(t,core.problem_find(&f.problems,f.upper,"ragdoll.rig")!=nil,"the bodies of an entity that is no rig are a problem")
}

@(test)
ragdoll_driven_keeps_hinges_locked_uses_feedforward_and_torque_scale :: proc(t:^testing.T) {
    // 1. Driven 1D hinge never unlocks its locked angular axes and honors per-bone torque_scale.
    {
        f:Ragdoll_Fixture
        if !ragdoll_fixture_init(t,&f) {return}
        defer ragdoll_fixture_free(&f)
        j:=core.edit(&f.joints,f.joint)
        j.angular[0]={motion=.Locked}
        j.angular[1]={motion=.Limited,lower=-1.2,upper=1.2}
        j.angular[2]={motion=.Locked}
        core.edit(&f.bones,f.lower).torque_scale=0.25
        core.edit(&f.configs,f.rig).mode=.Driven
        // Target rotates about Y (hinge) AND X/Z (locked off-axes).
        anim.playing_pose(&f.playback.states[0],.Sampled)[2].rotation=mm.quat_axis_angle({0,1,0},0.6)*mm.quat_axis_angle({1,0,0},0.8)*mm.quat_axis_angle({0,0,1},-0.7)
        for _ in 0..<40 {ragdoll_fixture_step(&f)}
        joint_after,_:=core.get(&f.joints,f.joint)
        testing.expect_value(t,joint_after.angular[0].motion,phys.Joint_Motion.Locked)
        testing.expect_value(t,joint_after.angular[2].motion,phys.Joint_Motion.Locked)
        testing.expect_value(t,joint_after.angular[1].motion,phys.Joint_Motion.Limited)
        testing.expectf(t,abs(joint_after.angular[1].max_force-250)<1e-3,"torque_scale=0.25 should yield 250 N m, got %v",joint_after.angular[1].max_force)
        // Lower body stayed aligned with upper along locked X/Z while turning along Y.
        u_tf,_:=core.get(&f.transforms,f.upper)
        l_tf,_:=core.get(&f.transforms,f.lower)
        rel:=conj(u_tf.rotation)*l_tf.rotation
        off_tilt:=linalg.length(mm.quat_rotate(rel,{0,1,0})-[3]f32{0,1,0})
        testing.expectf(t,off_tilt<0.04,"locked hinge axes tilted by %v",off_tilt)
    }
    // 2. Angular velocity feedforward records previous frame pose and tracks a rotating target closely.
    {
        f:Ragdoll_Fixture
        if !ragdoll_fixture_init(t,&f) {return}
        defer ragdoll_fixture_free(&f)
        core.edit(&f.configs,f.rig).mode=.Driven
        core.edit(&f.configs,f.rig).hertz=8
        dt:=f32(1.0/60)
        for step in 1..=30 {
            target:=mm.quat_axis_angle({0,0,1},1.5*f32(step)*dt)
            anim.playing_pose(&f.playback.states[0],.Sampled)[2].rotation=target
            ragdoll_fixture_step(&f)
        }
        st,_:=core.get(&f.states,f.lower)
        testing.expect(t,st.has_prev)
        u_tf,_:=core.get(&f.transforms,f.upper)
        l_tf,_:=core.get(&f.transforms,f.lower)
        target:=mm.quat_axis_angle({0,0,1},1.5*30*dt)
        rel:=conj(u_tf.rotation)*l_tf.rotation
        dot_err:=abs(linalg.dot(rel,target))
        testing.expectf(t,dot_err>0.995,"feedforward driven joint lagged behind moving target: dot=%v",dot_err)
    }
}

@(test)
ragdoll_simulated_applies_passive_friction_torque :: proc(t:^testing.T) {
    run_swing :: proc(t:^testing.T,friction:f32) -> f32 {
        f:Ragdoll_Fixture
        if !ragdoll_fixture_init(t,&f) {return 0}
        defer ragdoll_fixture_free(&f)
        core.edit(&f.rigids,f.upper).type=.Kinematic
        core.edit(&f.bones,f.lower).friction_torque=friction
        core.edit(&f.configs,f.rig).mode=.Simulated
        ragdoll_fixture_step(&f)
        phys.apply_impulse(&f.requests,f.lower,{8,0,0})
        for _ in 0..<20 {ragdoll_fixture_step(&f)}
        m,_:=core.get(&f.bodies,f.lower)
        return linalg.length(m.angular)
    }
    free_speed:=run_swing(t,0)
    damped_speed:=run_swing(t,12)
    testing.expectf(t,free_speed>0.2 && damped_speed<free_speed*0.1,"passive friction (%v rad/s) should damp free swing (%v rad/s)",damped_speed,free_speed)
}
