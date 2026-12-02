package render

import "base:runtime"
import "core:testing"
import "mirai:core"
import gpu "mirai:render"
import mm "mirai:std/math"

@(test)
set_hidden_gives_and_takes_hidden_once :: proc(t:^testing.T) {
    w:Render_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    e:=core.create(&w.entities)
    set_hidden(&w.hidden,e,true)
    set_hidden(&w.hidden,core.NONE,true)
    test_world_settle(&w)
    testing.expect(t,core.has(&w.hidden,e) && core.count(&w.hidden)==1)
    set_hidden(&w.hidden,e,true)
    test_world_settle(&w)
    testing.expect_value(t,core.count(&w.hidden),1)
    set_hidden(&w.hidden,e,false)
    test_world_settle(&w)
    testing.expect(t,!core.has(&w.hidden,e))
}

@(test)
an_entity_is_drawn_between_its_last_two_ticks_at_the_alpha_of_the_frame :: proc(t:^testing.T) {
    previous,current:=mm.TRANSFORM_IDENTITY,mm.TRANSFORM_IDENTITY
    current.position={2,0,0}
    world:=core.World_Transform{current,previous}
    testing.expect_value(t,drawn_transform(world,core.FRAME_TIME_DEFAULT),current)
    testing.expect_value(t,drawn_transform(world,{alpha=1}),current)
    testing.expect_value(t,drawn_transform(world,{alpha=0.5}).position,[3]f32{1,0,0})
    testing.expect_value(t,drawn_transform(world,{alpha=0}).position,previous.position)
}

// An allocator that serves `remaining` requests of its owner and refuses the rest.
@(private)
Memory_Limit :: struct {owner:runtime.Allocator,remaining:int}

@(private)
memory_limit_proc :: proc(data:rawptr,mode:runtime.Allocator_Mode,size,alignment:int,old_memory:rawptr,old_size:int,loc:=#caller_location) -> ([]byte,runtime.Allocator_Error) {
    limit:=(^Memory_Limit)(data)
    if mode==.Alloc || mode==.Alloc_Non_Zeroed || mode==.Resize || mode==.Resize_Non_Zeroed {
        if limit.remaining<=0 {return nil,.Out_Of_Memory}
        limit.remaining-=1
    }
    return limit.owner.procedure(limit.owner.data,mode,size,alignment,old_memory,old_size,loc)
}

@(test)
draw_placement_corrects_a_camera_and_the_mesh_it_carries :: proc(t:^testing.T) {
    parent,camera,mesh:=core.entity_make(1,1),core.entity_make(2,1),core.entity_make(3,1)
    worlds:core.Table(core.World_Transform);defer core.table_destroy(&worlds)
    locals:core.Table(core.Transform);defer core.table_destroy(&locals)
    parents:core.Table(core.Parent);defer core.table_destroy(&parents)
    cameras:core.Table(Camera);defer core.table_destroy(&cameras)
    exposures:core.Table(Exposure);defer core.table_destroy(&exposures)
    draws:Draw_Transforms;defer draw_transforms_free(&draws)
    base:=mm.TRANSFORM_IDENTITY;base.position.x=16000
    local:=mm.TRANSFORM_IDENTITY;local.position.z=.4
    for e in ([3]core.Entity{parent,camera,mesh}) {
        core.table_append(&worlds,e,{transform=base,previous=base})
        core.table_append(&locals,e,core.from_math(local))
    }
    core.table_append(&parents,camera,{entity=parent})
    core.table_append(&parents,mesh,{entity=camera})
    core.table_append(&cameras,camera,CAMERA_DEFAULT)
    root:=base;root.position.y=4
    eye:=mm.TRANSFORM_IDENTITY;eye.position.y=1
    core.entity_map_put(&draws.roots,parent,{transform=root})
    core.entity_map_put(&draws.roots,camera,{transform=eye,local=true})
    worlds_r,parents_r,cameras_r:=core.read(&worlds),core.read(&parents),core.read(&cameras)
    view:core.View
    view_of_camera(&view,cameras_r,core.read(&exposures),worlds_r,camera,{1920,1080},
        nil,false,parents_r,core.ref(&draws),{alpha=.5})
    testing.expect_value(t,view.position,mm.Vec3{16000,5,0})
    world,_:=core.get(worlds_r,mesh)
    anchor,transform:=instance_place(world,{alpha=.5},(^core.Table(Draw_Offset,.Read))(nil),
        parents_r,worlds_r,core.read(&locals),cameras_r,mesh,core.ref(&draws))
    testing.expect_value(t,anchor,view.position)
    testing.expect_value(t,transform,mm.transform_matrix(local))
    local.position.x=.0004
    core.entity_map_put(&draws.roots,mesh,{transform=local,anchor=view.position})
    anchor,transform=instance_place(world,{alpha=.5},(^core.Table(Draw_Offset,.Read))(nil),
        parents_r,worlds_r,core.read(&locals),cameras_r,mesh,core.ref(&draws))
    testing.expect_value(t,anchor,view.position)
    testing.expect_value(t,transform,mm.transform_matrix(local))
}
