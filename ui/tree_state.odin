package ui

import "core:fmt"
import "mirai:std/serial"

@(private)
Local_Value :: struct #raw_union {number:f64,on:bool,text:[TREE_EVENT_TEXT]u8}
@(private)
Set_Action :: struct {field:Bound,value:Expr_Value}

@(private)
local_initial :: proc(s:^Tree_State) -> (v:Local_Value) {
    switch s.value.kind {
    case .Bool: v.on=s.value.number!=0
    case .Number: v.number=s.value.number
    case .Text: v.text=s.value.text
    }
    return
}

@(private)
local_bind :: proc(inst:^Tree_Instance,scope:Bind_Scope,name:string,want:Bind_Kind) -> (b:Bound,ok:bool) {
    if want==.Any || want==.Key {return}
    local:=scope.locals
    for &s,i in inst.declarations[local.first:][:local.count] {
        if serial.text_field(s.path[:])!=name {continue}
        owner:=local.owner
        copies:=inst.scopes[owner-1].copies if owner!=0 else u32(1)
        if copies==0 || scope.copies<copies || scope.copies%copies!=0 {return}
        index:=local.first+u32(i)
        region:=bind_region(inst,{kind=.Local,frame=-1,parent=i32(owner),src=index,count=copies})
        if region<0 {return}
        b={bound=true,region=region,divisor=scope.copies/copies}
        switch s.value.kind {
        case .Bool: b.kind,b.size=.Bool,1
        case .Number: b.kind,b.size=.Float,8
        case .Text: b.kind,b.size,b.text,b.count=.Array,TREE_EVENT_TEXT,true,TREE_EVENT_TEXT
        }
        if !binding_accepts(want,{kind=b.kind,size=b.size,count=b.count},{kind=.Uint,size=1},{}) {return {},false}
        if !bind_want(inst,region,0,b.size) {return {},false}
        if inst.host==nil {b.local=raw_data(inst.locals[inst.regions[region].local_start:])}
        return b,true
    }
    return
}

@(private)
locals_init :: proc(inst:^Tree_Instance) -> bool {
    count:=0
    for &r in inst.regions {
        if r.kind!=.Local {continue}
        r.local_start=u32(count)
        count+=int(r.count)
        if count>TREE_SLOTS {return false}
    }
    values,err:=make([]Local_Value,count,inst.allocator)
    if err!=nil {return false}
    inst.locals=values
    for &r in inst.regions {
        if r.kind!=.Local {continue}
        for &v in values[r.local_start:][:r.count] {v=local_initial(&inst.declarations[r.src])}
    }
    return true
}

@(private)
local_at :: proc(b:Bound,copy:int) -> Bound {
    result:=b
    if b.local!=nil {result.local=&b.local[u32(copy)/b.divisor]}
    return result
}

@(private)
bound_address :: proc(values:rawptr,b:Bound) -> rawptr {
    if b.local!=nil {return rawptr(b.local)}
    return rawptr(uintptr(values)+uintptr(b.offset))
}

@(private)
actions_plan :: proc(inst:^Tree_Instance,tree:^Widget_Tree,scope:Bind_Scope,index:int) -> bool {
    node:=&tree.nodes[index]
    plan:=&inst.bounds[index]
    plan.action_first=u32(len(inst.actions))
    for &s in tree.sets[node.set_first:][:node.set_count] {
        path:=serial.text_field(s.path[:])
        field,ok:=tree_bind_field(inst,scope,path,.Shown)
        value:=Expr_Value{number=s.value.number}
        if ok && field.kind==.String {ok=false}
        if ok {
            r:=&inst.regions[field.region]
            ok=r.kind==.Local || r.kind==.Source && r.storage
            if ok {
                switch s.value.kind {
                case .Bool: ok=field.kind==.Bool
                case .Number: ok=!field.text && field.kind!=.Enum && field.kind!=.Bool && choice_fits(field,value.number)
                case .Text:
                    word:=serial.text_field(s.value.text[:])
                    if field.kind==.Enum {value.number,ok=choice_parse(field,word)} else {
                        ok=field.text && len(word)<int(field.size)
                        value.text=word
                    }
                }
            }
        }
        if !ok {
            inst.failure={node=index,binding=.Value}
            tree_text_set(inst.failure.reason[:],fmt.tprintf("set '%s' needs a writable local or storage field and a matching scalar",path))
            return false
        }
        if _,err:=append(&inst.actions,Set_Action{field,value});err!=nil {inst.failure.capacity=true;return false}
        plan.action_count+=1
    }
    return true
}

@(private)
actions_apply :: proc(b:^Tree_Build,index,copy:int,item:i32,id:Id,values:rawptr) {
    inst:=b.instance
    plan:=&inst.bounds[index]
    for &a,i in inst.actions[plan.action_first:][:plan.action_count] {
        field:=local_at(a.field,copy)
        if field.text {bound_write_text(values,field,a.value.text)} else {bound_write(values,field,a.value.number)}
        bound_mark_dirty(inst,field)
        b.animating=true
        if field.local!=nil {b.route.source=id;continue}
        event:=Tree_Event{kind=.Changed,name=b.tree.nodes[index].name,node=i32(index),item=item,
            value=a.value.number,on=a.value.number!=0,assignment=u32(i+1)}
        tree_text_set(event.text[:],a.value.text)
        tree_emit(b,event)
    }
}
