package core

import "base:runtime"
import "core:mem"
import "core:slice"
import "core:testing"

@(private)
Copy_Allocation :: struct {owner:runtime.Allocator,remaining:int,requests:int}

@(private)
copy_allocator :: proc(data:rawptr,mode:runtime.Allocator_Mode,size,alignment:int,old_memory:rawptr,old_size:int,loc:=#caller_location) -> ([]byte,runtime.Allocator_Error) {
    state:=cast(^Copy_Allocation)data
    if size>0 && (mode==.Alloc || mode==.Alloc_Non_Zeroed || mode==.Resize || mode==.Resize_Non_Zeroed) {
        state.requests+=1
        if state.remaining==0 {return nil,.Out_Of_Memory}
        state.remaining-=1
    }
    return state.owner.procedure(state.owner.data,mode,size,alignment,old_memory,old_size,loc)
}

@(private) Copy_Index :: enum {A,B}
@(private) Copy_Item :: struct {slice:[]i32,items:[dynamic]i32}
@(private) Copy_Value :: struct {array:[Copy_Index]Copy_Item,items:[dynamic]Copy_Item,slice:[]Copy_Item}

@(test)
value_copy_survives_every_reservation_failure_without_sharing_owned_memory :: proc(t:^testing.T) {
    source:Copy_Value
    source.array[.A].slice=make([]i32,2);source.array[.A].slice[0]=11
    append(&source.array[.B].items,12)
    resize(&source.items,2);source.items[0].slice=make([]i32,3);source.items[0].slice[1]=21
    append(&source.items[1].items,22)
    source.slice=make([]Copy_Item,2);source.slice[0].slice=make([]i32,4);source.slice[0].slice[2]=31
    append(&source.slice[1].items,32)
    defer value_free(&source,type_info_of(Copy_Value))
    succeeded:=false
    for budget in 0..<16 {
        tracking:mem.Tracking_Allocator
        mem.tracking_allocator_init(&tracking,context.allocator)
        allocation:=Copy_Allocation{owner=mem.tracking_allocator(&tracking),remaining=budget}
        saved:=context
        context.allocator={copy_allocator,&allocation}
        target:Copy_Value
        // Empty destination arrays belong to the destination allocator.
        target.array[.B].items=make([dynamic]i32)
        target.items=make([dynamic]Copy_Item)
        ok:=value_copy(&target,&source,type_info_of(Copy_Value))
        if ok {
            succeeded=true
            testing.expect_value(t,target.array[.A].slice[0],i32(11))
            testing.expect_value(t,target.items[0].slice[1],i32(21))
            testing.expect_value(t,target.slice[0].slice[2],i32(31))
            testing.expect(t,raw_data(target.array[.A].slice)!=raw_data(source.array[.A].slice))
            target.items[0].slice[1]=99
            testing.expect_value(t,source.items[0].slice[1],i32(21))
            // Restore content, then forbid every allocation on a warm copy.
            allocation.remaining=0
            requests:=allocation.requests
            testing.expect(t,value_copy(&target,&source,type_info_of(Copy_Value)))
            testing.expect_value(t,allocation.requests,requests)
        }
        value_free(&target,type_info_of(Copy_Value))
        context=saved
        testing.expect_value(t,len(tracking.allocation_map),0)
        testing.expect_value(t,len(tracking.bad_free_array),0)
        mem.tracking_allocator_destroy(&tracking)
        testing.expect_value(t,source.array[.A].slice[0],i32(11))
        if ok {break}
    }
    testing.expect(t,succeeded)
}

@(test)
value_copy_shrink_releases_nested_ownership_and_reuses_remaining_elements :: proc(t:^testing.T) {
    tracking:mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracking,context.allocator)
    defer mem.tracking_allocator_destroy(&tracking)
    saved:=context
    context.allocator=mem.tracking_allocator(&tracking)
    defer {context=saved}
    source,target:Copy_Value
    source.items=make([dynamic]Copy_Item,1)
    append(&source.items[0].items,7)
    source.slice=make([]Copy_Item,1);source.slice[0].slice=make([]i32,1)
    target.items=make([dynamic]Copy_Item,3)
    target.slice=make([]Copy_Item,3)
    for &item in target.items {item.slice=make([]i32,2);append(&item.items,1)}
    for &item in target.slice {item.slice=make([]i32,2);append(&item.items,1)}
    testing.expect(t,value_copy(&target,&source,type_info_of(Copy_Value)))
    testing.expect_value(t,len(target.items),1)
    testing.expect_value(t,target.items[0].items[0],i32(7))
    testing.expect_value(t,len(target.slice),1)
    empty:Copy_Value
    testing.expect(t,value_copy(&target,&empty,type_info_of(Copy_Value)))
    value_free(&target,type_info_of(Copy_Value))
    value_free(&source,type_info_of(Copy_Value))
    testing.expect_value(t,len(tracking.allocation_map),0)
}

