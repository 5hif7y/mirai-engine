package author

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:time"
import "mirai:asset"
import "mirai:host/uitree"
import std_anim "mirai:std/anim"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:ui"

// The records of the .ui of the document, as the document edits them, the
// tables of the file. Adding, moving or removing nodes keeps them in
// pre-order and fixes the rows that refer to them.

// What both routes of an edit write, the API and the visual editor: records
// settled against the widgets they use and made the bytes of their file.
records_commit :: proc(a:Assets,id:base.Asset_Id,r:^ui.Records,imports:[]ui.Tree_Data) -> (bytes:[]u8,error:asset.Error) {
    ui.records_settle(r,imports)
    uitree.validate(ui.records_data(r),imports,context.temp_allocator) or_return
    libs:=make([]ui.Doc_Lib,len(imports),context.temp_allocator)
    for linked,i in imports {libs[i]={id=r.components[i].widget,linked=linked}}
    out:serial.Writer
    serial.writer_init(&out,0,context.temp_allocator)
    document_write(&out,a.types,r,-1,libs,a,id=id)
    if out.overflow!=0 {return nil,.Out_Of_Memory}
    text:=serial.json_pretty(string(serial.writer_bytes(&out)),context.temp_allocator)
    if text=="" {return nil,.Out_Of_Memory}
    return transmute([]u8)strings.concatenate({text,"\n"},context.temp_allocator),.None
}

// Levels of containers above a row.
records_depth :: proc(nodes:[]ui.Tree_Node,row:int) -> int {
    depth:=0
    for parent:=nodes[row].parent;parent>=0;parent=nodes[parent].parent {depth+=1}
    return depth
}

// Copies a node and what it holds right after it, with the overrides of its
// instances and an image and animations of its own; returns the copy.
records_duplicate :: proc(r:^ui.Records,row:int) -> int {
    list:=&r.nodes
    if row<0 || row>=len(list) {return -1}
    count:=ui.records_subtree(list[:],row)+1
    at,parent:=row+count,int(list[row].parent)
    block:=records_block(r,row)
    if !records_block_put(r,block,at,parent) {return -1}
    for i in at..<at+count {
        if name:=serial.text_field(list[i].name[:]);name!="" {records_name_unique(r,i,name)}
        ui.records_rows_own(r,&list[i],{.Image,.Animations})
    }
    for &o in r.overrides {if int(o.instance)>=at && int(o.instance)<at+count {ui.records_rows_own(r,&o.values,o.fields)}}
    return at
}

// Gives the node of a row the name its field has now, or that name with a
// number when another node has it, and points at it what named it by from:
// the focus and the ghost of the nodes and the parameters that go to it.
// Returns the name it has.
records_rename :: proc(r:^ui.Records,row:int,from:string) -> string {
    list:=&r.nodes
    if row<0 || row>=len(list) {return ""}
    from:=strings.clone(from,context.temp_allocator)
    records_name_free(r,row)
    name:=strings.clone(serial.text_field(list[row].name[:]),context.temp_allocator)
    if from=="" || from==name {return name}
    for &n in list {
        if ui.records_text(r,n.initial)==from {ui.records_text_set(r,&n.initial,name)}
        if ui.records_text(r,n.navigate)==from {ui.records_text_set(r,&n.navigate,name)}
        for &nav in n.nav {if ui.records_text(r,nav)==from {ui.records_text_set(r,&nav,name)}}
        if ui.records_text(r,n.ghost)==from {ui.records_text_set(r,&n.ghost,name)}
    }
    for &p in r.params {path_part_rename(p.node[:],0,from,name)}
    return name
}

// Renames the part of a path of names ("slot/icon") that starts at byte
// start when it is from; false when it is not, or the path would not fit.
path_part_rename :: proc(field:[]u8,start:int,from,to:string) -> bool {
    path:=serial.text_field(field)
    end:=start+len(from)
    if end>len(path) || path[start:end]!=from || end<len(path) && path[end]!='/' {return false}
    renamed:=strings.concatenate({path[:start],to,path[end:]},context.temp_allocator)
    if len(renamed)>=len(field) {return false}
    ui.tree_text_set(field,renamed)
    return true
}

