package ui

import "core:fmt"
import "core:reflect"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "mirai:std/base"
import "mirai:std/serial"

// A .ui a document takes names from.
Doc_Lib :: struct {
    id:base.Asset_Id,
    name:string,
    data:Tree_Data,
    linked:Tree_Data, // linked with what it uses: its parameters, flat
}

DOCUMENT_NODE_KEYS :: [?]string{"name","kind","text","key","style","look","image","events","children","slot"}

DOCUMENT_EVENTS :: [?]string{"shown","hidden","clicked"}

DOC_STATES :: [?]struct{key:string,states:Style_States}{{"hover",{.Hovered}},{"focus",{.Focused}},{"pressed",{.Pressed}},{"disabled",{.Disabled}},{"selected",{.Selected}},{"over",{.Over}}}

// The fields a parameter of a widget can go to.
DOC_PARAM_FIELDS :: [Tree_Param_Field]string{.Text="text",.Style="style",.Data="data",.Bind_Text="bind_text",.Bind_Value="bind_value",.Bind_Visible="bind_visible",.Bind_Selected="bind_selected",.Bind_Disabled="bind_disabled",.Bind_Items="bind_items",.Bind_Key="bind_key",.Bind_Image="bind_image",.Bind_Tint="bind_tint",.Bind_Variant="bind_variant",.Variant="variant",.Action="action",.Tag="tag",.Accepts="accepts",.Bind_Format="bind_format"}

doc_failed :: proc(reading:^Reading,format:string,args:..any) -> bool {
    reading_failf(reading,format,..args)
    return false
}

doc_color_parse :: proc(text:string) -> (color:Color,ok:bool) {
    digits:=len(text)-1
    if len(text)<2 || text[0]!='#' || digits!=6 && digits!=8 {return}
    value,parsed:=strconv.parse_u64_of_base(text[1:],16)
    if !parsed {return}
    if digits==6 {value=value<<8|0xff}
    return Color{u8(value>>24),u8(value>>16),u8(value>>8),u8(value)},true
}

// The text of a JSON string, or empty and false.
doc_string :: proc(reading:^Reading,text:string) -> (value:string,ok:bool) {
    trimmed:=strings.trim_space(text)
    if trimmed=="" || trimmed[0]!='"' {return "",false}
    r:serial.Text_Reader
    serial.text_reader_init(&r,trimmed,reading.allocator)
    read:string
    read,ok=serial.text_string(&r)
    if !ok {return "",false}
    return strings.clone(read,reading.allocator),true
}

doc_number :: proc(text:string) -> (value:f32,ok:bool) {
    return strconv.parse_f32(strings.trim_space(text))
}

doc_bool :: proc(text:string) -> (value,ok:bool) {
    switch strings.trim_space(text) {
    case "true":  return true,true
    case "false": return false,true
    }
    return false,false
}

// The items of a JSON array, each the text of its value. of: what it is an
// array of, for the error.
doc_items :: proc(reading:^Reading,text,what:string,of:="") -> (items:[dynamic]string,ok:bool) {
    items=make([dynamic]string,reading.allocator)
    r:serial.Text_Reader
    serial.text_reader_init(&r,text,reading.allocator)
    if !serial.text_accept(&r,'[') {return items,doc_failed(reading,"%s must be an array%s%s",what," of " if of!="" else "",of)}
    for at:=0;!serial.text_accept(&r,']');at+=1 {
        if at>0 && !serial.text_accept(&r,',') {return items,tree_malformed(reading,&r)}
        serial.text_space(&r)
        start:=r.offset
        if !serial.text_skip(&r) {return items,tree_malformed(reading,&r)}
        append(&items,text[start:r.offset])
    }
    return items,true
}

// A number or a size in a style or a node: "grow", "fit", "50%", a number
// for fixed, or the object of a Size. A style may give the name of a token
// (token not empty).
doc_size_read :: proc(args:^Tree_Args,text,what:string,size:^Size) -> (token:string,ok:bool) {
    trimmed:=strings.trim_space(text)
    if value,is_number:=doc_number(trimmed);is_number {
        size^=fixed(value)
        return "",true
    }
    if word,is_text:=doc_string(args.reading,trimmed);is_text {
        switch word {
        case "grow":  size^=GROW;return "",true
        case "fit":   size^=FIT;return "",true
        }
        if strings.has_suffix(word,"%") {
            value,parsed:=doc_number(word[:len(word)-1])
            if !parsed {return "",doc_failed(args.reading,"%s: '%s' is no size: give a number for fixed, \"grow\", \"fit\" or \"50%%\"",what,word)}
            size^=percent(value/100)
            return "",true
        }
        return word,true
    }
    return "",tree_fields_read(args.reading,args.schema,Size,size,trimmed,what)
}

// An enum of a document: the name of a member of type, in any case, into
// the byte of value.
doc_enum_read :: proc(reading:^Reading,text,what:string,type:typeid,value:rawptr) -> bool {
    names:=reflect.enum_field_names(type)
    if word,is_text:=doc_string(reading,text);is_text {
        values:=reflect.enum_field_values(type)
        for name,i in names {
            if strings.equal_fold(name,word) {(^u8)(value)^=u8(values[i]);return true}
        }
    }
    lower:=make([dynamic]string,context.temp_allocator)
    for name in names {append(&lower,strings.to_lower(name,context.temp_allocator))}
    return doc_failed(reading,"%s: give one of %s",what,strings.join(lower[:],", ",context.temp_allocator))
}

doc_enum_text :: proc(value:$E) -> string {return strings.to_lower(fmt.tprintf("%v",value),context.temp_allocator)}

// The sides of a padding: a number, [x, y] or [left, top, right, bottom].
doc_padding_read :: proc(reading:^Reading,text,what:string,padding:^[4]f32) -> (token:string,ok:bool) {
    trimmed:=strings.trim_space(text)
    if value,is_number:=doc_number(trimmed);is_number {padding^=padding_all(value);return "",true}
    if word,is_text:=doc_string(reading,trimmed);is_text {return word,true}
    items:=doc_items(reading,trimmed,what) or_return
    values:[4]f32
    for item,i in items {
        if i>=4 {return "",doc_failed(reading,"%s: at most four numbers: left, top, right and bottom",what)}
        values[i],ok=doc_number(item)
        if !ok {return "",doc_failed(reading,"%s: give numbers",what)}
    }
    switch len(items) {
    case 2: padding^=padding_xy(values[0],values[1])
    case 4: padding^=values
    case:   return "",doc_failed(reading,"%s: give a number, [x, y] or [left, top, right, bottom]",what)
    }
    return "",true
}

doc_lib_of :: proc(libs:[]Doc_Lib,id:base.Asset_Id) -> ^Doc_Lib {
    for &lib in libs {if lib.id==id {return &lib}}
    return nil
}

// The file a kind names, of those a document takes names from; none: no kind.
doc_use_find :: proc(args:^Tree_Args,name:string) -> base.Asset_Id {
    if args.libs==nil {return {}}
    for &lib in args.libs {if lib.name==name {return lib.id}}
    return {}
}

doc_token_find :: proc(r:^Records,libs:[]Doc_Lib,name:string) -> (token:^Tree_Token) {
    for &t in r.tokens {if serial.text_field(t.name[:])==name {return &t}}
    for &lib in libs {
        for &t in lib.data.tokens {if serial.text_field(t.name[:])==name {return &t}}
    }
    return nil
}

// The row of the style called name: of this file, one that names a file it
// takes styles from (made the first time), or -1.
doc_style_row :: proc(args:^Tree_Args,r:^Records,name:string) -> int {
    if row:=tree_style_row(r,name);row>=0 {return row}
    if args.libs==nil {return -1}
    for &lib in args.libs {
        for &info in lib.data.style_infos {
            if serial.text_field(info.name[:])!=name {continue}
            row:=records_style_add(r,{},{},{from=u16(records_use_row(r,lib.id,lib.name)+1)})
            if row<0 {return -1}
            tree_text_set(r.style_infos[row].name[:],name)
            return row
        }
    }
    return -1
}

// A value of a style names a token: the one for that key, replaced. An empty
// token takes it away.
records_token_use :: proc(r:^Records,style:int,variant:string,states:Style_States,key:Style_Key,token:string) {
    for i:=len(r.token_uses)-1;i>=0;i-=1 {
        u:=&r.token_uses[i]
        if int(u.style)==style && u.states==states && u.key==key && serial.text_field(u.variant[:])==variant {ordered_remove(&r.token_uses,i)}
    }
    if token=="" {return}
    use:=Tree_Token_Use{style=u16(style),states=states,key=key}
    tree_text_set(use.variant[:],variant)
    tree_text_set(use.token[:],token)
    append(&r.token_uses,use)
}

