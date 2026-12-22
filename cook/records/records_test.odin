package records

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "mirai:asset"
import "mirai:core"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"

@(private="file")
column :: proc(name:string,kind:asset.Records_Kind) -> (c:asset.Records_Column) {
    base.text_set(c.name[:],name)
    c.kind=kind
    if kind==.String {c.length=16}
    return
}

@(private="file")
cell :: proc(e:^Edit,row:int,name:string) -> []u8 {
    field,_:=column_field(e,column_find(e,name))
    value:=e.defaults if row<0 else row_bytes(e,row)
    return value[field.offset:][:e.schema.types[field.type].size]
}

@(private="file")
number :: proc(e:^Edit,row:int,name:string) -> i32 {return (^i32)(raw_data(cell(e,row,name)))^}

// A row keeps its id, its name and its value wherever it goes; a copy gets
// an id of its own and shows the same key; a name is of one row; a new row
// starts at the defaults of the columns.
@(test)
rows_keep_their_ids_and_a_copy_shows_the_same_text :: proc(t:^testing.T) {
    e:Edit
    if !testing.expect_value(t,create({1,2},"items.records","","Item",&e,context.temp_allocator),"") {return}
    defer destroy(&e)
    testing.expect_value(t,column_add(&e,nil,column("damage",.Int)),"")
    testing.expect_value(t,column_add(&e,nil,column("title",.Text)),"")
    (^i32)(raw_data(cell(&e,-1,"damage")))^=7
    ids:=u64(1)
    sword,_:=row_add(&e,&ids,"sword")
    bow,_:=row_add(&e,&ids,"bow")
    testing.expect(t,number(&e,sword,"damage")==7 && number(&e,bow,"damage")==7)
    _,taken:=row_add(&e,&ids,"sword")
    testing.expect(t,taken!="" && row_count(&e)==2,"a second row of a name is refused")
    testing.expect(t,row_rename(&e,bow,"sword")!="" && row_rename(&e,bow,"long bow")=="" && row_rename(&e,bow,"long-bow")=="" && row_rename(&e,bow,"longbow")=="")

    base.text_set(cell(&e,sword,"title"),"item.sword")
    (^i32)(raw_data(cell(&e,sword,"damage")))^=9
    copied,problem:=row_duplicate(&e,&ids,sword,"sabre")
    testing.expect(t,problem=="" && copied==sword+1 && row_find(&e,"longbow")==2,"a copy goes after its row")
    testing.expect(t,number(&e,copied,"damage")==9 && serial.text_field(cell(&e,copied,"title"))=="item.sword")

    for id,row in e.ids {
        testing.expect(t,id!=0 && id<1<<ID_BITS)
        for other in e.ids[:row] {testing.expect(t,other!=id)}
    }
    id:=e.ids[sword]
    row_move(&e,sword,2)
    testing.expect(t,row_find(&e,"sword")==2 && e.ids[2]==id && number(&e,2,"damage")==9,"a row that moves keeps its id and its value")
    row_remove(&e,row_find(&e,"sabre"))
    testing.expect(t,row_count(&e)==2 && row_find(&e,"sabre")<0 && row_name(&e,row_find(&e,"sword"))=="sword")
}

