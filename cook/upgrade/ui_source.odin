package upgrade

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "mirai:asset"
import ui_cook "mirai:cook/uitree"
import "mirai:host/uitree"
import "mirai:std/base"
import "base:runtime"
import anim "mirai:std/anim"
import "mirai:std/serial"
import "mirai:ui"

@(private)
UI_Strings_17 :: struct {
    bind_text,bind_format,bind_value,bind_visible,bind_selected,bind_disabled:[128]u8,
    bind_items,bind_key,bind_image,bind_tint,bind_variant,data:[128]u8,
    variant,choice_name,initial,navigate,tag,accepts,ghost,draw,action:[64]u8,
    choice:u16,choice_bool:bool,
    nav:[4][64]u8,
    fields:[4]struct {name:[32]u8,path:[128]u8},
}

@(private)
UI_Override_17 :: struct {values:UI_Strings_17}

@(private)
UI_Param_17 :: struct {
    name,node:[64]u8,
    field:enum u8 {Text,Style,Data,Bind_Text,Bind_Value,Bind_Visible,Bind_Selected,Bind_Disabled,
        Bind_Items,Bind_Key,Bind_Image,Bind_Tint,Bind_Variant,Variant,Action,Tag,Accepts,Bind_Format},
    param:[64]u8,
}

@(private)
ui_params :: proc(file:^asset.Asset,types:^asset.Types,nodes:[]ui.Tree_Node=nil) -> (result:[]ui.Tree_Param,error:asset.Error) {
    old:=ui_rows(file,types,asset.UI_TABLE_PARAMS,UI_Param_17) or_return
    if len(old)==0 {return nil,.None}
    list:=nodes
    if list==nil {list=ui_rows(file,types,asset.UI_TABLE_NODES,ui.Tree_Node) or_return}
    params,err:=make([]ui.Tree_Param,len(old),context.temp_allocator)
    if err!=nil {return nil,.Out_Of_Memory}
    for &p,i in params {
        v:=&old[i]
        if v.field>.Bind_Format {return nil,.Invalid}
        p.name,p.node,p.param=v.name,v.node,v.param
        if serial.text_field(p.name[:])=="value" {base.text_set(p.name[:],"item_value")}
        if serial.text_field(p.param[:])=="value" {base.text_set(p.param[:],"item_value")}
        #partial switch v.field {
        case .Bind_Format: p.field=.Text
        case .Bind_Text:
            for &node,j in list {
                if j==0 && v.node[0]==0 || node.name==v.node {
                    if node.kind==.Field {p.field=.Bind_Value}
                    break
                }
            }
        case: p.field=ui.Tree_Param_Field(u8(v.field)-u8(v.field>.Bind_Text))
        }
    }
    return params,.None
}

@(private)
UI_Grid :: struct {count:u8,columns:[12]ui.Size}
@(private)
UI_Data :: struct {
    using tree:ui.Tree_Data,
    grids:[]UI_Grid,
    raw:[]UI_Strings_17,
    pages:[]string,
    writes:[]string,
}

@(private)
Assets :: struct {registry:^asset.Registry}

// What a node gives by keys of its own, or keeps: none of it goes flat.
@(private)
DOCUMENT_NODE_SKIP :: [?]string{"value","set_first","set_count","locals","responsive","kind","parent","name","text","style","image","anims","component","component_fields","layout","layout_own"}

// A Node_Style of no value: what a value is compared to.
@(private)
doc_no_style :: proc() -> (style:ui.Node_Style) {return}

// ---------------------------------------------------------------- values

@(private)
doc_color_text :: proc(c:ui.Color) -> string {
    if c[3]==255 {return fmt.tprintf("#%02x%02x%02x",c[0],c[1],c[2])}
    return fmt.tprintf("#%02x%02x%02x%02x",c[0],c[1],c[2],c[3])
}

@(private)
doc_size_write :: proc(out:^serial.Writer,types:^asset.Types,size:ui.Size) {
    size:=size
    plain:=size.min==0 && size.max==0
    switch {
    case size.kind==.Fixed && plain:              serial.json_number(out,size.value)
    case size.kind==.Grow && plain && size.value==0: serial.text_write_string(out,"grow")
    case size.kind==.Fit && plain:                serial.text_write_string(out,"fit")
    case size.kind==.Percent && plain:            serial.text_write_string(out,fmt.tprintf("%g%%",size.value*100))
    case:
        index,_:=asset.types_index(types,ui.Size)
        zero:ui.Size
        serial.text_write_changed(out,&types.schema,index,mem.ptr_to_bytes(&size),mem.ptr_to_bytes(&zero))
    }
}

@(private)
doc_padding_write :: proc(out:^serial.Writer,p:[4]f32) {
    p:=p
    switch {
    case p[0]==p[1] && p[1]==p[2] && p[2]==p[3]: serial.json_number(out,p[0])
    case p[0]==p[2] && p[1]==p[3]: serial.json_list(out,p[:2])
    case: serial.json_list(out,p[:])
    }
}

@(private)
doc_use_name :: proc(a:Assets,id:base.Asset_Id,fallback:string) -> string {
    if a.registry==nil {return fallback}
    file,found:=asset.registry_find(a.registry,id)
    if !found {return fallback}
    return uitree.file_name(file.path)
}
@(private)
doc_token_of :: proc(r:^UI_Data,style:int,variant:string,states:ui.Style_States,key:ui.Style_Key) -> string {
    for &u in r.token_uses {
        if int(u.style)==style && u.states==states && u.key==key && serial.text_field(u.variant[:])==variant {return serial.text_field(u.token[:])}
    }
    return ""
}

// ---------------------------------------------------------------- writing

