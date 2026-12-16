package editor

import "core:math"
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
    elapsed,progress:f64,
}

@(private)
mover_advance :: proc(p:^Mover_Preview,m:^scene.Mover,dt:f32) {
    if !p.running {return}
    span:=f64(m.duration)*f64(m.point_count)
    if !(span>0 && span<=max(f64)) {p^={};return}
    p.elapsed+=f64(dt)
    at:=max(p.elapsed-f64(m.start_delay),0)
    back:=span+f64(m.bounce_delay)
    end:=back+span if m.bounce else span
    if m.loop {
        cycle:=end+f64(m.loop_delay)
        if cycle>0 {at=math.mod(at,cycle)}
    } else if at>=end {
        p^={}
        return
    }
    if m.bounce && at>back {at=end-at}
    p.progress=clamp(at/span,0,1)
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
    mover_advance(&a.preview,&m,dt)
}

@(private)
mover_shown :: proc(a:^Mover_Editor,w:core.World_Ref,m:^scene.Mover) -> (mm.Transform,bool) {
    local:=entity_local(w,a.entity)
    if !a.preview.active {return local,true}
    t,ok:=scene.mover_sample(m,core.from_math(local),a.preview.progress*f64(m.point_count))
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
