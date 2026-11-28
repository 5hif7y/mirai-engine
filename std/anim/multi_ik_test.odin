package mirai_anim

import "base:runtime"
import cmath "core:math"
import "core:math/linalg"
import "core:testing"
import math "mirai:std/math"

@(test)
multi_ik_mass_weighting_and_stiffness_distribute_motion_across_a_chain :: proc(t:^testing.T) {
    // 4-bone vertical chain: 0 -> 1 -> 2 -> 3, length 3.0m, root fixed at 0.
    parents:=[4]i32{-1,0,1,2}
    names:=[4]u64{1,2,3,4}
    rest:=[4]math.Transform{
        math.TRANSFORM_IDENTITY,
        {{0,1,0},1,{1,1,1}},
        {{0,1,0},1,{1,1,1}},
        {{0,1,0},1,{1,1,1}},
    }
    links:[4]Pose_Link
    hierarchy,_:=pose_hierarchy_prepare(parents[:],links[:])
    skeleton:=Skeleton{parents[:],names[:],rest[:]}
    target:=math.Vec3{1.2,2.1,0}

    solve_chain :: proc(skeleton:Skeleton,hierarchy:Pose_Hierarchy,masses:[3]f32,stiff:[3]f32,target:math.Vec3) -> (angles:[3]f32,result:Multi_IK_Result,world:[4]math.Transform,ok:bool) {
        local:[4]math.Transform
        copy(local[:],skeleton.rest)
        joints:[3]Multi_IK_Joint
        for &j,i in joints {
            j=MULTI_IK_JOINT_DEFAULT
            j.bone=i32(i)
            j.mass=masses[i]
            j.stiffness=stiff[i]
        }
        effectors:=[1]Multi_IK_Effector{{bone=3,position=target,rotation=1,position_weight=1}}
        residuals:[1]f32
        settings:=MULTI_IK_DEFAULT
        settings.iterations=64
        result,ok=multi_ik(skeleton,hierarchy,local[:],world[:],joints[:],effectors[:],settings,residuals[:])
        for i in 0..<3 {angles[i]=math.quat_angle(local[i].rotation,skeleton.rest[i].rotation)}
        return
    }

    equal_a,equal_res,equal_w,equal_ok:=solve_chain(skeleton,hierarchy,{1,1,1},{0,0,0},target)
    heavy_base_a,heavy_base_res,heavy_base_w,heavy_base_ok:=solve_chain(skeleton,hierarchy,{12,1,1},{0,0,0},target)
    heavy_tip_a,heavy_tip_res,_,heavy_tip_ok:=solve_chain(skeleton,hierarchy,{1,1,12},{0,0,0},target)
    stiff_base_a,stiff_base_res,_,stiff_base_ok:=solve_chain(skeleton,hierarchy,{1,1,1},{0.85,0,0},target)

    testing.expect(t,equal_ok && equal_res.reached && equal_res.residual<.001)
    testing.expect(t,heavy_base_ok && heavy_base_res.reached && heavy_base_res.residual<.001)
    testing.expect(t,heavy_tip_ok && heavy_tip_res.reached && heavy_tip_res.residual<.001)
    testing.expect(t,stiff_base_ok && stiff_base_res.reached && stiff_base_res.residual<.001)

    // Heavier base moves less at the base and transfers motion distally; heavier tip does the reverse.
    testing.expectf(t,heavy_base_a[0]<equal_a[0]-.03,"heavy base should rotate less at joint 0: %v vs %v",heavy_base_a[0],equal_a[0])
    testing.expectf(t,heavy_tip_a[2]<equal_a[2]-.03,"heavy tip should rotate less at joint 2: %v vs %v",heavy_tip_a[2],equal_a[2])
    testing.expectf(t,stiff_base_a[0]<equal_a[0]-.05,"stiff base should rotate less at joint 0: %v vs %v",stiff_base_a[0],equal_a[0])

    // Exact bone lengths preserved (zero stretch).
    for w in ([2][4]math.Transform{equal_w,heavy_base_w}) {
        for i in 1..<4 {
            testing.expectf(t,abs(linalg.length(w[i].position-w[i-1].position)-1)<1e-4,"bone %d length drifted",i)
        }
    }

    // Hostile mass values are refused cleanly.
    for bad_mass in ([3]f32{-1,cmath.nan_f32(),cmath.inf_f32(1)}) {
        _,_,_,bad_ok:=solve_chain(skeleton,hierarchy,{bad_mass,1,1},{0,0,0},target)
        testing.expectf(t,!bad_ok,"mass %v should be refused",bad_mass)
    }
}