@(private)
doc_path :: proc(a:Assets,id:base.Asset_Id) -> string {
    if a.registry!=nil {
        if file,found:=asset.registry_find(a.registry,id);found {return file.path}
    }
    return fmt.tprintf("%016x%016x",id[0],id[1])
}

@(private)
records_style_name :: proc(r:^UI_Data,row:int) -> string {
    return serial.text_field(r.style_infos[row].name[:]) if row<len(r.style_infos) else ""
}

@(private)
document_write :: proc(out:^serial.Writer,types:^asset.Types,r:^UI_Data,libs:[]ui.Doc_Lib,a:Assets,id:base.Asset_Id) {
    serial.write_u8(out,'{')
    buffer:[base.ASSET_ID_TEXT]u8
    serial.json_key(out,"version",true)
    serial.json_number(out,asset.UI_SOURCE_VERSION)
    serial.json_text(out,"id",base.asset_id_format(id,buffer[:]))
    once:=true
    for page,i in r.pages {
        if page=="" {continue}
        if once {serial.json_key(out,"state");serial.write_u8(out,'{')}
        serial.json_text(out,page,serial.text_field(r.raw[i].initial[:]),once)
        once=false
    }
    if !once {serial.write_u8(out,'}')}
    if len(r.components)>0 {
        serial.json_key(out,"use");serial.write_u8(out,'[')
        for &c,i in r.components {
            if i>0 {serial.write_u8(out,',')}
            serial.text_write_string(out,doc_path(a,c.widget))
        }
        serial.write_u8(out,']')
    }
    if len(r.params)>0 {
        serial.json_key(out,"params");serial.write_u8(out,'{')
        fields:=ui.DOC_PARAM_FIELDS
        for &p,i in r.params {
            if i>0 {serial.write_u8(out,',')}
            serial.json_key(out,serial.text_field(p.name[:]),true)
            node,param:=serial.text_field(p.node[:]),serial.text_field(p.param[:])
            switch {
            case param!="": serial.text_write_string(out,fmt.tprintf("%s.%s",node,param))
            case node=="":
                key_name:=fields[p.field]
                key_name=fmt.tprintf(".%s",key_name)
                serial.text_write_string(out,key_name)
            case:           serial.text_write_string(out,fmt.tprintf("%s.%s",node,fields[p.field]))
            }
        }
        serial.write_u8(out,'}')
    }
    if len(r.tokens)>0 {
        serial.json_key(out,"tokens");serial.write_u8(out,'{')
        for &t,i in r.tokens {
            if i>0 {serial.write_u8(out,',')}
            serial.json_key(out,serial.text_field(t.name[:]),true)
            if t.numeric {serial.json_number(out,t.number)} else {serial.text_write_string(out,doc_color_text(t.color))}
        }
        serial.write_u8(out,'}')
    }
    serial.json_key(out,"styles");serial.write_u8(out,'{')
    written:=false
    for _,row in r.styles {
        if records_style_name(r,row)=="" || row<len(r.style_infos) && r.style_infos[row].from!=0 {continue}
        serial.json_key(out,records_style_name(r,row),!written)
        written=true
        document_style_write(out,types,r,row,true,a)
    }
    serial.write_u8(out,'}')
    serial.json_key(out,"animations");serial.write_u8(out,'{')
    written=false
    for _,row in r.anims {
        if r.anims[row].name[0]==0 {continue}
        serial.json_key(out,serial.text_field(r.anims[row].name[:]),!written)
        written=true
        document_anim_write(out,r,row)
    }
    serial.write_u8(out,'}')
    serial.json_key(out,"nodes");serial.write_u8(out,'[')
    written=false
    w:=Doc_Write{out=out,types=types,r=r,libs=libs,assets=a,list=r.nodes[:]}
    for &n,row in r.nodes {
        if n.parent>=0 {continue}
        if written {serial.write_u8(out,',')}
        written=true
        document_node_write(&w,row)
    }
    serial.write_u8(out,']')
    serial.write_u8(out,'}')
}

@(private)
Doc_Write :: struct {
    out:^serial.Writer,
    types:^asset.Types,
    r:^UI_Data,
    libs:[]ui.Doc_Lib,
    assets:Assets,
    list:[]ui.Tree_Node,
}

