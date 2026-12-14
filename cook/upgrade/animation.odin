package upgrade

import "mirai:asset"
import "mirai:std/base"

// Both editable keys and cooked streams in .anim 6 are absolute.
@(private)
animation_6 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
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
        base_clip:u32,
    }
    table,found:=asset.document_table(doc,"clips")
    if !found || len(doc.tables[table].columns)!=1 {return .Invalid}
    asset.document_column_convert(doc,c.types,table,0,Animation_Clip) or_return
    return .None
}
