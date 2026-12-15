package animation_editor

import "base:runtime"
import "core:slice"
import "core:strings"
import "mirai:asset"
import "mirai:core"
import "mirai:editor"
import "mirai:std/base"
import mm "mirai:std/math"
import anim "plugins:animation/runtime"

// The poses of the rigs of a world as they ended their last tick, for what
// watches them along ticks (the audit of the playtest plugin).
@(storage)
Rig_Poses :: struct {provider:editor.Rig_Provider}

RIG_POSES_DEFAULT :: Rig_Poses{provider={poses=rig_poses,clip=rig_clip}}

@(private)
rig_clip :: proc(s:^editor.Session,w:core.World_Ref,e:core.Entity) ->
    (library:base.Asset_Id,name:[asset.ANIMATION_NAME_CAPACITY]u8,ok:bool) {
    playback:=core.world_storage_of(w,anim.Playback)
    if playback==nil || s.app==nil || s.app.shared==nil {return}
    shared:=core.world_ref(s.app.shared,w.info,.Shared)
    sources:=core.world_storage_of(shared,anim.Source_Assets)
    return anim.animation_clip_identity(core.ref(playback),core.ref(sources),s.app,e)
}

// A socket can turn under a bone that stays fixed to its carrier. Walk through
// any socket proxies, stopping at the last carrier, not at a scene folder.
@(private)
rig_reference :: proc(w:core.World_Ref,e:core.Entity) -> (reference:core.Entity,placement:mm.Transform,socket:u64) {
    reference=e
    attachments:=core.world_table_of(w,anim.Bone_Attachment)
    parents:=core.world_table_of(w,core.Parent)
    at:=e
    for _ in 0..<core.HIERARCHY_DEPTH {
        if a,ok:=core.view(attachments,at);ok && a.ptr.enabled && a.ptr.rig!=core.NONE {
            if a.ptr.rig==at || a.ptr.rig==e {break}
            socket=base.hash_mix(socket,u64(a.ptr.rig))
            socket=base.hash_mix(socket,base.hash64(a.ptr.socket[:]))
            socket=base.hash_mix(socket,base.hash64(slice.bytes_from_ptr(&a.ptr.bone,size_of(a.ptr.bone))))
            at,reference=a.ptr.rig,a.ptr.rig
        } else if p,ok:=core.view(parents,at);ok && p.ptr.entity!=core.NONE {
            at=p.ptr.entity
        } else {break}
    }
    world:=editor.entity_world(w,e)
    if reference==e {return e,{rotation=1,scale=world.scale},socket}
    carrier:=editor.entity_world(w,reference)
    carrier.scale=1
    placement,_=mm.transform_relative(world,carrier)
    return
}

@(private)
rig_source :: proc(state:^anim.Playing,socket:u64) -> (source:u64,time:f32,cut:bool) {
    source=base.hash_mix(socket,base.hash64(slice.bytes_from_ptr(&state.asset,size_of(state.asset))))
    source=base.hash_mix(source,u64(state.clip)+1)
    time=state.time
    slots:=anim.stack_slots(state)
    if slots>0 && state.stack!=nil {
        cut=state.stack.blend.cuts!=0
        for &layer,i in state.stack.layers[:slots] {
            if !(layer.weight>0) {continue}
            source=base.hash_mix(source,u64(i+1))
            source=base.hash_mix(source,layer.clip)
            source=base.hash_mix(source,u64(layer.space))
            if layer.space!=0 {
                time=layer.time
                if layer.time<layer.from {cut=true}
            } else {
                time=layer.player.time
                if (layer.player.speed>=0 && layer.player.time<layer.from) || (layer.player.speed<0 && layer.player.time>layer.from) {cut=true}
            }
        }
    }
    return
}

@(private)
rig_pose_pending :: proc "contextless" (playback:^anim.Playback,animations:^core.Table(anim.Animation),state:^anim.Playing) -> bool {
    at:=state
    for _ in 0..<core.HIERARCHY_DEPTH {
        if at==nil {return false}
        if !at.pose_ready {return true}
        if at.asset=={} && animations!=nil {
            if a,ok:=core.view(animations,at.entity);ok && a.ptr.asset!={} {return true}
        }
        if at.leader==core.NONE || at.leader==at.entity {return false}
        if playback==nil {return false}
        index:=core.entity_index(at.leader)
        if index>=len(playback.rows) || playback.rows[index]==0 {return true}
        row:=int(playback.rows[index])-1
        if row<0 || row>=len(playback.states) {return true}
        at=&playback.states[row]
    }
    return false
}

@(private)
rig_poses :: proc(s:^editor.Session,w:core.World_Ref,out:^[dynamic]editor.Rig_Pose,allocator:runtime.Allocator) {
    playback:=core.world_storage_of(w,anim.Playback)
    if playback==nil {return}
    animations:=core.world_table_of(w,anim.Animation)
    cache:^anim.Skeleton_Assets
    if s.app!=nil && s.app.shared!=nil {cache=core.world_storage_of(core.world_ref(s.app.shared,s.info,.Shared),anim.Skeleton_Assets)}
    for &state in playback.states {
        if !state.pose_ready || state.skeleton=={} {continue}
        // Hold off while an authored animation source (or Pose_Source leader) is still
        // loading/compressing so the initial rest pose is not compared against the first
        // loaded clip pose as a snap.
        if rig_pose_pending(playback,animations,&state) {continue}
        pose,posed:=anim.pose_space(core.ref(playback),state.entity,context.temp_allocator)
        if !posed {continue}
        bones,bones_error:=make([][3]f32,len(pose),allocator)
        names,names_error:=make([]string,len(pose),allocator)
        if bones_error!=nil || names_error!=nil {return}
        for joint,i in pose {bones[i]=joint.position}
        sampled:[][3]f32
        if spose,sp_ok:=anim.pose_space(core.ref(playback),state.entity,context.temp_allocator,.Sampled);sp_ok && len(spose)==len(pose) {
            if sb,serr:=make([][3]f32,len(spose),allocator);serr==nil {
                for joint,i in spose {sb[i]=joint.position}
                sampled=sb
            }
        }
        content:=cache!=nil && s.app.assets!=nil?anim.skeleton_content(cache,s.app.assets,s.app.allocator,state.skeleton):nil
        if content!=nil {
            // A bone of the skeleton is at its index plus one.
            for &bone,i in content.bones[:min(len(content.bones),len(names)-1)] {names[i+1]=strings.clone(base.text_get(bone.name[:]),allocator)}
        }
        clip:=state.clip>=0 && state.duration>0 && !state.ended
        reference,placement,socket:=rig_reference(w,state.entity)
        source,time,cut:=rig_source(&state,socket)
        append(out,editor.Rig_Pose{
            entity=state.entity,reference=reference,placement=placement,
            playing=state.playing && state.speed!=0 && (clip || anim.stack_slots(&state)>0),
            bones=bones,sampled=sampled,names=names,source=source,time=time,cut=cut,
        })
    }
}
