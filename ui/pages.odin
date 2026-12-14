package ui

import "mirai:std/serial"
import "mirai:std/base"

// The inspector offers exactly the destinations a link can reach.
page_owner :: proc(nodes:[]Tree_Node,row:int,text:[]u8=nil) -> int {
    for at:=row;at>=0 && at<len(nodes); {
        parent:=int(nodes[at].parent)
        if parent<0 || parent>=at {break}
        at=parent
        if nodes[at].kind!=.Switcher {continue}
        path:=tree_string(text,nodes[at].bind_value)
        if nodes[at].initial.length!=0 || len(path)>1 && path[0]=='$' {return at}
    }
    return -1
}

// Page names are scoped to the nearest local Switcher, including through
// slots. A widget use may contribute a link on its root Button.
@(private)
navigation_valid :: proc(nodes:[]Tree_Node,row:int,text:[]u8) -> bool {
    n:=&nodes[row]
    target:=tree_string(text,n.initial)
    owner:=row
    if target!="" {
        if n.kind!=.Switcher && n.kind!=.Component || n.bind_value.length!=0 || n.index!=0 || n.back || n.navigate.length!=0 {return false}
    } else {
        if n.navigate.length==0 && !n.back {return true}
        if n.kind!=.Button && n.kind!=.Component || n.bind_value.length!=0 || n.back && n.navigate.length!=0 {return false}
        owner=page_owner(nodes,row,text)
        if owner<0 {return false}
        if n.back {return true}
        target=tree_string(text,n.navigate)
    }
    for &page in nodes[owner+1:] {
        if int(page.parent)==owner && serial.text_field(page.name[:])==target {return true}
    }
    return false
}

@(private)
Page_Request :: struct {target:u64,source:Id,back:bool}

@(private)
page_name :: proc(tree:^Widget_Tree,row:i32) -> string {
    ref:=tree.nodes[row-1].short_name
    return string(tree.strings[ref.offset:][:ref.length])
}

@(private)
page_find :: proc(tree:^Widget_Tree,index:int,target:u64,position:int) -> i32 {
    for i,at:=index+1,0;i<=index+int(tree.nodes[index].subtree);at+=1 {
        if target==0 && at==position || target!=0 && (tree.nodes[i].name==target ||
            base.name_hash(page_name(tree,i32(i+1)))==target) {return i32(i+1)}
        i+=int(tree.nodes[i].subtree)+1
    }
    return 0
}

@(private)
page_read :: proc(b:^Tree_Build,index,copy:int,values:rawptr,current:i32) -> i32 {
    node:=&b.tree.nodes[index]
    field:=b.instance.bounds[index].value
    if !field.bound {
        if node.initial!=0 && current!=0 {return current}
        return page_find(b.tree,index,node.initial,int(node.index))
    }
    v:=expr_eval(b.instance,values,field,copy)
    if field.text || field.kind==.Enum {
        if v.text=="" {return 0}
        return page_find(b.tree,index,base.name_hash(v.text),-1)
    }
    return page_find(b.tree,index,0,int(v.number))
}

// Returning to an ancestor unwinds the intervening pages, bounding history by page count.
@(private)
tree_pages :: proc(ctx:^Context,b:^Tree_Build,index,slot:int,values:rawptr,copy:int,item:i32) {
    tree,inst:=b.tree,b.instance
    state:=&inst.slot[slot]
    field:=local_at(inst.bounds[index].value,copy)
    local:=field.local!=nil || tree.nodes[index].initial!=0
    shown:=page_read(b,index,copy,values,state.current)
    if shown==0 {
        if b.missing_page==0 && field.bound && !b.desc.hidden {b.missing_page=index+1}
        return
    }
    page_slot :: proc(inst:^Tree_Instance,page:i32,copy:int) -> ^Slot {
        return &inst.slot[int(inst.slots[page-1])+copy]
    }
    visit :: proc(inst:^Tree_Instance,copy:int,from,to:i32,source:Id) {
        prev:=from
        for prev!=0 && prev!=to {prev=page_slot(inst,prev,copy).previous}
        if prev==0 {
            target:=page_slot(inst,to,copy)
            target.previous,target.return_to=from,source
        }
    }
    if local && state.current!=shown {visit(inst,copy,state.current,shown,0)}
    state.current=shown
    outer,request:=b.turned,b.route
    b.turned||=(local || state.page_focused) && shown!=state.page
    state.page=shown
    if local {b.route={}}
    first:=ctx.widget_count
    tree_build_node(ctx,b,int(shown)-1,values,copy,item)
    state.page_focused=false
    for &w in ctx.widgets[first:ctx.widget_count] {
        if state.restore!=0 && w.id==state.restore {ctx.focus,ctx.focus_ring=w.id,true}
        if w.id==ctx.focus {state.page_focused=true}
    }
    state.restore=0
    b.turned=outer
    if !local {return}
    route:=b.route
    b.route=request
    if b.desc.passive {return}
    page:=page_slot(inst,shown,copy)
    cancel:=!ctx.escape_used && (.Escape in ctx.input.keys_pressed || .Cancel in ctx.input.pad)
    destination:=shown
    if (route.back || cancel) && page.previous!=0 {
        if cancel {ctx.escape_used=true}
        destination,state.restore=page.previous,page.return_to
    } else if route.target!=0 {
        destination=page_find(tree,index,route.target,-1)
    } else if field.local!=nil {
        destination=page_read(b,index,copy,values,shown)
    }
    if destination==0 || destination==shown {return}
    visit(inst,copy,shown,destination,route.source)
    state.current=destination
    if field.local!=nil && (route.back || cancel || route.target!=0) {
        if field.text {bound_write_text(values,field,page_name(tree,destination))} else {
            at:=0
            for i:=index+1;i<int(destination)-1;i+=int(tree.nodes[i].subtree)+1 {at+=1}
            bound_write(values,field,f64(at))
        }
        bound_mark_dirty(inst,field)
    }
    b.animating=true
}
