package render

import "mirai:core"
import scene "mirai:engine/scene"

@(name_requires="Point_Light") SIGNAL_POINT_LIGHT :: scene.Signal_Component(2)
@(name_requires="Spot_Light") SIGNAL_SPOT_LIGHT :: scene.Signal_Component(3)
@(name_requires="Rect_Light") SIGNAL_RECT_LIGHT :: scene.Signal_Component(4)
@(name_requires="Mesh_Renderer") SIGNAL_MESH_RENDERER :: scene.Signal_Component(5)

// Initial component switches on the first signal, so Reset restores lights authored off too.
@(component,life="save",replicated)
Signal_Switches :: struct {
    known,initial,enabled:bit_set[2..=5;u8],
}

@(private)
signal_switch :: proc(table:^core.Table($T),component:scene.Signal_Component,
    item:scene.Signal,state:^Signal_Switches,
) {
    if item.component!=scene.SIGNAL_ANY && item.component!=component {return}
    e:=item.target
    _,off,found:=core.raw_state(core.raw(table),e)
    if !found {return}
    id:=int(component)
    if id not_in state.known {
        state.known+={id}
        if !off {state.initial+={id}}
    }
    on:=core.staged_has(table,e)
    next:=on
    switch item.action {
    case .Activate:   next=true
    case .Deactivate: next=false
    case .Toggle:     next=!on
    case .Reset:      next=id in state.initial
    }
    if next {state.enabled+={id}} else {state.enabled-={id}}
    if next!=on {core.set_on(table,e,next)}
}

@(step="fixed",stage="apply",after="signals_dispatch")
render_signals :: proc(events:core.Ref(scene.Signal_Events),switches:^core.Table(Signal_Switches),
    points:^core.Table(Point_Light),spots:^core.Table(Spot_Light),rects:^core.Table(Rect_Light),
    meshes:^core.Table(Mesh_Renderer),problems:^core.Problems,
) {
    for item in events.items {
        e:=item.target
        was,exists:=core.peek(switches,e)
        state:=was
        signal_switch(points,SIGNAL_POINT_LIGHT,item,&state)
        signal_switch(spots,SIGNAL_SPOT_LIGHT,item,&state)
        signal_switch(rects,SIGNAL_RECT_LIGHT,item,&state)
        // A door closing should not disappear. Visibility is an explicit mesh request.
        if item.component==SIGNAL_MESH_RENDERER {
            signal_switch(meshes,SIGNAL_MESH_RENDERER,item,&state)
        }
        if was==state {continue}
        if exists {
            core.staged(switches,e)^=state
        } else if !core.add(switches,e,state) {
            core.report(problems,e,"render.signal","out of memory for initial light and mesh switches")
        }
    }
}

@(storage)
Signal_Replicas :: struct {
    switches:core.Seen,
    remotes,points,spots,rects,meshes:core.Shape,
}

// The switch can arrive before the prefab supplies its lights and mesh.
@(step="fixed",stage="apply",after="render_signals")
render_signal_replicas :: proc(seen:^Signal_Replicas,switches:^core.Table(Signal_Switches,.Read),
    remotes:^core.Table(core.Remote,.Read),points:^core.Table(Point_Light),
    spots:^core.Table(Spot_Light),rects:^core.Table(Rect_Light),meshes:^core.Table(Mesh_Renderer),
) {
    if core.count(remotes)==0 || core.count(switches)==0 {return}
    changed:=core.touched(switches,&seen.switches)
    changed|=core.reshaped(remotes,&seen.remotes)
    changed|=core.reshaped(points,&seen.points)
    changed|=core.reshaped(spots,&seen.spots)
    changed|=core.reshaped(rects,&seen.rects)
    changed|=core.reshaped(meshes,&seen.meshes)
    if !changed {return}
    apply :: proc(table:^core.Table($T),e:core.Entity,state:Signal_Switches,
                  id:scene.Signal_Component) {
        if int(id) not_in state.known {return}
        on,_,found:=core.raw_state(core.raw(table),e)
        if found && on!=(int(id) in state.enabled) {core.set_on(table,e,!on)}
    }
    for e,row in switches.entities[:core.count(switches)] {
        if core.owned(remotes,e) {continue}
        state:=switches.values[row]
        apply(points,e,state,SIGNAL_POINT_LIGHT)
        apply(spots,e,state,SIGNAL_SPOT_LIGHT)
        apply(rects,e,state,SIGNAL_RECT_LIGHT)
        apply(meshes,e,state,SIGNAL_MESH_RENDERER)
    }
}
