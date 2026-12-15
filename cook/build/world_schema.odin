package build

import "core:fmt"
import "core:math"
import "core:mem"
import "core:odin/ast"
import "core:odin/tokenizer"
import "core:os"
import "core:strconv"
import "core:strings"
import "mirai:cook/workspace"
import "mirai:core"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"

WORLD_SCHEMA_FILE :: core.WORLD_SCHEMA_FILE

// Reuse the generator's package cache, omitting broken implementation files
// only for offline authoring. Never feed a partial component to the layout writer.
world_schema_generate :: proc(p:^project.Project) -> (data:[]u8,problem:string) {
    if p==nil || p.root=="" {return nil,"missing project root"}
    context.allocator=context.temp_allocator
    parsed:=parsed_make()
    for lib in plugin_libraries(p,true,parsed=&parsed) {
        for path in lib.packages {
            folder:=project.path(lib.root,path)
            errors:=make([dynamic]string)
            name,files,_:=sources_read(folder,&errors,parsed=&parsed)
            n:=0
            for file in files {
                if file.syntax_error_count==0 {
                    if file.pkg_name!=name && len(errors)>0 {return nil,errors[0]}
                    files[n]=file
                    n+=1
                    continue
                }
                if why:=schema_syntax_problem(file);why!="" {return nil,why}
            }
            if n==len(files) {continue}
            parsed.packages[{slashes(folder,context.allocator),false}]={name=name,files=files[:n],ok=true}
        }
    }
    out:=world_generate(p,parsed=&parsed,schema=true)
    if len(out.errors)>0 {return nil,strings.join(out.errors,"\n")}
    return out.schema,""
}

// Failed parses can lack the declaration node itself. Look for the attribute
// in the tokens, ignoring mentions in comments and string literals.
@(private="file")
schema_syntax_problem :: proc(file:^ast.File) -> string {
    t:tokenizer.Tokenizer
    tokenizer.init(&t,file.src,file.fullpath,nil)
    attribute:=false
    for {
        token:=tokenizer.scan(&t)
        if token.kind==.EOF {return ""}
        switch token.text {
        case "@": attribute=true
        case ")": attribute=false
        case "component":
            if attribute {
                return fmt.tprintf("%s(%d:%d): syntax error in component declaration file",
                                   file.fullpath,token.pos.line,token.pos.column)
            }
        }
    }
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
    for pkg in g.packages {
        for file in pkg.files {
            if file.syntax_error_count==0 {continue}
            if why:=schema_syntax_problem(file);why!="" {append(&g.errors,why);return nil}
        }
        b.packages[pkg.path]=pkg
    }
    serial.schema_init(&b.schema)
    roots,no_roots:=make([]core.World_Schema_Entry,len(g.types))
    if no_roots!=nil {return nil}
    for t,n in g.types {
        i:=source_named(&b,t.key,0)
        if i!=serial.TYPE_NONE && t.was!="" {b.schema.types[i].was=strings.clone(t.was)}
        roots[n]={library=t.pkg.name,name=t.name,type=i,place=t.place,storage=t.kind==.Storage,derived=t.derived}
        if !roots[n].storage && !t.derived && t.place==.World && i!=serial.TYPE_NONE {
            roots[n].default_unavailable=!source_default(&b,t,i)
        }
    }
    if b.failed || len(b.schema.types)>=int(serial.TYPE_NONE) || !source_names(&b) ||
       serial.schema_validate(&b.schema)!=.None {return nil}
    w:serial.Writer
    serial.writer_init(&w)
    p:=project.Project{root=g.root,engine_root=g.engine_root}
    if os.is_file(project.path(g.root,project.PROJECT_FILE,allocator=context.temp_allocator)) {
        error:project.Error
        p,error=project.open(g.root,g.engine_root,context.temp_allocator)
        if error.code!=.None {return nil}
    }
    sources,ok:=workspace.schema_fingerprint(&p)
    if !ok {return nil}
    core.world_schema_write(&w,&b.schema,roots,sources)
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
        case "/": if c!=0 && !(a==min(int) && c==-1) {return a/c,true}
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

// Only fold constants. A maker or an expression we cannot represent makes
// the whole default unavailable.
@(private="file")
source_default :: proc(b:^Schema_Source,t:^Type,index:serial.Type_Index) -> bool {
    buffer:[512]u8
    constant,maker,_:=core.default_names(t.name,buffer[:])
    if constant=="" {return false}
    if constant not_in t.pkg.names {return maker not_in t.pkg.names}
    file,expr,found:=type_decl(t.pkg,constant)
    if !found {return false}
    size:=int(b.schema.types[index].size)
    value,error:=make([]u8,size,context.temp_allocator)
    if error!=nil {b.failed=true;return false}
    if !source_value(b,t.pkg,file,expr,index,value,0) {return false}
    if !serial.schema_default_set(&b.schema,index,value) {b.failed=true;return false}
    return true
}

// Keep untyped constants at full precision until the field conversion. Integer
// division has different semantics and must not be folded as a float.
@(private="file")
source_number :: proc(b:^Schema_Source,pkg:^Package,file:^ast.File,expr:^ast.Expr,depth:int) ->
    (value:f64,floating,ok:bool) {
    if expr==nil || depth>serial.SCHEMA_MAX_DEPTH {return}
    #partial switch e in expr.derived {
    case ^ast.Basic_Lit:
        value,ok=strconv.parse_f64(e.tok.text)
        floating=e.tok.kind==.Float
    case ^ast.Paren_Expr: return source_number(b,pkg,file,e.expr,depth+1)
    case ^ast.Unary_Expr:
        if e.op.text!="-" {return}
        value,floating,ok=source_number(b,pkg,file,e.expr,depth+1)
        value = -value
    case ^ast.Binary_Expr:
        a,fa,first:=source_number(b,pkg,file,e.left,depth+1)
        if !first {return}
        c,fc,second:=source_number(b,pkg,file,e.right,depth+1)
        if !second {return}
        switch e.op.text {
        case "*": return a*c,fa || fc,true
        case "/": if (fa || fc) && c!=0 {return a/c,true,true}
        }
    case ^ast.Ident,^ast.Selector_Expr:
        key:=type_key(b.g,file,pkg,expr)
        switch key {
        case "core:math.PI": return math.PI,true,true
        case "core:math.RAD_PER_DEG": return math.RAD_PER_DEG,true,true
        }
        from,at,v:=source_decl(b,key)
        return source_number(b,from,at,v,depth+1)
    }
    return
}