// The row of the scope whose node differs between two reads of the file
// (an undo, a redo): the first node that changed, or that was added or
// removed there, or else one that takes a style, a variant or an image that
// changed; the node chosen when it takes it. -1: no node changed.
records_changed_row :: proc(before,after:^ui.Records,chosen:int) -> int {
    a,b:=before.nodes,after.nodes
    if len(b)==0 {return -1}
    for i in 0..<min(len(a),len(b)) {
        if !ui.records_same(&a[i],&b[i]) {return i}
    }
    if len(a)!=len(b) {return min(len(a),len(b)-1)}
    // A node that takes what changed: the one chosen first.
    taker :: proc(nodes:[]ui.Tree_Node,chosen:int,takes:proc(n:^ui.Tree_Node,row:int) -> bool,row:int) -> int {
        if chosen>=0 && chosen<len(nodes) && takes(&nodes[chosen],row) {return chosen}
        for &n,i in nodes {if takes(&n,row) {return i}}
        return -1
    }
    style :: proc(n:^ui.Tree_Node,row:int) -> bool {return int(n.style)==row}
    image :: proc(n:^ui.Tree_Node,row:int) -> bool {return int(n.image)==row+1}
    for i in 0..<min(len(before.styles),len(after.styles)) {
        if !ui.records_same(&before.styles[i],&after.styles[i]) {return taker(b[:],chosen,style,i)}
    }
    for i in 0..<min(len(before.variants),len(after.variants)) {
        if !ui.records_same(&before.variants[i],&after.variants[i]) {return taker(b[:],chosen,style,int(after.variants[i].style))}
    }
    for i in 0..<min(len(before.images),len(after.images)) {
        if !ui.records_same(&before.images[i],&after.images[i]) {return taker(b[:],chosen,image,i)}
    }
    return -1
}

// ---------------------------------------------------------------- styles

// A style is named, or is the override of a named style for the node that
// uses it until it is saved there (no name, with extends); the other styles
// show as their rows.

// What an override says after its row was edited: what differs from the
// style it extends and only that, so the rest follows that style. Its layout
// and blur are for the document to say. A rule equal to the style's goes: the
// style gives it.
records_override_own :: proc(r:^ui.Records,row:int) {
    base:=ui.records_style_base(r,row)
    if base<0 {return}
    info:=&r.style_infos[row]
    for key in ui.Style_Key {
        if key in ui.LAYOUT_KEYS || key==.Blur {continue}
        if ui.style_key_differs(&r.styles[row],&r.styles[base],key) {
            info.sets+={key}
        } else if key in info.sets {
            info.sets-={key}
            ui.records_token_use(r,row,"",{},key,"")
        }
    }
    for i:=len(r.variants)-1;i>=0;i-=1 {
        v:=&r.variants[i]
        if int(v.style)!=row {continue}
        from:^ui.Tree_Style_Variant
        for &other in r.variants {if int(other.style)==base && other.states==v.states && other.variant==v.variant {from=&other;break}}
        keys:=ui.style_fields_keys(v.patch.fields)
        own:ui.Style_Keys=keys
        if from!=nil {
            own={}
            given:=ui.style_fields_keys(from.patch.fields)
            for key in keys {if key not_in given || ui.style_key_differs(&v.patch.values,&from.patch.values,key) {own+={key}}}
            if own=={} {ordered_remove(&r.variants,i);continue}
        }
        v.own,v.inherited,v.extends=own,false,{}
    }
}

// Rules of a copy that stand on their own: nothing inherited, nothing that
// starts from another rule, every value they have.
records_rules_own :: proc(rules:[]ui.Tree_Style_Variant) {
    for &v in rules {v.own,v.inherited,v.extends={},false,{}}
}

// The override at row becomes a style that stands on its own: it gives what
// the style it extended gave it.
records_style_detach :: proc(r:^ui.Records,row:int) {
    info:=&r.style_infos[row]
    info.extends={}
    info.sets=info.layout_keys&ui.LAYOUT_KEYS+info.sets&{.Blur}
    for &v in r.variants {if int(v.style)==row {v.own,v.inherited,v.extends={},false,{}}}
}

