package ui

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import std_anim "mirai:std/anim"
import "mirai:std/base"
import "mirai:std/serial"

Records :: struct {
    nodes:[dynamic]Tree_Node,
    components:[dynamic]Tree_Component, // the .ui it names: a widget it uses, a library it takes names from
    styles:[dynamic]Node_Style,
    style_infos:[dynamic]Tree_Style_Info, // one by style
    variants:[dynamic]Tree_Style_Variant,
    overrides:[dynamic]Tree_Override,
    images:[dynamic]Tree_Image,
    anims:[dynamic]Tree_Anim,
    tracks:[dynamic]Tree_Track,
    keys:[dynamic]std_anim.Keyframe,
    parts:[dynamic]Anim,
    anim_sets:[dynamic]Anim_Set,
    fonts:[dynamic]Tree_Font,
    grid_tracks:[dynamic]Grid_Tracks,
    text:[dynamic]u8, // what the texts of the records name; an edited text goes at its end, until records_text_compact
    tokens:[dynamic]Tree_Token,
    token_uses:[dynamic]Tree_Token_Use,
    params:[dynamic]Tree_Param,
    allocator:runtime.Allocator,
}

// Copies the records of a tree. A transaction: false, leaving nothing, when
// memory runs out.
records_load :: proc(r:^Records,data:Tree_Data,allocator:runtime.Allocator) -> bool {
    r^={allocator=allocator}
    ok:=true
    list :: proc(to:^[dynamic]$T,from:[]T,ok:^bool,allocator:runtime.Allocator) {
        to^=make([dynamic]T,0,len(from),allocator)
        if _,error:=append(to,..from);error!=nil {ok^=false}
    }
    list(&r.nodes,data.nodes,&ok,allocator)
    list(&r.styles,data.styles,&ok,allocator)
    list(&r.style_infos,data.style_infos[:min(len(data.style_infos),len(data.styles))],&ok,allocator)
    list(&r.variants,data.variants,&ok,allocator)
    list(&r.overrides,data.overrides,&ok,allocator)
    list(&r.images,data.images,&ok,allocator)
    list(&r.anims,data.anims,&ok,allocator)
    list(&r.tracks,data.tracks,&ok,allocator)
    list(&r.keys,data.keys,&ok,allocator)
    list(&r.parts,data.parts,&ok,allocator)
    list(&r.anim_sets,data.anim_sets,&ok,allocator)
    list(&r.fonts,data.fonts,&ok,allocator)
    list(&r.grid_tracks,data.grid_tracks,&ok,allocator)
    list(&r.text,data.text,&ok,allocator)
    list(&r.tokens,data.tokens,&ok,allocator)
    list(&r.token_uses,data.token_uses,&ok,allocator)
    list(&r.params,data.params,&ok,allocator)
    list(&r.components,data.components,&ok,allocator)
    // Style 0 is what nodes without a style take: there is always one.
    if ok && len(r.styles)==0 {append(&r.styles,Node_Style{})}
    if ok {resize(&r.style_infos,len(r.styles))}
    if !ok {records_destroy(r)}
    return ok
}

records_destroy :: proc(r:^Records) {
    if r.allocator.procedure==nil {return}
    delete(r.nodes);delete(r.styles);delete(r.style_infos);delete(r.variants);delete(r.overrides);delete(r.images)
    delete(r.anims);delete(r.tracks);delete(r.keys);delete(r.parts);delete(r.anim_sets);delete(r.fonts);delete(r.grid_tracks);delete(r.text)
    delete(r.tokens);delete(r.token_uses);delete(r.params)
    delete(r.components)
    r^={}
}

// The records as a tree takes them, joined in the temporary allocator.
records_data :: proc(r:^Records) -> Tree_Data {
    return {nodes=r.nodes[:],styles=r.styles[:],variants=r.variants[:],components=r.components[:],
        overrides=r.overrides[:],images=r.images[:],anims=r.anims[:],tracks=r.tracks[:],keys=r.keys[:],parts=r.parts[:],anim_sets=r.anim_sets[:],fonts=r.fonts[:],style_infos=r.style_infos[:],
        grid_tracks=r.grid_tracks[:],text=r.text[:],tokens=r.tokens[:],token_uses=r.token_uses[:],params=r.params[:]}
}

// A text of the records.
records_text :: proc(r:^Records,s:Tree_String) -> string {return tree_string(r.text[:],s)}

// Makes s name text, added at the end of the texts unless it already does.
records_text_set :: proc(r:^Records,s:^Tree_String,text:string) {
    if records_text(r,s^)==text {return}
    s^=tree_string_add(&r.text,text)
}

records_copy_strings :: proc(dst:^[dynamic]u8,src:[]u8,n:^Tree_Node) {
    for ref in tree_string_refs(n) {ref^=tree_string_add(dst,tree_string(src,ref^))}
}

