package importer

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "mirai:asset"
import cimage "mirai:cook/image"
import "mirai:cook/textures"
import "mirai:std/base"
import "mirai:std/jobs"
import mm "mirai:std/math"
import "mirai:store"

// What a plugin that imports a source whole writes with Outputs: the root and
// the parts are files of the folder of the outputs found again by kind and
// name, a part asked for twice is one, a part renamed in the source is
// another, a program goes to the shaders of the root and is listed only
// when its file changed, and a run that fails leaves the files as they were.
@(test)
the_outputs_of_a_source_are_its_files_found_again_by_kind_and_name :: proc(t:^testing.T) {
    root,assets,_:=test_assets(t,"outputs")
    if root=="" {return}
    source:=fmt.tprintf("%s/level.map",assets)
    bytes:="a level"
    PROGRAM :: "//! mirai surface stone\nnamespace stone {}\n"
    testing.expect(t,os.write_entire_file(source,bytes)==nil)
    Pass :: struct {scene,floor:base.Asset_Id,materials:[2]base.Asset_Id,warnings:int}
    pass :: proc(t:^testing.T,root,source,bytes:string,names:[]string,failed:=false,programs:=[]string{}) -> (p:Pass,ok:bool) {
        o:Outputs
        error:=outputs_begin(&o,source,"level",u64(len(bytes)),base.hash64(transmute([]u8)bytes),import_version(0),{root=root,documents=fmt.tprintf("%s/assets",root)},allocator=context.temp_allocator)
        if !testing.expectf(t,error.code==.None,"%s",error.message) {return}
        program,program_error:=output_program(&o,PROGRAM)
        repeated,repeat_error:=output_program(&o,PROGRAM)
        testing.expect(t,program_error.code==.None && repeat_error.code==.None && program==repeated && program=="stone")
        types:asset.Types;asset.types_init(&types,context.temp_allocator)
        scene_path:string
        p.scene,scene_path=output_root(&o,asset.KIND_SCENE,"level",".scene")
        scene_info:=output_info(&o,"level",0)
        doc:asset.Document
        asset.document_init(&doc,asset.KIND_SCENE,p.scene,context.temp_allocator)
        doc.kind_version=asset.SCENE_VERSION
        testing.expect_value(t,asset.import_put(&doc,&types,&scene_info),asset.Error.None)
        testing.expect_value(t,asset.document_save(&doc,scene_path),asset.Error.None)
        testing.expect_value(t,output_written(&o,p.scene,"level").code,Error_Code.None)
        floor_path:string
        p.floor,floor_path=output_part(&o,asset.KIND_TEXTURE,"Floor",0,".tex")
        ids,paths:=output_parts(&o,asset.KIND_MATERIAL,names,0,".mat",fmt.tprintf("%s/assets/level/materials",root))
        for id,at in ids {
            if at<len(p.materials) {p.materials[at]=id}
        }
        floor,again_path:=output_part(&o,asset.KIND_TEXTURE,"Floor",0,".tex")
        twice,_:=output_parts(&o,asset.KIND_MATERIAL,names,0,".mat",fmt.tprintf("%s/assets/level/materials",root))
        for id,at in ids {testing.expect(t,twice[at]==id,"a document asked for again is the same")}
        testing.expect(t,floor==p.floor && again_path==floor_path,"a part asked for again is the same")
        info:=output_info(&o,"Floor",0)
        testing.expect(t,base.text_get(info.source[:])=="level.map" && info.source_hash==base.hash64(transmute([]u8)bytes),"an output names the source by the name of its file")
        pixels:=[16]u8{1,2,3,255,4,5,6,255,7,8,9,255,10,11,12,255}
        testing.expect_value(t,asset.texture_save(floor_path,&types,{id=p.floor,width=2,height=2,format=.RGBA8,mips={pixels[:]},source=&info}),asset.Error.None)
        testing.expect_value(t,output_written(&o,p.floor,"Floor").code,Error_Code.None)
        for id,at in ids {
            material_info:=output_info(&o,names[at],0)
            testing.expect_value(t,asset.material_save(paths[at],&types,{id=id,info=asset.MATERIAL_DEFAULTS,source=&material_info}),asset.Error.None)
            testing.expect_value(t,output_written(&o,id,names[at]).code,Error_Code.None)
        }
        report,end_error:=outputs_end(&o,failed,context.temp_allocator)
        testing.expectf(t,end_error.code==.None,"%s",end_error.message)
        p.warnings=len(report.warnings)
        testing.expect(t,failed || len(report.assets)==2+len(names) && slice.equal(report.programs[:],programs),"the report lists what was written, and the program when its file changed")
        for w in report.assets {
            if w.kind==asset.KIND_MATERIAL {testing.expectf(t,strings.contains(w.path,"/assets/level/materials/"),"%s goes to the folder asked for",w.path)}
        }
        return p,true
    }
    first,ok:=pass(t,root,source,bytes,{"Stone","Wood"},programs={"stone"})
    if !ok {return}
    testing.expect(t,first.scene!={} && first.floor!={} && first.materials[0]!={} && first.materials[0]!=first.materials[1])
    text,read_error:=os.read_entire_file(fmt.tprintf("%s/shaders/stone.slang",root),context.temp_allocator)
    testing.expect(t,read_error==nil && string(text)==PROGRAM,"the program is a file of the shaders of the root")
    testing.expect(t,os.exists(fmt.tprintf("%s/level/materials/Stone.mat",assets)) && os.exists(fmt.tprintf("%s/level/Floor.tex",assets)) && os.exists(fmt.tprintf("%s/level/level.scene",assets)))

    // Again: the same assets. A run that fails leaves the files as they were.
    again,again_ok:=pass(t,root,source,bytes,{"Wood","Stone"})
    testing.expect(t,again_ok && again.scene==first.scene && again.floor==first.floor && again.materials=={first.materials[1],first.materials[0]} && again.warnings==0,"each output is found by its kind and name")
    before,_:=os.read_entire_file(fmt.tprintf("%s/level/Floor.tex",assets),context.temp_allocator)
    _,_=pass(t,root,source,bytes,{"Clay"},failed=true)
    after,_:=os.read_entire_file(fmt.tprintf("%s/level/Floor.tex",assets),context.temp_allocator)
    testing.expect(t,len(before)>0 && slice.equal(before,after) && !os.exists(fmt.tprintf("%s/level/materials/Clay.mat",assets)),"a failed import gives back what it wrote over and removes what it made")

    // A part renamed in the source is a new one.
    renamed,renamed_ok:=pass(t,root,source,bytes,{"Wood","Granite"})
    testing.expect(t,renamed_ok && renamed.materials[0]==first.materials[1] && renamed.materials[1]!=first.materials[0],"Granite is not what Stone was")
}

