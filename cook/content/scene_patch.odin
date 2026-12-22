package content

import "core:fmt"
import "core:mem"
import "core:slice"
import "mirai:asset"
import "mirai:cook/author"
import "mirai:std/base"
import "mirai:std/serial"

Scene_Patch :: proc(w:^Writer,scene:^asset.Scene,data:rawptr) -> asset.Error

// Edits an existing scene or prefab under the assets folder. The callback gets its stored
// entities, components and overrides. Returning an error discards the edit.
scene_patch :: proc(w:^Writer,path:string,patch:Scene_Patch,data:rawptr=nil,loc:=#caller_location) -> bool {
    path:=author.asset_path(path)
    if patch==nil {return fail(w,loc,fmt.tprintf("%s: give a scene patch",path))}
    found,listed:=asset.registry_find_path(&w.registry,path)
    if !listed || !asset.scene_kind(found.kind) {
        return fail(w,loc,fmt.tprintf("%s: no scene at that path",path))
    }
    file:=asset.registry_file_path(&w.registry,path,context.temp_allocator)
    scene:asset.Scene
    if error:=asset.scene_load(&scene,&w.types,file,context.temp_allocator);error!=.None {
        return fail(w,loc,fmt.tprintf("%s: %s",path,asset.error_text(error)))
    }
    defer asset.scene_destroy(&scene)
    if error:=patch(w,&scene,data);error!=.None {
        return fail(w,loc,fmt.tprintf("%s: patch: %s",path,asset.error_text(error)))
    }
    bytes,error:=asset.scene_bytes(&scene,context.temp_allocator)
    if error!=.None {return fail(w,loc,fmt.tprintf("%s: %s",path,asset.error_text(error)))}
    checked:asset.Asset
    if error=asset.asset_open(&checked,bytes,context.temp_allocator);error!=.None {
        return fail(w,loc,fmt.tprintf("%s: %s",path,asset.error_text(error)))
    }
    defer asset.asset_close(&checked)
    if reason:=asset.verify(&checked,&w.types,"");reason!="" {
        return fail(w,loc,fmt.tprintf("%s: %s",path,reason))
    }
    return file_write(w,path,file,bytes,loc)
}

// Sets a stored component using its declared Odin type and the entity's persistent id.
scene_patch_set :: proc(w:^Writer,scene:^asset.Scene,entity:base.Entity_Id,value:$T) -> asset.Error {
    name:=patch_component(w,T)
    if name=="" {return .Invalid}
    // A field the file does not store yet would be lost: the table takes the layout of the game first.
    if table,found:=asset.document_table(&scene.doc,name);found && len(scene.doc.tables[table].columns)==2 {
        type,known:=asset.types_index(&w.types,T)
        if !known {return w.types.error}
        // The other entities get in it what a new row starts with.
        fresh:T
        for &info in w.world.tables {if info.type==T && info.default!=nil {info.default(&fresh)}}
        asset.document_column_retype(&scene.doc,table,1,&w.types.schema,type,mem.ptr_to_bytes(&fresh)) or_return
    }
    root:=asset.scene_entity_instance(scene,entity)
    overridden:=root!=0 && (root!=entity || name!=asset.INSTANCE_PLACEMENT)
    existed:=false
    before:[]u8
    if overridden {
        if table,found:=asset.scene_component(scene,name);found {
            image,held:=asset.scene_component_get(scene,table,entity)
            existed=held
            before=slice.clone(image,context.temp_allocator)
        }
    }
    value:=value
    asset.scene_set(scene,entity,name,&value) or_return
    table,_:=asset.scene_component(scene,name)
    image,_:=asset.scene_component_get(scene,table,entity)
    type:=scene.doc.tables[table].columns[1].type
    if serial.value_check(&scene.doc.schema,type,image,nil).fault!=.None {return .Invalid}
    if overridden && (!existed || !slice.equal(before,image)) {
        return asset.scene_override_add(scene,entity,base.name_hash(name),"",.Field if existed else .Added)
    }
    return .None
}

// Reads a stored component using its declared Odin type.
scene_patch_get :: proc(w:^Writer,scene:^asset.Scene,entity:base.Entity_Id,$T:typeid) -> (value:T,found:bool) {
    name:=patch_component(w,T)
    if name=="" {return}
    return asset.scene_get(scene,entity,name,T)
}

@(private)
patch_component :: proc(w:^Writer,type:typeid) -> string {
    for &table in w.world.tables {
        if table.type==type && table.place==.World && !table.derived {return table.name}
    }
    return ""
}