// Renames a style and what extends it by that name.
records_style_rename :: proc(r:^ui.Records,row:int,name:string) {
    from:=strings.clone(serial.text_field(r.style_infos[row].name[:]),context.temp_allocator)
    for &info,i in r.style_infos {if i!=row && serial.text_field(info.extends[:])==from {ui.tree_text_set(info.extends[:],name)}}
    ui.tree_text_set(r.style_infos[row].name[:],name)
}

// A name for a new style that no other style has.
records_style_name_unique :: proc(r:^ui.Records) -> string {
    for n:=len(r.styles);;n+=1 {
        name:=fmt.tprintf("Style %d",n)
        taken:=false
        for &info in r.style_infos {taken|=serial.text_field(info.name[:])==name}
        if !taken {return name}
    }
}

// Saves the override row into the style it overrides: its values and
// variants become those of that style, the nodes that used it use that
// style, and it goes. Returns the row of that style; -1 when row overrides none.
records_style_save :: proc(r:^ui.Records,row:int) -> int {
    base:=ui.records_style_base(r,row)
    if base<0 {return -1}
    // The row has what it does not set from the style, with its rules.
    ui.tree_settle(r.styles[:],r.style_infos[:],&r.variants,r.tokens[:],r.token_uses[:])
    // What the override changes is the style's own, and no token gives it any more.
    if base<len(r.style_infos) {
        info,over:=&r.style_infos[base],r.style_infos[row]
        had:=ui.style_own_keys(info)
        for key in ui.Style_Key {
            if key in ui.LAYOUT_KEYS || key==.Blur || !ui.style_key_differs(&r.styles[base],&r.styles[row],key) {continue}
            info.sets+={key}
            if key not_in had || info.extends[0]==0 {ui.records_token_use(r,base,"",{},key,"")}
        }
        // Its layout and blur, which only a document gives an override.
        for key in over.sets&ui.LAYOUT_KEYS {
            ui.layout_key_copy(&info.layout,&over.layout,key)
            info.sets+={key}
        }
        if .Blur in over.sets {info.blur=over.blur;info.sets+={.Blur}}
    }
    r.styles[base]=r.styles[row]
    for i:=len(r.variants)-1;i>=0;i-=1 {
        if int(r.variants[i].style)==base {ordered_remove(&r.variants,i)}
    }
    // The rules take the place of those of the style, and say what they set themselves.
    for &v in r.variants {
        if int(v.style)!=row {continue}
        v.style=u16(base)
        v.own,v.inherited,v.extends={},false,{}
        name:=serial.text_field(v.variant[:])
        for i:=len(r.token_uses)-1;i>=0;i-=1 {
            u:=r.token_uses[i]
            if int(u.style)==base && u.states==v.states && serial.text_field(u.variant[:])==name {ordered_remove(&r.token_uses,i)}
        }
    }
    records_style_retarget(r,row,base)
    return ui.records_style_remove(r,row,base)
}

// Points what uses the style from at the style to.
records_style_retarget :: proc(r:^ui.Records,from,to:int) {
    for &n in r.nodes {if int(n.style)==from {n.style=u16(to)}}
    for &o in r.overrides {if int(o.values.style)==from {o.values.style=u16(to)}}
}

// Renames a variant of a style: its rules, and the variant the nodes and the
// overrides that take that style show.
records_variant_rename :: proc(r:^ui.Records,style:int,from,to:string) {
    from:=strings.clone(from,context.temp_allocator)
    for &v in r.variants {
        if int(v.style)==style && serial.text_field(v.variant[:])==from {ui.tree_text_set(v.variant[:],to)}
    }
    rename :: proc(r:^ui.Records,n:^ui.Tree_Node,style:int,from,to:string) {
        if int(n.style)==style && ui.records_text(r,n.variant)==from {ui.records_text_set(r,&n.variant,to)}
    }
    for &n in r.nodes {rename(r,&n,style,from,to)}
    for &o in r.overrides {if .Style in o.fields && .Variant in o.fields {rename(r,&o.values,style,from,to)}}
}

