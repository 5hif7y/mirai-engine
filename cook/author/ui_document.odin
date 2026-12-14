package author

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "mirai:asset"
import "mirai:host/uitree"
import "mirai:std/base"
import mm "mirai:std/math"
import "mirai:std/serial"
import "mirai:ui"

// A .ui, or the subtree of one of its nodes, as a document: what ui.inspect
// gives and ui.write takes back. It is the one way an agent writes a .ui:
// tokens, styles with extends, states and layouts inline, named animations,
// the files it uses, the parameters the widget of this file takes, and nodes
// nested that say what differs from a new node of their kind. Every
// name stays in the file (ui.tree_settle resolves them), so ui.inspect gives
// them back and ui.write of what it gave changes nothing. ui.write declares
// what the document names: the nodes of the file, or of one node, become
// those of the document, matched by name; a node with a key shows what that
// key of the texts of the game says (texts.odin), which its text sets in the
// language they are written in, and what the file keeps of an
// instance (its overrides) stays; the styles and animations it names become
// those, null takes one away, and those it does not name stay.

// What a node gives by keys of its own, or keeps: none of it goes flat.
DOCUMENT_NODE_SKIP :: [?]string{"choice_name","choice_bool","kind","parent","name","text","style","image","anims","component","component_fields","layout","layout_own"}

// A Node_Style of no value: what a value is compared to.
doc_no_style :: proc() -> (style:ui.Node_Style) {return}

// ---------------------------------------------------------------- values

doc_color_text :: proc(c:ui.Color) -> string {
    if c[3]==255 {return fmt.tprintf("#%02x%02x%02x",c[0],c[1],c[2])}
    return fmt.tprintf("#%02x%02x%02x%02x",c[0],c[1],c[2],c[3])
}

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

doc_padding_write :: proc(out:^serial.Writer,p:[4]f32) {
    p:=p
    switch {
    case p[0]==p[1] && p[1]==p[2] && p[2]==p[3]: serial.json_number(out,p[0])
    case p[0]==p[2] && p[1]==p[3]: serial.json_list(out,p[:2])
    case: serial.json_list(out,p[:])
    }
}

// ---------------------------------------------------------------- names

// A .ui as a document takes names from it, linked with what it uses.
doc_lib_read :: proc(a:Assets,id:base.Asset_Id,allocator:mem.Allocator) -> (lib:ui.Doc_Lib,ok:bool) {
    if a.registry==nil {return}
    lib.id,lib.name=id,doc_use_name(a,id,"")
    data,imports,read:=uitree.read(a.registry,a.types,id,allocator=allocator)
    if !read {return {},false}
    lib.data=data
    lib.linked,ok=ui.tree_link(data,imports,allocator)
    if !ok {return {},false}
    return lib,true
}

// The files a document takes names from: those the records already name, and
// those its "use" adds.
doc_libs :: proc(args:^Tree_Args,r:^ui.Records,extra:[]base.Asset_Id={}) -> [dynamic]ui.Doc_Lib {
    libs:=make([dynamic]ui.Doc_Lib,context.temp_allocator) // what a reading allocates is bounded; these are whole files
    if args.assets.registry==nil {return libs}
    add :: proc(libs:^[dynamic]ui.Doc_Lib,a:Assets,id:base.Asset_Id,allocator:mem.Allocator) {
        if id=={} {return}
        for &lib in libs {if lib.id==id {return}}
        if lib,read:=doc_lib_read(a,id,allocator);read {append(libs,lib)}
    }
    for &c in r.components {add(&libs,args.assets,c.widget,context.temp_allocator)}
    for id in extra {add(&libs,args.assets,id,context.temp_allocator)}
    return libs
}

// The name a file goes by: its name without folder or extension.
doc_use_name :: proc(a:Assets,id:base.Asset_Id,fallback:string) -> string {
    if a.registry==nil {return fallback}
    file,found:=asset.registry_find(a.registry,id)
    if !found {return fallback}
    return uitree.file_name(file.path)
}