// A quad of one material, which a model of the test draws.
@(private="file")
quad_mesh :: proc(name:string,material:int) -> Imported_Mesh {
    vertices:=make([]asset.Vertex,4,context.temp_allocator)
    for corner,at in ([4][2]f32{{0,0},{1,0},{1,1},{0,1}}) {vertices[at]=test_vertex({corner.x,corner.y,0},{0,0,1},corner*0.5)}
    indices:=make([]u32,6,context.temp_allocator)
    copy(indices,[]u32{0,1,2,0,2,3})
    submeshes:=make([]Submesh,1,context.temp_allocator)
    submeshes[0]={index_count=6,bounds_max={1,1,0}}
    slots:=make([]Imported_Slot,1,context.temp_allocator)
    slots[0]={id=1,label="surface",material=material}
    return {name=name,vertices=vertices,indices=indices,submeshes=submeshes,slots=slots,skeleton=-1,bounds_max={1,1,0}}
}

// A model as a plugin builds one from what it read: a node with a mesh of the
// material that shows the image, and the materials named after them.
@(private="file")
model_of :: proc(name,mesh,image:string,materials:..string) -> Imported_Model {
    texels:=make([]u8,4*4*4,context.temp_allocator)
    for &texel,at in texels {texel=u8(at*7)}
    images:=make([]Imported_Image,1,context.temp_allocator)
    images[0]={name=image,made={texels=texels,width=4,height=4,format=.RGBA8},srgb=true}
    listed:=make([]Imported_Material,len(materials),context.temp_allocator)
    for material,at in materials {
        listed[at]={name=material,info=asset.MATERIAL_DEFAULTS}
        for &row in listed[at].images {row=-1}
    }
    listed[0].images[.Base_Color]=0
    meshes:=make([]Imported_Mesh,1,context.temp_allocator)
    meshes[0]=quad_mesh(mesh,0)
    nodes:=make([]Imported_Node,1,context.temp_allocator)
    nodes[0]={name=name,path=name,parent=-1,transform=mm.TRANSFORM_IDENTITY,mesh=0,visible=true}
    return {space=ENGINE_SPACE,name=name,meshes=meshes,materials=listed,images=images,nodes=nodes}
}

