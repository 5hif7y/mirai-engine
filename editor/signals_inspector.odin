package editor

import "core:mem"
import "mirai:core"
import "mirai:editor/kit"
import erender "mirai:engine/render"
import "mirai:engine/scene"
import "mirai:engine/volume"
import "mirai:std/base"
import "mirai:ui"

@(private)
Signal_Receivers :: struct {
    labels:[256]string,
    ids:[256]scene.Signal_Component,
    count:int,
    compatible:int,
    single:scene.Signal_Component,
}

@(private)
signal_receivers :: proc(w:core.World_Ref,e:core.Entity) -> (r:Signal_Receivers) {
    r.labels[0],r.count="Any",1
    add :: proc(r:^Signal_Receivers,id:scene.Signal_Component,label:string) {
        r.ids[r.count],r.labels[r.count]=id,label
        r.count+=1
    }
    if entity_has(w,e,scene.Mover) {add(&r,scene.SIGNAL_MOVER,"Mover")}
    if entity_has(w,e,erender.Point_Light) {add(&r,erender.SIGNAL_POINT_LIGHT,"Point light")}
    if entity_has(w,e,erender.Spot_Light) {add(&r,erender.SIGNAL_SPOT_LIGHT,"Spot light")}
    if entity_has(w,e,erender.Rect_Light) {add(&r,erender.SIGNAL_RECT_LIGHT,"Rect light")}
    if entity_has(w,e,erender.Mesh_Renderer) {add(&r,erender.SIGNAL_MESH_RENDERER,"Mesh renderer")}
    r.compatible=r.count-1
    r.single=r.ids[1]
    for entry in core.names_of(w.info,scene.Signal_Component) {
        if entry.value<=i64(erender.SIGNAL_MESH_RENDERER) || entry.value>255 {continue}
        if entry.requires!=nil {
            table,_:=core.world_table(w,entry.requires)
            if table==nil || core.raw_row(table,e)<0 {continue}
            r.compatible+=1
            r.single=scene.Signal_Component(entry.value)
        }
        if r.count<len(r.ids) {add(&r,scene.Signal_Component(entry.value),entry.name)}
    }
    return
}

@(private)
signal_event :: proc(w:core.World_Ref,e:core.Entity) -> (scene.Signal_Event,bool) {
    if entity_has(w,e,scene.Interactable) {return .On_Interacted,true}
    if entity_has(w,e,scene.Mover) {return .On_Completed,true}
    if entity_has(w,e,volume.Volume) {return .On_Entered,true}
    if table,_:=core.world_table_named(w,"Collider");table!=nil && core.raw_row(table,e)>=0 {
        return .On_Entered,true
    }
    return .On_Interacted,false
}

@(private)
signal_target_offset :: proc(i:int) -> u32 {
    return u32(offset_of(scene.Signals,outputs)+uintptr(i*size_of(scene.Signal_Output))+
               offset_of(scene.Signal_Output,target))
}

@(private)
signal_pending :: proc(w:core.World_Ref,e:core.Entity,i:int) -> bool {
    refs:=core.world_storage_of(w,scene.Unresolved_References)
    return scene.unresolved_target(refs,e,base.name_hash("Signals"),signal_target_offset(i))!=0
}

@(private)
signal_write :: proc(s:^Session,w:core.World_Ref,source:core.Entity,i:int,out:scene.Signal_Output,
                     replace_target:=false) {
    if watching(s) || w.data!=editing_world(s).data || !entity_alive(w,source) {return}
    _,info:=core.world_table(w,scene.Signals)
    bindings,exists:=entity_get(w,source,scene.Signals)
    if info==nil || i<0 || i>=len(bindings.outputs) {return}
    bindings.outputs[i]=out
    if !exists {
        component_add(s,source,info,&bindings)
        return
    }
    offset:=int(offset_of(scene.Signals,outputs))+i*size_of(scene.Signal_Output)
    written:=field_write(s,info,{source},offset,mem.ptr_to_bytes(&bindings.outputs[i]))
    if written && replace_target {
        refs:=core.world_storage_of(w,scene.Unresolved_References)
        scene.unresolved_forget(refs,source,base.name_hash(info.name),signal_target_offset(i))
    }
}

@(private)
signal_picked :: proc(s:^Session,w:core.World_Ref,source:core.Entity,i:int,target:core.Entity) {
    if watching(s) || !entity_alive(w,target) || !entity_alive(w,source) {return}
    bindings,_:=entity_get(w,source,scene.Signals)
    if i<0 || i>=len(bindings.outputs) {return}
    out:=bindings.outputs[i]
    fresh:=out.target==core.NONE && !signal_pending(w,source,i)
    if fresh {out.event,_=signal_event(w,source)}
    out.target,out.component=target,scene.SIGNAL_ANY
    r:=signal_receivers(w,target)
    if r.compatible==1 {
        out.component=r.single
        if fresh {out.action=.Toggle}
    }
    if out.action!=.Activate {out.indexed,out.index=false,0}
    signal_write(s,w,source,i,out,true)
}