// Keeps in the texts only what nodes and overrides name, in that order: what an edit left behind goes.
records_text_compact :: proc(r:^Records) {
    kept:=make([dynamic]u8,0,len(r.text),r.allocator)
    for &n in r.nodes {records_copy_strings(&kept,r.text[:],&n)}
    for &o in r.overrides {records_copy_strings(&kept,r.text[:],&o.values)}
    delete(r.text)
    r.text=kept
}

// What a write leaves: the keys of each track in time order, no row nothing
// uses and only the texts something names.
records_tidy :: proc(r:^Records) {
    records_keys_sort(r)
    records_collect(r)
    slice.stable_sort_by(r.token_uses[:],proc(a,b:Tree_Token_Use) -> bool {
        if a.style!=b.style {return a.style<b.style}
        if a.states!=b.states {return transmute(u8)a.states<transmute(u8)b.states}
        if a.variant!=b.variant {
            x,y:=a.variant,b.variant
            return strings.compare(serial.text_field(x[:]),serial.text_field(y[:]))<0
        }
        return a.key<b.key
    })
    records_text_compact(r)
}

// Puts what the names of the records say in their values: what tokens give,
// what styles take from those they extend and from the files they link
// (imports, as ui_tree_imports gives them), and the layouts nodes take
// from their styles. Only an edit calls it: nothing of it runs per frame.
records_settle :: proc(r:^Records,imports:[]Tree_Data) {
    tree_settle(r.styles[:],r.style_infos[:],&r.variants,r.tokens[:],r.token_uses[:])
    infos:=r.style_infos[:]
    if imports!=nil {
        linked,ok:=tree_link(records_data(r),imports,context.temp_allocator)
        if !ok {return} // uitree.document says why
        for &info,row in r.style_infos {
            if info.from==0 && info.extends[0]==0 {continue}
            if row>=len(linked.styles) {continue}
            r.styles[row]=linked.styles[row]
            if row<len(linked.style_infos) {
                info.layout=linked.style_infos[row].layout
                info.layout_keys,info.blur=linked.style_infos[row].layout_keys,linked.style_infos[row].blur
            }
            for i:=len(r.variants)-1;i>=0;i-=1 {
                v:=&r.variants[i]
                if int(v.style)==row && (info.from!=0 || v.inherited) {ordered_remove(&r.variants,i)}
            }
            for v in linked.variants {
                if int(v.style)!=row || (info.from==0 && !v.inherited) {continue}
                kept:=v
                kept.inherited=true
                append(&r.variants,kept)
            }
        }
        infos=linked.style_infos
    }
    tree_nodes_take_styles(r.nodes[:],infos)
}

// Rows of nodes inside row, which follow it in pre-order.
records_subtree :: proc(nodes:[]Tree_Node,row:int) -> int {
    end:=row+1
    for end<len(nodes) {
        parent:=int(nodes[end].parent)
        for parent>row {parent=int(nodes[parent].parent)}
        if parent!=row {break}
        end+=1
    }
    return end-row-1
}

// A node of a kind as Add makes it: what its arrows in Properties give back.
node_default :: proc(kind:Node_Kind) -> Tree_Node {
    node:=Tree_Node{kind=kind,parent=-1}
    #partial switch kind {
    case .Progress:                node.layout.width,node.layout.height=fixed(120),fixed(8)
    case .Image,.View:             node.layout.width,node.layout.height=fixed(64),fixed(64)
    case .Slider:                  node.layout.width,node.layout.height,node.range=fixed(160),fixed(20),{0,1,0}
    case .Field:                   node.layout.width,node.layout.height=fixed(160),fixed(24)
    case .Prompt:                  node.layout.height=fixed(28)
    case .List:                    node.count=3
    case .Scroll:                  node.layout.width,node.layout.height,node.layout.direction=fixed(240),fixed(160),.Column
    case .Tooltip:                 node.layout.padding,node.layout.direction=padding_all(6),.Column
    }
    return node
}

// The look a node of a kind takes as Add makes it when no node of its kind
// before it has one; none for what shows nothing of its own (a Box).
node_default_look :: proc(kind:Node_Kind) -> (look:Node_Style,has:bool) {
    text:=Text_Style{size=16,color={235,238,245,255}}
    #partial switch kind {
    case .Text,.Rich_Text,.Prompt,.Action_Bar:
        return {text=text},true
    case .Image,.View,.Particles:
        return {fill={255,255,255,255}},true
    case .Progress:
        return {fill={120,160,255,255},track={44,48,62,255},radius=4},true
    case .Button,.Checkbox,.Slider,.Field,.Number,.Selector,.Dropdown,.Radio:
        return {text=text,fill={30,36,52,255},stroke={90,110,150,255},stroke_width=1,track={52,58,76,255},knob={235,240,250,255},mark={120,160,255,255},radius=6},true
    }
    return
}