// The models a plugin reads in a source it imports whole are parts of that
// import: one part of the kind and name another model gave is that asset,
// written once, and every part keeps its asset when the source is imported
// again. A name with '/' goes to that folder, made safe; the caches are told
// each file the import reads once.
@(test)
the_models_of_an_import_share_their_parts_by_name :: proc(t:^testing.T) {
    root,assets,s:=test_assets(t,"outputs-models")
    if root=="" {return}
    source:=fmt.tprintf("%s/level.map",assets)
    bytes:="a level of two props"
    testing.expect(t,os.write_entire_file(source,bytes)==nil)
    package_file:=fmt.tprintf("%s/props.pkg",assets)
    testing.expect(t,os.write_entire_file(package_file,"the props")==nil)
    Pass :: struct {crate,barrel,report:Import_Report,textures,materials,meshes:int,wood,stone:string}
    pass :: proc(t:^testing.T,s:^store.Store,root,source,bytes,package_file:string) -> (p:Pass,ok:bool) {
        o:Outputs
        error:=outputs_begin(&o,source,"level",u64(len(bytes)),base.hash64(transmute([]u8)bytes),import_version(0),{store=s,root=root,documents=fmt.tprintf("%s/assets",root),textures=.Uncompressed},allocator=context.temp_allocator)
        if !testing.expectf(t,error.code==.None,"%s",error.message) {return}
        crate:=model_of("Crate","Meshes/SM_Crate","Textures/T_Wood","Materials/M_Wood")
        barrel:=model_of("Barrel","Meshes/SM_Barrel","Textures/T_Wood","Materials/M_Wood","../Materials/./M_Stone")
        p.crate,error=output_model(&o,&crate,context.temp_allocator)
        testing.expectf(t,error.code==.None,"%s",error.message)
        p.barrel,error=output_model(&o,&barrel,context.temp_allocator)
        testing.expectf(t,error.code==.None,"%s",error.message)
        report,end_error:=outputs_end(&o,false,context.temp_allocator)
        testing.expectf(t,end_error.code==.None,"%s",end_error.message)
        for written in report.assets {
            switch written.kind {
            case asset.KIND_TEXTURE: p.textures+=1
            case asset.KIND_MATERIAL: p.materials+=1
            case asset.KIND_MESH: p.meshes+=1
            }
            if written.name=="Materials/M_Wood" {p.wood=strings.clone(written.path,context.temp_allocator)}
            if written.name=="../Materials/./M_Stone" {p.stone=strings.clone(written.path,context.temp_allocator)}
        }
        p.report=report
        return p,true
    }
    first,ok:=pass(t,s,root,source,bytes,package_file)
    if !ok {return}
    crate,barrel:=first.crate,first.barrel
    testing.expect(t,crate.material_ids[0]==barrel.material_ids[0] && crate.image_ids[0]==barrel.image_ids[0],"the material and the texture of both models are one asset")
    testing.expect(t,crate.mesh_ids[0]!=barrel.mesh_ids[0] && crate.prefab!=barrel.prefab && crate.prefab!={} && barrel.material_ids[1]!={})
    testing.expectf(t,first.textures==1 && first.materials==2 && first.meshes==2,"what is shared is written once: %v",first)
    testing.expectf(t,strings.has_suffix(first.wood,"/assets/level/Materials/M_Wood.mat"),"%s",first.wood)
    testing.expectf(t,strings.has_suffix(first.stone,"/assets/level/Materials/M_Stone.mat"),"%s goes nowhere else",first.stone)

    // Again: the same assets.
    again,again_ok:=pass(t,s,root,source,bytes,package_file)
    testing.expect(t,again_ok && again.crate.mesh_ids[0]==crate.mesh_ids[0] && again.barrel.material_ids[1]==barrel.material_ids[1] && again.crate.image_ids[0]==crate.image_ids[0],"each part keeps its asset")
}

