package build

import "core:mem"
import "core:odin/ast"
import "core:strconv"
import "core:strings"
import "mirai:core"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"

WORLD_SCHEMA_FILE :: "world_schema.bin"
@(private="file") WORLD_SCHEMA_VERSION :: 1

// A root in the serial.Schema. TYPE_NONE marks a type without a portable
// binary layout, e.g. a queue or a storage containing pointers.
World_Schema_Entry :: struct {
    library,name:string,
    type:serial.Type_Index,
    place:core.Place,
    storage,derived:bool,
}

// Entries borrow their strings from data. The caller owns the returned
// slice and destroys the schema with serial.schema_destroy on success.
world_schema_read :: proc(data:[]u8,schema:^serial.Schema,allocator:=context.allocator) ->
    (entries:[]World_Schema_Entry,error:serial.Schema_Error) {
    if schema==nil {return nil,.Invalid_Type}
    r:=serial.reader_init(data)
    if error=serial.schema_read(&r,schema,allocator);error!=.None {return}
    defer if error!=.None {
        serial.schema_destroy(schema)
        delete(entries,allocator)
        entries=nil
    }
    if serial.read_varint(&r)!=WORLD_SCHEMA_VERSION {return nil,.Version}
    count:=serial.read_count(&r,5)
    if r.failed {return nil,.Truncated}
    rows,failed:=make([]World_Schema_Entry,count,allocator)
    if failed!=nil {return nil,.Out_Of_Memory}
    entries=rows
    for &e in entries {
        e.type=serial.Type_Index(serial.read_u16(&r))
        flags:=serial.read_u8(&r)
        e.library,e.name=serial.read_string(&r),serial.read_string(&r)
        if r.failed {error=.Truncated;return}
        if flags>11 || flags&3>u8(core.Place.Editor) || e.library=="" || e.name=="" ||
           e.type!=serial.TYPE_NONE && !serial.type_valid(schema,e.type) {
            error=.Invalid_Type
            return
        }
        e.place,e.storage,e.derived=core.Place(flags&3),flags&4!=0,flags&8!=0
    }
    if serial.reader_remaining(&r)!=0 {error=.Invalid_Type}
    return
}

@(private="file")
Schema_Source :: struct {
    g:^Generator,
    schema:serial.Schema,
    packages:map[string]^Package,
    types:map[string]serial.Type_Index,
    defines:[]string,
    failed:bool,
}

// Generation reads source alone. Resolve named declarations once and
// decline layouts that need evaluating code rather than guessing offsets.
@(private)
world_schema_bytes :: proc(g:^Generator,defines:[]string) -> []u8 {
    b:=Schema_Source{g=g,defines=defines,packages=make(map[string]^Package),types=make(map[string]serial.Type_Index)}
    for pkg in g.packages {b.packages[pkg.path]=pkg}
    serial.schema_init(&b.schema)
    roots:=make([dynamic]serial.Type_Index)
    for t in g.types {
        i:=source_named(&b,t.key,0)
        if i!=serial.TYPE_NONE && t.was!="" {b.schema.types[i].was=strings.clone(t.was)}
        append(&roots,i)
    }
    if b.failed || len(b.schema.types)>=int(serial.TYPE_NONE) || !source_names(&b) ||
       serial.schema_validate(&b.schema)!=.None {return nil}
    w:serial.Writer
    serial.writer_init(&w)
    serial.schema_write(&w,&b.schema)
    serial.write_varint(&w,WORLD_SCHEMA_VERSION)
    serial.write_varint(&w,u64(len(roots)))
    for t,i in g.types {
        serial.write_u16(&w,u16(roots[i]))
        serial.write_u8(&w,u8(t.place)|u8(t.kind==.Storage)<<2|u8(t.derived)<<3)
        serial.write_string(&w,t.pkg.name)
        serial.write_string(&w,t.name)
    }
    if w.overflow>0 {return nil}
    return serial.writer_take(&w)
}

// Names of distinct integers are declared separately, sometimes in a
// different library. Masks use the same choices as their value type.
@(private="file")
source_names :: proc(b:^Schema_Source) -> bool {
    s:=&b.schema
    for named in b.g.named_type_list {
        i:=b.types[named.key] or_else serial.TYPE_NONE
        if i==serial.TYPE_NONE {continue}
        source:=named
        if named.bits_of!="" {source=b.g.named_types[named.bits_of]}
        first:=len(s.choices)
        for value in b.g.named_values {
            if value.type!=source {continue}
            n:=value.number
            if value.action==nil {
                file,expr,found:=type_decl(value.pkg,value.ident)
                if !found {continue}
                if casted,cast_value:=expr.derived.(^ast.Call_Expr);cast_value && len(casted.args)==1 {
                    expr=casted.args[0]
                }
                ok:bool
                n,ok=source_integer(b,value.pkg,file,expr,0)
                if !ok {continue}
            }
            if _,err:=append(&s.choices,serial.Choice{value.name,i64(n)});err!=nil {return false}
        }
        if first==len(s.choices) {continue}
        t:=&s.types[i]
        t.named,t.by_name=named.bits_of==""?.Values:.Bits,source.actions
        t.first,t.count=u32(first),u32(len(s.choices)-first)
    }
    return true
}

