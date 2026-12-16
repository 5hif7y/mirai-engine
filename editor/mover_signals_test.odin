package editor

import "core:testing"
import "mirai:core"
import "mirai:editor/history"
import erender "mirai:engine/render"
import "mirai:engine/scene"
import mm "mirai:std/math"
import "mirai:ui"

@(private)
@(test_world)
Mover_Edit_World :: struct {
    using world:Test_World,
    using scene_tables:Test_Scene,
    movers:core.Table(scene.Mover),
    bindings:core.Table(scene.Signals),
    lights:core.Table(erender.Point_Light),
    meshes:core.Table(erender.Mesh_Renderer),
    interactables:core.Table(scene.Interactable),
}

@(test)
mover_points_capture_local_pose_and_compact_within_capacity :: proc(t:^testing.T) {
    m:=scene.MOVER_DEFAULT
    origin:=mm.Transform{position={3,2,1},rotation=1,scale={2,1,1}}
    m.points[0]={position={1,0,0},rotation_axis={0,1,0},rotation_angle_deg=90}
    testing.expect(t,!mover_point_remove(&m,0))
    testing.expect(t,mover_point_add(&m))
    pose:=mm.Transform{position={6,4,1},rotation=1,scale={4,1,1}}
    testing.expect(t,mover_point_capture(&m,1,origin,pose))
    testing.expect_value(t,m.points[1].position,[3]f32{3,2,0})
    sampled,ok:=scene.mover_sample(&m,core.from_math(origin),2)
    testing.expect(t,ok && sampled.position==pose.position && sampled.scale==pose.scale)
    testing.expect(t,abs(sampled.rotation.w-1)<1e-5)
    testing.expect(t,mover_point_remove(&m,0))
    testing.expect(t,m.points[0].position=={3,2,0} && m.points[1]=={})
    for mover_point_add(&m) {}
    testing.expect(t,m.point_count==scene.MOVER_POINTS && !mover_point_add(&m))
    testing.expect(t,!mover_point_remove(&m,-1) && !mover_point_remove(&m,scene.MOVER_POINTS))
    testing.expect(t,!mover_point_capture(&m,scene.MOVER_POINTS,origin,pose))
    m.point_count=255
    testing.expect(t,!mover_point_add(&m) && !mover_point_remove(&m,0))
    _,valid:=scene.mover_sample(&m,core.from_math(origin),1)
    testing.expect(t,!valid)
}

@(test)
mover_scrub_and_playback_restore_draw_pose_without_editing :: proc(t:^testing.T) {
    w:Mover_Edit_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    ref:=test_world_ref(&w)
    e:=core.create(&w.entities)
    origin:=core.TRANSFORM_IDENTITY
    origin.position.x=3
    m:=scene.MOVER_DEFAULT
    m.points[0]={position={4,0,0},rotation_axis={0,1,0},rotation_angle_deg=720}
    core.add(&w.transforms,e,origin)
    core.add(&w.movers,e,m)
    test_world_settle(&w)
    draws:erender.Draw_Transforms
    defer erender.draw_transforms_free(&draws)
    v:=Viewport{mover={entity=e,world=ref.data,preview={active=true,progress=0.25}}}
    for existing in ([2]bool{false,true}) {
        if existing {core.entity_map_put(&draws.roots,e,{transform=mm.TRANSFORM_IDENTITY})}
        mover_preview_place(&v,ref,&draws)
        draw:=core.entity_map_get(&draws.roots,e)
        testing.expect(t,draw!=nil && draw.local && draw.transform.position.x==4)
        testing.expect(t,draw!=nil && abs(draw.transform.rotation.y)>0.999)
        testing.expect_value(t,entity_local(ref,e),core.to_math(origin))
        mover_preview_restore(&v,&draws)
        prior:=core.entity_map_get(&draws.roots,e)
        testing.expect(t,existing && prior!=nil && prior.transform==mm.TRANSFORM_IDENTITY ||
                         !existing && prior==nil)
    }
    v.mover.preview={}
    mover_preview_place(&v,ref,&draws)
    testing.expect(t,!v.mover.placed)
    p:=Mover_Preview{active=true,running=true}
    m.start_delay,m.bounce,m.bounce_delay=0.5,true,0.25
    mover_advance(&p,&m,1.625)
    testing.expect(t,p.progress==1)
    mover_advance(&p,&m,0.625)
    testing.expect(t,p.progress==0.5)
    mover_advance(&p,&m,0.5)
    testing.expect(t,p=={})
    testing.expect_value(t,entity_local(ref,e),core.to_math(origin))
}

