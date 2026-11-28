package mirai_anim

import "core:math/linalg"
import math "mirai:std/math"

Retarget_Bone :: struct {
    source:i32,
    rotation_offset:math.Quat,
    translation_basis:math.Quat,
    translation_scale:f32,
}

// Maximum number of 2-bone IK limbs tracked during load-time retargeting (2 legs + 2 arms).
RETARGET_IK_CHAINS :: 4

// Controls how the target pelvis translates relative to the source pelvis at load time.
Retarget_Pelvis_Settings :: struct {
    enabled:bool,
    scale_horizontal:f32,  // multiplier on horizontal pelvis displacement
    scale_vertical:f32,    // multiplier on vertical pelvis displacement
    blend_to_absolute:f32, // 0: scale by target/source rest pelvis height ratio, 1: raw source delta
}
RETARGET_PELVIS_DEFAULT :: Retarget_Pelvis_Settings{
    enabled=true,
    scale_horizontal=1,
    scale_vertical=1,
    blend_to_absolute=0,
}

// Preserves foot/limb ground contact and prevents floor penetration via 2-bone IK at load time.
Retarget_Floor_Settings :: struct {
    enabled:bool,
    weight:f32,                 // 0..1 strength of floor height preservation
    falloff_start:f32,          // meters above source rest floor height with full constraint
    falloff_distance:f32,       // meters past falloff_start over which weight fades to 0
    maintain_height_offset:f32, // 0..1 share of target/source rest height offset kept at floor
    prevent_penetration:bool,   // lifts target end and toe so neither drops below target rest floor
    reach:Chain_Reach,          // optional soft reach/stretch passed to 2-bone IK
}
RETARGET_FLOOR_DEFAULT :: Retarget_Floor_Settings{
    enabled=true,
    weight=1,
    falloff_start=0.02,
    falloff_distance=0.15,
    maintain_height_offset=1,
    prevent_penetration=true,
    reach={soft_distance=0.02},
}

// Load-time retargeting options for pelvis scaling and 2-bone IK limb contact/floor preservation.
Retarget_Options :: struct {
    pelvis:Retarget_Pelvis_Settings,
    floor:Retarget_Floor_Settings,
    contact_weight:f32, // 0..1 blend limb end toward proportionally scaled source pelvis-relative position
}
RETARGET_OPTIONS_DEFAULT :: Retarget_Options{
    pelvis=RETARGET_PELVIS_DEFAULT,
    floor=RETARGET_FLOOR_DEFAULT,
}

// Precomputed 2-bone limb chain for load-time IK contact and floor preservation.
Retarget_IK_Chain :: struct {
    source_end:i32,
    source_toe:i32,
    target_root:i32,
    target_joint:i32,
    target_end:i32,
    target_toe:i32,
    source_rest_height:f32,
    target_rest_height:f32,
    source_pelvis_offset:math.Vec3,
    target_pelvis_offset:math.Vec3,
    limb_scale:f32,
    is_leg:bool,
}

// Plain, fixed-capacity load-time retargeting plan prepared once per skeleton pair.
Retarget_Motion :: struct {
    options:Retarget_Options,
    source_up,target_up:math.Vec3,
    source_pelvis,target_pelvis:i32, // -1 when pelvis scaling is inactive
    source_pelvis_rest,target_pelvis_rest:math.Vec3,
    source_floor,target_floor:f32,
    height_ratio:f32,
    pelvis_basis:math.Quat,
    chain_count:int,
    chains:[RETARGET_IK_CHAINS]Retarget_IK_Chain,
}
RETARGET_MOTION_NONE :: Retarget_Motion{
    source_pelvis=-1,
    target_pelvis=-1,
    height_ratio=1,
    pelvis_basis=1,
}

