package ui_inspector_editor

import "core:fmt"
import "core:mem/virtual"
import "core:reflect"
import "core:strings"
import "mirai:asset"
import "mirai:cook/author"
import "mirai:editor"
import "mirai:host"
import "mirai:host/uitree"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:ui"

node_icon :: proc(n:^ui.Tree_Node) -> ui.Icon {
    #partial switch n.kind {
    case .Text,.Rich_Text: return .Text
    case .Image: return .Texture
    case .Button: return .Button
    case .Component: return .Prefab
    case .List: return .List
    }
    return .Layers
}

node_add :: proc(u:^Ui_Inspector,kind,path:string) -> bool {
    parent:=u.root
    if n:=selected_node(u);n!=nil {
        if ui.node_kind_holds(n.kind) || n.kind==.Component && n.component>0 && int(n.component)<=len(u.imports) && ui.widget_slot(u.imports[n.component-1].nodes)>=0 {
            parent=u.rows[u.selected]
        } else if n.parent>=0 {parent=u.rows[n.parent]}
    }
    name:=kind
    for i:=2;author.ui_json_find(u.rows,name)!=nil;i+=1 {name=fmt.tprintf("%s%d",kind,i)}
    extra:=""
    if path!="" {
        if !author.ui_json_use(u.root,path) {return false}
    } else {
        switch kind {
        case "Text","Rich_Text": extra=`,"text":"Text"`
        case "Button": extra=`,"text":"Button"`
        case "Selector","Dropdown": extra=`,"text":"Low|Medium|High"`
        case "Prompt": extra=`,"action":"jump"`
        case "Box": if parent==u.root {extra=`,"float":{"to":"Safe","anchor":"Center","pivot":"Center"}`}
        }
    }
    raw:=strings.concatenate({`{"name":`,author.ui_json_quote(name),`,"kind":`,author.ui_json_quote(kind),extra,"}"},context.temp_allocator)
    node:=author.ui_json_insert(parent,raw)
    if node==nil {return false}
    for row,i in author.ui_json_rows(u.root) {if row==node {u.selected=i;break}}
    changed(u,"Add node")
    return true
}

node_reorder :: proc(u:^Ui_Inspector,delta:int) -> bool {
    node:=u.rows[u.selected]
    list:=node.parent
    for sibling,i in list.items {
        if sibling!=node {continue}
        if i+delta<0 || i+delta>=len(list.items) {return false}
        at:=i-1 if delta<0 else i+2
        before:=list.items[at] if at<len(list.items) else nil
        if !author.ui_json_move(node,list.parent,before) {return false}
        for row,j in author.ui_json_rows(u.root) {if row==node {u.selected=j;break}}
        changed(u,"Move node")
        return true
    }
    return false
}

widget_list :: proc(u:^Ui_Inspector,a:^host.Assets) {
    if u.widgets!=nil {return}
    alloc:=virtual.arena_allocator(&u.arena)
    list:=make([dynamic]string,0,8,alloc)
    for &file in a.registry.files {
        if file.kind!=asset.KIND_UI || file.id=={} || file.id==u.id || !file.ui_source {continue}
        deps:=make([dynamic]uitree.Stamp,context.temp_allocator)
        data,_,ok:=uitree.read(&a.registry,&a.types,file.id,&deps)
        if !ok || len(data.nodes)==0 {continue}
        for dep in deps {if dep.id==u.id {ok=false;break}}
        for &n in data.nodes[1:] {if n.parent<0 {ok=false;break}}
        if ok {append(&list,strings.clone(file.path,alloc))}
    }
    u.widgets=list[:]
}