@(private)
signal_picker :: proc(s:^Session,w:core.World_Ref,e:core.Entity,i:int,label:string,add:bool) {
    ctx:=s.gui.ctx
    pick:=&s.viewport.pick
    waiting:=pick.active && pick.kind==.Output && pick.owner==e && pick.offset==i
    id:=ui.id(ctx,"output_pick",i+1)
    if ui.button(ctx,id,{label=label,icon=add?.Plus:.Link,variant="field",width=-1,
        height=ui.metric(ctx,"row"),size=ui.metric(ctx,"font_small"),center=add,
        active=waiting,tip="Pick a target in the viewport or Outliner"}).clicked {
        s.gui.placement={}
        pick^={} if waiting else {active=true,kind=.Output,owner=e,offset=i}
    }
    if rect,found:=ui.widget_rect(ctx,id);found && s.gui.drag.kind==.Entity &&
       drag_dropped(s.gui,rect) {
        signal_picked(s,w,e,i,s.gui.drag.entity)
        pick^={}
    }
}

// The narrow Details dock wraps the four columns into two pairs.
@(private)
signal_headings :: proc(ctx:^ui.Context,left,right:string) {
    if ui.box(ctx,{width=ui.GROW,height=ui.FIT,gap=4}) {
        for label in ([2]string{left,right}) {
            if ui.box(ctx,{width=ui.GROW,height=ui.FIT}) {
                ui.label(ctx,label,ui.metric(ctx,"font_small"),ui.tone(ctx,"text_muted"),0)
            }
        }
        ui.spacer(ctx,ui.metric(ctx,"row"),1)
    }
}

@(private)
signal_row :: proc(s:^Session,w:core.World_Ref,e:core.Entity,i:int,value:scene.Signal_Output) {
    ctx:=s.gui.ctx
    row:=ui.metric(ctx,"row")
    ui.id_push(ctx,ui.id(ctx,"output",i+1))
    defer ui.id_pop(ctx)
    out:=value
    events:=[]string{"Interacted","Entered","Exited","Started","Point reached","Completed","Reset"}
    actions:=[]string{"Activate","Deactivate","Toggle","Reset"}
    signal_headings(ctx,"Event","Target Entity")
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(row),gap=4}) {
        event:=int(out.event)
        if ui.dropdown(ctx,ui.id(ctx,"event"),{list=events},&event,{width=-1,height=row}) {
            out.event=scene.Signal_Event(event)
        }
        label:="Unloaded" if out.target==core.NONE else "Missing"
        if entity_alive(w,out.target) {label=entity_label(w,out.target)}
        signal_picker(s,w,e,i,label,false)
        if ui.button(ctx,ui.id(ctx,"remove"),{icon=.Cross,variant="ghost",width=row,
            height=row,tip="Remove output"}).clicked {
            signal_write(s,w,e,i,{},true)
            s.viewport.pick={}
            return
        }
    }
    r:=signal_receivers(w,out.target)
    signal_headings(ctx,"Component","Action")
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(row),gap=4}) {
        component:=-1
        for id,j in r.ids[:r.count] {if id==out.component {component=j}}
        if ui.dropdown(ctx,ui.id(ctx,"component"),{list=r.labels[:r.count]},&component,
            {width=-1,height=row,empty="Missing"}) {out.component=r.ids[component]}
        action:=int(out.action)
        if ui.dropdown(ctx,ui.id(ctx,"action"),{list=actions},&action,{width=-1,height=row}) {
            out.action=scene.Signal_Action(action)
            if out.action!=.Activate {out.indexed,out.index=false,0}
        }
        ui.spacer(ctx,row,1)
    }
    key:=u64(ui.id(ctx,"index"))
    ended:=false
    if out.action==.Activate {
        kit.property(ctx,"Index")
        ui.checkbox(ctx,ui.id(ctx,"indexed"),&out.indexed)
        index:=f64(out.index)
        limit:=f64(max(i32))
        if m,ok:=entity_get(w,out.target,scene.Mover);ok &&
           (out.component==scene.SIGNAL_MOVER || out.component==scene.SIGNAL_ANY) {
            limit=f64(min(int(m.point_count),len(m.points)))
        }
        r:=ui.number_field(ctx,ui.Id(key),&index,{integer=true,has_min=true,
            has_max=true,max=limit,disabled=!out.indexed})
        gesture_follow(s,key,r,"Signal index")
        if r.changed {out.index=i32(index)}
        ended=r.ended
    }
    if out!=value {signal_write(s,w,e,i,out)}
    if ended {gesture_end(s,key)}
    ui.spacer(ctx,-1,5)
}

@(private)
signal_rows :: proc(s:^Session,w:core.World_Ref,e:core.Entity) {
    ctx:=s.gui.ctx
    bindings,_:=entity_get(w,e,scene.Signals)
    free:=-1
    for out,i in bindings.outputs {
        if out.target==core.NONE && !signal_pending(w,e,i) {
            if free<0 {free=i}
            continue
        }
        signal_row(s,w,e,i,out)
    }
    if free>=0 {signal_picker(s,w,e,free,"Add Output",true)}
}