// What a property holds when nothing animates it.
property_default :: proc "contextless" (property:ui.Anim_Property) -> [4]f32 {
    switch property {
    case .Offset,.Rotation: return {}
    case .Scale:            return {1,1,0,0}
    case .Opacity:          return {1,0,0,0}
    case .Color:            return {1,1,1,1}
    case .Value,.Frame,.Reveal: return {}
    }
    return {}
}

// A clip of one track of a property from one value to another in duration
// seconds; returns its row.
records_clip :: proc(r:^ui.Records,name:string,property:ui.Anim_Property,from,to:[4]f32,duration:f32) -> int {
    first_key:=u32(len(r.keys))
    append(&r.keys,std_anim.Keyframe{time=0,value=from},std_anim.Keyframe{time=duration,value=to,ease=.Cubic_Out})
    append(&r.tracks,ui.Tree_Track{property=property,first_key=first_key,key_count=2})
    a:=ui.Tree_Anim{kind=.Clip,first=u32(len(r.tracks)-1),count=1}
    ui.tree_text_set(a.name[:],name)
    append(&r.anims,a)
    return len(r.anims)-1
}

// Adds a track to a clip, with one key; false when the clip has the most tracks.
records_track_add :: proc(r:^ui.Records,anim:int,property:ui.Anim_Property) -> bool {
    a:=&r.anims[anim]
    if a.kind!=.Clip || a.count>=ui.TREE_CLIP_TRACKS {return false}
    at:=int(a.first+a.count)
    key:=u32(len(r.keys))
    append(&r.keys,std_anim.Keyframe{value=property_default(property)})
    inject_at(&r.tracks,at,ui.Tree_Track{property=property,first_key=key,key_count=1})
    // Clips whose tracks come after it move by one.
    for &other,i in r.anims {
        if i!=anim && other.kind==.Clip && int(other.first)>=at {other.first+=1}
    }
    a.count+=1
    return true
}

// Removes a track of a clip with its keys; a clip keeps one.
records_track_remove :: proc(r:^ui.Records,anim,track:int) {
    a:=&r.anims[anim]
    if a.kind!=.Clip || track<0 || track>=int(a.count) || a.count<=1 {return}
    at:=int(a.first)+track
    t:=r.tracks[at]
    ui.records_keys_remove(r,int(t.first_key),int(t.key_count))
    ordered_remove(&r.tracks,at)
    for &other,i in r.anims {
        if i!=anim && other.kind==.Clip && int(other.first)>at {other.first-=1}
    }
    a.count-=1
}

// Adds a key to a track, a second after its last.
records_key_add :: proc(r:^ui.Records,track:int) {
    t:=&r.tracks[track]
    at:=int(t.first_key+t.key_count)
    key:=std_anim.Keyframe{}
    if t.key_count>0 {key=r.keys[at-1];key.time+=1}
    inject_at(&r.keys,at,key)
    for &other,i in r.tracks {
        if i!=track && int(other.first_key)>=at {other.first_key+=1}
    }
    t.key_count+=1
}

// Removes a key of a track; a track keeps one.
records_key_remove :: proc(r:^ui.Records,track,key:int) {
    t:=&r.tracks[track]
    if key<0 || key>=int(t.key_count) || t.key_count<=1 {return}
    ui.records_keys_remove(r,int(t.first_key)+key,1)
    t.key_count-=1
}

// ui.records_param_set with a style by its name, of the file or of a file it
// uses. False when that name does not resolve.
records_param_give :: proc(a:Assets,r:^ui.Records,row:int,p:^ui.Tree_Param,value:string,source:^ui.Records,node:ui.Tree_Node) -> bool {
    style:=0
    if p.field==.Style {
        args:=Tree_Args{assets=a}
        libs:=doc_libs(&args,r)
        args.libs=&libs
        style=ui.doc_style_row(&args,r,value)
        if style<0 {return false}
    }
    ui.records_param_set(r,row,p,value,style,source,node)
    return true
}

