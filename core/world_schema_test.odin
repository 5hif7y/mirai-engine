package core

import "base:runtime"
import "core:slice"
import "core:testing"
import "mirai:std/base"
import "mirai:std/serial"

@(private)
@(test_world,shared="Indexed_Shared",editor="Indexed_Editor")
Indexed_World :: struct {
    using world:Test_World,
    parents:Table(Parent),
    worlds:Table(World_Transform),
    jumps:Jumps,
    id:World_Id,
    progress:Progress,
}

@(private)
Indexed_Shared :: struct {problems:By_World(Problems)}

@(private)
Indexed_Editor :: struct {only:Table(Editor_Only)}

@(private) Editor_Only :: struct {}

@(private) @(storage,life="persist")
Progress :: struct {level:f32}

@(test)
an_indexed_world_info_finds_what_its_lists_hold_and_describes_its_values_once :: proc(t:^testing.T) {
    w:Indexed_World
    indexed,ok:=test_info(t,Indexed_World)
    if !ok {return}
    defer test_info_destroy(&indexed)
    testing.expect(t,indexed.tables_by_type!=nil && indexed.storages_by_type!=nil && indexed.schema!=nil)
    // The same lists without their index, as a World_Info made by hand holds them.
    listed:=indexed
    listed.tables_by_type,listed.storages_by_type,listed.schema,listed.settles=nil,nil,nil,{}

    for info in ([]^World_Info{&listed,&indexed}) {
        ref:=world_ref(&w,info)
        testing.expect(t,world_table_of(ref,Parent)==&w.parents)
        testing.expect(t,world_table_of(ref,World_Transform)==&w.worlds)
        testing.expect(t,world_table_of(ref,Editor_Only)==nil,"a table of another place is not one of this world")
        testing.expect(t,world_table_of(ref,Transform)==nil)
        testing.expect(t,world_storage_of(ref,Jumps)==&w.jumps)
        testing.expect(t,world_storage_of(ref,Problems)==nil,"a by_world storage is found through its application")
        at,found:=world_table_index_of_hash(ref,base.name_hash("World_Transform"))
        testing.expect(t,found && at==1)
        _,found=world_table_index_of_hash(ref,base.name_hash("Editor_Only"))
        testing.expect(t,!found,"a table of another place is not one of this world")
        _,found=world_table_index_of_hash(ref,base.name_hash("Transform"))
        testing.expect(t,!found)
        at,found=world_table_index_of_hash(world_ref(&w,info,.Editor),base.name_hash("Editor_Only"))
        testing.expect(t,found && at==2)
    }
    // A component renamed with @(component,was=) is found by every name it had, and its type
    // carries them into the files written with it.
    renamed:=listed
    renamed.tables=slice.clone(listed.tables,context.temp_allocator)
    renamed.tables[1].was="Placed Global_Transform"
    for indexed_too in ([]bool{false,true}) {
        if indexed_too {renamed.schema=world_schema_make(&renamed)}
        for name in ([]string{"World_Transform","Placed","Global_Transform"}) {
            at,found:=world_table_index_of_hash(world_ref(&w,&renamed),base.name_hash(name))
            testing.expectf(t,found && at==1,"%s",name)
        }
    }
    testing.expect_value(t,renamed.schema.schema.types[renamed.schema.tables[1].type].was,"Placed Global_Transform")
    world_schema_destroy(renamed.schema)

    schema:=indexed.schema
    parent:=schema.tables[0]
    testing.expect(t,parent.type!=serial.TYPE_NONE && len(parent.entities)==1 && parent.entities[0]==u32(offset_of(Parent,entity)))
    testing.expect_value(t,parent.hash,serial.schema_layout_hash(&schema.schema,parent.type))
    world:=schema.tables[1]
    testing.expect(t,world.type!=serial.TYPE_NONE && len(world.layout.runs)==0,"a world transform is transient: nothing of it is saved")
    testing.expect(t,schema.storages[0].type==serial.TYPE_NONE,"only the storages of the scene are described")
    testing.expect(t,schema.storages[2].type!=serial.TYPE_NONE && schema.storages[2].layout.dense)
    testing.expect(t,schema.schema.types[schema.storages[2].type].default==nil,"a type without a default starts at zeros")

    // A type with a default carries it, saved as a value is, into the files written with it.
    started:=listed
    started.storages=slice.clone(listed.storages,context.temp_allocator)
    started.storages[2].default=proc(dst:rawptr) {(^Progress)(dst)^=Progress{level=1}}
    started.schema=world_schema_make(&started)
    defer world_schema_destroy(started.schema)
    if testing.expect(t,started.schema!=nil) {
        want:=Progress{level=1}
        testing.expect(t,slice.equal(started.schema.schema.types[started.schema.storages[2].type].default,([^]u8)(&want)[:size_of(Progress)]))
    }

    // A component with transient fields stores a distinct persistent hash matching serial.schema_persistent.
    Transient_Mix :: struct {saved:i32,scratch:f32 `mirai:"transient"`}
    mix_tables:=[1]Table_Info{{name="Transient_Mix",type=Transient_Mix,info=type_info_of(Transient_Mix),place=.World}}
    mix_info:=World_Info{tables=mix_tables[:]}
    mix_ws:=world_schema_make(&mix_info)
    defer world_schema_destroy(mix_ws)
    if testing.expect(t,mix_ws!=nil) {
        v:=mix_ws.tables[0]
        testing.expect(t,v.stored_hash!=0 && v.stored_hash!=v.hash,"transient fields change the persistent layout hash")
        failed:Value_Schema
        ok:bool
        {
            context.temp_allocator=runtime.nil_allocator()
            ok=value_schema_init(mix_ws,&failed,v.type)
        }
        defer serial.layout_destroy(&failed.layout)
        testing.expect(t,!ok,"a missing persistent schema must not substitute the in-memory hash")
    }
}

@(test)
world_schema_rejects_invalid_component_metadata :: proc(t:^testing.T) {
    schema:serial.Schema
    serial.schema_init(&schema)
    defer serial.schema_destroy(&schema)
    index,added:=serial.schema_add_type_info(&schema,type_info_of(Progress))
    if !testing.expect(t,added) {return}
    for invalid in ([]World_Schema_Entry{
        {name="Progress",type=index},
        {library="game",name="Progress",type=index+1},
        {library="game",name="Progress",type=index,storage=true,derived=true},
        {library="game",name="Progress",type=index,storage=true,default_unavailable=true},
        {library="game",name="Progress",type=serial.TYPE_NONE,default_unavailable=true},
    }) {
        w:serial.Writer
        serial.writer_init(&w,0,context.temp_allocator)
        world_schema_write(&w,&schema,{invalid},42)
        decoded:serial.Schema
        rows,_,error:=world_schema_read(serial.writer_bytes(&w),&decoded)
        if error==.None {serial.schema_destroy(&decoded);delete(rows)}
        testing.expect_value(t,error,serial.Schema_Error.Invalid_Type)
    }
}
