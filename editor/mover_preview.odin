package editor

import "mirai:core"
import "mirai:editor/history"
import erender "mirai:engine/render"
import "mirai:engine/scene"
import mm "mirai:std/math"

Mover_Editor :: struct {
    world:rawptr,
    entity:core.Entity,
    point:int, // zero selects the entity gizmo
    absolute:bool,
    pinned:bool,
    origin:mm.Transform,
    preview:Mover_Preview,
    placed,replaced:bool,
    prior:erender.Draw_Transform,
}

Mover_Preview :: struct {
    active,running:bool,
    remainder,progress:f64,
    clock:core.Time,
    state:scene.Mover_State,
    pose:core.Transform,
    path:scene.Mover,
}

@(private)
mover_advance :: proc(p:^Mover_Preview,m:^scene.Mover,origin:core.Transform,dt,tick_dt:f32) {
    if !p.running {return}
    if !(tick_dt>0 && tick_dt<=max(f32)) || !(dt>=0 && dt<=max(f32)) {p^={};return}
    p.remainder+=f64(dt)
    ticks:=u64(p.remainder/f64(tick_dt)+1e-6)
    p.remainder-=f64(ticks)*f64(tick_dt)
    if p.clock.dt!=tick_dt || p.path!=m^ || p.state.origin!=origin {
        p.clock={dt=tick_dt,playing=true}
        p.state={origin=origin}
        p.path=m^
        first:=scene.mover_tick(m,&p.state,p.clock,true,true)
        if !first.ok {p^={};return}
        p.pose=first.pose
        if p.progress>0 {
            // Resume a scrub on the outward trip, at the nearest simulation tick.
            travel:=u64(p.progress*f64(m.point_count)*f64(first.span)+0.5)
            seek:=u64(p.state.delay)+travel
            if seek>0 {
                p.clock.tick=seek-1
                ticks+=1
            } else {p.progress=0}
        }
    }
    for _ in 0..<ticks {
        core.time_advance(&p.clock)
        tick:=scene.mover_tick(m,&p.state,p.clock,false,true)
        if !tick.ok {p^={};return}
        p.pose=tick.pose
        p.progress=f64(tick.at)/f64(tick.span*u64(m.point_count))
        if p.state.status==.Completed {
            p.running=false
            if tick.at==0 {p^={}}
            return
        }
    }
}

@(private)
mover_update :: proc(s:^Session,w:core.World_Ref,dt:f32) {
    a:=&s.viewport.mover
    if s.mode!=.Edit || len(s.selection.entities)!=1 || scene_covered(s) || s.edits.preview {
        a^={}
        return
    }
    e:=history.selection_active(s.selection)
    m,ok:=entity_get(w,e,scene.Mover)
    if !ok {a^={};return}
    if a.world!=w.data || a.entity!=e {a^={entity=e,world=w.data}}
    if a.point>min(int(m.point_count),len(m.points)) {a.point=0}
    if a.preview.running {
        limit:=f32(s.app.max_ticks)*s.app.tick_dt
        mover_advance(&a.preview,&m,core.from_math(entity_local(w,e)),min(dt,limit),s.app.tick_dt)
    }
}

@(private)
mover_shown :: proc(a:^Mover_Editor,w:core.World_Ref,m:^scene.Mover) -> (mm.Transform,bool) {
    local:=entity_local(w,a.entity)
    if !a.preview.active {return local,true}
    p:=&a.preview
    if p.clock.dt>0 && p.path==m^ && p.state.origin==core.from_math(local) {
        return core.to_math(p.pose),true
    }
    t,ok:=scene.mover_sample(m,core.from_math(local),p.progress*f64(m.point_count))
    return core.to_math(t),ok
}

// Scope the pose to render extraction. The document, saves, undo and Play always
// see the authored local, including when the user switches tabs while scrubbing.
@(step="render",before="render_sync")
mover_preview_place :: proc(v:^Viewport,world:core.World_Ref,draws:^erender.Draw_Transforms) {
    a:=&v.mover
    if !a.preview.active || a.world!=world.data {return}
    m,found:=entity_get(world,a.entity,scene.Mover)
    if !found {a.preview={};return}
    pose,ok:=mover_shown(a,world,&m)
    if !ok {a.preview={};return}
    previous:=core.entity_map_get(&draws.roots,a.entity)
    a.replaced=previous!=nil
    if previous!=nil {a.prior=previous^}
    _,a.placed=core.entity_map_put(&draws.roots,a.entity,{transform=pose,local=true})
    if !a.placed {a.preview={}}
}

@(step="render",after="render_sync")
mover_preview_restore :: proc(v:^Viewport,draws:^erender.Draw_Transforms) {
    a:=&v.mover
    if !a.placed {return}
    if a.replaced {
        core.entity_map_get(&draws.roots,a.entity)^=a.prior
    } else {core.entity_map_remove(&draws.roots,a.entity)}
    a.placed=false
}
