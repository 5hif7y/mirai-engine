package asset

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:testing"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:store"

@(private="file")
store_test_open :: proc(t:^testing.T,name:string) -> (s:store.Store,folder:string,ok:bool) {
    folder=base.test_folder(t,name)
    if folder=="" {return}
    err:store.Error
    s,err=store.open(fmt.tprintf("%s/store",folder),context.temp_allocator)
    return s,folder,testing.expect_value(t,err,store.Error.None)
}

@(private="file")
store_put_material :: proc(t:^testing.T,s:^store.Store,types:^Types,id,tex:base.Asset_Id,roughness:f32) -> (addr:store.Hash,bytes:[]u8) {
    info:=MATERIAL_DEFAULTS
    info.roughness=roughness
    info.maps.base_color.texture=tex
    doc:Document
    testing.expect_value(t,material_document(&doc,types,{id=id,info=info}),Error.None)
    defer document_destroy(&doc)
    err:Error
    bytes,err=document_bytes(&doc,context.temp_allocator)
    testing.expect_value(t,err,Error.None)
    addr,err=object_put(s,bytes)
    testing.expect_value(t,err,Error.None)
    return
}

@(private="file")
store_put_texture :: proc(t:^testing.T,s:^store.Store,types:^Types,id:base.Asset_Id,side:int,fill:u8) -> store.Hash {
    levels:=make([][]u8,texture_mip_count(side,side),context.temp_allocator)
    for &lvl,i in levels {
        dim:=max(side>>uint(i),1)
        lvl=make([]u8,texture_level_size(.RGBA8,dim,dim),context.temp_allocator)
        for &b in lvl {b=fill}
    }
    doc:Document
    testing.expect_value(t,texture_document(&doc,types,{id=id,width=side,height=side,format=.RGBA8,mips=levels},context.temp_allocator),Error.None)
    defer document_destroy(&doc)
    addr,err:=object_put_document(s,&doc)
    testing.expect_value(t,err,Error.None)
    return addr
}

@(private="file")
store_put_mesh :: proc(t:^testing.T,s:^store.Store,types:^Types,id,mat:base.Asset_Id) -> store.Hash {
    vertices,indices:=test_grid(4,context.temp_allocator)
    slots:=[1]Material_Slot{{material=mat}}
    doc:Document
    testing.expect_value(t,mesh_document(&doc,types,{id=id,geometry=test_geometry(vertices,indices),slots=slots[:]},context.temp_allocator),Error.None)
    defer document_destroy(&doc)
    addr,err:=object_put_document(s,&doc)
    testing.expect_value(t,err,Error.None)
    return addr
}

@(private="file")
store_put_scene :: proc(t:^testing.T,s:^store.Store,types:^Types,id,prefab:base.Asset_Id) -> store.Hash {
    sc:Scene
    testing.expect_value(t,scene_init(&sc,types,id),Error.None)
    defer scene_destroy(&sc)
    sc.doc.kind=KIND_PREFAB
    scene_entity_add(&sc,1,0,"Root")
    if prefab!={} {
        scene_entity_add(&sc,2,1,"Child")
        testing.expect_value(t,scene_instance_set(&sc,2,{prefab=prefab}),Error.None)
        testing.expect_value(t,scene_member_set(&sc,2,2,1),Error.None)
    }
    bytes,err:=scene_bytes(&sc,context.temp_allocator)
    testing.expect_value(t,err,Error.None)
    addr:store.Hash
    addr,err=object_put(s,bytes)
    testing.expect_value(t,err,Error.None)
    return addr
}