// The color a key gives: #rrggbb, #rrggbbaa, or the name of a token of a color.
doc_color_value :: proc(args:^Tree_Args,r:^Records,text,what:string) -> (color:Color,token:string,ok:bool) {
    reading:=args.reading
    word,is_text:=doc_string(reading,text)
    if !is_text {return {},"",doc_failed(reading,"%s must be a color: #rrggbb, #rrggbbaa or the name of a token",what)}
    if len(word)>0 && word[0]=='#' {
        parsed:bool
        color,parsed=doc_color_parse(word)
        if !parsed {return {},"",doc_failed(reading,"%s: '%s' is no color: write #rrggbb or #rrggbbaa",what,word)}
        return color,"",true
    }
    t:=doc_token_find(r,doc_libs_slice(args),word)
    if t==nil {return {},"",doc_failed(reading,"%s names the token '%s', which is not declared in tokens or in a file this one uses",what,word)}
    if t.numeric {return {},"",doc_failed(reading,"%s names '%s', a token of a number",what,word)}
    return t.color,word,true
}

// The value of the token of a number that a key names.
doc_number_token :: proc(args:^Tree_Args,r:^Records,word,what:string) -> (number:f32,ok:bool) {
    t:=doc_token_find(r,doc_libs_slice(args),word)
    if t==nil || !t.numeric {return 0,doc_failed(args.reading,"%s names '%s', which is no number token",what,word)}
    return t.number,true
}

// The number a key gives; a style (r) can give the name of a token of a
// number, a node (r nil) cannot.
doc_number_value :: proc(args:^Tree_Args,r:^Records,text,what:string) -> (number:f32,token:string,ok:bool) {
    if value,is_number:=doc_number(text);is_number {return value,"",true}
    if r==nil {return 0,"",doc_failed(args.reading,"%s must be a number",what)}
    word,is_text:=doc_string(args.reading,text)
    if !is_text {return 0,"",doc_failed(args.reading,"%s must be a number or the name of a token",what)}
    number,ok=doc_number_token(args,r,word,what)
    return number,word,ok
}

// The key a name is: by itself, or with group a part of that object.
doc_key_find :: proc(group,name:string) -> (key:Style_Key,ok:bool) {
    for k,which in STYLE_KEYS {
        if k.group==group && k.name==name {return which,true}
    }
    return
}

// The names a document has for the values of a style, or with rule of a
// state: its keys and the objects of the others; with group, the parts of it.
doc_key_names :: proc(group:string,rule:bool) -> string {
    names:=make([dynamic]string,context.temp_allocator)
    for k in STYLE_KEYS {
        if rule && !k.rule {continue}
        name:=k.name if k.group==group else k.group if group=="" else ""
        if name!="" && !slice.contains(names[:],name) {append(&names,name)}
    }
    return strings.join(names[:],", ",context.temp_allocator)
}

// The group of fields of an instance or an override a field of a parameter is in.
doc_param_group :: proc(field:Tree_Param_Field) -> Node_Field {
    #partial switch field {
    case .Text:    return .Text
    case .Style:   return .Style
    case .Variant: return .Variant
    case .Action:  return .Action
    case .Tag,.Accepts: return .Drag
    }
    return .Bindings
}

// The text field of a node that a parameter of bind or data goes to; nil for text and style.
doc_param_slot :: proc(n:^Tree_Node,field:Tree_Param_Field) -> ^Tree_String {
    #partial switch field {
    case .Data:          return &n.data
    case .Bind_Text:     return &n.bind_text
    case .Bind_Format:   return &n.bind_format
    case .Bind_Value:    return &n.bind_value
    case .Bind_Visible:  return &n.bind_visible
    case .Bind_Selected: return &n.bind_selected
    case .Bind_Disabled: return &n.bind_disabled
    case .Bind_Items:    return &n.bind_items
    case .Bind_Key:      return &n.bind_key
    case .Bind_Image:    return &n.bind_image
    case .Bind_Tint:     return &n.bind_tint
    case .Bind_Variant:  return &n.bind_variant
    case .Variant:       return &n.variant
    case .Action:        return &n.action
    case .Tag:           return &n.tag
    case .Accepts:       return &n.accepts
    }
    return nil
}

// A node of a document, read in pre-order.
Document_Node :: struct {
    keys,values:[dynamic]string,
    path:string,  // where it is in the document, for errors
    name:string,  // as declared; empty: none
    kind:Node_Kind,
    widget:base.Asset_Id, // the file of a use
    parent:int,   // index of the node that holds it; -1: one of the top
    row:int,      // of the node of the file it is matched to; -1: a new one
}

// Prefixes the error of the reading with where it happened; false.
document_failed :: proc(reading:^Reading,what:string) -> bool {
    reading.problem=fmt.aprintf("%s: %s",what,reading.problem,allocator=reading.allocator)
    return false
}

document_row_of :: proc(r:^Records,name:string) -> int {
    for &n,i in r.nodes {if serial.text_field(n.name[:])==name {return i}}
    return -1
}

// Makes the records say what the document declares: with root>=0, that node
// and what it holds, and otherwise the whole file. Tokens and styles go
// first, since nodes take them by name; those it takes away, last. False
// after failing the reading, with where in the document.
tree_source_apply :: proc(args:^Tree_Args,r:^Records,root:int,text:string) -> (made,removed:int,ok:bool) {
    reading:=args.reading
    keys,values:=tree_object(reading,text,"document") or_return
    for key,i in keys {
        if slice.contains(keys[:i],key) {reading_failf(reading,"duplicate key '%s'",key);return}
    }
    if args.require_id && !slice.contains(keys[:],"id") {reading_fail(reading,"the interface has no id");return}
    if args.schema==nil {
        args.schema=new(serial.Schema,reading.allocator)
        if args.schema==nil {reading_broke(reading,READING_MEMORY);return}
        serial.schema_init(args.schema,reading.allocator)
    }
    use,params,tokens,styles,anims,nodes:string
    for key,i in keys {
        switch key {
        case "id":
            word,read:=doc_string(reading,values[i])
            id,valid:=base.asset_id_parse(word)
            if !read || !valid || id=={} || args.asset!={} && id!=args.asset {
                reading_fail(reading,"id must match the interface being edited")
                return
            }
            args.asset=id
        case "use":        use=values[i]
        case "params":     params=values[i]
        case "tokens":     tokens=values[i]
        case "styles":     styles=values[i]
        case "animations": anims=values[i]
        case "nodes":      nodes=values[i];args.declared_nodes=true
        case "components":
            reading_fail(reading,"document has no 'components': a component is a widget, a .ui of its own; write it as a file and name it in use")
            return
        case:
            reading_failf(reading,"document has no '%s'; it has id, use, params, tokens, styles, animations and nodes",key)
            return
        }
    }
    // What the document takes from other files, before any name is read.
    used:=make([dynamic]base.Asset_Id,reading.allocator)
    if use!="" {
        items,items_ok:=doc_items(reading,use,"use")
        if !items_ok {return}
        for item,i in items {
            path,is_text:=doc_string(reading,item)
            if !is_text {reading_failf(reading,"use[%d] must be the path of a .ui",i);return}
            what:=fmt.tprintf("use[%d]",i)
            named:=reading.assets
            if named.resolve==nil || args.load==nil {reading_failf(reading,"%s: no project to read '%s' from",what,path);return}
            id,problem:=named.resolve(named.user,path,".ui")
            if problem!="" {reading_failf(reading,"%s: %s",what,problem);return}
            if id==args.asset {reading_failf(reading,"use[%d]: a .ui takes names from other files, not from itself",i);return}
            if doc_lib_of(args.libs[:],id)==nil {
                lib,why:=args.load(args.user,id)
                if why!="" {reading_failf(reading,"%s: %s",what,why);return}
                append(args.libs,lib)
            }
            name:=doc_lib_of(args.libs[:],id).name
            for k in Node_Kind {if fmt.tprintf("%v",k)==name {reading_failf(reading,"use[%d]: a node kind goes by the name '%s'; give the file another",i,name);return}}
            for other,j in used {
                if other!=id && doc_lib_of(args.libs[:],other).name==name {reading_failf(reading,"use[%d]: '%s' goes by the name of use[%d]; a use names a widget by its file: give one another name",i,path,j);return}
            }
            append(&used,id)
            records_use_row(r,id,name)
        }
    }
    if tokens!="" && !doc_tokens_apply(reading,r,tokens) {return}
    gone_styles:=make([dynamic]string,reading.allocator)
    gone_anims:=make([dynamic]string,reading.allocator)
    if styles!="" {
        style_keys,style_values:=tree_object(reading,styles,"styles") or_return
        // Every name first, so that a style can extend one declared after it.
        for name,i in style_keys {
            if strings.trim_space(style_values[i])=="null" {continue}
            if tree_style_row(r,name)>=0 && r.style_infos[tree_style_row(r,name)].from==0 {continue}
            if name=="" || len(name)>=TREE_NAME_CAPACITY {reading_failf(reading,"styles.%s: a style has a name shorter than %d bytes",name,TREE_NAME_CAPACITY);return}
            info:=Tree_Style_Info{}
            tree_text_set(info.name[:],name)
            // A style of this name that was another file's becomes this one.
            if row:=tree_style_row(r,name);row>=0 {
                r.style_infos[row].from=0
            } else if records_style_add(r,{},{},info)<0 {
                reading_broke(reading,"the .ui holds no more styles");return
            }
        }
        for name,i in style_keys {
            what:=fmt.tprintf("styles.%s",name)
            if strings.trim_space(style_values[i])=="null" {append(&gone_styles,name);continue}
            style_args:=args^
            style_args.keys,style_args.values,ok=tree_object(reading,style_values[i],what)
            if !ok {return}
            if !document_style_apply(&style_args,r,tree_style_row(r,name),true) {ok=document_failed(reading,what);return}
        }
    }
    if anims!="" {
        anim_keys,anim_values:=tree_object(reading,anims,"animations") or_return
        for name,i in anim_keys {
            what:=fmt.tprintf("animations.%s",name)
            if strings.trim_space(anim_values[i])=="null" {append(&gone_anims,name);continue}
            if !document_anim_apply(args,r,name,anim_values[i]) {ok=document_failed(reading,what);return}
        }
    }
    if nodes!="" {
        made,removed=document_nodes_apply(args,r,root,nodes) or_return
    }
    for name in gone_anims {
        row:=-1
        for &a,i in r.anims {if serial.text_field(a.name[:])==name {row=i;break}}
        if row>=0 {records_anim_remove(r,row)}
    }
    for name in gone_styles {
        row:=tree_style_row(r,name)
        if row>=0 && !records_style_delete(r,row) {
            reading_failf(reading,"styles.%s: nodes still take it or change it; give them another style in the same document",name)
            return
        }
    }
    // A file the whole document no longer uses goes; while a node or a style
    // takes from it, that says so.
    if root<0 && use!="" {
        for i:=len(r.components)-1;i>=0;i-=1 {
            id:=r.components[i].widget
            if slice.contains(used[:],id) {continue}
            if !records_use_remove(r,i) {
                reading_failf(reading,"use: '%s' is not listed, but a node is a use of it or a style takes from it; change them in the same document",serial.text_field(r.components[i].name[:]))
                return
            }
        }
    }
    // A named style a node of the file takes is of the family of that node.
    if root<0 {
        for &n in r.nodes {doc_style_family(r,&n)}
        if params!="" && !document_params_apply(args,r,params) {return made,removed,false}
        if !document_widget_shape(reading,r) {return made,removed,false}
    }

    args.declared_nodes=nodes!=""
    return made,removed,true
}