retarget_prepare :: proc "contextless" (source,target:Skeleton,mapping:[]i32,source_world,target_world:[]math.Transform,out:[]Retarget_Bone) -> bool {
    if !skeleton_validate(source) || !skeleton_validate(target) || len(mapping)!=len(target.rest) || len(out)!=len(mapping) {return false}
    for bone in mapping {if bone< -1 || int(bone)>=len(source.rest) {return false}}
    if !pose_world(source.parents,source.rest,source_world) || !pose_world(target.parents,target.rest,target_world) {return false}
    for source_index,i in mapping {
        out[i]={source=source_index,rotation_offset=1,translation_basis=1,translation_scale=1}
        if source_index<0 {continue}
        out[i].rotation_offset=conj(source_world[source_index].rotation)*target_world[i].rotation
        source_parent,target_parent:=source.parents[source_index],target.parents[i]
        source_rotation:=source_world[source_parent].rotation if source_parent>=0 else math.Quat(1)
        target_rotation:=target_world[target_parent].rotation if target_parent>=0 else math.Quat(1)
        out[i].translation_basis=conj(target_rotation)*source_rotation
        source_length:=linalg.length(source.rest[source_index].position)
        target_length:=linalg.length(target.rest[i].position)
        if source_length>1e-6 {out[i].translation_scale=target_length/source_length}
    }
    return true
}

@(private="file")
retarget_options_valid :: proc "contextless" (o:Retarget_Options) -> bool {
    p,f:=o.pelvis,o.floor
    if !anim_finite(p.scale_horizontal) || p.scale_horizontal<0 || !anim_finite(p.scale_vertical) || p.scale_vertical<0 || !anim_finite(p.blend_to_absolute) || p.blend_to_absolute<0 || p.blend_to_absolute>1 {return false}
    if !anim_finite(f.weight) || f.weight<0 || f.weight>1 || !anim_finite(f.falloff_start) || f.falloff_start<0 || !anim_finite(f.falloff_distance) || f.falloff_distance<0 || !anim_finite(f.maintain_height_offset) || f.maintain_height_offset<0 || f.maintain_height_offset>1 {return false}
    if !anim_finite(f.reach.soft_distance) || f.reach.soft_distance<0 || !anim_finite(f.reach.max_stretch) || f.reach.max_stretch<0 {return false}
    if !anim_finite(o.contact_weight) || o.contact_weight<0 || o.contact_weight>1 {return false}
    return true
}

@(private="file")
retarget_body_floor :: proc "contextless" (map_:Body_Map,world:[]math.Transform,up:math.Vec3) -> f32 {
    floor:=max(f32)
    for part in ([4]Body_Part{.Foot_L,.Foot_R,.Toe_L,.Toe_R}) {
        if bone:=map_.bones[part];bone>=0 && int(bone)<len(world) {
            floor=min(floor,linalg.dot(world[bone].position,up))
        }
    }
    return floor if floor!=max(f32) else 0
}

