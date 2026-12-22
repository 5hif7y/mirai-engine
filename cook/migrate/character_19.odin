package migrate

import "mirai:asset"
import "mirai:std/base"

@(private="file")
Filter_19 :: struct {name:[32]u8 `mirai:"text"`,min,max:f32,min_open,max_open:bool}
@(private="file")
Chooser_19 :: struct {
    fallback:bool,
    modes:u32,
    target:enum u8 {Database,Clip,Space},
    library:base.Asset_Id,
    clip:[64]u8 `mirai:"text"`,
    space:[32]u8 `mirai:"text"`,
    loop:bool,
    speed:f32,
    fade:f32,
    search:u8,
    filters:[6]Filter_19,
}

// A chooser row says which clips it searches: 0, those of the mode of the body, as before.
@(private)
character_19 :: proc(old:^asset.Blob) -> (bytes:[]u8,error:asset.Error) {
    file:asset.Asset
    asset.asset_open(&file,old.data) or_return
    defer asset.asset_close(&file)
    doc:asset.Document
    asset.document_from_asset(&doc,&file) or_return
    defer asset.document_destroy(&doc)
    types:asset.Types
    asset.types_init(&types)
    defer asset.types_destroy(&types)
    doc.kind_version=19
    _=character_convert(&doc,&types,"chooser",Chooser_19) or_return
    return asset.document_bytes(&doc)
}