// A style: what it extends, each key it sets, its states, variants and rules.
// With no extends every value it has that is not zero; with extends, what it
// sets itself.
@(private)
document_style_write :: proc(out:^serial.Writer,types:^asset.Types,r:^UI_Data,row:int,named:bool,a:Assets={}) {
    info:ui.Tree_Style_Info
    if row<len(r.style_infos) {info=r.style_infos[row]}
    style:=&r.styles[row]
    serial.write_u8(out,'{')
    first:=true
    comma :: proc(out:^serial.Writer,first:^bool) {if !first^ {serial.write_u8(out,',')};first^=false}
    if ext:=serial.text_field(info.extends[:]);ext!="" {
        comma(out,&first);serial.json_text(out,"extends",ext,true)
    }
    if named {
        // A style a node of the file takes: its kind says its family.
        used:=false
        for n in r.nodes {used||=int(n.style)==row}
        if info.family!=.Box && !used {comma(out,&first);serial.json_text(out,"family",fmt.tprintf("%v",info.family),true)}
    }
    if info.defaults!={} {
        comma(out,&first)
        serial.json_key(out,"defaults",true);serial.write_u8(out,'[')
        once:=true
        for kind in info.defaults {
            if !once {serial.write_u8(out,',')}
            once=false
            serial.text_write_string(out,fmt.tprintf("%v",kind))
        }
        serial.write_u8(out,']')
    }
    doc_look_write(out,types,r,style,&info,info.sets if info.extends[0]!=0 else ~ui.Style_Keys{},row,"",{},a,&first)
    // Rules: a state alone, a variant alone, and the rest as they are.
    rules:=make([dynamic]^ui.Tree_Style_Variant,context.temp_allocator)
    for &v in r.variants {
        if int(v.style)!=row || v.inherited {continue}
        name:=serial.text_field(v.variant[:])
        single:=name=="" && card(v.states)==1
        if !single {append(&rules,&v);continue}
        key:=""
        for s in ui.DOC_STATES {if s.states==v.states {key=s.key}}
        comma(out,&first)
        serial.json_key(out,key,true)
        doc_rule_body_write(out,types,r,&v,row,a)
    }
    variants:=false
    for v in rules {
        name:=serial.text_field(v.variant[:])
        if name=="" || v.states!={} {continue}
        if !variants {comma(out,&first);serial.json_key(out,"variants",true);serial.write_u8(out,'{')} else {serial.write_u8(out,',')}
        variants=true
        serial.json_key(out,name,true)
        doc_rule_body_write(out,types,r,v,row,a)
    }
    if variants {serial.write_u8(out,'}')}
    list:=false
    for v in rules {
        name:=serial.text_field(v.variant[:])
        if name!="" && v.states=={} {continue}
        if !list {comma(out,&first);serial.json_key(out,"rules",true);serial.write_u8(out,'[')} else {serial.write_u8(out,',')}
        list=true
        serial.write_u8(out,'{')
        inner:=true
        if name!="" {serial.json_text(out,"variant",name,true);inner=false}
        if v.states!={} {
            serial.json_key(out,"states",inner);inner=false
            serial.write_u8(out,'[')
            once:=true
            for state in v.states {
                if !once {serial.write_u8(out,',')}
                once=false
                serial.text_write_string(out,fmt.tprintf("%v",state))
            }
            serial.write_u8(out,']')
        }
        doc_look_write(out,types,r,&v.patch.values,nil,ui.rule_own_keys(v),row,name,v.states,a,&inner)
        serial.write_u8(out,'}')
    }
    if list {serial.write_u8(out,']')}
    serial.write_u8(out,'}')
}

@(private)
doc_rule_body_write :: proc(out:^serial.Writer,types:^asset.Types,r:^UI_Data,v:^ui.Tree_Style_Variant,row:int,a:Assets) {
    serial.write_u8(out,'{')
    first:=true
    if v.extends!={} {
        name:=""
        for s in ui.DOC_STATES {if s.states==v.extends {name=s.key}}
        serial.json_text(out,"extends",name,true)
        first=false
    }
    doc_look_write(out,types,r,&v.patch.values,nil,ui.rule_own_keys(v),row,serial.text_field(v.variant[:]),v.states,a,&first)
    serial.write_u8(out,'}')
}

// The keys of a look a style or a rule sets, each one by the token that gives
// it or written out; the parts of a shadow go in its object.
@(private)
doc_look_write :: proc(out:^serial.Writer,types:^asset.Types,r:^UI_Data,style:^ui.Node_Style,info:^ui.Tree_Style_Info,own:ui.Style_Keys,row:int,variant:string,states:ui.Style_States,a:Assets,first:^bool) {
    zero:=doc_no_style()
    // A style with an extends writes what it sets even when zero; without, only what is not.
    by_sets:=own!=~ui.Style_Keys{}
    group:=""
    part:=false
    for key in ui.Style_Key {
        k:=ui.STYLE_KEYS[key]
        if k.place==.Style {
            if key not_in own || !by_sets && !ui.style_key_differs(style,&zero,key) {continue}
        } else if info==nil || key not_in info.sets {continue}
        if k.group!=group {
            if group!="" {serial.write_u8(out,'}')}
            group,part=k.group,false
            if group!="" {doc_first(out,first,group);serial.write_u8(out,'{')}
        }
        if group!="" {serial.json_key(out,k.name,!part);part=true} else {doc_first(out,first,k.name)}
        if token:=doc_token_of(r,row,variant,states,key);token!="" {serial.text_write_string(out,token);continue}
        doc_key_write(out,types,r,a,key,ui.style_value(style,info,key))
    }
    if group!="" {serial.write_u8(out,'}')}
}

@(private)
doc_first :: proc(out:^serial.Writer,first:^bool,key:string) {
    serial.json_key(out,key,first^)
    first^=false
}

@(private)
doc_font_write :: proc(out:^serial.Writer,r:^UI_Data,font:u8,a:Assets) {
    switch {
    case font==ui.FONT_MEDIUM:   serial.text_write_string(out,"medium")
    case font==ui.FONT_SEMIBOLD: serial.text_write_string(out,"semibold")
    case int(font)>=ui.FONT_TREE && int(font)-ui.FONT_TREE<len(r.fonts): serial.text_write_string(out,doc_path(a,r.fonts[int(font)-ui.FONT_TREE].font))
    case: serial.text_write_string(out,"regular")
    }
}

// A value as a document says it, from its bytes.
@(private)
doc_key_write :: proc(out:^serial.Writer,types:^asset.Types,r:^UI_Data,a:Assets,key:ui.Style_Key,value:[]u8) {
    k:=ui.STYLE_KEYS[key]
    p:=raw_data(value)
    switch k.kind {
    case .Number:  serial.json_number(out,(^f32)(p)^)
    case .Color:   serial.text_write_string(out,doc_color_text((^ui.Color)(p)^))
    case .Enum:    serial.text_write_string(out,ui.doc_enum_text(any{p,k.type}))
    case .Flag:    serial.json_flag(out,(^bool)(p)^)
    case .Signed: serial.json_number(out,f32((^i16)(p)^))
    case .Count:   serial.json_number(out,f32((^u16)(p)^) if k.size==size_of(u16) else f32((^u8)(p)^))
    case .Corners:
        v:=(^[4]f32)(p)^
        if v[0]==v[1] && v[1]==v[2] && v[2]==v[3] {serial.json_number(out,v[0])} else {serial.json_list(out,v[:])}
    case .Sides:   doc_padding_write(out,(^[4]f32)(p)^)
    case .Size:    doc_size_write(out,types,(^ui.Size)(p)^)
    case .Font:    doc_font_write(out,r,(^u8)(p)^,a)
    case .Program: serial.text_write_string(out,serial.text_field(value))
    case .Numbers: v:=(^[4]f32)(p)^;serial.json_list(out,v[:])
    case .Sounds:
        sounds:=(^[ui.Sound_Cue]base.Asset_Id)(p)
        serial.write_u8(out,'{')
        once:=true
        for cue in ui.Sound_Cue {
            if sounds[cue]=={} {continue}
            serial.json_text(out,ui.doc_enum_text(cue),doc_path(a,sounds[cue]),once)
            once=false
        }
        serial.write_u8(out,'}')
    }
}