@(test)
table_swap_keeps_lock_addresses_and_invalidates_readers_without_allocating :: proc(t:^testing.T) {
    a,b:Table(i32)
    table_init(&a,"a");table_init(&b,"b")
    defer table_destroy(&a);defer table_destroy(&b)
    es:Entities;testing.expect(t,entities_init(&es));defer entities_destroy(&es)
    entity:=create(&es)
    add(&a,entity,10);table_settle(&a,&es)
    add(&b,entity,20);table_settle(&b,&es)
    locks_a:=[1]Lock{{offset=0,id=1}}
    locks_b:=[1]Lock{{offset=0,id=2}}
    plan_a,plan_b:=locks_a[:],locks_b[:]
    a.lock_plan,b.lock_plan=&plan_a,&plan_b
    a.version,a.layout=900,800
    saved:=context
    context.allocator=runtime.nil_allocator()
    table_swap(&a,&b)
    context=saved
    testing.expect_value(t,a.values[0],i32(20))
    testing.expect_value(t,b.values[0],i32(10))
    testing.expect(t,lock_table(raw(&a),raw_locks(raw(&a))[0])==raw(&a) && lock_table(raw(&b),raw_locks(raw(&b))[0])==raw(&b))
    testing.expect(t,a.version>900 && a.layout>800 && b.version==a.version && b.layout==a.layout)
    testing.expect_value(t,a.name,"a")
    testing.expect_value(t,b.name,"b")
}

@(private) Held_Tables :: struct {count:int,places:Table(runtime.Source_Code_Location)}