@(test)
registry_store_mounts_assets_without_files_on_disk :: proc(t:^testing.T) {
    s,folder,ok:=store_test_open(t,"registry-store-basic")
    if !ok {return}
    defer store.close(&s)
    types:Types;types_init(&types);defer types_destroy(&types)

    tex_id:=base.Asset_Id{10,1}
    mat_id:=base.Asset_Id{10,2}
    mesh_id:=base.Asset_Id{10,3}
    scene_id:=base.Asset_Id{10,4}
    missing_dep:=base.Asset_Id{10,99}

    tex_addr:=store_put_texture(t,&s,&types,tex_id,16,0xAB)
    mat_addr,_:=store_put_material(t,&s,&types,mat_id,tex_id,0.35)
    mesh_addr:=store_put_mesh(t,&s,&types,mesh_id,mat_id)
    scene_addr:=store_put_scene(t,&s,&types,scene_id,missing_dep)
    testing.expect_value(t,store.commit(&s),store.Error.None)

    virtual_root:=fmt.tprintf("%s/does-not-exist",folder)
    r:Registry
    testing.expect(t,registry_init(&r,virtual_root))
    defer registry_destroy(&r)

    entries:=[]Registry_Store_Entry{
        {path="textures/world/rock.tex",address=tex_addr},
        {path="materials\\stone.mat",address=mat_addr},
        {path="meshes/pillar.mesh",address=mesh_addr},
        {path="scenes/hall.prefab",address=scene_addr},
    }
    testing.expect_value(t,registry_store_set(&r,&s,entries),Error.None)
    testing.expect(t,!os.exists(virtual_root),"virtual store backing never writes to disk")
    testing.expect_value(t,len(r.files),4)
    testing.expect_value(t,r.stats.assets,4)

    // Virtual folders sorted and unique with trailing slash.
    expected_folders:=[]string{"materials/","meshes/","scenes/","textures/","textures/world/"}
    testing.expect(t,slice.equal(r.folders[:],expected_folders),"virtual folders derived from entry paths")

    // Lookup by id, path and store address.
    mat_rec,mat_ok:=registry_find(&r,mat_id)
    testing.expect(t,mat_ok && mat_rec.path=="materials/stone.mat" && mat_rec.kind==KIND_MATERIAL && mat_rec.state==.Asset)
    scene_rec,scene_ok:=registry_find_path(&r,"scenes/hall.prefab")
    testing.expect(t,scene_ok && scene_rec.id==scene_id && scene_rec.kind==KIND_PREFAB && registry_prefab(scene_rec))
    found_addr,addr_ok:=registry_store_find(&r,"materials/stone.mat")
    testing.expect(t,addr_ok && found_addr==mat_addr)
    _,absent_ok:=registry_store_find(&r,"materials/missing.mat")
    testing.expect(t,!absent_ok)

    // Dependency graph and closure.
    testing.expect(t,slice.equal(registry_dependencies(&r,mat_rec),[]base.Asset_Id{tex_id}))
    testing.expect_value(t,len(registry_dependents(&r,tex_id)),1)
    testing.expect_value(t,r.files[registry_dependents(&r,tex_id)[0]].id,mat_id)
    closure:=make([dynamic]u32,context.temp_allocator)
    registry_closure(&r,mesh_id,&closure)
    testing.expect_value(t,len(closure),2)
    lost:=make([dynamic]Registry_Missing,context.temp_allocator)
    registry_missing(&r,&lost)
    testing.expect(t,len(lost)==1 && lost[0].id==missing_dep)

    // registry_read reconstructs valid aligned asset bytes with valid hash.
    read_mat,read_err:=registry_read(&r,"materials/stone.mat",context.temp_allocator)
    testing.expect_value(t,read_err,Error.None)
    testing.expect_value(t,i64(len(read_mat)),mat_rec.size)
    blob,blob_err:=blob_open(read_mat)
    testing.expect(t,blob_err==.None && blob_verify_hash(&blob))
    _,too_large:=registry_read(&r,"materials/stone.mat",context.temp_allocator,limit=16)
    testing.expect_value(t,too_large,Error.Too_Large)
    _,not_found:=registry_read(&r,"materials/none.mat",context.temp_allocator)
    testing.expect_value(t,not_found,Error.Not_Found)

    // registry_open opens directly from store by parts without disk I/O.
    opened:Asset
    testing.expect_value(t,registry_open(&r,"materials/stone.mat",&opened,context.temp_allocator),Error.None)
    defer asset_close(&opened)
    testing.expect(t,opened.object!=nil && opened.file==nil,"opened from store object")
    mv,mv_err:=material_view(&opened,&types)
    testing.expect(t,mv_err==.None && mv.info.roughness==0.35 && mv.info.maps.base_color.texture==tex_id)

    tex_asset:Asset
    testing.expect_value(t,registry_open(&r,"textures/world/rock.tex",&tex_asset,context.temp_allocator),Error.None)
    defer asset_close(&tex_asset)
    tv,tv_err:=texture_view(&tex_asset,&types)
    testing.expect(t,tv_err==.None && tv.info.width==16 && len(texture_mip(tv,0))>0 && texture_mip(tv,0)[0]==0xAB)

    // registry_refresh preserves virtual root entries without changing revision.
    rev:=r.revision
    testing.expect_value(t,registry_refresh(&r,{"materials/stone.mat","textures/world/rock.tex"}),Error.None)
    testing.expect_value(t,r.revision,rev)
    testing.expect_value(t,r.stats.reused,2)

    // Clearing virtual store detaches root cleanly.
    testing.expect_value(t,registry_store_clear(&r),Error.None)
    testing.expect(t,r.store==nil && len(r.files)==0 && len(r.folders)==0)
}

