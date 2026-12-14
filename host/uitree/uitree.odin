package uitree

import "base:runtime"
import "core:strings"
import "core:fmt"
import "mirai:asset"
import anim "mirai:std/anim"
import "mirai:std/base"
import "mirai:ui"

Stamp :: struct {id:base.Asset_Id,size,time:i64}

// The .ui asset: the records of ui.Tree_Data in the tables asset/ui.odin
// names. Here because this is where both packages are linked.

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

// The records of a .ui: the file itself where it stores them as this build
// lays them out, copies the asset owns otherwise. A table the file lacks is
// empty. Nothing in them is checked: ui.tree_load does it.
view :: proc(a:^asset.Asset,types:^asset.Types) -> (data:ui.Tree_Data,error:asset.Error) {
    asset.kind_check(a,asset.KIND_UI,asset.UI_VERSION) or_return
    rows :: proc(a:^asset.Asset,types:^asset.Types,name:string,$T:typeid) -> ([]T,asset.Error) {
        if _,found:=asset.asset_table(a,name);!found {return nil,.None}
        return asset.asset_rows(a,types,name,"",T)
    }
    data.states=rows(a,types,asset.UI_TABLE_STATES,ui.Tree_State) or_return
    data.sets=rows(a,types,asset.UI_TABLE_SETS,ui.Tree_State) or_return
    data.nodes=rows(a,types,asset.UI_TABLE_NODES,ui.Tree_Node) or_return
    data.styles=rows(a,types,asset.UI_TABLE_STYLES,ui.Node_Style) or_return
    data.variants=rows(a,types,asset.UI_TABLE_VARIANTS,ui.Tree_Style_Variant) or_return
    data.components=rows(a,types,asset.UI_TABLE_COMPONENTS,ui.Tree_Component) or_return
    data.overrides=rows(a,types,asset.UI_TABLE_OVERRIDES,ui.Tree_Override) or_return
    data.images=rows(a,types,asset.UI_TABLE_IMAGES,ui.Tree_Image) or_return
    data.anims=rows(a,types,asset.UI_TABLE_ANIMS,ui.Tree_Anim) or_return
    data.tracks=rows(a,types,asset.UI_TABLE_TRACKS,ui.Tree_Track) or_return
    data.keys=rows(a,types,asset.UI_TABLE_KEYS,anim.Keyframe) or_return
    data.parts=rows(a,types,asset.UI_TABLE_PARTS,ui.Anim) or_return
    data.anim_sets=rows(a,types,asset.UI_TABLE_ANIM_SETS,ui.Anim_Set) or_return
    data.fonts=rows(a,types,asset.UI_TABLE_FONTS,ui.Tree_Font) or_return
    data.style_infos=rows(a,types,asset.UI_TABLE_STYLE_INFOS,ui.Tree_Style_Info) or_return
    data.grid_sizes=rows(a,types,asset.UI_TABLE_GRID_SIZES,ui.Size) or_return
    data.responsive=rows(a,types,asset.UI_TABLE_RESPONSIVE,ui.Responsive_Rule) or_return
    data.grid_tracks=rows(a,types,asset.UI_TABLE_GRID_TRACKS,ui.Grid_Tracks) or_return
    data.tokens=rows(a,types,asset.UI_TABLE_TOKENS,ui.Tree_Token) or_return
    data.token_uses=rows(a,types,asset.UI_TABLE_TOKEN_USES,ui.Tree_Token_Use) or_return
    data.params=rows(a,types,asset.UI_TABLE_PARAMS,ui.Tree_Param) or_return
    data.text=rows(a,types,asset.UI_TABLE_TEXT,u8) or_return
    return data,.None
}

// imports for whoever has the registry of a project and the types of
// its assets without the assets of an application.
load_imports :: proc(registry:^asset.Registry,types:^asset.Types,data:ui.Tree_Data,files:^[dynamic]Stamp=nil,allocator:=context.temp_allocator) -> (imports:[]ui.Tree_Data,ok:bool) {
    loader:=UI_Loader{registry=registry,types=types,files=files,allocator=allocator}
    return ui_imports(&loader,data)
}

@(private)
UI_Loader :: struct {
    registry:^asset.Registry,
    types:^asset.Types,
    files:^[dynamic]Stamp,
    allocator:runtime.Allocator,
    stack:[ui.TREE_DEPTH]base.Asset_Id,
    depth:int,
    loaded:[dynamic]ui.Doc_Lib,
    problem:string,
    sources:map[base.Asset_Id]string,
}

// Source and cooked trees borrow the caller's load arena, including every imported widget.
read :: proc(registry:^asset.Registry,types:^asset.Types,id:base.Asset_Id,files:^[dynamic]Stamp=nil,allocator:=context.temp_allocator) -> (data:ui.Tree_Data,imports:[]ui.Tree_Data,ok:bool) {
    loader:=UI_Loader{registry=registry,types=types,files=files,allocator=allocator}
    return ui_read_file(&loader,id)
}

// Keep the full source diagnostic for checks, including the import chain.
read_checked :: proc(registry:^asset.Registry,types:^asset.Types,id:base.Asset_Id) -> (data:ui.Tree_Data,imports:[]ui.Tree_Data,problem:string) {
    loader:=UI_Loader{registry=registry,types=types,allocator=context.temp_allocator}
    ok:bool
    data,imports,ok=ui_read_file(&loader,id)
    if !ok {problem=loader.problem if loader.problem!="" else "its file cannot be read"}
    return
}