// A table is a value made of arrays: reflection copies, compares, hashes and
// frees it as any other, whatever package declared its type, with no case of
// its own.
@(test)
a_table_copies_compares_and_frees_as_any_value :: proc(t:^testing.T) {
    es:Entities;testing.expect(t,entities_init(&es));defer entities_destroy(&es)
    a,b:=create(&es),create(&es)
    numbers:Table(i32);table_init(&numbers,"numbers");defer table_destroy(&numbers)
    numbers.single=true
    add(&numbers,a,1);add(&numbers,b,2);disable(&numbers,b);table_settle(&numbers,&es)
    testing.expect(t,owner_set(&numbers,a,2))
    _=edit(&numbers,a)
    held:Held_Tables;table_init(&held.places,"places");defer table_destroy(&held.places)
    held.count=1
    add(&held.places,b,#location());table_settle(&held.places,&es)
    cases:=[]struct{data:rawptr,info:^runtime.Type_Info}{
        {&numbers,type_info_of(Table(i32))},
        {&held.places,type_info_of(Table(runtime.Source_Code_Location))},
        {&held,type_info_of(Held_Tables)},
    }
    for c,i in cases {
        tracking:mem.Tracking_Allocator
        mem.tracking_allocator_init(&tracking,context.allocator)
        copied:=make([]u8,c.info.size)
        defer delete(copied)
        {
            context.allocator=mem.tracking_allocator(&tracking)
            testing.expectf(t,value_copy(raw_data(copied),c.data,c.info),"case %d: copied",i)
            testing.expectf(t,value_equal(raw_data(copied),c.data,c.info),"case %d: the copy is the same value",i)
            testing.expectf(t,value_hash(raw_data(copied),c.info,7)==value_hash(c.data,c.info,7),"case %d: and hashes the same",i)
            value_free(raw_data(copied),c.info)
        }
        testing.expectf(t,len(tracking.allocation_map)==0,"case %d: freeing the copy frees all it made",i)
        mem.tracking_allocator_destroy(&tracking)
    }
    other:Table(i32);table_init(&other,"numbers");defer table_destroy(&other)
    testing.expect(t,value_copy(&other,&numbers,type_info_of(Table(i32))))
    other.off[1]=false
    testing.expect(t,!value_equal(&other,&numbers,type_info_of(Table(i32))),"what is off by row is part of the value")
}

@(test)
entity_initialization_and_each_table_copy_reservation_fail_without_invalid_ownership :: proc(t:^testing.T) {
    empty:Entities
    testing.expect(t,!entities_init(&empty,mem.nil_allocator()))
    entities_destroy(&empty)
    source:Table(i32);table_init(&source,"source");defer table_destroy(&source)
    entities:Entities;testing.expect(t,entities_init(&entities));defer entities_destroy(&entities)
    source.single=true
    e:=create(&entities);add(&source,e,44);disable(&source,e);table_settle(&source,&entities)
    testing.expect(t,owner_set(&source,e,3))
    info:=type_info_of(Table(i32))
    succeeded:=false
    for budget in 0..<16 {
        tracking:mem.Tracking_Allocator
        mem.tracking_allocator_init(&tracking,context.allocator)
        allocation:=Copy_Allocation{owner=mem.tracking_allocator(&tracking),remaining=budget}
        target:Table(i32);table_init(&target,"target",{copy_allocator,&allocation})
        ok:=value_copy(&target,&source,info)
        if ok {
            succeeded=true
            testing.expect_value(t,target.values[0],i32(44))
            testing.expect(t,target.single && row_off(&target,0) && raw_data(target.off)!=raw_data(source.off))
            testing.expect_value(t,owner_at(raw(&target),entity_index(e)),Row_Owner{entity_generation(e),3})
        }
        value_free(&target,info)
        testing.expect_value(t,len(tracking.allocation_map),0)
        mem.tracking_allocator_destroy(&tracking)
        testing.expect_value(t,source.values[0],i32(44))
        if ok {break}
    }
    testing.expect(t,succeeded)
}

@(test)
value_copy_preserves_zero_sized_owned_container_lengths_without_allocating :: proc(t:^testing.T) {
    Empty :: struct {}
    source_slice:=make([]Empty,3)
    source_array:=make([dynamic]Empty,4)
    target_slice:[]Empty
    target_array:[dynamic]Empty
    saved:=context
    context.allocator=mem.nil_allocator()
    testing.expect(t,value_copy(&target_slice,&source_slice,type_info_of([]Empty)))
    testing.expect(t,value_copy(&target_array,&source_array,type_info_of([dynamic]Empty)))
    context=saved
    testing.expect_value(t,len(target_slice),3)
    testing.expect_value(t,len(target_array),4)
    value_free(&source_slice,type_info_of([]Empty));value_free(&source_array,type_info_of([dynamic]Empty))
    value_free(&target_slice,type_info_of([]Empty));value_free(&target_array,type_info_of([dynamic]Empty))
}

@(private) Copy_Row :: struct {value:f32,items:[dynamic]i32}

@(private)
copy_rows_equal :: proc(a,b:^Table(Copy_Row)) -> bool {
    if a.on!=b.on || len(a.entities)!=len(b.entities) {return false}
    for e,row in a.entities {
        if b.entities[row]!=e || b.stamps[row]!=a.stamps[row] || row_off(b,row)!=row_off(a,row) || b.values[row].value!=a.values[row].value {return false}
        if len(a.values[row].items)!=len(b.values[row].items) {return false}
        if len(a.values[row].items)>0 && raw_data(a.values[row].items)==raw_data(b.values[row].items) {return false}
        for item,i in a.values[row].items {if b.values[row].items[i]!=item {return false}}
        if row<a.on && row_of(b,e)!=row {return false}
    }
    return true
}

@(test)
a_copy_of_what_changed_equals_a_whole_copy_after_writes_layout_changes_and_a_swap :: proc(t:^testing.T) {
    es:Entities
    testing.expect(t,entities_init(&es))
    defer entities_destroy(&es)
    source,copied,older:Table(Copy_Row)
    defer {
        for table in ([]^Table(Copy_Row){&source,&copied,&older}) {
            for &v in table.values {delete(v.items)}
            table_destroy(table)
        }
    }
    mark:Copy_Mark
    entities:[8]Entity
    for &e,i in entities {
        e=create(&es)
        row:=Copy_Row{value=f32(i)}
        append(&row.items,i32(i))
        add(&source,e,row)
    }
    table_settle(&source,&es);entities_settle(&es)
    testing.expect(t,table_copy_changed(&copied,&source,&mark) && mark.valid)
    testing.expect(t,copy_rows_equal(&source,&copied))
    // Unchanged: nothing is looked at, not even the rows of the copy.
    version:=copied.version
    testing.expect(t,table_copy_changed(&copied,&source,&mark))
    testing.expect_value(t,copied.version,version)
    testing.expect(t,table_copy(&older,&source))
    edit(&source,entities[3]).value=30
    append(&edit(&source,entities[5]).items,55)
    testing.expect(t,table_copy_changed(&copied,&source,&mark))
    testing.expect(t,copy_rows_equal(&source,&copied))
    delete(at(&source,row_of(&source,entities[1])).items)
    remove(&source,entities[1])
    disable(&source,entities[6])
    table_settle(&source,&es)
    testing.expect(t,table_copy_changed(&copied,&source,&mark))
    testing.expect(t,copy_rows_equal(&source,&copied))
    // A correction brings back an older copy: what the copy took since goes back too.
    table_swap(&source,&older)
    testing.expect(t,table_copy_changed(&copied,&source,&mark))
    testing.expect(t,copy_rows_equal(&source,&copied))
    edit(&source,entities[2]).value=20
    testing.expect(t,table_copy_changed(&copied,&source,&mark))
    testing.expect(t,copy_rows_equal(&source,&copied))
}

@(private) Rev_List :: struct {items:[dynamic]i32}
@(private) Rev_Count :: struct {value:i32}

@(private)
@(test_world)
Rev_World :: struct {
    using world:Test_World,
    disabled:Table(Disabled),
    parents:Table(Parent),
    hierarchy:Hierarchy,
    list:Rev_List,
    count:Rev_Count,
}

@(private="file") REV_TABLES :: 2

// A copy of what changed takes a storage again when a function received it
// to write, when code outside the loop asked for it, when the settle moved
// the Hierarchy or when the World was copied over, and no other: after each,
// the copy holds what a whole copy does. A function that reads a storage by
// change (core.Stamp, core.touched) is told by the same stamp, as of a table.
@(test)
a_copy_of_what_changed_takes_the_storages_written_and_equals_a_whole_copy :: proc(t:^testing.T) {
    info,described:=test_info(t,Rev_World)
    if !described {return}
    defer test_info_destroy(&info)
    w,kept,older,whole:Rev_World
    for world in ([]^Rev_World{&w,&kept,&older,&whole}) {testing.expect(t,world_init(&info,.World,world,context.allocator))}
    defer for world in ([]^Rev_World{&w,&kept,&older,&whole}) {world_destroy(&info,.World,world)}
    marks,older_marks:[REV_TABLES+3]Copy_Mark
    testing.expect_value(t,copy_marks_count(&info),len(marks))
    ref:=world_ref(&w,&info)
    root,child:=create(&w.entities),create(&w.entities)
    append(&w.list.items,1,2,3)
    settle(&info,&w,nil)
    testing.expect(t,world_copy_changed(&info,&kept,&w,marks[:]))
    Case :: struct {
        what:string,
        act:proc(w:^Rev_World,ref:World_Ref,root,child:Entity),
        copied:[3]bool, // Hierarchy, Rev_List, Rev_Count
    }
    cases:=[]Case{
        {"nothing was written",proc(w:^Rev_World,ref:World_Ref,root,child:Entity) {},{}},
        {"a storage was read where it is",proc(w:^Rev_World,ref:World_Ref,root,child:Entity) {_=w.count.value+i32(len(w.list.items))},{}},
        {"reflection and collision providers read without revisions",proc(w:^Rev_World,ref:World_Ref,root,child:Entity) {
            read:=world_read(ref)
            assert(world_storage_read_of(read,Rev_Count).ptr==&w.count)
            queries:=World_Queries{ready=true}
            read.info.world_query_open=proc(w:World_Read) -> (World_Query,bool) {
                return {user=world_storage_read_of(w,Rev_List).ptr},true
            }
            assert(world_query_read(read,{&queries}).user==&w.list)
        },{}},
        {"a function received a storage to write",proc(w:^Rev_World,ref:World_Ref,root,child:Entity) {
            w.storage_revisions[1]+=1 // as its call_ does before it runs
            append(&w.list.items,4)
        },{false,true,false}},
        {"code outside the loop asked for a storage",proc(w:^Rev_World,ref:World_Ref,root,child:Entity) {world_storage_of(ref,Rev_Count).value=7},{false,false,true}},
        {"it asked for it by its index",proc(w:^Rev_World,ref:World_Ref,root,child:Entity) {(cast(^Rev_List)world_storage_at(ref,1)).items[0]=9},{false,true,false}},
        {"a settle with nothing pending",proc(w:^Rev_World,ref:World_Ref,root,child:Entity) {settle(ref.info,w,nil)},{}},
        {"a settle that links an entity",proc(w:^Rev_World,ref:World_Ref,root,child:Entity) {
            add(&w.parents,child,Parent{root,0})
            settle(ref.info,w,nil)
        },{true,false,false}},
        {"the World was cleared",proc(w:^Rev_World,ref:World_Ref,root,child:Entity) {
            w.count.value=0
            revisions_moved(w.storage_revisions[:3])
        },{true,true,true}},
    }
    read:[3]Seen
    reads :: proc(w:^Rev_World,read:^[3]Seen) -> (changed:[3]bool) {
        for &seen,k in read {changed[k]=touched(Stamp(Rev_Count){&w.storage_revisions[k]},&seen)}
        return
    }
    testing.expect_value(t,reads(&w,&read),[3]bool{true,true,true})
    for c,at in cases {
        // Half way, another copy is kept as the World is: a correction goes back to it below.
        if at==5 {testing.expect(t,world_copy_changed(&info,&older,&w,older_marks[:]))}
        c.act(&w,ref,root,child)
        testing.expectf(t,reads(&w,&read)==c.copied,"%s: who reads the storages by change was told otherwise",c.what)
        before:=kept.storage_revisions
        testing.expect(t,world_copy_changed(&info,&kept,&w,marks[:]))
        for &storage,k in info.storages {
            testing.expectf(t,(kept.storage_revisions[k]!=before[k])==c.copied[k],"%s: %s was %s",c.what,storage.name,c.copied[k]?"not copied":"copied")
        }
        testing.expect(t,world_copy(&info,&whole,&w))
        for &storage in info.storages {
            testing.expectf(t,value_equal(rawptr(uintptr(&kept)+storage.offset),rawptr(uintptr(&whole)+storage.offset),storage.info),"%s: the copy of %s is not what a whole copy holds",c.what,storage.name)
        }
    }
    // A correction: the World is the older copy again. The copy it came from keeps its marks,
    // and the next copy into it takes nothing; the other takes what differs.
    testing.expect(t,world_copy(&info,&w,&older))
    testing.expect_value(t,reads(&w,&read),[3]bool{true,true,true})
    testing.expect(t,touched(Stamp(Rev_Count){},&read[0]),"a Stamp of no World always says it changed")
    copy_marks_follow(ref,older_marks[:],marks[:])
    copy_marks_follow(ref,older_marks[:],older_marks[:])
    before:=older.storage_revisions
    testing.expect(t,world_copy_changed(&info,&older,&w,older_marks[:]))
    testing.expect_value(t,older.storage_revisions,before)
    testing.expect(t,world_copy_changed(&info,&kept,&w,marks[:]) && world_copy(&info,&whole,&w))
    for &storage in info.storages {
        testing.expectf(t,value_equal(rawptr(uintptr(&kept)+storage.offset),rawptr(uintptr(&whole)+storage.offset),storage.info),"after a correction the copy of %s is not what a whole copy holds",storage.name)
    }
    // What the World writes after it is none of what the copies of before it hold.
    world_storage_of(ref,Rev_Count).value=3
    testing.expect(t,world_copy_changed(&info,&older,&w,older_marks[:]))
    testing.expect_value(t,older.count.value,i32(3))
    // Two Worlds swapped are both others.
    swapped:=[2]type_of(w.storage_revisions){w.storage_revisions,kept.storage_revisions}
    revisions_swapped(w.storage_revisions[:3],kept.storage_revisions[:3])
    for k in 0..<3 {testing.expect(t,w.storage_revisions[k]>max(swapped[0][k],swapped[1][k]) && kept.storage_revisions[k]==w.storage_revisions[k])}
}

@(private) Roll_Value :: struct {x:f32,n:u32}
@(private) Roll_Ref :: struct {at:^u32,n:u32} // a pointer: its table is restored by copy and swap
@(private) Roll_Log :: struct {using queue:Events(u32)}

@(private)
@(test_world)
Roll_World :: struct {
    using world:Test_World,
    disabled:Table(Disabled),
    parents:Table(Parent),
    values:Table(Roll_Value),
    refs:Table(Roll_Ref),
    hierarchy:Hierarchy,
    log:Roll_Log,
}

@(private="file") ROLL_FRAMES :: 6

@(test)
restoring_and_resimulating_repeats_each_world_state_hash :: proc(t:^testing.T) {
    w,snapshot,stage:Roll_World
    info:=test_worlds(t,[]^Roll_World{&w,&snapshot,&stage})
    if info==nil {return}
    marks:=make([]Copy_Mark,copy_marks_count(info),context.temp_allocator)
    e:=create(&w.entities)
    add(&w.values,e,Roll_Value{1,2})
    test_world_settle(&w)
    push(&w.log.queue,u32(1))
    if !testing.expect(t,world_copy_changed(info,&snapshot,&w,marks)) {return}
    initial:=world_state_hash(&w,info)
    testing.expect_value(t,world_state_hash(&snapshot,info),initial)
    hashes:[ROLL_FRAMES]u64
    for replay in ([2]bool{false,true}) {
        if replay {
            restored,_:=world_restore(info,&w,&snapshot,&stage,marks)
            if !testing.expect(t,restored) {return}
            testing.expect_value(t,world_state_hash(&w,info),initial)
        }
        for &hash,i in hashes {
            if i==2 {disable(&w.values,e)}
            if i==3 {enable(&w.values,e)}
            if row:=edit(&w.values,e);row!=nil {row.n+=u32(i+1)}
            push(&world_storage_of(test_world_ref(&w),Roll_Log).queue,u32(i))
            test_world_settle(&w)
            actual:=world_state_hash(&w,info)
            if replay {testing.expectf(t,hash==actual,"diverged on tick %d",i)}
            else {hash=actual}
        }
    }
    hash:=hashes[len(hashes)-1]
    w.log.items[0]+=1
    testing.expect(t,world_state_hash(&w,info)!=hash)
    w.log.items[0]-=1
    edit(&w.values,e).x+=1
    test_world_settle(&w)
    testing.expect(t,world_state_hash(&w,info)!=hash)
}

@(test)
world_hash_ignores_local_storage_transient_fields_and_copy_cursors :: proc(t:^testing.T) {
    f:Hierarchy_Fixture
    if !test_world_init(t,&f) {return}
    defer test_world_destroy(&f)
    info:=test_world_info(&f)
    e:=create(&f.entities)
    add(&f.locals,e,TRANSFORM_IDENTITY)
    test_world_settle(&f)
    transforms_after_simulate(read(&f.locals),ref(&f.hierarchy),&f.worlds,&f.propagation)
    test_world_settle(&f)
    hash:=world_state_hash(&f,info)
    f.propagation.pass+=1
    f.worlds.values[0].previous.position.x+=1
    f.hierarchy.seen.version+=1
    f.storage_revisions[0]+=1
    testing.expect_value(t,world_state_hash(&f,info),hash)
    revisions:=f.storage_revisions
    tracking:mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracking,context.allocator)
    defer mem.tracking_allocator_destroy(&tracking)
    {
        context.allocator=mem.tracking_allocator(&tracking)
        context.temp_allocator=context.allocator
        _=world_state_hash(&f,info)
    }
    testing.expect_value(t,tracking.total_allocation_count,i64(0))
    testing.expect(t,revisions==f.storage_revisions)
    _=create(&f.entities)
    testing.expect(t,world_state_hash(&f,info)!=hash)
}

