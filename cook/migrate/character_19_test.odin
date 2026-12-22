package migrate

import "core:testing"
import "mirai:asset"
import "mirai:std/base"

@(test)
character_19_searches_the_clips_of_the_body_in_the_rows_it_had :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    Before :: struct {modes:u32,clip:[64]u8 `mirai:"text"`,fade:f32}
    After :: struct {modes:u32,clip:[64]u8 `mirai:"text"`,fade:f32,search:u8}
    types:asset.Types
    asset.types_init(&types)
    rows:=[?]Before{{modes=2,fade=-1},{modes=4,fade=.3}}
    base.text_set(rows[0].clip[:],"walk")
    doc:asset.Document
    asset.document_init(&doc,CHARACTER_KIND,{1,2})
    doc.kind_version=18
    _,put:=asset.document_put(&doc,&types,"chooser",rows[:])
    testing.expect_value(t,put,asset.Error.None)
    bytes,wrote:=asset.document_bytes(&doc)
    testing.expect_value(t,wrote,asset.Error.None)
    blob,opened:=asset.blob_open(bytes)
    testing.expect_value(t,opened,asset.Error.None)
    moved,error:=character_19(&blob)
    if !testing.expect_value(t,error,asset.Error.None) {return}
    file:asset.Asset
    testing.expect_value(t,asset.asset_open(&file,moved),asset.Error.None)
    testing.expect_value(t,file.blob.header.kind_version,u16(19))
    got,read:=asset.asset_rows(&file,&types,"chooser","",After,whole=true)
    if !testing.expect(t,read==.None && len(got)==2) {return}
    for row,i in got {
        testing.expect(t,row.modes==rows[i].modes && row.clip==rows[i].clip && row.fade==rows[i].fade && row.search==0)
    }
}
