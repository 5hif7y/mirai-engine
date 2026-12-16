package migrate

import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import "mirai:asset"
import "mirai:ui"
import "mirai:cook/workspace"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"

@(private)
sample :: proc(version:u16,value:u8) -> ([]u8,asset.Error) {
    w:serial.Writer
    serial.writer_init(&w)
    scratch:[dynamic]u8
    chunk:=asset.Build_Chunk{tag=asset.fourcc("DATA"),alignment=1,data=[]u8{value}}
    err:=asset.blob_build(&w,asset.fourcc("TEST"),version,{1,2},{3,4},{},{chunk},&scratch)
    return serial.writer_bytes(&w),err
}

@(test)
only_older_assets_follow_each_step_once_and_publish_the_final_version :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    root:=base.test_folder(t,"migrate")
    if root=="" {return}
    p:=project.Project{root=root,active=[]int{0},plugins=make([]project.Plugin,1)}
    kind:=&p.plugins[0].manifest.asset_kinds[0]
    base.text_set(kind.kind[:],"TEST")
    base.text_set(kind.extension[:],".test")
    kind.version=3
    folder:=project.folder_path(root,.Assets)
    if !testing.expect(t,os.make_directory_all(folder)==nil) {return}
    path:=project.path(folder,"example.test")
    steps:=[]Step{
        {asset.fourcc("TEST"),2,3,proc(old:^asset.Blob) -> ([]u8,asset.Error) {
            if old.data[len(old.data)-1]!=12 {return nil,.Invalid}
            return sample(3,123)
        }},
        {asset.fourcc("TEST"),1,2,proc(old:^asset.Blob) -> ([]u8,asset.Error) {
            if old.data[len(old.data)-1]!=1 {return nil,.Invalid}
            return sample(2,12)
        }},
    }
    for c in ([]struct{version:u16,value:u8,steps:[]Step,rewrites:int,mismatch:bool}{
        {3,123,steps,0,false},
        {1,1,steps,1,false},
        {2,12,steps,1,false},
        {1,1,[]Step{steps[1],{kind=asset.fourcc("ELSE")}},0,true}, // missing second step
        {1,1,nil,0,true},
        {4,1,steps,0,true},
        {0,1,steps,0,true},
    }) {
        before,err:=sample(c.version,c.value)
        if !testing.expect(t,err==.None && os.write_entire_file(path,before)==nil) {return}
        fixed:=time.unix(1670000000,0)
        testing.expect(t,os.change_times(path,fixed,fixed)==nil)
        count,problem:=run_steps(&p,c.steps)
        testing.expect_value(t,count,c.rewrites)
        testing.expectf(t,problem=="" && !c.mismatch || c.mismatch && strings.contains(problem,"version mismatch"),
                        "v%d: %s",c.version,problem)
        after,read:=os.read_entire_file(path,context.allocator)
        if !testing.expect(t,read==nil) {return}
        if c.rewrites==0 {
            stamp,_:=os.modification_time_by_path(path)
            testing.expect(t,stamp==fixed && slice.equal(before,after))
        } else {
            expected,_:=sample(3,123)
            testing.expect(t,slice.equal(expected,after))
            again,why:=run_steps(&p,steps)
            testing.expect(t,again==0 && why=="",why)
        }
    }
    lock,taken,_,_:=workspace.lock_take(workspace.writer_path(root),"another writer")
    if !testing.expect(t,taken) {return}
    defer workspace.lock_release(&lock)
    count,problem:=run(&p)
    testing.expect(t,count==0 && strings.contains(problem,"another writer"),problem)
}

