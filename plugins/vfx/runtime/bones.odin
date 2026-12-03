package vfx

import "core:math/linalg"
import "mirai:asset"
import "mirai:core"
import erender "mirai:engine/render"
import "mirai:host"
import "mirai:std/base"
import mm "mirai:std/math"

// The skeletons a Vfx program reads (`//! resource name bones`): consumed
// directly from the renderer's persistent GPU skin_joints buffer via
// erender.skin_bones_range and erender.pass_skin_bones_bind (no CPU pose copy
// or per-frame upload). A small compute pass (particle_bones.comp.slang)
// transforms each referenced pose's Skin_Joint slice into world-space Gpu_Bone
// rows inside particle_world_bytes once per frame.

// shaders/particles.slang PARTICLE_BONE_BYTES: a bone in particle_world_bytes.
Gpu_Bone :: struct {
    position:[3]f32, parent:u32, // place relative to the origin of the renderer; max(u32): a root
    rotation:[4]f32,             // unit quaternion (xyzw)
    scale:[3]f32,    pad0:u32,   // signed scale
    velocity:[3]f32, pad1:u32,   // m/s
    angular:[3]f32,  pad2:u32,   // rad/s about each axis of the world
}
#assert(size_of(Gpu_Bone)==80)

// Static per-mesh bind pose (inverse of inverse_bind) and joint parent index,
// cached once per rigged .mesh asset and uploaded only for meshes with
// non-identity bind poses or parent links.
Gpu_Bone_Bind :: struct {
    bind:[3][4]f32,
    parent:u32,
    pad:[3]u32,
}
#assert(size_of(Gpu_Bone_Bind)==64)

// shaders/particle_bones.comp.slang Bone_Job: one unique skinned pose to unpack
// from the renderer's persistent skin_joints buffer into particle_world_bytes.
Gpu_Bone_Job :: struct {
    joint_first:u32,
    joint_count:u32,
    out_at:u32,       // byte offset in particle_world_bytes
    bind_at:u32,      // byte offset in particle_frame, or max(u32) for identity bind + root parents
    world:[3][4]f32,
    previous:[3][4]f32,
    start_bone:u32,
    dt_bits:u32,
    pad:[2]u32,
}
#assert(size_of(Gpu_Bone_Job)==128)

// Cached static bind poses and parents for one rigged mesh asset.
@(private)
Rig_Meta :: struct {
    binds:[]Gpu_Bone_Bind, // nil when identity binds and no parents
}

// One unique skinned pose referenced by bones resources in this frame.
@(private)
Bone_Source :: struct {
    entity:core.Entity,
    pose:erender.Pose_Handle,
    joint_first,joint_count:u32,
    out_first:u32, // first Gpu_Bone index from bones_base(sync)
    bind_at:u32,   // byte offset in particle_frame (max(u32) when identity)
    binds:[]Gpu_Bone_Bind, // non-owning slice into sync.rig_metas; nil when identity + roots
    transform,previous:mm.Mat4,
}

@(private)
rig_metas_clear :: proc(metas:^map[base.Asset_Id]Rig_Meta) {
    for _,meta in metas^ {delete(meta.binds,metas.allocator)}
    clear(metas)
}

@(private)
rig_metas_free :: proc(metas:^map[base.Asset_Id]Rig_Meta) {
    rig_metas_clear(metas)
    delete(metas^)
    metas^={}
}