@(private)
document_anim_write :: proc(out:^serial.Writer,r:^UI_Data,row:int) {
    anim:=r.anims[row]
    serial.write_u8(out,'{')
    first:=true
    if anim.kind!=.Clip {serial.json_text(out,"kind",fmt.tprintf("%v",anim.kind),first);first=false}

    if anim.kind==.Clip {
        serial.json_key(out,"tracks",first);first=false
        serial.write_u8(out,'[')
        if u64(anim.first)+u64(anim.count)<=u64(len(r.tracks)) {
            for t,ti in r.tracks[anim.first:][:anim.count] {
                if ti>0 {serial.write_u8(out,',')}
                serial.write_u8(out,'{')
                serial.json_text(out,"property",fmt.tprintf("%v",t.property),true)
                serial.json_key(out,"keys");serial.write_u8(out,'[')
                if u64(t.first_key)+u64(t.key_count)<=u64(len(r.keys)) {
                    for &k,ki in r.keys[t.first_key:][:t.key_count] {
                        if ki>0 {serial.write_u8(out,',')}
                        serial.write_u8(out,'{')
                        serial.json_key(out,"time",true);serial.json_number(out,k.time)
                        serial.json_key(out,"value");serial.json_list(out,k.value[:])
                        serial.json_text(out,"ease",fmt.tprintf("%v",k.ease))
                        if k.interpolation!=.Linear {serial.json_text(out,"interpolation",fmt.tprintf("%v",k.interpolation))}
                        if k.tangents {
                            serial.json_key(out,"tangents");serial.text_write_raw(out,"true")
                            serial.json_key(out,"in_slope");serial.json_list(out,k.in_slope[:])
                            serial.json_key(out,"out_slope");serial.json_list(out,k.out_slope[:])
                        }
                        serial.write_u8(out,'}')
                    }
                }
                serial.text_write_raw(out,"]}")
            }
        }
        serial.write_u8(out,']')
    } else if u64(anim.first)+u64(anim.count)<=u64(len(r.parts)) {
        serial.json_key(out,"parts",first);first=false
        serial.write_u8(out,'[')
        for part,pi in r.parts[anim.first:][:anim.count] {
            if pi>0 {serial.write_u8(out,',')}
            name:=serial.text_field(r.anims[part-1].name[:]) if part>0 && int(part)<=len(r.anims) else ""
            serial.text_write_string(out,name)
        }
        serial.write_u8(out,']')
    }
    if anim.loop!=.Once {serial.json_text(out,"loop",fmt.tprintf("%v",anim.loop),first);first=false}
    serial.write_u8(out,'}')
}

@(private)
document_node_write :: proc(w:^Doc_Write,row:int) {
    serial.write_u8(w.out,'{')
    document_node_body_write(w,row)
    serial.write_u8(w.out,'}')
}

// What a node says, without its braces.
@(private)
document_node_body_write :: proc(w:^Doc_Write,row:int) {
    out:=w.out
    r:=w.r
    n:=w.list[row]
    first:=false
    serial.json_text(out,"name",serial.text_field(n.name[:]),true)
    template:=int(n.component)-1
    widget:base.Asset_Id
    if n.kind==.Component {
        component_name:=""
        if template>=0 && template<len(r.components) {
            c:=&r.components[template]
            widget=c.widget
            component_name=doc_use_name(w.assets,c.widget,serial.text_field(c.name[:]))
        }
        serial.json_text(out,"kind",component_name,first)
    } else {
        serial.json_text(out,"kind",fmt.tprintf("%v",n.kind),first)
    }
    text:=ui.tree_string(r.text,n.text)
    if .Localized in n.flags {
        serial.json_text(out,"key",text)
    } else if text!="" {serial.json_text(out,"text",text)}
    style:=int(n.style)
    if style==0 {
        // None, where a node without a style would take the one of its kind.
        if n.kind!=.Component {serial.json_text(out,"style","")}
    } else if style<len(r.styles) {
        if records_style_name(r,style)!="" {
            serial.json_text(out,"style",records_style_name(r,style))
        } else if !doc_is_kind_look(r,style,n.kind) {
            serial.json_key(out,"look");document_style_write(out,w.types,r,style,false,w.assets)
        }
    }
    if n.image!=0 && int(n.image)<=len(r.images) {doc_image_write(w,&r.images[n.image-1])}
    if n.anims!=0 && int(n.anims)<=len(r.anim_sets) {
        set:=r.anim_sets[n.anims-1]
        serial.json_key(out,"events");serial.write_u8(out,'{')
        names:=ui.DOCUMENT_EVENTS
        once:=true
        for played,i in (^[len(ui.DOCUMENT_EVENTS)]ui.Anim)(&set)^ {
            // An animation without a name is of the file alone: no document names it, and its trigger stays.
            if played==0 || int(played)>len(r.anims) || r.anims[played-1].name[0]==0 {continue}
            serial.json_text(out,names[i],serial.text_field(r.anims[played-1].name[:]),once)
            once=false
        }
        serial.write_u8(out,'}')
    }
    // The values of the parameters of a use, by their names.
    root_fields:=make([dynamic]string,context.temp_allocator)
    fields:=ui.DOC_PARAM_FIELDS
    if lib:=ui.doc_lib_of(w.libs,widget);lib!=nil {
        for &p in lib.linked.params {
            if value,has:=doc_param_value(w,row,&p);has {serial.json_text(out,serial.text_field(p.name[:]),value)}
            if serial.text_field(p.node[:])=="" {append(&root_fields,fields[p.field])}
        }
    }
    doc_node_fields_write(w,row,&n,root_fields[:])
    if .Slot in n.flags {serial.json_bool(out,"slot",true)}
    children:=false
    for child:=row+1;child<len(w.list) && int(w.list[child].parent)>=row;child+=1 {
        if int(w.list[child].parent)!=row {continue}
        if !children {serial.json_key(out,"children");serial.write_u8(out,'[')} else {serial.write_u8(out,',')}
        children=true
        document_node_write(w,child)
    }
    if children {serial.write_u8(out,']')}
}