@(private="file")
source_decl :: proc(b:^Schema_Source,key:string) -> (pkg:^Package,file:^ast.File,value:^ast.Expr) {
    dot:=strings.last_index_byte(key,'.')
    if dot<0 {return}
    path:=key[:dot]
    if path not_in b.packages && strings.has_prefix(path,"mirai:") {
        extra:=new(Package)
        extra.path,extra.folder=path,project.path(b.g.engine_root,path[len("mirai:"):])
        if package_sources(b.g,extra,false) {b.packages[path]=extra}
    }
    pkg=b.packages[path]
    if pkg!=nil {file,value,_=type_decl(pkg,key[dot+1:])}
    return
}

@(private="file")
source_integer :: proc(b:^Schema_Source,pkg:^Package,file:^ast.File,expr:^ast.Expr,depth:int) -> (number:int,ok:bool) {
    if expr==nil || depth>serial.SCHEMA_MAX_DEPTH {return 0,false}
    #partial switch e in expr.derived {
    case ^ast.Basic_Lit: return strconv.parse_int(e.tok.text)
    case ^ast.Paren_Expr: return source_integer(b,pkg,file,e.expr,depth+1)
    case ^ast.Unary_Expr:
        if e.op.text=="-" {n:=source_integer(b,pkg,file,e.expr,depth+1) or_return;return -n,true}
    case ^ast.Call_Expr:
        if directive,config:=e.expr.derived.(^ast.Basic_Directive);config && directive.name=="config" && len(e.args)==2 {
            for define in b.defines {
                name,value,rest:=strings.partition(define,"=")
                if value!="" && name==ident_name(e.args[0]) {return strconv.parse_int(rest)}
            }
            return source_integer(b,pkg,file,e.args[1],depth+1)
        }
    case ^ast.Binary_Expr:
        a:=source_integer(b,pkg,file,e.left,depth+1) or_return
        c:=source_integer(b,pkg,file,e.right,depth+1) or_return
        switch e.op.text {
        case "+": return a+c,true
        case "-": return a-c,true
        case "*": return a*c,true
        case "<<": if uint(c)<63 {return a<<uint(c),true}
        }
    case ^ast.Ident,^ast.Selector_Expr:
        from,at,v:=source_decl(b,type_key(b.g,file,pkg,expr))
        return source_integer(b,from,at,v,depth+1)
    }
    return 0,false
}

@(private="file")
source_named :: proc(b:^Schema_Source,key:string,depth:int) -> (i:serial.Type_Index) {
    if known,ok:=b.types[key];ok {return known}
    if depth>serial.SCHEMA_MAX_DEPTH {return serial.TYPE_NONE}
    b.types[key]=serial.TYPE_NONE
    defer b.types[key]=i
    if id:=source_builtin(key);id!=nil {
        index,added:=serial.schema_add_type_info(&b.schema,type_info_of(id))
        b.failed||=!added
        return index
    }
    pkg,file,value:=source_decl(b,key)
    if value==nil {return serial.TYPE_NONE}
    return source_type(b,pkg,file,value,depth+1,key[strings.last_index_byte(key,'.')+1:])
}