// A renamed column keeps the values of its rows and the name it had; a new
// column starts at its default in the rows there were; another kind converts
// what it can; the file keeps the columns, the defaults and the rows, and a
// layout of the columns is the one Odin gives the struct of the build.
@(test)
columns_change_and_the_rows_keep_their_values :: proc(t:^testing.T) {
    e:Edit
    if !testing.expect_value(t,create({1,2},"waves.records","","Wave",&e,context.temp_allocator),"") {return}
    defer destroy(&e)
    testing.expect_value(t,column_add(&e,nil,column("count",.Int)),"")
    ids:=u64(1)
    first,_:=row_add(&e,&ids,"first")
    (^i32)(raw_data(cell(&e,first,"count")))^=12

    renamed:=e.columns[0]
    base.text_set(renamed.name[:],"zombies")
    testing.expect_value(t,column_change(&e,nil,0,renamed),"")
    testing.expect_value(t,number(&e,first,"zombies"),12)
    testing.expect_value(t,serial.text_field(e.columns[0].was[:]),"count")
    testing.expect(t,column_add(&e,nil,column("count",.Int))!="","a name a column had is not another's")

    delay:=column("delay",.Float)
    testing.expect_value(t,column_add(&e,nil,delay,0),"")
    testing.expect_value(t,(^f32)(raw_data(cell(&e,first,"delay")))^,0)
    flag:=column("boss",.Bool)
    testing.expect_value(t,column_add(&e,nil,flag),"")
    testing.expect(t,column_find(&e,"delay")==0 && column_find(&e,"boss")==2)
    testing.expect_value(t,number(&e,first,"zombies"),12)

    as_float:=e.columns[1]
    kind_set(&e,&as_float,.Float)
    testing.expect_value(t,column_change(&e,nil,1,as_float),"")
    testing.expect_value(t,(^f32)(raw_data(cell(&e,first,"zombies")))^,12)

    Odin_Wave :: struct {delay:f32,zombies:f32,boss:bool}
    testing.expect_value(t,row_size(&e),size_of(Odin_Wave))
    testing.expect_value(t,column_remove(&e,nil,0),"")
    testing.expect(t,len(e.columns)==2 && column_find(&e,"delay")<0)

    bad:=column("label",.Enum)
    testing.expect(t,column_add(&e,nil,bad)!="","an enum without values is refused")
    kind_set(&e,&bad,.Enum)
    testing.expect_value(t,column_add(&e,nil,bad),"")

    types:asset.Types;asset.types_init(&types);defer asset.types_destroy(&types)
    bytes,message:=file_bytes(&e,&types)
    if !testing.expect_value(t,message,"") {return}
    a:asset.Asset
    if !testing.expect_value(t,asset.asset_open(&a,bytes),asset.Error.None) {return}
    defer asset.asset_close(&a)
    view,error:=asset.records_view(&a,&types)
    if !testing.expect_value(t,error,asset.Error.None) {return}
    testing.expect(t,asset.records_type(view)=="Wave" && view.info.declares && len(view.columns)==3)
    read:=make([]u8,row_size(&e),context.temp_allocator)
    testing.expect_value(t,asset.records_values(&a,view,&e.schema,e.type,read),asset.Error.None)
    testing.expect(t,mem.compare(read,row_bytes(&e,0))==0)
    testing.expect_value(t,asset.records_defaults(&a,view,&e.schema,e.type,read),asset.Error.None)
}

// A table's type takes its name from its file; a column of kind Type takes
// the type the build declares in its package.
@(test)
names_and_types_of_the_code :: proc(t:^testing.T) {
    testing.expect_value(t,type_of_file("data/horde_waves.records"),"Horde_Waves")
    testing.expect_value(t,type_of_file("items.records"),"Items")
    testing.expect_value(t,type_of_file("2d.records"),"T_2d")
    Stats :: struct {speed:f32,armor:i32}
    codes:=[1]core.Record_Code{{name="Stats",folder="",info=type_info_of(Stats)}}
    info:=core.World_Info{record_codes=codes[:]}
    e:Edit
    if !testing.expect_value(t,create({1,2},"units.records","","Unit",&e,context.temp_allocator),"") {return}
    defer destroy(&e)
    stats:=column("stats",.Type)
    base.text_set(stats.type[:],"Stats")
    stats.count=2
    testing.expect_value(t,column_add(&e,&info,stats),"")
    testing.expect_value(t,row_size(&e),2*size_of(Stats))
    testing.expect(t,column_add(&e,nil,column("other",.Type))!="","a type the code does not declare is refused")
}