// The row of the style new nodes of a kind take; -1: none.
records_kind_style :: proc(r:^Records,kind:Node_Kind) -> int {
    for &info,i in r.style_infos {if kind in info.defaults && i<len(r.styles) {return i}}
    return -1
}

// Makes the style at row the one new nodes of kinds take, and no other.
records_kind_style_set :: proc(r:^Records,row:int,kinds:Node_Kinds) {
    if row>=len(r.style_infos) {resize(&r.style_infos,len(r.styles))}
    for &info in r.style_infos {info.defaults-=kinds}
    r.style_infos[row].defaults+=kinds
}

// The style new nodes of a kind take: the one the file names, or the look of
// the kind, which the file names from then on (style 0 may not show it, and a
// control draws only the parts its style colors); 0 for a kind without a look.
records_kind_look :: proc(r:^Records,kind:Node_Kind) -> u16 {
    if at:=records_kind_style(r,kind);at>=0 {return u16(at)}
    look,has:=node_default_look(kind)
    if !has || len(r.styles)>=int(max(u16)) {return 0}
    append(&r.styles,look)
    resize(&r.style_infos,len(r.styles))
    r.style_infos[len(r.styles)-1]={family=style_family(kind),defaults={kind}}
    return u16(len(r.styles)-1)
}

// The row of the component that names a file, made the first time and called
// as it: one per file, whether nodes are uses of it or styles and tokens come
// from it. A file stays until someone takes it away (records_use_remove).
records_use_row :: proc(r:^Records,widget:base.Asset_Id,file:string) -> int {
    for &c,i in r.components {if c.widget==widget {return i}}
    component:=Tree_Component{widget=widget}
    tree_text_set(component.name[:],records_component_name(r,file))
    append(&r.components,component)
    return len(r.components)-1
}

// Takes away the component at row: no node may be a use of it and no style
// of the file may take from it, and a style it lent that nothing takes goes
// with it. False when one does.
records_use_remove :: proc(r:^Records,row:int) -> bool {
    for &n in r.nodes {if n.kind==.Component && int(n.component)==row+1 {return false}}
    for i:=len(r.style_infos)-1;i>0;i-=1 {
        if int(r.style_infos[i].from)!=row+1 {continue}
        if records_style_users(r,i)>0 {return false}
        name:=serial.text_field(r.style_infos[i].name[:])
        for &other,j in r.style_infos {if j!=i && serial.text_field(other.extends[:])==name {return false}}
        records_style_remove(r,i,0)
    }
    ordered_remove(&r.components,row)
    for &n in r.nodes {if int(n.component)>row+1 {n.component-=1}}
    for &info in r.style_infos {if int(info.from)>row+1 {info.from-=1}}
    return true
}

// A name for a component no other has.
records_component_name :: proc(r:^Records,name:string) -> string {
    for n in 1..=len(r.components)+1 {
        candidate:=name if n==1 else fmt.tprintf("%s%d",name,n)
        taken:=false
        for &c in r.components {if serial.text_field(c.name[:])==candidate {taken=true;break}}
        if !taken {return candidate}
    }
    return name
}

// Gives a node rows of its own of the image and of the animations it shares
// with the node it was copied from: a copy edits only itself.
records_rows_own :: proc(r:^Records,n:^Tree_Node,fields:Node_Fields) {
    if .Image in fields && n.image!=0 && int(n.image)<=len(r.images) && len(r.images)<int(max(u16)) {
        image:=r.images[n.image-1]
        append(&r.images,image)
        n.image=u16(len(r.images))
    }
    if .Animations in fields && n.anims!=0 && int(n.anims)<=len(r.anim_sets) && len(r.anim_sets)<int(max(u16)) {
        set:=r.anim_sets[n.anims-1]
        append(&r.anim_sets,set)
        n.anims=u16(len(r.anim_sets))
    }
}

records_same :: proc(x,y:^$T) -> bool {return mem.compare_ptrs(x,y,size_of(T))==0}

// A style at the end of the styles, with the variants given (theirs is set
// to it) and its info; its row.
records_style_add :: proc(r:^Records,style:Node_Style,variants:[]Tree_Style_Variant,info:Tree_Style_Info) -> int {
    if len(r.styles)>=int(max(u16)) {return -1}
    append(&r.styles,style)
    append(&r.style_infos,info)
    row:=len(r.styles)-1
    for v in variants {
        copied:=v
        copied.style=u16(row)
        append(&r.variants,copied)
    }
    return row
}

// The variants of a style, copied in the temporary allocator.
records_style_variants :: proc(r:^Records,row:int) -> []Tree_Style_Variant {
    list:=make([dynamic]Tree_Style_Variant,context.temp_allocator)
    for v in r.variants {if int(v.style)==row {append(&list,v)}}
    return list[:]
}

// Whether a row is a style with a name, which nodes share; one without is the own look of a node.
records_style_named :: proc(r:^Records,row:int) -> bool {
    return row>=0 && row<len(r.style_infos) && r.style_infos[row].name[0]!=0
}