@(test)
mover_waypoint_drag_and_capture_are_individual_undo_steps :: proc(t:^testing.T) {
    w:Mover_Edit_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    ref:=test_world_ref(&w)
    e:=core.create(&w.entities)
    core.add(&w.ids,e,core.Id{1})
    core.add(&w.transforms,e,core.TRANSFORM_IDENTITY)
    core.add(&w.movers,e,scene.MOVER_DEFAULT)
    test_world_settle(&w)
    f:Test_Session
    test_session_open(&f,ref)
    defer test_session_close(&f)
    s,v:=&f.s,&f.viewport
    v.mover={entity=e,world=ref.data}
    v.size,v.view_projection={800,600},mm.MAT4_IDENTITY
    v.pointer={400,322}
    testing.expect(t,mover_pick(s,ref) && v.mover.point==1 && v.tool==.Move)
    defer delete(v.gizmo.items)
    g:=Gizmo{visible=true,axes=AXES,size=1,ends={{100,0},{0,100},{0,0}}}
    for cancel in ([2]bool{true,false}) {
        v.pointer={}
        testing.expect(t,gizmo_begin(s,ref,g,.X))
        v.gizmo.drag.screen_mode=true
        v.pointer.x=100
        gizmo_drag(s,ref)
        v.pointer.x=200
        gizmo_drag(s,ref)
        if cancel {gizmo_cancel(s,ref)} else {gizmo_end(s)}
        history.edits_flush(&f.edits,ref,&f.selection)
        m,_:=entity_get(ref,e,scene.Mover)
        testing.expect(t,m.points[0].position.x==(0 if cancel else 2))
        testing.expect_value(t,entity_local(ref,e),mm.TRANSFORM_IDENTITY)
    }
    testing.expect_value(t,len(f.edits.steps),1)
    testing.expect(t,history.undo(&f.edits,ref,&f.selection))
    before,_:=entity_get(ref,e,scene.Mover)
    testing.expect(t,before==scene.MOVER_DEFAULT)
    testing.expect(t,history.redo(&f.edits,ref,&f.selection))
    after,_:=entity_get(ref,e,scene.Mover)
    testing.expect(t,after.points[0].position.x==2)
    c:=inspect_component(s,ref,scene.Mover,{e})
    mover_capture(&c,&v.mover,after,0)
    t1:=mm.TRANSFORM_IDENTITY
    t1.position.y=5
    testing.expect(t,transform_set(s,e,t1))
    history.edits_flush(&f.edits,ref,&f.selection)
    mover_capture(&c,&v.mover,after,1)
    history.edits_flush(&f.edits,ref,&f.selection)
    captured,_:=entity_get(ref,e,scene.Mover)
    testing.expect(t,captured.points[0].position.y==5 && entity_local(ref,e)==mm.TRANSFORM_IDENTITY)
    testing.expect(t,history.undo(&f.edits,ref,&f.selection))
    testing.expect_value(t,entity_local(ref,e),t1)
    testing.expect(t,history.redo(&f.edits,ref,&f.selection))
    testing.expect_value(t,entity_local(ref,e),mm.TRANSFORM_IDENTITY)
}

