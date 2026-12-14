package upgrade

import "mirai:asset"
import "mirai:std/serial"
import "mirai:ui"

// Only the fields v17 stored inline. The remaining columns migrate by name, including text.
@(private)
UI_Strings_17 :: struct {
    bind_text,bind_format,bind_value,bind_visible,bind_selected,bind_disabled:[128]u8,
    bind_items,bind_key,bind_image,bind_tint,bind_variant,data:[128]u8,
    variant,choice_name,initial,navigate,tag,accepts,ghost,draw,action:[64]u8,
    nav:[4][64]u8,
    fields:[4]struct {name:[32]u8,path:[128]u8},
}

@(private)
UI_Override_17 :: struct {values:UI_Strings_17}

@(private)
ui_17 :: proc(doc:^asset.Document,c:^Context) -> asset.Error {
    pool:=make([dynamic]u8,context.temp_allocator)
    if _,found:=asset.document_table(doc,asset.UI_TABLE_TEXT);found {
        asset.document_rows(doc,c.types,asset.UI_TABLE_TEXT,&pool) or_return
    }
    size:=len(pool)
    convert :: proc(doc:^asset.Document,types:^asset.Types,name:string,$Old,$New:typeid,pool:^[dynamic]u8,size:int) -> asset.Error {
        table,found:=asset.document_table(doc,name)
        if !found {return .None}
        old:=make([dynamic]Old,context.temp_allocator)
        rows:=make([dynamic]New,context.temp_allocator)
        asset.document_rows(doc,types,name,&old) or_return
        asset.document_rows(doc,types,name,&rows) or_return
        for &row,i in rows {
            n:^ui.Tree_Node
            src:^UI_Strings_17
            when New==ui.Tree_Node {n,src=&row,&old[i]} else {n,src=&row.values,&old[i].values}
            if u64(n.text.offset)+u64(n.text.length)>u64(size) {return .Invalid}
            add :: proc(pool:^[dynamic]u8,ref:^ui.Tree_String,field:[]u8) -> asset.Error {
                ref^=ui.tree_string_add(pool,serial.text_field(field))
                if ref.offset==max(u32) {return .Out_Of_Memory}
                return .None
            }
            add(pool,&n.bind_text,src.bind_text[:]) or_return
            add(pool,&n.bind_format,src.bind_format[:]) or_return
            add(pool,&n.bind_value,src.bind_value[:]) or_return
            add(pool,&n.bind_visible,src.bind_visible[:]) or_return
            add(pool,&n.bind_selected,src.bind_selected[:]) or_return
            add(pool,&n.bind_disabled,src.bind_disabled[:]) or_return
            add(pool,&n.bind_items,src.bind_items[:]) or_return
            add(pool,&n.bind_key,src.bind_key[:]) or_return
            add(pool,&n.bind_image,src.bind_image[:]) or_return
            add(pool,&n.bind_tint,src.bind_tint[:]) or_return
            add(pool,&n.bind_variant,src.bind_variant[:]) or_return
            add(pool,&n.data,src.data[:]) or_return
            add(pool,&n.variant,src.variant[:]) or_return
            add(pool,&n.choice_name,src.choice_name[:]) or_return
            add(pool,&n.initial,src.initial[:]) or_return
            add(pool,&n.navigate,src.navigate[:]) or_return
            add(pool,&n.tag,src.tag[:]) or_return
            add(pool,&n.accepts,src.accepts[:]) or_return
            add(pool,&n.ghost,src.ghost[:]) or_return
            add(pool,&n.draw,src.draw[:]) or_return
            add(pool,&n.action,src.action[:]) or_return
            for j in 0..<4 {
                add(pool,&n.nav[j],src.nav[j][:]) or_return
                add(pool,&n.fields[j].name,src.fields[j].name[:]) or_return
                add(pool,&n.fields[j].path,src.fields[j].path[:]) or_return
            }
        }
        asset.document_table_remove(doc,table)
        asset.document_put(doc,types,name,rows[:]) or_return
        return .None
    }
    convert(doc,c.types,asset.UI_TABLE_NODES,UI_Strings_17,ui.Tree_Node,&pool,size) or_return
    convert(doc,c.types,asset.UI_TABLE_OVERRIDES,UI_Override_17,ui.Tree_Override,&pool,size) or_return
    if table,found:=asset.document_table(doc,asset.UI_TABLE_TEXT);found {asset.document_table_remove(doc,table)}
    asset.document_put(doc,c.types,asset.UI_TABLE_TEXT,pool[:],{.Bulk}) or_return
    return .None
}