// Image files of one name in other folders, of other pixels, are other
// textures of an import of several models, each listed by an index of its
// own; the same file asked for again, by any path to it, is the texture given
// before. Imported again, every texture keeps its asset.
@(test)
image_files_of_one_name_in_other_folders_are_other_textures :: proc(t:^testing.T) {
    root,assets,s:=test_assets(t,"outputs-same-name")
    if root=="" {return}
    pixels:=make([]u8,4*4*4,context.temp_allocator)
    for folder,k in ([]string{"fx_a","fx_b"}) {
        for &texel,at in pixels {texel=u8(at*7+k)}
        os.make_directory_all(fmt.tprintf("%s/%s",assets,folder))
        testing.expect_value(t,cimage.image_write(fmt.tprintf("%s/%s/spark.png",assets,folder),{pixels=pixels,width=4,height=4}),cimage.Error.None)
    }
    source:=fmt.tprintf("%s/sparks.map",assets)
    testing.expect(t,os.write_entire_file(source,"sparks")==nil)
    Pass :: struct {images:[3]base.Asset_Id,textures:int}
    pass :: proc(t:^testing.T,s:^store.Store,root,assets,source:string) -> (p:Pass) {
        o:Outputs
        error:=outputs_begin(&o,source,"sparks",6,base.hash64(transmute([]u8)string("sparks")),import_version(0),{store=s,root=root,documents=assets,textures=.Uncompressed},allocator=context.temp_allocator)
        if !testing.expectf(t,error.code==.None,"%s",error.message) {return}
        files:=[3]string{"fx_a/spark.png","fx_b/spark.png","fx_b/../fx_a/spark.png"}
        for file,at in files {
            model:=model_of(fmt.tprintf("Spark%d",at),fmt.tprintf("SM_Spark%d",at),"spark",fmt.tprintf("M_Spark%d",at))
            model.images[0]={name="spark",path=fmt.tprintf("%s/%s",assets,file),srgb=true}
            report,model_error:=output_model(&o,&model,context.temp_allocator)
            testing.expectf(t,model_error.code==.None,"%s",model_error.message)
            if len(report.image_ids)>0 {p.images[at]=report.image_ids[0]}
        }
        report,end_error:=outputs_end(&o,false,context.temp_allocator)
        testing.expectf(t,end_error.code==.None,"%s",end_error.message)
        for written in report.assets {p.textures+=int(written.kind==asset.KIND_TEXTURE)}
        return
    }
    first:=pass(t,s,root,assets,source)
    testing.expectf(t,first.images[0]!={} && first.images[1]!={} && first.images[0]!=first.images[1],"two files are two textures: %v",first.images)
    testing.expect_value(t,first.images[2],first.images[0])
    testing.expect_value(t,first.textures,2)
    again:=pass(t,s,root,assets,source)
    testing.expect_value(t,again.images,first.images)
}

// An image only its format decodes is keyed by its data: a texture the
// texture cache keeps for that data is written without making its texels.
// Imported again unchanged, the file of the texture is kept as it is.
@(test)
an_image_only_its_format_decodes_is_taken_from_the_cache_without_decoding :: proc(t:^testing.T) {
    root,assets,s:=test_assets(t,"outputs-made")
    if root=="" {return}
    // A store of its own holds no texture of the data.
    empty:=test_store(t,fmt.tprintf("%s/empty",root))
    if empty==nil {return}
    texels_of :: proc(data:[]u8,allocator:mem.Allocator,_:jobs.Worker_Ref) -> (made:textures.Source,ok:bool) {
        texels:=make([]u8,4*4*4,allocator)
        for &texel,at in texels {texel=u8(at*7)+data[0]}
        return {texels=texels,width=4,height=4,format=.RGBA8},true
    }
    refused :: proc(data:[]u8,allocator:mem.Allocator,_:jobs.Worker_Ref) -> (made:textures.Source,ok:bool) {return}
    written :: proc(t:^testing.T,s:^store.Store,root,assets,name:string,make:Image_Make) -> (texels:string,kept:bool) {
        source:=fmt.tprintf("%s/%s.map",assets,name)
        testing.expect(t,os.write_entire_file(source,name)==nil)
        o:Outputs
        error:=outputs_begin(&o,source,name,u64(len(name)),base.hash64(transmute([]u8)name),import_version(0),{store=s,root=root,documents=assets,textures=.Uncompressed},allocator=context.temp_allocator)
        if !testing.expectf(t,error.code==.None,"%s",error.message) {return}
        model:=model_of("Crate","SM_Crate","T_Wood","M_Wood")
        model.images[0]={name="T_Wood",data=transmute([]u8)string("packed"),make=make,srgb=true}
        _,error=output_model(&o,&model,context.temp_allocator)
        testing.expectf(t,error.code==.None,"%s",error.message)
        report,_:=outputs_end(&o,false,context.temp_allocator)
        for w in report.assets {
            if w.kind!=asset.KIND_TEXTURE {continue}
            kept=w.kept
            types:asset.Types;asset.types_init(&types,context.temp_allocator)
            a:asset.Asset
            if asset.asset_load(&a,w.path,context.temp_allocator)!=.None {return}
            view,view_error:=asset.texture_view(&a,&types)
            if view_error==.None {texels=strings.clone(string(asset.texture_mip(view,0)),context.temp_allocator)}
        }
        return
    }
    first,first_kept:=written(t,s,root,assets,"first",texels_of)
    testing.expect(t,len(first)==4*4*4 && !first_kept,"its format makes the texels")
    second,_:=written(t,s,root,assets,"second",refused)
    testing.expect(t,second==first,"the cache gives the texture of the same data")
    third,_:=written(t,empty,root,assets,"third",refused)
    testing.expect(t,third=="","without the cache the texels are made, and here they cannot be")
    again,again_kept:=written(t,empty,root,assets,"first",refused)
    testing.expect(t,again==first && again_kept,"imported again unchanged, its file is kept without the cache")
}