// The family of styles a node of kind takes.
style_family :: proc(kind:Node_Kind) -> Style_Family {
    #partial switch kind {
    case .Text,.Rich_Text,.Prompt,.Action_Bar:                        return .Text
    case .Button,.Checkbox,.Slider,.Field,.Number,.Selector,.Dropdown,.Radio: return .Control
    }
    return .Box
}

// The row of the style a style overrides: the named one it extends without
// being named; -1 when it overrides none.
records_style_base :: proc(r:^Records,row:int) -> int {
    if row<0 || row>=len(r.style_infos) || records_style_named(r,row) || r.style_infos[row].extends[0]==0 {return -1}
    base:=tree_style_row(r,serial.text_field(r.style_infos[row].extends[:]))
    return base if base>=0 && base!=row else -1
}

// How many nodes of the file and overrides of instances use a style.
records_style_users :: proc(r:^Records,row:int) -> (users:int) {
    for &n in r.nodes {users+=int(int(n.style)==row)}
    for &o in r.overrides {users+=int(.Style in o.fields && int(o.values.style)==row)}
    return
}

// Takes away a style nothing uses, and its variants: the rows after it move
// up. Returns where the style of row keep ends up.
records_style_remove :: proc(r:^Records,row,keep:int) -> int {
    if row<=0 || row>=len(r.styles) || records_style_users(r,row)>0 {return keep}
    ordered_remove(&r.styles,row)
    ordered_remove(&r.style_infos,row)
    for i:=len(r.variants)-1;i>=0;i-=1 {
        if int(r.variants[i].style)==row {ordered_remove(&r.variants,i)}
    }
    shift :: proc(style:^u16,row:int) {if int(style^)>row {style^-=1}}
    for &v in r.variants {shift(&v.style,row)}
    for &n in r.nodes {shift(&n.style,row)}
    for &o in r.overrides {shift(&o.values.style,row)}
    for i:=len(r.token_uses)-1;i>=0;i-=1 {
        if int(r.token_uses[i].style)==row {ordered_remove(&r.token_uses,i)} else {shift(&r.token_uses[i].style,row)}
    }
    return keep-1 if keep>row else keep
}

// Takes away a named style no node uses, with its variants; false when a
// node uses it or changes it (an override of it).
records_style_delete :: proc(r:^Records,row:int) -> bool {
    if row<=0 || row>=len(r.styles) || !records_style_named(r,row) || records_style_users(r,row)>0 {return false}
    for i in 0..<len(r.style_infos) {if records_style_base(r,i)==row {return false}}
    records_style_remove(r,row,0)
    return true
}

// How many nodes and overrides that set it take an image
// (field .Image) or a set of animations (.Animations), by row plus one.
records_row_users :: proc(r:^Records,field:Node_Field,row:u16) -> (users:int) {
    takes :: proc(n:^Tree_Node,field:Node_Field,row:u16) -> bool {return (n.image if field==.Image else n.anims)==row}
    for &n in r.nodes {users+=int(takes(&n,field,row))}
    for &o in r.overrides {users+=int(field in o.fields && takes(&o.values,field,row))}
    return
}

// The image row of a node, made the first time and copied when other nodes
// take it too; -1 when there is no room.
records_image :: proc(r:^Records,node:^Tree_Node) -> int {
    if node.image!=0 && int(node.image)<=len(r.images) {
        if records_row_users(r,.Image,node.image)>1 {records_rows_own(r,node,{.Image})}
        return int(node.image)-1
    }
    if len(r.images)>=int(max(u16)) {return -1}
    append(&r.images,Tree_Image{})
    node.image=u16(len(r.images))
    return len(r.images)-1
}

// The set of animations of a node, made the first time and copied when
// other nodes take it too.
records_anim_set :: proc(r:^Records,node:^Tree_Node) -> int {
    if node.anims!=0 && int(node.anims)<=len(r.anim_sets) {
        if records_row_users(r,.Animations,node.anims)>1 {records_rows_own(r,node,{.Animations})}
        return int(node.anims)-1
    }
    if len(r.anim_sets)>=int(max(u16)) {return -1}
    append(&r.anim_sets,Anim_Set{})
    node.anims=u16(len(r.anim_sets))
    return len(r.anim_sets)-1
}

records_keys_remove :: proc(r:^Records,at,count:int) {
    remove_range(&r.keys,at,at+count)
    for &other in r.tracks {
        if int(other.first_key)>=at+count {other.first_key-=u32(count)}
    }
}

// Puts the keys of each track in time order, as the tree takes them: a key
// whose time was edited past another goes after it.
records_keys_sort :: proc(r:^Records) {
    for t in r.tracks {
        if u64(t.first_key)+u64(t.key_count)>u64(len(r.keys)) {continue}
        slice.stable_sort_by(r.keys[t.first_key:][:t.key_count],proc(a,b:std_anim.Keyframe) -> bool {return a.time<b.time})
    }
}

