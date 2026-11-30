package render

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "mirai:asset"
import "mirai:core"
import "mirai:host"
import gpu "mirai:render"
import "mirai:std/base"

// An entity shows in each slot of its mesh the material its Material_Slots
// gives the slot, else that of its Mesh_Renderer, else the one the mesh came
// with: in any slot its mesh has, past the eighth too, and none it lacks.
// Without either it holds nothing of its own in the renderer.
@(test)
an_entity_shows_in_each_slot_what_its_slots_its_renderer_or_its_mesh_give :: proc(t:^testing.T) {
    // What an entity that shows its mesh as it came holds, and what one with overrides adds.
    #assert(size_of(Mesh_Renderer)==40 && size_of(Material_Slots)==asset.MESH_MAX_SLOTS*size_of(base.Asset_Id))
    root:=base.test_folder(t,"material-slots")
    if root=="" {return}
    folder:=fmt.tprintf("%s/assets",root)
    os.make_directory_all(folder)
    types:asset.Types;asset.types_init(&types);defer asset.types_destroy(&types)
    CAME,WHOLE,FIRST,LAST :: base.Asset_Id{1,1},base.Asset_Id{1,2},base.Asset_Id{1,3},base.Asset_Id{1,4}
    for id,i in ([4]base.Asset_Id{CAME,WHOLE,FIRST,LAST}) {
        info:=asset.MATERIAL_DEFAULTS
        info.roughness=f32(i+1)/8
        if !testing.expect_value(t,asset.material_save(fmt.tprintf("%s/m%d.mat",folder,i),&types,{id=id,info=info}),asset.Error.None) {return}
    }
    f:=new(Sync_Fixture);defer free(f)
    if !sync_fixture_init(t,f,folder) {return}
    defer sync_fixture_destroy(f)
    a,r:=&f.assets,&f.renderer
    rows:=[4]u32{host.assets_material_row(a,CAME),host.assets_material_row(a,WHOLE),host.assets_material_row(a,FIRST),host.assets_material_row(a,LAST)}
    host.assets_commit(a)
    if !testing.expect(t,rows[0]!=0 && rows[0]!=rows[1] && rows[1]!=rows[2] && rows[2]!=rows[3],"each material has its row") {return}
    // The cube of the fixture: a mesh of twelve slots, a triangle each, that came with one material.
    SLOTS :: 12
    vertices:[SLOTS*3]gpu.Mesh_Vertex
    indices:[SLOTS*3]u32
    for &v,i in vertices {
        v={position={f32(i/3)+f32(i%3)*0.5,0,f32(i%3%2)},normal={0,1,0},material=gpu.Material_Handle(rows[0]),slot=u32(i/3+1)}
        indices[i]=u32(i)
    }
    handle,added:=gpu.mesh_add(r,vertices[:],indices[:])
    if !testing.expect(t,added) {return}
    cube:=host.Assets_Mesh{handle=handle,vertex_count=SLOTS*3,index_count=SLOTS*3,bounds_max={SLOTS,0,1},slot_count=SLOTS}
    for &material in cube.slot_materials[:SLOTS] {material=CAME}
    a.shapes[.Cube]=cube
    e:=sync_cube(f,0)
    sync_frame(f)
    Give :: struct {slot:int,material:base.Asset_Id}
    cases:=[]struct{name:string,material:base.Asset_Id,gives:[]Give,shows:[SLOTS]base.Asset_Id}{
        {"its mesh as it came",{},nil,{0..<SLOTS=CAME}},
        {"the material of its renderer in every slot",WHOLE,nil,{0..<SLOTS=WHOLE}},
        {"a slot past the eighth alone",{},{{11,LAST}},{0..<11=CAME,11=LAST}},
        {"its slots over the material of its renderer",WHOLE,{{0,FIRST},{11,LAST}},{0=FIRST,1..<11=WHOLE,11=LAST}},
        {"a slot its mesh lacks gives nothing",{},{{SLOTS,LAST},{asset.MESH_MAX_SLOTS-1,LAST}},{0..<SLOTS=CAME}},
        {"its mesh as it came, again",{},nil,{0..<SLOTS=CAME}},
    }
    for c in cases {
        core.edit(&f.world.meshes,e).material=c.material
        slots:Material_Slots
        for give in c.gives {slots.materials[give.slot]=give.material}
        if slots!={} {core.add(&f.world.slots,e,slots)} else if core.has(&f.world.slots,e) {core.remove(&f.world.slots,e)}
        sync_frame(f)
        at:=instance_of(&f.sync,e)
        if !testing.expect(t,at>=0,c.name) {return}
        whole,given,_,held:=gpu.scene_instance_materials(r,u32(at))
        if !testing.expect(t,held,c.name) {return}
        static,_:=core.get(&f.world.meshes,e)
        for want,slot in c.shows {
            shown:=given[slot]>0?given[slot]-1:whole!=0?u32(whole):rows[0]
            testing.expectf(t,shown==host.assets_material_row(a,want),"%s: slot %d shows row %d, not that of %v",c.name,slot,shown,want)
            testing.expectf(t,slot_material(static,slots,&a.shapes[.Cube],slot)==want,"%s: slot_material of slot %d",c.name,slot)
        }
        for row in given[SLOTS:] {testing.expect(t,row==0,c.name)}
        // What it shows of its own is in the pool of the renderer, and nothing without overrides.
        testing.expectf(t,(r.scene.instances[at].material_values!=0)==(slots!={} && c.gives[0].slot<SLOTS),"%s: its words of the pool",c.name)
    }
    // A slot it does not have asks for none, whatever is given.
    testing.expect(t,slot_material({},{},nil,0)=={} && slot_material({},{},&a.shapes[.Cube],-1)=={} && slot_material({},{},&a.shapes[.Cube],asset.MESH_MAX_SLOTS)=={})
    // A shape shows the material of its renderer, or of its first slot.
    plain:=host.Assets_Mesh{}
    testing.expect(t,slot_material({material=WHOLE},{},&plain,0)==WHOLE && slot_material({material=WHOLE},{materials={0=FIRST}},&plain,0)==FIRST)
}

// What the renderer had no room for of what entities give their instances is a problem of the world.
@(test)
instances_drawn_without_their_values_are_a_problem_of_the_world :: proc(t:^testing.T) {
    problems:=new(core.Problems);defer free(problems)
    values_refused_report(problems,0)
    testing.expect_value(t,len(core.problems_list(problems)),0)
    values_refused_report(problems,3)
    values_refused_report(problems,3)
    found:=core.problem_find(problems,core.NONE,"render.instance_values")
    if testing.expect(t,found!=nil && len(core.problems_list(problems))==1) {
        testing.expect(t,strings.contains(core.problem_text(found),"3 instances are drawn without") && strings.contains(core.problem_text(found),"materials of slots"),core.problem_text(found))
    }
}