doc_style_family :: proc(r:^Records,n:^Tree_Node) {
    if int(n.style)>0 && int(n.style)<len(r.style_infos) && records_style_named(r,int(n.style)) {r.style_infos[n.style].family=style_family(n.kind)}
}

doc_tokens_apply :: proc(reading:^Reading,r:^Records,text:string) -> bool {
    keys,values:=tree_object(reading,text,"tokens") or_return
    for name,i in keys {
        row:=-1
        for &t,j in r.tokens {if serial.text_field(t.name[:])==name {row=j;break}}
        value:=strings.trim_space(values[i])
        if value=="null" {
            if row>=0 {ordered_remove(&r.tokens,row)}
            continue
        }
        token:Tree_Token
        if name=="" || len(name)>=TREE_NAME_CAPACITY {reading_failf(reading,"tokens.%s: a token has a name shorter than %d bytes",name,TREE_NAME_CAPACITY);return false}
        tree_text_set(token.name[:],name)
        if number,is_number:=doc_number(value);is_number {
            token.numeric,token.number=true,number
        } else if word,is_text:=doc_string(reading,value);is_text {
            color,parsed:=doc_color_parse(word)
            if !parsed {reading_failf(reading,"tokens.%s: '%s' is no color: write #rrggbb or #rrggbbaa",name,word);return false}
            token.color=color
        } else {
            reading_failf(reading,"tokens.%s must be a number or a color, #rrggbb or #rrggbbaa",name)
            return false
        }
        if row>=0 {r.tokens[row]=token} else {append(&r.tokens,token)}
    }
    return true
}

// A style as the document declares it, at row: what it extends, its values,
// states, variants and rules. named false for a look of a node.
document_style_apply :: proc(args:^Tree_Args,r:^Records,row:int,named:bool) -> bool {
    reading:=args.reading
    if row>=len(r.style_infos) {resize(&r.style_infos,len(r.styles))}
    info:=&r.style_infos[row]
    r.styles[row]={}
    info.defaults,info.extends,info.sets,info.layout,info.layout_keys,info.blur={},{},{},{},{},0
    for i:=len(r.variants)-1;i>=0;i-=1 {if int(r.variants[i].style)==row {ordered_remove(&r.variants,i)}}
    for i:=len(r.token_uses)-1;i>=0;i-=1 {if int(r.token_uses[i].style)==row {ordered_remove(&r.token_uses,i)}}
    style:=&r.styles[row]
    for key,i in args.keys {
        value:=args.values[i]
        switch key {
        case "family":
            if !named {reading_fail(reading,"family: a look is of the family of its node");return false}
            text,_,read:=tree_arg_string(args,"family")
            if !read {return false}
            known:=false
            for f in Style_Family {if fmt.tprintf("%v",f)==text {info.family,known=f,true}}
            if !known {reading_failf(reading,"family '%s' is none of Box, Text, Control",text);return false}
        case "extends":
            word,is_text:=doc_string(reading,value)
            if !is_text {reading_fail(reading,"extends must be the name of a style");return false}
            tree_text_set(info.extends[:],word)
        case "defaults","hover","focus","pressed","disabled","selected","over","variants","rules":
        case:
            if !doc_style_value_apply(args,r,row,style,info,&info.sets,"",{},key,value) {return false}
        }
    }
    if ext:=serial.text_field(info.extends[:]);ext!="" {
        if doc_style_known(args,r,ext)<0 {reading_failf(reading,"extends: '%s' is no style of this file or of a file it uses",ext);return false}
        // A look is the override of a style of the file: one another file
        // lends has a row here too, made the first time.
        if !named {
            if doc_style_row(args,r,ext)<0 {reading_brokef(reading,"the .ui holds no more styles");return false}
            info=&r.style_infos[row]
        }
    }
    if text,found:=tree_arg(args,"defaults");found {
        kinds,read:=tree_kinds_read(reading,text,info.family)
        if !read {return false}
        records_kind_style_set(r,row,kinds)
    }
    for s in DOC_STATES {
        text,found:=tree_arg(args,s.key)
        if !found {continue}
        rule_keys,rule_values:=tree_object(reading,text,s.key) or_return
        rule:=doc_rule_row(r,row,"",s.states)
        if !doc_rule_apply(args,r,row,rule,rule_keys,rule_values,s.key) {return document_failed(reading,s.key)}
    }
    if text,found:=tree_arg(args,"variants");found {
        keys,values:=tree_object(reading,text,"variants") or_return
        for name,i in keys {
            what:=fmt.tprintf("variants.%s",name)
            rule_keys,rule_values:=tree_object(reading,values[i],what) or_return
            rule:=doc_rule_row(r,row,name,{})
            if !doc_rule_apply(args,r,row,rule,rule_keys,rule_values,what) {return document_failed(reading,what)}
        }
    }
    if text,found:=tree_arg(args,"rules");found {
        items:=doc_items(reading,text,"rules") or_return
        for item,at in items {
            what:=fmt.tprintf("rules[%d]",at)
            rule_keys,rule_values:=tree_object(reading,item,what) or_return
            rule_args:=args^
            rule_args.keys,rule_args.values=rule_keys,rule_values
            variant,_,variant_ok:=tree_arg_string(&rule_args,"variant")
            if !variant_ok {return false}
            states:Style_States
            if states_text,has:=tree_arg(&rule_args,"states");has {
                names:=doc_items(reading,states_text,what) or_return
                for name_item in names {
                    state_name,is_text:=doc_string(reading,name_item)
                    known:=false
                    for state in Style_State {if is_text && fmt.tprintf("%v",state)==state_name {states+={state};known=true}}
                    if !known {reading_failf(reading,"%s.states: '%s' is none of Selected, Hovered, Focused, Over, Pressed, Disabled",what,state_name);return false}
                }
            }
            look_keys:=make([dynamic]string,reading.allocator)
            look_values:=make([dynamic]string,reading.allocator)
            for key,i in rule_keys {
                switch key {
                case "variant","states":
                case: append(&look_keys,key);append(&look_values,rule_values[i])
                }
            }
            rule:=doc_rule_row(r,row,variant,states)
            if !doc_rule_apply(args,r,row,rule,look_keys,look_values,what) {return document_failed(reading,what)}
        }
    }
    return true
}