@(test)
multi_ik_root_pre_pull_translates_and_rotates_full_body_tree_within_limits :: proc(t:^testing.T) {
    // Pelvis root 0 at (0,1,0) with two symmetric 2-bone branches: 1->2->3 (left) and 4->5->6 (right).
    parents:=[7]i32{-1,0,1,2,0,4,5}
    names:=[7]u64{1,2,3,4,5,6,7}
    rest:=[7]math.Transform{
        {{0,1,0},1,{1,1,1}},
        {{-0.5,0,0},1,{1,1,1}},{{0,0.6,0},1,{1,1,1}},{{0,0.6,0},1,{1,1,1}},
        {{0.5,0,0},1,{1,1,1}},{{0,0.6,0},1,{1,1,1}},{{0,0.6,0},1,{1,1,1}},
    }
    links:[7]Pose_Link
    hierarchy,_:=pose_hierarchy_prepare(parents[:],links[:])
    skeleton:=Skeleton{parents[:],names[:],rest[:]}

    joints:[5]Multi_IK_Joint
    for bone,i in ([5]i32{0,1,2,4,5}) {joints[i]=MULTI_IK_JOINT_DEFAULT;joints[i].bone=bone}

    // 1. Collective shift: root pre-pull translates the entire body even in 1 iteration.
    shift:=math.Vec3{0.6,0.2,0.4}
    rest_world:[7]math.Transform
    testing.expect(t,pose_world(parents[:],rest[:],rest_world[:]))
    effectors:=[2]Multi_IK_Effector{
        {bone=3,position=rest_world[3].position+shift,rotation=1,position_weight=1},
        {bone=6,position=rest_world[6].position+shift,rotation=1,position_weight=1},
    }
    local:=rest;world:[7]math.Transform;residuals:[2]f32
    settings:=MULTI_IK_DEFAULT
    settings.root_policy=.Translate;settings.max_root_translation=2;settings.iterations=1
    _,ok:=multi_ik(skeleton,hierarchy,local[:],world[:],joints[:],effectors[:],settings,residuals[:])
    testing.expect(t,ok)
    root_delta:=world[0].position-rest_world[0].position
    testing.expectf(t,root_delta.x>0.3 && root_delta.y>0.1 && root_delta.z>0.2,"root pre-pull should translate immediately: %v",root_delta)

    // Full solve reaches both shifted targets cleanly.
    local=rest;settings.iterations=64
    res,ok2:=multi_ik(skeleton,hierarchy,local[:],world[:],joints[:],effectors[:],settings,residuals[:])
    testing.expectf(t,ok2 && res.reached && res.residual<.001,"shifted full-body solve failed: %v",res)

    // 2. Collective rotation: shape-matching pre-pull rotates root around Y toward rotated effectors.
    yaw:=math.quat_axis_angle({0,1,0},0.7)
    pivot:=rest_world[0].position
    rot_effectors:=[2]Multi_IK_Effector{
        {bone=3,position=pivot+math.quat_rotate(yaw,rest_world[3].position-pivot),rotation=1,position_weight=1},
        {bone=6,position=pivot+math.quat_rotate(yaw,rest_world[6].position-pivot),rotation=1,position_weight=1},
    }
    local=rest;settings.iterations=1
    _,ok=multi_ik(skeleton,hierarchy,local[:],world[:],joints[:],rot_effectors[:],settings,residuals[:])
    testing.expect(t,ok)
    rotated_right:=math.quat_rotate(world[0].rotation,{1,0,0})
    testing.expectf(t,rotated_right.z<-0.2,"root pre-pull should rotate root toward +Y yaw: %v",rotated_right)

    local=rest;settings.iterations=64
    res,ok=multi_ik(skeleton,hierarchy,local[:],world[:],joints[:],rot_effectors[:],settings,residuals[:])
    testing.expectf(t,ok && res.reached && res.residual<.001,"rotated full-body solve failed: %v",res)

    // 3. Stiffness and max_root_translation bound root displacement.
    local=rest;settings.max_root_translation=0.25;settings.root_stiffness=0;settings.iterations=32
    _,ok=multi_ik(skeleton,hierarchy,local[:],world[:],joints[:],effectors[:],settings,residuals[:])
    testing.expect(t,ok && linalg.length(world[0].position-rest_world[0].position)<=0.2501)
    stiff_local:=rest;stiff_world:[7]math.Transform
    settings.max_root_translation=2;settings.root_stiffness=0.85;settings.iterations=1
    _,ok=multi_ik(skeleton,hierarchy,stiff_local[:],stiff_world[:],joints[:],effectors[:],settings,residuals[:])
    testing.expect(t,ok && linalg.length(stiff_world[0].position-rest_world[0].position)<linalg.length(root_delta))
}