@(test)
registry_store_memory_overlay_takes_precedence_and_restores_on_drop :: proc(t:^testing.T) {
    s,folder,ok:=store_test_open(t,"registry-store-memory")
    if !ok {return}
    defer store.close(&s)
    types:Types;types_init(&types);defer types_destroy(&types)

    tex_a,tex_b:=base.Asset_Id{20,1},base.Asset_Id{20,2}
    mat_id,extra_id:=base.Asset_Id{20,3},base.Asset_Id{20,4}
    mat_addr,_:=store_put_material(t,&s,&types,mat_id,tex_a,0.4)
    testing.expect_value(t,store.commit(&s),store.Error.None)

    r:Registry
    testing.expect(t,registry_init(&r,fmt.tprintf("%s/missing",folder)))
    defer registry_destroy(&r)
    testing.expect_value(t,registry_store_set(&r,&s,{{path="materials/wall.mat",address=mat_addr}}),Error.None)

    orig,_:=registry_find(&r,mat_id)
    orig_hash,orig_time:=orig.content_hash,orig.time

    // Memory set overrides store entry.
    info:=MATERIAL_DEFAULTS
    info.roughness=0.9
    info.maps.base_color.texture=tex_b
    doc:Document
    testing.expect_value(t,material_document(&doc,&types,{id=mat_id,info=info}),Error.None)
    edited,edit_err:=document_bytes(&doc,context.temp_allocator)
    document_destroy(&doc)
    testing.expect_value(t,edit_err,Error.None)

    testing.expect_value(t,registry_memory_set(&r,"materials/wall.mat",edited),Error.None)
    held,found:=registry_find(&r,mat_id)
    testing.expect(t,found && held.content_hash!=orig_hash && held.time!=orig_time)
    testing.expect(t,slice.equal(registry_dependencies(&r,held),[]base.Asset_Id{tex_b}))
    read,read_err:=registry_read(&r,"materials/wall.mat",context.temp_allocator)
    testing.expect(t,read_err==.None && string(read)==string(edited))
    opened:Asset
    testing.expect_value(t,registry_open(&r,"materials/wall.mat",&opened,context.temp_allocator),Error.None)
    testing.expect(t,opened.object==nil && opened.file!=nil,"memory override opens from RAM bytes")
    mv,_:=material_view(&opened,&types)
    testing.expect_value(t,mv.info.roughness,f32(0.9))
    asset_close(&opened)

    // Rescan keeps memory overlay over store.
    testing.expect_value(t,registry_scan(&r),Error.None)
    held,_=registry_find(&r,mat_id)
    testing.expect(t,slice.equal(registry_dependencies(&r,held),[]base.Asset_Id{tex_b}))

    // Memory-only new file alongside store root.
    extra_doc:Document
    testing.expect_value(t,material_document(&extra_doc,&types,{id=extra_id,info=MATERIAL_DEFAULTS}),Error.None)
    extra_bytes,_:=document_bytes(&extra_doc,context.temp_allocator)
    document_destroy(&extra_doc)
    testing.expect_value(t,registry_memory_set(&r,"materials/new.mat",extra_bytes),Error.None)
    _,extra_found:=registry_find(&r,extra_id)
    testing.expect(t,extra_found)
    dropped_extra,drop_extra_err:=registry_memory_drop(&r,"materials/new.mat")
    testing.expect(t,dropped_extra && drop_extra_err==.None)
    _,extra_found=registry_find(&r,extra_id)
    testing.expect(t,!extra_found)

    // Memory remove hides store entry.
    testing.expect_value(t,registry_memory_remove(&r,"materials/wall.mat"),Error.None)
    _,found=registry_find(&r,mat_id)
    testing.expect(t,!found)
    _,read_err=registry_read(&r,"materials/wall.mat",context.temp_allocator)
    testing.expect_value(t,read_err,Error.Not_Found)
    testing.expect_value(t,registry_open(&r,"materials/wall.mat",&opened,context.temp_allocator),Error.Not_Found)

    // Memory drop restores store entry cleanly.
    dropped,drop_err:=registry_memory_drop(&r,"materials/wall.mat")
    testing.expect(t,dropped && drop_err==.None)
    restored,restored_ok:=registry_find(&r,mat_id)
    testing.expect(t,restored_ok && restored.content_hash==orig_hash && restored.time==orig_time)
    testing.expect(t,slice.equal(registry_dependencies(&r,restored),[]base.Asset_Id{tex_a}))
    testing.expect_value(t,registry_open(&r,"materials/wall.mat",&opened,context.temp_allocator),Error.None)
    defer asset_close(&opened)
    testing.expect(t,opened.object!=nil && opened.file==nil,"dropped memory restores store object")
    mv,_=material_view(&opened,&types)
    testing.expect_value(t,mv.info.roughness,f32(0.4))
}