@(private)
rig_meta_get :: proc(sync:^Particle_Sync,assets:^host.Assets,mesh_id:base.Asset_Id) -> []Gpu_Bone_Bind {
    if assets==nil || mesh_id=={} {return nil}
    if meta,found:=sync.rig_metas[mesh_id];found {return meta.binds}
    // Its place in the map first: its binds live where the map does, whoever asks for them.
    if _,err:=map_insert(&sync.rig_metas,mesh_id,Rig_Meta{});err!=nil {return nil}
    meta:Rig_Meta
    file:asset.Asset
    if host.assets_file(assets,mesh_id,asset.KIND_MESH,&file)==.None {
        defer asset.asset_close(&file)
        if view,err:=asset.mesh_view(&file,&assets.types);err==.None && len(view.joints)>0 {
            binds,alloc_err:=make([]Gpu_Bone_Bind,len(view.joints),sync.rig_metas.allocator)
            if alloc_err==nil {
                // Map skeleton node index -> joint index so each joint gets its parent joint.
                node_to_joint:map[u32]u32
                node_to_joint.allocator=context.temp_allocator
                for j,ji in view.joints {node_to_joint[j.node]=u32(ji)}
                skel_parents:[]i32
                skel_file:asset.Asset
                skel_open:=false
                if view.info!=nil && view.info.skeleton!={} && host.assets_file(assets,view.info.skeleton,asset.KIND_SKELETON,&skel_file)==.None {
                    skel_open=true
                    if sv,serr:=asset.skeleton_view(&skel_file,&assets.types);serr==.None {
                        if ps,perr:=make([]i32,len(sv.bones),context.temp_allocator);perr==nil {
                            for &b,bi in sv.bones {ps[bi]=b.parent}
                            skel_parents=ps
                        }
                    }
                }
                defer if skel_open {asset.asset_close(&skel_file)}
                identity:=mm.mat4_rows(mm.MAT4_IDENTITY)
                non_trivial:=false
                for j,ji in view.joints {
                    bind_rows:=identity
                    if abs(linalg.determinant(j.inverse_bind))>=1e-12 {
                        bind_rows=mm.mat4_rows(linalg.inverse(j.inverse_bind))
                    }
                    parent:=max(u32)
                    if int(j.node)<len(skel_parents) {
                        for p:=skel_parents[j.node];p>=0 && int(p)<len(skel_parents);p=skel_parents[p] {
                            if pj,ok:=node_to_joint[u32(p)];ok {parent=pj;break}
                        }
                    }
                    binds[ji]={bind=bind_rows,parent=parent}
                    if parent!=max(u32) || bind_rows!=identity {non_trivial=true}
                }
                if non_trivial {meta.binds=binds} else {delete(binds,sync.rig_metas.allocator)}
            }
        }
    }
    if meta.binds!=nil {sync.rig_metas[mesh_id]=meta}
    return meta.binds
}

// Registers a skinned Pose_Handle's GPU bone slice (erender.skin_bones_range)
// for this frame's particle_bones pass, deduplicated per pose.
bones_resource_of_pose :: proc(sync:^Particle_Sync,renderer:^erender.Renderer,e:core.Entity,pose:erender.Pose_Handle,transform,previous:mm.Mat4,binds:[]Gpu_Bone_Bind=nil) -> (resource:Resource_Desc) {
    if pose==0 {return}
    for known in sync.bone_sources {
        if known.pose==pose && known.entity==e {
            erender.pose_mark_external_read(renderer,pose)
            return {kind=.Bones,first=known.out_first,count=known.joint_count,transform=known.transform,previous=known.previous}
        }
    }
    joint_first,joint_count,ok:=erender.skin_bones_range(renderer,pose)
    if !ok || joint_count==0 {return}
    erender.pose_mark_external_read(renderer,pose)
    out_first:=sync.bones_used
    valid_binds:=binds if len(binds)==int(joint_count) else nil
    if _,err:=append(&sync.bone_sources,Bone_Source{
        entity=e,pose=pose,
        joint_first=joint_first,joint_count=joint_count,out_first=out_first,
        bind_at=max(u32),binds=valid_binds,transform=transform,previous=previous,
    });err!=nil {return}
    sync.bones_used+=joint_count
    if sync.bones_used>sync.bones_capacity {
        cap:=max(sync.bones_capacity,u32(64))
        for cap<sync.bones_used {cap*=2}
        sync.bones_capacity=cap
    }
    return {kind=.Bones,first=out_first,count=joint_count,transform=transform,previous=previous}
}

// Resolves an entity's skinned Pose_Handle and registers its persistent GPU bone
// slice for this frame. Returns kind None when the entity has no skinned pose.
@(private)
bones_resource :: proc(sync:^Particle_Sync,extras:[]erender.Instance_Desc,drawn:^erender.Render_Sync,meshes:^core.Table(erender.Mesh_Renderer,$A),id:core.World_Id,assets:^host.Assets,renderer:^erender.Renderer,e:core.Entity,previous:mm.Mat4,has_previous:bool) -> (resource:Resource_Desc) {
    _,pose,transform,ok:=entity_drawn_pose(sync,extras,drawn,id,renderer,e)
    if !ok || pose==0 {return}
    binds:[]Gpu_Bone_Bind
    if meshes!=nil {
        if mr,has:=core.get(meshes,e);has && mr.mesh!={} {binds=rig_meta_get(sync,assets,mr.mesh)}
    }
    prev:=previous if has_previous else transform
    return bones_resource_of_pose(sync,renderer,e,pose,transform,prev,binds)
}

@(private)
bones_base :: proc "contextless" (sync:^Particle_Sync) -> u32 {
    return (grids_base(sync)+sync.grids.bytes+15)&~u32(15)
}