// Writes what a parameter of the use at row gives: on the instance when it
// goes to its root, or on the override of the node it goes to, node as the
// widget has it and its rows those of source. style: the row a parameter of a
// style goes by.
records_param_set :: proc(r:^Records,row:int,p:^Tree_Param,value:string,style:int,source:^Records,node:Tree_Node) {
    path:=serial.text_field(p.node[:])
    group:=doc_param_group(p.field)
    target:^Tree_Node
    if path=="" {
        target=&r.nodes[row]
        r.nodes[row].component_fields+={group}
    } else {
        at:=records_override(r,row,path,{})
        if group not_in r.overrides[at].fields {records_override_field(r,at,group,true,source,node)}
        target=&r.overrides[at].values
    }
    #partial switch p.field {
    case .Text:
        records_text_set(r,&target.text,value)
    case .Style:
        target.style=u16(style)
    case:
        records_text_set(r,doc_param_slot(target,p.field),value)
    }
}

// The row of the node that holds what a use holds; -1: none.
records_slot_row :: proc(r:^Records) -> int {
    for &n,i in r.nodes {if .Slot in n.flags {return i}}
    return -1
}

// The override of node (its name in its widget) of an instance: the one it
// has, or one made with values.
records_override :: proc(r:^Records,instance:int,node:string,values:Tree_Node) -> int {
    for &o,i in r.overrides {
        if int(o.instance)==instance && serial.text_field(o.node[:])==node {return i}
    }
    o:=Tree_Override{instance=u32(instance),values=values}
    tree_text_set(o.node[:],node)
    append(&r.overrides,o)
    return len(r.overrides)-1
}

// Turns a field of an override on or off. On, it takes the values the node
// of the widget has (node, whose rows are of source), so it changes nothing
// until one of them changes.
records_override_field :: proc(r:^Records,override:int,field:Node_Field,on:bool,source:^Records,node:Tree_Node) {
    if override<0 || override>=len(r.overrides) {return}
    o:=&r.overrides[override]
    if !on || field in o.fields {
        if !on {o.fields-={field}}
        return
    }
    o.fields+={field}
    n:=node
    if source!=nil {
        m:=merge_begin(r,source)
        records_copy_strings(&r.text,source.text[:],&n)
        #partial switch field {
        case .Style: n.style=merge_style(&m,int(n.style))
        case .Layout:
            n.layout.tracks=merge_grid(&m,n.layout.tracks)
            n.layout.row_tracks=merge_grid(&m,n.layout.row_tracks)
        case .Image: n.image=merge_image(&m,n.image)
        case .Animations: n.anims=merge_set(&m,n.anims)
        }
    }
    tree_node_patch(&o.values,{field},&n)
}

// Copies of nodes of src in dst, with the rows of src they use: each table
// of src maps its rows to those of dst, plus one (0: none yet). A named
// style, an animation by its name, a font and a widget by their assets are
// those dst has when it has them, an own look one just like it; images and
// sets of animations are copied for each node, as nodes edit them in place.
Merge :: struct {
    dst,src:^Records,
    styles,anims,fonts,components:[]int,
    named:bool,  // the images of src with a name, which <img=...> shows, are in dst
    failed:bool, // a table of dst is full
}

merge_begin :: proc(dst,src:^Records) -> Merge {
    return {dst=dst,src=src,styles=make([]int,len(src.styles),context.temp_allocator),anims=make([]int,len(src.anims),context.temp_allocator),
        fonts=make([]int,len(src.fonts),context.temp_allocator),components=make([]int,len(src.components),context.temp_allocator)}
}

merge_font :: proc(m:^Merge,font:u8) -> u8 {
    if int(font)<FONT_TREE {return font}
    row:=int(font)-FONT_TREE
    if row>=len(m.src.fonts) {return FONT_REGULAR}
    if m.fonts[row]==0 {
        to:=-1
        for f,i in m.dst.fonts {if f.font==m.src.fonts[row].font {to=i;break}}
        if to<0 {
            append(&m.dst.fonts,m.src.fonts[row])
            to=len(m.dst.fonts)-1
        }
        m.fonts[row]=to+1
    }
    at:=FONT_TREE+m.fonts[row]-1
    if at>int(max(u8)) {m.failed=true;return FONT_REGULAR}
    return u8(at)
}