@(test)
registry_store_coexists_with_disk_mounts :: proc(t:^testing.T) {
    s,folder,ok:=store_test_open(t,"registry-store-mounts")
    if !ok {return}
    defer store.close(&s)
    types:Types;types_init(&types);defer types_destroy(&types)

    store_id,plugin_id,engine_id:=base.Asset_Id{30,1},base.Asset_Id{30,2},base.Asset_Id{30,3}
    store_addr,_:=store_put_material(t,&s,&types,store_id,{},0.5)
    testing.expect_value(t,store.commit(&s),store.Error.None)

    plugin_dir:=fmt.tprintf("%s/plugin_assets",folder)
    engine_dir:=fmt.tprintf("%s/engine_assets",folder)
    testing.expect(t,os.make_directory_all(fmt.tprintf("%s/props",plugin_dir))==nil)
    testing.expect(t,os.make_directory_all(engine_dir)==nil)
    testing.expect_value(t,material_save(fmt.tprintf("%s/props/pack.mat",plugin_dir),&types,{id=plugin_id,info=MATERIAL_DEFAULTS}),Error.None)
    testing.expect_value(t,material_save(fmt.tprintf("%s/default.mat",engine_dir),&types,{id=engine_id,info=MATERIAL_DEFAULTS}),Error.None)

    r:Registry
    testing.expect(t,registry_init(&r,fmt.tprintf("%s/no-root",folder)))
    defer registry_destroy(&r)
    testing.expect(t,registry_mount(&r,plugin_dir,"plugins/pack"))
    testing.expect(t,registry_mount(&r,engine_dir,".engine"))
    testing.expect_value(t,registry_store_set(&r,&s,{{path="materials/root.mat",address=store_addr}}),Error.None)

    for id in ([3]base.Asset_Id{store_id,plugin_id,engine_id}) {
        rec,found:=registry_find(&r,id)
        testing.expect(t,found && rec.state==.Asset)
    }
    a,b:Asset
    testing.expect_value(t,registry_open(&r,"materials/root.mat",&a,context.temp_allocator),Error.None)
    defer asset_close(&a)
    testing.expect(t,a.object!=nil)
    testing.expect_value(t,registry_open(&r,"plugins/pack/props/pack.mat",&b,context.temp_allocator),Error.None)
    defer asset_close(&b)
    testing.expect(t,b.object==nil && b.file!=nil)

    // Disk mount refresh still works while root is store-backed.
    updated:=MATERIAL_DEFAULTS
    updated.roughness=0.15
    testing.expect_value(t,material_save(fmt.tprintf("%s/props/pack.mat",plugin_dir),&types,{id=plugin_id,info=updated}),Error.None)
    testing.expect_value(t,registry_refresh(&r,{"plugins/pack/props/pack.mat","materials/root.mat"}),Error.None)
    refreshed:Asset
    testing.expect_value(t,registry_open(&r,"plugins/pack/props/pack.mat",&refreshed,context.temp_allocator),Error.None)
    defer asset_close(&refreshed)
    mv,_:=material_view(&refreshed,&types)
    testing.expect_value(t,mv.info.roughness,f32(0.15))

    // Clearing virtual store preserves disk mounts.
    testing.expect_value(t,registry_store_clear(&r),Error.None)
    _,store_present:=registry_find(&r,store_id)
    _,plugin_present:=registry_find(&r,plugin_id)
    _,engine_present:=registry_find(&r,engine_id)
    testing.expect(t,!store_present && plugin_present && engine_present)
}

