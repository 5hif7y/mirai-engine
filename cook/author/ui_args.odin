package author

import "core:fmt"
import masset "mirai:asset"
import "mirai:core"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:ui"

Tree_Args :: struct {
    using source:ui.Tree_Args,
    types:^masset.Types,
    registry:^masset.Registry,
    assets:Assets,
    info:^core.World_Info,
    texts:^Texts,
}

document_start :: proc(args:^Tree_Args) {
    args.declared_nodes=false
    args.user=args
    if args.reading.assets.resolve==nil && args.assets.registry!=nil {args.reading.assets=masset.registry_assets(args.assets.registry)}
    args.load=proc(user:rawptr,id:base.Asset_Id) -> (lib:ui.Doc_Lib,problem:string) {
        args:=(^Tree_Args)(user)
        if chain:=doc_reaches(args.assets,id,args.asset);chain!="" {
            return {},fmt.tprintf("uses this file back, a cycle: %s",chain)
        }
        if loaded,ok:=doc_lib_read(args.assets,id,context.temp_allocator);ok {return loaded,""}
        return {},fmt.tprintf("could not load '%s'",doc_path(args.assets,id))
    }
    if args.texts!=nil {
        args.localize=proc(user:rawptr,key,text:string) -> (result,problem:string) {
            t:=(^Tree_Args)(user).texts
            result=key
            if key=="" {
                if text=="" {return "","\"\" makes the key from the text of the node, and it has none"}
                result=texts_key(t,text)
            }
            if text!="" {problem=texts_set(t,result,t.languages[0],text)}
            return
        }
    }
}

document_apply :: proc(args:^Tree_Args,r:^ui.Records,root:int,text:string) -> (made,removed:int,ok:bool) {
    document_start(args)
    libs:=doc_libs(args,r)
    args.libs=&libs
    defer args.libs=nil
    made,removed,ok=ui.tree_source_apply(args,r,root,text)
    if ok && args.info!=nil && args.declared_nodes {ok=document_paths_check(args,r,root)}
    return
}

// The params of a reading, read against the assets, the types of the game
// and its texts.
tree_args :: proc(reading:^ui.Reading,a:Assets,info:^core.World_Info,texts:^Texts) -> (args:Tree_Args,ok:bool) {
    args.reading,args.info,args.texts=reading,info,texts
    if a.registry!=nil {args.types,args.registry,args.assets=a.types,a.registry,a}
    args.keys,args.values,ok=ui.tree_object(reading,reading.raw,"params")
    return
}

// The row of the node a name or "#row" names; -1 after failing the reading.
tree_row :: proc(reading:^ui.Reading,r:^ui.Records,name,what:string) -> int {
    if len(name)>1 && name[0]=='#' {
        row:=0
        for c in name[1:] {
            if c<'0' || c>'9' {row=-1;break}
            row=row*10+int(c-'0')
        }
        if row>=0 && row<len(r.nodes) {return row}
        ui.reading_failf(reading,"%s: the .ui has %d nodes; #row counts from #0",what,len(r.nodes))
        return -1
    }
    for &n,i in r.nodes {if serial.text_field(n.name[:])==name {return i}}
    ui.reading_failf(reading,"%s: the .ui has no node named '%s'; ui.inspect lists them, and #row names one without a name",what,name)
    return -1
}

// The row of the node a key names; -1 when absent (or failed: ok false).
tree_arg_row :: proc(args:^ui.Tree_Args,r:^ui.Records,key:string) -> (row:int,ok:bool) {
    name,found,read:=ui.tree_arg_string(args,key)
    if !read {return -1,false}
    if !found || name=="" {return -1,true}
    row=tree_row(args.reading,r,name,key)
    return row,row>=0
}
