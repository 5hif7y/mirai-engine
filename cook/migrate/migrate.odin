package migrate

import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "mirai:asset"
import "mirai:ui"
import "mirai:cook/workspace"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"

// Each step returns a complete binary asset in the per-file arena.
Step :: struct {
    kind:asset.Fourcc,
    from,to:u16,
    migrate:proc(old:^asset.Blob) -> ([]u8,asset.Error),
}

STEPS :: [?]Step{
    {asset.KIND_UI,24,25,interface_upgrade},
    {asset.KIND_UI,25,26,interface_upgrade},
    {asset.Fourcc(u32('C')|u32('H')<<8|u32('A')<<16|u32('R')<<24),16,17,character_17},
}

@(private)
interface_upgrade :: proc(old:^asset.Blob) -> (bytes:[]u8,error:asset.Error) {
    doc:asset.Document
    asset.document_for_migration(&doc,old.data,asset.KIND_UI,old.header.kind_version) or_return
    defer asset.document_destroy(&doc)
    types:asset.Types
    asset.types_init(&types)
    defer asset.types_destroy(&types)
    for name in ([4]string{asset.UI_TABLE_NODES,asset.UI_TABLE_OVERRIDES,
                          asset.UI_TABLE_ANIM_SETS,asset.UI_TABLE_PARAMS}) {
        table,found:=asset.document_table(&doc,name)
        if !found {continue}
        columns:=doc.tables[table].columns
        if len(columns)!=1 || columns[0].name!="" {return nil,.Invalid}
        switch name {
        case asset.UI_TABLE_NODES:
            asset.document_column_convert(&doc,&types,table,0,ui.Tree_Node) or_return
        case asset.UI_TABLE_OVERRIDES:
            asset.document_column_convert(&doc,&types,table,0,ui.Tree_Override) or_return
        case asset.UI_TABLE_PARAMS:
            asset.document_column_convert(&doc,&types,table,0,ui.Tree_Param) or_return
        case asset.UI_TABLE_ANIM_SETS:
            asset.document_column_convert(&doc,&types,table,0,ui.Anim_Set) or_return
        }
    }
    doc.kind_version=old.header.kind_version+1
    return asset.document_bytes(&doc)
}

// Extend the stored row schema without importing the animation plugin into the CLI.
@(private)
character_17 :: proc(old:^asset.Blob) -> (bytes:[]u8,error:asset.Error) {
    file:asset.Asset
    asset.asset_open(&file,old.data) or_return
    defer asset.asset_close(&file)
    doc:asset.Document
    asset.document_from_asset(&doc,&file) or_return
    defer asset.document_destroy(&doc)
    doc.kind_version=17
    if table,found:=asset.document_table(&doc,"chooser");found {
        chooser:=&doc.tables[table]
        if len(chooser.columns)!=1 || chooser.columns[0].name!="" || chooser.rows>128 {
            return nil,.Invalid
        }
        s:=&file.schema
        index:=chooser.columns[0].type
        row:=s.types[index]
        if row.kind!=.Struct || row.count==0 || row.default!=nil ||
            serial.schema_field(s,index,base.name_hash("filters"))!=nil {return nil,.Invalid}
        name,ok:=serial.schema_add(s,[32]u8)
        if !ok {return nil,.Out_Of_Memory}
        number,added:=serial.schema_add(s,f32)
        if !added {return nil,.Out_Of_Memory}
        flag,registered:=serial.schema_add(s,bool)
        if !registered {return nil,.Out_Of_Memory}
        filter,defined:=serial.schema_type_add(s,{name="Chooser_Filter",kind=.Struct,size=44,align=4},
            {{name="name",type=name,flags={.Text}},{name="min",type=number,offset=32},
             {name="max",type=number,offset=36},{name="min_open",type=flag,offset=40},
             {name="max_open",type=flag,offset=41}})
        if !defined {return nil,.Out_Of_Memory}
        filters,listed:=serial.schema_type_add(s,{kind=.Array,elem=filter,count=4,size=176,align=4})
        if !listed {return nil,.Out_Of_Memory}
        fields,err:=make([]serial.Field,int(row.count)+1)
        if err!=nil {return nil,.Out_Of_Memory}
        defer delete(fields)
        copy(fields,serial.schema_fields(s,index))
        last:=fields[row.count-1]
        layout:=s.types[filters]
        at:=mem.align_forward_int(int(last.offset+s.types[last.type].size),int(layout.align))
        fields[row.count]={name="filters",type=filters,offset=u32(at)}
        row.align=max(row.align,layout.align)
        row.size=u32(mem.align_forward_int(at+int(layout.size),int(row.align)))
        next,extended:=serial.schema_type_add(s,row,fields)
        if !extended {return nil,.Out_Of_Memory}
        asset.document_column_retype(&doc,table,0,s,next) or_return
    }
    return asset.document_bytes(&doc)
}