@(test)
registry_store_handles_hostile_corrupt_missing_and_non_asset_entries :: proc(t:^testing.T) {
    s,folder,ok:=store_test_open(t,"registry-store-hostile")
    if !ok {return}
    defer store.close(&s)
    types:Types;types_init(&types);defer types_destroy(&types)

    good_id:=base.Asset_Id{40,1}
    good_addr,_:=store_put_material(t,&s,&types,good_id,{},0.5)
    plain_addr,plain_err:=store.put(&s,transmute([]u8)string("plain text notes"))
    testing.expect_value(t,plain_err,store.Error.None)

    // Craft an object whose root meta starts with MAGIC but is truncated.
    p,begin_err:=store.put_begin(&s)
    testing.expect_value(t,begin_err,store.Error.None)
    testing.expect_value(t,store.put_native(&p,u32(TAG_SCHM),0,0,transmute([]u8)string("bad"),nil),store.Error.None)
    trunc_meta:=[8]u8{'M','I','R','A',1,0,0,0}
    corrupt_addr,_,finish_err:=store.put_finish(&p,trunc_meta[:])
    testing.expect_value(t,finish_err,store.Error.None)
    testing.expect_value(t,store.commit(&s),store.Error.None)

    missing_addr:=store.address_of_bytes(transmute([]u8)string("never-stored"))

    r:Registry
    testing.expect(t,registry_init(&r,fmt.tprintf("%s/no-root",folder)))
    defer registry_destroy(&r)

    // Invalid arguments and hostile paths are rejected without mutating state.
    testing.expect_value(t,registry_store_set(&r,nil,nil),Error.Invalid)
    bad_paths:=[]string{"","/abs.mat","dir/","../escape.mat","a/../b.mat","a//b.mat","./a.mat","a:b.mat","bad\x01name.mat"}
    for bad in bad_paths {
        testing.expectf(t,registry_store_set(&r,&s,{{path=bad,address=good_addr}})==.Invalid,"rejects %q",bad)
    }

    // Mix valid, skipped, missing, corrupt and non-asset entries.
    entries:=[]Registry_Store_Entry{
        {path="good.mat",address=good_addr},
        {path="notes.txt",address=plain_addr},
        {path="missing.mat",address=missing_addr,size=128},
        {path="corrupt.mat",address=corrupt_addr},
        {path=".hidden/skip.mat",address=good_addr},
        {path="writing.tmp",address=good_addr},
    }
    testing.expect_value(t,registry_store_set(&r,&s,entries),Error.None)
    testing.expect_value(t,len(r.files),4)
    testing.expect_value(t,r.stats.assets,1)

    Case :: struct {path:string,state:Registry_State,read_err:Error,open_err:Error}
    cases:=[]Case{
        {"good.mat",.Asset,.None,.None},
        {"notes.txt",.Other,.Truncated,.Truncated},
        {"missing.mat",.Broken,.Not_Here,.Not_Here},
        {"corrupt.mat",.Broken,.Truncated,.Truncated},
    }
    for c in cases {
        rec,found:=registry_find_path(&r,c.path)
        testing.expectf(t,found && rec.state==c.state,"%s state=%v",c.path,rec.state if found else Registry_State.Other)
        data,re:=registry_read(&r,c.path,context.temp_allocator)
        testing.expectf(t,re==c.read_err,"%s read=%v want %v",c.path,re,c.read_err)
        if data!=nil {mem.free_bytes(data,context.temp_allocator)}
        a:Asset
        oe:=registry_open(&r,c.path,&a,context.temp_allocator)
        testing.expectf(t,oe==c.open_err,"%s open=%v want %v",c.path,oe,c.open_err)
        asset_close(&a)
    }
}

