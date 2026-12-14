package author

import "core:fmt"
import "core:slice"
import "core:strings"
import "mirai:std/serial"
import "mirai:ui"

// All operations edit the caller's private records. Only a complete, valid
// result is written to disk, as one history step.
document_patch :: proc(args:^Tree_Args,r:^ui.Records,text:string) -> (made,removed:int,ok:bool) {
    document_start(args)
    reading:=args.reading
    schema:serial.Schema
    serial.schema_init(&schema,reading.allocator)
    args.schema=&schema
    defer args.schema=nil
    steps:=[]string{text}
    if strings.has_prefix(strings.trim_space(text),"[") {
        items:=ui.doc_items(reading,text,"patch") or_return
        steps=items[:]
    }
    if len(steps)==0 {ui.reading_fail(reading,"patch needs an operation");return}
    libs:=doc_libs(args,r)
    args.libs=&libs
    defer args.libs=nil
    for step,i in steps {
        operation:=args^
        operation.keys,operation.values,ok=ui.tree_object(reading,step,"patch")
        if !ok {return}
        before:=len(r.nodes)
        if !patch_step(&operation,r) {ok=ui.document_failed(reading,fmt.tprintf("patch[%d]",i));return}
        made+=max(len(r.nodes)-before,0)
        removed+=max(before-len(r.nodes),0)
    }
    for &n in r.nodes {ui.doc_style_family(r,&n)}
    ok=ui.document_widget_shape(reading,r) && document_paths_check(args,r,-1)
    return
}

@(private)
patch_step :: proc(args:^Tree_Args,r:^ui.Records) -> bool {
    reading:=args.reading
    op,value:="",""
    for key,i in args.keys {
        switch key {
        case "node","before":
        case "set","insert","move","remove","rename":
            if op!="" {return ui.doc_failed(reading,"one operation per object")}
            op,value=key,args.values[i]
        case: return ui.doc_failed(reading,"unknown key '%s'",key)
        }
        if slice.contains(args.keys[:i],key) {return ui.doc_failed(reading,"duplicate key '%s'",key)}
    }
    row:=tree_arg_row(args,r,"node") or_return
    before:=tree_arg_row(args,r,"before") or_return
    if row<0 && op!="insert" {return ui.doc_failed(reading,"node is required")}
    if before>=0 && op!="move" && op!="insert" {return ui.doc_failed(reading,"before needs move or insert")}
    switch op {
    case "remove":
        if strings.trim_space(value)!="true" {return ui.doc_failed(reading,"remove must be true")}
        records_delete(r,row)
    case "rename":
        name,valid:=ui.doc_string(reading,value)
        if !valid || name=="" || len(name)>=ui.TREE_NAME_CAPACITY || strings.index_byte(name,0)>=0 {return ui.doc_failed(reading,"rename needs a nonempty name")}
        if !ui.tree_name_free(reading,r,row,name) {return false}
        old:=r.nodes[row].name
        ui.tree_text_set(r.nodes[row].name[:],name)
        if records_rename(r,row,serial.text_field(old[:]))!=name {return ui.doc_failed(reading,"invalid name '%s'",name)}
    case "move":
        parent:=tree_arg_row(args,r,"move") or_return
        if before>=0 && int(r.nodes[before].parent)!=parent {return ui.doc_failed(reading,"before is not a child of the destination")}
        if records_place(r,row,parent,before)<0 {return ui.doc_failed(reading,"invalid move: check cycles, destination and capacity")}
    case "insert":
        if before>=0 && int(r.nodes[before].parent)!=row {return ui.doc_failed(reading,"before is not a child of node")}
        list:=fmt.tprintf("[%s]",value)
        decls:=make([dynamic]ui.Document_Node,reading.allocator)
        if !ui.document_nodes_read(args,r,list,-1,"insert",&decls) {return false}
        if len(decls)==0 {return ui.doc_failed(reading,"insert needs one node")}
        d:=decls[0]
        if d.name!="" && ui.document_row_of(r,d.name)>=0 {return ui.doc_failed(reading,"duplicate node '%s'",d.name)}
        at:int
        if d.kind==.Component {
            file:=doc_use_name(args.assets,d.widget,"widget")
            at=records_widget(r,row,d.widget,d.name if d.name!="" else file,file)
        } else {at=records_insert(r,row,d.kind)}
        if at<0 {return ui.doc_failed(reading,"node cannot hold this child")}
        if before>=0 {
            at=records_place(r,at,row,before)
            if at<0 {return ui.doc_failed(reading,"cannot insert here")}
        }
        ui.tree_text_set(r.nodes[at].name[:],d.name)
        _,_,valid:=ui.document_nodes_apply(args,r,at,list)
        return valid
    case "set":
        keys,values:=ui.tree_object(reading,value,"set") or_return
        out:serial.Writer
        serial.writer_init(&out,0,reading.allocator)
        w:=Doc_Write{out=&out,types=args.types,r=r,libs=args.libs[:],assets=args.assets,list=r.nodes[:row+1],texts=args.texts}
        document_node_write(&w,row)
        kept,original:=ui.tree_object(reading,string(serial.writer_bytes(&out)),"node") or_return
        d:=ui.Document_Node{kind=r.nodes[row].kind,path="set"}
        if d.kind==.Component {d.widget=r.components[r.nodes[row].component-1].widget}
        d.keys,d.values=make([dynamic]string,reading.allocator),make([dynamic]string,reading.allocator)
        for key,i in kept {
            if key=="columns" && slice.contains(keys[:],"grid_tracks") {continue}
            if !slice.contains(keys[:],key) {append(&d.keys,key);append(&d.values,original[i])}
        }
        for key,i in keys {
            if key=="name" || key=="kind" || key=="children" || slice.contains(keys[:i],key) {return ui.doc_failed(reading,"cannot set '%s' here",key)}
            if strings.trim_space(values[i])!="null" {append(&d.keys,key);append(&d.values,values[i])}
        }
        return ui.document_node_apply(args,r,row,&d)
    case: return ui.doc_failed(reading,"expected set, insert, move, remove or rename")
    }
    return true
}