// The overrides of an instance of the tree, by row.
records_overrides :: proc(r:^ui.Records,instance:int,allocator:=context.temp_allocator) -> []int {
    rows:=make([dynamic]int,allocator)
    for o,i in r.overrides {if int(o.instance)==instance {append(&rows,i)}}
    return rows[:]
}

// ---------------------------------------------------------------- blocks

// What Copy took: a node of the tree and what it holds as records of their
// own, with only the rows they use and their texts, so that they paste into
// any .ui; source is the .ui they come from.
Clip_Nodes :: struct {
    records:ui.Records,
    source:base.Asset_Id,
}

clip_destroy :: proc(clip:^Clip_Nodes) {
    ui.records_destroy(&clip.records)
    clip^={}
}

// Copies a node of the tree and what it holds into clip, in allocator.
records_copy :: proc(r:^ui.Records,row:int,clip:^Clip_Nodes,allocator:=context.allocator) {
    if row<0 || row>=len(r.nodes) {return}
    clip_destroy(clip)
    records_extract(r,row,&clip.records,allocator)
}

// Puts a copy of what clip holds inside the row chosen when it holds nodes,
// after it otherwise, or last at the root (-1), with copies of the rows of
// its file it uses: a named style, an animation by its name, a font and a
// widget are those of r when it has them. Returns the copy; -1 when there is
// nothing to paste or no room there.
records_paste :: proc(r:^ui.Records,row:int,clip:^Clip_Nodes) -> int {
    pasted:=records_paste_rows(r,row,clip)
    return pasted[0] if len(pasted)>0 else -1
}

// The records of a .ui made of a Box of the tree and what it holds, in
// allocator: only the rows they use, with texts of their own. False for a
// node of another kind.
records_widget_data :: proc(r:^ui.Records,row:int,out:^ui.Records,allocator:runtime.Allocator) -> bool {
    if row<0 || row>=len(r.nodes) || r.nodes[row].kind!=.Box || !records_extract(r,row,out,allocator) {return false}
    // The root of a widget lays out where its instance puts it.
    out.nodes[0].float={}
    records_widget_params(out)
    return true
}

// A node of the tree and what it holds as records of their own.
records_extract :: proc(r:^ui.Records,row:int,out:^ui.Records,allocator:runtime.Allocator) -> bool {
    style:=[1]ui.Node_Style{r.styles[0]}
    if !ui.records_load(out,{styles=style[:]},allocator) {return false}
    block:=records_block(r,row)
    m:=ui.merge_begin(out,r)
    if merge_put(&m,block.nodes[:],block.overrides[:],0,-1)<0 {
        ui.records_destroy(out)
        return false
    }
    return true
}

// ---------------------------------------------------------------- merge

// Puts copies of nodes of src (a subtree: parents relative to it, the first
// a root) and the overrides of their instances (relative to it too) at row
// at of the tree of dst inside parent. Returns at; -1 when dst is full.
merge_put :: proc(m:^ui.Merge,nodes:[]ui.Tree_Node,overrides:[]ui.Tree_Override,at,parent:int) -> int {
    copied:=make([]ui.Tree_Node,len(nodes),context.temp_allocator)
    for n,i in nodes {
        copied[i]=n
        merge_node(m,&copied[i])
    }
    if m.failed || !records_put(m.dst,at,parent,copied) {return -1}
    for o in overrides {
        moved:=o
        merge_override(m,&moved)
        moved.instance+=u32(at)
        append(&m.dst.overrides,moved)
    }
    return at
}

merge_node :: proc(m:^ui.Merge,n:^ui.Tree_Node) {
    ui.records_copy_strings(&m.dst.text,m.src.text[:],n)
    n.style=ui.merge_style(m,int(n.style))
    n.image=ui.merge_image(m,n.image)
    n.anims=ui.merge_set(m,n.anims)
    n.component=merge_component(m,n.component)
    n.layout.tracks=ui.merge_grid(m,n.layout.tracks)
    n.layout.row_tracks=ui.merge_grid(m,n.layout.row_tracks)
    if n.kind!=.Rich_Text || m.named {return}
    m.named=true
    for &image in m.src.images {
        name:=serial.text_field(image.name[:])
        if name=="" {continue}
        found:=false
        for &other in m.dst.images {found|=serial.text_field(other.name[:])==name}
        if !found {append(&m.dst.images,image)}
    }
}