@(test)
registry_store_reads_flat_kai_asset_and_plain_objects :: proc(t:^testing.T) {
    s,folder,ok:=store_test_open(t,"registry-store-flat")
    if !ok {return}
    defer store.close(&s)
    types:Types;types_init(&types);defer types_destroy(&types)

    tex_id:=base.Asset_Id{50,1}
    mat_id:=base.Asset_Id{50,2}
    info:=MATERIAL_DEFAULTS
    info.roughness=0.25
    info.maps.base_color.texture=tex_id
    mat_bytes,mat_err:=material_bytes(&types,{id=mat_id,info=info},context.temp_allocator)
    if !testing.expect_value(t,mat_err,Error.None) {return}
    defer mem.free_bytes(mat_bytes,context.temp_allocator)
    // Put as flat byte-stream object (empty meta), exactly as Kai snapshots files.
    mat_addr,put_err:=store.put(&s,mat_bytes)
    if !testing.expect_value(t,put_err,store.Error.None) {return}
    plain:=transmute([]u8)string("raw guest payload")
    plain_addr,plain_err:=store.put(&s,plain)
    if !testing.expect_value(t,plain_err,store.Error.None) {return}
    testing.expect_value(t,store.commit(&s),store.Error.None)

    r:Registry
    testing.expect(t,registry_init(&r,fmt.tprintf("%s/virtual-assets",folder)))
    defer registry_destroy(&r)
    entries:=[]Registry_Store_Entry{
        {path="materials/flat.mat",address=mat_addr,size=u64(len(mat_bytes))},
        {path="raw/note.bin",address=plain_addr,size=u64(len(plain))},
    }
    if !testing.expect_value(t,registry_store_set(&r,&s,entries),Error.None) {return}
    testing.expect(t,registry_store_owns(&r,"materials/flat.mat"))
    rec,found:=registry_find(&r,mat_id)
    if !testing.expect(t,found && rec.state==.Asset && rec.path=="materials/flat.mat") {return}
    deps:=registry_dependencies(&r,rec)
    testing.expect(t,len(deps)==1 && deps[0]==tex_id)

    opened:Asset
    if !testing.expect_value(t,registry_open(&r,"materials/flat.mat",&opened,context.temp_allocator),Error.None) {return}
    defer asset_close(&opened)
    testing.expect(t,opened.object!=nil && opened.object.flat)
    view,verr:=material_view(&opened,&types)
    testing.expect(t,verr==.None && view.info.roughness==0.25)

    full,rerr:=registry_read(&r,"materials/flat.mat",context.temp_allocator)
    if testing.expect_value(t,rerr,Error.None) {
        testing.expect_value(t,string(full),string(mat_bytes))
        mem.free_bytes(full,context.temp_allocator)
    }
    raw_plain,perr:=registry_store_bytes(&r,"raw/note.bin",context.temp_allocator)
    if testing.expect_value(t,perr,Error.None) {
        testing.expect_value(t,string(raw_plain),string(plain))
        delete(raw_plain,context.temp_allocator)
    }
}

// Setting the entries again opens only the objects whose address changed or
// that are new, and a store that is another opens every object again.
@(test)
registry_store_set_probes_only_what_changed :: proc(t:^testing.T) {
    s,folder,ok:=store_test_open(t,"registry-store-incremental")
    if !ok {return}
    defer store.close(&s)
    other,other_err:=store.open(fmt.tprintf("%s/other",folder),context.temp_allocator)
    if !testing.expect_value(t,other_err,store.Error.None) {return}
    defer store.close(&other)
    types:Types;types_init(&types);defer types_destroy(&types)
    tex:=base.Asset_Id{70,9}
    rock,_:=store_put_material(t,&s,&types,{70,1},tex,0.25)
    wood,_:=store_put_material(t,&s,&types,{70,2},tex,0.5)
    edited,_:=store_put_material(t,&s,&types,{70,2},tex,0.75)
    grass,_:=store_put_material(t,&s,&types,{70,3},tex,0.5)
    testing.expect_value(t,store.commit(&s),store.Error.None)
    r:Registry
    testing.expect(t,registry_init(&r,fmt.tprintf("%s/virtual",folder)))
    defer registry_destroy(&r)
    Case :: struct {
        name:string,
        on:^store.Store,
        entries:[]Registry_Store_Entry,
        opened,reused:int,
    }
    for c in ([]Case{
        {"first",&s,{{path="rock.mat",address=rock},{path="w\\wood.mat",address=wood}},2,0},
        {"the same",&s,{{path="rock.mat",address=rock},{path="w/wood.mat",address=wood}},0,2},
        {"an edit and a new one",&s,{{path="rock.mat",address=rock},{path="w/wood.mat",address=edited},{path="grass.mat",address=grass}},2,1},
        {"a renamed one",&s,{{path="stone.mat",address=rock},{path="w/wood.mat",address=edited},{path="grass.mat",address=grass}},1,2},
        {"another store",&other,{{path="stone.mat",address=rock}},1,0},
    }) {
        if !testing.expectf(t,registry_store_set(&r,c.on,c.entries)==.None,c.name) {return}
        testing.expectf(t,r.stats.opened==c.opened && r.stats.reused==c.reused,"%s: opened %d reused %d",c.name,r.stats.opened,r.stats.reused)
        testing.expectf(t,len(r.files)==len(c.entries),"%s: %d files",c.name,len(r.files))
        if c.on!=&s {continue}
        file,found:=registry_find(&r,{70,2})
        if !testing.expectf(t,found && file.state==.Asset,c.name) {continue}
        testing.expectf(t,slice.equal(registry_dependencies(&r,file),[]base.Asset_Id{tex}),"%s: the reused keep their dependencies",c.name)
        stored,_:=registry_store_find(&r,file.path)
        testing.expectf(t,file.time==registry_store_time(stored),"%s: the record follows its object",c.name)
    }
    // A path that cannot name a file of the root leaves the entries as they were.
    bad:=[]Registry_Store_Entry{{path="ok.mat",address=rock},{path="../out.mat",address=rock}}
    testing.expect_value(t,registry_store_set(&r,&s,bad),Error.Invalid)
    testing.expect(t,r.store==&other && len(r.store_entries)==1)
}

