package prefab

import "core:testing"
import "mirai:asset"
import "mirai:core"
import render "mirai:engine/render"
import "mirai:std/base"

Game_Animation :: struct {asset:base.Asset_Id,event_threshold:f32}
GAME_ANIMATION_DEFAULT :: Game_Animation{event_threshold=.01}
Game_Animation_Target :: struct {path_id:u64}
// A table alone, without the physics decorator, cannot author collision.
Game_Collider :: struct {from_source:bool}

Import_Editor :: struct {decorator:Test_Decorator}
Test_Decorator :: struct {provider:Prefab_Decorator}
TEST_DECORATOR_DEFAULT :: Test_Decorator{provider={animation=test_animation}}

test_animation :: proc(scene:^asset.Scene,source:^Prefab_Animation) -> asset.Error {
    if source.clip!={} {
        playback:=GAME_ANIMATION_DEFAULT
        playback.asset=source.clip
        asset.scene_set(scene,source.root,"Animation",&playback) or_return
    }
    for id,i in source.entities {
        path:=source.model.nodes[i].path
        if id==0 || path=="" {continue}
        target:=Game_Animation_Target{path_id=base.name_hash(path)}
        asset.scene_set(scene,id,"Animation_Target",&target) or_return
    }
    return .None
}

@(test_world,editor="Import_Editor")
Import_World :: struct {
    using world:Test_World,
    ids:core.Table(core.Id),
    names:core.Table(core.Name),
    parents:core.Table(core.Parent),
    hierarchy:core.Hierarchy,
    disabled:core.Table(core.Disabled),
    transforms:core.Table(core.Transform),
    meshes:core.Table(render.Mesh_Renderer),
    hidden:core.Table(render.Hidden),
    suns:core.Table(render.Sun),
    points:core.Table(render.Point_Light),
    spots:core.Table(render.Spot_Light),
    rects:core.Table(render.Rect_Light),
    colliders:core.Table(Game_Collider) `mirai:"name=Collider"`,
    animations:core.Table(Game_Animation) `mirai:"name=Animation"`,
    targets:core.Table(Game_Animation_Target) `mirai:"name=Animation_Target"`,
}

// A project that imports static geometry without either plugin.
@(test_world)
Static_World :: struct {
    using world:Test_World,
    ids:core.Table(core.Id),
    names:core.Table(core.Name),
    parents:core.Table(core.Parent),
    hierarchy:core.Hierarchy,
    disabled:core.Table(core.Disabled),
    transforms:core.Table(core.Transform),
    meshes:core.Table(render.Mesh_Renderer),
    hidden:core.Table(render.Hidden),
}

// The World_Info of the game of a test import, in the temp allocator; nil,
// with the test failed, when it cannot be made.
import_world :: proc(t:^testing.T,animated:=true,loc:=#caller_location) -> ^core.World_Info {
    info:=new(core.World_Info,context.temp_allocator)
    ok:bool
    if animated {info^,ok=test_info(t,Import_World,context.temp_allocator,loc)} else {info^,ok=test_info(t,Static_World,context.temp_allocator,loc)}
    return info if ok else nil
}
