package content

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import "mirai:asset"
import importer "mirai:cook/import"
import "mirai:cook/records"
import "mirai:core"
import "mirai:std/base"
import "mirai:std/geom"
import "mirai:store"

// A writer with the types alone, as a test makes one: no project.
@(private="file")
writer_test :: proc(w:^Writer,name:string) {
    w.name,w.started=name,time.now()
    asset.types_init(&w.types)
}

@(test)
a_mesh_buffer_is_written_as_a_mesh_with_the_colors_of_its_parts :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"content-mesh")
    w:Writer
    writer_test(&w,"content_test")
    defer asset.types_destroy(&w.types)
    m:geom.Mesh_Buffer
    geom.mesh_buffer_init(&m,context.temp_allocator)
    trunk:=[2]geom.Vec3{{0,0,0},{0,2,0}}
    geom.tube_build(&m,trunk[:],{0.2,0.1})
    geom.mesh_buffer_paint(&m,{0.4,0.2,0.1,1})
    geom.fan_build(&m,{0,2,0},5,{length=1,width=0.3,rise=0.2,droop=0.5,belly=0.3})
    path:=fmt.tprintf("%s/woods/palm.mesh",folder)
    made:=mesh(&w,path,&m)
    testing.expect(t,!w.failed && w.written==1)
    testing.expect_value(t,made,asset.content_id("content_test","mesh",path))
    data,error:=os.read_entire_file(path,context.temp_allocator)
    if !testing.expect_value(t,error,nil) {return}
    file:asset.Asset
    if !testing.expect_value(t,asset.asset_open(&file,data),asset.Error.None) {return}
    defer asset.asset_close(&file)
    view,viewed:=asset.mesh_view(&file,&w.types)
    if !testing.expect_value(t,viewed,asset.Error.None) {return}
    testing.expect(t,.Has_Colors in view.flags,"the paint of a part keeps the colors of its vertices")
    testing.expect(t,view.info.triangle_count>=cast(u32)(len(m.indices)/3),"the mesh keeps its triangles")

    // The same mesh again leaves its file as it is.
    w.started=time.now()
    mesh(&w,path,&m)
    testing.expect(t,!w.failed && w.written==1 && w.unchanged==1,"a file that holds its bytes is not written")

    // What is not a mesh says so and writes nothing.
    empty:geom.Mesh_Buffer
    geom.mesh_buffer_init(&empty,context.temp_allocator)
    other:=fmt.tprintf("%s/woods/none.mesh",folder)
    mesh(&w,other,&empty)
    testing.expect(t,w.failed && !os.exists(other))
}

// What the writer writes with the codecs of a project is the file the cook's
// repack writes of it, the same chunks compressed the same way: a mesh and a
// table of game data.
@(test)
what_the_writer_writes_is_what_the_repack_of_the_cook_writes :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    folder:=base.test_folder(t,"content-repack")
    w:Writer
    writer_test(&w,"content_test")
    defer asset.types_destroy(&w.types)
    w.types.codecs=.Compressed
    m:geom.Mesh_Buffer
    geom.mesh_buffer_init(&m)
    // Enough clusters that the tables of the mesh shrink when compressed.
    geom.icosphere_build(&m,1,5)
    path:=fmt.tprintf("%s/ball.mesh",folder)
    mesh(&w,path,&m)
    if !testing.expect(t,!w.failed) {return}
    e:records.Edit
    if !testing.expect_value(t,records.create({7,7},fmt.tprintf("%s/items.records",folder),"","Item",&e),"") {return}
    defer records.destroy(&e)
    column:asset.Records_Column
    base.text_set(column.name[:],"stack")
    column.kind=.Int
    if !testing.expect_value(t,records.column_add(&e,nil,column),"") {return}
    for name in ([]string{"sword","shield","potion"}) {
        row:=make([]u8,records.row_size(&e))
        copy(row,e.defaults)
        testing.expect(t,records.row_put(&e,records.id_of_name(name,e.ids[:]),name,row))
    }
    table,problem:=records.file_bytes(&e,&w.types)
    if !testing.expect_value(t,problem,"") {return}
    saved,_:=os.read_entire_file(path,context.temp_allocator)
    for bytes,what in ([2][]u8{saved,table}) {
        repacked,error:=asset.document_repack(bytes,.Fast,.Compressed)
        testing.expect_value(t,error,asset.Error.None)
        testing.expectf(t,string(bytes)==string(repacked),"%s: the writer and a repack write other bytes (%d and %d)",what==0?"mesh":"records",len(bytes),len(repacked))
    }
}

// A transform goes to the document of a scene as the keys of its entity, its
// rotation whole.
@(test)
a_transform_is_written_as_the_keys_of_its_entity :: proc(t:^testing.T) {
    testing.expect_value(t,transform(core.Transform{position={1,2.5,-3},rotation=quaternion(w=0.5,x=0.5,y=-0.5,z=0.5),scale={1,1,2}}),`"position":[1,2.5,-3],"rotation":[0.5,-0.5,0.5,0.5],"scale":[1,1,2]`)
}

