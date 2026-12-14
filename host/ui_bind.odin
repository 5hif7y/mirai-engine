package host

import "base:runtime"
import "core:strings"
import "mirai:core"
import "mirai:std/base"

// The default of a @(storage,host) with this sole field registers @namespace.path.
// Resolve uses only the project schema so the offline check runs the same parser.
UI_Bind_Provider :: struct {
    namespace:string,
    resolve:proc(info:^core.World_Info,path:string) -> (UI_Bind,bool),
}

UI_Bind_Value :: struct #raw_union {number:f32,count:i64,flag:bool}

UI_Bind :: struct {
    kind:enum u8 {Number,Count,Flag},
    read:proc(world:core.World_Read,entity:core.Entity,key:int,set:^core.Record_Set) -> (UI_Bind_Value,bool),
    key:int, // provider key, or the resolved row of record
    record:typeid, // optional core.Record(T)
    name:u64, // name_hash of its row
    generation:u32,
    resolved:bool,
}

ui_bind_type :: proc(binding:UI_Bind) -> ^runtime.Type_Info {
    switch binding.kind {
    case .Number: return type_info_of(f32)
    case .Count:  return type_info_of(i64)
    case .Flag:   return type_info_of(bool)
    }
    return nil
}

ui_bind_resolve :: proc(info:^core.World_Info,path:string) -> (binding:UI_Bind,ok:bool) {
    if info==nil || len(path)<4 || path[0]!='@' {return}
    dot:=strings.index_byte(path,'.')
    if dot<=1 || dot==len(path)-1 {return}
    provider:UI_Bind_Provider
    for &s in info.storages {
        if !provider_is(&s,.Shared,UI_Bind_Provider) {continue}
        candidate:UI_Bind_Provider
        s.default(&candidate)
        if candidate.namespace!=path[1:dot] {continue}
        if provider.resolve!=nil || candidate.resolve==nil {return}
        provider=candidate
    }
    if provider.resolve==nil {return}
    for i:=1;i<len(path);i+=1 {
        c:=path[i]
        if c=='.' && path[i-1]!='.' && i+1<len(path) {continue}
        if c!='_' && !(c>='a' && c<='z' || c>='A' && c<='Z' || c>='0' && c<='9') {return}
    }
    binding=provider.resolve(info,path[dot+1:]) or_return
    return binding,binding.read!=nil
}

// A name must select exactly one row. Never keep a pointer across a record reload.
ui_bind_read :: proc(b:^UI_Bind,w:core.World_Read,e:core.Entity,set:^core.Record_Set=nil) -> (UI_Bind_Value,bool) {
    if b==nil || b.read==nil {return {},false}
    if b.record!=nil {
        if set==nil {return {},false}
        if !b.resolved || b.generation!=set.generation {
            b.resolved,b.generation,b.key=true,set.generation,-1
            for &row,i in set.rows {
                if base.name_hash(base.text_get(row.name[:]))!=b.name {continue}
                if b.key>=0 {b.key=-1;break}
                b.key=i
            }
        }
        if b.key<0 || b.key>=len(set.rows) {return {},false}
    }
    return b.read(w,e,b.key,set)
}
