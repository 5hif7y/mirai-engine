package ui

import "base:runtime"
import "core:mem"
import "core:slice"
import "mirai:std/base"
import "mirai:std/serial"

// Events carry one item index. Nested lists need more than one to locate a row.
@(private)
field_writable :: proc(inst:^Tree_Instance,b:Bound) -> bool {
    if !b.bound || b.ops!=0 || b.access.readonly || b.kind==.String {return false}
    r:=&inst.regions[b.region]
    if r.kind==.Local {return true}
    if b.access.field==0 {return false}
    if r.kind==.Array {
        if r.frame>=0 {return false}
        r=&inst.regions[r.parent]
        if r.kind==.Rows {return true}
    }
    return r.kind==.Source || r.kind==.Hop && (r.frame<0 || inst.regions[r.frame].frame<0)
}

@(private)
field_frame :: proc(inst:^Tree_Instance,b:Bound,item:i32) -> (at:int,ok:bool) {
    frame:=region_home(inst,b.region)
    if frame<0 {return 0,true}
    r:=&inst.regions[frame]
    if item<0 || u32(item)>=r.count || r.frame>=0 {return}
    return int(r.dst)+int(item)*int(r.size),true
}

@(private)
field_edit :: proc(inst:^Tree_Instance,b:Bound,item:i32,host:^Bind_Host) -> rawptr {
    if host==nil || host.edit==nil || host.schema!=inst.schema || !field_writable(inst,b) {return nil}
    r:=&inst.regions[b.region]
    source:=r
    at,ok:=field_frame(inst,b,item)
    if !ok {return nil}
    if r.kind==.Array {source=&inst.regions[r.parent]}
    entity:=source.last
    // Preserve the generation shown, even if the live table was reordered since refresh.
    if source.kind==.Rows || source.kind==.Hop && source.frame>=0 {
        if source.kind==.Rows && (host.row_entities==nil || u32(item)>=source.count) {return nil}
        at+=int(r.entity)
        if at+size_of(base.Entity)>len(inst.values) {return nil}
        entity=(^base.Entity)(&inst.values[at])^
    }
    if source.kind!=.Source && entity==0 {return nil}
    data:=host.edit(host.user,source.name,entity)
    if data==nil {return nil}
    if r.kind==.Array && source.kind!=.Rows {
        data=rawptr(uintptr(data)+uintptr(r.src))
        if r.slice {
            live:=(^runtime.Raw_Slice)(data)
            if int(item)>=live.len || live.data==nil {return nil}
            data=live.data
        }
        data=rawptr(uintptr(data)+uintptr(item)*uintptr(r.stride))
    }
    return rawptr(uintptr(data)+uintptr(b.src))
}

@(private)
field_number :: proc(inst:^Tree_Instance,b:Bound,input:f64) -> (value:f64,ok:bool) {
    if !choice_fits(b,input) {return}
    value=input
    field:=&inst.schema.fields[b.access.field-1]
    if field.has_min {value=max(value,field.min)}
    if field.has_max {value=min(value,field.max)}
    if !choice_fits(b,value) {return}
    if b.kind==.Enum {
        for c in bound_choices(b) {if c.value==i64(value) {return value,true}}
        return
    }
    if b.kind==.Float && b.size==4 {value=f64(f32(value))}
    return value,true
}

@(private)
field_vector :: proc(inst:^Tree_Instance,b:Bound,vector:^[4]f32) -> bool {
    field:=&inst.schema.fields[b.access.field-1]
    for &v in vector[:b.count] {
        if !tree_finite(v) || b.elem==.Uint && (v<0 || v>1) {return false}
        if field.has_min {v=max(v,f32(field.min))}
        if field.has_max {v=min(v,f32(field.max))}
        if !tree_finite(v) || b.elem==.Uint && (v<0 || v>1) {return false}
    }
    return true
}

// The host alone grants an edit and advances the world revision. Keep Changed
// even when the field is a projection or the host declines the write.
tree_commit_event :: proc(inst:^Tree_Instance,event:^Tree_Event,host:^Bind_Host) -> bool {
    if event.kind!=.Changed || event.node<0 || int(event.node)>=len(inst.bounds) {return false}
    plan:=&inst.bounds[event.node]
    b:=plan.value
    if event.assignment!=0 {
        if event.assignment>plan.action_count {return false}
        b=inst.actions[plan.action_first+event.assignment-1].field
    } else if !plan.control {return false}
    if !field_writable(inst,b) {return false}
    if b.local!=nil {return true}
    if b.kind==.Array && !b.text {
        if event.assignment==0 {
            for v in event.rgba {if !tree_finite(v) || v<0 || v>1 {return false}}
        } else if !field_vector(inst,b,&event.rgba) {return false}
        data:=field_edit(inst,b,event.item,host)
        if data==nil {return false}
        b.offset=0
        bound_write_rgba(data,b,event.rgba,event.assignment==0)
        return true
    }
    value:=event.value
    text:string
    if b.text {
        text=base.text_get(event.text[:])
        if event.long_text {
            if !plan.field || event.assignment!=0 {return false}
            at,ok:=field_frame(inst,b,event.item)
            if !ok {return false}
            at+=int(b.offset)
            if at+int(b.size)>len(inst.values) {return false}
            text=base.text_get(inst.values[at:][:b.size])
        }
        if len(text)>=int(b.size) {return false}
    } else {
        value=field_number(inst,b,value) or_return
    }
    data:=field_edit(inst,b,event.item,host)
    if data==nil {return false}
    b.offset=0
    if b.text {
        bound_write_text(data,b,text)
    } else {
        event.previous=bound_number(data,b)
        event.value=value
        if b.kind==.Bool {event.on=value!=0}
        bound_write(data,b,value)
    }
    return true
}