merge_style :: proc(m:^Merge,row:int) -> u16 {
    src,dst:=m.src,m.dst
    if row<0 || row>=len(src.styles) {return 0}
    if m.styles[row]>0 {return u16(m.styles[row]-1)}
    style:=src.styles[row]
    style.text.font=merge_font(m,style.text.font)
    variants:=records_style_variants(src,row)
    for &v in variants {v.patch.values.text.font=merge_font(m,v.patch.values.text.font)}
    info:=src.style_infos[row] if row<len(src.style_infos) else {}
    info.defaults={} // which styles its new nodes take is said by the file pasted into
    // The style an override extends comes with it, under its name.
    base:=records_style_base(src,row)
    if base>=0 {merge_style(m,base)}
    named:=records_style_named(src,row)
    to:=-1
    // An override is of its node alone; a named style is the one of that name, an own look one alike.
    if base<0 {
        for i in 0..<len(dst.styles) {
            if records_style_named(dst,i)!=named || records_style_base(dst,i)>=0 {continue}
            if named {
                if dst.style_infos[i].family==info.family && serial.text_field(dst.style_infos[i].name[:])==serial.text_field(info.name[:]) {to=i;break}
            } else if records_same(&dst.styles[i],&style) && variants_same(records_style_variants(dst,i),variants) {to=i;break}
        }
    }
    if to<0 {to=records_style_add(dst,style,variants,info)}
    if to<0 {m.failed=true;return 0}
    m.styles[row]=to+1
    return u16(to)
}

// Whether two styles have the same rules.
variants_same :: proc(a,b:[]Tree_Style_Variant) -> bool {
    if len(a)!=len(b) {return false}
    for i in 0..<len(a) {
        x,y:=a[i],b[i]
        x.style,y.style=0,0
        if !records_same(&x,&y) {return false}
    }
    return true
}

merge_image :: proc(m:^Merge,image:u16) -> u16 {
    if image==0 || int(image)>len(m.src.images) {return 0}
    if len(m.dst.images)>=int(max(u16)) {m.failed=true;return 0}
    append(&m.dst.images,m.src.images[image-1])
    return u16(len(m.dst.images))
}

merge_set :: proc(m:^Merge,anims:u16) -> u16 {
    if anims==0 || int(anims)>len(m.src.anim_sets) {return 0}
    if len(m.dst.anim_sets)>=int(max(u16)) {m.failed=true;return 0}
    set:=m.src.anim_sets[anims-1]
    for &played in (^[size_of(Anim_Set)/size_of(Anim)]Anim)(&set) {played=merge_anim(m,played)}
    append(&m.dst.anim_sets,set)
    return u16(len(m.dst.anim_sets))
}

merge_anim :: proc(m:^Merge,played:Anim) -> Anim {
    src,dst:=m.src,m.dst
    row:=int(played)-1
    if row<0 || row>=len(src.anims) {return 0}
    if m.anims[row]>0 {return Anim(m.anims[row])}
    anim:=src.anims[row]
    to:=-1
    if name:=serial.text_field(anim.name[:]);name!="" {
        for &other,i in dst.anims {if serial.text_field(other.name[:])==name {to=i;break}}
    }
    if to<0 {
        switch anim.kind {
        case .Clip:
            if u64(anim.first)+u64(anim.count)>u64(len(src.tracks)) {return 0}
            first:=len(dst.tracks)
            for t in src.tracks[anim.first:][:anim.count] {
                if u64(t.first_key)+u64(t.key_count)>u64(len(src.keys)) {return 0}
                track:=t
                track.first_key=u32(len(dst.keys))
                append(&dst.keys,..src.keys[t.first_key:][:t.key_count])
                append(&dst.tracks,track)
            }
            anim.first=u32(first)
        case .Sequence,.Parallel:
            if u64(anim.first)+u64(anim.count)>u64(len(src.parts)) {return 0}
            // What a group plays comes before it.
            parts:=make([]Anim,anim.count,context.temp_allocator)
            for part,i in src.parts[anim.first:][:anim.count] {parts[i]=merge_anim(m,part)}
            anim.first=u32(len(dst.parts))
            append(&dst.parts,..parts)
        }
        if len(dst.anims)>=int(max(u16))-1 {m.failed=true;return 0}
        append(&dst.anims,anim)
        to=len(dst.anims)-1
    }
    m.anims[row]=to+1
    return Anim(to+1)
}

merge_grid :: proc(m:^Merge,tracks:u16) -> u16 {
    if tracks==0 || int(tracks)>len(m.src.grid_tracks) {return 0}
    grid:=m.src.grid_tracks[tracks-1]
    for &other,i in m.dst.grid_tracks {if records_same(&other,&grid) {return u16(i+1)}}
    if len(m.dst.grid_tracks)>=int(max(u16)) {m.failed=true;return 0}
    append(&m.dst.grid_tracks,grid)
    return u16(len(m.dst.grid_tracks))
}

@(private="file")
Collect :: struct {styles,images,sets,grids:[]int} // by row: kept, then its new row plus one; 0: it goes