// Images of one name in two folders, imported by a tool in one run: each is
// written as a texture of its own beside its source, and the registry of the
// tool lists both.
@(test)
a_tool_imports_images_of_one_name_in_two_folders_as_two_textures :: proc(t:^testing.T) {
    root:=base.test_folder(t,"content-import")
    if root=="" {return}
    w:Writer
    writer_test(&w,"content_test")
    defer asset.types_destroy(&w.types)
    w.root,w.assets_root=root,fmt.tprintf("%s/assets",root)
    os.make_directory_all(w.assets_root)
    asset.registry_init(&w.registry,w.assets_root)
    defer asset.registry_destroy(&w.registry)
    data,_:=os.read_entire_file(#directory+"/../../demo/assets/surfaces/bricks/bricks_color.png",context.temp_allocator)
    if !testing.expect(t,len(data)>0) {return}
    for folder in ([]string{"fx_a","fx_b"}) {
        path:=fmt.tprintf("%s/%s/spark.png",w.assets_root,folder)
        testing.expect(t,source_write(&w,path,data))
        report,imported:=import_source(&w,path)
        if !testing.expectf(t,imported,"%s imports",path) {return}
        importer.report_destroy(&report)
    }
    testing.expect(t,!w.failed)
    ids:[2]base.Asset_Id
    for path,i in ([]string{"fx_a/spark.tex","fx_b/spark.tex"}) {
        found,listed:=asset.registry_find_path(&w.registry,path)
        testing.expectf(t,listed && found.state==.Asset,"the registry of the tool lists %s",path)
        ids[i]=found.id
    }
    testing.expect(t,ids[0]!={} && ids[0]!=ids[1],"each is an asset of its own")
}

@(test)
typed_patches_preserve_other_rows_and_discard_failed_edits :: proc(t:^testing.T) {
    Patch_Value :: struct {weight:i32}
    root:=base.test_folder(t,"content-patch")
    if root=="" {return}
    w:Writer
    writer_test(&w,"content_test")
    defer asset.types_destroy(&w.types)
    asset.registry_init(&w.registry,root)
    defer asset.registry_destroy(&w.registry)
    tables:=[1]core.Table_Info{{name="Patch_Value",type=Patch_Value}}
    w.world.tables=tables[:]
    path:=fmt.tprintf("%s/room.scene",root)
    scene:asset.Scene
    id:=base.Asset_Id{3,1}
    if !testing.expect_value(t,asset.scene_init(&scene,&w.types,id),asset.Error.None) {return}
    defer asset.scene_destroy(&scene)
    for entity in ([2]base.Entity_Id{1,2}) {
        asset.scene_entity_add(&scene,entity,0,"Prop")
        if !testing.expect_value(t,scene_patch_set(&w,&scene,entity,Patch_Value{3}),asset.Error.None) {return}
    }
    if !testing.expect_value(t,asset.scene_save(&scene,path),asset.Error.None) {return}
    if !testing.expect_value(t,asset.registry_scan(&w.registry),asset.Error.None) {return}

    patch :: proc(w:^Writer,s:^asset.Scene,_:rawptr) -> asset.Error {
        value,found:=scene_patch_get(w,s,1,Patch_Value)
        if !found {return .Not_Found}
        value.weight=11
        asset.scene_entity_rename(s,1,"Heavy Prop") or_return
        return scene_patch_set(w,s,1,value)
    }
    testing.expect(t,scene_patch(&w,"assets/room.scene",patch))
    testing.expect(t,scene_patch(&w,"room.scene",patch))
    testing.expect_value(t,w.written,1)
    testing.expect_value(t,w.unchanged,1)
    before,_:=os.read_entire_file(path,context.temp_allocator)
    testing.expect(t,!scene_patch(&w,"room.scene",proc(w:^Writer,s:^asset.Scene,_:rawptr) -> asset.Error {
        scene_patch_set(w,s,1,Patch_Value{50}) or_return
        return .Invalid
    }))
    after,_:=os.read_entire_file(path,context.temp_allocator)
    testing.expect(t,string(before)==string(after))
    loaded:asset.Scene
    if !testing.expect_value(t,asset.scene_load(&loaded,&w.types,path),asset.Error.None) {return}
    defer asset.scene_destroy(&loaded)
    testing.expect_value(t,loaded.doc.id,id)
    testing.expect_value(t,asset.scene_entity(&loaded,0).name,"Heavy Prop")
    for entity in ([2]base.Entity_Id{1,2}) {
        value,found:=scene_patch_get(&w,&loaded,entity,Patch_Value)
        testing.expect(t,found)
        testing.expect_value(t,value.weight,i32(11 if entity==1 else 3))
    }
}
