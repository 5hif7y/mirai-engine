package author

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "mirai:core"
import "mirai:std/base"
import "mirai:std/serial"
import uf "mirai:std/ui_format"
import "mirai:ui"

Ui_Paths_Result :: struct {
    scope:Path_Scope_Kind `mirai:"label=What the entries are: the sources; the fields of a struct; or the components of an entity"`,
    entries:[]Ui_Path_Entry,
}
Ui_Path_Entry :: struct {
    name:string `mirai:"label=@ is the data an instance of the widget gives it"`,
    path:string `mirai:"label=What prefix takes, and a bind_ key of ui.write"`,
    type:string `mirai:"optional,label=Its type in the game; @ has none"`,
    fits:bool `mirai:"label=Whether the binding takes it"`,
    navigable:bool `mirai:"label=Whether it is a prefix that goes on"`,
    choices:[]string `mirai:"optional,label=Enum names in declaration order"`,
    write:string `mirai:"optional,label=Direct for storage values, Changed for game events, Instance for widget data"`,
    storage:bool `mirai:"optional,label=A storage; absent: a component or a field"`,
}

// The editor and the offline commands query the same reflected game.
ui_paths :: proc(assets:Assets,info:^core.World_Info,id:base.Asset_Id,node,binding,prefix:string) -> (result:Ui_Paths_Result,problem:string) {
    if info==nil {return {},"build the editor for this project first"}
    r:Records
    if !records_read(assets,id,&r,context.temp_allocator) {return {},"expected a .ui that loads"}
    row:=document_row_of(&r,node)
    if node=="" || row<0 {return {},fmt.tprintf("no node named '%s'",node)}
    k:=r.nodes[row].kind
    if k==.Component && r.nodes[row].component>0 && int(r.nodes[row].component)<=len(r.components) {
        widget:Records
        if records_read(assets,r.components[r.nodes[row].component-1].widget,&widget,context.temp_allocator) && len(widget.nodes)>0 {
            k=widget.nodes[0].kind
            // A row widget can pass its data straight to a nested control.
            if binding=="Value" && .Value not_in uf.node_bindings_allowed(k) {
                for &child in widget.nodes {
                    if serial.text_field(child.bind_value[:])=="@" {k=child.kind;break}
                }
            }
        }
    }
    kind:=Bind_Kind.Data
    if binding!="Data" {
        known:=false
        for b in ui.Binding {
            if fmt.tprintf("%v",b)!=binding {continue}
            if b not_in uf.node_bindings_allowed(k) {return {},fmt.tprintf("%v does not take %s",k,binding)}
            kind,known=bind_kind(b,k),true
        }
        if !known {return {},"expected Text, Format, Value, Visible, Selected, Disabled, Items, Key, Image, Tint, Variant or Data"}
    }
    widget:=widget_scope_of(assets,info,id)
    direct:=false
    scope,rooted:=node_scope(info,r.nodes[:],row+1 if kind==.Key else row,widget,&direct)
    if !rooted {return {},"bind Items of the surrounding List first"}
    if prefix!="" {
        next,_,walked:=path_walk(info,scope,prefix,widget,direct=&direct)
        if !walked || next.kind==.Sources {return {},fmt.tprintf("'%s' is not a source, struct or entity",prefix)}
        scope=next
    }
    entries:=make([dynamic]Ui_Path_Entry,context.temp_allocator)
    if prefix=="" && widget.kind!=.Sources {append(&entries,Ui_Path_Entry{name="@",path="@",fits=type_fits(widget.info,kind),navigable=true})}
    control:=binding=="Text" && k==.Field || binding=="Value" && k in bit_set[ui.Node_Kind]{.Button,.Checkbox,.Radio,.Slider,.Selector,.Dropdown,.Number}
    for &e in path_entries(info,scope,kind) {
        if !e.navigable && !e.fits {continue}
        entry:=Ui_Path_Entry{name=e.name,path=path_join(prefix,e.name),type=fmt.tprintf("%v",e.info),fits=e.fits,navigable=e.navigable,storage=e.storage}
        if named,ok:=e.info.variant.(^runtime.Type_Info_Named);ok {entry.type=named.name}
        if v,ok:=runtime.type_info_base(e.info).variant.(^runtime.Type_Info_Enum);ok {entry.choices=v.names}
        if control && e.fits {
            entry.write="Direct" if direct else "Changed"
            if strings.has_prefix(prefix,"@") {entry.write="Instance"}
        }
        append(&entries,entry)
    }
    return {scope.kind,entries[:]},""
}