// What a use says of a parameter: what the instance or its override has.
@(private)
doc_param_value :: proc(w:^Doc_Write,row:int,p:^ui.Tree_Param) -> (value:string,has:bool) {
    r:=w.r
    n:=&w.list[row]
    target:^ui.Tree_Node
    group:=ui.doc_param_group(p.field)
    if node:=serial.text_field(p.node[:]);node=="" {
        if group not_in n.component_fields {return "",false}
        target=n
    } else {
        for &o in r.overrides {
            if int(o.instance)==row && serial.text_field(o.node[:])==node && group in o.fields {target=&o.values;break}
        }
        if target==nil {return "",false}
    }
    switch p.field {
    case .Text:  return ui.tree_string(r.text,target.text),true
    case .Style:
        if int(target.style)<len(r.styles) && records_style_name(r,int(target.style))!="" {return records_style_name(r,int(target.style)),true}
        return "",false
    case .Data,.Bind_Value,.Bind_Visible,.Bind_Selected,.Bind_Disabled,.Bind_Items,.Bind_Key,.Bind_Image,.Bind_Tint,.Bind_Variant,.Variant,.Action,.Tag,.Accepts:
        ref:=ui.doc_param_slot(target,p.field)^
        return ui.tree_string(r.text,ref),true
    }
    return "",false
}

// Whether a style without a name is the look a new node of the kind takes:
// what a node that says no style gets when it is written.
@(private)
doc_is_kind_look :: proc(r:^UI_Data,row:int,kind:ui.Node_Kind) -> bool {
    look,has:=ui.node_default_look(kind)
    if !has || row>=len(r.styles) || r.styles[row]!=look || row<len(r.style_infos) && r.style_infos[row].extends[0]!=0 {return false}
    for &v in r.variants {if int(v.style)==row {return false}}
    return true
}

// Its image, with the texture by its path.
@(private)
doc_image_write :: proc(w:^Doc_Write,image:^ui.Tree_Image) {
    out:=w.out
    serial.json_key(out,"image");serial.write_u8(out,'{')
    serial.json_text(out,"texture",doc_path(w.assets,image.texture),true)
    image_type,_:=asset.types_index(w.types,ui.Tree_Image)
    defaults:=ui.Tree_Image{texture=image.texture}
    serial.text_write_changed(out,&w.types.schema,image_type,mem.ptr_to_bytes(image),mem.ptr_to_bytes(&defaults),skip={"texture"},inline_fields=true)
    serial.write_u8(out,'}')
}

