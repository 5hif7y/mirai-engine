package ui

import "mirai:std/serial"

// The inspector offers exactly the destinations a link can reach.
page_owner :: proc(nodes:[]Tree_Node,row:int) -> int {
    for at:=row;at>=0 && at<len(nodes); {
        parent:=int(nodes[at].parent)
        if parent<0 || parent>=at {break}
        at=parent
        if nodes[at].kind==.Switcher && nodes[at].initial.length!=0 {return at}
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
        owner=page_owner(nodes,row)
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
page_find :: proc(tree:^Widget_Tree,index:int,name:u64) -> i32 {
    for i:=index+1;i<=index+int(tree.nodes[index].subtree); {
        if tree.nodes[i].name==name {return i32(i+1)}
        i+=int(tree.nodes[i].subtree)+1
    }
    return 0
}

// Each visited page keeps a link to its caller. Returning to an ancestor
// unwinds the intervening pages, so cycles cannot grow a history stack.
@(private)
tree_local_pages :: proc(ctx:^Context,b:^Tree_Build,index,slot:int,values:rawptr,copy:int,item:i32) {
    tree,instance:=b.tree,b.instance
    state:=&instance.slot[slot]
    if state.current==0 {state.current=page_find(tree,index,tree.nodes[index].initial)}
    if state.current==0 {return}
    page_slot :: proc(inst:^Tree_Instance,page:i32,copy:int) -> ^Slot {
        return &inst.slot[int(inst.slots[page-1])+copy]
    }
    page:=page_slot(instance,state.current,copy)
    outer,request:=b.turned,b.route
    b.turned||=state.current!=state.page
    state.page=state.current
    b.route={}
    tree_build_node(ctx,b,int(state.current)-1,values,copy,item)
    if b.turned==false && state.restore!=0 {
        for &widget in ctx.widgets[:ctx.widget_count] {
            if widget.id==state.restore {ctx.focus,ctx.focus_ring=widget.id,true;break}
        }
    }
    state.restore=0
    route:=b.route
    b.turned,b.route=outer,request
    if b.desc.passive {return}
    cancel:=!ctx.escape_used && (.Escape in ctx.input.keys_pressed || .Cancel in ctx.input.pad)
    if (route.back || cancel) && page.previous!=0 {
        if cancel {ctx.escape_used=true}
        state.current,state.restore=page.previous,page.return_to
        b.animating=true
    } else if route.target!=0 {
        destination:=page_find(tree,index,route.target)
        if destination==0 || destination==state.current {return}
        target:=page_slot(instance,destination,copy)
        prev:=state.current
        for prev!=0 && prev!=destination {prev=page_slot(instance,prev,copy).previous}
        if prev==0 {target.previous,target.return_to=state.current,route.source}
        state.current=destination
        b.animating=true
    }
}