// Prepares pelvis height scaling and 2-bone IK contact/floor chains once per skeleton pair at
// load time. source_world and target_world receive the rest poses in root space.
retarget_motion_prepare :: proc "contextless" (source,target:Skeleton,source_body,target_body:Body_Map,source_world,target_world:[]math.Transform,options:Retarget_Options=RETARGET_OPTIONS_DEFAULT) -> (motion:Retarget_Motion,ok:bool) {
    motion=RETARGET_MOTION_NONE
    if !skeleton_validate(source) || !skeleton_validate(target) || len(source_world)!=len(source.rest) || len(target_world)!=len(target.rest) {return}
    if !body_map_valid(source_body,len(source.rest)) || !body_map_valid(target_body,len(target.rest)) || !retarget_options_valid(options) {return}
    if !pose_world(source.parents,source.rest,source_world) || !pose_world(target.parents,target.rest,target_world) {return}

    source_up,src_up_ok:=anim_unit(source_body.up)
    if !src_up_ok {source_up={0,1,0}}
    target_up,tgt_up_ok:=anim_unit(target_body.up)
    if !tgt_up_ok {target_up={0,1,0}}

    motion.options=options
    motion.source_up=source_up
    motion.target_up=target_up
    motion.pelvis_basis=anim_between(source_up,target_up)
    motion.source_floor=retarget_body_floor(source_body,source_world,source_up)
    motion.target_floor=retarget_body_floor(target_body,target_world,target_up)

    sp,tp:=source_body.bones[.Pelvis],target_body.bones[.Pelvis]
    if sp>=0 && tp>=0 {
        src_p:=source_world[sp].position
        tgt_p:=target_world[tp].position
        src_h:=linalg.dot(src_p,source_up)-motion.source_floor
        tgt_h:=linalg.dot(tgt_p,target_up)-motion.target_floor
        if !anim_finite(src_h) || !anim_finite(tgt_h) {return}
        if options.pelvis.enabled {
            if src_h<=1e-4 || tgt_h<=1e-4 {return}
            motion.source_pelvis=sp
            motion.target_pelvis=tp
            motion.source_pelvis_rest=src_p
            motion.target_pelvis_rest=tgt_p
            motion.height_ratio=tgt_h/src_h
        } else if src_h>1e-4 && tgt_h>1e-4 {
            motion.source_pelvis=sp
            motion.target_pelvis=tp
            motion.source_pelvis_rest=src_p
            motion.target_pelvis_rest=tgt_p
            motion.height_ratio=tgt_h/src_h
        }
    }

    Limb_Spec :: struct {root,joint,end:Body_Part,toe:Maybe(Body_Part),is_leg:bool}
    specs:=[RETARGET_IK_CHAINS]Limb_Spec{
        {.Hip_L,.Knee_L,.Foot_L,.Toe_L,true},
        {.Hip_R,.Knee_R,.Foot_R,.Toe_R,true},
        {.Shoulder_L,.Elbow_L,.Hand_L,nil,false},
        {.Shoulder_R,.Elbow_R,.Hand_R,nil,false},
    }
    for spec in specs {
        if !spec.is_leg && options.contact_weight<=0 {continue}
        if spec.is_leg && !options.floor.enabled && options.contact_weight<=0 {continue}
        tr,tj,te:=target_body.bones[spec.root],target_body.bones[spec.joint],target_body.bones[spec.end]
        se:=source_body.bones[spec.end]
        if tr<0 || tj<0 || te<0 || se<0 {continue}
        if !body_is_ancestor(target.parents,tr,tj) || !body_is_ancestor(target.parents,tj,te) || tr==tj || tj==te {continue}
        tgt_len:=linalg.length(target_world[tj].position-target_world[tr].position)+linalg.length(target_world[te].position-target_world[tj].position)
        if !(tgt_len>1e-5) || !anim_finite(tgt_len) {continue}
        limb_scale:=motion.height_ratio
        sr,sj:=source_body.bones[spec.root],source_body.bones[spec.joint]
        if sr>=0 && sj>=0 {
            src_len:=linalg.length(source_world[sj].position-source_world[sr].position)+linalg.length(source_world[se].position-source_world[sj].position)
            if src_len>1e-5 && anim_finite(src_len) {limb_scale=tgt_len/src_len}
        }
        src_toe,tgt_toe:=i32(-1),i32(-1)
        if toe_part,has_toe:=spec.toe.?;has_toe {
            src_toe=source_body.bones[toe_part]
            if candidate:=target_body.bones[toe_part];candidate>=0 && body_is_ancestor(target.parents,te,candidate) && candidate!=te {tgt_toe=candidate}
        }
        src_rel,tgt_rel:math.Vec3
        if sp>=0 && tp>=0 {
            src_rel=source_world[se].position-source_world[sp].position
            tgt_rel=target_world[te].position-target_world[tp].position
        }
        motion.chains[motion.chain_count]={
            source_end=se,
            source_toe=src_toe,
            target_root=tr,
            target_joint=tj,
            target_end=te,
            target_toe=tgt_toe,
            source_rest_height=linalg.dot(source_world[se].position,source_up)-motion.source_floor,
            target_rest_height=linalg.dot(target_world[te].position,target_up)-motion.target_floor,
            source_pelvis_offset=src_rel,
            target_pelvis_offset=tgt_rel,
            limb_scale=limb_scale,
            is_leg=spec.is_leg,
        }
        motion.chain_count+=1
    }
    return motion,true
}