// What the node sets flat: its fields that differ from a new node of its
// kind, and of its layout what is its own or its style does not give it.
@(private)
doc_node_fields_write :: proc(w:^Doc_Write,row:int,n:^ui.Tree_Node,root_params:[]string) {
    r:=w.r
    defaults:=ui.node_default(n.kind)
    defaults.parent=n.parent
    shown:=n^
    shown.flags-={.Localized,.Slot}
    node_type,_:=asset.types_index(w.types,ui.Tree_Node)
    skip:=make([dynamic]string,context.temp_allocator)
    base_skip:=DOCUMENT_NODE_SKIP
    append(&skip,..base_skip[:])
    append(&skip,..root_params)
    if n.kind==.Component {
        // The instance says only what it sets of its template.
        groups:=n.component_fields
        for group in ui.Node_Field {
            if group in groups {continue}
            #partial switch group {
            case .Bindings:   append(&skip,"bind_value","bind_visible","bind_selected","bind_disabled","bind_items","bind_key","bind_image","bind_tint","bind_variant","data")
            case .Visibility: append(&skip,"selected","disabled")
            case .Variant:    append(&skip,"variant")
            case .Layer:      append(&skip,"layer")
            case .Clip:       append(&skip,"clip")
            case .Block:      append(&skip,"block")
            case .Values:     append(&skip,"index","count","back","limit","delay","range","particle","draw")
            case .Action:     append(&skip,"action","hold")
            case .Focus:      append(&skip,"nav","order","flags")
            case .Drag:       append(&skip,"tag","accepts","ghost")
            case .Float:      append(&skip,"float")
            }
        }
    }
    if target:=r.writes[row];target!="" {
        serial.json_key(w.out,"set")
        serial.write_u8(w.out,'{')
        serial.json_key(w.out,target,true)
        serial.text_write_raw(w.out,ui.tree_string(r.text,n.value))
        serial.write_u8(w.out,'}')
    } else if n.value.length!=0 {
        serial.json_key(w.out,"value")
        serial.text_write_raw(w.out,ui.tree_string(r.text,n.value))
    }
    for field in serial.schema_fields(&w.types.schema,node_type) {
        name:=field.name
        if slice.contains(skip[:],name) {continue}
        if slot:=ui.node_string_slot(&shown,name);slot!=nil {
            text:=ui.tree_string(r.text,slot^)
            if text!=("jump" if n.kind==.Prompt && name=="action" else "") {serial.json_text(w.out,name,text)}
            slot^={}
        }
    }
    if shown.nav!={} && !slice.contains(skip[:],"nav") {
        serial.json_key(w.out,"nav");serial.write_u8(w.out,'[')
        for ref,i in shown.nav {
            if i>0 {serial.write_u8(w.out,',')}
            serial.text_write_string(w.out,ui.tree_string(r.text,ref))
        }
        serial.write_u8(w.out,']')
        shown.nav={}
    }
    if shown.particle!={} && !slice.contains(skip[:],"particle") {
        serial.json_text(w.out,"particle",doc_path(w.assets,shown.particle))
        shown.particle={}
    }
    serial.text_write_changed(w.out,&w.types.schema,node_type,mem.ptr_to_bytes(&shown),mem.ptr_to_bytes(&defaults),skip=skip[:],inline_fields=true)
    if n.kind==.Component && .Layout not_in n.component_fields {return}
    info:ui.Tree_Style_Info
    if int(n.style)<len(r.style_infos) {info=r.style_infos[n.style]}
    d:=defaults.layout
    out:=w.out
    for ref,axis in ([?]u16{n.layout.tracks,n.layout.row_tracks}) {
        at:=int(ref)-1
        if at<0 || at>=len(r.grids) {continue}
        grid:=&r.grids[at]
        serial.json_key(out,axis==0?"tracks":"row_tracks")
        serial.write_u8(out,'[')
        for size,i in grid.columns[:min(int(grid.count),len(grid.columns))] {
            if i>0 {serial.write_u8(out,',')}
            doc_size_write(out,w.types,size)
        }
        serial.write_u8(out,']')
    }
    for which in ui.LAYOUT_KEYS {
        given:=which in info.layout_keys && which not_in n.layout_own
        if given {continue}
        probe:=n.layout
        ui.layout_key_copy(&probe,&d,which)
        if which not_in n.layout_own && probe==n.layout {continue}
        serial.json_key(out,ui.STYLE_KEYS[which].name)
        doc_key_write(out,w.types,r,w.assets,which,ui.layout_key_value(&n.layout,which))
    }
}

@(private)
ui_rows :: proc(file:^asset.Asset,types:^asset.Types,name:string,$T:typeid) -> ([]T,asset.Error) {
    if _,found:=asset.asset_table(file,name);!found {return nil,.None}
    return asset.asset_rows(file,types,name,"",T)
}

@(private)
ui_template :: proc(text:string,old:^UI_Strings_17) -> string {
    result:=strings.builder_make(context.temp_allocator)
    start:=0
    for i:=0;i<len(text);i+=1 {
        if text[i]!='{' {continue}
        if i+1<len(text) && text[i+1]=='{' {i+=1;continue}
        end:=i+1
        for end<len(text) && text[end]!='}' && text[end]!=':' {end+=1}
        key:=strings.trim_space(text[i+1:end])
        path:=""
        if key=="" {path=serial.text_field(old.bind_text[:])}
        for &f in old.fields {
            if key!="" && key==serial.text_field(f.name[:]) {path=serial.text_field(f.path[:]);break}
        }
        if path!="" {
            strings.write_string(&result,text[start:i+1])
            strings.write_string(&result,path)
            start=end
        }
        i=end
    }
    strings.write_string(&result,text[start:])
    return strings.to_string(result)
}

@(private)
ui_strings :: proc(n:^ui.Tree_Node,old:^UI_Strings_17,pool:^[dynamic]u8,c:^Context) -> asset.Error {
    add :: proc(pool:^[dynamic]u8,field:[]u8) -> ui.Tree_String {
        return ui.tree_string_add(pool,serial.text_field(field))
    }
    if u64(n.text.offset)+u64(n.text.length)>u64(len(pool)) {return .Invalid}
    text:=ui.tree_string(pool[:],n.text)
    if .Localized in n.flags && old.fields!={} && c.registry!=nil {
        if c.translations==nil {c.translations=make(map[string]^UI_Strings_17,context.temp_allocator)}
        if prev:=c.translations[text];prev!=nil && prev.fields!=old.fields {return .Invalid}
        c.translations[text]=old
    } else if old.bind_format[0]!=0 {
        n.flags-={.Localized}
        n.text=ui.tree_string_add(pool,ui_template(serial.text_field(old.bind_format[:]),old))
    } else if old.bind_text[0]!=0 {
        if n.kind==.Field {old.bind_value=old.bind_text} else {
            n.flags-={.Localized}
            n.text=ui.tree_string_add(pool,strings.concatenate({"{",serial.text_field(old.bind_text[:]),"}"},context.temp_allocator))
        }
    } else if old.fields!={} {n.text=ui.tree_string_add(pool,ui_template(text,old))}
    for &side,i in old.nav {n.nav[i]=add(pool,side[:])}
    n.bind_value=add(pool,old.bind_value[:])
    n.bind_visible=add(pool,old.bind_visible[:])
    n.bind_selected=add(pool,old.bind_selected[:])
    n.bind_disabled=add(pool,old.bind_disabled[:])
    n.bind_items=add(pool,old.bind_items[:])
    n.bind_key=add(pool,old.bind_key[:])
    n.bind_image=add(pool,old.bind_image[:])
    n.bind_tint=add(pool,old.bind_tint[:])
    n.bind_variant=add(pool,old.bind_variant[:])
    n.data=add(pool,old.data[:])
    n.variant=add(pool,old.variant[:])
    n.tag=add(pool,old.tag[:])
    n.accepts=add(pool,old.accepts[:])
    n.ghost=add(pool,old.ghost[:])
    n.draw=add(pool,old.draw[:])
    n.action=add(pool,old.action[:])
    return .None
}