// Settling drops from memory what the store now has as memory had it, and
// keeps what still differs from it or is no file of the root.
@(test)
registry_store_settle_keeps_only_what_differs :: proc(t:^testing.T) {
    s,folder,ok:=store_test_open(t,"registry-store-settle")
    if !ok {return}
    defer store.close(&s)
    types:Types;types_init(&types);defer types_destroy(&types)
    tex:=base.Asset_Id{80,9}
    // Flat objects of the files' bytes, as a Kai revision holds them.
    _,rock_bytes:=store_put_material(t,&s,&types,{80,1},tex,0.25)
    rock,rock_err:=store.put(&s,rock_bytes)
    testing.expect_value(t,rock_err,store.Error.None)
    wood,_:=store_put_material(t,&s,&types,{80,2},tex,0.5)
    _,edited:=store_put_material(t,&s,&types,{80,2},tex,0.75)
    plain:=transmute([]u8)string("plain bytes")
    note,put_err:=store.put(&s,plain)
    testing.expect_value(t,put_err,store.Error.None)
    testing.expect_value(t,store.commit(&s),store.Error.None)
    r:Registry
    testing.expect(t,registry_init(&r,fmt.tprintf("%s/virtual",folder)))
    defer registry_destroy(&r)
    entries:=[]Registry_Store_Entry{
        {path="rock.mat",address=rock},{path="wood.mat",address=wood},{path="kept.mat",address=rock},
        {path="note.txt",address=note},{path="other.txt",address=note},
    }
    if !testing.expect_value(t,registry_store_set(&r,&s,entries),Error.None) {return}
    outside:=fmt.tprintf("%s/program.slang",folder)
    Case :: struct {path:string,data:[]u8,removed,kept:bool}
    cases:=[]Case{
        {path="rock.mat",data=rock_bytes},                       // the store has it as memory had it
        {path="wood.mat",data=edited,kept=true},                 // an edit the store has not
        {path="gone.mat",removed=true},                          // removed and gone from the store
        {path="kept.mat",removed=true,kept=true},                // removed and still in the store
        {path="note.txt",data=plain},                            // the same bytes
        {path="other.txt",data=transmute([]u8)string("x"),kept=true},
        {path=outside,data=plain,kept=true},                     // no file of the root
    }
    for c in cases {
        e:=registry_memory_remove(&r,c.path) if c.removed else registry_memory_set(&r,c.path,c.data)
        testing.expectf(t,e==.None,"%s: %v",c.path,e)
    }
    dropped,error:=registry_store_settle(&r)
    testing.expect_value(t,error,Error.None)
    testing.expect_value(t,dropped,3)
    for c in cases {
        _,held:=registry_memory_find(&r,c.path)
        testing.expectf(t,held==c.kept,"%s held: %v",c.path,held)
    }
    file,found:=registry_find_path(&r,"rock.mat")
    testing.expect(t,found && file.time==registry_store_time(rock),"the store answers for what was dropped")
}