// Whether a table holds what another does, row by row: entities, on and off,
// values and whether each row is added.
@(private="file")
roll_rows_equal :: proc(a,b:^Raw_Table,size:int) -> bool {
    if a.on!=b.on || len(a.stamps)!=len(b.stamps) || !slice.equal(a.entities[:],b.entities[:]) || !raw_off_equal(a,b) {return false}
    for row in 0..<len(a.stamps) {
        if (a.stamps[row]~b.stamps[row])&1==1 {return false}
        if size>0 && mem.compare_ptrs(raw_at(a,size,row),raw_at(b,size,row),size)!=0 {return false}
    }
    return true
}

// A rollback brings the World back to a copy the history keeps, after random
// writes, creates, destroys, turns, reparents and events: the World is then
// what the copy holds, as a whole restore would leave it, and whether each
// row is added with it. A table of flat values that kept its rows gives its
// readers exactly the rows that differed, and one that did not, or whose
// values hold a pointer, is read whole. After several rollbacks in a row the
// history still copies only what changed.
@(test)
a_rollback_gives_the_readers_of_each_table_the_rows_it_brought_back :: proc(t:^testing.T) {
    info,described:=test_info(t,Roll_World)
    if !described {return}
    defer test_info_destroy(&info)
    w,stage:Roll_World
    frames:[ROLL_FRAMES]Roll_World
    marks:[ROLL_FRAMES][]Copy_Mark
    taken:[ROLL_FRAMES]int // the tick each frame holds, -1: none
    testing.expect(t,world_init(&info,.World,&w,context.allocator) && world_init(&info,.World,&stage,context.allocator))
    for &frame,k in frames {
        testing.expect(t,world_init(&info,.World,&frame,context.allocator))
        marks[k]=make([]Copy_Mark,copy_marks_count(&info))
        taken[k]=-1
    }
    defer {
        world_destroy(&info,.World,&w);world_destroy(&info,.World,&stage)
        for &frame,k in frames {world_destroy(&info,.World,&frame);delete(marks[k])}
    }
    ref:=world_ref(&w,&info)
    random:=u64(27) // its rollbacks bring back gone rows of indices born after the copy
    next :: proc(random:^u64,n:int) -> int {
        random^~=random^<<13;random^~=random^>>7;random^~=random^<<17
        return int(random^%u64(n))
    }
    pointed:u32
    made:[dynamic]Entity
    defer delete(made)
    seen:=make([]Seen,len(info.tables))
    defer delete(seen)
    expected:=make([]int,len(info.tables)) // rows each reader sees after a rollback, -1: the whole table
    defer delete(expected)
    log:=-1
    for &s,k in info.storages {if s.info.id==Roll_Log {log=k}}
    rollbacks,read_whole,rows_back,added_back:=0,0,0,0
    tick:=0
    for step in 0..<400 {
        slot:=tick%ROLL_FRAMES
        testing.expect(t,world_copy_changed(&info,&frames[slot],&w,marks[slot]))
        taken[slot]=tick
        // A rollback to a tick still kept: one in five ticks, and several in a row now and then.
        if step%5==4 || step%37<3 && step>10 {
            back:=1+next(&random,ROLL_FRAMES-1)
            from:=(tick-back)%%ROLL_FRAMES
            if tick-back<0 || taken[from]!=tick-back {continue}
            src:=&frames[from]
            for &table,k in info.tables {
                live,kept:=world_table_at(ref,&table),world_table_at(world_ref(src,&info),&table)
                _=raw_changes(live,&seen[k])
                expected[k]=0
                mark:=marks[from][k]
                if mark.valid && mark.version==live.version && mark.layout==live.layout && len(live.pending)==0 {continue}
                if !table.flat || live.on!=kept.on || !slice.equal(live.entities[:],kept.entities[:]) || !flags_equal(live,kept) {
                    expected[k]=-1
                    continue
                }
                size:=table.info.size
                for row in 0..<len(live.stamps) {
                    parity:=(live.stamps[row]~kept.stamps[row])&1==1
                    if parity || size>0 && mem.compare_ptrs(raw_at(live,size,row),raw_at(kept,size,row),size)!=0 {
                        expected[k]+=1
                        if parity {added_back+=1}
                    }
                }
            }
            ok,_:=world_restore(&info,&w,src,&stage,marks[from])
            testing.expect(t,ok)
            rollbacks+=1
            for &table,k in info.tables {
                live:=world_table_at(ref,&table)
                testing.expectf(t,roll_rows_equal(live,world_table_at(world_ref(src,&info),&table),table.info.size),"%s is not what the copy holds after a rollback",table.name)
                c:=raw_changes(live,&seen[k],true)
                rows:=0
                for _ in raw_each_changed(live,&c) {rows+=1}
                if expected[k]<0 {
                    testing.expectf(t,c.all,"%s did not keep its rows, and its readers are not told to read it whole",table.name)
                    read_whole+=1
                } else {
                    testing.expectf(t,!c.all && len(c.gone)==0 && rows==expected[k],"the readers of %s see %d rows, and %d went back",table.name,rows,expected[k])
                    rows_back+=rows
                }
            }
            for &s in info.storages {
                if s.place!=.World {continue}
                testing.expectf(t,value_equal(rawptr(uintptr(&w)+s.offset),rawptr(uintptr(src)+s.offset),s.info),"%s is not what the copy holds after a rollback",s.name)
            }
            for e in made {testing.expect(t,alive(&w.entities,e)==alive(&src.entities,e))}
            for &other,k in marks {if k!=from {copy_marks_follow(ref,marks[from],other)}}
            copy_marks_follow(ref,marks[from],marks[from])
            // The copy it came from holds what the World does: copying it again copies nothing.
            versions:=make([]u64,len(info.tables),context.temp_allocator)
            for &table,k in info.tables {versions[k]=world_table_at(world_ref(src,&info),&table).version}
            revisions:=src.storage_revisions
            testing.expect(t,world_copy_changed(&info,src,&w,marks[from]))
            for &table,k in info.tables {testing.expectf(t,world_table_at(world_ref(src,&info),&table).version==versions[k],"%s was copied again into the copy the World came from",table.name)}
            testing.expect(t,src.storage_revisions==revisions)
            tick-=back
            for &other in taken {if other>tick {other=-1}}
            continue
        }
        // What a tick does.
        for _ in 0..<1+next(&random,6) {
            switch next(&random,9) {
            case 0,1:
                e:=create(&w.entities)
                append(&made,e)
                add(&w.values,e,Roll_Value{f32(next(&random,100)),0})
                if next(&random,2)==0 {add(&w.refs,e,Roll_Ref{&pointed,1})}
            case 2:
                if count(&w.values)>0 {destroy(&w.entities,entity_at(&w.values,next(&random,count(&w.values))))}
            case 3,4:
                if count(&w.values)>0 {edit_at(&w.values,next(&random,count(&w.values))).x+=1}
            case 5:
                if count(&w.values)>0 {row:=next(&random,count(&w.values));edit_at(&w.values,row)^=at(&w.values,row)}
            case 6:
                if count(&w.values)>1 {
                    child,parent:=entity_at(&w.values,next(&random,count(&w.values))),entity_at(&w.values,next(&random,count(&w.values)))
                    if entity_index(parent)<entity_index(child) {add(&w.parents,child,Parent{parent,i32(next(&random,3))})}
                }
            case 7:
                if raw_count(raw(&w.values))>0 {
                    e:=w.values.entities[next(&random,raw_count(raw(&w.values)))]
                    set_on(&w.values,e,next(&random,2)==0)
                }
            case 8:
                w.storage_revisions[log]+=1
                push(&w.log.queue,u32(tick))
            }
        }
        settle(&info,&w,nil)
        tick+=1
    }
    testing.expect(t,rollbacks>20 && read_whole>0 && rows_back>0 && added_back>0,"the sequence did not cover a rollback by rows, one read whole and one that brings back added rows")
}

