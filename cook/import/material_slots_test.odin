package importer

import "core:fmt"
import "core:strings"
import "core:testing"
import "mirai:asset"
import "mirai:std/base"

@(test)
oversized_material_parts_keep_source_ids_and_local_triangles :: proc(t:^testing.T) {
    mesh:=Imported_Mesh{
        vertices=make([]asset.Vertex,69*3,context.temp_allocator),
        indices=make([]u32,69*3,context.temp_allocator),
        slots=make([]Imported_Slot,69,context.temp_allocator),
        submeshes=make([]Submesh,69,context.temp_allocator),
        skin=make([]asset.Skin_Vertex,69*3,context.temp_allocator),
        morphs=[]asset.Morph_Target{{count=2}},
        morph_deltas=[]asset.Morph_Delta{{vertex=0},{vertex=69*3-1}},
    }
    for &slot,i in mesh.slots {
        slot.id=u32(100+i)
        mesh.submeshes[i]={first_index=u32(i*3),index_count=3,slot=u32(i)}
        for j in 0..<3 {
            at:=i*3+j
            mesh.indices[at]=u32(at)
            mesh.vertices[at]={position={f32(i),f32(j),0},material=u32(i)}
        }
    }
    for first:=0;first<len(mesh.slots);first+=asset.MESH_MAX_SLOTS {
        end:=min(first+asset.MESH_MAX_SLOTS,len(mesh.slots))
        part,ok,error:=mesh_material_part(mesh,first,end,context.temp_allocator)
        if !testing.expect(t,ok && error==nil) {return}
        testing.expect_value(t,part.slots[0].id,mesh.slots[first].id)
        testing.expect_value(t,len(part.vertices),3*(end-first))
        testing.expect_value(t,len(part.skin),len(part.vertices))
        testing.expect_value(t,part.bounds_min.x,f32(first))
        testing.expect_value(t,part.bounds_max.x,f32(end-1))
        for sub,i in part.submeshes {
            testing.expect_value(t,sub.slot,u32(i))
            testing.expect_value(t,part.vertices[part.indices[sub.first_index]].material,u32(i))
        }
        testing.expect_value(t,part.morphs[0].count,u32(first==0 || end==69))
        if end==69 {testing.expect_value(t,part.morph_deltas[0].vertex,u32(len(part.vertices)-1))}
    }
    mesh.indices[0]=max(u32)
    _,ok,error:=mesh_material_part(mesh,0,32,context.temp_allocator)
    testing.expect(t,!ok && error==nil)
}

// The label of a slot is the name of its material where it fits, and else its
// start with a hash of the whole name.
@(test)
long_material_names_keep_distinct_slot_labels :: proc(t:^testing.T) {
    a63:=strings.repeat("a",63,context.temp_allocator)
    a52:=a63[:52]
    Case :: struct {name,start:string,cut:bool}
    for c in ([]Case{
        {"","",false},
        {"Hull","Hull",false},
        {a63,a63,false},
        {fmt.tprintf("%sa",a63),a63[:53],true},
        {fmt.tprintf("%s\u00f1%s",a52,a63),a52,true}, // the cut falls inside the character
        {strings.repeat("\x80",72,context.temp_allocator),"",true},
    }) {
        label:[64]u8
        slot_label_set(label[:],c.name)
        got:=base.text_get(label[:])
        testing.expectf(t,len(got)<len(label) && strings.has_prefix(got,c.start) && len(got)==len(c.start)+(10 if c.cut else 0),"%q: %q",c.name,got)
    }

    // Two names of 72 bytes that differ after byte 63, through an import.
    root,assets,s:=test_assets(t,"slot-labels")
    if root=="" {return}
    names:=[2]string{fmt.tprintf("%s_wreck_01",a63),fmt.tprintf("%s_wreck_02",a63)}
    testing.expect(t,len(names[0])==72 && len(names[1])==72)
    labels:[2][2]asset.Material_Slot
    for &stored in labels {
        model:=model_source(t,assets,"wreck",import_version(0))
        model.nodes=nil
        mesh:=&model.meshes[0]
        mesh.vertices=make([]asset.Vertex,8,context.temp_allocator)
        mesh.indices=make([]u32,12,context.temp_allocator)
        mesh.slots=make([]Imported_Slot,2,context.temp_allocator)
        mesh.submeshes=make([]Submesh,2,context.temp_allocator)
        for name,i in names {
            for corner,at in ([4][2]f32{{0,0},{1,0},{1,1},{0,1}}) {
                v:=test_vertex({corner.x,corner.y,f32(i)},{0,0,1},corner)
                v.material=u32(i)
                mesh.vertices[i*4+at]=v
            }
            for corner,at in ([6]u32{0,1,2,0,2,3}) {mesh.indices[i*6+at]=u32(i*4)+corner}
            mesh.slots[i]={id=u32(i+1),label=name,material=-1}
            mesh.submeshes[i]={first_index=u32(i*6),index_count=6,slot=u32(i),bounds_min={0,0,f32(i)},bounds_max={1,1,f32(i)}}
        }
        mesh.bounds_max={1,1,1}
        _,error:=import_write(&model,{store=s,root=root,documents=assets,textures=.Uncompressed,rebuild=true},context.temp_allocator)
        if !testing.expectf(t,error.code==.None,"%s",error.message) {return}
        types:asset.Types;asset.types_init(&types,context.temp_allocator)
        file:asset.Asset
        if !testing.expect_value(t,asset.asset_load(&file,fmt.tprintf("%s/wreck/SM_Crate.mesh",assets)),asset.Error.None) {return}
        defer asset.asset_close(&file)
        view,invalid:=asset.mesh_view(&file,&types)
        if !testing.expect_value(t,invalid,asset.Error.None) || !testing.expect_value(t,len(view.slots),2) {return}
        copy(stored[:],view.slots)
    }
    testing.expect(t,labels[0]==labels[1],"the same names give the same labels")
    first,second:=base.text_get(labels[0][0].label[:]),base.text_get(labels[0][1].label[:])
    testing.expectf(t,first!=second && first[:53]==a63[:53] && second[:53]==a63[:53],"%q and %q",first,second)
}

// A file that holds a name without its final NUL is still found by that name.
@(test)
a_name_that_fills_its_field_is_the_name_it_was_cut_from :: proc(t:^testing.T) {
    name:=strings.repeat("n",72,context.temp_allocator)
    full,cut:[64]u8
    copy(full[:],name)
    asset.text_set(cut[:],name)
    testing.expect(t,text_is(full[:],name) && text_is(cut[:],name))
    testing.expect(t,!text_is(full[:],"n") && !text_is(cut[:],name[:62]))
}