// The values of an override, those of the fields it sets: the rows of the
// others name nothing.
merge_override :: proc(m:^ui.Merge,o:^ui.Tree_Override) {
    v:=&o.values
    ui.records_copy_strings(&m.dst.text,m.src.text[:],v)
    v.style=ui.merge_style(m,int(v.style)) if .Style in o.fields else 0
    v.image=ui.merge_image(m,v.image) if .Image in o.fields else 0
    v.anims=ui.merge_set(m,v.anims) if .Animations in o.fields else 0
    v.layout.tracks=ui.merge_grid(m,v.layout.tracks) if .Layout in o.fields else 0
    v.layout.row_tracks=ui.merge_grid(m,v.layout.row_tracks) if .Layout in o.fields else 0
    v.component=0
}

merge_component :: proc(m:^ui.Merge,component:u16) -> u16 {
    src,dst:=m.src,m.dst
    row:=int(component)-1
    if row<0 || row>=len(src.components) {return 0}
    if m.components[row]>0 {return u16(m.components[row])}
    if len(dst.components)>=int(max(u16))-1 {m.failed=true;return 0}
    c:=&src.components[row]
    m.components[row]=ui.records_use_row(dst,c.widget,serial.text_field(c.name[:]))+1
    return u16(m.components[row])
}

// ---------------------------------------------------------------- garbage

// The rows the instances of the overrides follow when rows from at move by
// count (count negative: they went away).
records_shift :: proc(r:^ui.Records,at,count:int) {
    for i:=len(r.overrides)-1;i>=0;i-=1 {
        o:=&r.overrides[i]
        switch {
        case count<0 && int(o.instance)>=at && int(o.instance)<at-count: ordered_remove(&r.overrides,i)
        case int(o.instance)>=at:                                         o.instance=u32(int(o.instance)+count)
        }
    }
}

// Inserts copies of nodes (a subtree, parents relative to it, the first a
// root) at row at inside parent, and fixes the rows after them.
records_put :: proc(r:^ui.Records,at,parent:int,subtree:[]ui.Tree_Node) -> bool {
    if len(subtree)==0 {return false}
    if _,error:=inject_at(&r.nodes,at,..subtree);error!=nil {return false}
    count:=len(subtree)
    for &n in r.nodes[at+count:] {if int(n.parent)>=at {n.parent+=i32(count)}}
    for &n,i in r.nodes[at:at+count] {
        n.parent=i32(parent) if i==0 else n.parent+i32(at)
    }
    records_shift(r,at,count)
    return true
}

// The text a node of a kind has as Add makes it.
node_default_text :: proc(kind:ui.Node_Kind) -> string {
    #partial switch kind {
    case .Text,.Rich_Text:    return "Text"
    case .Button:             return "Button"
    case .Selector,.Dropdown: return "Low|Medium|High"
    }
    return ""
}

// Adds a node of a kind as the last one inside parent (-1: the last root) and
// returns its row; -1 when parent holds nothing or there is no memory.
records_insert :: proc(r:^ui.Records,parent:int,kind:ui.Node_Kind) -> int {
    list:=&r.nodes
    if parent<-1 || parent>=len(list) || kind==.Component {return -1}
    if parent>=0 && !ui.node_kind_holds(list[parent].kind) && list[parent].kind!=.Component {return -1}
    // A List holds one node.
    if parent>=0 && list[parent].kind==.List && ui.records_subtree(list[:],parent)>0 {return -1}
    at:=len(list) if parent<0 else parent+ui.records_subtree(list[:],parent)+1
    node:=ui.node_default(kind)
    if kind==.Prompt {ui.records_text_set(r,&node.action,"jump")}
    ui.records_text_set(r,&node.text,node_default_text(kind))
    if kind==.Box && parent<0 {node.float={to=.Safe,anchor=.Center,pivot=.Center}}
    node.style=ui.records_kind_look(r,kind)
    nodes:=[1]ui.Tree_Node{node}
    if !records_put(r,at,parent,nodes[:]) {return -1}
    names:=KIND_NAMES
    records_name_unique(r,at,names[kind])
    return at
}