@(private) @(storage,life="transient") Roll_Reader :: struct {cursor:u64}

@(private)
@(test_world)
Rewound_World :: struct {
    using world:Test_World,
    log:Roll_Log,
    late:Roll_Reader, // a reader of the frame, whose cursor stays in its World
}

// A reader of the frame that read what a tick pushed reads, after a rollback
// to before that tick, what the tick pushes when it runs again, once: with
// the marks of a copy of what changed and without them.
@(test)
a_reader_of_the_frame_reads_once_what_a_tick_run_again_pushes :: proc(t:^testing.T) {
    read :: proc(w:^Rewound_World) -> []u32 {
        view:=w.log
        events_read(&view.queue,&w.late.cursor)
        return view.items[:]
    }
    for with_marks in ([2]bool{false,true}) {
        w,kept,stage:Rewound_World
        info:=test_worlds(t,[]^Rewound_World{&w,&kept,&stage})
        if info==nil {return}
        info.events_rewind=proc(world:rawptr) {
            w:=cast(^Rewound_World)world
            w.late.cursor=min(w.late.cursor,log_end(w.log.log))
        }
        marks:=make([]Copy_Mark,with_marks?copy_marks_count(info):0,context.temp_allocator)
        log:=0
        for &s,k in info.storages {if s.info.id==Roll_Log {log=k}}
        push(&w.log.queue,1)
        testing.expect(t,slice.equal(read(&w),[]u32{1}))
        testing.expect(t,world_copy_changed(info,&kept,&w,marks))
        push(&w.log.queue,2)
        w.storage_revisions[log]+=1
        testing.expect(t,slice.equal(read(&w),[]u32{2}))
        ok,_:=world_restore(info,&w,&kept,&stage,marks)
        testing.expect(t,ok)
        push(&w.log.queue,3)
        testing.expectf(t,slice.equal(read(&w),[]u32{3}),"marks %v: the reader of the frame saw %v",with_marks,read(&w))
    }
}

