package host

import "mirai:core"
import "mirai:std/base"

// What the rows of a record type mean is known by the package that runs them: a plugin that refuses a
// row while the game runs says it here too, for a check with no game running.
//
// The default of a @(storage,life="host") with this sole field registers check, which appends what the
// loaded rows (app_record_set) would fail with; false without memory.
Record_Check_Provider :: struct {
    check:proc(app:^App,problems:^[dynamic]Record_Problem) -> bool,
}

Record_Problem :: struct {
    table:base.Asset_Id,
    row:[core.RECORD_NAME]u8 `mirai:"text"`,
    text:[core.PROBLEM_TEXT]u8 `mirai:"text"`, // what fails and how to fix it
}

// What the rows of the project would fail with in its game, by every provider of its world.
records_check :: proc(app:^App,allocator:=context.temp_allocator) -> (problems:[]Record_Problem,ok:bool) {
    if app==nil || app.info==nil {return}
    context.allocator=allocator
    found:=make([dynamic]Record_Problem)
    for &s in app.info.storages {
        if !provider_is(&s,.Shared,Record_Check_Provider) {continue}
        provider:Record_Check_Provider
        s.default(&provider)
        if provider.check!=nil {provider.check(app,&found) or_return}
    }
    return found[:],true
}

// The rows of T of an application, loaded or brought up to date.
app_records :: proc(app:^App,$T:typeid) -> core.Records(T) {
    if app==nil {return {}}
    index:=core.record_of_ref(app.info,core.Record(T))
    return {app_record_set(app,index)} if index>=0 else {}
}
