package prefab

import "core:fmt"
import "core:os"
import "core:testing"
import "mirai:asset"
import importer "mirai:cook/import"
import "mirai:core"
import "mirai:std/base"
import mm "mirai:std/math"

@(private)
entity_of :: proc(scene:^asset.Scene,name:string) -> base.Entity_Id {
    for i in 0..<asset.scene_entity_count(scene) {
        if record:=asset.scene_entity(scene,i);record.name==name {return record.id}
    }
    return 0
}

@(test)
reordering_imported_nodes_preserves_every_id_and_the_overridden_child :: proc(t:^testing.T) {
    model,error:=importer.import_model(#directory+"/../../assets/fixtures/hierarchy.glb",FORMATS[:])
    if !testing.expect_value(t,error.code,importer.Error_Code.None) {return}
    defer importer.model_destroy(&model)
    if !testing.expect(t,len(model.nodes)==3 && model.nodes[1].parent==0) {return}
    folder:=base.test_folder(t,"prefab-reorder")
    if folder=="" {return}
    path:=fmt.tprintf("%s/model.prefab",folder)
    types:asset.Types;asset.types_init(&types);defer asset.types_destroy(&types)
    assets:=importer.Import_Report{mesh_ids={{3,4}}}
    world:=import_world(t)
    _,wrong:=model_prefab(&model,&assets,&types,world,{1,2},"Model",fmt.tprintf("%s/model.scene",folder))
    testing.expect_value(t,wrong,Error.Write)
    before,after,placed:asset.Scene
    for scene in ([]^asset.Scene{&before,&after}) {
        if scene==&after {
            // Move the other root ahead of Parent and its child.
            a,b,c:=model.nodes[0],model.nodes[1],model.nodes[2]
            model.nodes[0],model.nodes[1],model.nodes[2]=c,a,b
            model.nodes[2].parent=1
        }
        _,written:=model_prefab(&model,&assets,&types,world,{1,2},"Model",path)
        if !testing.expect_value(t,written,Error.None) {return}
        if !testing.expect_value(t,asset.scene_load(scene,&types,path),asset.Error.None) {return}
        testing.expect_value(t,scene.doc.kind,asset.KIND_PREFAB)
    }
    defer asset.scene_destroy(&before)
    defer asset.scene_destroy(&after)
    testing.expect_value(t,asset.scene_entity_count(&after),4)
    for name in ([]string{"Model","Parent","Child","Instance"}) {
        id:=entity_of(&before,name)
        testing.expectf(t,id!=0 && id==entity_of(&after,name),"%s keeps its ID",name)
    }
    if !testing.expect_value(t,asset.scene_init(&placed,&types,{5,6}),asset.Error.None) {return}
    defer asset.scene_destroy(&placed)
    root,instantiated:=asset.scene_instantiate(&placed,&before,{1,2},0)
    if !testing.expect_value(t,instantiated,asset.Error.None) {return}
    child:=entity_of(&placed,"Child")
    transform:=core.TRANSFORM_IDENTITY
    transform.position={7,8,9}
    testing.expect_value(t,asset.scene_set(&placed,child,"Transform",&transform),asset.Error.None)
    hash:=base.name_hash("Transform")
    testing.expect_value(t,asset.scene_override_add(&placed,child,hash,"position"),asset.Error.None)
    testing.expect_value(t,asset.scene_instance_update(&placed,root,&after),asset.Error.None)
    updated,found:=asset.scene_get(&placed,child,"Transform",core.Transform)
    testing.expect(t,found && updated.position==transform.position && entity_of(&placed,"Child")==child)
    testing.expect(t,asset.scene_overridden(&placed,child,hash,"position"))
    row,ok:=asset.scene_entity_find(&placed,child)
    testing.expect(t,ok && asset.scene_entity(&placed,row).parent==entity_of(&placed,"Parent"))
}

@(test)
sibling_ordinals_are_local_to_each_full_path :: proc(t:^testing.T) {
    nodes:=[?]importer.Imported_Node{
        {name="A",parent=-1},{name="B",parent=0},{name="Else",parent=0},
        {name="B",parent=0},{name="A/B",parent=-1},{name="B",parent=2},
        {name="B#1",parent=0},{name="Leaf",parent=1},{name="Leaf",parent=3},
    }
    first,_,err:=node_ids(nodes[:])
    if !testing.expect_value(t,err,Error.None) {return}
    for id,i in first {
        testing.expect(t,id!=0)
        for other in first[:i] {testing.expect(t,id!=other)}
    }
    nodes[1],nodes[2]=nodes[2],nodes[1]
    nodes[5].parent,nodes[7].parent=1,2
    second,_,again:=node_ids(nodes[:])
    if !testing.expect_value(t,again,Error.None) {return}
    for i,j in ([9]int{0,2,1,3,4,5,6,7,8}) {testing.expect_value(t,second[j],first[i])}
    nodes[0].parent=0
    _,_,malformed:=node_ids(nodes[:])
    testing.expect_value(t,malformed,Error.Invalid_Hierarchy)
}

@(test)
prefab_decorators_come_from_the_library_and_missing_hooks_fail_before_save :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"prefab-decorators")
    if folder=="" {return}
    path:=fmt.tprintf("%s/model.prefab",folder)
    types:asset.Types;asset.types_init(&types);defer asset.types_destroy(&types)
    model:=importer.Imported_Model{
        nodes={{name="Head",path="Head",mesh=0,parent=-1,visible=true,transform=mm.TRANSFORM_IDENTITY}},
        meshes={{}},
    }
    assets:=importer.Import_Report{mesh_ids={{3,4}},animation_id={5,6}}
    _,missing:=model_prefab(&model,&assets,&types,import_world(t,false),{1,2},"Model",path)
    testing.expect_value(t,missing,Error.Missing_Animation_Decorator)
    world:=import_world(t)
    model.meshes[0].collision.colliders={{kind=.Box}}
    _,physics:=model_prefab(&model,&assets,&types,world,{1,2},"Model",path)
    testing.expect_value(t,physics,Error.Missing_Physics_Decorator)
    testing.expect(t,!os.is_file(path))
    model.meshes[0].collision.colliders=nil
    _,written:=model_prefab(&model,&assets,&types,world,{1,2},"Model",path)
    if !testing.expect_value(t,written,Error.None) {return}
    scene:asset.Scene
    if !testing.expect_value(t,asset.scene_load(&scene,&types,path),asset.Error.None) {return}
    defer asset.scene_destroy(&scene)
    playback,found:=asset.scene_get(&scene,entity_of(&scene,"Model"),"Animation",Game_Animation)
    testing.expect(t,found && playback.asset==assets.animation_id)
    head:=entity_of(&scene,"Head")
    target,bound:=asset.scene_get(&scene,head,"Animation_Target",Game_Animation_Target)
    testing.expect(t,bound && target.path_id==base.name_hash("Head"))
}
