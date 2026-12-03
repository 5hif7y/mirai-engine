package upgrade

import "core:mem"
import "core:strings"
import "mirai:asset"
import "mirai:std/base"
import "mirai:std/serial"

// Scene 5 to 6: Mesh_Renderer held a material for each of eight slots, zero
// keeping the one the mesh came with. It holds one now, shown in place of
// every material of its mesh, and what an entity shows slot by slot is its
// Material_Slots.
//
//   - A shape shows the material its first slot had.
//   - A mesh whose every slot had one same material holds it in its renderer;
//     how many slots it has is read from the mesh, and one of a single slot is
//     the common case.
//   - Any other mesh that had a material in some slot takes a Material_Slots
//     with them where they were, as one whose mesh is not found does: a slot
//     left empty keeps the material of the mesh, as it did.
//
// An instance that fixed a slot over its prefab fixes the same slot of its
// Material_Slots, which it holds whether or not its prefab does, or the
// material of its renderer.
@(private)
scene_5 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    s:asset.Scene
    asset.scene_from_document(&s,c.types,doc,5) or_return
    defer asset.scene_destroy(&s)
    scene_5_slots(&s,c) or_return
    return scene_give_back(&s,doc)
}

// The document of a scene a step read goes back to whoever runs the steps, with the records
// of the scene in it: without room for them it is no scene, and the step did not run.
@(private)
scene_give_back :: proc(s:^asset.Scene,doc:^asset.Document) -> asset.Error {
    asset.scene_records_put(s) or_return
    doc^=s.doc
    s.doc={}
    return .None
}

@(private="file")
scene_5_slots :: proc(s:^asset.Scene,c:^Context) -> asset.Error {
    SLOTS_5 :: 8
    Shape :: enum u8 {None,Cube,Sphere,Cylinder,Cone,Capsule,Plane,Prism,Pyramid}
    Renderer_5 :: struct {mesh:base.Asset_Id,shape:Shape,materials:[SLOTS_5]base.Asset_Id,shadows:bool}
    Mesh_Renderer :: struct {mesh,material:base.Asset_Id,shape:Shape,shadows:bool}
    Material_Slots :: struct {materials:[asset.MESH_MAX_SLOTS]base.Asset_Id}
    RENDERER :: "Mesh_Renderer"
    SLOTS :: "Material_Slots"

    table,found:=asset.scene_component(s,RENDERER)
    if !found {return .None}
    stored:=s.doc.tables[table].columns[1].type
    if s.doc.schema.types[stored].kind!=.Struct || serial.schema_field(&s.doc.schema,stored,base.name_hash("materials"))==nil {return .None}
    if _,taken:=asset.document_table(&s.doc,SLOTS);taken {return .Invalid}

    allocator:=s.doc.allocator
    count:=s.doc.tables[table].rows
    old,no_old:=make([]Renderer_5,count,allocator);defer delete(old,allocator)
    renderers,no_renderers:=make([]Mesh_Renderer,count,allocator);defer delete(renderers,allocator)
    slots,no_slots:=make([dynamic]Material_Slots,allocator);defer delete(slots)
    slot_rows,no_rows:=make([dynamic]u32,allocator);defer delete(slot_rows)
    slotted:=make(map[base.Entity_Id]bool,allocator);defer delete(slotted)
    if no_old!=nil || no_renderers!=nil || no_slots!=nil || no_rows!=nil {return .Out_Of_Memory}
    index,known:=asset.types_index(c.types,Renderer_5)
    if !known {return .Out_Of_Memory}
    migration:serial.Migration
    migration_error:=serial.migration_init(&migration,&s.doc.schema,stored,&c.types.schema,index,allocator)
    defer serial.migration_destroy(&migration)
    if migration_error!=.None {return migration_error==.Out_Of_Memory?.Out_Of_Memory:.Invalid}
    // A field a file older still did not store reads as the renderer started then.
    start:=Renderer_5{shape=.Cube,shadows=true}
    serial.value_read(&migration,raw_data(old),s.doc.tables[table].columns[1].data,count,&start)

    rows,no_copy:=mem.make_slice([]u32,count,allocator);defer delete(rows,allocator)
    if no_copy!=nil {return .Out_Of_Memory}
    copy(rows,mem.slice_data_cast([]u32,s.doc.tables[table].columns[0].data))
    ids:=asset.scene_ids(s)
    for &o,at in old {
        renderers[at]={mesh=o.mesh,shape=o.shape,shadows=o.shadows}
        last:=-1
        for material,slot in o.materials {
            if material!={} {last=slot}
        }
        if last<0 {continue}
        if o.mesh=={} {
            renderers[at].material=o.materials[0]
            continue
        }
        // One material from the first slot to the last given, over every slot the mesh has.
        whole:=true
        for material in o.materials[:last+1] {whole&&=material==o.materials[0]}
        if of_mesh,read:=mesh_slots(c,o.mesh);whole && read && last+1>=max(of_mesh,1) {
            renderers[at].material=o.materials[0]
            continue
        }
        given:Material_Slots
        copy(given.materials[:],o.materials[:])
        if _,e:=append(&slots,given);e!=nil {return .Out_Of_Memory}
        if _,e:=append(&slot_rows,rows[at]);e!=nil {return .Out_Of_Memory}
        slotted[ids[rows[at]]]=true
    }
    asset.document_column_convert(&s.doc,c.types,table,1,Mesh_Renderer) or_return
    asset.scene_fill(s,RENDERER,rows,renderers) or_return
    if len(slots)>0 {asset.scene_fill(s,SLOTS,slot_rows[:],slots[:]) or_return}

    // What the instances fixed of the materials of a renderer, said of where they are now.
    renderer_hash,slots_hash:=base.name_hash(RENDERER),base.name_hash(SLOTS)
    moved,no_moved:=make([dynamic]asset.Override,allocator);defer delete(moved)
    if no_moved!=nil {return .Out_Of_Memory}
    left:=0
    for &override in s.overrides {
        path:=serial.text_field(override.path[:])
        of_slots:=override.component==renderer_hash && override.kind==.Field && (path=="materials" || strings.has_prefix(path,"materials["))
        whole:=override.component==renderer_hash && (override.kind==.Added || override.kind==.Field && path=="")
        if of_slots || whole {
            if _,e:=append(&moved,override);e!=nil {return .Out_Of_Memory}
        }
        if of_slots {continue}
        s.overrides[left]=override
        left+=1
    }
    resize(&s.overrides,left)
    held:=make(map[base.Entity_Id]bool,allocator);defer delete(held)
    for &override in moved {
        path:=serial.text_field(override.path[:])
        if !slotted[override.entity] {
            if override.kind==.Field && path!="" {asset.scene_override_add(s,override.entity,renderer_hash,"material") or_return}
            continue
        }
        // Its Material_Slots is its own where its prefab holds none, and the slot it fixed where it does.
        if !held[override.entity] {
            asset.scene_override_add(s,override.entity,slots_hash,"",.Added) or_return
            held[override.entity]=true
        }
        if override.kind==.Field {asset.scene_override_add(s,override.entity,slots_hash,path) or_return}
    }
    return .None
}