// Whether a style of this name exists; -1: none.
doc_style_known :: proc(args:^Tree_Args,r:^Records,name:string) -> int {
    if row:=tree_style_row(r,name);row>=0 {return row}
    if args.libs==nil {return -1}
    for &lib in args.libs {
        for &info,i in lib.data.style_infos {if serial.text_field(info.name[:])==name {return i}}
    }
    return -1
}

// The rule of a style for a variant and states, made the first time.
doc_rule_row :: proc(r:^Records,style:int,variant:string,states:Style_States) -> int {
    for &v,i in r.variants {
        if int(v.style)==style && v.states==states && serial.text_field(v.variant[:])==variant {return i}
    }
    rule:=Tree_Style_Variant{style=u16(style),states=states}
    tree_text_set(rule.variant[:],variant)
    append(&r.variants,rule)
    return len(r.variants)-1
}

// The keys of a state, a variant or a rule of the style at row.
doc_rule_apply :: proc(args:^Tree_Args,r:^Records,style,rule:int,keys,values:[dynamic]string,what:string) -> bool {
    reading:=args.reading
    rule_args:=args^
    rule_args.keys,rule_args.values=keys,values
    own:Style_Keys
    v:=&r.variants[rule]
    variant:=strings.clone(serial.text_field(v.variant[:]),reading.allocator)
    states:=v.states
    for key,i in keys {
        if key=="extends" {
            word,is_text:=doc_string(reading,values[i])
            found:Style_States
            ok:=false
            for s in DOC_STATES {if is_text && s.key==word {found,ok=s.states,true}}
            if !ok {reading_failf(reading,"extends: '%s' is no state; it has hover, focus, pressed, disabled, selected and over",word);return false}
            r.variants[rule].extends=found
            continue
        }
        if !doc_style_value_apply(&rule_args,r,style,&r.variants[rule].patch.values,nil,&own,variant,states,key,values[i]) {return false}
    }
    v=&r.variants[rule]
    if v.extends!={} {
        found:=false
        for &other in r.variants {found||=int(other.style)==style && other.states==v.extends && other.variant==v.variant}
        if !found {reading_failf(reading,"extends: the style has no rule for that state; declare it in the same document");return false}
    }
    v.own=own
    v.patch.fields=style_keys_fields(own)
    return true
}

// One key of a look by the name a document gives it, or the object of its
// parts: those it does not name stay as the base has them. own gets what it sets.
doc_style_value_apply :: proc(args:^Tree_Args,r:^Records,row:int,style:^Node_Style,info:^Tree_Style_Info,own:^Style_Keys,variant:string,states:Style_States,key,value:string) -> bool {
    reading:=args.reading
    is_rule:=info==nil
    if which,found:=doc_key_find("",key);found {
        return doc_style_key_apply(args,r,row,style,info,own,variant,states,which,key,value)
    }
    parts:=doc_key_names(key,false)
    if parts=="" {
        if is_rule {
            reading_failf(reading,"a state has no '%s'; it has %s and extends",key,doc_key_names("",true))
            return false
        }
        reading_failf(reading,"a style has no '%s'; it has extends, %s, hover, focus, pressed, disabled, selected, over, variants and rules",key,doc_key_names("",false))
        return false
    }
    keys,values:=tree_object(reading,value,key) or_return
    for part,i in keys {
        which,found:=doc_key_find(key,part)
        if !found {
            reading_failf(reading,"%s has no '%s'; it has %s",key,part,parts)
            return false
        }
        if !doc_style_key_apply(args,r,row,style,info,own,variant,states,which,fmt.tprintf("%s.%s",key,part),values[i]) {return false}
    }
    return true
}

// One value of a look, by its key. what: where the document says it.
doc_style_key_apply :: proc(args:^Tree_Args,r:^Records,row:int,style:^Node_Style,info:^Tree_Style_Info,own:^Style_Keys,variant:string,states:Style_States,key:Style_Key,what,value:string) -> bool {
    if info==nil && !STYLE_KEYS[key].rule {
        reading_failf(args.reading,"a state does not set %s: it goes in the style",what)
        return false
    }
    own^+={key}
    token:=doc_key_read(args,r,key,what,value,style_value(style,info,key)) or_return
    if key==.Shadow_Color {style.shadow=style.shadow_color[3]>0}
    if token!="" {records_token_use(r,row,variant,states,key,token)}
    return true
}

// One value by its key, into its bytes: of a style (r), which can give the
// name of a token of a number or of a color and says so in token, or of a
// node (r nil), which cannot. False after failing the reading.
doc_key_read :: proc(args:^Tree_Args,r:^Records,key:Style_Key,what,text:string,value:[]u8) -> (token:string,ok:bool) {
    reading:=args.reading
    k:=STYLE_KEYS[key]
    p:=raw_data(value)
    trimmed:=strings.trim_space(text)
    switch k.kind {
    case .Number:
        number:f32
        number,token=doc_number_value(args,r,trimmed,what) or_return
        (^f32)(p)^=number
    case .Color:
        color:Color
        color,token=doc_color_value(args,r,trimmed,what) or_return
        (^Color)(p)^=color
    case .Enum:
        return "",doc_enum_read(reading,trimmed,what,k.type,p)
    case .Flag:
        on,is_bool:=doc_bool(trimmed)
        if !is_bool {return "",doc_failed(reading,"%s must be true or false",what)}
        (^bool)(p)^=on
    case .Count:
        most:=f32(max(u16)) if k.size==size_of(u16) else f32(max(u8))
        number,is_number:=doc_number(trimmed)
        if !is_number || number<0 || number>most || number!=f32(int(number)) {return "",doc_failed(reading,"%s must be a whole number from 0 to %g",what,most)}
        if k.size==size_of(u16) {(^u16)(p)^=u16(number)} else {(^u8)(p)^=u8(number)}
    case .Corners:
        corners:=(^[4]f32)(p)
        if number,is_number:=doc_number(trimmed);is_number {
            corners^={number,number,number,number}
        } else if word,is_text:=doc_string(reading,trimmed);is_text {
            number:=doc_number_token(args,r,word,what) or_return
            corners^,token={number,number,number,number},word
        } else {
            items:=doc_items(reading,trimmed,what) or_return
            if len(items)!=4 {return "",doc_failed(reading,"%s: give a number, a token or four numbers",what)}
            for item,i in items {
                number,is_number:=doc_number(item)
                if !is_number {return "",doc_failed(reading,"%s: give numbers",what)}
                corners[i]=number
            }
        }
    case .Sides:
        sides:=(^[4]f32)(p)
        word:=doc_padding_read(reading,trimmed,what,sides) or_return
        if word!="" {
            if r==nil {return "",doc_failed(reading,"%s: '%s': on a node give numbers; a token goes in a style",what,word)}
            number:=doc_number_token(args,r,word,what) or_return
            sides^,token=padding_all(number),word
        }
    case .Size:
        size:=(^Size)(p)
        word:=doc_size_read(args,trimmed,what,size) or_return
        if word!="" {
            if r==nil {return "",doc_failed(reading,"%s: '%s' is no size: on a node give a number, \"grow\", \"fit\" or \"50%%\"; a token goes in a style",what,word)}
            number:=doc_number_token(args,r,word,what) or_return
            size^,token=fixed(number),word
        }
    case .Font:
        word,is_text:=doc_string(reading,trimmed)
        if !is_text {return "",doc_failed(reading,"%s must be regular, medium, semibold, or the path of a .font",what)}
        font:=(^u8)(p)
        switch word {
        case "regular":  font^=FONT_REGULAR
        case "medium":   font^=FONT_MEDIUM
        case "semibold": font^=FONT_SEMIBOLD
        case:
            named:=reading.assets
            if named.resolve==nil {return "",doc_failed(reading,"%s: no project to read '%s' from",what,word)}
            id,problem:=named.resolve(named.user,word,".font")
            if problem!="" {return "",doc_failed(reading,"%s: %s",what,problem)}
            at:=-1
            for &f,i in r.fonts {if f.font==id {at=i}}
            if at<0 {append(&r.fonts,Tree_Font{font=id});at=len(r.fonts)-1}
            font^=u8(FONT_TREE+at)
        }
    case .Program:
        word,is_text:=doc_string(reading,trimmed)
        if !is_text {return "",doc_failed(reading,"%s must be the name of a ui program",what)}
        tree_text_set(value,word)
    case .Numbers:
        numbers:=(^[4]f32)(p)
        items:=doc_items(reading,trimmed,what) or_return
        for item,i in items {
            if i>=len(numbers) {break}
            number,is_number:=doc_number(item)
            if !is_number {return "",doc_failed(reading,"%s: give numbers",what)}
            numbers[i]=number
        }
    case .Sounds:
        sounds:=(^[Sound_Cue]base.Asset_Id)(p)
        cues,paths:=tree_object(reading,trimmed,what) or_return
        for name,i in cues {
            cue:Sound_Cue
            known:=false
            for c in Sound_Cue {if doc_enum_text(c)==name {cue,known=c,true}}
            if !known {return "",doc_failed(reading,"%s has no '%s'; it has show, hide, hover, focus, press and change",what,name)}
            path,_:=doc_string(reading,paths[i])
            named:=reading.assets
            if named.resolve==nil {return "",doc_failed(reading,"%s.%s: no project to read '%s' from",what,name,path)}
            id,problem:=named.resolve(named.user,path,".sound")
            if problem!="" {return "",doc_failed(reading,"%s.%s: %s",what,name,problem)}
            sounds[cue]=id
        }
    }
    return token,true
}

