package upgrade

import "core:testing"
import "mirai:asset"
import "mirai:std/base"

@(test)
animation_6_keeps_absolute_clips_and_their_stream_offsets :: proc(t:^testing.T) {
    Animation_Root :: struct {
        bone:[512]u8 `mirai:"text"`,
        translation,rotation:bool,
    }
    Animation_Clip :: struct {
        name:[64]u8 `mirai:"text"`,
        first_track,track_count,first_marker,marker_count:u32,
        root:Animation_Root,
        skeleton:base.Asset_Id,
        stream,stream_bytes:u32,
    }
    types:asset.Types;asset.types_init(&types);defer asset.types_destroy(&types)
    doc:asset.Document
    asset.document_init(&doc,asset.KIND_ANIMATION,{44,55});defer asset.document_destroy(&doc)
    doc.kind_version=6
    rows:=[2]Animation_Clip{{track_count=2},{first_track=2,stream=50,stream_bytes=77,skeleton={4,8}}}
    base.text_set(rows[0].name[:],"walk")
    base.text_set(rows[1].name[:],"lean")
    base.text_set(rows[1].root.bone[:],"hip")
    rows[1].root.rotation=true
    _,put:=asset.document_put(&doc,&types,"clips",rows[:])
    if !testing.expect_value(t,put,asset.Error.None) {return}
    old,encode:=asset.document_bytes(&doc);defer delete(old)
    if !testing.expect_value(t,encode,asset.Error.None) {return}
    c:=Context{types=&types}
    out,changed,error:=bytes(old,&c,steps());defer delete(out)
    if !testing.expect(t,changed && error==.None) {return}
    file:asset.Asset
    if !testing.expect_value(t,asset.asset_open(&file,out),asset.Error.None) {return}
    defer asset.asset_close(&file)
    clips,read:=asset.asset_rows(&file,&types,"clips","",asset.Animation_Clip)
    if !testing.expect(t,read==.None && len(clips)==2) {return}
    testing.expect(t,file.blob.header.kind_version==7 && clips[0].base_clip==0 && clips[1].base_clip==0)
    testing.expect(t,clips[1].stream==50 && clips[1].stream_bytes==77 && clips[1].skeleton==rows[1].skeleton)
    testing.expect(t,clips[1].root.rotation && clips[1].root.bone==rows[1].root.bone && clips[1].name==rows[1].name)
    _,again,err:=bytes(out,&c,steps())
    testing.expect(t,!again && err==.None)
}
