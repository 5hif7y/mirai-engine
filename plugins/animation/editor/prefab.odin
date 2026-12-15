package animation_editor

import "core:fmt"
import "mirai:asset"
import "mirai:cook/prefab"
import "mirai:core"
import "mirai:std/base"
import mm "mirai:std/math"
import anim "plugins:animation/runtime"

@(storage)
Animation_Prefab :: struct {provider:prefab.Prefab_Decorator}
ANIMATION_PREFAB_DEFAULT :: Animation_Prefab{provider={animation=prefab_animation}}

@(private)
prefab_animation :: proc(scene:^asset.Scene,source:^prefab.Prefab_Animation) -> asset.Error {
    model:=source.model
    _,targets:=core.world_table(core.world_ref(nil,source.info),anim.Animation_Target)
    for node,i in model.nodes {
        id:=source.entities[i]
        if id==0 {continue}
        target:=node.path!="" && source.bone_rig[i]<0 && !source.shown_by_rig[i]
        if target {
            if targets==nil {return .Invalid}
            value:anim.Animation_Target
            if len(node.path)<len(value.path) {base.text_set(value.path[:],node.path)}
            else {
                path:anim.Animation_Path
                if !base.text_set(path.text[:],node.path) {return .Invalid}
                value.path_id=base.name_hash(node.path)
                asset.scene_set(scene,id,"Animation_Path",&path) or_return
            }
            asset.scene_set(scene,id,targets.name,&value) or_return
        }
        if node.mesh>=0 {
            mesh:=&model.meshes[node.mesh]
            if len(mesh.morphs)>0 {
                weights:anim.Morph_Weights
                if !target && !base.text_set(weights.path[:],node.path) {return .Invalid}
                for weight,m in node.morph_weights {
                    if m>=len(mesh.morphs) || weight==mesh.morphs[m].weight {continue}
                    name:=base.text_get(mesh.morphs[m].name[:])
                    if !anim.morph_weight_set(&weights,name,weight,.Default) {return .Invalid}
                }
                if weights.names[0]!=0 || weights.path[0]!=0 {
                    asset.scene_set(scene,id,"Morph_Weights",&weights) or_return
                }
            }
            if len(mesh.skin)>0 {
                if !source.shown_by_rig[i] {
                    pose:=anim.Pose_Source{rig=core.Entity(source.rigs[mesh.skeleton])}
                    asset.scene_set(scene,id,"Pose_Source",&pose) or_return
                }
                continue
            }
        }
        attached:=i if source.bone_rig[i]>=0 else node.parent
        offset:=mm.TRANSFORM_IDENTITY if attached==i else node.transform
        for attached>=0 && source.bone_rig[attached]<0 {
            offset=mm.transform_compose(model.nodes[attached].transform,offset)
            attached=model.nodes[attached].parent
        }
        if attached>=0 {
            socket:=anim.BONE_ATTACHMENT_DEFAULT
            socket.rig=core.Entity(source.rigs[source.bone_rig[attached]])
            socket.offset=offset
            hash:=base.name_hash(model.nodes[attached].path)
            base.text_set(socket.socket[:],fmt.tprintf("bone.%016x",hash))
            asset.scene_set(scene,id,"Bone_Attachment",&socket) or_return
        }
    }
    if source.clip!={} {
        playback:=anim.ANIMATION_DEFAULT
        playback.asset=source.clip
        asset.scene_set(scene,source.root,"Animation",&playback) or_return
        if len(source.rigs)>1 {
            for rig in source.rigs {asset.scene_set(scene,rig,"Animation",&playback) or_return}
        }
    }
    return .None
}