hierarchy_build :: proc(s:^editor.Session,u:^Ui_Inspector,a:^host.Assets) {
    ctx:=s.gui.ctx
    room,found:=editor.hierarchy_room(s.gui)
    if !found || room.w<=0 || room.h<=0 || !u.read {return}
    column:=ui.Box{width=ui.fixed(room.w),height=ui.fixed(room.h),direction=.Column,float={to=.Surface,offset={room.x,room.y},layer=ui.LAYER_BAR}}
    ui.box_begin(ctx,column)
    defer ui.box_end(ctx,column)
    ui.id_push(ctx,ui.id_derive(ctx,SCOPE,"hierarchy"))
    defer ui.id_pop(ctx)
    if ui.box(ctx,{width=ui.GROW,height=ui.FIT,gap=4,align_y=.Center}) {
        add,popup:=ui.id(ctx,"add"),ui.id(ctx,"list")
        if ui.button(ctx,add,{label="Add",icon=.Plus,variant="field",height=ui.metric(ctx,"control")}).clicked {
            anchor,_:=ui.widget_rect(ctx,add)
            ui.popup_open(ctx,popup,anchor)
            widget_list(u,a)
            u.add_scroll={}
        }
        if ui.popup(ctx,popup,{min_width=240,search="Search nodes and widgets",side=.Below}) {
            needle,searched:=ui.popup_search(ctx,popup)
            if searched {u.add_scroll={}}
            if ui.scroll_area(ctx,ui.id(ctx,"add_rows"),&u.add_scroll,{width=ui.GROW,height=ui.FIT,max_height=360,direction=.Column}) {
                for name,i in reflect.enum_field_names(ui.Node_Kind) {
                    if name=="Component" || !base.contains_fold(name,needle) {continue}
                    if ui.menu_item(ctx,ui.id(ctx,"kind",i),name) {node_add(u,name,"")}
                }
                for path,i in u.widgets {
                    if !base.contains_fold(path,needle) {continue}
                    if ui.menu_item(ctx,ui.id(ctx,"widget",i),path,{icon=.Prefab}) {node_add(u,uitree.file_name(path),path)}
                }
            }
        }
        if editor.search_field(s,ui.id(ctx,"filter"),u.filter[:],&u.filter_length,"Filter") {u.nodes_scroll={}}
    }
    if n:=selected_node(u);n!=nil {
        if u.selected!=u.scrolled {for p:=n.parent;p>=0;p=u.data.nodes[p].parent {u.folded[p]=false}}
        if ui.box(ctx,{width=ui.GROW,height=ui.FIT,align_y=.Center}) {
            for delta,i in ([2]int{-1,1}) {
                if ui.button(ctx,ui.id(ctx,"move",i),{icon=.Chevron_Up if i==0 else .Chevron_Down,tip="Move up" if i==0 else "Move down",variant="ghost",width=28}).clicked {node_reorder(u,delta)}
            }
            ui.spacer(ctx)
            if ui.button(ctx,ui.id(ctx,"remove"),{label="Delete",variant="ghost"}).clicked && author.ui_json_delete(u.root,u.rows[u.selected]) {
                u.selected=int(n.parent)
                changed(u,"Delete node")
            }
        }
    }
    if ui.scroll_area(ctx,ui.id(ctx,"rows"),&u.nodes_scroll,{width=ui.GROW,height=ui.GROW,direction=.Column}) {
        filter:=string(u.filter[:u.filter_length])
        for &n,i in u.data.nodes {
            name,kind:=serial.text_field(n.name[:]),author.ui_json_value(u.rows[i],"kind")
            if !base.contains_fold(name,filter) && !base.contains_fold(kind,filter) {continue}
            depth,hidden:=0,false
            for p:=n.parent;p>=0;p=u.data.nodes[p].parent {depth+=1;hidden|=u.folded[p]}
            if hidden && filter=="" {continue}
            if ui.box(ctx,{width=ui.GROW,height=ui.FIT,align_y=.Center,padding={f32(depth)*12,0,0,0}}) {
                if len(author.ui_json_items(u.rows[i],"children"))>0 {
                    if ui.button(ctx,ui.id(ctx,"fold",i),{icon=.Chevron_Right if u.folded[i] else .Chevron_Down,width=16,variant="ghost"}).clicked {u.folded[i]=!u.folded[i]}
                } else {ui.spacer(ctx,16)}
                if ui.row(ctx,ui.id(ctx,"node",i),{label=name if name!="" else kind,detail=kind if name!="" else "",icon=node_icon(&n),selected=u.selected==i,height=24}).clicked {u.selected=i}
            }
        }
    }
}