// A source a model was read from, in folder, its bytes those of name.
@(private)
model_source :: proc(t:^testing.T,folder,name:string,version:u32) -> (model:Imported_Model) {
    model=model_of("Crate","SM_Crate","T_Wood","M_Wood")
    model.source=path_key(fmt.tprintf("%s/%s.model",folder,name))
    testing.expect(t,os.write_entire_file(model.source,name)==nil)
    model.source_size,model.source_hash=u64(len(name)),base.hash64(transmute([]u8)name)
    model.format,model.folder,model.version="test",name,version
    return
}

// Imported again, a model writes the same files with the same ids, and a
// mesh or a texture whose file already is what the import makes is kept as
// it is; another version of its reader or another setting makes it again.
@(test)
importing_again_keeps_the_ids_and_the_files_of_every_asset :: proc(t:^testing.T) {
    root,assets,s:=test_assets(t,"outputs-again")
    if root=="" {return}
    import_once :: proc(t:^testing.T,s:^store.Store,root,assets:string,version:u32,lods:Lods) -> (report:Import_Report,kept:int,ok:bool) {
        model:=model_source(t,assets,"crate",version)
        model.nodes=nil
        error:Error
        report,error=import_write(&model,{store=s,root=root,documents=assets,textures=.Uncompressed,lods=lods},context.temp_allocator)
        for w in report.assets {kept+=int(w.kept)}
        return report,kept,testing.expectf(t,error.code==.None,"%s",error.message)
    }
    first,_,ok:=import_once(t,s,root,assets,import_version(0),.Auto)
    if !ok {return}
    testing.expect(t,os.exists(fmt.tprintf("%s/crate/SM_Crate.mesh",assets)) && os.exists(fmt.tprintf("%s/crate/M_Wood.mat",assets)) && os.exists(fmt.tprintf("%s/crate/T_Wood.tex",assets)),"the files are written in the folder of the model")
    dependencies:=make([dynamic]base.Asset_Id,context.temp_allocator)
    types:asset.Types;asset.types_init(&types,context.temp_allocator)
    _,_,_,peek_error:=asset.import_peek(fmt.tprintf("%s/crate/SM_Crate.mesh",assets),&types,&dependencies)
    testing.expect(t,peek_error==.None && slice.contains(dependencies[:],first.material_ids[0]),"a mesh depends on its material")
    Case :: struct {version:u32,lods:Lods,kept:int,what:string}
    for c in ([]Case{
        {import_version(0),.Auto,2,"the mesh and the texture are kept"},
        {import_version(9),.Auto,0,"another version of the reader makes them again"},
        {import_version(9),.None,1,"another setting of the mesh makes the mesh again"},
    }) {
        again,kept,again_ok:=import_once(t,s,root,assets,c.version,c.lods)
        if !again_ok {continue}
        testing.expectf(t,kept==c.kept,"%s: %d kept",c.what,kept)
        testing.expectf(t,again.mesh_ids[0]==first.mesh_ids[0] && again.material_ids[0]==first.material_ids[0] && again.image_ids[0]==first.image_ids[0],"%s: the same ids",c.what)
    }
}

