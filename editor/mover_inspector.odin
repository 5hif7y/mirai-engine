package editor

import "core:math"
import "core:math/linalg"
import "core:mem"
import "mirai:core"
import "mirai:editor/kit"
import "mirai:engine/scene"
import mm "mirai:std/math"
import "mirai:std/serial"
import "mirai:ui"

@(private)
mover_point_add :: proc(m:^scene.Mover) -> bool {
    i:=int(m.point_count)
    if i>=len(m.points) {return false}
    p:=scene.Mover_Point{rotation_axis={0,1,0}}
    if i>0 {p.position,p.scale=m.points[i-1].position,m.points[i-1].scale}
    p.position.x+=1
    m.points[i]=p
    m.point_count+=1
    return true
}

@(private)
mover_point_remove :: proc(m:^scene.Mover,i:int) -> bool {
    n:=int(m.point_count)
    if n<=1 || n>len(m.points) || i<0 || i>=n {return false}
    for j in i..<n-1 {m.points[j]=m.points[j+1]}
    m.points[n-1]={}
    m.point_count-=1
    return true
}

@(private)
mover_point_capture :: proc(m:^scene.Mover,i:int,origin,pose:mm.Transform) -> bool {
    if i<0 || i>=int(m.point_count) || i>=len(m.points) {return false}
    previous,valid:=scene.mover_sample(m,core.from_math(origin),f64(i))
    if !valid {return false}
    for v in origin.scale {if abs(v)<1e-8 {return false}}
    delta:=conj(previous.rotation)*pose.rotation
    if delta.w<0 {delta= -delta}
    axis:=[3]f32{delta.x,delta.y,delta.z}
    point:=scene.Mover_Point{position=pose.position-origin.position,scale=pose.scale/origin.scale}
    if !finite3(point.position) || !finite3(point.scale) {return false}
    if linalg.length(axis)>1e-6 {
        point.rotation_axis=linalg.normalize(axis)
        point.rotation_angle_deg=2*math.atan2(linalg.length(axis),delta.w)*mm.DEG_PER_RAD
    }
    m.points[i]=point
    return true
}

@(private)
mover_capture :: proc(c:^Inspect,a:^Mover_Editor,m:scene.Mover,point:int) {
    m:=m
    s:=c.s
    if watching(s) {return}
    current,ok:=mover_shown(a,c.w,&m)
    if !ok {return}
    if point==0 {
        if a.preview.active && !transform_set(s,a.entity,current) {return}
        a.origin,a.pinned,a.preview,a.point=current,true,{},0
        return
    }
    origin:=entity_local(c.w,a.entity)
    if a.pinned {origin=a.origin}
    if !mover_point_capture(&m,point-1,origin,current) {
        notify(s,"Check the origin scale and preceding turns")
        return
    }
    opened,ready:=edit_open(s,"Capture mover point")
    if !ready {return}
    defer edit_close(s,opened)
    if a.pinned && !transform_set(s,a.entity,origin) {return}
    inspect_write(c,0,mem.ptr_to_bytes(&m))
    a.preview={}
}

@(private)
mover_position :: proc(c:^Inspect,i:int,position:[3]f32) {
    position:=position
    ctx:=c.s.gui.ctx
    a:=&c.s.viewport.mover
    origin:=entity_local(c.w,a.entity).position
    parent:=entity_parent_world(c.w,a.entity)
    if a.absolute {position=mm.transform_point(parent,origin+position)}
    if kit.property(ctx,"Position (m)") {
        id:=ui.id(ctx,"point_position",i+1)
        v:=[3]f64{f64(position.x),f64(position.y),f64(position.z)}
        edits:=kit.vector_field(ctx,id,v[:],{number={decimals=3,speed=0.02}})
        for r,axis in edits.axes {
            if r=={} {continue}
            key:=u64(id)<<8|u64(axis)
            gesture_follow(c.s,key,r,"Move waypoint")
            if r.changed {
                position[axis]=f32(v[axis])
                offset:=position
                if a.absolute {offset=mm.transform_inverse_point(parent,position)-origin}
                if finite3(offset) {mover_position_write(c.s,c.w,a.entity,i,offset)}
            }
            if r.ended {gesture_end(c.s,key)}
        }
    }
}