@(private="file")
retarget_motion_active :: #force_inline proc "contextless" (m:Retarget_Motion) -> bool {
    return (m.options.pelvis.enabled && m.source_pelvis>=0 && m.target_pelvis>=0) || m.chain_count>0
}

// Applies pelvis height scaling and 2-bone IK contact/floor preservation on top of an FK
// retargeted pose (baked once per clip frame at load time, zero per-tick runtime cost).
retarget_motion_apply :: proc "contextless" (target:Skeleton,motion:Retarget_Motion,source_world,local,target_world:[]math.Transform) -> bool {
    n:=len(target.rest)
    if !skeleton_validate(target) || len(local)!=n || len(target_world)!=n || !anim_pose_valid(source_world) || !retarget_options_valid(motion.options) {return false}
    if !retarget_motion_active(motion) {return true}
    if !anim_vec3_valid(motion.source_up) || !anim_vec3_valid(motion.target_up) || !anim_rotation_valid(motion.pelvis_basis) || !anim_finite(motion.height_ratio) || motion.height_ratio<=0 || !anim_finite(motion.source_floor) || !anim_finite(motion.target_floor) || motion.chain_count<0 || motion.chain_count>RETARGET_IK_CHAINS {return false}
    src_up,src_up_ok:=anim_unit(motion.source_up)
    tgt_up,tgt_up_ok:=anim_unit(motion.target_up)
    if !src_up_ok || !tgt_up_ok {return false}
    if !pose_world(target.parents,local,target_world) {return false}

    // 1. Pelvis height-ratio scaling (horizontal + vertical with optional blend to absolute delta).
    if motion.options.pelvis.enabled && motion.source_pelvis>=0 && motion.target_pelvis>=0 {
        if int(motion.source_pelvis)>=len(source_world) || int(motion.target_pelvis)>=n {return false}
        if !anim_vec3_valid(motion.source_pelvis_rest) || !anim_vec3_valid(motion.target_pelvis_rest) {return false}
        opts:=motion.options.pelvis
        src_delta:=source_world[motion.source_pelvis].position-motion.source_pelvis_rest
        delta_t:=math.quat_rotate(motion.pelvis_basis,src_delta)
        v_vec:=tgt_up*linalg.dot(delta_t,tgt_up)
        h_vec:=delta_t-v_vec
        scaled:=h_vec*(motion.height_ratio*opts.scale_horizontal)+v_vec*(motion.height_ratio*opts.scale_vertical)
        absolute:=h_vec*opts.scale_horizontal+v_vec*opts.scale_vertical
        desired:=motion.target_pelvis_rest+math.lerp(scaled,absolute,opts.blend_to_absolute)
        offset:=desired-target_world[motion.target_pelvis].position
        if linalg.length(offset)>1e-6 {
            parent:=target.parents[motion.target_pelvis]
            if parent>=0 {
                s:=target_world[parent].scale
                if abs(s.x)<=1e-6 || abs(s.y)<=1e-6 || abs(s.z)<=1e-6 {return false}
            }
            if !edit_move(target.parents,local,target_world,motion.target_pelvis,offset) {return false}
        }
    }

    // 2. 2-bone IK limb contact and floor preservation.
    floor_opts:=motion.options.floor
    for i in 0..<motion.chain_count {
        c:=motion.chains[i]
        if c.source_end<0 || int(c.source_end)>=len(source_world) || c.target_root<0 || int(c.target_root)>=n || c.target_joint<0 || int(c.target_joint)>=n || c.target_end<0 || int(c.target_end)>=n {return false}
        if c.target_toe>=0 && int(c.target_toe)>=n {return false}
        if !body_is_ancestor(target.parents,c.target_root,c.target_joint) || !body_is_ancestor(target.parents,c.target_joint,c.target_end) || c.target_root==c.target_joint || c.target_joint==c.target_end {return false}
        if !anim_finite(c.source_rest_height) || !anim_finite(c.target_rest_height) || !anim_finite(c.limb_scale) || c.limb_scale<=0 {return false}

        fk_pos:=target_world[c.target_end].position
        goal:=fk_pos
        need_ik:=false

        // Proportional contact goal relative to pelvis.
        if motion.options.contact_weight>0 && motion.source_pelvis>=0 && motion.target_pelvis>=0 && int(motion.source_pelvis)<len(source_world) && int(motion.target_pelvis)<n {
            src_rel:=source_world[c.source_end].position-source_world[motion.source_pelvis].position
            src_rel_delta:=src_rel-c.source_pelvis_offset
            contact_pos:=target_world[motion.target_pelvis].position+c.target_pelvis_offset+math.quat_rotate(motion.pelvis_basis,src_rel_delta)*c.limb_scale
            goal=math.lerp(goal,contact_pos,motion.options.contact_weight)
            need_ik=true
        }

        // Floor contact preservation and anti-penetration for legs.
        if c.is_leg && floor_opts.enabled && floor_opts.weight>0 {
            src_h:=linalg.dot(source_world[c.source_end].position,src_up)-motion.source_floor
            src_lift:=src_h-c.source_rest_height
            falloff_end:=floor_opts.falloff_start+floor_opts.falloff_distance
            if src_lift<falloff_end {
                falloff:=f32(1)
                if src_lift>floor_opts.falloff_start && floor_opts.falloff_distance>1e-6 {
                    falloff=1-(src_lift-floor_opts.falloff_start)/floor_opts.falloff_distance
                }
                w:=math.saturate(falloff)*floor_opts.weight
                if w>0 {
                    height_offset:=(c.target_rest_height-c.source_rest_height)*floor_opts.maintain_height_offset
                    desired_h:=src_h+height_offset
                    cur_h:=linalg.dot(goal,tgt_up)
                    goal+=tgt_up*((motion.target_floor+desired_h-cur_h)*w)
                    need_ik=true
                }
            }
            if floor_opts.prevent_penetration {
                cur_h:=linalg.dot(goal,tgt_up)
                if cur_h<motion.target_floor {
                    goal+=tgt_up*(motion.target_floor-cur_h)
                    need_ik=true
                }
                if c.target_toe>=0 {
                    toe_offset:=target_world[c.target_toe].position-fk_pos
                    toe_h:=linalg.dot(goal+toe_offset,tgt_up)
                    if toe_h<motion.target_floor {
                        goal+=tgt_up*(motion.target_floor-toe_h)
                        need_ik=true
                    }
                }
            }
        }

        if !need_ik || linalg.length(goal-fk_pos)<=1e-6 {continue}
        pole,pole_ok:=two_bone_pole_from_pose(target_world[c.target_root],target_world[c.target_joint],target_world[c.target_end],goal)
        if !pole_ok {return false}
        reach:=floor_opts.reach
        limb_len:=linalg.length(target_world[c.target_joint].position-target_world[c.target_root].position)+linalg.length(target_world[c.target_end].position-target_world[c.target_joint].position)
        if reach.soft_distance>=limb_len {reach.soft_distance=0}
        solved,ik_ok:=two_bone_ik(target_world[c.target_root],target_world[c.target_joint],target_world[c.target_end],goal,pole,1,reach)
        if !ik_ok {return false}
        end_rot:=target_world[c.target_end].rotation
        if !edit_set_rotation(target.parents,local,target_world,c.target_root,solved.root.rotation) {return false}
        if !edit_set_rotation(target.parents,local,target_world,c.target_joint,solved.joint.rotation) {return false}
        if !edit_set_rotation(target.parents,local,target_world,c.target_end,end_rot) {return false}
    }

    return anim_pose_valid(local)
}

