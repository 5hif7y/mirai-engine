package ui

import "core:fmt"
import "core:strings"
import "mirai:std/serial"

@(private)
Local_Value :: struct #raw_union {number:f64,on:bool,text:[TREE_EVENT_TEXT]u8}
@(private)
Set_Action :: struct {field,expr:Bound,value:Expr_Value,vector:[4]f32}

@(private)
local_initial :: proc(s:^Tree_State) -> (v:Local_Value) {
    switch s.value.kind {
    case .Bool: v.on=s.value.number!=0
    case .Number: v.number=s.value.number
    case .Text: v.text=s.value.text
    case .Vector: return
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
        case .Vector: return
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

// Bare labels are literals. Quote a label in the expression to disambiguate a path.
@(private)
set_expression :: proc(word:string) -> bool {
    if word=="" {return false}
    if strings.index_byte("$@'\"(",word[0])>=0 || strings.has_prefix(word,"t(") {return true}
    if strings.index_byte(word,'?')>=0 && strings.index_byte(word,':')>=0 {return true}
    dot:=strings.index_byte(word,'.')
    return dot>0 && dot+1<len(word) && expr_letter(word[dot+1]) && strings.index_byte(word[:dot],' ')<0
}

@(private)
actions_plan :: proc(inst:^Tree_Instance,tree:^Widget_Tree,scope:Bind_Scope,index:int) -> bool {
    node:=&tree.nodes[index]
    plan:=&inst.bounds[index]
    plan.action_first=u32(len(inst.actions))
    for &s in tree.sets[node.set_first:][:node.set_count] {
        path:=serial.text_field(s.path[:])
        want:=Bind_Kind.Vector if s.value.kind==.Vector else Bind_Kind.Shown
        field,ok:=tree_bind_field(inst,scope,path,want)
        action:=Set_Action{field=field,value={number=s.value.number}}
        if ok && field_writable(inst,field) {
            switch s.value.kind {
            case .Vector:
                ok=field.count==u32(s.value.number)
                action.vector=s.value.vector
                ok&&=field_vector(inst,field,&action.vector)
            case .Bool: ok=field.kind==.Bool
            case .Number:
                ok=!field.text && field.kind!=.Enum && field.kind!=.Bool && choice_fits(field,s.value.number)
            case .Text:
                word:=serial.text_field(s.value.text[:])
                if field.text && !set_expression(word) {
                    action.value.text=word
                    ok=len(word)<int(field.size)
                } else {
                    action.expr,ok=expr_bind(inst,scope,word,.Shown,field)
                    rhs:=action.expr
                    if !rhs.bound || field.text!=rhs.text {ok=false}
                    if field.kind==.Enum || rhs.kind==.Enum {ok&&=field.kind==rhs.kind && field.choices_type==rhs.choices_type}
                    if field.kind==.Bool || rhs.kind==.Bool {ok&&=field.kind==rhs.kind}
                }
            }
        } else {ok=false}
        if !ok {
            inst.failure={node=index,binding=.Value}
            tree_text_set(inst.failure.reason[:],fmt.tprintf("set '%s' needs a writable field and a compatible expression or literal",path))
            return false
        }
        if _,err:=append(&inst.actions,action);err!=nil {inst.failure.capacity=true;return false}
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
        v:=a.value
        if a.expr.bound {v=expr_eval(inst,values,a.expr,copy)}
        if field.text {
            if len(v.text)>=int(field.size) || len(v.text)>=TREE_EVENT_TEXT {continue}
            if v.text!=bound_bytes(values,field) {bound_write_text(values,field,v.text)}
        } else if field.kind==.Array {
            bound_write_rgba(values,field,a.vector,false)
        } else {
            if field.local==nil {
                checked,ok:=field_number(inst,field,v.number)
                if !ok {continue}
                v.number=checked
            }
            bound_write(values,field,v.number)
        }
        bound_mark_dirty(inst,field)
        b.animating=true
        if field.local!=nil {b.route.source=id;continue}
        event:=Tree_Event{kind=.Changed,name=b.tree.nodes[index].name,node=i32(index),item=item,
            value=v.number,on=v.number!=0,rgba=a.vector,assignment=u32(i+1)}
        tree_text_set(event.text[:],v.text)
        tree_emit(b,event)
    }
}