@(private="file")
source_type :: proc(b:^Schema_Source,pkg:^Package,file:^ast.File,expr:^ast.Expr,depth:int,
                    name:="") -> serial.Type_Index {
    if expr==nil || depth>serial.SCHEMA_MAX_DEPTH {return serial.TYPE_NONE}
    s:=&b.schema
    t:=serial.Type{name=name,align=1,elem=serial.TYPE_NONE}
    fields:=make([dynamic]serial.Field)
    choices:=make([dynamic]serial.Choice)
    #partial switch e in expr.derived {
    case ^ast.Ident:
        if id:=source_builtin(e.name);id!=nil {
            index,added:=serial.schema_add_type_info(s,type_info_of(id))
            b.failed||=!added
            return index
        }
        return source_named(b,type_key(b.g,file,pkg,expr),depth)
    case ^ast.Selector_Expr: return source_named(b,type_key(b.g,file,pkg,expr),depth)
    case ^ast.Paren_Expr: return source_type(b,pkg,file,e.expr,depth+1,name)
    case ^ast.Call_Expr:
        if type_key(b.g,file,pkg,e.expr)!="mirai:core.Record" {return serial.TYPE_NONE}
        return source_named(b,"mirai:core.Record",depth)
    case ^ast.Distinct_Type:
        base_type:=source_type(b,pkg,file,e.type,depth+1)
        if base_type==serial.TYPE_NONE {return serial.TYPE_NONE}
        t=s.types[base_type]
        if t.kind!=.Int && t.kind!=.Uint && t.kind!=.Float && t.kind!=.Array {return serial.TYPE_NONE}
        t.name,t.id=name,nil
    case ^ast.Struct_Type:
        if e.align!=nil || e.min_field_align!=nil || e.max_field_align!=nil || e.is_raw_union {return serial.TYPE_NONE}
        t.kind=.Struct
        if e.fields!=nil {
            for f in e.fields.list {
                child:=source_type(b,pkg,file,f.type,depth+1)
                if child==serial.TYPE_NONE {return serial.TYPE_NONE}
                tag,invalid:=serial.field_tag(strings.trim(f.tag.text,"`"))
                if invalid!="" || .Inline in tag.hints {return serial.TYPE_NONE}
                field_type:=s.types[child]
                alignment:=e.is_packed?1:int(field_type.align)
                t.align=max(t.align,u32(alignment))
                for n in f.names {
                    field:=tag
                    if field.name=="" {field.name=ident_name(n)}
                    field.type,field.offset=child,u32(mem.align_forward_int(int(t.size),alignment))
                    if field_type.id==quaternion128 {field.flags+={.Rotation}}
                    append(&fields,field)
                    t.size=field.offset+field_type.size
                    if t.size>serial.SCHEMA_MAX_SIZE {return serial.TYPE_NONE}
                }
            }
        }
        t.size=u32(mem.align_forward_int(int(t.size),int(t.align)))
    case ^ast.Array_Type:
        count,ok:=source_integer(b,pkg,file,e.len,0)
        if !ok && e.len!=nil {
            enum_type:=source_type(b,pkg,file,e.len,depth+1)
            if enum_type==serial.TYPE_NONE || s.types[enum_type].kind!=.Enum {return serial.TYPE_NONE}
            for choice,i in serial.schema_choices(s,enum_type) {
                if choice.value!=i64(i) {return serial.TYPE_NONE}
                count=i+1
            }
        }
        if count<=0 || count>serial.SCHEMA_MAX_SIZE {return serial.TYPE_NONE}
        t.kind,t.count=.Array,u32(count)
        t.elem=source_type(b,pkg,file,e.elem,depth+1)
        if t.elem==serial.TYPE_NONE {return serial.TYPE_NONE}
        elem:=s.types[t.elem]
        if elem.size==0 || u64(count)*u64(elem.size)>serial.SCHEMA_MAX_SIZE {return serial.TYPE_NONE}
        t.size,t.align=elem.size*t.count,elem.align
    case ^ast.Matrix_Type:
        rows,_:=source_integer(b,pkg,file,e.row_count,0)
        cols,_:=source_integer(b,pkg,file,e.column_count,0)
        if rows!=4 || cols!=4 || ident_name(e.elem)!="f32" {return serial.TYPE_NONE}
        i,added:=serial.schema_add(s,matrix[4,4]f32)
        b.failed||=!added
        return i
    case ^ast.Enum_Type:
        t.kind,t.size=.Enum,size_of(int)
        if e.base_type!=nil {
            base_type:=source_type(b,pkg,file,e.base_type,depth+1)
            if base_type==serial.TYPE_NONE {return serial.TYPE_NONE}
            t.size=s.types[base_type].size
        }
        t.align=t.size
        next:=0
        for member in e.fields {
            field:=member
            if pair,explicit:=member.derived.(^ast.Field_Value);explicit {
                ok:bool
                next,ok=source_integer(b,pkg,file,pair.value,0)
                if !ok {return serial.TYPE_NONE}
                field=pair.field
            }
            append(&choices,serial.Choice{ident_name(field),i64(next)})
            next+=1
        }
    case ^ast.Bit_Set_Type:
        elem:=source_type(b,pkg,file,e.elem,depth+1)
        if elem==serial.TYPE_NONE || s.types[elem].kind!=.Enum {return serial.TYPE_NONE}
        t.kind,t.size=.Bit_Set,1
        values:=serial.schema_choices(s,elem)
        lower:=max(i64)
        for c in values {lower=min(lower,c.value)}
        for c in values {
            bit:=c.value-lower
            if bit<0 || bit>=128 {return serial.TYPE_NONE}
            for bit>=i64(8*t.size) {t.size*=2}
            append(&choices,serial.Choice{c.name,bit})
        }
        if e.underlying!=nil {
            integer:=source_type(b,pkg,file,e.underlying,depth+1)
            if integer==serial.TYPE_NONE || s.types[integer].size<t.size {return serial.TYPE_NONE}
            t.size=s.types[integer].size
        }
        t.align=t.size
    case: return serial.TYPE_NONE
    }
    i,ok:=serial.schema_type_add(s,t,fields[:],choices[:])
    b.failed||=!ok
    return i
}

@(private="file")
source_builtin :: proc(name:string) -> typeid {
    switch name {
    case "bool": return bool
    case "b8": return b8
    case "b16": return b16
    case "b32": return b32
    case "b64": return b64
    case "i8": return i8
    case "u8": return u8
    case "i16": return i16
    case "u16": return u16
    case "i32": return i32
    case "u32": return u32
    case "i128": return i128
    case "u128": return u128
    case "i64": return i64
    case "u64": return u64
    case "int": return int
    case "uint": return uint
    case "f16": return f16
    case "f32": return f32
    case "f64": return f64
    case "quaternion128": return quaternion128
    case "mirai:std/base.Entity": return base.Entity
    case "mirai:std/base.Entity_Id": return base.Entity_Id
    case "mirai:std/base.Asset_Id": return base.Asset_Id
    }
    return nil
}