@(test)
output_picker_defaults_only_single_receivers_and_journals_bindings :: proc(t:^testing.T) {
    w:Mover_Edit_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    ref:=test_world_ref(&w)
    lever,light,door:=core.create(&w.entities),core.create(&w.entities),core.create(&w.entities)
    core.add(&w.ids,lever,core.Id{1})
    core.add(&w.ids,light,core.Id{2})
    core.add(&w.ids,door,core.Id{3})
    core.add(&w.interactables,lever,scene.INTERACTABLE_DEFAULT)
    core.add(&w.lights,light,{})
    core.add(&w.movers,door,scene.MOVER_DEFAULT)
    core.add(&w.meshes,door,{})
    test_world_settle(&w)
    f:Test_Session
    test_session_open(&f,ref)
    defer test_session_close(&f)
    for target,i in ([2]core.Entity{light,door}) {
        f.viewport.pick={active=true,kind=.Output,owner=lever,offset=i}
        inspector_pick_finish(&f.s,ref,target)
        test_world_settle(&w)
        history.edits_flush(&f.edits,ref,&f.selection)
        bindings,ok:=entity_get(ref,lever,scene.Signals)
        out:=bindings.outputs[i]
        testing.expect(t,ok && !f.viewport.pick.active && out.target==target)
        testing.expect(t,out.event==.On_Interacted)
        if i==0 {
            testing.expect(t,out.action==.Toggle && out.component==erender.SIGNAL_POINT_LIGHT)
        } else {
            testing.expect(t,out.action==.Activate && out.component==scene.SIGNAL_ANY)
            testing.expect(t,signal_receivers(ref,target).count==3)
        }
        testing.expect(t,history.undo(&f.edits,ref,&f.selection))
        prior,exists:=entity_get(ref,lever,scene.Signals)
        testing.expect(t,exists==(i>0) && prior.outputs[i]=={})
        testing.expect(t,history.redo(&f.edits,ref,&f.selection))
        restored,_:=entity_get(ref,lever,scene.Signals)
        testing.expect(t,restored==bindings)
    }
    directed:=scene.Signal_Output{event=.On_Interacted,target=door,component=scene.SIGNAL_MOVER,
        action=.Activate,indexed=true,index=1}
    signal_write(&f.s,ref,lever,1,directed)
    history.edits_flush(&f.edits,ref,&f.selection)
    testing.expect(t,history.undo(&f.edits,ref,&f.selection))
    before,_:=entity_get(ref,lever,scene.Signals)
    testing.expect(t,!before.outputs[1].indexed)
    testing.expect(t,history.redo(&f.edits,ref,&f.selection))
    after,_:=entity_get(ref,lever,scene.Signals)
    testing.expect(t,after.outputs[1]==directed && after.outputs[0].target==light)
}

@(test)
mover_and_output_controls_fit_the_details_dock :: proc(t:^testing.T) {
    w:Mover_Edit_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    ref:=test_world_ref(&w)
    e:=core.create(&w.entities)
    core.add(&w.ids,e,core.Id{1})
    core.add(&w.names,e,core.name_make("Elevator"))
    core.add(&w.transforms,e,core.TRANSFORM_IDENTITY)
    m:=scene.MOVER_DEFAULT
    m.point_count,m.loop,m.bounce=scene.MOVER_POINTS,true,true
    core.add(&w.movers,e,m)
    core.add(&w.bindings,e,scene.Signals{outputs={0={target=e,action=.Activate}}})
    test_world_settle(&w)
    f:Test_Session
    test_session_open(&f,ref)
    defer test_session_close(&f)
    ctx:ui.Context
    if !testing.expect(t,test_ui_init(&ctx)) {return}
    defer ui.context_destroy(&ctx)
    ins:Inspector
    defer core.value_free(&ins,type_info_of(Inspector))
    f.gui.ctx,f.s.inspector=&ctx,&ins
    history.selection_set(&f.selection,{e})
    mover_update(&f.s,ref,0)
    f.viewport.mover.point=2
    c:=inspect_component(&f.s,ref,scene.Mover,{e})
    c.width=RIGHT_WIDTH.max-28
    for _ in 0..<3 {
        ui.frame_begin(&ctx,{size={RIGHT_WIDTH.max,1600},pointer_absent=true})
        if ui.box(&ctx,{width=ui.fixed(c.width),height=ui.FIT,direction=.Column}) {
            mover_rows(&c)
            signal_rows(&f.s,ref,e)
        }
        frame:=ui.frame_end(&ctx)
        testing.expect(t,!frame.overflow && ctx.stats.layout_errors==0)
        for name in ([]string{"preview","reset","capture_origin","add_point"}) {
            rect,found:=ui.widget_rect(&ctx,ui.id(&ctx,name))
            testing.expect(t,found && rect.w>0 && rect.x+rect.w<=c.width+1)
        }
    }
}
