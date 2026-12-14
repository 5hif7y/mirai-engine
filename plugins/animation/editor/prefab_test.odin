package animation_editor

import "core:fmt"
import "core:testing"
import "mirai:asset"
import "mirai:cook/prefab"
import render "mirai:engine/render"
import importer "mirai:cook/import"
import "mirai:cook/import/gltf"
import "mirai:core"
import "mirai:std/math"
import "mirai:std/base"
import anim "plugins:animation/runtime"

@(rodata,private="file")
GLTF:=[?]importer.Format{gltf.FORMAT}

@(private)
root_of :: proc(scene:^asset.Scene) -> base.Entity_Id {
    root,_:=asset.prefab_root(scene)
    return root
}

@(test)
imported_animation_prefab_preserves_targets_and_clip_asset :: proc(t:^testing.T) {
    model,error:=importer.import_model(#directory+"/../../../assets/fixtures/animation.gltf",GLTF[:])
    if !testing.expect_value(t,error.code,importer.Error_Code.None) {return}
    defer importer.model_destroy(&model)
    folder:=base.test_folder(t,"animation-prefab")
    if folder=="" {return}
    path:=fmt.tprintf("%s/animation-prefab.prefab",folder)
    types:asset.Types;asset.types_init(&types);defer asset.types_destroy(&types)
    animation_id:=base.Asset_Id{17,29}
    assets:=importer.Import_Report{animation_id=animation_id}
    report,write_error:=prefab.model_prefab(&model,&assets,&types,import_world(t),{1,2},"animated",path)
    testing.expect_value(t,write_error,prefab.Error.None)
    testing.expect_value(t,report.entities,3)
    scene:asset.Scene
    if !testing.expect_value(t,asset.scene_load(&scene,&types,path),asset.Error.None) {return}
    defer asset.scene_destroy(&scene)
    a,found:=asset.scene_get(&scene,root_of(&scene),"Animation",anim.Animation)
    testing.expect(t,found && a.asset==animation_id && a.playing && a.loop && a.speed==1 && a.weight==1)
    first_id:=prefab_child(&scene,root_of(&scene))
    first,found_first:=asset.scene_get(&scene,first_id,"Animation_Target",anim.Animation_Target)
    second,found_second:=asset.scene_get(&scene,prefab_child(&scene,first_id),"Animation_Target",anim.Animation_Target)
    testing.expect(t,found_first && found_second && base.text_get(first.path[:])==model.nodes[0].path && base.text_get(second.path[:])==model.nodes[1].path && first.path!=second.path)
}

@(test)
an_animated_source_root_keeps_a_separate_prefab_placement :: proc(t:^testing.T) {
    path_text:[asset.ANIMATION_INLINE_PATH+40]u8
    for &byte in path_text {byte='a'}
    long_path:=string(path_text[:])
    nodes:=[1]importer.Imported_Node{{name="animated root",path=long_path,parent=-1,
        mesh=-1,transform=math.TRANSFORM_IDENTITY,target=base.name_hash(long_path),visible=true}}
    nodes[0].transform.position={2,3,4}
    model:=importer.Imported_Model{nodes=nodes[:]}
    folder:=base.test_folder(t,"animation-placement")
    if folder=="" {return}
    path:=fmt.tprintf("%s/animation-placement.prefab",folder)
    types:asset.Types;asset.types_init(&types);defer asset.types_destroy(&types)
    assets:=importer.Import_Report{animation_id={1,3}}
    report,error:=prefab.model_prefab(&model,&assets,&types,import_world(t),{1,2},"placed",path)
    if !testing.expect_value(t,error,prefab.Error.None) {return}
    testing.expect_value(t,report.entities,2)
    scene:asset.Scene
    if !testing.expect_value(t,asset.scene_load(&scene,&types,path),asset.Error.None) {return}
    defer asset.scene_destroy(&scene)
    child_id:=prefab_child(&scene,root_of(&scene))
    _,animated:=asset.scene_get(&scene,root_of(&scene),"Animation",anim.Animation)
    _,targeted:=asset.scene_get(&scene,root_of(&scene),"Animation_Target",anim.Animation_Target)
    target,child_target:=asset.scene_get(&scene,child_id,"Animation_Target",anim.Animation_Target)
    path_row,has_path:=asset.scene_get(&scene,child_id,"Animation_Path",anim.Animation_Path)
    testing.expect(t,animated && !targeted && child_target && has_path)
    testing.expect_value(t,target.path_id,base.name_hash(long_path))
    testing.expect_value(t,base.text_get(path_row.text[:]),long_path)
    root,_:=asset.scene_get(&scene,root_of(&scene),"Transform",core.Transform)
    child,_:=asset.scene_get(&scene,child_id,"Transform",core.Transform)
    testing.expect_value(t,root.position,math.Vec3{})
    testing.expect_value(t,child.position,math.Vec3{2,3,4})
}

@(test)
a_skinned_source_without_clips_keeps_an_untargeted_placement_root :: proc(t:^testing.T) {
    model,import_error:=importer.import_model(#directory+"/../../../assets/fixtures/skeletal-analytic.gltf",GLTF[:])
    if !testing.expect_value(t,import_error.code,importer.Error_Code.None) {return}
    defer importer.model_destroy(&model)
    folder:=base.test_folder(t,"skin-placement")
    if folder=="" {return}
    path:=fmt.tprintf("%s/skin-placement.prefab",folder)
    types:asset.Types;asset.types_init(&types);defer asset.types_destroy(&types)
    mesh_ids:=[1]base.Asset_Id{{13,31}}
    skeleton_ids:=[1]base.Asset_Id{{17,37}}
    assets:=importer.Import_Report{mesh_ids=mesh_ids[:],skeleton_ids=skeleton_ids[:]}
    report,error:=prefab.model_prefab(&model,&assets,&types,import_world(t),{1,2},"placed",path)
    if !testing.expect_value(t,error,prefab.Error.None) {return}
    testing.expect_value(t,report.entities,1)
    scene:asset.Scene
    if !testing.expect_value(t,asset.scene_load(&scene,&types,path),asset.Error.None) {return}
    defer asset.scene_destroy(&scene)
    testing.expect(t,root_of(&scene)!=0)
    // The placement root is the rig: it shows the skinned mesh, whose node needs no entity of its own.
    _,root_targeted:=asset.scene_get(&scene,root_of(&scene),"Animation_Target",anim.Animation_Target)
    shown,has_mesh:=asset.scene_get(&scene,root_of(&scene),"Mesh_Renderer",render.Mesh_Renderer)
    child_found:=prefab_child(&scene,root_of(&scene))!=0
    testing.expect(t,!root_targeted && has_mesh && shown.mesh==mesh_ids[0] && !child_found)
}

@(private)
prefab_child :: proc(scene:^asset.Scene,parent:base.Entity_Id,name:="") -> base.Entity_Id {
    for i in 0..<asset.scene_entity_count(scene) {
        row:=asset.scene_entity(scene,i)
        if row.parent==parent && (name=="" || row.name==name) {return row.id}
    }
    return 0
}

@(private)
@(test_world,editor="Prefab_Editor")
Prefab_World :: struct {
    using world:Test_World,
    ids:core.Table(core.Id),
    names:core.Table(core.Name),
    parents:core.Table(core.Parent),
    hierarchy:core.Hierarchy,
    disabled:core.Table(core.Disabled),
    transforms:core.Table(core.Transform),
    meshes:core.Table(render.Mesh_Renderer),
    hidden:core.Table(render.Hidden),
    animations:core.Table(anim.Animation),
    paths:core.Table(anim.Animation_Path),
    targets:core.Table(anim.Animation_Target),
    poses:core.Table(anim.Pose_Source),
    attachments:core.Table(anim.Bone_Attachment),
    morphs:core.Table(anim.Morph_Weights),
}

@(private)
Prefab_Editor :: struct {decorator:Animation_Prefab}

@(private)
import_world :: proc(t:^testing.T) -> ^core.World_Info {
    info:=new(core.World_Info,context.temp_allocator)
    ok:bool
    info^,ok=test_info(t,Prefab_World,context.temp_allocator)
    return info if ok else nil
}

@(test)
reordered_skinned_nodes_keep_the_rig_mesh_pose_source_and_socket :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"prefab-rig")
    if folder=="" {return}
    path:=fmt.tprintf("%s/rig.prefab",folder)
    types:asset.Types;asset.types_init(&types);defer asset.types_destroy(&types)
    rig:=base.name_hash("Rig")
    model:=importer.Imported_Model{
        skeletons={{name="Rig",bones={{target=rig,parent=-1}}}},
        meshes={{skin={{}}},{skin={{}}}},
        nodes={
            {name="Rig",path="Rig",target=rig,parent=-1,mesh=-1,transform=math.TRANSFORM_IDENTITY},
            {name="Bag",path="Rig/Bag",parent=0,mesh=-1,transform=math.TRANSFORM_IDENTITY,visible=true},
            {name="Body",path="Body",parent=-1,mesh=0,transform=math.TRANSFORM_IDENTITY,visible=true},
            {name="Coat",path="Coat",parent=-1,mesh=1,transform=math.TRANSFORM_IDENTITY,visible=true},
        },
    }
    assets:=importer.Import_Report{mesh_ids={{3,4},{5,6}},skeleton_ids={{7,8}}}
    world:=import_world(t)
    first_mesh:base.Asset_Id
    first_follower:base.Entity_Id
    for pass in 0..<2 {
        if pass==1 {model.nodes[2],model.nodes[3]=model.nodes[3],model.nodes[2]}
        _,err:=prefab.model_prefab(&model,&assets,&types,world,{1,2},"Placed",path)
        if !testing.expect_value(t,err,prefab.Error.None) {return}
        scene:asset.Scene
        if !testing.expect_value(t,asset.scene_load(&scene,&types,path),asset.Error.None) {return}
        defer asset.scene_destroy(&scene)
        root:=root_of(&scene)
        mesh,shown:=asset.scene_get(&scene,root,"Mesh_Renderer",render.Mesh_Renderer)
        testing.expect(t,shown && (mesh.mesh==assets.mesh_ids[0] || mesh.mesh==assets.mesh_ids[1]))
        follower:=prefab_child(&scene,root,"Coat" if mesh.mesh==assets.mesh_ids[0] else "Body")
        pose,posed:=asset.scene_get(&scene,follower,"Pose_Source",anim.Pose_Source)
        testing.expect(t,posed && pose.rig==core.Entity(root))
        bag:=prefab_child(&scene,root,"Bag")
        socket,attached:=asset.scene_get(&scene,bag,"Bone_Attachment",anim.Bone_Attachment)
        testing.expect(t,attached && socket.enabled && socket.rig==core.Entity(root))
        testing.expect_value(t,base.text_get(socket.socket[:]),fmt.tprintf("bone.%016x",rig))
        if pass==0 {first_mesh,first_follower=mesh.mesh,follower}
        testing.expect(t,mesh.mesh==first_mesh && follower==first_follower)
    }
}