// Adds a use of the widget of a .ui as the last node inside parent, called
// name; the component that names the file, called as it, is made the first
// time.
records_widget :: proc(r:^ui.Records,parent:int,widget:base.Asset_Id,name,file:string) -> int {
    list:=&r.nodes
    if widget=={} || parent<-1 || parent>=len(list) {return -1}
    if parent>=0 && !ui.node_kind_holds(list[parent].kind) && list[parent].kind!=.Component {return -1}
    component:=ui.records_use_row(r,widget,file)
    at:=len(list) if parent<0 else parent+ui.records_subtree(list[:],parent)+1
    node:=ui.Tree_Node{kind=.Component,parent=-1,component=u16(component+1)}
    ui.tree_text_set(node.name[:],name)
    nodes:=[1]ui.Tree_Node{node}
    if !records_put(r,at,parent,nodes[:]) {return -1}
    records_name_free(r,at)
    return at
}

// Takes a node and what it holds out of the rows of its scope.
records_remove :: proc(r:^ui.Records,row:int) {
    if row<0 || row>=len(r.nodes) {return}
    count:=ui.records_subtree(r.nodes[:],row)+1
    end:=row+count
    remove_range(&r.nodes,row,end)
    for &n in r.nodes[row:] {if int(n.parent)>=end {n.parent-=i32(count)}}
    records_shift(r,row,-count)
}

// Removes a node and what it holds; the focus and
// the ghost of the other nodes that named them name nothing.
records_delete :: proc(r:^ui.Records,row:int) {
    list:=&r.nodes
    if row<0 || row>=len(list) {return}
    names:=make([dynamic]string,context.temp_allocator)
    for &n in list[row:row+ui.records_subtree(list[:],row)+1] {
        if name:=serial.text_field(n.name[:]);name!="" {append(&names,strings.clone(name,context.temp_allocator))}
    }
    records_remove(r,row)
    for &n in list {
        for &nav in n.nav {if slice.contains(names[:],ui.records_text(r,nav)) {nav={}}}
        if slice.contains(names[:],ui.records_text(r,n.ghost)) {n.ghost={}}
    }
}

KIND_NAMES :: [ui.Node_Kind]string{.Box="box",.Text="text",.Image="image",.Progress="progress",.Button="button",.Checkbox="checkbox",.Spacer="spacer",.Component="component",
    .Scroll="scroll",.Switcher="switcher",.List="list",.Prompt="prompt",.Slider="slider",.Field="field",.Selector="selector",.Dropdown="dropdown",.Radio="radio",
    .Tooltip="tooltip",.Rich_Text="rich_text",.View="view",.Action_Bar="action_bar",.Number="number",.Popup="popup",.Modal="modal",
    .Context_Menu="context_menu",.Radial="radial",.Particles="particles",.Draw="draw"}

// Names a node after base_name and the first number no other node of its scope uses.
records_name_unique :: proc(r:^ui.Records,row:int,base_name:string) {
    list:=&r.nodes
    buffer:[ui.TREE_NAME_CAPACITY]u8
    for n in 1..<len(list)+2 {
        name:=serial_name(buffer[:],base_name,n)
        if !records_name_taken(list[:],row,name) {ui.tree_text_set(list[row].name[:],name);return}
    }
}

// Whether a node other than row has name.
records_name_taken :: proc(nodes:[]ui.Tree_Node,row:int,name:string) -> bool {
    for &other,i in nodes {if i!=row && serial.text_field(other.name[:])==name {return true}}
    return false
}

