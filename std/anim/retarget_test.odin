package mirai_anim

import "base:runtime"
import cmath "core:math"
import "core:math/linalg"
import "core:testing"
import math "mirai:std/math"

// Biped test skeleton with root, pelvis, two legs (hip, knee, foot, toe), and one arm (shoulder, elbow, hand).
@(private="file")
Retarget_Rig :: struct {
    parents:[13]i32,
    names:[13]u64,
    rest:[13]math.Transform,
    body:Body_Map,
}

@(private="file")
retarget_rig_make :: proc(pelvis_y,hip_x,thigh,shin,ankle,toe_z,arm_y,upper_arm,forearm:f32) -> (r:Retarget_Rig) {
    // 0:root, 1:pelvis, 2:hip_l, 3:knee_l, 4:foot_l, 5:toe_l, 6:hip_r, 7:knee_r, 8:foot_r, 9:toe_r,
    // 10:shoulder_l, 11:elbow_l, 12:hand_l
    r.parents={-1,0,1,2,3,4,1,6,7,8,1,10,11}
    for &n,i in r.names {n=u64(i+1)}
    at :: proc(p:math.Vec3) -> math.Transform {return {p,1,{1,1,1}}}
    hip_drop:=pelvis_y-(thigh+shin+ankle)
    r.rest={
        at({}),
        at({0,pelvis_y,0}),
        at({hip_x,-hip_drop,0}),at({0,-thigh,0}),at({0,-shin,0}),at({0,-ankle,-toe_z}),
        at({-hip_x,-hip_drop,0}),at({0,-thigh,0}),at({0,-shin,0}),at({0,-ankle,-toe_z}),
        at({hip_x*1.5,arm_y,0}),at({upper_arm,0,0}),at({forearm,0,0}),
    }
    r.body=body_map_empty()
    r.body.up={0,1,0}
    parts:=[12]Body_Part{
        .Pelvis,.Hip_L,.Knee_L,.Foot_L,.Toe_L,.Hip_R,.Knee_R,.Foot_R,.Toe_R,
        .Shoulder_L,.Elbow_L,.Hand_L,
    }
    for part,i in parts {r.body.bones[part]=i32(i+1);r.body.confidence[part]=1}
    return
}

@(private="file")
retarget_rig_skeleton :: proc(r:^Retarget_Rig) -> Skeleton {return {r.parents[:],r.names[:],r.rest[:]}}

@(test)
retarget_pelvis_height_scaling_scales_horizontal_and_vertical_motion_proportionally :: proc(t:^testing.T) {
    src_rig:=retarget_rig_make(1.0,0.1,0.45,0.42,0.08,0.12,0.4,0.3,0.28)
    src:=retarget_rig_skeleton(&src_rig)
    mapping:=[13]i32{0,1,2,3,4,5,6,7,8,9,10,11,12}

    Case :: struct {
        name:string,
        target_pelvis_y:f32,
        pelvis_opts:Retarget_Pelvis_Settings,
        expected_delta:math.Vec3,
    }
    src_delta:=math.Vec3{0.4,-0.2,-0.8}
    cases:=[?]Case{
        {"half-height target scales delta by 0.5",0.5,RETARGET_PELVIS_DEFAULT,src_delta*0.5},
        {"tall 1.5x target scales delta by 1.5",1.5,RETARGET_PELVIS_DEFAULT,src_delta*1.5},
        {"blend_to_absolute=1 preserves raw source delta",0.5,{enabled=true,scale_horizontal=1,scale_vertical=1,blend_to_absolute=1},src_delta},
        {"separate horizontal and vertical multipliers",0.5,{enabled=true,scale_horizontal=0.5,scale_vertical=1.2,blend_to_absolute=0},{0.4*0.5*0.5,-0.2*0.5*1.2,-0.8*0.5*0.5}},
    }

    for c in cases {
        scale:=c.target_pelvis_y
        tgt_rig:=retarget_rig_make(c.target_pelvis_y,0.1*scale,0.45*scale,0.42*scale,0.08*scale,0.12*scale,0.4*scale,0.3*scale,0.28*scale)
        // Offset target root below origin while keeping pelvis world height exact, proving world height ratio is used.
        tgt_rig.rest[0].position={0,0.1,0}
        tgt_rig.rest[1].position={0,c.target_pelvis_y-0.1,0}
        tgt:=retarget_rig_skeleton(&tgt_rig)

        profile:[13]Retarget_Bone
        src_w,tgt_w,out:[13]math.Transform
        testing.expect(t,retarget_prepare(src,tgt,mapping[:],src_w[:],tgt_w[:],profile[:]))
        opts:=Retarget_Options{pelvis=c.pelvis_opts,floor={enabled=false}}
        motion,ok:=retarget_motion_prepare(src,tgt,src_rig.body,tgt_rig.body,src_w[:],tgt_w[:],opts)
        testing.expectf(t,ok,"%s: prepare",c.name)

        src_local:=src_rig.rest
        src_local[1].position+=src_delta
        testing.expectf(t,retarget_pose(src,tgt,profile[:],src_local[:],src_w[:],tgt_w[:],out[:],motion),"%s: pose",c.name)
        got_delta:=tgt_w[1].position-motion.target_pelvis_rest
        testing.expectf(t,linalg.length(got_delta-c.expected_delta)<1e-4,"%s: got %v, want %v",c.name,got_delta,c.expected_delta)
    }
}

