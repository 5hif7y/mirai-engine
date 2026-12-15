package prefab

import "mirai:asset"
import "mirai:host"
import importer "mirai:cook/import"
import "mirai:core"
import "mirai:std/base"

// An Editor provider. Each hook has one owner in the project's library.
Prefab_Decorator :: struct {
    collider:proc(scene:^asset.Scene,entity:base.Entity_Id) -> asset.Error,
    animation:proc(scene:^asset.Scene,source:^Prefab_Animation) -> asset.Error,
}

Prefab_Animation :: struct {
    info:^core.World_Info,
    model:^importer.Imported_Model,
    clip:base.Asset_Id,
    root:base.Entity_Id,
    rigs:[]base.Entity_Id, // by skeleton
    entities:[]base.Entity_Id, // by node, zero for bones without an entity
    bone_rig:[]int, // by node, -1 outside a skeleton
    shown_by_rig:[]bool, // the node's mesh is on the rig itself
}

@(private)
decorators :: proc(info:^core.World_Info) -> (hooks:Prefab_Decorator,error:Error) {
    for &storage in info.storages {
        if !host.provider_is(&storage,.Editor,Prefab_Decorator) {continue}
        provider:Prefab_Decorator
        storage.default(&provider)
        if provider.collider!=nil {
            if hooks.collider!=nil {return {},.Duplicate_Decorator}
            hooks.collider=provider.collider
        }
        if provider.animation!=nil {
            if hooks.animation!=nil {return {},.Duplicate_Decorator}
            hooks.animation=provider.animation
        }
    }
    return
}