// A table of the game that holds rows of a type a plugin declares takes the type of the code of
// that plugin, with the names the game gives its values, not the names its file kept when it was
// written.
@(test)
rows_of_a_plugin_type_take_the_names_of_the_code :: proc(t:^testing.T) {
    Kind :: distinct u8
    Gear :: struct {kind:Kind}
    folder:=base.test_folder(t,"records-rows-of")
    types:asset.Types;asset.types_init(&types,context.temp_allocator)
    // The plugin's table, written while the code named none of the values.
    declaring:Edit
    if !testing.expect_value(t,create({1,1},"plugins/kit/gear.records","plugins/kit","Gear",&declaring,context.temp_allocator),"") {return}
    kind:=column("kind",.Type)
    base.text_set(kind.type[:],"Kind")
    plugin_codes:=[1]core.Record_Code{{name="Kind",folder="plugins/kit",info=type_info_of(Kind)}}
    testing.expect_value(t,column_add(&declaring,&core.World_Info{record_codes=plugin_codes[:]},kind),"")
    // The game's table of its rows.
    rows:Edit
    if !testing.expect_value(t,create({2,2},"data/gear.records","","Gear",&rows,context.temp_allocator),"") {return}
    rows.info.declares=false
    Written :: struct {e:^Edit,path:string}
    for pair in ([2]Written{{&declaring,"plugins/kit/gear.records"},{&rows,"data/gear.records"}}) {
        bytes,message:=file_bytes(pair.e,&types)
        if !testing.expect_value(t,message,"") {return}
        path:=fmt.tprintf("%s/%s",folder,pair.path)
        os.make_directory_all(filepath.dir(path))
        if !testing.expect_value(t,os.write_entire_file(path,bytes),nil) {return}
    }
    registry:asset.Registry
    asset.registry_init(&registry,folder);defer asset.registry_destroy(&registry)
    testing.expect_value(t,asset.registry_scan(&registry),asset.Error.None)
    // The game names the values of Kind; the code of the plugin declares it.
    names:=[1]core.Name_Info{{type=Kind,value=3,name="shield"}}
    info:=core.World_Info{record_codes=plugin_codes[:],names=names[:]}
    loaded:Edit
    if !testing.expect_value(t,load(&registry,&types,&info,{2,2},&loaded,context.temp_allocator),"") {return}
    defer destroy(&loaded)
    testing.expect_value(t,loaded.folder,"plugins/kit")
    found:=false
    for choice in loaded.named {if choice.name=="shield" && choice.value==3 {found=true}}
    field,_:=column_field(&loaded,column_find(&loaded,"kind"))
    testing.expectf(t,found && loaded.schema.types[field.type].named!=.None,"the column takes the names of the code: %v",loaded.schema.types[field.type])
}

@(test)
offline_rows_follow_action_names_and_current_code_fields :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    root:=base.test_folder(t,"record-actions")
    if root=="" {return}
    assets:=project.path(root,"assets")
    game:=project.path(root,"game")
    if !testing.expect(t,os.make_directory_all(assets)==nil && os.make_directory_all(game)==nil) {return}
    manifest:=project.path(root,"project.mirai")
    Action :: distinct u8
    Binding :: struct {action:Action}
    info:=core.World_Info{
        record_codes={{name="Binding",info=type_info_of(Binding)}},
        named_types={{type=Action,actions=true}},
        names={{type=Action,name="dash",value=17}},
    }
    types:asset.Types
    asset.types_init(&types)
    path:=project.path(assets,"moves.records")
    e:Edit
    if !testing.expect_value(t,create({1,2},path,"","Move",&e),"") {return}
    binding:=column("binding",.Type)
    base.text_set(binding.type[:],"Binding")
    if !testing.expect_value(t,column_add(&e,&info,binding),"") {return}
    cell(&e,-1,"binding")[0]=17
    ids:=u64(1)
    row_add(&e,&ids,"quick")
    data,problem:=file_bytes(&e,&types)
    if !testing.expect_value(t,problem,"") || !testing.expect_value(t,os.write_entire_file(path,data),nil) {return}
    registry:asset.Registry
    asset.registry_init(&registry,assets)
    defer asset.registry_destroy(&registry)
    if !testing.expect_value(t,asset.registry_scan(&registry),asset.Error.None) {return}
    for actions,i in ([]string{"Dash","Roll, Dash"}) {
        config:=fmt.tprintf(`{{"name":"Bindings","build":{{"defines":["SLOTS=%d"]}}}}`,1+i*4)
        if !testing.expect_value(t,os.write_entire_file(manifest,config),nil) {return}
        source:=fmt.tprintf(`package game
import "mirai:engine/input"
@(actions) Moves :: enum u8 {{%s}}
Binding :: struct {{action:input.Action,hold:f32,slots:[#config(SLOTS,1)]u8}}
`,actions)
        if !testing.expect_value(t,os.write_entire_file(project.path(game,"moves.odin"),source),nil) {return}
        loaded:Edit
        if !testing.expect_value(t,load(&registry,&types,nil,e.id,&loaded),"") {return}
        defer destroy(&loaded)
        testing.expect_value(t,row_size(&loaded),12+i*4)
        testing.expect(t,strings.contains(row_text(&loaded,0),`"action": "dash"`))
        testing.expect_value(t,cell(&loaded,0,"binding")[0],cell(&loaded,-1,"binding")[0])
        c,_:=context_make(&loaded,nil,&registry,&types,nil)
        why:=values_put(&c,row_bytes(&loaded,0),`{"binding":{"action":"roll","hold":0.5}}`)
        testing.expectf(t,(why=="")==(i==1),"%s",why)
    }
}