@(test)
character_17_preserves_chooser_rows_and_adds_empty_filters :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    root:=base.test_folder(t,"migrate-character")
    if root=="" {return}
    p:=project.Project{root=root,active=[]int{0},plugins=make([]project.Plugin,1)}
    kind:=&p.plugins[0].manifest.asset_kinds[0]
    base.text_set(kind.kind[:],"CHAR")
    base.text_set(kind.extension[:],".character")
    kind.version=17
    folder:=project.folder_path(root,.Assets)
    if !testing.expect(t,os.make_directory_all(folder)==nil) {return}
    path:=project.path(folder,"rig.character")
    types:asset.Types
    asset.types_init(&types)
    doc:asset.Document
    asset.document_init(&doc,asset.fourcc("CHAR"),{1,2})
    doc.kind_version=16
    doc.owner={3,4}
    Row :: struct {
        fallback:bool,modes:u32,tags,exclude_tags:u64,
        min_speed,max_speed,min_angle,max_angle:f32,
        target:enum u8 {Database,Clip},library:base.Asset_Id,clip:[64]u8 `mirai:"text"`,
        loop:bool,speed:f32,interrupt:enum u8 {On_Change,Keep_Current,Force},fade:f32,priority:i16,
    }
    rows:=[2]Row{
        {modes=3,tags=9,min_speed=1,target=.Clip,library={5,6},speed=1,interrupt=.Force,priority=-2},
        {fallback=true,fade=-1},
    }
    base.text_set(rows[0].clip[:],"walk")
    _,err:=asset.document_put(&doc,&types,"chooser",rows[:])
    if !testing.expect(t,err==.None && asset.document_save(&doc,path)==.None) {return}
    count,problem:=run(&p)
    if !testing.expect(t,count==1 && problem=="",problem) {return}
    file:asset.Asset
    if !testing.expect_value(t,asset.asset_load(&file,path),asset.Error.None) {return}
    testing.expect(t,file.blob.header.kind_version==17 && file.blob.header.owner==doc.owner &&
        file.blob.header.id==doc.id && asset.blob_verify_hash(&file.blob))
    Filters :: [4]struct {name:[32]u8 `mirai:"text"`,min,max:f32,min_open,max_open:bool}
    Updated :: struct {
        row:Row `mirai:"inline"`,
        filters:Filters,
    }
    chooser,found:=asset.asset_table(&file,"chooser")
    if !testing.expect(t,found && len(chooser.columns)==1) {return}
    filters:=serial.schema_field(&file.schema,chooser.columns[0].type,base.name_hash("filters"))
    expected,known:=asset.types_index(&types,Filters)
    testing.expect(t,known && filters!=nil && file.hashes[filters.type]==types.hashes[expected])
    migrated,read:=asset.asset_rows(&file,&types,"chooser","",Updated,whole=true)
    if !testing.expect(t,read==.None && len(migrated)==len(rows)) {return}
    for row,i in migrated {testing.expect(t,row.row==rows[i] && row.filters=={})}
    again,why:=run(&p)
    testing.expect(t,again==0 && why=="",why)
}

@(test)
interface_25_preserves_static_actions_and_zeroes_new_bindings_and_triggers :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    types:asset.Types
    asset.types_init(&types)
    doc:asset.Document
    asset.document_init(&doc,asset.KIND_UI,{1,2})
    doc.kind_version=24
    Node :: struct {kind:ui.Node_Kind,parent:i32,action:ui.Tree_String,anims:u16}
    Set :: struct {shown,hidden,clicked:ui.Anim}
    nodes:=[1]Node{{kind=.Prompt,parent=-1,action={0,3},anims=1}}
    sets:=[1]Set{{shown=2,clicked=1}}
    _,err:=asset.document_put(&doc,&types,asset.UI_TABLE_NODES,nodes[:])
    if !testing.expect_value(t,err,asset.Error.None) {return}
    _,err=asset.document_put(&doc,&types,asset.UI_TABLE_ANIM_SETS,sets[:])
    if !testing.expect_value(t,err,asset.Error.None) {return}
    Override :: struct {instance:u32,values:Node}
    Param :: struct {field:enum u8 {Text,Style,Data}}
    overrides:=[1]Override{{values=nodes[0]}}
    params:=[1]Param{{field=.Data}}
    _,err=asset.document_put(&doc,&types,asset.UI_TABLE_OVERRIDES,overrides[:])
    if !testing.expect_value(t,err,asset.Error.None) {return}
    _,err=asset.document_put(&doc,&types,asset.UI_TABLE_PARAMS,params[:])
    if !testing.expect_value(t,err,asset.Error.None) {return}
    bytes,write:=asset.document_bytes(&doc)
    if !testing.expect_value(t,write,asset.Error.None) {return}
    old,open:=asset.blob_open(bytes)
    if !testing.expect_value(t,open,asset.Error.None) {return}
    middle,upgrade:=interface_25(&old)
    if !testing.expect_value(t,upgrade,asset.Error.None) {return}
    v25:asset.Document
    if !testing.expect_value(t,asset.document_for_migration(&v25,middle,asset.KIND_UI,25),
                             asset.Error.None) {return}
    for c in ([]struct{name:string,row:typeid}{
        {asset.UI_TABLE_NODES,Interface_Node_25},{asset.UI_TABLE_OVERRIDES,Interface_Override_25},
        {asset.UI_TABLE_PARAMS,Interface_Param_25},{asset.UI_TABLE_ANIM_SETS,Interface_Set_25},
    }) {
        table,found:=asset.document_table(&v25,c.name)
        index,known:=asset.types_index_info(&types,type_info_of(c.row))
        if !testing.expect(t,found && known) {return}
        stored:=v25.tables[table].columns[0].type
        testing.expectf(t,v25.hashes[stored]==types.hashes[index],"%s",c.name)
    }
    table,_:=asset.document_table(&v25,asset.UI_TABLE_NODES)
    row:=v25.tables[table].columns[0].type
    for key in ([]string{"bind_action","bind_watch","bind_target","bind_position","marker","signal"}) {
        field:=serial.schema_field(&v25.schema,row,base.name_hash(key))
        testing.expectf(t,(field!=nil)==(key=="bind_action" || key=="bind_watch"),"%s",key)
    }
    next:asset.Asset
    if !migrate_interface_test(t,&doc,&next) {return}
    rows,read:=asset.asset_rows(&next,&types,asset.UI_TABLE_NODES,"",ui.Tree_Node)
    if testing.expect(t,read==.None && len(rows)==1) {
        testing.expect(t,rows[0].kind==.Prompt && rows[0].action==nodes[0].action &&
            rows[0].bind_action=={} && rows[0].bind_watch=={})
    }
    patched,converted:=asset.asset_rows(&next,&types,asset.UI_TABLE_OVERRIDES,"",ui.Tree_Override)
    testing.expect(t,converted==.None && len(patched)==1 && patched[0].values.action==nodes[0].action &&
        patched[0].values.signal=={})
    inputs,loaded:=asset.asset_rows(&next,&types,asset.UI_TABLE_PARAMS,"",ui.Tree_Param)
    testing.expect(t,loaded==.None && len(inputs)==1 && inputs[0].field==.Data)
    events,status:=asset.asset_rows(&next,&types,asset.UI_TABLE_ANIM_SETS,"",ui.Anim_Set)
    if testing.expect(t,status==.None && len(events)==1) {
        testing.expect_value(t,events[0],ui.Anim_Set{shown=2,clicked=1})
    }
}