@(test)
ui_source_resolves_dependencies_after_indexing_and_replacement :: proc(t:^testing.T) {
    s,folder,opened:=store_test_open(t,"ui-source")
    if !opened {return}
    defer store.close(&s)
    r:Registry
    registry_init(&r,folder)
    defer registry_destroy(&r)
    source :: " \n\t"+`{"version":1,"id":"00000000000000010000000000000001","use":["widget.ui","widget.ui"],"nodes":[{"image":{"texture":"icon.tex"}}]}`
    widget :: `{"version":1,"id":"00000000000000020000000000000001","nodes":[]}`
    other :: `{"version":1,"id":"00000000000000030000000000000001","nodes":[]}`
    addr,put:=store.put(&s,transmute([]u8)string(source))
    if !testing.expect_value(t,put,store.Error.None) {return}
    testing.expect_value(t,registry_store_set(&r,&s,{{path="hud.ui",address=addr}}),Error.None)
    file,found:=registry_find(&r,{1,1})
    if !testing.expect(t,found && file.ui_source && file.kind==KIND_UI && file.kind_version==UI_SOURCE_VERSION) {return}
    read,e:=registry_read(&r,file.path,context.temp_allocator)
    testing.expect(t,e==.None && string(read)==source && file.content_hash==base.hash64(read))
    testing.expect_value(t,len(registry_dependencies(&r,file)),0)
    types:Types;types_init(&types);defer types_destroy(&types)
    tex:=store_put_texture(t,&s,&types,{4,1},16,0x42)
    testing.expect_value(t,registry_store_set(&r,&s,{{path="hud.ui",address=addr},{path="icon.tex",address=tex}}),Error.None)
    closure:=make([dynamic]u32,context.temp_allocator)
    for text,i in ([]string{widget,other}) {
        testing.expect_value(t,registry_memory_set(&r,"widget.ui",transmute([]u8)text),Error.None)
        id:=base.Asset_Id{u64(i+2),1}
        file,_=registry_find(&r,{1,1})
        testing.expect(t,slice.equal(registry_dependencies(&r,file),[]base.Asset_Id{id,{4,1}}))
        testing.expect_value(t,len(registry_dependents(&r,id)),1)
        registry_closure(&r,file.id,&closure)
        testing.expect_value(t,len(closure),2)
    }
    testing.expect_value(t,len(registry_dependents(&r,{2,1})),0)
    index:=fmt.tprintf("%s/index",folder)
    if !testing.expect(t,registry_save(&r,index)) {return}
    loaded:Registry;registry_init(&loaded,folder);defer registry_destroy(&loaded)
    if !testing.expect_value(t,registry_load(&loaded,index),Error.None) {return}
    testing.expect_value(t,registry_memory_remove(&loaded,"widget.ui"),Error.None)
    file,found=registry_find(&loaded,{1,1})
    testing.expect(t,found && file.ui_source && slice.equal(registry_dependencies(&loaded,file),[]base.Asset_Id{{4,1}}))
    for bad in ([]string{"{}","{",`{"version":1,"id":"bad"}`,source+"x",source+"\xff",
        `{"id":"00000000000000010000000000000001"}`,`{"version":1}`,
        `{"version":2,"id":"00000000000000010000000000000001"}`,
        `{"version":"1","id":"00000000000000010000000000000001"}`,
        `{"version":1,"version":1,"id":"00000000000000010000000000000001"}`,
    }) {
        testing.expect_value(t,registry_memory_set(&r,"bad.ui",transmute([]u8)bad),Error.None)
        broken,known:=registry_find_path(&r,"bad.ui")
        testing.expect(t,known && broken.state==.Broken)
    }
}

@(test)
ui_source_builtin_fonts_need_no_asset_path :: proc(t:^testing.T) {
    for name in ([?]string{"regular","medium","semibold","mono","mono.font"}) {
        raw:=fmt.tprintf(`{{"version":1,"id":"00000000000000010000000000000001","styles":{{"label":{{"font":"%s"}}}}}}`,name)
        file:Registry_File
        testing.expect_value(t,ui_source_probe(&file,transmute([]u8)raw),Error.None)
        testing.expect_value(t,file.ui_paths=="",name!="mono.font")
    }
}