@(test)
value_free_frees_what_a_dynamic_array_holds_with_the_array_allocator :: proc(t:^testing.T) {
    tracking:mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracking,context.allocator)
    defer mem.tracking_allocator_destroy(&tracking)
    owner:=mem.tracking_allocator(&tracking)
    value:Copy_Value
    value.items=make([dynamic]Copy_Item,2,owner)
    value.items[0].slice=make([]i32,3,owner)
    value.items[1].items=make([dynamic]i32,owner)
    append(&value.items[1].items,1)
    // The caller's allocator owns none of it: an arena of a storage's arrays, freed by a World of another allocator.
    frees:=0
    saved:=context
    context.allocator={proc(data:rawptr,mode:runtime.Allocator_Mode,size,alignment:int,old_memory:rawptr,old_size:int,loc:=#caller_location) -> ([]byte,runtime.Allocator_Error) {
        if mode==.Free {(^int)(data)^+=1}
        return nil,nil
    },&frees}
    value_free(&value,type_info_of(Copy_Value))
    context=saved
    testing.expect_value(t,frees,0)
    testing.expect_value(t,len(tracking.allocation_map),0)
}

@(test)
packed_groups_survive_resize_reuse_and_copy_between_worlds :: proc(t:^testing.T) {
    src,dst:Pool(i32)
    defer value_free(&src,type_info_of(Pool(i32)))
    defer value_free(&dst,type_info_of(Pool(i32)))
    a,b,c:int
    testing.expect(t,pool_append(&src,&a,11) && pool_append(&src,&b,22) && pool_append(&src,&c,33))
    testing.expect(t,pool_resize(&src,&a,4) && pool_append(&src,&b,23))
    testing.expect(t,slice.equal(src.values[:],[]i32{11,0,0,0,22,23,33}))
    testing.expect(t,pool_resize(&src,&a,1) && pool_resize(&src,&b,0) && b==0)
    testing.expect(t,value_copy(&dst,&src,type_info_of(Pool(i32))))
    testing.expect(t,pool_append(&dst,&b,42) && pool_items(&dst,b)[0]==42)
    other:=a
    testing.expect(t,pool_resize(&dst,&other,0) && pool_items(&dst,c)[0]==33)
    testing.expect(t,slice.equal(src.values[:],[]i32{11,33}) && pool_items(&src,b)==nil)
    bad:= -1
    testing.expect(t,!pool_resize(&src,&bad,1) && !pool_resize(&src,&a,max(int)))
    testing.expect(t,pool_items(&src,a)[0]==11 && pool_items(&src,c)[0]==33)
}