retarget_pose :: proc "contextless" (source,target:Skeleton,profile:[]Retarget_Bone,source_local,source_world,target_world,out:[]math.Transform,motion:Retarget_Motion=RETARGET_MOTION_NONE) -> bool {
    if !skeleton_validate(source) || !skeleton_validate(target) || len(profile)!=len(target.rest) || len(out)!=len(target.rest) || len(target_world)!=len(target.rest) {return false}
    for bone in profile {
        if bone.source< -1 || int(bone.source)>=len(source.rest) || !anim_rotation_valid(bone.rotation_offset) || !anim_rotation_valid(bone.translation_basis) || !anim_finite(bone.translation_scale) {return false}
    }
    if !pose_world(source.parents,source_local,source_world) {return false}
    for binding,i in profile {
        local:=target.rest[i]
        parent:=target.parents[i]
        if binding.source>=0 {
            rotation:=source_world[binding.source].rotation*binding.rotation_offset
            local.rotation=linalg.normalize0(conj(target_world[parent].rotation)*rotation if parent>=0 else rotation)
            delta:=source_local[binding.source].position-source.rest[binding.source].position
            local.position+=math.quat_rotate(binding.translation_basis,delta)*binding.translation_scale
        }
        out[i]=local
        target_world[i]=math.transform_compose(target_world[parent],local) if parent>=0 else local
        if !anim_transform_valid(target_world[i]) {return false}
    }
    if retarget_motion_active(motion) {
        if !retarget_motion_apply(target,motion,source_world,out,target_world) {return false}
    }
    return true
}