// Models given ahead (output_model_ahead) on a job system are written as
// output_model writes them: an import of the same models again, rebuilt that
// way, gives the same files and report, its assets and warnings in the same
// order, the warnings given between the models included.
@(test)
followed_assets_release_their_buffers_before_the_batch_ends :: proc(t:^testing.T) {
    root,assets,_:=test_assets(t,"outputs-stream")
    if root=="" {return}
    tracking:mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracking,context.allocator)
    defer mem.tracking_allocator_destroy(&tracking)
    allocator:=mem.tracking_allocator(&tracking)
    payload:=make([]u8,2<<20,context.temp_allocator)
    bits:=u32(17)
    for &byte in payload {
        bits=1664525*bits+1013904223
        byte=u8(bits>>24)
    }
    types:asset.Types
    asset.types_init(&types)
    defer asset.types_destroy(&types)
    for fail_batch in ([2]bool{true,false}) {
        context.allocator=allocator
        o:Outputs
        source:=fmt.tprintf("%s/batch.pack",root)
        if !testing.expect_value(t,outputs_begin(&o,source,"",0,0,import_version(0),
                                                  {documents=assets},allocator).code,.None) {return}
        first: i64
        for i in 0..<4 {
            name:=fmt.tprintf("Record %d",i)
            id,path:=output_part(&o,asset.KIND_SCENE,name,0,".scene")
            doc:asset.Document
            asset.document_init(&doc,asset.KIND_SCENE,id)
            doc.kind_version=asset.SCENE_VERSION
            defer asset.document_destroy(&doc)
            _,put_error:=asset.document_put(&doc,&types,"Payload",payload)
            testing.expect_value(t,put_error,.None)
            testing.expect_value(t,asset.document_save(&doc,path),.None)
            info,stat_error:=os.stat(path,context.temp_allocator)
            testing.expect(t,stat_error==nil && info.size>=i64(len(payload)))
            error:=output_written(&o,id,name)
            testing.expectf(t,error.code==.None,"%s",error.message)
            testing.expect(t,!os.exists(path),"the completed scratch file is gone")
            retained:=tracking.total_memory_allocated-tracking.total_memory_freed
            if i==0 {first=retained}
            testing.expectf(t,retained<=first+(128<<10),"after asset %d: %d live bytes",i,retained)
        }
        report,error:=outputs_end(&o,fail_batch,context.temp_allocator)
        testing.expect_value(t,error.code,.None)
        testing.expect_value(t,len(report.assets),0 if fail_batch else 4)
        report_destroy(&report)
        testing.expect_value(t,len(tracking.allocation_map),0)
        testing.expect_value(t,os.exists(fmt.tprintf("%s/Record 0.scene",assets)),!fail_batch)
    }
}

@(test)
models_given_ahead_are_written_as_output_model_writes_them :: proc(t:^testing.T) {
    root,assets,s:=test_assets(t,"outputs-ahead")
    if root=="" {return}
    source:=fmt.tprintf("%s/level.map",assets)
    bytes:="a level of three props"
    testing.expect(t,os.write_entire_file(source,bytes)==nil)
    Pass :: struct {report:Import_Report,ids:[3]Import_Report,documents:[dynamic]string}
    pass :: proc(t:^testing.T,s:^store.Store,root,source,bytes:string,js:^jobs.Job_System) -> (p:Pass) {
        o:Outputs
        options:=Import_Options{store=s,root=root,documents=fmt.tprintf("%s/assets",root),textures=.Uncompressed,rebuild=js!=nil,worker={system=js}}
        error:=outputs_begin(&o,source,"level",u64(len(bytes)),base.hash64(transmute([]u8)bytes),import_version(0),options,allocator=context.temp_allocator)
        if !testing.expectf(t,error.code==.None,"%s",error.message) {return}
        models:=[3]Imported_Model{
            model_of("Crate","Meshes/SM_Crate","Textures/T_Wood","Materials/M_Wood"),
            model_of("Barrel","Meshes/SM_Barrel","Textures/T_Wood","Materials/M_Wood","Materials/M_Stone"),
            model_of("Rock","Meshes/SM_Rock","Textures/T_Rock","Materials/M_Rock"),
        }
        models[1].warnings=[]string{"the barrel is warned of"}
        for &model,at in models {
            model.nodes=nil
            report:Import_Report
            model_error:Error
            if js!=nil {report,model_error=output_model_ahead(&o,&model,context.temp_allocator)} else {report,model_error=output_model(&o,&model,context.temp_allocator)}
            testing.expectf(t,model_error.code==.None,"%s",model_error.message)
            p.ids[at]=report
            output_warn(&o,"after model %d",at)
        }
        report,end_error:=outputs_end(&o,false,context.temp_allocator)
        testing.expectf(t,end_error.code==.None,"%s",end_error.message)
        p.report=report
        p.documents=make([dynamic]string,context.temp_allocator)
        for written in report.assets {
            if written.path=="" {continue}
            data,read_error:=os.read_entire_file(written.path,context.temp_allocator)
            testing.expect(t,read_error==nil)
            append(&p.documents,string(data))
        }
        return
    }
    first:=pass(t,s,root,source,bytes,nil)
    js:jobs.Job_System
    if !testing.expect(t,jobs.system_init(&js,{threads=3,allocator=context.allocator})) {return}
    defer jobs.system_destroy(&js)
    again:=pass(t,s,root,source,bytes,&js)
    if testing.expect_value(t,len(again.report.assets),len(first.report.assets)) {
        for a,i in first.report.assets {
            b:=again.report.assets[i]
            testing.expectf(t,a.id==b.id && a.kind==b.kind && a.name==b.name && a.path==b.path,"asset %d: %v %s, %v %s",i,a.kind,a.name,b.kind,b.name)
        }
    }
    testing.expectf(t,slice.equal(first.report.warnings[:],again.report.warnings[:]),"the same warnings in the same order: %v, %v",first.report.warnings[:],again.report.warnings[:])
    testing.expect(t,slice.equal(first.documents[:],again.documents[:]),"the same documents")
    for at in 0..<3 {
        a,b:=first.ids[at],again.ids[at]
        testing.expect(t,slice.equal(a.mesh_ids,b.mesh_ids) && slice.equal(a.material_ids,b.material_ids),"the ids of the parts of each model, at once")
    }
}