@(test)
rollback_hash_walks_nested_columns_and_tracks_the_id_sequence :: proc(t:^testing.T) {
    Item :: struct {
        skipped:u8 `mirai:"transient"`,
        pair:[2]u32,
        queues:[2][]u32,
        seen:Seen,
        address:^u8,
    }
    items:[3]Item
    held:=[2]u32{4,5}
    items[2].queues[1]=held[:]
    info:=type_info_of(type_of(items))
    before:=hash_values(&items,info,0,true,1,info.size)
    items[1].skipped=1
    items[1].seen.version=6
    items[0].address=&items[1].skipped
    testing.expect_value(t,hash_values(&items,info,0,true,1,info.size),before)
    items[2].pair[1]=7
    testing.expect(t,hash_values(&items,info,0,true,1,info.size)!=before)
    items[2].pair[1]=0
    held[1]=9
    testing.expect(t,hash_values(&items,info,0,true,1,info.size)!=before)
    held[1]=5
    items[1].queues,items[2].queues=items[2].queues,items[1].queues
    testing.expect(t,hash_values(&items,info,0,true,1,info.size)!=before)

    w:Roll_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    hash:=world_state_hash(&w,test_world_info(&w))
    _=id_next(&w.entities)
    testing.expect(t,world_state_hash(&w,test_world_info(&w))!=hash)
}