@(private="file")
collect_mark :: proc(c:^Collect,n:^Tree_Node,fields:Node_Fields) {
    mark :: proc(keep:[]int,row:int) {if row>=0 && row<len(keep) {keep[row]=1}}
    if .Style in fields {mark(c.styles,int(n.style))}
    if .Image in fields {mark(c.images,int(n.image)-1)}
    if .Animations in fields {mark(c.sets,int(n.anims)-1)}
    if .Layout in fields {mark(c.grids,int(n.layout.tracks)-1)}
    if .Layout in fields {mark(c.grids,int(n.layout.row_tracks)-1)}
}

@(private="file")
collect_move :: proc(c:^Collect,n:^Tree_Node) {
    at :: proc(keep:[]int,row:int) -> int {return keep[row] if row>=0 && row<len(keep) else 0}
    n.style=u16(max(at(c.styles,int(n.style))-1,0))
    n.image=u16(at(c.images,int(n.image)-1))
    n.anims=u16(at(c.sets,int(n.anims)-1))
    n.layout.tracks=u16(at(c.grids,int(n.layout.tracks)-1))
    n.layout.row_tracks=u16(at(c.grids,int(n.layout.row_tracks)-1))
}

// The rows kept, numbered; the others go.
@(private="file")
collect_compact :: proc(list:^[dynamic]$T,keep:[]int) {
    next:=0
    for &k,i in keep {
        if k==0 {continue}
        list[next]=list[i]
        next+=1
        k=next
    }
    resize(list,next)
}

// Takes away the rows nothing uses, and what refers to the rows after them
// follows: own looks and overrides of styles no node or override takes (named styles and row 0 stay), images (one with a name stays, for
// <img=...>), sets of animations and tracks of grids.
records_collect :: proc(r:^Records) {
    c:=Collect{styles=make([]int,len(r.styles),context.temp_allocator),images=make([]int,len(r.images),context.temp_allocator),sets=make([]int,len(r.anim_sets),context.temp_allocator),
        grids=make([]int,len(r.grid_tracks),context.temp_allocator)}
    every:=~Node_Fields{}
    for &n in r.nodes {collect_mark(&c,&n,every)}
    for &o in r.overrides {collect_mark(&c,&o.values,o.fields)}
    if len(c.styles)>0 {c.styles[0]=1}
    for i in 0..<len(r.styles) {if records_style_named(r,i) {c.styles[i]=1}}
    for &image,i in r.images {if image.name[0]!=0 {c.images[i]=1}}
    for i:=len(r.variants)-1;i>=0;i-=1 {
        if int(r.variants[i].style)>=len(c.styles) || c.styles[r.variants[i].style]==0 {ordered_remove(&r.variants,i)}
    }
    for i:=len(r.token_uses)-1;i>=0;i-=1 {
        if int(r.token_uses[i].style)>=len(c.styles) || c.styles[r.token_uses[i].style]==0 {ordered_remove(&r.token_uses,i)}
    }
    collect_compact(&r.styles,c.styles)
    collect_compact(&r.style_infos,c.styles)
    collect_compact(&r.images,c.images)
    collect_compact(&r.anim_sets,c.sets)
    collect_compact(&r.grid_tracks,c.grids)
    for &v in r.variants {v.style=u16(c.styles[v.style]-1)}
    for &u in r.token_uses {u.style=u16(c.styles[u.style]-1)}
    for &n in r.nodes {collect_move(&c,&n)}
    for &o in r.overrides {collect_move(&c,&o.values)}
}

// How many nodes of the file and the overrides of its
// instances name a row of grid_tracks.
records_grid_tracks_users :: proc(r:^Records,row:int) -> (users:int) {
    for &n in r.nodes {users+=int(int(n.layout.tracks)==row+1)+int(int(n.layout.row_tracks)==row+1)}
    for &o in r.overrides {users+=int(.Layout in o.fields && (int(o.values.layout.tracks)==row+1 || int(o.values.layout.row_tracks)==row+1))}
    return
}

// The row of grid_tracks a Grid node changes: its own, made the first time
// with one Grow column for each of its columns, or a copy of the one it
// shares. -1 when there is no room.
records_grid_tracks :: proc(r:^Records,node:^Tree_Node,rows:=false) -> int {
    ref:=&node.layout.row_tracks if rows else &node.layout.tracks
    at:=int(ref^)-1
    if at>=0 && at<len(r.grid_tracks) && records_grid_tracks_users(r,at)<=1 {return at}
    if len(r.grid_tracks)>=int(max(u16)) {return -1}
    tracks:Grid_Tracks
    if at>=0 && at<len(r.grid_tracks) {
        tracks=r.grid_tracks[at]
    } else if rows {
        tracks.count=1
        tracks.columns[0]=FIT
    } else {
        tracks.count=u8(clamp(int(node.layout.columns),1,GRID_TRACKS))
        for &column in tracks.columns[:tracks.count] {column=GROW}
    }
    if _,err:=append(&r.grid_tracks,tracks);err!=nil {return -1}
    ref^=u16(len(r.grid_tracks))
    return len(r.grid_tracks)-1
}

