package terrain

import "core:testing"
import "mirai:core"
import "mirai:host"
import "mirai:std/base"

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

@(test)
prediction_restores_both_sides_of_fixed_chunk_creation :: proc(t:^testing.T) {
    root:=base.test_folder(t,"terrain")
    assets:host.Assets
    if !testing.expect(t,host.assets_init(&assets,{root=root,capacity=32})) {return}
    defer host.assets_destroy(&assets)
    app:=host.App{assets=&assets,allocator=context.allocator}
    source:Source
    if !testing.expect(t,source_make(&source,.Heightfield,{9,1,9},1,4)) {return}
    defer source_destroy(&source)
    source.revision=1
    id:=base.Asset_Id{71,72}
    terrain_test_write(t,&assets,"source.terrain",&source,id)
    w,stage:Terrain_Test_World
    if !terrain_test_world_init(t,&w) {return}
    defer terrain_test_world_free(&w)
    if !terrain_test_world_init(t,&stage) {return}
    defer terrain_test_world_free(&stage)
    resident:Terrain_Resident
    defer terrain_resident_free(&resident)
    owner:=core.create(&w.entities)
    core.add(&w.transforms,owner,core.TRANSFORM_IDENTITY)
    core.add(&w.terrains,owner,Terrain{source=id,revision=1})
    test_world_settle(&w.w)
    ref:=test_world_ref(&w.w)
    history:core.Prediction_History
    if !testing.expect(t,core.prediction_init(&history,ref.info,2)) {return}
    defer core.prediction_destroy(&history)
    if !testing.expect(t,core.prediction_save(&history,0,ref)) {return}
    core.revisions_moved(w.storage_revisions[:])
    test_step(&w.terrain,core.commands_of(ref),&resident,&app,&w.problems)
    test_world_settle(&w.w)
    if !testing.expect_value(t,len(w.chunks.values),4) {return}
    first:=w.chunks.entities[0]
    if !testing.expect(t,core.prediction_save(&history,1,ref)) {return}
    if !testing.expect(t,core.prediction_restore(&history,0,ref,&stage.w)) {return}
    testing.expect_value(t,len(w.chunks.values),0)
    testing.expect(t,!core.alive(&w.entities,first))
    testing.expect_value(t,len(w.data.entries),0)
    if !testing.expect(t,core.prediction_restore(&history,1,ref,&stage.w)) {return}
    testing.expect_value(t,len(w.chunks.values),4)
    testing.expect_value(t,len(w.data.entries),1)
    testing.expect(t,core.alive(&w.entities,first))
    testing.expect_value(t,w.chunks.values[0].owner,owner)
}