@(test)
interface_26_keeps_v25_bindings_and_starts_without_signals :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    types:asset.Types
    asset.types_init(&types)
    doc:asset.Document
    asset.document_init(&doc,asset.KIND_UI,{1,2})
    doc.kind_version=25
    nodes:=[1]Interface_Node_25{{kind=.Prompt,parent=-1,bind_action={0,6},bind_watch={6,4}}}
    _,err:=asset.document_put(&doc,&types,asset.UI_TABLE_NODES,nodes[:])
    if !testing.expect_value(t,err,asset.Error.None) {return}
    next:asset.Asset
    if !migrate_interface_test(t,&doc,&next) {return}
    rows,read:=asset.asset_rows(&next,&types,asset.UI_TABLE_NODES,"",ui.Tree_Node)
    if testing.expect(t,read==.None && len(rows)==1) {
        testing.expect(t,rows[0].kind==.Prompt && rows[0].bind_action==nodes[0].bind_action &&
            rows[0].bind_watch==nodes[0].bind_watch && rows[0].bind_target=={} &&
            rows[0].bind_position=={} && rows[0].marker=={} && rows[0].signal=={})
    }
}

@(private)
migrate_interface_test :: proc(t:^testing.T,doc:^asset.Document,next:^asset.Asset) -> bool {
    bytes,write:=asset.document_bytes(doc)
    old:asset.Asset
    if !testing.expect_value(t,write,asset.Error.None) {return false}
    testing.expect_value(t,asset.asset_open(&old,bytes),asset.Error.Version)
    root:=base.test_folder(t,"migrate-ui")
    if root=="" {return false}
    p:=project.Project{root=root}
    folder:=project.folder_path(root,.Assets)
    path:=project.path(folder,"panel.ui")
    if !testing.expect(t,os.make_directory_all(folder)==nil &&
                       os.write_entire_file(path,bytes)==nil) {return false}
    for expected in ([2]int{1,0}) {
        count,problem:=run(&p)
        if !testing.expect(t,count==expected && problem=="",problem) {return false}
    }
    if !testing.expect_value(t,asset.asset_load(next,path),asset.Error.None) {return false}
    testing.expect_value(t,next.blob.header.kind_version,asset.UI_VERSION)
    return true
}