// Pairs each bone of target with a bone of source, as a rig retargets the clips of another
// skeleton: by name, or by path where a name repeats (follow_prepare), else by the part of the
// body both maps mark, and the spine between pelvis and neck by its share of the chain; a source
// bone pairs once. mapping receives the source bone of each bone of target, -1 for none; the
// aliases are the hashes of the names of the bones, Skeleton.names those of their paths. Gives how
// many pair; ok is false for skeletons or bodies that are not valid, or without memory.
retarget_map :: proc(source,target:Skeleton,source_aliases,target_aliases:[]u64,source_body,target_body:Body_Map,mapping:[]i32,allocator:=context.temp_allocator) -> (paired:int,ok:bool) {
    n,m:=len(target.parents),len(source.parents)
    if len(mapping)!=n || len(target_aliases)!=n || len(source_aliases)!=m {return}
    if !body_map_valid(source_body,m) || !body_map_valid(target_body,n) {return}
    follow,e1:=make([]Follow_Bone,n,allocator);defer delete(follow,allocator)
    used,e2:=make([]bool,m,allocator);defer delete(used,allocator)
    target_spine,e3:=make([]i32,n,allocator);defer delete(target_spine,allocator)
    source_spine,e4:=make([]i32,m,allocator);defer delete(source_spine,allocator)
    if e1!=nil || e2!=nil || e3!=nil || e4!=nil {return}
    if _,followed:=follow_prepare(target,source,target_aliases,source_aliases,follow);!followed {return}
    for bone,i in follow {
        mapping[i]=bone.leader
        if bone.leader>=0 {used[bone.leader]=true;paired+=1}
    }
    take :: proc "contextless" (mapping:[]i32,used:[]bool,to,from:i32) -> bool {
        if to<0 || from<0 || mapping[to]>=0 || used[from] {return false}
        mapping[to]=from;used[from]=true
        return true
    }
    for part in Body_Part {if take(mapping,used,target_body.bones[part],source_body.bones[part]) {paired+=1}}
    to_count,to_spine:=body_spine(target.parents,target_body,target_spine)
    from_count,from_spine:=body_spine(source.parents,source_body,source_spine)
    if to_spine && from_spine && to_count>0 && from_count>0 {
        for bone,i in target_spine[:to_count] {
            if take(mapping,used,bone,source_spine[(i*from_count)/to_count]) {paired+=1}
        }
    }
    return paired,true
}
