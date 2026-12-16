package editor

import "core:testing"
import "mirai:core"
import "mirai:editor/history"
import erender "mirai:engine/render"
import "mirai:engine/scene"
import "mirai:std/base"
import mm "mirai:std/math"
import "mirai:ui"

@(private)
Test_Emitter :: struct {provider:Signal_Emitter}
TEST_EMITTER_DEFAULT :: Test_Emitter{provider={component=erender.Mesh_Renderer,event=.On_Entered}}

@(private)
Mover_Edit_Extensions :: struct {emitter:Test_Emitter}

@(private)
@(test_world,editor="Mover_Edit_Extensions")
Mover_Edit_World :: struct {
    using world:Test_World,
    using scene_tables:Test_Scene,
    movers:core.Table(scene.Mover),
    states:core.Table(scene.Mover_State),
    targets:core.Table(scene.Mover_Target),
    remotes:core.Table(core.Remote),
    poses:core.Table(core.Pose_Target),
    places:core.Places,
    jumps:core.Jumps,
    requests:scene.Signal_Requests,
    unresolved:scene.Unresolved_References,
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
    mover_advance(&p,&m,origin,1.625,0.125)
    testing.expect(t,p.progress==1)
    mover_advance(&p,&m,origin,0.625,0.125)
    testing.expect(t,p.progress==0.5)
    mover_advance(&p,&m,origin,0.5,0.125)
    testing.expect(t,p=={})
    p={active=true,running=true,progress=0.25}
    mover_advance(&p,&m,origin,0,0.125)
    testing.expect(t,p.pose.position.x==4 && abs(p.pose.rotation.y)>0.999)
    mover_advance(&p,&m,origin,0.75,0.125)
    testing.expect(t,p.progress==1 && p.state.reverse)
    p.running=false
    paused:=p
    mover_advance(&p,&m,origin,1,0.125)
    testing.expect(t,p==paused)
    p.running=true
    mover_advance(&p,&m,origin,0.375,0.125)
    testing.expect(t,p.progress==0.875)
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
    ref.info.names={
        {type=scene.Signal_Component,name="any",value=i64(scene.SIGNAL_ANY)},
        {type=scene.Signal_Component,name="mover",value=i64(scene.SIGNAL_MOVER),requires=scene.Mover},
        {type=scene.Signal_Component,name="point_light",value=i64(erender.SIGNAL_POINT_LIGHT),
         requires=erender.Point_Light},
        {type=scene.Signal_Component,name="mesh_renderer",value=i64(erender.SIGNAL_MESH_RENDERER),
         requires=erender.Mesh_Renderer},
    }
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

@(test)
preview_tracks_runtime_ticks_across_delays_turns_and_loops :: proc(t:^testing.T) {
    for bounce in ([2]bool{false,true}) {
        w:Mover_Edit_World
        if !test_world_init(t,&w) {return}
        defer test_world_destroy(&w)
        m:=scene.MOVER_DEFAULT
        m.duration,m.start_delay,m.bounce_delay,m.loop_delay=0.43,0.19,0.17,0.26
        m.bounce,m.loop,m.auto_start=bounce,true,true
        m.points[0]={rotation_axis={0,1,0},rotation_angle_deg=720}
        origin:=core.TRANSFORM_IDENTITY
        origin.position.x=5
        e:=core.create(&w.entities)
        core.add(&w.transforms,e,origin)
        core.add(&w.movers,e,m)
        test_world_settle(&w)
        tables:=scene.Mover_Tables{core.read(&w.movers),&w.states,core.read(&w.bindings),
                                   &w.requests,nil}
        placer:=core.Placer{&w.transforms,core.read(&w.parents),&w.places,&w.jumps}
        clock:=core.Time{dt=0.1,playing=true}
        p:=Mover_Preview{active=true,running=true}
        for tick in 0..<64 {
            scene.mover_step(tables,&w.targets,placer,core.read(&w.remotes),
                             core.read(&w.poses),clock)
            test_world_settle(&w)
            mover_advance(&p,&m,origin,0 if tick==0 else clock.dt,clock.dt)
            pose,_:=core.get(&w.transforms,e)
            state,_:=core.get(&w.states,e)
            testing.expect_value(t,p.pose,pose)
            testing.expect_value(t,p.state,state)
            core.time_advance(&clock)
        }
    }
}

@(test)
signal_discovery_follows_receiver_requirements_and_plugin_emitters :: proc(t:^testing.T) {
    w:Mover_Edit_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    ref:=test_world_ref(&w)
    ref.info.names={
        {type=scene.Signal_Component,name="any",value=0},
        {type=scene.Signal_Component,name="custom_gate",value=2,requires=erender.Mesh_Renderer},
        {type=scene.Signal_Component,name="other",value=99,requires=erender.Point_Light},
    }
    e:=core.create(&w.entities)
    core.add(&w.meshes,e,{})
    test_world_settle(&w)
    r:=signal_receivers(ref,e)
    testing.expect(t,r.count==2 && r.compatible==1 && r.single==2 && r.labels[1]=="Custom gate")
    event,emits:=signal_event(ref,e)
    testing.expect(t,emits && event==.On_Entered)
    core.remove(&w.meshes,e)
    test_world_settle(&w)
    _,emits=signal_event(ref,e)
    testing.expect(t,!emits && signal_receivers(ref,e).count==1)
}

@(test)
output_target_history_keeps_unloaded_ids_and_resolves_new_handles :: proc(t:^testing.T) {
    w:Mover_Edit_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    ref:=test_world_ref(&w)
    lever,door:=core.create(&w.entities),core.create(&w.entities)
    core.add(&w.ids,lever,{1})
    core.add(&w.ids,door,{2})
    core.add(&w.bindings,lever,{})
    test_world_settle(&w)
    pending:=scene.Unresolved_Reference{lever,base.name_hash("Signals"),signal_target_offset(3),42}
    append(&w.unresolved.items,pending)
    f:Test_Session
    test_session_open(&f,ref)
    defer test_session_close(&f)
    signal_write(&f.s,ref,lever,3,{},true)
    history.edits_cancel(&f.edits,ref)
    testing.expect(t,len(w.unresolved.items)==1 && w.unresolved.items[0]==pending)
    for target in ([2]core.Entity{core.NONE,door}) {
        signal_write(&f.s,ref,lever,3,{target=target},true)
        history.edits_flush(&f.edits,ref,&f.selection)
        testing.expect(t,!signal_pending(ref,lever,3))
        testing.expect(t,history.undo(&f.edits,ref,&f.selection))
        testing.expect(t,len(w.unresolved.items)==1 && w.unresolved.items[0]==pending)
        testing.expect(t,history.redo(&f.edits,ref,&f.selection))
        testing.expect(t,!signal_pending(ref,lever,3))
        testing.expect(t,history.undo(&f.edits,ref,&f.selection))
    }
    core.destroy(&w.entities,door)
    test_world_settle(&w)
    history.edits_image_take(&f.edits,ref)
    testing.expect(t,history.redo(&f.edits,ref,&f.selection))
    testing.expect(t,len(w.unresolved.items)==1 && w.unresolved.items[0].target==2)
    replacement:=core.create(&w.entities)
    core.add(&w.ids,replacement,{2})
    test_world_settle(&w)
    scene.references_resolve(ref)
    history.edits_image_take(&f.edits,ref)
    testing.expect(t,history.undo(&f.edits,ref,&f.selection))
    testing.expect(t,len(w.unresolved.items)==1 && w.unresolved.items[0]==pending)
    testing.expect(t,history.redo(&f.edits,ref,&f.selection))
    bindings,_:=entity_get(ref,lever,scene.Signals)
    testing.expect(t,replacement!=door && bindings.outputs[3].target==replacement)
    // A later edit by another author requires the change-set undo path.
    f.edits.author=history.EDIT_AUTHOR_API
    signal_write(&f.s,ref,lever,7,{target=lever},true)
    history.edits_flush(&f.edits,ref,&f.selection)
    f.edits.author=history.EDIT_AUTHOR_USER
    testing.expect(t,history_undo(&f.s).done)
    testing.expect(t,len(w.unresolved.items)==1 && w.unresolved.items[0]==pending)
    testing.expect(t,history_redo(&f.s).done)
    bindings,_=entity_get(ref,lever,scene.Signals)
    testing.expect(t,bindings.outputs[3].target==replacement && bindings.outputs[7].target==lever)
}