@(private="file")
Shared_Pass :: struct {images,materials:[3]base.Asset_Id,textures,kept,builds:int}

// Imports models whole as the outputs of source on js, with rebuild: what
// their first materials name for base color, the textures written (and kept)
// and those built (texture.build zones).
@(private="file")
shared_pass :: proc(t:^testing.T,s:^store.Store,root,source,bytes:string,js:^jobs.Job_System,models:[]Imported_Model,rebuild:=false) -> (p:Shared_Pass) {
    profile:base.Profile
    if !testing.expect(t,base.profile_init(&profile,{threads=jobs.worker_count(js),zones_per_thread=1<<14})) {return}
    defer base.profile_destroy(&profile)
    o:Outputs
    options:=Import_Options{store=s,root=root,documents=fmt.tprintf("%s/assets",root),textures=.Uncompressed,rebuild=rebuild,worker={system=js,profile=&profile}}
    error:=outputs_begin(&o,source,"level",u64(len(bytes)),base.hash64(transmute([]u8)bytes),import_version(0),options,allocator=context.temp_allocator)
    if !testing.expectf(t,error.code==.None,"%s",error.message) {return}
    for &model,at in models {
        model.nodes=nil
        report,model_error:=output_model_ahead(&o,&model,context.temp_allocator)
        testing.expectf(t,model_error.code==.None,"%s",model_error.message)
        p.materials[at]=report.material_ids[0]
    }
    report,end_error:=outputs_end(&o,false,context.temp_allocator)
    testing.expectf(t,end_error.code==.None,"%s",end_error.message)
    types:asset.Types;asset.types_init(&types,context.temp_allocator)
    for written in report.assets {
        if written.kind==asset.KIND_TEXTURE {
            p.textures+=1
            p.kept+=int(written.kept)
        }
        if written.kind!=asset.KIND_MATERIAL {continue}
        for id,at in p.materials {
            if id!=written.id {continue}
            file:asset.Asset
            if !testing.expect_value(t,asset.asset_load(&file,written.path,context.temp_allocator),asset.Error.None) {continue}
            view,view_error:=asset.material_view(&file,&types)
            if testing.expect_value(t,view_error,asset.Error.None) {p.images[at]=material_map(view.info,.Base_Color).texture}
            asset.asset_close(&file)
        }
    }
    zones:=make([]base.Profile_Zone,1<<14,context.temp_allocator)
    for thread in 0..<jobs.worker_count(js) {
        count,_,_:=base.profile_read_since(&profile,thread,0,zones)
        for zone in zones[:count] {p.builds+=int(zone.name=="texture.build")}
    }
    return
}

@(private="file")
shared_models :: proc() -> []Imported_Model {
    models:=make([]Imported_Model,3,context.temp_allocator)
    models[0]=model_of("A","PkgA/SM_Wall","PkgA/T_Concrete_N","PkgA/M_Wall")
    models[1]=model_of("B","PkgB/SM_Floor","PkgB/T_Concrete_N","PkgB/M_Floor")
    models[2]=model_of("C","PkgC/SM_Mask","PkgC/T_Concrete_Linear","PkgC/M_Mask")
    models[2].images[0].srgb=false
    return models
}