// A file that names, itself or through what it uses, target: how it does it,
// the files from the first to target; empty: it does not.
doc_reaches :: proc(a:Assets,from,target:base.Asset_Id) -> string {
    a:=a
    used,read:=widget_uses_of_file(&a,from)
    if !read {return ""}
    w:=widget_walk(used,from,target,widget_uses_of_file,&a)
    if !w.reached {return ""}
    chain:=make([dynamic]string,context.temp_allocator)
    for id in w.chain {append(&chain,doc_path(a,id))}
    return strings.join(chain[:]," -> ",context.temp_allocator)
}

doc_token_of :: proc(r:^ui.Records,style:int,variant:string,states:ui.Style_States,key:ui.Style_Key) -> string {
    for &u in r.token_uses {
        if int(u.style)==style && u.states==states && u.key==key && serial.text_field(u.variant[:])==variant {return serial.text_field(u.token[:])}
    }
    return ""
}

// ---------------------------------------------------------------- writing

doc_path :: proc(a:Assets,id:base.Asset_Id) -> string {
    if a.registry!=nil {
        if file,found:=asset.registry_find(a.registry,id);found {return file.path}
    }
    return fmt.tprintf("%016x%016x",id[0],id[1])
}

// Reading a whole source file remains possible while its imports are incomplete.
document_read :: proc(a:Assets,id:base.Asset_Id,node:string,out:^serial.Writer,source:string) -> string {
    file,found:=asset.registry_find(a.registry,id)
    if !found || file.kind!=asset.KIND_UI {return "expected an interface"}
    if node=="" && file.ui_source {
        bytes,e:=asset.registry_read(a.registry,file.path,context.temp_allocator)
        if e!=.None {return asset.error_text(e)}
        serial.write_bytes(out,bytes)
        return ""
    }
    r:ui.Records
    if !records_read(a,id,&r,context.temp_allocator) {return "the interface could not be loaded"}
    reading:=ui.Reading{allocator=context.temp_allocator}
    args:=Tree_Args{reading=&reading,assets=a,asset=id}
    root:=-1
    if node!="" {
        root=tree_row(&reading,&r,node,"node")
        if root<0 {return reading.problem}
    }
    libs:=doc_libs(&args,&r)
    texts:=texts_read(a,source)
    document_write(out,a.types,&r,root,libs[:],a,&texts,id)
    return ""
}