// Only the project's own files are writable. Plugin manifests supply the
// current versions of plugin kinds without loading their libraries.
run :: proc(p:^project.Project) -> (rewritten:int,problem:string) {
    steps:=STEPS
    return run_steps(p,steps[:])
}

@(private)
run_steps :: proc(p:^project.Project,steps:[]Step) -> (rewritten:int,problem:string) {
    if p==nil || p.root=="" {return 0,"missing project root"}
    lock,taken,holder,_:=workspace.lock_take(workspace.writer_path(p.root),"mirai migrate")
    if !taken {return 0,fmt.tprintf("cannot take the workspace lock in %s (%s)",p.root,holder)}
    defer workspace.lock_release(&lock)
    root:=project.folder_path(p.root,.Assets,context.temp_allocator)
    if !os.exists(root) {return}
    registry:asset.Registry
    if !asset.registry_init(&registry,root) {return 0,"out of memory for the asset index"}
    defer asset.registry_destroy(&registry)
    if err:=asset.registry_scan(&registry);err!=.None {return 0,asset.error_text(err)}
    for &file in registry.files {
        if file.state==.Other || file.ui_source {continue}
        path:=project.path(root,file.path,allocator=context.temp_allocator)
        if file.state==.Broken {
            _,err:=asset.header_load(path)
            if err==.None {err=.Corrupt}
            return rewritten,fmt.tprintf("%s: %s",file.path,asset.file_error_text(err,path))
        }
        info,known:=asset.kind_info(file.kind)
        if !known {
            for index in p.active {
                for &kind in p.plugins[index].manifest.asset_kinds {
                    if kind.version!=0 && asset.fourcc(base.text_get(kind.kind[:]))==file.kind {
                        info.name,info.version=base.text_get(kind.extension[:]),kind.version
                    }
                }
            }
        }
        if info.version==0 {return rewritten,fmt.tprintf("%s: unknown asset kind, version mismatch (v%d)",file.path,file.kind_version)}
        if file.kind_version==info.version {continue}
        err:=rewrite(path,&file,info.version,steps)
        if err==.Version {
            return rewritten,fmt.tprintf("%s: %s",file.path,asset.version_mismatch(info.name,info.version,file.kind_version))
        }
        if err!=.None {return rewritten,fmt.tprintf("%s: %s",file.path,asset.error_text(err))}
        rewritten+=1
    }
    return
}

// Intermediate versions stay in memory. A missing or failed step never
// publishes a partial migration, and a second pass sees the current version.
@(private)
rewrite :: proc(path:string,file:^asset.Registry_File,current:u16,steps:[]Step) -> asset.Error {
    if file.kind_version>current || int(current-file.kind_version)>len(steps) {return .Version}
    arena:virtual.Arena
    if virtual.arena_init_growing(&arena)!=nil {return .Out_Of_Memory}
    defer virtual.arena_destroy(&arena)
    context.allocator=virtual.arena_allocator(&arena)
    context.temp_allocator=context.allocator
    data,read:=serial.file_read(path,limit=asset.DEFAULT_MEMORY_LIMIT)
    if read==.Out_Of_Memory {return .Out_Of_Memory}
    if read==.Too_Large {return .Too_Large}
    if read!=.None {return .IO}
    version:=file.kind_version
    for {
        blob:=asset.blob_open(data) or_return
        if blob.header.kind!=file.kind || blob.header.kind_version!=version {return .Version}
        if blob.header.id!=file.id || blob.header.owner!=file.owner {return .Invalid}
        if !asset.blob_verify_hash(&blob) {return .Hash}
        if version==current {break}
        next:^Step
        for &step in steps {
            if step.kind!=file.kind || step.from!=version {continue}
            if next!=nil || step.to!=version+1 || step.migrate==nil {return .Version}
            next=&step
        }
        if next==nil {return .Version}
        data=next.migrate(&blob) or_return
        version=next.to
    }
    return .None if serial.file_write_atomic(path,data)==.None else .IO
}
