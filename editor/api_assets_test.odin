package editor

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "mirai:asset"
import "mirai:core"
import "mirai:editor/api"
import "mirai:host"
import "mirai:project"
import "mirai:std/base"
import mm "mirai:std/math"
import "mirai:std/serial"

@(private)
List_Lamp :: struct {
    tint:[3]f32 `mirai:"color"`,
    turn:mm.Quat,
    cone:f32 `mirai:"angle,min=0.1,max=1"`,
    age:f32 `mirai:"unit=s,readonly"`,
}
@(private)
@(test_world,editor="List_Editor")
List_World :: struct {
    using world:Test_World,
    lamps:core.Table(List_Lamp),
}
@(private) List_Editor :: struct {api:Api}

// component.list says what a field is in what it already reads: a color, a
// rotation, an angle in radians, read only when it is, and the comment of its
// line; no flags nor sizes. A read-only field is refused to the scene API.
@(test)
component_list_fields_say_their_kind_unit_and_description :: proc(t:^testing.T) {
    descriptions:=[1]core.Field_Description{{"cone","from its axis to the edge"}}
    info,described:=test_info(t,List_World)
    if !described {return}
    defer test_info_destroy(&info)
    info.tables[0].fields=descriptions[:]
    state:Api_State
    editor:=List_Editor{api={state=&state}}
    world:List_World
    if !testing.expect(t,core.world_init(&info,.World,&world,context.allocator)) {return}
    defer core.world_destroy(&info,.World,&world)
    session:=Session{info=&info,editor_world=&editor,edit_world=&world}
    api_schema_build(&session,&state)
    defer api_schema_free(&state)
    text:=api_fields_text(&state.schema,state.types[0])
    for part in ([]string{`{"path":"tint","type":"Color"}`,`{"path":"turn","type":"Quaternion"}`,`"unit":"rad","description":"from its axis to the edge"}`,`"unit":"s","read_only":true}`}) {
        testing.expectf(t,strings.contains(text,part),"%s in %s",part,text)
    }
    testing.expectf(t,!strings.contains(text,"flags") && !strings.contains(text,"size") && strings.count(text,"read_only")==1,"no flags, sizes nor read_only where it is false: %s",text)
    before:=List_Lamp{cone=0.5,age=3}
    after:=before
    after.cone=0.7
    testing.expect_value(t,read_only_written(&state.schema,state.types[0],mem.ptr_to_bytes(&before),mem.ptr_to_bytes(&after),""),"")
    after.age=4
    testing.expect_value(t,read_only_written(&state.schema,state.types[0],mem.ptr_to_bytes(&before),mem.ptr_to_bytes(&after),""),"age")
}

// The fields component.list gives of a type, as JSON without spaces.
api_fields_text :: proc(schema:^serial.Schema,type:serial.Type_Index,include_runtime:=false) -> string {
    fields:=make([dynamic]Api_Component_Field,context.temp_allocator)
    api_fields(schema,type,"",&fields,include_runtime)
    text,_:=serial.text_encode(struct{fields:[]Api_Component_Field}{fields[:]},.Line,context.temp_allocator,sparse=true)
    return api.json_compact(string(text))
}