// The models of an import that show the same image with the same settings
// share one texture whatever they name it, as the packages of a level name
// theirs after themselves: it is built and written once, under the name of
// the first, and the materials of both name its asset. The same image built
// otherwise (not sRGB) is another texture. Imported again, each keeps its id;
// rebuilt, the shared one is built once again.
@(test)
models_that_show_the_same_image_share_one_texture_whatever_its_name :: proc(t:^testing.T) {
    root,assets,s:=test_assets(t,"outputs-same-image")
    if root=="" {return}
    source:=fmt.tprintf("%s/level.map",assets)
    bytes:="a level of packages that share an image"
    testing.expect(t,os.write_entire_file(source,bytes)==nil)
    js:jobs.Job_System
    if !testing.expect(t,jobs.system_init(&js,{threads=3,allocator=context.allocator})) {return}
    defer jobs.system_destroy(&js)
    first:=shared_pass(t,s,root,source,bytes,&js,shared_models())
    testing.expectf(t,first.images[0]!={} && first.images[0]==first.images[1],"the materials of both name one texture: %v",first.images)
    testing.expectf(t,first.images[2]!={} && first.images[2]!=first.images[0],"built otherwise, it is another: %v",first.images)
    testing.expect_value(t,first.textures,2)
    testing.expect(t,os.exists(fmt.tprintf("%s/assets/level/PkgA/T_Concrete_N.tex",root)) && !os.exists(fmt.tprintf("%s/assets/level/PkgB/T_Concrete_N.tex",root)),"written once, under the name of the first")
    again:=shared_pass(t,s,root,source,bytes,&js,shared_models())
    testing.expect_value(t,again.images,first.images)
    testing.expect_value(t,again.textures,2)
    testing.expect_value(t,again.kept,2)
    rebuilt:=shared_pass(t,s,root,source,bytes,&js,shared_models(),rebuild=true)
    testing.expect_value(t,rebuilt.images,first.images)
    testing.expect_value(t,rebuilt.textures,2)
    testing.expect_value(t,rebuilt.builds,2)
}

// An image the first model that shows it cannot build is no texture of the
// models after it that show it too: their materials name none.
@(test)
an_image_shared_by_models_that_does_not_build_is_named_by_none :: proc(t:^testing.T) {
    root,assets,s:=test_assets(t,"outputs-same-image-fails")
    if root=="" {return}
    source:=fmt.tprintf("%s/level.map",assets)
    bytes:="a level of packages that share a damaged image"
    testing.expect(t,os.write_entire_file(source,bytes)==nil)
    js:jobs.Job_System
    if !testing.expect(t,jobs.system_init(&js,{threads=3,allocator=context.allocator})) {return}
    defer jobs.system_destroy(&js)
    models:=shared_models()
    for &model in models {model.images[0].made.texels=model.images[0].made.texels[:5]}
    pass:=shared_pass(t,s,root,source,bytes,&js,models)
    testing.expect_value(t,pass.textures,0)
    testing.expect_value(t,pass.images,[3]base.Asset_Id{})
}

// Two images of one model with the same content and settings are one texture,
// which both materials name, written once.
@(test)
images_of_one_model_with_the_same_content_are_one_texture :: proc(t:^testing.T) {
    root,assets,s:=test_assets(t,"outputs-same-rows")
    if root=="" {return}
    model:=model_source(t,assets,"crate",import_version(0))
    model.nodes=nil
    images:=make([]Imported_Image,2,context.temp_allocator)
    images[0]=model.images[0]
    images[1]=model.images[0]
    images[1].name="T_Wood_Copy"
    model.images=images
    materials:=make([]Imported_Material,2,context.temp_allocator)
    materials[0]=model.materials[0]
    materials[1]=model.materials[0]
    materials[1].name="M_Wood_Copy"
    materials[1].images[.Base_Color]=1
    model.materials=materials
    report,error:=import_write(&model,{store=s,root=root,documents=assets,textures=.Uncompressed},context.temp_allocator)
    if !testing.expectf(t,error.code==.None,"%s",error.message) {return}
    textures:=0
    for w in report.assets {textures+=int(w.kind==asset.KIND_TEXTURE)}
    testing.expect_value(t,textures,1)
    testing.expect(t,report.image_ids[0]!={} && report.image_ids[1]==report.image_ids[0],"both rows name the one texture")
}