@(test)
multi_ik_enforces_3_axis_limits_and_zero_allocations_under_full_body_load :: proc(t:^testing.T) {
    // 15-bone full-body tree: pelvis(0) -> spine(1) -> chest(2),
    // L_arm: shoulder(3)->elbow(4)->hand(5), R_arm: shoulder(6)->elbow(7)->hand(8),
    // L_leg: hip(9)->knee(10)->foot(11), R_leg: hip(12)->knee(13)->foot(14).
    parents:=[15]i32{-1,0,1, 2,3,4, 2,6,7, 0,9,10, 0,12,13}
    names:=[15]u64{1,2,3,4,5,6,7,8,9,10,11,12,13,14,15}
    rest:=[15]math.Transform{
        {{0,0.9,0},1,{1,1,1}},
        {{0,0.25,0},1,{1,1,1}},{{0,0.25,0},1,{1,1,1}},
        {{-0.2,0,0},1,{1,1,1}},{{-0.28,0,0},1,{1,1,1}},{{-0.25,0,0},1,{1,1,1}},
        {{0.2,0,0},1,{1,1,1}},{{0.28,0,0},1,{1,1,1}},{{0.25,0,0},1,{1,1,1}},
        {{-0.1,0,0},1,{1,1,1}},{{0,-0.42,0},1,{1,1,1}},{{0,-0.42,0},1,{1,1,1}},
        {{0.1,0,0},1,{1,1,1}},{{0,-0.42,0},1,{1,1,1}},{{0,-0.42,0},1,{1,1,1}},
    }
    links:[15]Pose_Link
    hierarchy,_:=pose_hierarchy_prepare(parents[:],links[:])
    skeleton:=Skeleton{parents[:],names[:],rest[:]}
    rest_world:[15]math.Transform
    testing.expect(t,pose_world(parents[:],rest[:],rest_world[:]))

    joints:[11]Multi_IK_Joint
    joint_bones:=[11]i32{0,1,2,3,4,6,7,9,10,12,13}
    for bone,i in joint_bones {
        joints[i]=MULTI_IK_JOINT_DEFAULT
        joints[i].bone=bone
    }
    // Constrain spine bend/twist, elbows as Y hinges, and knees as X hinges.
    joints[1].limits={{.Limited,-0.4,0.4},{.Limited,-0.3,0.3},{.Limited,-0.3,0.3}}
    joints[4].limits={{.Locked,0,0},{.Limited,-2.2,0},{.Locked,0,0}}
    joints[6].limits={{.Locked,0,0},{.Limited,0,2.2},{.Locked,0,0}}
    joints[8].limits={{.Limited,0,2.2},{.Locked,0,0},{.Locked,0,0}}
    joints[10].limits={{.Limited,0,2.2},{.Locked,0,0},{.Locked,0,0}}

    // Start knees slightly bent so planted feet can absorb pelvis motion smoothly.
    local:=rest
    local[10].rotation=math.quat_axis_angle({1,0,0},0.25)
    local[13].rotation=math.quat_axis_angle({1,0,0},0.25)
    start_world:[15]math.Transform
    testing.expect(t,pose_world(parents[:],local[:],start_world[:]))

    effectors:=[4]Multi_IK_Effector{
        {bone=5,position=start_world[5].position+{0.12,0.08,-0.22},rotation=1,position_weight=1},
        {bone=8,position=start_world[8].position+{-0.12,0.08,-0.22},rotation=1,position_weight=1},
        {bone=11,position=start_world[11].position,rotation=1,position_weight=1},
        {bone=14,position=start_world[14].position,rotation=1,position_weight=1},
    }
    world:[15]math.Transform;residuals:[4]f32
    settings:=MULTI_IK_DEFAULT
    settings.root_policy=.Translate;settings.max_root_translation=0.5;settings.iterations=96

    // Strictly zero allocations during solve.
    saved:=context
    context.allocator=runtime.nil_allocator()
    context.temp_allocator=runtime.nil_allocator()
    res,ok:=multi_ik(skeleton,hierarchy,local[:],world[:],joints[:],effectors[:],settings,residuals[:])
    context=saved

    testing.expectf(t,ok && res.reached && res.residual<.001,"4-effector full-body solve failed: %v residuals=%v",res,residuals)
    // Verify 3-axis limits hold on every constrained joint.
    for joint in joints {
        if !multi_ik_limited(joint) {continue}
        clamped,lim_ok:=joint_limit_axes(local[joint.bone].rotation,rest[joint.bone].rotation,joint.frame,joint.limits)
        testing.expectf(t,lim_ok && math.quat_angle(clamped,local[joint.bone].rotation)<1e-3,"joint %d exceeded 3-axis limits",joint.bone)
    }
    // Verify bone lengths stayed exact.
    for i in 1..<15 {
        p:=parents[i]
        rest_len:=linalg.length(rest_world[i].position-rest_world[p].position)
        got_len:=linalg.length(world[i].position-world[p].position)
        testing.expectf(t,abs(got_len-rest_len)<1e-4,"bone %d length %v != %v",i,got_len,rest_len)
    }

    // Exceeding MULTI_IK_BODIES capacity fails gracefully without panicking or allocating.
    N :: MULTI_IK_BODIES+2
    big_parents:[N]i32;big_names:[N]u64;big_rest,big_local,big_world:[N]math.Transform;big_links:[N]Pose_Link
    for i in 0..<N {big_parents[i]=i32(i-1);big_names[i]=u64(i+1);big_rest[i]={{0,.1,0} if i>0 else {},1,{1,1,1}}}
    big_local=big_rest
    big_h,_:=pose_hierarchy_prepare(big_parents[:],big_links[:])
    big_eff:=[1]Multi_IK_Effector{{bone=i32(N-1),position={1,1,0},rotation=1,position_weight=1}}
    big_res:[1]f32
    _,big_ok:=multi_ik({big_parents[:],big_names[:],big_rest[:]},big_h,big_local[:],big_world[:],nil,big_eff[:],MULTI_IK_DEFAULT,big_res[:])
    testing.expect(t,!big_ok,"chain exceeding MULTI_IK_BODIES must fail cleanly")
}