@(private="file")
source_value :: proc(b:^Schema_Source,pkg:^Package,file:^ast.File,expr:^ast.Expr,
                     index:serial.Type_Index,dst:[]u8,depth:int) -> bool {
    if expr==nil || depth>serial.SCHEMA_MAX_DEPTH {return false}
    s:=&b.schema
    t:=s.types[index]
    #partial switch e in expr.derived {
    case ^ast.Paren_Expr:
        return source_value(b,pkg,file,e.expr,index,dst,depth+1)
    case ^ast.Ident,^ast.Selector_Expr:
        if name:=ident_name(expr);name=="true" || name=="false" {
            return serial.value_set(s,index,dst,"",name=="true")==.None
        }
        from,at,v:=source_decl(b,type_key(b.g,file,pkg,expr))
        return source_value(b,from,at,v,index,dst,depth+1)
    case ^ast.Call_Expr:
        op:=ident_name(e.expr)
        if len(e.args)!=1 {return false}
        if op!="min" && op!="max" {
            if t.kind!=.Uint && t.kind!=.Int && t.kind!=.Float {return false}
            if source_type(b,pkg,file,e.expr,depth+1)!=index {return false}
            return source_value(b,pkg,file,e.args[0],index,dst,depth+1)
        }
        if source_type(b,pkg,file,e.args[0],depth+1)!=index {return false}
        bits:=uint(t.size*8)
        if t.kind==.Uint && bits<=64 {
            return serial.value_set(s,index,dst,"",max(u64)>>(64-bits) if op=="max" else u64(0))==.None
        }
        if t.kind!=.Int || bits>64 {return false}
        bound:=max(i64)>>(64-bits)
        return serial.value_set(s,index,dst,"",bound if op=="max" else ~bound)==.None
    case ^ast.Implicit_Selector_Expr:
        return serial.value_set(s,index,dst,"",e.field.name)==.None
    case ^ast.Index_Expr:
        i,valid:=source_integer(b,pkg,file,e.index,depth+1)
        from,at,v:=source_decl(b,type_key(b.g,file,pkg,e.expr))
        if !valid || v==nil {return false}
        array,literal:=v.derived.(^ast.Comp_Lit)
        if !literal || i<0 || i>=len(array.elems) {return false}
        for elem in array.elems {if _,keyed:=elem.derived.(^ast.Field_Value);keyed {return false}}
        return source_value(b,from,at,array.elems[i],index,dst,depth+1)
    case ^ast.Comp_Lit:
        for elem,n in e.elems {
            value:=elem
            child:serial.Type_Index
            offset:u32
            #partial switch t.kind {
            case .Struct:
                fields:=serial.schema_fields(s,index)
                if n>=len(fields) {return false}
                field:=&fields[n]
                if pair,named:=elem.derived.(^ast.Field_Value);named {
                    field=serial.schema_field(s,index,base.name_hash(ident_name(pair.field)))
                    if field==nil {return false}
                    value=pair.value
                }
                if .Transient in field.flags {continue}
                child,offset=field.type,field.offset
            case .Array:
                if n>=int(t.count) {return false}
                child,offset=t.elem,u32(n)*s.types[t.elem].size
            case: return false
            }
            if !source_value(b,pkg,file,value,child,dst[offset:][:s.types[child].size],depth+1) {return false}
        }
        return true
    case ^ast.Basic_Lit,^ast.Unary_Expr,^ast.Binary_Expr:
        if t.kind==.Float {
            v,_,parsed:=source_number(b,pkg,file,expr,depth)
            return parsed && serial.value_set(s,index,dst,"",v)==.None
        }
        if t.id==quaternion128 {
            return source_value(b,pkg,file,expr,t.elem,dst[3*size_of(f32):],depth+1)
        }
        v,parsed:=source_integer(b,pkg,file,expr,depth)
        return parsed && serial.value_set(s,index,dst,"",i64(v))==.None
    }
    return false
}