@(test)
retarget_floor_and_contact_ik_preserve_foot_contacts_and_prevent_floor_penetration :: proc(t:^testing.T) {
    // Source: 1.0m tall pelvis, balanced legs (0.45 + 0.42 + 0.08 ankle).
    // Target: 0.65m tall pelvis, different thigh/shin ratio (0.34 thigh + 0.22 shin + 0.06 ankle).
    src_rig:=retarget_rig_make(1.0,0.1,0.45,0.42,0.08,0.12,0.4,0.3,0.28)
    tgt_rig:=retarget_rig_make(0.65,0.08,0.34,0.22,0.06,0.08,0.28,0.22,0.18)
    src,tgt:=retarget_rig_skeleton(&src_rig),retarget_rig_skeleton(&tgt_rig)
    mapping:=[13]i32{0,1,2,3,4,5,6,7,8,9,10,11,12}

    profile:[13]Retarget_Bone
    src_w,tgt_w,src_rest_w,tgt_rest_w:[13]math.Transform
    testing.expect(t,retarget_prepare(src,tgt,mapping[:],src_rest_w[:],tgt_rest_w[:],profile[:]))

    opts:=RETARGET_OPTIONS_DEFAULT
    opts.floor.reach={} // exact floor touch without soft-reach pullback for crisp assertion
    motion,ok:=retarget_motion_prepare(src,tgt,src_rig.body,tgt_rig.body,src_w[:],tgt_w[:],opts)
    testing.expect(t,ok && motion.chain_count==2)

    // 1. Source crouches while keeping both feet planted on floor (y=0.08 ankle, y=0.0 toe).
    src_local:=src_rig.rest
    src_local[1].position.y-=0.25
    testing.expect(t,pose_world(src.parents,src_local[:],src_w[:]))
    for leg in 0..<2 {
        hip,knee,foot:=2+4*leg,3+4*leg,4+4*leg
        testing.expect(t,skeleton_ik(src,src_local[:],src_w[:],hip,knee,foot,src_rest_w[foot].position,src_rest_w[foot].position+{0,0.5,-1}))
        src_local[foot].rotation=conj(src_w[knee].rotation)
    }

    fk_out,ik_out,fk_w,ik_w:[13]math.Transform
    testing.expect(t,retarget_pose(src,tgt,profile[:],src_local[:],src_w[:],fk_w[:],fk_out[:]))
    testing.expect(t,retarget_pose(src,tgt,profile[:],src_local[:],src_w[:],ik_w[:],ik_out[:],motion))

    // With floor IK baked at load time, both target ankles sit at rest height (0.06) and toes stay on floor (>= 0).
    for foot,i in ([2]int{4,8}) {
        toe:=foot+1
        testing.expectf(t,abs(ik_w[foot].position.y-0.06)<1e-3,"planted foot %d height %v != 0.06",i,ik_w[foot].position.y)
        testing.expectf(t,ik_w[toe].position.y>=-1e-3,"planted toe %d penetrated floor: %v",i,ik_w[toe].position.y)
        testing.expectf(t,math.quat_angle(ik_w[foot].rotation,fk_w[foot].rotation)<1e-3,"foot %d world rotation should be preserved",i)
    }
    // Limb and child bone lengths remain exact (bone 1 is the translating pelvis).
    for i in 2..<13 {
        p:=tgt.parents[i]
        want:=linalg.length(tgt_rest_w[i].position-tgt_rest_w[p].position)
        got:=linalg.length(ik_w[i].position-ik_w[p].position)
        testing.expectf(t,abs(got-want)<1e-4,"bone %d length drifted: %v vs %v",i,got,want)
    }

    // 2. Swing foot lifted well above falloff_start + falloff_distance is NOT pinned to the floor.
    swing_local:=src_rig.rest
    swing_local[2].rotation=math.quat_axis_angle({1,0,0},1.3)  // lift left thigh high
    swing_local[3].rotation=math.quat_axis_angle({1,0,0},-1.4) // bend left knee
    testing.expect(t,retarget_pose(src,tgt,profile[:],swing_local[:],src_w[:],fk_w[:],fk_out[:]))
    testing.expect(t,retarget_pose(src,tgt,profile[:],swing_local[:],src_w[:],ik_w[:],ik_out[:],motion))
    testing.expectf(t,ik_w[4].position.y>0.2,"lifted swing foot should stay lifted: %v",ik_w[4].position.y)
    testing.expectf(t,abs(ik_w[4].position.y-fk_w[4].position.y)<1e-3,"lifted foot above falloff should match FK")

    // 3. Toe-down pitch causing floor penetration is lifted by prevent_penetration so toe >= target_floor.
    pitch_local:=src_rig.rest
    pitch_local[1].position.y-=0.05
    pitch_local[4].rotation=math.quat_axis_angle({1,0,0},-0.6) // pitch toe downward below y=0
    testing.expect(t,retarget_pose(src,tgt,profile[:],pitch_local[:],src_w[:],fk_w[:],fk_out[:]))
    testing.expect(t,fk_w[5].position.y<-0.01,"fixture toe should penetrate floor under pure FK")
    testing.expect(t,retarget_pose(src,tgt,profile[:],pitch_local[:],src_w[:],ik_w[:],ik_out[:],motion))
    testing.expectf(t,ik_w[5].position.y>=-1e-3,"prevent_penetration should keep toe above floor: %v",ik_w[5].position.y)
    testing.expectf(t,ik_w[4].position.y>=-1e-3,"prevent_penetration should keep ankle above floor: %v",ik_w[4].position.y)

    // 4. Arm contact_weight preserves proportionally scaled pelvis-relative hand reach.
    arm_opts:=RETARGET_OPTIONS_DEFAULT
    arm_opts.floor.enabled=false
    arm_opts.floor.reach={}
    arm_opts.contact_weight=1
    arm_motion,arm_ok:=retarget_motion_prepare(src,tgt,src_rig.body,tgt_rig.body,src_w[:],tgt_w[:],arm_opts)
    testing.expect(t,arm_ok && arm_motion.chain_count==3) // 2 legs + left arm
    reach_local:=src_rig.rest
    reach_local[10].rotation=math.quat_axis_angle({0,1,0},0.4)
    reach_local[11].rotation=math.quat_axis_angle({0,1,0},0.5)
    testing.expect(t,retarget_pose(src,tgt,profile[:],reach_local[:],src_w[:],ik_w[:],ik_out[:],arm_motion))
    arm_chain:=arm_motion.chains[2]
    src_hand_delta:=(src_w[12].position-src_w[1].position)-arm_chain.source_pelvis_offset
    want_hand:=ik_w[1].position+arm_chain.target_pelvis_offset+src_hand_delta*arm_chain.limb_scale
    testing.expectf(t,linalg.length(ik_w[12].position-want_hand)<1e-3,"hand contact missed: got %v, want %v",ik_w[12].position,want_hand)
}