doc_libs_slice :: proc(args:^Tree_Args) -> []Doc_Lib {
    if args.libs==nil {return nil}
    return args.libs[:]
}

// An animation as the document declares it: a few fields (a property from one
// value to another), or its tracks or parts. One the file has keeps its row,
// so the events that play it still do.
document_anim_apply :: proc(args:^Tree_Args,r:^Records,name,text:string) -> bool {
    reading:=args.reading
    anim:=args^
    keys,values:=tree_object(reading,text,"the animation") or_return
    properties:=[Anim_Property]string{.Offset="offset",.Scale="scale",.Rotation="rotation",.Opacity="opacity",.Color="color",.Value="value",.Frame="frame",.Reveal="reveal"}
    short_tracks:=strings.builder_make(reading.allocator)
    seconds:=f32(-1)
    ease:="Linear"
    short:=false
    fixed_keys:=make([dynamic]string,reading.allocator)
    fixed_values:=make([dynamic]string,reading.allocator)
    for key,i in keys {
        property:Anim_Property
        known:=false
        for member in Anim_Property {if properties[member]==key {property,known=member,true}}
        switch {
        case known:
            short=true
            items:=doc_items(reading,values[i],key) or_return
            if len(items)!=2 {reading_failf(reading,"%s must be [from, to]",key);return false}
            if strings.builder_len(short_tracks)>0 {strings.write_byte(&short_tracks,',')}
            from:=doc_vector_read(reading,items[0],property) or_return
            to:=doc_vector_read(reading,items[1],property) or_return
            fmt.sbprintf(&short_tracks,`{{"property":"%v","keys":[{{"time":0,"value":[%g,%g,%g,%g]}},{{"time":%%SECONDS%%,"value":[%g,%g,%g,%g],"ease":"%%EASE%%"}}]}}`,property,from[0],from[1],from[2],from[3],to[0],to[1],to[2],to[3])
        case key=="seconds":
            number,ok:=doc_number(values[i])
            if !ok {reading_fail(reading,"seconds must be a number");return false}
            seconds=number
        case key=="ease":
            word,is_text:=doc_string(reading,values[i])
            if !is_text {reading_fail(reading,"ease must be the name of an ease of std/math, as Linear, Cubic_Out or Back_Out");return false}
            ease=word
        case key=="kind" || key=="loop" || key=="tracks" || key=="parts":
            append(&fixed_keys,key);append(&fixed_values,values[i])
        case:
            reading_failf(reading,"an animation has no '%s'; it has offset, scale, rotation, opacity, color, width, height, value, frame, reveal, seconds, ease, kind, loop, tracks and parts",key)
            return false
        }
    }
    for &a,row in r.anims {
        if serial.text_field(a.name[:])==name {
            records_anim_contents_drop(r,row)
            r.anims[row]={name=r.anims[row].name}
            break
        }
    }
    anim.keys,anim.values=fixed_keys,fixed_values
    append(&anim.keys,"name")
    append(&anim.values,fmt.tprintf("%q",name))
    if short {
        if seconds<0 {seconds=0.2}
        text:=strings.to_string(short_tracks)
        text,_=strings.replace_all(text,"%SECONDS%",fmt.tprintf("%g",seconds),reading.allocator)
        text,_=strings.replace_all(text,"%EASE%",ease,reading.allocator)
        append(&anim.keys,"tracks")
        append(&anim.values,fmt.tprintf("[%s]",text))
    }
    return tree_anim_apply(&anim,r)>=0
}

doc_vector_read :: proc(reading:^Reading,text:string,property:Anim_Property) -> (v:[4]f32,ok:bool) {
    trimmed:=strings.trim_space(text)
    if number,is_number:=doc_number(trimmed);is_number {
        v={number,0,0,0}
        if property==.Scale {v[1]=number}
        return v,true
    }
    items:=doc_items(reading,trimmed,"the value") or_return
    for item,i in items {
        if i>=4 {break}
        n,parsed:=doc_number(item)
        if !parsed {reading_fail(reading,"give numbers");return v,false}
        v[i]=n
    }
    return v,true
}

// Reads the nodes of an array in pre-order, each after the node that holds it.
document_nodes_read :: proc(args:^Tree_Args,r:^Records,text:string,parent:int,path:string,out:^[dynamic]Document_Node) -> bool {
    reading:=args.reading
    items:=doc_items(reading,text,path,"nodes") or_return
    for item,at in items {
        d:=Document_Node{path=fmt.aprintf("%s[%d]",path,at,allocator=reading.allocator),parent=parent,row=-1}
        ok:bool
        d.keys,d.values,ok=tree_object(reading,item,d.path)
        if !ok {return false}
        node_args:=args^
        node_args.keys,node_args.values=d.keys,d.values
        name,_,named:=tree_arg_string(&node_args,"name")
        if !named {return document_failed(reading,d.path)}
        if len(name)>=TREE_NAME_CAPACITY || strings.index_byte(name,0)>=0 {return doc_failed(reading,"invalid node name") }
        d.name=name
        if _,has_widget:=tree_arg(&node_args,"widget");has_widget {reading_failf(reading,"%s.widget: name the file in use and the widget by the name of its file in kind",d.path);return false}
        kind_text,has_kind,kind_ok:=tree_arg_string(&node_args,"kind")
        if !kind_ok {return document_failed(reading,d.path)}
        if !has_kind {reading_failf(reading,"%s: kind is required: a Node_Kind or the name of a widget the document uses",d.path);return false}
        known:bool
        for k in Node_Kind {if k!=.Component && fmt.tprintf("%v",k)==kind_text {d.kind,known=k,true}}
        if !known {
            d.widget=doc_use_find(args,kind_text)
            if d.widget=={} {
                reading_failf(reading,"%s: kind '%s' is no Node_Kind and no widget of a file this one uses; use names a file, and its name without folder or extension is the kind",d.path,kind_text)
                return false
            }
            d.kind=.Component
        }
        if children,found:=tree_arg(&node_args,"children");found {
            index:=len(out)
            append(out,d)
            if !document_nodes_read(args,r,children,index,fmt.tprintf("%s.children",d.path),out) {return false}
            continue
        }
        append(out,d)
    }
    return true
}

// Whether the node at row is of what a document node declares.
document_same_kind :: proc(r:^Records,row:int,d:^Document_Node) -> bool {
    n:=&r.nodes[row]
    if n.kind!=d.kind {return false}
    if n.kind!=.Component {return true}
    template:=int(n.component)-1
    if template<0 || template>=len(r.components) {return false}
    return r.components[template].widget==d.widget
}