// Values name a row of any table and an asset by their paths wherever they go, without the compiled
// types of the game: in a struct of the code, in a list, and a row the same table has just been given.
@(test)
values_name_rows_and_assets_by_their_paths :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    root:=base.test_folder(t,"record-names")
    if root=="" {return}
    Move :: struct {power:i32}
    Hit :: struct {use:core.Record(Move),then:[2]core.Record(Move),sound:base.Asset_Id}
    info:=core.World_Info{record_codes={{name="Hit",info=type_info_of(Hit)}}}
    types:asset.Types
    asset.types_init(&types)
    e:Edit
    if !testing.expect_value(t,create({1,2},project.path(root,"moves.records"),"","Move_Row",&e),"") {return}
    hit:=column("hit",.Type)
    base.text_set(hit.type[:],"Hit")
    if !testing.expect_value(t,column_add(&e,&info,hit),"") {return}
    ids:=u64(1)
    row_add(&e,&ids,"slash")
    data,problem:=file_bytes(&e,&types)
    if !testing.expect_value(t,problem,"") || !testing.expect_value(t,os.write_entire_file(project.path(root,"moves.records"),data),nil) {return}
    registry:asset.Registry
    asset.registry_init(&registry,root)
    defer asset.registry_destroy(&registry)
    testing.expect_value(t,asset.registry_scan(&registry),asset.Error.None)
    row_add(&e,&ids,"dash") // the file does not have it yet
    c,_:=context_make(&e,nil,&registry,&types,nil)
    testing.expect_value(t,values_put(&c,row_bytes(&e,0),`{"hit":{"use":"moves/dash","then":["moves.records/slash"],"sound":"moves"}}`),"")
    put:=(^Hit)(raw_data(cell(&e,0,"hit")))^
    testing.expect_value(t,put.use,core.Record(Move){{1,2},core.Record_Id(e.ids[1])})
    testing.expect_value(t,put.then[0],core.Record(Move){{1,2},core.Record_Id(e.ids[0])})
    testing.expect_value(t,put.sound,base.Asset_Id{1,2})
    for wrong in ([][2]string{{`{"hit":{"use":"moves/kick"}}`,"moves.records has no row kick"},{`{"hit":{"use":"dash"}}`,"names no row"},{`{"hit":{"use":"none/dash"}}`,"none"}}) {
        why:=values_put(&c,row_bytes(&e,0),wrong[0])
        testing.expectf(t,strings.contains(why,wrong[1]),"%s: %q does not say %q",wrong[0],why,wrong[1])
    }
}