// Preview unsaved source with the same import stack and cycle checks as a registered file.
read_source :: proc(registry:^asset.Registry,types:^asset.Types,id:base.Asset_Id,text:string,allocator:=context.temp_allocator,sources:map[base.Asset_Id]string=nil) -> (data:ui.Tree_Data,imports:[]ui.Tree_Data,problem:string) {
    loader:=UI_Loader{registry=registry,types=types,allocator=allocator,stack={0=id},depth=1,sources=sources}
    return source(&loader,id,text)
}

@(private)
source :: proc(l:^UI_Loader,id:base.Asset_Id,text:string) -> (data:ui.Tree_Data,imports:[]ui.Tree_Data,problem:string) {
    reading:=ui.Reading{allocator=l.allocator,raw=text,assets=asset.registry_assets(l.registry)}
    ok:bool
    data,imports,ok=ui.tree_source_read(&reading,{asset=id,user=l,load=ui_load_widget})
    if !ok {problem=reading.problem if reading.problem!="" else "the interface could not be loaded"}
    return
}

@(private)
ui_read_file :: proc(l:^UI_Loader,id:base.Asset_Id) -> (data:ui.Tree_Data,imports:[]ui.Tree_Data,ok:bool) {
    if l.depth>=len(l.stack) {l.problem="widget nesting is too deep";return}
    for open in l.stack[:l.depth] {if open==id {l.problem="uses this file back, a cycle";return}}
    record,found:=asset.registry_find(l.registry,id)
    if !found || record.kind!=asset.KIND_UI {return}
    l.stack[l.depth]=id
    l.depth+=1
    defer l.depth-=1
    bytes:[]u8
    if text,staged:=l.sources[id];staged {
        bytes=transmute([]u8)text
    } else {
        error:asset.Error
        bytes,error=asset.registry_read(l.registry,record.path,l.allocator)
        if error!=.None {return}
    }
    if record.ui_source {
        tree,linked,why:=source(l,id,strings.trim_space(string(bytes)))
        if why!="" {
            message,err:=strings.clone(fmt.tprintf("%s: %s",record.path,why),l.allocator)
            l.problem=message if err==nil else ui.READING_MEMORY
        }
        return tree,linked,why==""
    }
    file:asset.Asset
    if asset.asset_take(&file,bytes,l.allocator)!=.None || file.blob.header.id!=id || !asset.blob_verify_hash(&file.blob) {return}
    error:asset.Error
    data,error=view(&file,l.types)
    if error!=.None || !ui.tree_strings_valid(data) {return}
    imports,ok=ui_imports(l,data)
    return
}

@(private)
ui_imports :: proc(l:^UI_Loader,data:ui.Tree_Data) -> (imports:[]ui.Tree_Data,ok:bool) {
    for component,i in data.components {
        if component.widget=={} {continue}
        if imports==nil {
            err:runtime.Allocator_Error
            imports,err=make([]ui.Tree_Data,len(data.components),l.allocator)
            if err!=nil {return}
        }
        lib,problem:=ui_load_widget(l,component.widget)
        if problem!="" {return}
        imports[i]=lib.linked
    }
    return imports,true
}

file_name :: proc(path:string) -> string {
    name:=path[strings.last_index_byte(path,'/')+1:]
    if dot:=strings.last_index_byte(name,'.');dot>0 {name=name[:dot]}
    return name
}

@(private)
ui_load_widget :: proc(user:rawptr,id:base.Asset_Id) -> (lib:ui.Doc_Lib,problem:string) {
    l:=(^UI_Loader)(user)
    if known:=ui.doc_lib_of(l.loaded[:],id);known!=nil {return known^,""}
    data,imports,ok:=ui_read_file(l,id)
    if !ok {return {},l.problem if l.problem!="" else "the widget could not be read"}
    record,_:=asset.registry_find(l.registry,id)
    if l.files!=nil {append(l.files,Stamp{id=id,size=record.size,time=record.time})}
    lib.id,lib.name=id,file_name(record.path)
    lib.linked,ok=ui.tree_link(data,imports,l.allocator)
    lib.data=data
    if !ok {return {},"the widget could not be linked"}
    if l.loaded.allocator.procedure==nil {l.loaded.allocator=l.allocator}
    if _,err:=append(&l.loaded,lib);err!=nil {return {},ui.READING_MEMORY}
    return
}

validate :: proc(data:ui.Tree_Data,imports:[]ui.Tree_Data,allocator:=context.allocator) -> asset.Error {
    for component in data.components {if component.widget=={} {return .Invalid}}
    if _,valid:=ui.tree_validate(data.nodes,data.text);!valid {return .Invalid}
    linked,linked_ok:=ui.tree_link(data,imports)
    if !linked_ok {return .Invalid}
    textures:=make([]u32,len(linked.images),context.temp_allocator)
    fonts:=make([]u8,len(linked.fonts),context.temp_allocator)
    probe:ui.Widget_Tree
    if !ui.tree_load(&probe,linked,{textures=textures,fonts=fonts},allocator) {return .Invalid}
    ui.tree_destroy(&probe)
    return .None
}