// The nodes of the file, or of root, become those of the document: matched
// named nodes keep their overrides when the kind matches.
document_nodes_apply :: proc(args:^Tree_Args,r:^Records,root:int,text:string) -> (made,removed:int,ok:bool) {
    reading:=args.reading
    decls:=make([dynamic]Document_Node,reading.allocator)
    if !document_nodes_read(args,r,text,-1,"nodes",&decls) {return}
    first,last:=0,len(r.nodes)
    top:=-1 // the parent of the nodes at the top of the document
    if root>=0 {
        first,last=root,root+records_subtree(r.nodes[:],root)+1
        tops:=0
        for &d in decls {tops+=int(d.parent<0)}
        if tops!=1 {reading_fail(reading,"nodes: with node, the document declares that node alone, and what it holds as its children");return}
        top=int(r.nodes[root].parent)
    }
    // Keep the rows referenced by overrides while replacing the declared range in one pass.
    delta:=len(decls)-(last-first)
    rows,err:=make([dynamic]Tree_Node,len(r.nodes)+delta,r.allocator)
    if err!=nil {reading_broke(reading,READING_MEMORY);return}
    defer if raw_data(r.nodes)!=raw_data(rows) {delete(rows)}
    copy(rows[:first],r.nodes[:first])
    copy(rows[last+delta:],r.nodes[last:])
    for &n in rows[last+delta:] {if int(n.parent)>=last {n.parent+=i32(delta)}}
    moved,memory:=make([]int,last-first,reading.allocator)
    if memory!=nil {reading_broke(reading,READING_MEMORY);return}
    for &at in moved {at=-1}
    for &d,i in decls {
        parent:=top if d.parent<0 else first+d.parent
        match:=-1
        if d.name!="" {
            for &other in decls[:i] {
                if other.name!=d.name {continue}
                reading_failf(reading,"%s.name: '%s' is declared twice, first at %s; names are unique in a file: rename one of them (as '%s_2')",d.path,d.name,other.path,d.name)
                return
            }
            match=document_row_of(r,d.name)
            if match>=0 && (match<first || match>=last) {
                reading_failf(reading,"%s.name: the node '%s' is outside the part this write declares; names are unique in a file",d.path,d.name)
                return
            }
        } else if d.parent<0 || decls[d.parent].row>=0 {
            // Unnamed nodes match in order within the same parent.
            holder:=top if d.parent<0 else decls[d.parent].row
            for row in first..<last {
                if moved[row-first]<0 && r.nodes[row].name[0]==0 && int(r.nodes[row].parent)==holder && document_same_kind(r,row,&d) {match=row;break}
            }
        }
        if d.parent<0 && root>=0 {
            match=root
            if !document_same_kind(r,root,&d) {reading_failf(reading,"%s.kind: a node keeps its kind; write the node that holds it to put another in its place",d.path);return}
        }
        n:=&rows[first+i]
        if match>=0 && moved[match-first]<0 && document_same_kind(r,match,&d) {
            n^=r.nodes[match]
            d.row,moved[match-first]=match,first+i
        } else {
            made+=1
            n.kind=d.kind
            if d.kind==.Component {n.component=u16(records_use_row(r,d.widget,doc_lib_of(args.libs[:],d.widget).name)+1)}
        }
        n.parent=i32(parent)
        if d.name!="" || first+i!=root {tree_text_set(n.name[:],d.name)}
        if d.parent>=0 {
            kind:=rows[parent].kind
            if kind!=.Component && !node_kind_holds(kind) {reading_failf(reading,"%s: parent: a %v holds no nodes",d.path,kind);return}
            if kind==.List && first+i!=parent+1 {reading_failf(reading,"%s: parent: a List holds one node, the one it builds per element; put a Box there to hold more",d.path);return}
        }
    }
    for i:=len(r.overrides)-1;i>=0;i-=1 {
        o:=&r.overrides[i]
        row:=int(o.instance)
        if row<first {continue}
        if row>=last {o.instance=u32(row+delta);continue}
        if at:=moved[row-first];at>=0 {o.instance=u32(at)} else {ordered_remove(&r.overrides,i)}
    }
    removed=made-delta
    delete(r.nodes)
    r.nodes=rows
    for &d,i in decls {
        if !document_node_apply(args,r,first+i,&d) {ok=document_failed(reading,d.path);return}
    }
    return made,removed,true
}

// A node with a key is Localized: its text in the file is the key, and the
// text the document gives is what the key says in the language texts are
// written in, set in the texts of the reading. An empty key is made from
// that text (texts_key).
doc_node_key_apply :: proc(args:^Tree_Args,r:^Records,n:^Tree_Node,d:^Document_Node) -> bool {
    node_args:=args^
    node_args.keys,node_args.values=d.keys,d.values
    key,localized,read:=tree_arg_string(&node_args,"key")
    if !read || !localized {return read}
    if args.localize!=nil {
        problem:string
        key,problem=args.localize(args.user,key,records_text(r,n.text))
        if problem!="" {return doc_failed(args.reading,"key: %s",problem)}
    } else if key=="" {return doc_failed(args.reading,"a localized node needs a key")}
    records_text_set(r,&n.text,key)
    n.flags+={.Localized}
    return true
}

// The Node_Field a flat key of an instance sets.
doc_instance_field :: proc(key:string) -> (field:Node_Field,ok:bool) {
    switch key {
    case "text","fields":  return .Text,true
    case "style","look":   return .Style,true
    case "image":          return .Image,true
    case "events":         return .Animations,true
    case "float":          return .Float,true
    case "layer":          return .Layer,true
    case "clip":           return .Clip,true
    case "block":          return .Block,true
    case "selected","disabled": return .Visibility,true
    case "variant":        return .Variant,true
    case "index","count","choice","initial","navigate","back","limit","delay","range","particle","draw": return .Values,true
    case "action","hold":  return .Action,true
    case "nav","order","flags": return .Focus,true
    case "tag","accepts","ghost": return .Drag,true
    case "bind_text","bind_format","bind_value","bind_visible","bind_selected","bind_disabled","bind_items","bind_key","bind_image","bind_tint","bind_variant","data": return .Bindings,true
    }
    if _,is_layout:=doc_layout_key(key);is_layout {return .Layout,true}
    return .Text,false
}

// The key of a layout a name is: width and the others, of a node or a style.
doc_layout_key :: proc(name:string) -> (which:Style_Key,ok:bool) {
    which=doc_key_find("",name) or_return
    return which,which in LAYOUT_KEYS
}

// The node at row (of the records' tree) becomes what d declares: what it
// does not give is that of a new node of its kind. It keeps what ties it to
// the file: as an instance, the overrides of it.
document_node_apply :: proc(args:^Tree_Args,r:^Records,row:int,d:^Document_Node) -> bool {
    reading:=args.reading
    n:=&r.nodes[row]
    old:=n^
    fresh:=node_default(old.kind)
    if old.kind==.Prompt {records_text_set(r,&fresh.action,"jump")}
    fresh.parent,fresh.name,fresh.component=old.parent,old.name,old.component
    if !slice.contains(d.keys[:],"grid_tracks") {records_grid_tracks_drop(r,n)}
    if !slice.contains(d.keys[:],"row_tracks") {records_grid_tracks_drop(r,n,true)}
    fresh.layout.tracks,fresh.layout.row_tracks=n.layout.tracks,n.layout.row_tracks
    n^=fresh
    if d.name!="" && d.name!=serial.text_field(old.name[:]) {
        if !tree_name_free(reading,r,row,d.name) {return false}
        tree_text_set(n.name[:],d.name)
    }
    if !doc_node_keys_apply(args,r,n,row,d) {return false}
    n=&r.nodes[row]
    // A trigger that played an animation without a name stays: no document names one.
    if old.anims!=0 && int(old.anims)<=len(r.anim_sets) {
        kept:=r.anim_sets[old.anims-1]
        for played,i in (^[len(DOCUMENT_EVENTS)]Anim)(&kept)^ {
            if played==0 || int(played)>len(r.anims) || r.anims[played-1].name[0]!=0 {continue}
            at:=records_anim_set(r,n)
            if at<0 {break}
            if slots:=(^[len(DOCUMENT_EVENTS)]Anim)(&r.anim_sets[at]);slots[i]==0 {slots[i]=played}
        }
    }
    if .Localized in n.flags {return doc_failed(reading,"flags: a node is Localized by its key; give key, the key of the texts of the game it shows (\"\" makes one from its text), and leave Localized out")}
    if !doc_node_key_apply(args,r,n,d) {return false}
    node_args:=args^
    node_args.keys,node_args.values=d.keys,d.values
    _,has_style:=tree_arg(&node_args,"style")
    if look,found:=tree_arg(&node_args,"look");found {
        if has_style {return doc_failed(reading,"look: a node has a style or a look; a look that changes a style names it in extends")}
        info:=Tree_Style_Info{family=style_family(n.kind)}
        style:=records_style_add(r,{},{},info)
        if style<0 {reading_broke(reading,"the .ui holds no more styles");return false}
        look_args:=args^
        ok:bool
        look_args.keys,look_args.values,ok=tree_object(reading,look,"look")
        if !ok {return false}
        if !document_style_apply(&look_args,r,style,false) {return document_failed(reading,"look")}
        if (n.kind==.Image || n.kind==.View || n.kind==.Particles) && r.style_infos[style].extends[0]==0 && .Fill not_in r.style_infos[style].sets {
            r.styles[style].fill=WHITE
        }
        r.nodes[row].style=u16(style)
    } else if !has_style && n.kind!=.Component {
        r.nodes[row].style=records_kind_look(r,n.kind)
    }
    return true
}