// Writes the document of the records: every token, named style, component and
// animation, or with root>=0 that node with what it holds and the styles and
// animations they take.
document_write :: proc(out:^serial.Writer,types:^asset.Types,r:^ui.Records,root:int,libs:[]ui.Doc_Lib={},a:Assets={},texts:^Texts=nil,id:base.Asset_Id={}) {
    first,last:=0,len(r.nodes)
    if root>=0 {first,last=root,root+ui.records_subtree(r.nodes[:],root)+1}
    styles:=make([]bool,len(r.styles),context.temp_allocator)
    anims:=make([]bool,len(r.anims),context.temp_allocator)
    if root<0 {
        for &s,i in styles {s=ui.records_style_named(r,i)}
        for &a in anims {a=true}
    } else {
        for &n in r.nodes[first:last] {
            s:=int(n.style)
            if base:=ui.records_style_base(r,s);base>=0 {s=base}
            if s<len(styles) && ui.records_style_named(r,s) {styles[s]=true}
            if n.anims==0 || int(n.anims)>len(r.anim_sets) {continue}
            set:=r.anim_sets[n.anims-1]
            for played in (^[len(ui.DOCUMENT_EVENTS)]ui.Anim)(&set)^ {if played>0 && int(played)<=len(anims) {anims[played-1]=true}}
        }
        // The parts of a group go with it; a group plays animations made before it.
        for i:=len(anims)-1;i>=0;i-=1 {
            a:=r.anims[i]
            if !anims[i] || a.kind==.Clip || u64(a.first)+u64(a.count)>u64(len(r.parts)) {continue}
            for part in r.parts[a.first:][:a.count] {if part>0 && int(part)<=len(anims) {anims[part-1]=true}}
        }
    }
    serial.write_u8(out,'{')
    comma:=false
    if id!={} && root<0 {
        buffer:[base.ASSET_ID_TEXT]u8
        serial.json_text(out,"id",base.asset_id_format(id,buffer[:]),true)
        comma=true
    }
    key :: proc(out:^serial.Writer,name:string,comma:^bool) {serial.json_key(out,name,!comma^);comma^=true}
    if root<0 {
        if len(r.components)>0 {
            key(out,"use",&comma);serial.write_u8(out,'[')
            for &c,i in r.components {
                if i>0 {serial.write_u8(out,',')}
                serial.text_write_string(out,doc_path(a,c.widget))
            }
            serial.write_u8(out,']')
        }
        if len(r.params)>0 {
            key(out,"params",&comma);serial.write_u8(out,'{')
            fields:=ui.DOC_PARAM_FIELDS
            for &p,i in r.params {
                if i>0 {serial.write_u8(out,',')}
                serial.json_key(out,serial.text_field(p.name[:]),true)
                node,param:=serial.text_field(p.node[:]),serial.text_field(p.param[:])
                switch {
                case param!="": serial.text_write_string(out,fmt.tprintf("%s.%s",node,param))
                case node=="":
                    key_name:=fields[p.field]
                    if ui.doc_param_collision(r,key_name) {key_name=fmt.tprintf(".%s",key_name)}
                    serial.text_write_string(out,key_name)
                case:           serial.text_write_string(out,fmt.tprintf("%s.%s",node,fields[p.field]))
                }
            }
            serial.write_u8(out,'}')
        }
        if len(r.tokens)>0 {
            key(out,"tokens",&comma);serial.write_u8(out,'{')
            for &t,i in r.tokens {
                if i>0 {serial.write_u8(out,',')}
                serial.json_key(out,serial.text_field(t.name[:]),true)
                if t.numeric {serial.json_number(out,t.number)} else {serial.text_write_string(out,doc_color_text(t.color))}
            }
            serial.write_u8(out,'}')
        }
    }
    key(out,"styles",&comma);serial.write_u8(out,'{')
    written:=false
    for wanted,row in styles {
        if !wanted || row<len(r.style_infos) && r.style_infos[row].from!=0 {continue}
        serial.json_key(out,records_style_name(r,row),!written)
        written=true
        document_style_write(out,types,r,row,true,a)
    }
    serial.write_u8(out,'}')
    key(out,"animations",&comma);serial.write_u8(out,'{')
    written=false
    for wanted,row in anims {
        if !wanted || r.anims[row].name[0]==0 {continue}
        serial.json_key(out,serial.text_field(r.anims[row].name[:]),!written)
        written=true
        document_anim_write(out,r,row)
    }
    serial.write_u8(out,'}')
    key(out,"nodes",&comma);serial.write_u8(out,'[')
    written=false
    w:=Doc_Write{out=out,types=types,r=r,libs=libs,assets=a,list=r.nodes[:],texts=texts}
    for &n,row in r.nodes[first:last] {
        if root<0 && n.parent>=0 || root>=0 && first+row!=root {continue}
        if written {serial.write_u8(out,',')}
        written=true
        document_node_write(&w,first+row)
    }
    serial.write_u8(out,']')
    serial.write_u8(out,'}')
}

// What the writer of a node needs.
Doc_Write :: struct {
    out:^serial.Writer,
    types:^asset.Types,
    r:^ui.Records,
    libs:[]ui.Doc_Lib,
    assets:Assets,
    list:[]ui.Tree_Node,
    texts:^Texts, // what the keys of its localized nodes say; nil: a document gives only their keys
}

