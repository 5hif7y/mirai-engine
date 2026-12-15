package physics_editor

import "mirai:asset"
import "mirai:cook/prefab"
import "mirai:std/base"
import phys "plugins:physics/runtime"

@(storage)
Physics_Prefab :: struct {provider:prefab.Prefab_Decorator}
PHYSICS_PREFAB_DEFAULT :: Physics_Prefab{provider={collider=prefab_collider}}

@(private)
prefab_collider :: proc(scene:^asset.Scene,entity:base.Entity_Id) -> asset.Error {
    collider:=phys.COLLIDER_DEFAULT
    collider.kind=.Auto
    return asset.scene_set(scene,entity,"Collider",&collider)
}