// What a node declares, written into n: its text, style name, image, events
// and flat fields; a use of a widget also its parameters.
doc_node_keys_apply :: proc(args:^Tree_Args,r:^Records,n:^Tree_Node,row:int,d:^Document_Node) -> bool {
    reading:=args.reading
    n_args:=args^
    n_args.keys,n_args.values=d.keys,d.values
    lib:=doc_lib_of(doc_libs_slice(args),d.widget)
    params:=lib.linked.params if lib!=nil else nil
    use_name:=lib.name if lib!=nil else ""
    flat:=make([dynamic]string,reading.allocator)
    param_values:=make([dynamic]string,reading.allocator)
    reserved:=DOCUMENT_NODE_KEYS
    is_instance:=n.kind==.Component
    slot:=false
    grid_text:[2]string
    for key,i in d.keys {
        if key=="grid_tracks" || key=="row_tracks" {grid_text[int(key=="row_tracks")]=d.values[i];continue}
        if key=="slot" {
            on,is_bool:=doc_bool(d.values[i])
            if !is_bool {return doc_failed(reading,"slot must be true or false")}
            slot=on
            continue
        }
        if slice.contains(reserved[:],key) {continue}
        is_param:=false
        for &p in params {
            if serial.text_field(p.name[:])==key {is_param=true;break}
        }
        if is_param {append(&param_values,key);continue}
        if which,is_layout:=doc_layout_key(key);is_layout {
            n.layout_own+={which}
            if _,read:=doc_key_read(args,nil,which,key,d.values[i],layout_key_value(&n.layout,which));!read {return false}
            if is_instance {n.component_fields+={.Layout}}
            continue
        }
        if is_instance {
            field,known:=doc_instance_field(key)
            if !known {
                names:=make([dynamic]string,context.temp_allocator)
                for &p in params {append(&names,serial.text_field(p.name[:]))}
                return doc_failed(reading,"%s has no parameter '%s'; it has %s, and the keys of a node",use_name,key,strings.join(names[:],", ",context.temp_allocator))
            }
            n.component_fields+={field}
        }
        if key=="choice_name" || key=="choice_bool" {return doc_failed(reading,"use choice with an enum member, boolean or number")}
        if key=="choice" {
            if n.kind!=.Component && n.kind!=.Button && n.kind!=.Radio {return doc_failed(reading,"choice needs a Button or Radio")}
            if member,ok:=doc_string(reading,d.values[i]);ok {
                if member=="" || len(member)>=TREE_NAME_CAPACITY || strings.index_byte(member,0)>=0 {return doc_failed(reading,"choice needs an enum member of 1 to 63 bytes")}
                records_text_set(r,&n.choice_name,member)
                continue
            }
            if on,ok:=doc_bool(d.values[i]);ok {
                n.choice_bool,n.choice=true,u16(on)
                continue
            }
        }
        if slot:=node_string_slot(n,key);slot!=nil {
            value,read:=doc_string(reading,d.values[i])
            if !read || strings.index_byte(value,0)>=0 {return doc_failed(reading,"%s must be a string",key)}
            records_text_set(r,slot,value)
            continue
        }
        if key=="fields" || key=="nav" {
            items:=doc_items(reading,d.values[i],key) or_return
            if len(items)>4 {return doc_failed(reading,"%s takes up to four entries",key)}
            for item,at in items {
                if key=="nav" {
                    value,read:=doc_string(reading,item)
                    if !read {return doc_failed(reading,"nav takes names")}
                    records_text_set(r,&n.nav[at],value)
                } else {
                    names,values:=tree_object(reading,item,"fields") or_return
                    for name,j in names {
                        value,read:=doc_string(reading,values[j])
                        if !read {return doc_failed(reading,"fields takes strings")}
                        switch name {
                        case "name": records_text_set(r,&n.fields[at].name,value)
                        case "path": records_text_set(r,&n.fields[at].path,value)
                        case: return doc_failed(reading,"fields takes name and path")
                        }
                    }
                }
            }
            continue
        }
        append(&flat,key)
    }
    for text,axis in grid_text {
        if text=="" {continue}
        rows:=axis==1
        key:=rows?"row_tracks":"grid_tracks"
        sizes:=doc_items(reading,text,key) or_return
        if len(sizes)==0 || len(sizes)>GRID_TRACKS {return doc_failed(reading,"%s needs 1 to %d sizes",key,GRID_TRACKS)}
        if .Direction in n.layout_own && n.layout.direction!=.Grid {return doc_failed(reading,"%s requires grid direction",key)}
        n.layout.direction=.Grid
        n.layout_own+={.Direction}
        if !rows {
            if .Columns in n.layout_own && int(n.layout.columns)!=len(sizes) {return doc_failed(reading,"columns must match grid_tracks")}
            n.layout.columns=u16(len(sizes))
            n.layout_own+={.Columns}
        }
        if is_instance {n.component_fields+={.Layout}}
        at:=records_grid_tracks(r,n,rows)
        if at<0 {return doc_failed(reading,"no room for %s",key)}
        grid:=&r.grid_tracks[at]
        grid^={count=u8(len(sizes))}
        for size,i in sizes {
            token:=doc_size_read(args,size,key,&grid.columns[i]) or_return
            if token!="" {return doc_failed(reading,"%s takes sizes, got '%s'",key,token)}
        }
    }
    // Text, style, image and events by the keys that say them.
    if text,found,ok:=tree_arg_string(&n_args,"text");!ok {return false} else if found {
        records_text_set(r,&n.text,text)
        if is_instance {n.component_fields+={.Text}}
    }
    if _,localized:=tree_arg(&n_args,"key");localized && is_instance {n.component_fields+={.Text}}
    if style,found,ok:=tree_arg_string(&n_args,"style");!ok {return false} else if found {
        if style=="" {
            n.style=0
        } else {
            at:=doc_style_row(args,r,style)
            if at<0 {return doc_failed(reading,"style: '%s' is no style of this file or of a file it uses; styles declares one, and use takes a file",style)}
            n.style=u16(at)
        }
        if is_instance {n.component_fields+={.Style}}
    }
    if _,has_look:=tree_arg(&n_args,"look");has_look && is_instance {n.component_fields+={.Style}}
    if image,found:=tree_arg(&n_args,"image");found && !is_instance || found {
        if strings.trim_space(image)=="null" {
            n.image=0
        } else {
            at:=records_image(r,n)
            if at<0 {reading_broke(reading,"the .ui holds no more images");return false}
            if !doc_image_read(args,&r.images[at],image) {return false}
        }
        if is_instance {n.component_fields+={.Image}}
    }
    if events,found:=tree_arg(&n_args,"events");found {
        if !doc_node_events_apply(args,r,n,events) {return false}
        if is_instance {n.component_fields+={.Animations}}
    }
    // The rest flat, by the names of Tree_Node.
    if len(flat)>0 {
        b:=strings.builder_make(reading.allocator)
        strings.write_byte(&b,'{')
        for key,i in flat {
            if i>0 {strings.write_byte(&b,',')}
            fmt.sbprintf(&b,"%q:%s",key,doc_value_of(d,key))
        }
        strings.write_byte(&b,'}')
        refused,why:=TREE_NODE_REFUSED,TREE_NODE_WHY
        if !tree_fields_read(reading,args.schema,Tree_Node,n,strings.to_string(b),"the node",refused[:],why[:]) {return false}
    }
    if slot {n.flags+={.Slot}}
    if is_instance {
        if !doc_params_apply(args,r,row,params,d,param_values[:]) {return false}
    } else if len(param_values)>0 {
        return doc_failed(reading,"this node takes no parameters")
    }
    return true
}

doc_value_of :: proc(d:^Document_Node,key:string) -> string {
    for k,i in d.keys {if k==key {return d.values[i]}}
    return ""
}

// An image: its texture by path and the fields of Tree_Image.
doc_image_read :: proc(args:^Tree_Args,image:^Tree_Image,text:string) -> bool {
    keys,values:=tree_object(args.reading,text,"image") or_return
    b:=strings.builder_make(args.reading.allocator)
    strings.write_byte(&b,'{')
    first:=true
    for key,i in keys {
        if key=="texture" {
            path,is_text:=doc_string(args.reading,values[i])
            if named:=args.reading.assets;is_text && named.resolve!=nil {
                id,problem:=named.resolve(named.user,path,".tex")
                if problem!="" {return doc_failed(args.reading,"image.texture: %s",problem)}
                image.texture=id
                continue
            }
            if is_text {
                if id,is_id:=serial.text_parse_asset_id(path);is_id {image.texture=id;continue}
                return doc_failed(args.reading,"image.texture: no project to read '%s' from",path)
            }
        }
        if !first {strings.write_byte(&b,',')}
        first=false
        fmt.sbprintf(&b,"%q:%s",key,values[i])
    }
    strings.write_byte(&b,'}')
    return tree_fields_read(args.reading,args.schema,Tree_Image,image,strings.to_string(b),"image")
}

// What plays on the triggers of a node, by the names of the animations.
doc_node_events_apply :: proc(args:^Tree_Args,r:^Records,n:^Tree_Node,events:string) -> bool {
    reading:=args.reading
    keys,values:=tree_object(reading,events,"events") or_return
    at:=records_anim_set(r,n)
    if at<0 {reading_broke(reading,"the .ui holds no more sets of events");return false}
    set:=&r.anim_sets[at]
    names:=DOCUMENT_EVENTS
    slots:=(^[len(DOCUMENT_EVENTS)]Anim)(set)
    for key,i in keys {
        name,read:=doc_string(reading,values[i])
        if !read {return doc_failed(reading,"events.%s must be the name of an animation",key)}
        played:Anim
        if name!="" {
            for &a,row in r.anims {if serial.text_field(a.name[:])==name {played=Anim(row+1);break}}
            if played==0 {return doc_failed(reading,"events.%s: the .ui has no animation named '%s'; animations declares it",key,name)}
        }
        slot:=-1
        for event,j in names {if event==key {slot=j}}
        if slot<0 {return doc_failed(reading,"events has no trigger '%s'; it has shown, hidden and clicked; what a node looks like hovered, pressed, focused or selected is a state of its style, with its transition",key)}
        slots[slot]=played
    }
    return true
}

