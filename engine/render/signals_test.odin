package render

import "core:testing"
import "mirai:core"
import scene "mirai:engine/scene"

@(private)
Switch_Host :: struct {problems:core.By_World(core.Problems)}

@(private)
@(test_world,shared="Switch_Host",
  steps="scene.signals_dispatch render_signals render_signal_replicas")
Switch_World :: struct {
    using world:Test_World,
    switches:core.Table(Signal_Switches),
    points:core.Table(Point_Light),
    spots:core.Table(Spot_Light),
    rects:core.Table(Rect_Light),
    meshes:core.Table(Mesh_Renderer),
    parents:core.Table(core.Parent),
    events:scene.Signal_Events,
    bindings:core.Table(scene.Signals),
    requests:scene.Signal_Requests,
    uses:scene.Interaction_Events,
    remotes:core.Table(core.Remote),
    seen:Signal_Replicas,
    id:core.World_Id,
    frame:core.Frame_Time,
    time:core.Time,
}

@(test)
fixed_signals_switch_immediately_and_remote_switches_apply_to_late_rows :: proc(t:^testing.T) {
    w:Switch_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    shared:Switch_Host
    w.frame.phase=.Fixed
    tick:=test_world_info(&w).loops[.Game][.Fixed]
    lamp:=core.create(&w.entities)
    remote:=core.create(&w.entities)
    core.add(&w.points,lamp,POINT_LIGHT_DEFAULT)
    core.add(&w.remotes,remote,core.Remote{})
    point,mesh:=int(SIGNAL_POINT_LIGHT),int(SIGNAL_MESH_RENDERER)
    core.add(&w.switches,remote,Signal_Switches{known={point,mesh},initial={point,mesh}})
    test_world_settle(&w)
    scene.signal(&w.requests,lamp,.Toggle)
    tick(&w,&shared,nil,nil)
    testing.expect(t,!core.has(&w.points,lamp))
    core.add(&w.meshes,remote,MESH_RENDERER_DEFAULT)
    core.add(&w.points,remote,POINT_LIGHT_DEFAULT)
    test_world_settle(&w)
    tick(&w,&shared,nil,nil)
    testing.expect(t,!core.has(&w.points,remote) && !core.has(&w.meshes,remote))
    core.edit(&w.switches,remote).enabled={point,mesh}
    test_world_settle(&w)
    tick(&w,&shared,nil,nil)
    testing.expect(t,core.has(&w.points,remote) && core.has(&w.meshes,remote))
    testing.expect(t,!core.has(&w.points,lamp))
}

@(test)
signals_switch_only_the_target_and_reset_to_the_initial_component_states :: proc(t:^testing.T) {
    w:Switch_World
    if !test_world_init(t,&w) {return}
    defer test_world_destroy(&w)
    lamp:=core.create(&w.entities)
    child:=core.create(&w.entities)
    core.add(&w.parents,child,core.Parent{entity=lamp})
    core.add(&w.points,lamp,POINT_LIGHT_DEFAULT)
    core.add(&w.spots,lamp,SPOT_LIGHT_DEFAULT)
    core.add(&w.rects,lamp,RECT_LIGHT_DEFAULT)
    core.add(&w.meshes,lamp,MESH_RENDERER_DEFAULT)
    core.add(&w.points,child,POINT_LIGHT_DEFAULT)
    test_world_settle(&w)
    core.disable(&w.spots,lamp)
    test_world_settle(&w)
    send :: proc(w:^Switch_World,e:core.Entity,action:scene.Signal_Action,
                 component:=scene.SIGNAL_ANY) {
        core.push(&w.events.queue,scene.Signal{target=e,action=action,component=component})
    }
    run :: proc(w:^Switch_World) {
        render_signals(core.ref(&w.events),&w.switches,&w.points,&w.spots,&w.rects,&w.meshes,nil)
        clear(&w.events.items)
        test_world_settle(w)
    }
    send(&w,lamp,.Toggle)
    send(&w,lamp,.Toggle,SIGNAL_RECT_LIGHT)
    run(&w)
    testing.expect(t,!core.has(&w.points,lamp) && core.has(&w.spots,lamp) && core.has(&w.rects,lamp))
    testing.expect(t,core.has(&w.meshes,lamp) && core.has(&w.points,child))
    send(&w,lamp,.Deactivate,SIGNAL_MESH_RENDERER)
    run(&w)
    testing.expect(t,!core.has(&w.meshes,lamp) && core.has(&w.points,child))
    send(&w,lamp,.Reset)
    send(&w,lamp,.Reset,SIGNAL_MESH_RENDERER)
    run(&w)
    testing.expect(t,core.has(&w.points,lamp) && !core.has(&w.spots,lamp) && core.has(&w.rects,lamp))
    testing.expect(t,core.has(&w.meshes,lamp))
}
