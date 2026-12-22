package terrain

import "core:testing"
import "mirai:core"

// The pages in memory and what counts them come and go as jobs read them, so two runs of a tick may hold
// others: a check of the tick does not read them. An edit it does.
@(test)
loaded_pages_are_not_state_and_edits_are :: proc(t:^testing.T) {
    w:Terrain_Test_World
    if !testing.expect(t,terrain_test_world_init(t,&w)) {return}
    defer test_world_destroy(&w.w)
    info:=test_world_info(&w.w)
    data:=core.world_storage_of(test_world_ref(&w.w),Terrain_Data)
    if !testing.expect(t,data!=nil) {return}
    append(&data.entries,Data_Source{})
    defer {delete(data.entries);data.entries=nil}
    before:=core.world_state_hash(&w.w,info)
    append(&data.entries[0].source.field.blocks,Page_Block{size=9})
    defer delete(data.entries[0].source.field.blocks)
    data.pages_taken+=1
    data.samples+=1024
    data.stats.pages_read+=1
    testing.expect_value(t,core.world_state_hash(&w.w,info),before)
    data.entries[0].change+=1
    testing.expect(t,core.world_state_hash(&w.w,info)!=before)
}