// The values of the parameters a use gives, into its instance or the
// overrides of the nodes they go to; those it does not give are taken away.
doc_params_apply :: proc(args:^Tree_Args,r:^Records,row:int,params:[]Tree_Param,d:^Document_Node,given:[]string) -> bool {
    reading:=args.reading
    // What a parameter set before and this use does not name goes.
    for &p in params {
        node:=serial.text_field(p.node[:])
        if node=="" {continue}
        group:=doc_param_group(p.field)
        for &o in r.overrides {
            if int(o.instance)==row && serial.text_field(o.node[:])==node {o.fields-={group}}
        }
    }
    for i:=len(r.overrides)-1;i>=0;i-=1 {
        if int(r.overrides[i].instance)==row && r.overrides[i].fields=={} {ordered_remove(&r.overrides,i)}
    }
    for key in given {
        value_text:=doc_value_of(d,key)
        value,is_text:=doc_string(reading,value_text)
        if !is_text {return doc_failed(reading,"%s must be a string",key)}
        p:Tree_Param
        for &each in params {if serial.text_field(each.name[:])==key {p=each}}
        node:=serial.text_field(p.node[:])
        template:Tree_Node
        source:^Records
        if node!="" {
            found:^Tree_Node
            found,source=doc_widget_node(args,d.widget,node)
            if found==nil {return doc_failed(reading,"%s goes to node '%s', which its widget does not have",key,node)}
            template=found^
        }
        style:=0
        if p.field==.Style {
            style=doc_style_row(args,r,value)
            if style<0 {return doc_failed(reading,"%s: '%s' is no style of this file or of a file it uses",key,value)}
        }
        records_param_set(r,row,&p,value,style,source,template)
    }
    return true
}

// The node a path of names reaches in a widget as a use expands it, and the
// records its rows are of.
doc_widget_node :: proc(args:^Tree_Args,widget:base.Asset_Id,path:string) -> (found:^Tree_Node,source:^Records) {
    lib:=doc_lib_of(doc_libs_slice(args),widget)
    if lib==nil {return}
    expanded,pool,expanded_ok:=tree_expand(lib.linked,context.temp_allocator)
    if !expanded_ok {return}
    for &n in expanded {
        if serial.text_field(n.name[:])!=path {continue}
        source=new(Records,context.temp_allocator)
        data:=lib.linked
        data.text=pool[:]
        if !records_load(source,data,context.temp_allocator) {return nil,nil}
        return &n,source
    }
    return
}

doc_param_collision :: proc(r:^Records,key:string) -> bool {
    n:=records_node_named(r,key)
    _,ok:=records_param_default(n)
    return ok && n!=&r.nodes[0]
}

// The parameters the widget of this file takes, as the document declares
// them; what the keys of a node name goes by another: each says where it
// goes, a field of a node or, past a use, a parameter of its widget.
@(private)
document_params_apply :: proc(args:^Tree_Args,r:^Records,text:string) -> bool {
    reading:=args.reading
    keys,values:=tree_object(reading,text,"params") or_return
    clear(&r.params)
    fields:=DOC_PARAM_FIELDS
    for param,i in keys {
        place:=fmt.tprintf("params.%s",param)
        if len(param)>=TREE_NAME_CAPACITY || param=="" {return doc_failed(reading,"%s: give a name shorter than %d bytes",place,TREE_NAME_CAPACITY)}
        target,is_text:=doc_string(reading,values[i])
        if !is_text {return doc_failed(reading,"%s must say where it goes: node.field, node.parameter of a use, or field for its root",place)}
        node,last:=target,""
        if dot:=strings.last_index_byte(target,'.');dot>=0 {node,last=target[:dot],target[dot+1:]} else {node,last="",target}
        field:Tree_Param_Field
        is_field:=false
        for f in Tree_Param_Field {if fields[f]==last {field,is_field=f,true}}
        if is_field && target==last && doc_param_collision(r,last) {
            child_field,_:=records_param_default(records_node_named(r,last))
            return doc_failed(reading,"%s: ambiguous '%s'. Use .%s for the root or %s.%s for the child",place,last,last,last,fields[child_field])
        }
        if !is_field && target==last {
            field,is_field=records_param_default(records_node_named(r,last))
            if is_field {node=last}
        }
        p:Tree_Param
        tree_text_set(p.name[:],param)
        if node!="" {
            n:=records_node_named(r,node)
            if n==nil {
                names:=make([dynamic]string,context.temp_allocator)
                for &each in r.nodes {if name:=serial.text_field(each.name[:]);name!="" {append(&names,name)}}
                return doc_failed(reading,"%s: this file has no node '%s'; it has %s. To reach inside a use give its parameter: node.parameter",place,node,strings.join(names[:],", ",context.temp_allocator))
            }
            tree_text_set(p.node[:],node)
            if !is_field {
                inner:=doc_lib_of(doc_libs_slice(args),r.components[n.component-1].widget) if n.kind==.Component && int(n.component)>0 && int(n.component)<=len(r.components) else nil
                found:=false
                names:=make([dynamic]string,context.temp_allocator)
                if inner!=nil {for &q in inner.linked.params {append(&names,serial.text_field(q.name[:]));found||=serial.text_field(q.name[:])==last}}
                if !found {return doc_failed(reading,"%s: '%s' is no field a parameter can give and no parameter of '%s' (it has %s)",place,last,node,strings.join(names[:],", ",context.temp_allocator))}
                tree_text_set(p.param[:],last)
                is_field=true
            }
        }
        if !is_field {
            names:=make([dynamic]string,context.temp_allocator)
            for f in Tree_Param_Field {append(&names,fields[f])}
            return doc_failed(reading,"%s: '%s' is no field a parameter can give: %s",place,last,strings.join(names[:],", ",context.temp_allocator))
        }
        p.field=field
        append(&r.params,p)
        if why:=records_param_valid_name(r,len(r.params)-1);why!="" {return doc_failed(reading,"%s: %s; give the parameter another",place,why)}
    }
    return true
}

// A file that declares parameters or a slot is a widget: one root, and the
// slot the last node of it.
document_widget_shape :: proc(reading:^Reading,r:^Records) -> bool {
    slot:=records_slot_row(r)
    if len(r.params)==0 && slot<0 {return true}
    roots:=0
    for &n in r.nodes {roots+=int(n.parent<0)}
    if roots!=1 {return doc_failed(reading,"nodes: a file with params or a slot is a widget: it has one root and has %d",roots)}
    if slot>=0 {
        if slot+records_subtree(r.nodes[:],slot)!=len(r.nodes)-1 {return doc_failed(reading,"nodes: a node after the slot; the slot is the last of its file")}
        for &n,i in r.nodes {if i!=slot && .Slot in n.flags {return doc_failed(reading,"nodes: two nodes are slots; a widget has one")}}
    }
    return true
}

// Scalar string keys in the source document. Text and choice use their own syntax.
node_string_slot :: proc(n:^Tree_Node,key:string) -> ^Tree_String {
    switch key {
    case "initial": return &n.initial
    case "navigate": return &n.navigate
    case "ghost": return &n.ghost
    case "draw": return &n.draw
    }
    names:=DOC_PARAM_FIELDS
    for field in Tree_Param_Field {if names[field]==key {return doc_param_slot(n,field)}}
    return nil
}

// A source file and the linked trees of the files it uses. The caller owns the load arena.
tree_source_read :: proc(text:string,args:Tree_Args,allocator:=context.temp_allocator) -> (data:Tree_Data,imports:[]Tree_Data,ok:bool) {
    if !utf8.valid_string(text) {return}
    args:=args
    args.require_id=true
    reading:=Reading{allocator=allocator,raw=text}
    if args.reading==nil {args.reading=&reading}
    libs:=make([dynamic]Doc_Lib,allocator)
    args.libs=&libs
    r:Records
    if !records_load(&r,{},allocator) {return}
    _,_,applied:=tree_source_apply(&args,&r,-1,text)
    if !applied || args.asset=={} {return}
    imports=make([]Tree_Data,len(r.components),allocator)
    if len(imports)!=len(r.components) {return}
    for component,i in r.components {
        lib:=doc_lib_of(libs[:],component.widget)
        if lib==nil {return}
        imports[i]=lib.linked
    }
    records_tidy(&r)
    records_settle(&r,imports)
    return records_data(&r),imports,true
}
