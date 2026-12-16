package render

import "mirai:core"
import scene "mirai:engine/scene"

@(name_requires="Point_Light") SIGNAL_POINT_LIGHT :: scene.Signal_Component(2)
@(name_requires="Spot_Light") SIGNAL_SPOT_LIGHT :: scene.Signal_Component(3)
@(name_requires="Rect_Light") SIGNAL_RECT_LIGHT :: scene.Signal_Component(4)
@(name_requires="Mesh_Renderer") SIGNAL_MESH_RENDERER :: scene.Signal_Component(5)

// Initial component switches on the first signal, so Reset restores lights authored off too.
@(component,life="save")
Signal_Switches :: struct {
    known,enabled:bit_set[2..=5;u8],
}

@(private)
signal_switch :: proc(table:^core.Table($T),component:scene.Signal_Component,
    item:scene.Signal,initial:^Signal_Switches,
) {
    if item.component!=scene.SIGNAL_ANY && item.component!=component {return}
    e:=item.target
    _,off,found:=core.raw_state(core.raw(table),e)
    if !found {return}
    id:=int(component)
    if id not_in initial.known {
        initial.known+={id}
        if !off {initial.enabled+={id}}
    }
    on:=core.staged_has(table,e)
    next:=on
    switch item.action {
    case .Activate:   next=true
    case .Deactivate: next=false
    case .Toggle:     next=!on
    case .Reset:      next=id in initial.enabled
    }
    if next!=on {core.set_on(table,e,next)}
}

@(step="fixed",stage="apply")
render_signals :: proc(events:core.Ref(scene.Signal_Events),switches:^core.Table(Signal_Switches),
    points:^core.Table(Point_Light),spots:^core.Table(Spot_Light),rects:^core.Table(Rect_Light),
    meshes:^core.Table(Mesh_Renderer),problems:^core.Problems,
) {
    for item in events.items {
        e:=item.target
        was,exists:=core.peek(switches,e)
        initial:=was
        signal_switch(points,SIGNAL_POINT_LIGHT,item,&initial)
        signal_switch(spots,SIGNAL_SPOT_LIGHT,item,&initial)
        signal_switch(rects,SIGNAL_RECT_LIGHT,item,&initial)
        // A door closing should not disappear. Visibility is an explicit mesh request.
        if item.component==SIGNAL_MESH_RENDERER {
            signal_switch(meshes,SIGNAL_MESH_RENDERER,item,&initial)
        }
        if was==initial {continue}
        if exists {
            core.staged(switches,e)^=initial
        } else if !core.add(switches,e,initial) {
            core.report(problems,e,"render.signal","out of memory for initial light and mesh switches")
        }
    }
}
