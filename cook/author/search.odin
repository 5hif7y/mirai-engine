package author

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "mirai:asset"
import "mirai:std/serial"

Search_Match :: struct {asset,node,field,value:string}
Search_Result :: struct {matches:[]Search_Match,truncated:bool,unreadable:[]string,next_offset:int}

@(private)
Search :: struct {
    query,field,path:string,
    matches:[dynamic]Search_Match,
    allocator:runtime.Allocator,
    full:bool,
    skip:int,
}

// Keep only the matching strings. Scratch, including any decoded column,
// lives for one file. Mesh, image and sound payloads are never expanded.
asset_search :: proc(a:Assets,query,kind,field:string,offset:=0) -> (result:Search_Result,problem:string) {
    if offset<0 {return {},"offset must be nonnegative"}
    if query=="" {return {},"search needs a nonempty query"}
    if a.registry==nil {return {},"no assets folder"}
    keep:=context.temp_allocator
    s:=Search{skip=offset,query=query,field=field,allocator=keep,matches=make([dynamic]Search_Match,keep)}
    bad:=make([dynamic]string,keep)
    suffix:=kind
    if kind!="" && kind[0]!='.' {suffix=fmt.tprintf(".%s",kind)}
    arena:virtual.Arena
    if virtual.arena_init_growing(&arena)!=nil {return {},"out of memory"}
    defer virtual.arena_destroy(&arena)
    for &file in a.registry.files {
        if file.state!=.Asset || !strings.has_suffix(file.path,suffix) || asset.registry_outside(file.path) {continue}
        context.temp_allocator=virtual.arena_allocator(&arena)
        defer free_all(context.temp_allocator)
        s.path=file.path
        search_value(&s,"","path","path",file.path)
        if !s.full && !search_file(&s,a,&file) {append(&bad,file.path)}
        if s.full {break}
    }
    return {s.matches[:],s.full,bad[:],offset+len(s.matches) if s.full else 0},""
}

@(private)
search_file :: proc(s:^Search,a:Assets,file:^asset.Registry_File) -> bool {
    alloc:=context.temp_allocator
    w:serial.Writer
    serial.writer_init(&w,0,alloc)
    if strings.has_suffix(file.path,".ui") {
        records:Records
        if !records_read(a,file.id,&records,alloc) {return false}
        reading:=Reading{allocator=alloc}
        args:=Tree_Args{reading=&reading,types=a.types,registry=a.registry,assets=a,asset=file.id}
        libs:=doc_libs(&args,&records)
        document_write(&w,a.types,&records,-1,libs[:],a,nil)
        return search_text(s,&w,"","")
    }
    data,err:=asset.registry_read(a.registry,file.path,alloc)
    if err!=.None {return false}
    f:asset.Asset
    if asset.asset_open(&f,data,alloc)!=.None {return false}
    defer asset.asset_close(&f)
    for &table in f.tables {
        if .Bulk in table.flags || table.rows==0 {continue}
        for column,i in table.columns {
            cells,error:=asset.asset_column_data(&f,&table,i)
            if error!=.None {return false}
            for row in 0..<table.rows {
                if s.full {return true}
                serial.writer_reset(&w)
                serial.text_write(&w,&f.schema,column.type,cells[row*column.size:][:column.size],.Line,0,.Text in column.flags)
                key:=column.name if column.name!="" else table.name
                path:=path_join(fmt.tprintf("%s[%d]",table.name,row),column.name)
                if !search_text(s,&w,path,key) {return false}
            }
        }
    }
    return true
}

@(private)
search_text :: proc(s:^Search,w:^serial.Writer,path,key:string) -> bool {
    if w.overflow!=0 {return false}
    r:serial.Text_Reader
    serial.text_reader_init(&r,string(serial.writer_bytes(w)),context.temp_allocator)
    return search_walk(s,&r,path,key,"",0)
}

@(private)
search_walk :: proc(s:^Search,r:^serial.Text_Reader,path,key,owner:string,depth:int) -> bool {
    if depth>serial.TEXT_MAX_DEPTH {return false}
    node:=owner
    if serial.text_accept(r,'{') {
        if serial.text_accept(r,'}') {return true}
        for {
            name:=serial.text_string(r) or_return
            if !serial.text_expect(r,':') {return false}
            if name=="name" && serial.text_peek(r)=='"' {
                node=serial.text_string(r) or_return
                search_value(s,node,path_join(path,name),name,node)
            } else {search_walk(s,r,path_join(path,name),name,node,depth+1) or_return}
            if s.full {return true}
            if !serial.text_accept(r,',') {return serial.text_expect(r,'}')}
        }
    }
    if serial.text_accept(r,'[') {
        if serial.text_accept(r,']') {return true}
        for i:=0;;i+=1 {
            search_walk(s,r,fmt.tprintf("%s[%d]",path,i),key,node,depth+1) or_return
            if s.full {return true}
            if !serial.text_accept(r,',') {return serial.text_expect(r,']')}
        }
    }
    if serial.text_peek(r)=='"' {
        value:=serial.text_string(r) or_return
        search_value(s,node,path,key,value)
    } else {
        start:=r.offset
        serial.text_skip(r) or_return
        search_value(s,node,path,key,r.text[start:r.offset])
    }
    return true
}

@(private)
search_value :: proc(s:^Search,node,path,key,value:string) {
    if s.field!="" && s.field!=key {return}
    if !strings.contains(value,s.query) && !strings.contains(key,s.query) {return}
    if s.skip>0 {s.skip-=1;return}
    if len(s.matches)>=256 {s.full=true;return}
    snippet:=fmt.tprintf("%.508s...",value) if len(value)>512 else value
    append(&s.matches,Search_Match{s.path,strings.clone(node,s.allocator),strings.clone(path,s.allocator),strings.clone(snippet,s.allocator)})
}