Ui_Property :: struct {name,type:string}
Ui_Description :: struct {
    kinds:[]string,
    children:bool,
    bindings,properties,layout,style:[]Ui_Property,
}

ui_describe :: proc(name:string) -> (result:Ui_Description,problem:string) {
    alloc:=context.temp_allocator
    kinds:=make([dynamic]string,alloc)
    selected:ui.Node_Kind
    for kind in ui.Node_Kind {
        label:=fmt.tprintf("%v",kind)
        if name=="" || name==label {append(&kinds,label);selected=kind}
    }
    if len(kinds)==0 {return {},fmt.tprintf("unknown node kind '%s'",name)}
    result.kinds=kinds[:]
    if name=="" {return}
    result.children=ui.node_kind_holds(selected) || selected==.Component
    bindings,props,layout,style:=make([dynamic]Ui_Property,alloc),make([dynamic]Ui_Property,alloc),make([dynamic]Ui_Property,alloc),make([dynamic]Ui_Property,alloc)
    takes:=BIND_KIND_TAKES
    for b in ui.Binding {
        if b not_in uf.node_bindings_allowed(selected) {continue}
        append(&bindings,Ui_Property{fmt.tprintf("%v",b),takes[bind_kind(b,selected)]})
    }
    allowed:=uf.node_bindings_allowed(selected)
    append(&props,Ui_Property{"name","string"},Ui_Property{"style","style name"},Ui_Property{"look","inline style"},Ui_Property{"events","animation map"})
    if .Text in allowed || selected==.Prompt {append(&props,Ui_Property{"text","string"},Ui_Property{"key","text key"})}
    if .Image in allowed {append(&props,Ui_Property{"image","asset or image object"})}
    if result.children {append(&props,Ui_Property{"children","node array"})}
    fields:=runtime.type_info_base(type_info_of(ui.Tree_Node)).variant.(^runtime.Type_Info_Struct)
    skip:=DOCUMENT_NODE_SKIP
    for key,i in fields.names[:fields.field_count] {
        if slice.contains(skip[:],key) || strings.has_prefix(key,"bind_") {continue}
        label:=fmt.tprintf("%v",fields.types[i].id)
        switch key {
        case "fields":
            if .Text not_in allowed {continue}
            label="map of field names to paths"
        case "index": if selected!=.Switcher && selected!=.Component {continue}
        case "count": if selected!=.List && selected!=.Component {continue}
        case "delay": if selected!=.Tooltip && selected!=.Component {continue}
        case "limit": if selected!=.Field && selected!=.Component {continue}
        case "hold": if selected!=.Button && selected!=.Component {continue}
        case "particle": if selected!=.Particles && selected!=.Component {continue}
        case "draw":
            if selected!=.Draw && selected!=.Component {continue}
            label="procedure name"
        case "action":
            if selected!=.Button && selected!=.Prompt && selected!=.Component {continue}
            label="action name"
        case "choice":
            if selected!=.Button && selected!=.Radio && selected!=.Component {continue}
            label="enum member, bool or u16 matching Value"
        case "navigate","back":
            if selected!=.Button && selected!=.Component {continue}
            if key=="navigate" {label="page name"}
        case "initial":
            if selected!=.Switcher && selected!=.Component {continue}
            label="child name"
        case "data":
            if selected!=.Component {continue}
            label="path"
        case "ghost","variant","tag","accepts": label="string"
        }
        append(&props,Ui_Property{key,label})
    }
    for k,i in ui.STYLE_KEYS {
        label:=fmt.tprintf("%v",k.type) if k.kind==.Enum else fmt.tprintf("%v",k.kind)
        field:=Ui_Property{path_join(k.group,k.name),label}
        if i in ui.LAYOUT_KEYS {append(&layout,field)} else {append(&style,field)}
    }
    append(&layout,Ui_Property{"grid_tracks","array of column sizes"})
    result.bindings,result.properties,result.layout,result.style=bindings[:],props[:],layout[:],style[:]
    return
}
