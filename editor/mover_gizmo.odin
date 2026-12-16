package editor

import "core:math/linalg"
import "core:mem"
import "mirai:core"
import erender "mirai:engine/render"
import "mirai:engine/scene"
import mm "mirai:std/math"
import "mirai:ui"

@(rodata) MOVER_LABELS := [scene.MOVER_POINTS+1]string{
    "Origin","Point 1","Point 2","Point 3","Point 4","Point 5","Point 6","Point 7","Point 8",
}

@(private)
mover_position_write :: proc(s:^Session,w:core.World_Ref,e:core.Entity,i:int,position:[3]f32) {
    if watching(s) || !finite3(position) {return}
    m,ok:=entity_get(w,e,scene.Mover)
    if !ok || i<0 || i>=min(int(m.point_count),len(m.points)) {return}
    _,info:=core.world_table(w,scene.Mover)
    offset:=int(offset_of(scene.Mover,points))+i*size_of(scene.Mover_Point)+
            int(offset_of(scene.Mover_Point,position))
    value:=position
    field_write(s,info,{e},offset,mem.ptr_to_bytes(&value))
}

@(private)
mover_waypoint :: proc(v:^Viewport,w:core.World_Ref) -> (offset:[3]f32,ok:bool) {
    a:=&v.mover
    if a.entity==core.NONE || a.world!=w.data || a.point<=0 || v.tool!=.Move {return}
    m,found:=entity_get(w,a.entity,scene.Mover)
    if !found || a.point>min(int(m.point_count),len(m.points)) {return}
    return m.points[a.point-1].position,true
}

// A new mover and a turn in place can have several stops at one position.
// Stack their markers but keep the gizmo on the actual point.
@(private)
mover_marker :: proc(v:^Viewport,pos:[3]f32,previous:[][2]f32) ->
    (at,anchor:[2]f32,visible:bool) {
    anchor,visible=viewport_screen(v,pos)
    at=anchor
    if !visible {return}
    for _ in 0..<len(previous) {
        overlap:=false
        for other in previous {
            if abs(at.x-other.x)<18 && abs(at.y-other.y)<18 {overlap=true;break}
        }
        if !overlap {break}
        at.y+=22
    }
    return
}

@(private)
mover_pick :: proc(s:^Session,w:core.World_Ref) -> (selected_marker:bool) {
    v:=s.viewport
    a:=&v.mover
    if a.entity==core.NONE || a.world!=w.data || selection_section_locked(s,w) {return}
    m,ok:=entity_get(w,a.entity,scene.Mover)
    if !ok {return}
    parent:=entity_parent_world(w,a.entity)
    origin:=entity_local(w,a.entity).position
    markers:[scene.MOVER_POINTS+1][2]f32
    for i in 0..=min(int(m.point_count),len(m.points)) {
        p:=origin
        if i>0 {p+=m.points[i-1].position}
        at,anchor,front:=mover_marker(v,mm.transform_point(parent,p),markers[:i])
        markers[i]=at
        if front && linalg.distance(at,v.pointer)<=GIZMO_GRAB {
            a.point=i
            if i!=0 {gizmo_mode(s,.Move)}
            return at!=anchor
        }
    }
    return
}

@(private)
mover_segment :: proc(ctx:^ui.Context,v:^Viewport,from,to:[3]f32,color:ui.Color,bounce,wrap:bool) {
    a,front:=viewport_screen(v,from)
    b,visible:=viewport_screen(v,to)
    if !front || !visible {return}
    d:=b-a
    if wrap {
        for i in 0..<12 {ui.draw_line(ctx,a+d*(f32(i)/12),a+d*((f32(i)+0.5)/12),1,color)}
    } else {ui.draw_line(ctx,a,b,2,color)}
    if linalg.length(d)<30 {return}
    dir:=linalg.normalize(d)
    side:=[2]f32{-dir.y,dir.x}*4
    tip:=a+d*0.6
    ui.draw_triangle(ctx,tip,tip-dir*8+side,tip-dir*8-side,color)
    if bounce {
        tip=a+d*0.4
        ui.draw_triangle(ctx,tip,tip+dir*8+side,tip+dir*8-side,color)
    }
}

@(private)
mover_path_draw :: proc(s:^Session,w:core.World_Ref) {
    v,ctx:=s.viewport,s.gui.ctx
    a:=&v.mover
    if a.entity==core.NONE || a.world!=w.data {return}
    m,ok:=entity_get(w,a.entity,scene.Mover)
    if !ok || m.point_count==0 || m.point_count>len(m.points) {return}
    parent:=entity_parent_world(w,a.entity)
    origin:=entity_local(w,a.entity)
    start:=mm.transform_point(parent,origin.position)
    last:=start
    color:=ui.tone(ctx,"accent")
    markers:[scene.MOVER_POINTS+1][2]f32
    for i in 0..=int(m.point_count) {
        pos:=start
        if i>0 {
            pos=mm.transform_point(parent,origin.position+m.points[i-1].position)
            if !finite3(pos) {return}
            mover_segment(ctx,v,last,pos,color,m.bounce,false)
            // Equal time samples show the easing along a straight segment.
            if !m.step && m.ease<=max(mm.Ease) {
                for j in 1..<8 {
                    t:=mm.ease_apply_det(m.ease,f32(j)/8)
                    at,front:=viewport_screen(v,last+(pos-last)*t)
                    if front {ui.draw_circle(ctx,at,2,color)}
                }
            }
            last=pos
        }
        at,anchor,front:=mover_marker(v,pos,markers[:i])
        markers[i]=at
        if !front {continue}
        if at!=anchor {ui.draw_line(ctx,anchor,at,1,color)}
        ui.draw_circle(ctx,at,6,color)
        ui.draw_circle(ctx,at,4,ui.tone(ctx,"text" if i==a.point else "panel"))
        ui.draw_text(ctx,MOVER_LABELS[i],at.x+8,at.y+6,ui.metric(ctx,"font_small"),
                     ui.tone(ctx,"text"))
    }
    if m.loop && !m.bounce {mover_segment(ctx,v,last,start,ui.tone(ctx,"text_muted"),false,true)}
    end,valid:=scene.mover_sample(&m,core.from_math(origin),f64(m.point_count))
    if !valid {return}
    pose:=mm.transform_compose(parent,core.to_math(end))
    extents:=[3]f32{0.5,0.5,0.5}
    meshes:=core.world_table_of(w,erender.Mesh_Renderer)
    generated:=core.world_table_of(w,erender.Generated_Mesh)
    shift:mm.Vec3
    if mesh,found:=erender.mesh_of(meshes,generated,a.entity,include_inactive=true,
                                  origin=&shift);found {
        pose=erender.mesh_transform(pose,shift)
        if low,high,known:=mesh_bounds(s.app.assets,mesh);known {
            pose.position=mm.transform_point(pose,(low+high)*0.5)
            extents=(high-low)*0.5
        }
    }
    stroke_box(ctx,v,pose,extents,ui.color_alpha(color,150))
    if a.preview.active {
        if local,shown:=mover_shown(a,w,&m);shown {
            current:=mm.transform_compose(parent,local)
            stroke_box(ctx,v,current,{0.15,0.15,0.15},ui.tone(ctx,"text"))
        }
    }
}