@(test)
prediction_reservations_fail_cleanly_and_a_failed_delta_can_be_retried :: proc(t:^testing.T) {
    w,stage:Roll_World
    info:=test_worlds(t,[]^Roll_World{&w,&stage})
    if info==nil {return}
    for i in 0..<STAMP_PAGE {add(&w.values,create(&w.entities),Roll_Value{n=u32(i)})}
    test_world_settle(&w)
    ref:=test_world_ref(&w)
    original:=world_state_hash(&w,info)
    succeeded:=false
    for budget in 0..<80 {
        a:=Copy_Allocation{owner=context.allocator,remaining=budget}
        h:Prediction_History
        if !prediction_init(&h,info,2,{copy_allocator,&a}) {continue}
        defer prediction_destroy(&h)
        if !prediction_save(&h,0,ref) || !prediction_save(&h,1,ref) {continue}
        edit_at(&w.values,13).n=500
        test_world_settle(&w)
        a.remaining=0
        testing.expect(t,!prediction_save(&h,1,ref))
        testing.expect(t,!prediction_restore(&h,1,ref,&stage))
        a.remaining=20
        testing.expect(t,prediction_save(&h,1,ref))
        testing.expect(t,prediction_restore(&h,0,ref,&stage))
        testing.expect_value(t,world_state_hash(&w,info),original)
        testing.expect(t,prediction_restore(&h,1,ref,&stage))
        testing.expect_value(t,w.values.values[13].n,u32(500))
        succeeded=true
        break
    }
    testing.expect(t,succeeded)
}

@(test)
prediction_keeps_unwritten_pools_once_and_separates_writes_across_ring_wrap :: proc(t:^testing.T) {
    w,stage:Roll_World
    info:=test_worlds(t,[]^Roll_World{&w,&stage})
    if info==nil {return}
    ref:=test_world_ref(&w)
    h:Prediction_History
    if !testing.expect(t,prediction_init(&h,info,3)) {return}
    defer prediction_destroy(&h)
    k:=info.storages_by_type[Roll_Log]
    push(&world_storage_of(ref,Roll_Log).queue,u32(17))
    for i in 0..<3 {testing.expect(t,prediction_save(&h,i,ref))}
    testing.expect_value(t,h.shared[k].users,3)
    push(&world_storage_of(ref,Roll_Log).queue,u32(23))
    testing.expect(t,prediction_save(&h,0,ref))
    testing.expect_value(t,h.shared[k].users,2)
    prediction_restore_input(&h,1,ref,Roll_Log)
    testing.expect(t,slice.equal(w.log.items[:],{17,23}),"a queue cannot borrow the snapshot's storage")
    testing.expect(t,prediction_restore(&h,1,ref,&stage))
    testing.expect(t,slice.equal(w.log.items[:],{17}))
    testing.expect(t,prediction_restore(&h,0,ref,&stage))
    testing.expect(t,slice.equal(w.log.items[:],{17,23}))
    prediction_reset(&h)
    testing.expect(t,prediction_save(&h,1,ref))
    testing.expect_value(t,h.shared[k].users,1)
    testing.expect(t,!prediction_restore(&h,0,ref,&stage))
}

@(test)
parking_preserves_live_copy_marks :: proc(t:^testing.T) {
    info,ok:=test_info(t,Rev_World)
    if !ok {return}
    defer test_info_destroy(&info)
    w,other:Rev_World
    for v in ([]^Rev_World{&w,&other}) {testing.expect(t,world_init(&info,.World,v,context.allocator))}
    defer for v in ([]^Rev_World{&w,&other}) {world_destroy(&info,.World,v)}
    a,b:[REV_TABLES+3]Copy_Mark
    prediction_boundary(world_ref(&w,&info),a[:])
    prediction_park(&info,&w,&other)
    prediction_park(&info,&w,&other)
    prediction_boundary(world_ref(&w,&info),b[:])
    testing.expect_value(t,b,a)
}

@(test)
a_parked_copy_can_have_the_same_stamp_and_a_different_value :: proc(t:^testing.T) {
    a,b:Table(i32)
    table_init(&a,"test");table_init(&b,"test")
    defer table_destroy(&a);defer table_destroy(&b)
    es:Entities;testing.expect(t,entities_init(&es));defer entities_destroy(&es)
    e:=create(&es)
    add(&a,e,10);table_settle(&a,&es)
    add(&b,e,20);table_settle(&b,&es)
    testing.expect_value(t,a.stamps[0],b.stamps[0])
    raw_restore(raw(&a),raw(&b),size_of(i32),restore_since(raw(&a),raw(&b),{}),nil)
    testing.expect_value(t,a.values[0],i32(20))
}