@(test)
asset_list_filters_by_name_glob_sorts_and_defaults_to_64 :: proc(t:^testing.T) {
    root:=base.test_folder(t,"asset-list")
    if root=="" {return}
    assets_root:=project.path(root,"assets",allocator=context.temp_allocator)
    os.make_directory_all(assets_root)
    assets:host.Assets
    if !testing.expect(t,host.assets_init(&assets,{root=assets_root,capacity=128})) {return}
    defer host.assets_destroy(&assets)
    app:=host.App{assets=&assets,allocator=context.allocator}
    info,described:=test_info(t,List_World)
    if !described {return}
    defer test_info_destroy(&info)
    state:Api_State
    if !testing.expect_value(t,api.server_init(&state.server,{port=0}),api.Init_Error.None) {return}
    defer api.server_destroy(&state.server)
    editor:=List_Editor{api={state=&state}}
    world:List_World
    if !testing.expect(t,core.world_init(&info,.World,&world,context.allocator)) {return}
    defer core.world_destroy(&info,.World,&world)
    session:=Session{app=&app,info=&info,editor_world=&editor,edit_world=&world}
    api_assets_register(&session,&state)

    save_tex :: proc(t:^testing.T,assets:^host.Assets,assets_root,rel:string,id:base.Asset_Id,side:int) {
        full:=project.path(assets_root,rel,allocator=context.temp_allocator)
        os.make_directory_all(filepath.dir(full))
        pixels:=make([]u8,side*side*4,context.temp_allocator)
        rng:=u32(id[0]*2654435761~id[1]*2246822519~0x9e3779b9)
        if rng==0 {rng=1}
        for &b in pixels {
            rng~=rng<<13
            rng~=rng>>17
            rng~=rng<<5
            b=u8(rng)
        }
        testing.expect_value(t,asset.texture_save(full,&assets.types,{id=id,width=side,height=side,format=.RGBA8,mips={pixels}}),asset.Error.None)
    }
    save_mat :: proc(t:^testing.T,assets:^host.Assets,assets_root,rel:string,id,tex:base.Asset_Id) {
        full:=project.path(assets_root,rel,allocator=context.temp_allocator)
        os.make_directory_all(filepath.dir(full))
        m:=asset.MATERIAL_DEFAULTS
        m.maps.base_color.texture=tex
        testing.expect_value(t,asset.material_save(full,&assets.types,{id=id,info=m}),asset.Error.None)
    }

    // Create 70 assets: 3 named textures (varying sizes & used_by), 3 materials referencing them, plus 64 filler textures.
    id_huge:=base.Asset_Id{1,1}
    id_used2:=base.Asset_Id{1,2}
    id_used1:=base.Asset_Id{1,3}
    save_tex(t,&assets,assets_root,"chars/Hero_Armor.tex",id_huge,64)
    save_tex(t,&assets,assets_root,"chars/hero_face.tex",id_used2,16)
    save_tex(t,&assets,assets_root,"props/hero_statue.tex",id_used1,8)
    save_mat(t,&assets,assets_root,"mats/a_hero.mat",base.Asset_Id{2,1},id_used2)
    save_mat(t,&assets,assets_root,"mats/b_hero.mat",base.Asset_Id{2,2},id_used2)
    save_mat(t,&assets,assets_root,"mats/c_statue.mat",base.Asset_Id{2,3},id_used1)
    for i in 0..<64 {
        save_tex(t,&assets,assets_root,fmt.tprintf("z_filler/item_%02d.tex",i),base.Asset_Id{3,u64(i+1)},2)
    }

    Asset_Row :: struct {path:string,kind:string,size:int,used_by:int}
    Asset_Page :: struct {assets:[]Asset_Row,total,offset,shown:int}
    call_list :: proc(t:^testing.T,state:^Api_State,params:string) -> (page:Asset_Page,raw_text:string) {
        w:serial.Writer
        serial.writer_init(&w,0,context.temp_allocator)
        err,ok:=api.method_execute(&state.server,api.method_find(&state.server,"asset.list"),params,&w)
        testing.expectf(t,ok,"%s: %v",params,err)
        raw_text=string(serial.writer_bytes(&w))
        api_result_shape_expect(t,raw_text,Api_Asset_List)
        testing.expect(t,json.unmarshal_string(raw_text,&page,allocator=context.temp_allocator)==nil,raw_text)
        return
    }

    // 1. Default limit is 64 (not 256) and default sort is Path ascending.
    page,_:=call_list(t,&state,`{}`)
    testing.expect_value(t,page.total,70)
    testing.expect_value(t,page.shown,64)
    testing.expect_value(t,len(page.assets),64)
    for i in 1..<len(page.assets) {
        testing.expectf(t,page.assets[i-1].path<page.assets[i].path,"default Path sort broken at %d: %s vs %s",i,page.assets[i-1].path,page.assets[i].path)
    }

    // 2. Case-insensitive name glob: filename glob, substring glob, and path glob.
    by_name,_:=call_list(t,&state,`{"name":"*HERO*"}`)
    testing.expect_value(t,by_name.total,5)
    by_basename,_:=call_list(t,&state,`{"name":"hero_*"}`)
    testing.expect_value(t,by_basename.total,3)
    by_path,_:=call_list(t,&state,`{"name":"chars/hero*"}`)
    testing.expect_value(t,by_path.total,2)
    if len(by_path.assets)==2 {
        testing.expect_value(t,by_path.assets[0].path,"chars/Hero_Armor.tex")
        testing.expect_value(t,by_path.assets[1].path,"chars/hero_face.tex")
    }

    // 3. Sort by Size (largest first) with limit & offset.
    by_size,_:=call_list(t,&state,`{"kind":"texture","sort":"Size","limit":3}`)
    testing.expect_value(t,by_size.total,67)
    testing.expect_value(t,by_size.shown,3)
    if len(by_size.assets)==3 {
        testing.expect_value(t,by_size.assets[0].path,"chars/Hero_Armor.tex")
        testing.expect_value(t,by_size.assets[1].path,"chars/hero_face.tex")
        testing.expect_value(t,by_size.assets[2].path,"props/hero_statue.tex")
        testing.expect(t,by_size.assets[0].size>by_size.assets[1].size && by_size.assets[1].size>by_size.assets[2].size,"descending size")
    }

    // 4. Sort by Used_By (unused / fewest first) among the 3 hero textures.
    by_used,_:=call_list(t,&state,`{"name":"hero_*.tex","sort":"Used_By"}`)
    testing.expect_value(t,by_used.total,3)
    if len(by_used.assets)==3 {
        testing.expect_value(t,by_used.assets[0].path,"chars/Hero_Armor.tex")
        testing.expect_value(t,by_used.assets[0].used_by,0)
        testing.expect_value(t,by_used.assets[1].path,"props/hero_statue.tex")
        testing.expect_value(t,by_used.assets[1].used_by,1)
        testing.expect_value(t,by_used.assets[2].path,"chars/hero_face.tex")
        testing.expect_value(t,by_used.assets[2].used_by,2)
    }

    // 5. Paging over sorted results (offset=1, limit=1).
    paged,_:=call_list(t,&state,`{"name":"hero_*.tex","sort":"Used_By","offset":1,"limit":1}`)
    testing.expect_value(t,paged.total,3)
    testing.expect_value(t,paged.shown,1)
    if len(paged.assets)==1 {
        testing.expect_value(t,paged.assets[0].path,"props/hero_statue.tex")
    }
}