// A style: what it extends, each key it sets, its states, variants and rules.
// With no extends every value it has that is not zero; with extends, what it
// sets itself.
document_style_write :: proc(out:^serial.Writer,types:^asset.Types,r:^ui.Records,row:int,named:bool,a:Assets={}) {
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
        used:=ui.records_style_users(r,row)>0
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
    doc_look_write(out,types,r,style,&info,ui.style_own_keys(&info),row,"",{},a,&first)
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

doc_rule_body_write :: proc(out:^serial.Writer,types:^asset.Types,r:^ui.Records,v:^ui.Tree_Style_Variant,row:int,a:Assets) {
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
doc_look_write :: proc(out:^serial.Writer,types:^asset.Types,r:^ui.Records,style:^ui.Node_Style,info:^ui.Tree_Style_Info,own:ui.Style_Keys,row:int,variant:string,states:ui.Style_States,a:Assets,first:^bool) {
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

doc_first :: proc(out:^serial.Writer,first:^bool,key:string) {
    serial.json_key(out,key,first^)
    first^=false
}

doc_font_write :: proc(out:^serial.Writer,r:^ui.Records,font:u8,a:Assets) {
    switch {
    case font==ui.FONT_MEDIUM:   serial.text_write_string(out,"medium")
    case font==ui.FONT_SEMIBOLD: serial.text_write_string(out,"semibold")
    case int(font)>=ui.FONT_TREE && int(font)-ui.FONT_TREE<len(r.fonts): serial.text_write_string(out,doc_path(a,r.fonts[int(font)-ui.FONT_TREE].font))
    case: serial.text_write_string(out,"regular")
    }
}

// A value as a document says it, from its bytes.
doc_key_write :: proc(out:^serial.Writer,types:^asset.Types,r:^ui.Records,a:Assets,key:ui.Style_Key,value:[]u8) {
    k:=ui.STYLE_KEYS[key]
    p:=raw_data(value)
    switch k.kind {
    case .Number:  serial.json_number(out,(^f32)(p)^)
    case .Color:   serial.text_write_string(out,doc_color_text((^ui.Color)(p)^))
    case .Enum:    serial.text_write_string(out,ui.doc_enum_text(any{p,k.type}))
    case .Flag:    serial.json_flag(out,(^bool)(p)^)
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

doc_vector_write :: proc(out:^serial.Writer,property:ui.Anim_Property,v:[4]f32) {
    v:=v
    #partial switch property {
    case .Scale: if v[0]==v[1] {serial.json_number(out,v[0])} else {serial.json_list(out,v[:2])}
    case .Offset: serial.json_list(out,v[:2])
    case .Color: serial.json_list(out,v[:4])
    case: serial.json_number(out,v[0])
    }
}

document_anim_write :: proc(out:^serial.Writer,r:^ui.Records,row:int) {
    anim:=r.anims[row]
    short:=doc_anim_short(r,row)
    serial.write_u8(out,'{')
    first:=true
    if anim.kind!=.Clip {serial.json_text(out,"kind",fmt.tprintf("%v",anim.kind),first);first=false}
    if short {
        tracks:=r.tracks[anim.first:][:anim.count]
        seconds:=r.keys[tracks[0].first_key+1].time
        ease:=r.keys[tracks[0].first_key+1].ease
        for t in tracks {
            serial.json_key(out,strings.to_lower(fmt.tprintf("%v",t.property),context.temp_allocator),first);first=false
            serial.write_u8(out,'[')
            doc_vector_write(out,t.property,r.keys[t.first_key].value)
            serial.write_u8(out,',')
            doc_vector_write(out,t.property,r.keys[t.first_key+1].value)
            serial.write_u8(out,']')
        }
        serial.json_key(out,"seconds");serial.json_number(out,seconds)
        if ease!=.Linear {serial.json_text(out,"ease",fmt.tprintf("%v",ease))}
    } else if anim.kind==.Clip {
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

// Whether an animation is a few fields: a clip whose tracks each go in a
// line from a value at 0 to one at the same time, with the same ease.
doc_anim_short :: proc(r:^ui.Records,row:int) -> bool {
    a:=r.anims[row]
    if a.kind!=.Clip || a.count==0 || u64(a.first)+u64(a.count)>u64(len(r.tracks)) {return false}
    seconds:f32
    ease:mm.Ease
    for t,i in r.tracks[a.first:][:a.count] {
        if t.key_count!=2 || u64(t.first_key)+2>u64(len(r.keys)) {return false}
        from,to:=r.keys[t.first_key],r.keys[t.first_key+1]
        if from.time!=0 || from.ease!=.Linear || from.interpolation!=.Linear || to.interpolation!=.Linear || from.tangents || to.tangents {return false}
        if i==0 {seconds,ease=to.time,to.ease} else if to.time!=seconds || to.ease!=ease {return false}
    }
    return true
}

// A node as its parent writes it: {name, kind, ... , children}.
document_node_write :: proc(w:^Doc_Write,row:int) {
    serial.write_u8(w.out,'{')
    document_node_body_write(w,row)
    serial.write_u8(w.out,'}')
}

// What a node says, without its braces.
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
    // A localized node says what its key says in the language texts are written in, and its key.
    text:=ui.records_text(r,n.text)
    if .Localized in n.flags {
        if said:=texts_text(w.texts,text,w.texts.languages[0]) if w.texts!=nil else "";said!="" {serial.json_text(out,"text",said)}
        serial.json_text(out,"key",text)
    } else if text!="" {serial.json_text(out,"text",text)}
    style:=int(n.style)
    if style==0 {
        // None, where a node without a style would take the one of its kind.
        if _,has:=ui.node_default_look(n.kind);has || ui.records_kind_style(r,n.kind)>=0 {serial.json_text(out,"style","")}
    } else if style<len(r.styles) {
        if ui.records_style_named(r,style) {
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
    end:=row+ui.records_subtree(w.list,row)
    children:=false
    for child in row+1..=end {
        if int(w.list[child].parent)!=row {continue}
        if !children {serial.json_key(out,"children");serial.write_u8(out,'[')} else {serial.write_u8(out,',')}
        children=true
        document_node_write(w,child)
    }
    if children {serial.write_u8(out,']')}
}

// What a use says of a parameter: what the instance or its override has.
doc_param_value :: proc(w:^Doc_Write,row:int,p:^ui.Tree_Param,slot:^ui.Tree_String=nil) -> (value:string,has:bool) {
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
    case .Text:  return ui.records_text(r,target.text),true
    case .Style:
        if int(target.style)<len(r.styles) && ui.records_style_named(r,int(target.style)) {return records_style_name(r,int(target.style)),true}
        return "",false
    case .Data,.Bind_Text,.Bind_Format,.Bind_Value,.Bind_Visible,.Bind_Selected,.Bind_Disabled,.Bind_Items,.Bind_Key,.Bind_Image,.Bind_Tint,.Bind_Variant,.Variant,.Action,.Tag,.Accepts:
        ref:=ui.doc_param_slot(target,p.field)^
        if slot!=nil {slot^=ref}
        return ui.records_text(r,ref),true
    }
    return "",false
}

// Whether a style without a name is the look a new node of the kind takes:
// what a node that says no style gets when it is written.
doc_is_kind_look :: proc(r:^ui.Records,row:int,kind:ui.Node_Kind) -> bool {
    look,has:=ui.node_default_look(kind)
    if !has || row>=len(r.styles) || r.styles[row]!=look || row<len(r.style_infos) && r.style_infos[row].extends[0]!=0 {return false}
    for &v in r.variants {if int(v.style)==row {return false}}
    return true
}

// Its image, with the texture by its path.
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
            case .Bindings:   append(&skip,"bind_text","bind_format","bind_value","bind_visible","bind_selected","bind_disabled","bind_items","bind_key","bind_image","bind_tint","bind_variant","data")
            case .Visibility: append(&skip,"selected","disabled")
            case .Variant:    append(&skip,"variant")
            case .Layer:      append(&skip,"layer")
            case .Clip:       append(&skip,"clip")
            case .Block:      append(&skip,"block")
            case .Values:     append(&skip,"index","count","choice","initial","navigate","back","limit","delay","range","particle","draw")
            case .Action:     append(&skip,"action","hold")
            case .Focus:      append(&skip,"nav","order","flags")
            case .Drag:       append(&skip,"tag","accepts","ghost")
            case .Float:      append(&skip,"float")
            }
        }
    }
    if n.kind!=.Component || .Values in n.component_fields {
        if name:=ui.records_text(r,n.choice_name);name!="" {
            serial.json_text(w.out,"choice",name)
        } else if n.choice_bool {
            serial.json_bool(w.out,"choice",n.choice!=0)
            append(&skip,"choice")
        }
    }
    for field in serial.schema_fields(&w.types.schema,node_type) {
        name:=field.name
        if slice.contains(skip[:],name) {continue}
        if slot:=ui.node_string_slot(&shown,name);slot!=nil {
            text:=ui.records_text(r,slot^)
            if text!=("jump" if n.kind==.Prompt && name=="action" else "") {serial.json_text(w.out,name,text)}
            slot^={}
        }
    }
    if shown.nav!={} && !slice.contains(skip[:],"nav") {
        serial.json_key(w.out,"nav");serial.write_u8(w.out,'[')
        for ref,i in shown.nav {
            if i>0 {serial.write_u8(w.out,',')}
            serial.text_write_string(w.out,ui.records_text(r,ref))
        }
        serial.write_u8(w.out,']')
        shown.nav={}
    }
    if shown.fields!={} {
        serial.json_key(w.out,"fields");serial.write_u8(w.out,'[')
        count:=len(shown.fields)
        for count>0 && shown.fields[count-1]=={} {count-=1}
        for f,i in shown.fields[:count] {
            if i>0 {serial.write_u8(w.out,',')}
            serial.write_u8(w.out,'{')
            serial.json_text(w.out,"name",ui.records_text(r,f.name),true)
            serial.json_text(w.out,"path",ui.records_text(r,f.path))
            serial.write_u8(w.out,'}')
        }
        serial.write_u8(w.out,']')
        shown.fields={}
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
        if at<0 || at>=len(r.grid_tracks) {continue}
        grid:=&r.grid_tracks[at]
        serial.json_key(out,axis==0?"grid_tracks":"row_tracks")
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

// ---------------------------------------------------------------- reading

// ---------------------------------------------------------------- paths

// Where a node of the records is in the document of the file, or of root.
doc_place :: proc(r:^ui.Records,row,root:int) -> string {
    if row==root {return "nodes[0]"}
    parent:=int(r.nodes[row].parent)
    at:=0
    for &n in r.nodes[:row] {at+=int(int(n.parent)==parent)}
    if parent<0 {return fmt.tprintf("nodes[%d]",at)}
    return fmt.tprintf("%s.children[%d]",doc_place(r,parent,root),at)
}

// What a use says, by the key of the document, that makes a node of its
// widget bind path: a parameter that gives it, or the data its @ paths start
// at. Empty: the widget binds it by itself.
doc_use_key :: proc(args:^Tree_Args,r:^ui.Records,use:int,path:string) -> string {
    n:=&r.nodes[use]
    lib:=ui.doc_lib_of(ui.doc_libs_slice(args),r.components[n.component-1].widget) if int(n.component)>0 && int(n.component)<=len(r.components) else nil
    data:=ui.records_text(r,n.data)
    from_data:=data!="" && (path==data || strings.has_prefix(path,fmt.tprintf("%s.",data)))
    if lib!=nil {
        for &p in lib.linked.params {
            if (p.field<.Data || p.field>.Bind_Variant) && p.field!=.Bind_Format {continue}
            target:=n
            if node:=serial.text_field(p.node[:]);node!="" {
                target=nil
                for &o in r.overrides {
                    if int(o.instance)==use && serial.text_field(o.node[:])==node {target=&o.values;break}
                }
            }
            if target==nil {continue}
            given:=ui.records_text(r,ui.doc_param_slot(target,p.field)^)
            if given==path || from_data && p.field==.Data && given==data {return serial.text_field(p.name[:])}
        }
    }
    return "data" if from_data else ""
}

// Whether the game has every path the nodes of the records bind (root>=0:
// that node and what it holds), as the game resolves them when it makes the
// interface (bind_check). False after failing the reading with each it lacks:
// where, the key, the path, what the game does not have there and what it
// has. Not checked, because only a use knows them: the paths that start with
// @, what a List of one holds and a text with one in its braces; and nothing
// is while the editor has the types of no game.
document_paths_check :: proc(args:^Tree_Args,r:^ui.Records,root:int) -> bool {
    info,a:=args.info,args.assets
    if info==nil || a.registry==nil {return true}
    data:=ui.records_data(r)
    imports,imported:=tree_imports(a,data)
    if !imported {return true}
    types:Bind_Types
    defer bind_types_free(&types)
    found:[BIND_PROBLEMS]Bind_Problem
    count:=bind_check(&types,context.allocator,a,info,data,imports,imported,found[:])
    last:=root+ui.records_subtree(r.nodes[:],root) if root>=0 else len(r.nodes)-1
    b:=strings.builder_make(args.reading.allocator)
    failed:=0
    path_error:=false
    for &problem in found[:count] {
        if problem.fault!=.Path && problem.fault!=.Template {continue}
        row:=problem.row if problem.row>=0 else problem.use
        if row<0 || row>=len(r.nodes) || root>=0 && (row<root || row>last) {continue}
        n:=&r.nodes[row]
        path:=serial.text_field(problem.path[:])
        key:=fmt.tprintf("bind_%s",ui.doc_enum_text(problem.binding))
        // A key is a field of the element of its List: where the node it holds starts.
        scope,scoped:=node_scope(info,r.nodes[:],r.text[:],row+1 if problem.binding==.Key else row)
        why:=path_why(info,scope,path,problem.takes) if scoped else "the game does not have it"
        if failed>0 {strings.write_string(&b,"; ")}
        failed+=1
        path_error||=problem.reason[0]==0
        fmt.sbprintf(&b,"%s '%s': ",doc_place(r,row,root),serial.text_field(n.name[:]))
        inner:=strings.trim_prefix(strings.trim_prefix(serial.text_field(problem.name[:]),serial.text_field(n.name[:])),"/")
        file:=doc_path(a,r.components[n.component-1].widget) if problem.use>=0 && int(n.component)>0 && int(n.component)<=len(r.components) else ""
        switch {
        case problem.reason[0]!=0: strings.write_string(&b,serial.text_field(problem.reason[:]))
        case problem.fault==.Template && problem.use>=0:
            fmt.sbprintf(&b,"the text of node '%s' of its widget %s names in braces a path the game does not have or cannot show",inner,file)
            if given:=ui.records_text(r,n.data);given!="" {
                fmt.sbprintf(&b," from the data '%s' this use gives its @ paths",given)
            } else {
                strings.write_string(&b,"; write that file with fields that name what the game has")
            }
        case problem.fault==.Template && problem.binding==.Format:
            fmt_text:=ui.records_text(r,n.bind_format)
            fmt.sbprintf(&b,"bind_format '%s': ",fmt_text)
            said:=false
            for name in text_field_names(fmt_text) {
                at:=text_field_of(r,n,name)
                field:=ui.records_text(r,n.fields[at].path) if at>=0 else name
                if scoped {
                    _,leaf,walked:=path_walk(info,scope,field)
                    if walked && type_fits(leaf,.Shown) {continue}
                    fmt.sbprintf(&b,"%s{{%s}}: %s","; " if said else "",name,path_why(info,scope,field,.Shown))
                    said=true
                }
            }
            if !said {strings.write_string(&b,"a placeholder has a missing bind_text or an unsupported format specifier")}
        case problem.fault==.Template:
            text:=ui.records_text(r,n.text)
            fmt.sbprintf(&b,"text '%s': ",text)
            said:=false
            for name in text_field_names(text) {
                at:=text_field_of(r,n,name)
                field:=ui.records_text(r,n.fields[at].path) if at>=0 else ""
                switch {
                case field=="":
                    fmt.sbprintf(&b,"%s{{%s}} has no path: fields gives one, as {{\"name\":\"%s\",\"path\":\"Component.field\"}}","; " if said else "",name,name)
                    said=true
                case scoped:
                    _,leaf,walked:=path_walk(info,scope,field)
                    if walked && type_fits(leaf,.Shown) {continue}
                    fmt.sbprintf(&b,"%sfields {{%s}} '%s': %s","; " if said else "",name,field,path_why(info,scope,field,.Shown))
                    said=true
                }
            }
            if !said {strings.write_string(&b,"a name in braces has a format after its colon that its value does not take")}
        case problem.use>=0:
            if given:=doc_use_key(args,r,row,path);given!="" {
                fmt.sbprintf(&b,"%s gives node '%s' of %s the %s '%s': %s",given,inner,file,key,path,why)
            } else {
                fmt.sbprintf(&b,"node '%s' of its widget %s has %s '%s': %s; write that file with a path the game has",inner,file,key,path,why)
            }
        case:
            fmt.sbprintf(&b,"%s '%s': %s",key,path,why)
        }
    }
    if failed==0 {return true}
    if !path_error {ui.reading_failf(args.reading,"%s. Nothing changed.",strings.to_string(b));return false}
    ui.reading_failf(args.reading,"%s. Nothing changed. Use ui.paths to find compatible bindings.",strings.to_string(b))
    return false
}