// The node goes back to columns of the same width; the row it named goes
// when nothing else names it, and the rows after it move up.
records_grid_tracks_drop :: proc(r:^Records,node:^Tree_Node,rows:=false) {
    ref:=&node.layout.row_tracks if rows else &node.layout.tracks
    at:=int(ref^)-1
    ref^=0
    if at<0 || at>=len(r.grid_tracks) || records_grid_tracks_users(r,at)>0 {return}
    ordered_remove(&r.grid_tracks,at)
    shift :: proc(tracks:^u16,at:int) {if int(tracks^)>at+1 {tracks^-=1}}
    for &n in r.nodes {shift(&n.layout.tracks,at);shift(&n.layout.row_tracks,at)}
    for &o in r.overrides {shift(&o.values.layout.tracks,at);shift(&o.values.layout.row_tracks,at)}
}

// Removes the part-th part of a group.
records_part_remove :: proc(r:^Records,anim,part:int) {
    if anim<0 || anim>=len(r.anims) || r.anims[anim].kind==.Clip {return}
    a:=&r.anims[anim]
    if part<0 || part>=int(a.count) {return}
    at:=int(a.first)+part
    ordered_remove(&r.parts,at)
    for &other,i in r.anims {
        if i!=anim && other.kind!=.Clip && int(other.first)>at {other.first-=1}
    }
    a.count-=1
}

// Removes an animation of the file with its tracks and keys, or its parts:
// the groups that played it and the sets that named it lose it, and the
// animations after it move up a row.
records_anim_remove :: proc(r:^Records,anim:int) {
    if anim<0 || anim>=len(r.anims) {return}
    a:=r.anims[anim]
    if a.kind==.Clip {
        records_anim_contents_drop(r,anim)
    } else {
        for part:=int(a.count)-1;part>=0;part-=1 {records_part_remove(r,anim,part)}
    }
    // Groups that play it lose it.
    played:=Anim(anim+1)
    for &other,i in r.anims {
        if i==anim || other.kind==.Clip {continue}
        for part:=int(other.count)-1;part>=0;part-=1 {
            if r.parts[int(other.first)+part]==played {records_part_remove(r,i,part)}
        }
    }
    ordered_remove(&r.anims,anim)
    for &part in r.parts {if part>played {part-=1}}
    fix :: proc(value:^Anim,played:Anim) {
        if value^==played {value^=0} else if value^>played {value^-=1}
    }
    for &set in r.anim_sets {
        fix(&set.shown,played);fix(&set.hidden,played);fix(&set.clicked,played)
    }
}

// Takes away the tracks and keys of an animation, or its parts: the row stays
// for the events that play it, with nothing in it.
records_anim_contents_drop :: proc(r:^Records,anim:int) {
    if anim<0 || anim>=len(r.anims) {return}
    a:=r.anims[anim]
    if a.kind==.Clip {
        for t:=int(a.first+a.count)-1;t>=int(a.first);t-=1 {
            track:=r.tracks[t]
            records_keys_remove(r,int(track.first_key),int(track.key_count))
        }
        remove_range(&r.tracks,int(a.first),int(a.first+a.count))
        for &other,i in r.anims {
            if i!=anim && other.kind==.Clip && other.first>=a.first+a.count {other.first-=a.count}
        }
    } else {
        for part:=int(a.count)-1;part>=0;part-=1 {records_part_remove(r,anim,part)}
    }
    r.anims[anim].first,r.anims[anim].count=0,0
}

// The node of the file called name; nil: none.
records_node_named :: proc(r:^Records,name:string) -> ^Tree_Node {
    if name=="" {return nil}
    for &n in r.nodes {if serial.text_field(n.name[:])==name {return &n}}
    return nil
}

// Why a parameter cannot have the name its row has; empty: it can.
records_param_valid_name :: proc(r:^Records,row:int) -> string {
    p:=&r.params[row]
    name:=serial.text_field(p.name[:])
    if name=="" || name=="children" {return "A parameter needs a name of its own"}
    reserved:=DOCUMENT_NODE_KEYS
    _,is_node:=doc_instance_field(name)
    if slice.contains(reserved[:],name) || is_node {return "A node has a key of that name"}
    for &other,i in r.params {if i!=row && other.name==p.name {return "The widget has a parameter of that name"}}
    return ""
}

// Only infer the primary input. An explicit node.field selects any other one.
records_param_default :: proc(n:^Tree_Node) -> (Tree_Param_Field,bool) {
    if n==nil {return .Text,false}
    #partial switch n.kind {
    case .Text,.Rich_Text,.Button: return .Text,true
    case .Field: return .Bind_Text,true
    case .Checkbox,.Number,.Slider,.Progress,.Selector,.Dropdown,.Radio: return .Bind_Value,true
    case .Image: return .Bind_Image,true
    case .List: return .Bind_Items,true
    }
    return .Text,false
}
