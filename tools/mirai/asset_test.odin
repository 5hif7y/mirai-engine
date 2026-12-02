package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:testing"
import "mirai:asset"
import "mirai:std/base"

// mirai asset ls of a folder inside the assets of a project lists only its files and finds
// their dependencies anywhere in those assets; one that is nowhere is still missing.
@(test)
asset_ls_of_a_subfolder_finds_dependencies_elsewhere_in_the_project :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    project:=base.test_folder(t,"asset-ls")
    if project=="" {return}
    assets:=fmt.tprintf("%s/assets",project)
    os.make_directory_all(fmt.tprintf("%s/sub",assets))
    os.make_directory_all(fmt.tprintf("%s/other",assets))
    types:asset.Types;asset.types_init(&types);defer asset.types_destroy(&types)
    pixels:[16]u8
    texture:=base.Asset_Id{1,1}
    testing.expect_value(t,asset.texture_save(fmt.tprintf("%s/other/b.tex",assets),&types,{id=texture,width=2,height=2,format=.RGBA8,mips={pixels[:]}}),asset.Error.None)
    material:=asset.MATERIAL_DEFAULTS
    material.maps.base_color.texture=texture
    testing.expect_value(t,asset.material_save(fmt.tprintf("%s/sub/a.mat",assets),&types,{id={2,2},info=material}),asset.Error.None)
    testing.expect_value(t,asset_ls("",{fmt.tprintf("%s/sub",assets)}),0)
    testing.expect_value(t,asset_ls("",{assets}),0)

    material.maps.base_color.texture={9,9}
    testing.expect_value(t,asset.material_save(fmt.tprintf("%s/sub/lost.mat",assets),&types,{id={3,3},info=material}),asset.Error.None)
    sub:=fmt.tprintf("%s/sub",assets)
    testing.expect_value(t,asset_ls("",{sub}),1)
    testing.expect_value(t,asset_ls("",{sub,"--json"}),1)
    r:asset.Registry
    asset.registry_init(&r,assets)
    defer asset.registry_destroy(&r)
    testing.expect_value(t,asset.registry_scan(&r),asset.Error.None)
    data,encoded:=json.marshal(asset_listing(&r,"sub"))
    if !testing.expect_value(t,encoded,nil) {return}
    listed:Asset_Listing
    if !testing.expect_value(t,json.unmarshal(data,&listed),nil) {return}
    if testing.expect_value(t,len(listed.assets),2) && testing.expect_value(t,len(listed.missing),1) {
        testing.expect_value(t,listed.assets[0].path,"sub/a.mat")
        testing.expect_value(t,listed.assets[0].dependency_count,u32(1))
        testing.expect_value(t,listed.missing[0].path,"sub/lost.mat")
        testing.expect_value(t,listed.missing[0].id,"00000000000000090000000000000009")
    }
    testing.expect_value(t,asset_rm("",{fmt.tprintf("%s/other/b.tex",assets)}),1)
    testing.expect_value(t,asset_rm("",{fmt.tprintf("%s/sub/a.mat",assets)}),0)
    testing.expect_value(t,asset_rm("",{fmt.tprintf("%s/other/b.tex",assets)}),0)
    testing.expect_value(t,asset_ls("",{fmt.tprintf("%s/other",assets)}),0)
}

@(test)
asset_rm_a_row_updates_later_references_and_refuses_a_live_reference :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"asset-rm")
    if folder=="" {return}
    file:=fmt.tprintf("%s/test.native",folder)
    types:asset.Types
    asset.types_init(&types)
    defer asset.types_destroy(&types)
    doc:asset.Document
    asset.document_init(&doc,asset.fourcc("TST"),{1,2})
    defer asset.document_destroy(&doc)
    ids:=[3]u64{11,22,33}
    table,_:=asset.document_put(&doc,&types,"items",ids[:])
    doc.tables[table].key=0
    refs:=[1]u32{2}
    ref,_:=asset.document_put(&doc,&types,"refs",refs[:])
    doc.tables[ref].columns[0].ref=table
    if !testing.expect_value(t,asset.document_save(&doc,file),asset.Error.None) {return}
    if !testing.expect_value(t,asset_rm("",{file,"items[@b]"}),0) {return}
    before,_:=os.read_entire_file(file,context.temp_allocator)
    testing.expect_value(t,asset_rm("",{file,"items[@21]"}),1)
    testing.expect_value(t,asset_rm("",{file,"items[0].bad"}),1)
    after,_:=os.read_entire_file(file,context.temp_allocator)
    testing.expect(t,string(before)==string(after))
    changed:asset.Document
    if !testing.expect_value(t,asset.document_load(&changed,file),asset.Error.None) {return}
    defer asset.document_destroy(&changed)
    shifted,error:=asset.document_locate(&changed,"refs[0]")
    testing.expect_value(t,error,asset.Locate_Error.None)
    testing.expect_value(t,shifted.bytes[0],u8(1))
    kept,found:=asset.document_locate(&changed,"items[@21]")
    testing.expect_value(t,found,asset.Locate_Error.None)
    testing.expect_value(t,kept.row,1)
}