@(test)
retarget_motion_runs_with_zero_allocations_and_rejects_hostile_inputs :: proc(t:^testing.T) {
    src_rig:=retarget_rig_make(1.0,0.1,0.45,0.42,0.08,0.12,0.4,0.3,0.28)
    tgt_rig:=retarget_rig_make(0.7,0.08,0.32,0.28,0.06,0.09,0.28,0.22,0.2)
    src,tgt:=retarget_rig_skeleton(&src_rig),retarget_rig_skeleton(&tgt_rig)
    mapping:=[13]i32{0,1,2,3,4,5,6,7,8,9,10,11,12}
    profile:[13]Retarget_Bone
    src_w,tgt_w,out:[13]math.Transform
    testing.expect(t,retarget_prepare(src,tgt,mapping[:],src_w[:],tgt_w[:],profile[:]))

    // Zero allocations for both prepare and per-frame apply.
    saved:=context
    context.allocator=runtime.nil_allocator()
    context.temp_allocator=runtime.nil_allocator()
    motion,ok:=retarget_motion_prepare(src,tgt,src_rig.body,tgt_rig.body,src_w[:],tgt_w[:],RETARGET_OPTIONS_DEFAULT)
    src_local:=src_rig.rest
    src_local[1].position+={0.1,-0.1,-0.2}
    applied:=ok && retarget_pose(src,tgt,profile[:],src_local[:],src_w[:],tgt_w[:],out[:],motion)
    context=saved
    testing.expect(t,ok && applied)

    // Hostile options are refused.
    nan:=cmath.nan_f32()
    bad_opts:=[?]Retarget_Options{
        {pelvis={enabled=true,scale_horizontal=-1,scale_vertical=1}},
        {pelvis={enabled=true,scale_horizontal=1,scale_vertical=nan}},
        {pelvis={enabled=true,scale_horizontal=1,scale_vertical=1,blend_to_absolute=1.5}},
        {floor={enabled=true,weight=-0.1}},
        {floor={enabled=true,weight=1,falloff_distance=-1}},
        {contact_weight=1.2},
    }
    for bad in bad_opts {
        _,valid:=retarget_motion_prepare(src,tgt,src_rig.body,tgt_rig.body,src_w[:],tgt_w[:],bad)
        testing.expect(t,!valid,"hostile options must be refused")
    }

    // Flat skeleton with pelvis on floor is refused when pelvis scaling is enabled.
    flat:=src_rig
    for &x in flat.rest {x.position={}}
    _,flat_ok:=retarget_motion_prepare(retarget_rig_skeleton(&flat),tgt,flat.body,tgt_rig.body,src_w[:],tgt_w[:],RETARGET_OPTIONS_DEFAULT)
    testing.expect(t,!flat_ok,"pelvis on floor must be refused")

    // Corrupted Retarget_Motion fields are refused cleanly without crashing.
    hostile:=[5]Retarget_Motion{motion,motion,motion,motion,motion}
    hostile[0].source_pelvis=99
    hostile[1].height_ratio=0
    hostile[2].source_up={}
    hostile[3].chain_count=RETARGET_IK_CHAINS+1
    hostile[4].chains[0].target_joint=99
    for h in hostile {
        testing.expect(t,!retarget_motion_apply(tgt,h,src_w[:],out[:],tgt_w[:]),"corrupted motion must be refused")
    }
}