@(private)
mover_rows :: proc(c:^Inspect) {
    ctx:=c.s.gui.ctx
    a:=&c.s.viewport.mover
    m:=(cast(^scene.Mover)c.value)^
    row,small:=ui.metric(ctx,"row"),ui.metric(ctx,"font_small")
    if a.entity!=c.entities[0] || a.world!=c.w.data {return}
    n:=min(int(m.point_count),len(m.points))
    p:=&a.preview
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(row),gap=4}) {
        icon:=ui.icon_user(u8(User_Icon.Pause)) if p.running else ui.Icon.Play
        label:="Pause" if p.running else "Preview"
        if ui.button(ctx,ui.id(ctx,"preview"),{label=label,icon=icon,variant="field",
            width=-1,height=row,size=small,center=true,active=p.running}).clicked {
            if p.running {p.running=false} else {
                if p.progress>=1 {p^={}}
                if !p.active {p.elapsed=0}
                p.active,p.running=true,true
            }
        }
        if ui.button(ctx,ui.id(ctx,"reset"),{label="Reset",icon=.Revert,variant="field",
            width=-1,height=row,size=small,center=true,disabled=!p.active}).clicked {p^={}}
    }
    progress:=100*p.progress
    if kit.slider_field(ctx,ui.id(ctx,"progress"),&progress,
        {min=0,max=100,has_min=true,has_max=true,unit="%",decimals=1}).changed {
        p^={active=true,progress=progress/100}
        p.elapsed=f64(m.start_delay)+p.progress*f64(n)*f64(m.duration)
    }
    if kit.property(ctx,"Coordinates") {
        mode:=int(a.absolute)
        if ui.dropdown(ctx,ui.id(ctx,"mode"),{list={"Relative","Absolute"}},&mode,
            {width=-1,height=row}) {a.absolute=mode==1}
    }
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(row),gap=4}) {
        if ui.button(ctx,ui.id(ctx,"capture_origin"),{label="Capture Origin",variant="field",
            size=small,width=-1,height=row,center=true,active=a.pinned,
            tip="Remember this pose as the origin before moving the entity to a point"}).clicked {
            mover_capture(c,a,m,0)
        }
        if ui.button(ctx,ui.id(ctx,"add_point"),{label="Add Point",icon=.Plus,variant="field",
            size=small,width=-1,height=row,center=true,disabled=n>=len(m.points)}).clicked &&
            mover_point_add(&m) {
            inspect_write(c,0,mem.ptr_to_bytes(&m))
            a.point=int(m.point_count)
            gizmo_mode(c.s,.Move)
            return
        }
    }
    fields:=serial.schema_fields(c.schema,c.of)
    for field in fields {
        if field.name!="points" {continue}
        point_type:=c.schema.types[field.type].elem
        for i in 0..<n {
            selected:=a.point==i+1
            ui.id_push(ctx,ui.id(ctx,"waypoint",i+1))
            defer ui.id_pop(ctx)
            if ui.box(ctx,{width=ui.GROW,height=ui.fixed(row),gap=4}) {
                if ui.button(ctx,ui.id(ctx,"select"),{label=MOVER_LABELS[i+1],variant="tab",
                    size=small,width=-1,height=row,active=selected}).clicked {
                    a.point=0 if selected else i+1
                    gizmo_mode(c.s,.Move)
                }
                if ui.button(ctx,ui.id(ctx,"capture"),{label="Capture",variant="field",
                    size=small,height=row,tip="Use the current pose for this point"}).clicked {
                    mover_capture(c,a,m,i+1)
                }
                if ui.button(ctx,ui.id(ctx,"remove"),{icon=.Cross,variant="ghost",width=row,
                    height=row,disabled=n<=1,tip="Remove point"}).clicked &&
                    mover_point_remove(&m,i) {
                    inspect_write(c,0,mem.ptr_to_bytes(&m))
                    a.point=0
                    return
                }
            }
            mover_position(c,i,m.points[i].position)
            if !selected && n>1 {continue}
            for member in serial.schema_fields(c.schema,point_type) {
                if member.name=="position" {continue}
                label:="Scale"
                if member.name=="rotation_axis" {label="Axis"}
                if member.name=="rotation_angle_deg" {label="Angle"}
                offset:=uintptr(field.offset)+uintptr(i*size_of(scene.Mover_Point))+
                        uintptr(member.offset)
                field_row(c,member,label,offset,1)
            }
        }
    }
    for field in fields {
        if field.name=="points" || field.name=="point_count" {continue}
        if field.name=="loop_delay" && !m.loop || field.name=="bounce_delay" && !m.bounce {continue}
        description:=core.field_description(c.t,field.name)
        field_row(c,field,field_label(field),uintptr(field.offset),0,description)
    }
}