// Never move ownership headers or overwrite a read-only child through its parent.
@(private)
movable :: proc(schema:^serial.Schema,index:serial.Type_Index) -> bool {
    t:=serial.schema_type(schema,index)
    if t==nil {return false}
    #partial switch t.kind {
    case .Slice,.String,.Json: return false
    case .Array: return movable(schema,t.elem)
    case .Struct:
        for &f in serial.schema_fields(schema,index) {
            if .Read_Only in f.flags || !movable(schema,f.type) {return false}
        }
    }
    return true
}

// A drag handle inside a List can carry the item without binding another copy of it.
@(private)
drop_field :: proc(inst:^Tree_Instance,index:int) -> Bound {
    b:=inst.bounds[index].value
    scope:=inst.scopes[index]
    if b.bound || scope.kind==.Sources {return b}
    r:=&inst.regions[scope.region]
    if r.kind!=.Array {return {}}
    t:=serial.schema_type(inst.schema,r.type)
    b={region=scope.region,access=scope.access,type=r.type,kind=t.kind,size=t.size,bound=true}
    if t.kind==.Enum {bind_enum(&b,inst.schema)}
    return b
}

// A table captures owners, not a contiguous span in the current row order.
@(private)
reorderable :: proc(inst:^Tree_Instance,b:Bound) -> bool {
    r:=&inst.regions[b.region]
    return r.kind==.Array && b.src==0 && b.type==r.type &&
           r.parent>=0 && inst.regions[r.parent].kind!=.Rows
}

@(private)
drop_plan :: proc(inst:^Tree_Instance,node:^Node,index:int) -> bool {
    plan:=&inst.bounds[index]
    b:=drop_field(inst,index)
    if !field_writable(inst,b) || b.access.field==0 || !movable(inst.schema,b.type) {return false}
    if node.drop_mode==.Reorder && !reorderable(inst,b) {return false}
    plan.drag_name,plan.draggable,plan.drop_mode=node.name,.Draggable in node.flags,node.drop_mode
    return true
}

// Resolve both endpoints before touching the bytes. Reorder rotates the inclusive span.
tree_commit_drop :: proc(to,from:^Tree_Instance,e:Tree_Event,host:^Bind_Host) -> bool {
    if e.kind!=.Dropped || e.drop_mode==.None || e.node<0 || int(e.node)>=len(to.bounds) ||
       e.from_node<0 || int(e.from_node)>=len(from.bounds) || to.schema!=from.schema {return false}
    dst,src:=&to.bounds[e.node],&from.bounds[e.from_node]
    if !src.draggable || src.drag_name!=e.from || dst.drop_mode!=e.drop_mode {return false}
    a,b:=drop_field(from,int(e.from_node)),drop_field(to,int(e.node))
    if a.type!=b.type {return false}
    if e.drop_mode==.Reorder &&
       (from!=to || a.region!=b.region || a.src!=0 || !reorderable(to,b)) {return false}
    first:=field_edit(from,a,e.from_item,host)
    last:=field_edit(to,b,e.item,host)
    if first==nil || last==nil || first==last {return false}
    if a.kind==.Int || a.kind==.Uint || a.kind==.Float || a.kind==.Enum {
        a.offset,b.offset=0,0
        for pair in ([2]struct{field:Bound,data:rawptr}{{a,last},{b,first}}) {
            f:=&to.schema.fields[pair.field.access.field-1]
            if a.kind!=.Enum && !f.has_min && !f.has_max {continue}
            v:=bound_number(pair.data,pair.field)
            n,valid:=field_number(to,pair.field,v)
            if !valid || n!=v {return false}
        }
    }
    size:=int(a.size)
    if e.drop_mode==.Swap {
        slice.ptr_swap_non_overlapping(first,last,size)
    } else {
        start:=first if e.from_item<e.item else last
        span:=mem.byte_slice(start,(abs(int(e.from_item)-int(e.item))+1)*size)
        slice.rotate_left(span,size if e.from_item<e.item else -size)
    }
    return true
}