@(private)
ui_source :: proc(data:[]u8,c:^Context,allocator:runtime.Allocator) -> (out:[]u8,error:asset.Error) {
    file:asset.Asset
    asset.asset_open(&file,data,context.temp_allocator) or_return
    if file.blob.header.kind!=asset.KIND_UI || file.blob.header.id=={} {return nil,.Invalid}
    if file.blob.header.kind_version!=17 {return nil,.Version}
    if !asset.blob_verify_hash(&file.blob) {return nil,.Corrupt}
    r:UI_Data
    types:=c.types
    r.raw=ui_rows(&file,types,asset.UI_TABLE_NODES,UI_Strings_17) or_return
    patches:=ui_rows(&file,types,asset.UI_TABLE_OVERRIDES,UI_Override_17) or_return
    r.grids=ui_rows(&file,types,asset.UI_TABLE_GRID_TRACKS,UI_Grid) or_return
    r.nodes=ui_rows(&file,types,asset.UI_TABLE_NODES,ui.Tree_Node) or_return
    r.styles=ui_rows(&file,types,asset.UI_TABLE_STYLES,ui.Node_Style) or_return
    r.variants=ui_rows(&file,types,asset.UI_TABLE_VARIANTS,ui.Tree_Style_Variant) or_return
    r.components=ui_rows(&file,types,asset.UI_TABLE_COMPONENTS,ui.Tree_Component) or_return
    r.overrides=ui_rows(&file,types,asset.UI_TABLE_OVERRIDES,ui.Tree_Override) or_return
    r.images=ui_rows(&file,types,asset.UI_TABLE_IMAGES,ui.Tree_Image) or_return
    r.anims=ui_rows(&file,types,asset.UI_TABLE_ANIMS,ui.Tree_Anim) or_return
    r.tracks=ui_rows(&file,types,asset.UI_TABLE_TRACKS,ui.Tree_Track) or_return
    r.keys=ui_rows(&file,types,asset.UI_TABLE_KEYS,anim.Keyframe) or_return
    r.parts=ui_rows(&file,types,asset.UI_TABLE_PARTS,ui.Anim) or_return
    r.anim_sets=ui_rows(&file,types,asset.UI_TABLE_ANIM_SETS,ui.Anim_Set) or_return
    r.fonts=ui_rows(&file,types,asset.UI_TABLE_FONTS,ui.Tree_Font) or_return
    r.style_infos=ui_rows(&file,types,asset.UI_TABLE_STYLE_INFOS,ui.Tree_Style_Info) or_return
    r.tokens=ui_rows(&file,types,asset.UI_TABLE_TOKENS,ui.Tree_Token) or_return
    r.token_uses=ui_rows(&file,types,asset.UI_TABLE_TOKEN_USES,ui.Tree_Token_Use) or_return
    r.params=ui_params(&file,types,r.nodes) or_return
    r.text=ui_rows(&file,types,asset.UI_TABLE_TEXT,u8) or_return
    if len(r.nodes)>65535 {return nil,.Invalid}
    pool:=make([dynamic]u8,context.temp_allocator)
    if _,err:=append(&pool,..r.text);err!=nil {return nil,.Out_Of_Memory}
    r.pages=make([]string,len(r.nodes),context.temp_allocator)
    r.writes=make([]string,len(r.nodes),context.temp_allocator)
    libs:=make([]ui.Doc_Lib,len(r.components),context.temp_allocator)
    root_kinds:=make([]ui.Node_Kind,len(r.components),context.temp_allocator)
    for &component,i in r.components {
        if c.registry==nil {return nil,.Invalid}
        widget,found:=asset.registry_find(c.registry,component.widget)
        if !found || widget.kind!=asset.KIND_UI {return nil,.Invalid}
        libs[i].id=component.widget
        if widget.ui_source {
            tree,_,ok:=uitree.read(c.registry,types,component.widget)
            if !ok {return nil,.Invalid}
            libs[i].linked.params=tree.params
            if len(tree.nodes)>0 {root_kinds[i]=tree.nodes[0].kind}
        } else {
            bytes:=asset.registry_read(c.registry,widget.path,context.temp_allocator) or_return
            input:asset.Asset
            asset.asset_open(&input,bytes,context.temp_allocator) or_return
            libs[i].linked.params=ui_params(&input,types) or_return
            if wnodes,wn_err:=ui_rows(&input,types,asset.UI_TABLE_NODES,ui.Tree_Node);wn_err==.None && len(wnodes)>0 {
                root_kinds[i]=wnodes[0].kind
            }
        }
    }
    for &o,i in r.overrides {
        if int(o.instance)>=len(r.nodes) {return nil,.Invalid}
        old:=&patches[i].values
        if old.bind_text[0]!=0 || old.bind_format[0]!=0 {
            component:=int(r.nodes[o.instance].component)-1
            if component<0 || component>=len(libs) {return nil,.Invalid}
            for &param in libs[component].linked.params {
                if param.node!=o.node {continue}
                if param.field==.Bind_Value && old.bind_text[0]!=0 {o.values.kind=.Field}
                if param.field==.Text {o.fields+={.Text}}
            }
        }
        ui_strings(&o.values,old,&pool,c) or_return
    }
    for &n,i in r.nodes {
        old:=&r.raw[i]
        if n.parent< -1 || int(n.parent)>=i || n.kind>max(ui.Node_Kind) ||
           int(n.component)>len(r.components) || int(max(n.layout.tracks,n.layout.row_tracks))>len(r.grids) ||
           int(n.style)>=max(1,len(r.styles)) ||
           int(n.image)>len(r.images) || int(n.anims)>len(r.anim_sets) {return nil,.Invalid}
        depth:=0
        for parent:=n.parent;parent>=0;parent=r.nodes[parent].parent {
            depth+=1
            if depth>=ui.TREE_DEPTH {return nil,.Invalid}
        }
        ui_strings(&n,old,&pool,c) or_return
        if old.initial[0]!=0 {
            r.pages[i]=fmt.tprintf("page%d",i)
            n.bind_value=ui.tree_string_add(&pool,fmt.tprintf("$%s",r.pages[i]))
        }
        target:=""
        value:=""
        root_kind:=n.kind
        if n.kind==.Component && n.component>0 && int(n.component)<=len(root_kinds) {
            root_kind=root_kinds[n.component-1]
        }
        if old.navigate[0]!=0 {
            for parent:=n.parent;parent>=0;parent=r.nodes[parent].parent {
                if r.pages[parent]!="" {target=fmt.tprintf("$%s",r.pages[parent]);break}
            }
            if target=="" {return nil,.Invalid}
            value=serial.text_field(old.navigate[:])
        } else if old.bind_value[0]!=0 && (root_kind==.Radio || root_kind==.Button) &&
                  (n.kind!=.Component || .Values in n.component_fields) {
            if root_kind!=.Radio {
                target=serial.text_field(old.bind_value[:])
                n.bind_value={}
            }
            value=serial.text_field(old.choice_name[:])
        } else {continue}
        r.writes[i]=target
        literal:=value
        if value!="" {
            encoded:serial.Writer
            serial.writer_init(&encoded,0,context.temp_allocator)
            serial.text_write_string(&encoded,value)
            if encoded.overflow!=0 {return nil,.Out_Of_Memory}
            literal=string(serial.writer_bytes(&encoded))
        } else if old.choice_bool {literal=fmt.tprint(old.choice!=0)}
        else {literal=fmt.tprint(old.choice)}
        n.value=ui.tree_string_add(&pool,literal)
        if old.navigate[0]==0 && target!="" && n.bind_selected.length==0 {
            n.bind_selected=ui.tree_string_add(&pool,fmt.tprintf("%s == %s",target,value if value!="" else literal))
        }
    }
    r.text=pool[:]
    for &grid in r.grids {if grid.count==0 || int(grid.count)>len(grid.columns) {return nil,.Invalid}}
    w:serial.Writer
    serial.writer_init(&w,0,context.temp_allocator)
    document_write(&w,types,&r,libs,{c.registry},file.blob.header.id)
    if w.overflow!=0 {return nil,.Out_Of_Memory}
    result,e:=mem.alloc_bytes(w.count,allocator=allocator)
    if e!=nil {return nil,.Out_Of_Memory}
    copy(result,serial.writer_bytes(&w))
    return result,.None
}

