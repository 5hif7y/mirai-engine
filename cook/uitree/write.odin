package ui_cook

import "mirai:asset"
import "mirai:std/base"
import "mirai:ui"

validate :: proc(data:ui.Tree_Data,imports:[]ui.Tree_Data,
                 allocator:=context.allocator) -> asset.Error {
    for component in data.components {if component.widget=={} {return .Invalid}}
    if _,valid:=ui.tree_validate(data.nodes,data.text);!valid {return .Invalid}
    linked,linked_ok:=ui.tree_link(data,imports)
    if !linked_ok {return .Invalid}
    textures,texture_error:=make([]u32,len(linked.images),context.temp_allocator)
    fonts,font_error:=make([]u8,len(linked.fonts),context.temp_allocator)
    if texture_error!=nil || font_error!=nil {return .Out_Of_Memory}
    probe:ui.Widget_Tree
    if !ui.tree_load(&probe,linked,{textures=textures,fonts=fonts},allocator) {return .Invalid}
    ui.tree_destroy(&probe)
    return .None
}

// A document with the records of a tree. .Invalid for records ui.tree_load
// would refuse: what is written always loads. imports: the records of the
// widgets its components name, as ui.tree_link takes them.
document :: proc(doc:^asset.Document,types:^asset.Types,id:base.Asset_Id,data:ui.Tree_Data,imports:[]ui.Tree_Data={},allocator:=context.allocator) -> asset.Error {
    validate(data,imports,allocator) or_return
    asset.document_init(doc,asset.KIND_UI,id,allocator)
    doc.kind_version=asset.UI_VERSION
    error:=tables(doc,types,data)
    if error!=.None {asset.document_destroy(doc)}
    return error
}

tables :: proc(doc:^asset.Document,types:^asset.Types,data:ui.Tree_Data) -> asset.Error {
    asset.document_put(doc,types,asset.UI_TABLE_STATES,data.states) or_return
    asset.document_put(doc,types,asset.UI_TABLE_SETS,data.sets) or_return
    asset.document_put(doc,types,asset.UI_TABLE_NODES,data.nodes,{}) or_return
    asset.document_put(doc,types,asset.UI_TABLE_STYLES,data.styles) or_return
    asset.document_put(doc,types,asset.UI_TABLE_VARIANTS,data.variants) or_return
    asset.document_put(doc,types,asset.UI_TABLE_COMPONENTS,data.components) or_return
    asset.document_put(doc,types,asset.UI_TABLE_OVERRIDES,data.overrides) or_return
    asset.document_put(doc,types,asset.UI_TABLE_IMAGES,data.images) or_return
    asset.document_put(doc,types,asset.UI_TABLE_ANIMS,data.anims) or_return
    asset.document_put(doc,types,asset.UI_TABLE_TRACKS,data.tracks) or_return
    asset.document_put(doc,types,asset.UI_TABLE_KEYS,data.keys) or_return
    asset.document_put(doc,types,asset.UI_TABLE_PARTS,data.parts) or_return
    asset.document_put(doc,types,asset.UI_TABLE_ANIM_SETS,data.anim_sets) or_return
    asset.document_put(doc,types,asset.UI_TABLE_FONTS,data.fonts) or_return
    asset.document_put(doc,types,asset.UI_TABLE_STYLE_INFOS,data.style_infos) or_return
    asset.document_put(doc,types,asset.UI_TABLE_GRID_SIZES,data.grid_sizes) or_return
    asset.document_put(doc,types,asset.UI_TABLE_RESPONSIVE,data.responsive) or_return
    asset.document_put(doc,types,asset.UI_TABLE_GRID_TRACKS,data.grid_tracks) or_return
    asset.document_put(doc,types,asset.UI_TABLE_TOKENS,data.tokens) or_return
    asset.document_put(doc,types,asset.UI_TABLE_TOKEN_USES,data.token_uses) or_return
    asset.document_put(doc,types,asset.UI_TABLE_PARAMS,data.params) or_return
    asset.document_put(doc,types,asset.UI_TABLE_TEXT,data.text,{.Bulk}) or_return
    return .None
}

// The bytes of the file of a tree, in allocator; .Invalid as document.
encode :: proc(types:^asset.Types,id:base.Asset_Id,data:ui.Tree_Data,imports:[]ui.Tree_Data={},allocator:=context.allocator) -> (bytes:[]u8,error:asset.Error) {
    doc:asset.Document
    document(&doc,types,id,data,imports,allocator) or_return
    defer asset.document_destroy(&doc)
    return asset.document_bytes(&doc,allocator)
}

save :: proc(path:string,types:^asset.Types,id:base.Asset_Id,data:ui.Tree_Data,imports:[]ui.Tree_Data={},allocator:=context.allocator) -> asset.Error {
    doc:asset.Document
    document(&doc,types,id,data,imports,allocator) or_return
    defer asset.document_destroy(&doc)
    return asset.document_save(&doc,path)
}
