package asset

import "base:runtime"
import "core:testing"

@(private="file")
document_oom_fixture :: proc(doc:^Document,types:^Types,allocator:runtime.Allocator) -> (int,bool) {
    document_init(doc,KIND_MATERIAL,{31,32},allocator)
    table,error:=document_table_add(doc,"seed",{.Single})
    if error!=.None {return -1,false}
    value:=[1]u32{42}
    _,column_error:=document_column_put(doc,types,table,"value",value[:])
    if column_error!=.None {return -1,false}
    return table,true
}

// Force growth of exactly the target array, then fail every allocation of the add in turn.
@(test)
document_add_preserves_the_seed_and_retries_after_each_allocation_failure :: proc(t:^testing.T) {
    types:Types;types_init(&types);defer types_destroy(&types)
    failure:=Allocation_Failure{owner=context.allocator}
    allocator:=runtime.Allocator{failure_allocator,&failure}
    for c in ([]struct{column:bool,allocations:int}{{false,2},{true,3}}) {
        for budget in 0..=c.allocations {
            failure.remaining=1000
            doc:Document
            table,ready:=document_oom_fixture(&doc,&types,allocator)
            defer document_destroy(&doc)
            if !testing.expect(t,ready) {return}
            if c.column {
                columns:=&doc.tables[table].columns
                tight:=make([dynamic]Doc_Column,len(columns^),len(columns^),allocator)
                copy(tight[:],columns^[:]);delete(columns^);columns^=tight
            } else {
                tight:=make([dynamic]Doc_Table,len(doc.tables),len(doc.tables),allocator)
                copy(tight[:],doc.tables[:]);delete(doc.tables);doc.tables=tight
            }
            old_table:=raw_data(doc.tables)
            seed:=doc.tables[table]
            old_data:=raw_data(seed.columns[0].data)
            add :: proc(doc:^Document,table:int,column:bool) -> (int,Error) {
                if column {return document_column_add(doc,table,"requested",doc.tables[table].columns[0].type)}
                return document_table_add(doc,"requested",{.Single})
            }
            failure.remaining=budget
            added,error:=add(&doc,table,c.column)
            if budget<c.allocations {
                if !testing.expectf(t,error==.Out_Of_Memory && added==-1,"%v, budget %d: %v, %v",c,budget,error,added) {continue}
                testing.expect_value(t,len(doc.tables),1)
                testing.expect_value(t,raw_data(doc.tables),old_table)
                kept:=&doc.tables[table]
                testing.expect_value(t,kept.name,seed.name)
                testing.expect_value(t,kept.name_hash,seed.name_hash)
                testing.expect_value(t,kept.rows,seed.rows)
                testing.expect_value(t,len(kept.columns),1)
                testing.expect_value(t,raw_data(kept.columns),raw_data(seed.columns))
                testing.expect_value(t,raw_data(kept.columns[0].data),old_data)
                _,found_table:=document_table(&doc,"requested")
                _,found_column:=document_column(&doc,table,"requested")
                testing.expect(t,!found_table && !found_column)
                failure.remaining=1000
                added,error=add(&doc,table,c.column)
            }
            if !testing.expect_value(t,error,Error.None) || !testing.expect_value(t,added,1) {continue}
            if c.column {
                testing.expect_value(t,doc.tables[table].columns[added].name,"requested")
                testing.expect_value(t,(^u32)(raw_data(document_cell(&doc,table,added,0)))^,u32(0))
            } else {
                testing.expect_value(t,doc.tables[added].name,"requested")
            }
            testing.expect_value(t,doc.tables[table].rows,1)
            testing.expect_value(t,(^u32)(raw_data(document_cell(&doc,table,0,0)))^,u32(42))
        }
    }
}