// Stage a whole import graph before replacing any binary. Otherwise a widget already
// written as JSON would still be indexed as binary while converting its users.
@(private)
ui_stage :: proc(c:^Context,table:[]Step,staged:^map[string][]u8) -> (failed:string,problem:string) {
    r:=c.registry
    a:=context.temp_allocator
    sources:=make(map[base.Asset_Id]string,a)
    for &file in r.files {
        if file.kind!=asset.KIND_UI || file.ui_source || file.kind_version==asset.UI_VERSION {continue}
        if _,held:=asset.registry_memory_find(r,file.path);held {continue}
        data,e:=asset.registry_read(r,file.path,a)
        if e!=.None {return file.path,asset.error_text(e)}
        text,_,err:=bytes(data,c,table,a)
        if err!=.None {return file.path,asset.error_text(err)}
        sources[file.id]=string(text)
        staged^[file.path]=text
    }
    for id,text in sources {
        file,_:=asset.registry_find(r,id)
        data,imports,why:=uitree.read_source(r,c.types,id,text,sources=sources)
        if why!="" {return file.path,why}
        if ui_cook.validate(data,imports,a)!=.None {return file.path,"invalid interface tree"}
    }
    if len(c.translations)==0 {return}
    for &file in r.files {
        if file.kind!=asset.KIND_STRINGS {continue}
        if _,held:=asset.registry_memory_find(r,file.path);held {continue}
        data,e:=asset.registry_read(r,file.path,a)
        if e!=.None {return file.path,asset.error_text(e)}
        updated,err:=ui_translate(c,data)
        if err!=.None {return file.path,asset.error_text(err)}
        if updated!=nil {staged^[file.path]=updated}
    }
    return
}

@(private)
ui_translate :: proc(c:^Context,data:[]u8) -> (bytes:[]u8,error:asset.Error) {
    file:asset.Asset
    asset.asset_open(&file,data,context.temp_allocator) or_return
    if !asset.blob_verify_hash(&file.blob) {return nil,.Corrupt}
    view:=asset.strings_view(&file,c.types) or_return
    pool:=make([dynamic]u8,context.temp_allocator)
    changed:=false
    for &entry in view.entries {
        value:=string(view.text[entry.offset:][:entry.length])
        if old:=c.translations[serial.text_field(view.keys[entry.key].name[:])];old!=nil {
            next:=ui_template(value,old)
            changed||=value!=next
            value=next
        }
        if u64(len(pool))+u64(len(value))>u64(max(u32)) {return nil,.Too_Large}
        entry.offset,entry.length=u32(len(pool)),u32(len(value))
        if _,err:=append(&pool,..transmute([]u8)value);err!=nil {return nil,.Out_Of_Memory}
    }
    if !changed {return}
    return asset.strings_bytes(c.types,{id=file.blob.header.id,owner=file.blob.header.owner,
        languages=view.languages,keys=view.keys,entries=view.entries,text=pool[:],source=view.source},
        context.temp_allocator)
}