// Keeps the name of a node when no other node of its scope has it; gives it a
// number otherwise.
records_name_free :: proc(r:^ui.Records,row:int) {
    list:=&r.nodes
    if name:=serial.text_field(list[row].name[:]);name!="" && records_name_taken(list[:],row,name) {records_name_unique(r,row,name)}
}

serial_name :: proc(buffer:[]u8,base_name:string,n:int) -> string {
    at:=copy(buffer,base_name)
    // The digits a name ends in are replaced by the number.
    for at>0 && buffer[at-1]>='0' && buffer[at-1]<='9' {at-=1}
    digits:[20]u8
    count:=0
    for value:=n;value>0 || count==0;value/=10 {digits[count]=u8('0'+value%10);count+=1}
    for i:=count-1;i>=0 && at<len(buffer)-1;i-=1 {buffer[at]=digits[i];at+=1}
    return string(buffer[:at])
}

// The name a style shows: its own, or its row.
records_style_name :: proc(r:^ui.Records,row:int) -> string {
    if row>=0 && row<len(r.style_infos) {
        if name:=serial.text_field(r.style_infos[row].name[:]);name!="" {return name}
    }
    return fmt.tprintf("Style %d",row)
}

// A node and what it holds, copied: parents relative to the first, the
// overrides of its instances relative to it too, with the rows of r.
Block :: struct {
    nodes:[dynamic]ui.Tree_Node,
    overrides:[dynamic]ui.Tree_Override,
}

// The subtree of a row of a scope, with the overrides of its instances.
records_block :: proc(r:^ui.Records,row:int) -> (block:Block) {
    list:=&r.nodes
    block.nodes=make([dynamic]ui.Tree_Node,context.temp_allocator)
    block.overrides=make([dynamic]ui.Tree_Override,context.temp_allocator)
    count:=ui.records_subtree(list[:],row)+1
    for n,i in list[row:row+count] {
        moved:=n
        moved.parent=-1 if i==0 else n.parent-i32(row)
        append(&block.nodes,moved)
    }
    for o in r.overrides {
        if int(o.instance)<row || int(o.instance)>=row+count {continue}
        moved:=o
        moved.instance=u32(int(o.instance)-row)
        append(&block.overrides,moved)
    }
    return
}

// Puts a block at row at of a scope inside parent, with its overrides.
records_block_put :: proc(r:^ui.Records,block:Block,at,parent:int) -> bool {
    if !records_put(r,at,parent,block.nodes[:]) {return false}
    for o in block.overrides {
        moved:=o
        moved.instance=u32(int(o.instance)+at)
        append(&r.overrides,moved)
    }
    return true
}

// Whether parent (-1: the root) may take one more node.
records_takes :: proc(nodes:[]ui.Tree_Node,parent:int) -> bool {
    if parent<0 || nodes[parent].kind==.Component {return true}
    if !ui.node_kind_holds(nodes[parent].kind) {return false}
    return nodes[parent].kind!=.List || ui.records_subtree(nodes,parent)==0
}

// Moves a node of the tree and what it holds inside parent (-1: a root),
// before the node at row before, or last when before is -1, with its
// overrides. Returns where it went; -1 when it cannot: into
// itself or into what takes no other node.
records_place :: proc(r:^ui.Records,row,parent,before:int) -> int {
    list:=r.nodes[:]
    if row<0 || row>=len(list) || parent>=len(list) || before>=len(list) {return -1}
    count:=ui.records_subtree(list,row)+1
    inside :: proc(at,row,count:int) -> bool {return at>=row && at<row+count}
    if parent>=0 && inside(parent,row,count) || before>=0 && inside(before,row,count) {return -1}
    if int(list[row].parent)!=parent && !records_takes(list,parent) {return -1}
    block:=records_block(r,row)
    records_remove(r,row)
    after :: proc(at,row,count:int) -> int {return at-count if at>row else at}
    parent,before:=after(parent,row,count) if parent>=0 else -1,after(before,row,count) if before>=0 else -1
    at:=before
    if at<0 {at=len(r.nodes) if parent<0 else parent+ui.records_subtree(r.nodes[:],parent)+1}
    if !records_block_put(r,block,at,parent) {return -1}
    return at
}
