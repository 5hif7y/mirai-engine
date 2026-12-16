package ui

import "core:fmt"
import "core:strconv"
import "core:strings"
import "mirai:std/base"
import "mirai:std/serial"

@(private)
Expr_Op :: enum u8 {
    Read,Literal,Length,Text_Length,Translate,Negate,Not,Multiply,Divide,Add,Subtract,
    Less,Greater,At_Most,At_Least,Equal,Unequal,And,Or,Choose,
}
@(private)
Expr_Value :: struct {number:f64,text:string}
@(private)
Instruction :: struct {op:Expr_Op,field:Bound,value:Expr_Value}
@(private)
Expr_Parser :: struct {
    instance:^Tree_Instance,
    scope:Bind_Scope,
    rest:string,
    first:int,
}
@(private)
EXPR_DEPTH :: 24

@(private)
expr_emit :: proc(p:^Expr_Parser,op:Expr_Op,field:Bound={},value:Expr_Value={}) -> bool {
    if len(p.instance.code)-p.first>=256 {return false}
    _,err:=append(&p.instance.code,Instruction{op,field,value})
    if err!=nil {p.instance.failure.capacity=true}
    return err==nil
}

@(private)
expr_take :: proc(p:^Expr_Parser,token:string) -> bool {
    p.rest=strings.trim_left(p.rest," \t\n\r")
    if !strings.has_prefix(p.rest,token) {return false}
    p.rest=p.rest[len(token):]
    return true
}

@(private)
expr_digit :: proc "contextless" (c:u8) -> bool {return c>='0' && c<='9'}
@(private)
expr_letter :: proc "contextless" (c:u8) -> bool {
    return c=='_' || c>='a' && c<='z' || c>='A' && c<='Z'
}

@(private)
expr_length :: proc(p:^Expr_Parser,path:string) -> (field:Bound,ok:bool) {
    inst:=p.instance
    if path=="" {return}
    if path[0]=='$' {
        field=local_bind(inst,p.scope,path[1:],.Shown) or_return
        return field,field.text
    }
    text:bool
    region,offset,index:=bind_resolve(inst,p.scope,path,&text) or_return
    t:=serial.schema_type(inst.schema,index)
    if t==nil {return}
    field={kind=t.kind,size=t.size,offset=offset,region=region,bound=true}
    #partial switch t.kind {
    case .Array:
        field.count=t.count
        field.text=text
        if !field.text {field.size=min(t.size,1)}
    case .String,.Slice:
        field.offset+=size_of(rawptr)
        field.size=size_of(int)
    case: return {},false
    }
    return field,field.size>0 && bind_want(inst,region,field.offset,field.size)
}

@(private)
expr_atom :: proc(p:^Expr_Parser,depth:int,hint:Bound) -> (result:Bound,ok:bool) {
    if expr_take(p,"(") {
        result=expr_parse(p,depth+1,0,hint) or_return
        return result,expr_take(p,")")
    }
    if len(p.rest)==0 {return}
    c:=p.rest[0]
    if c=='!' || c=='-' {
        p.rest=p.rest[1:]
        arg:=expr_parse(p,depth+1,7,{}) or_return
        if arg.text {return}
        if c=='!' {return {kind=.Bool},expr_emit(p,.Not)}
        return {kind=.Float},expr_emit(p,.Negate)
    }
    if c=='"' || c=='\'' {
        end:=strings.index_byte(p.rest[1:],c)
        if end<0 {return}
        word:=p.rest[1:1+end]
        p.rest=p.rest[end+2:]
        return {text=true,kind=.String},expr_emit(p,.Literal,value={text=word})
    }
    if expr_digit(c) || c=='.' && len(p.rest)>1 && expr_digit(p.rest[1]) {
        n:=0
        for n<len(p.rest) && expr_digit(p.rest[n]) {n+=1}
        if n<len(p.rest) && p.rest[n]=='.' {
            n+=1
            for n<len(p.rest) && expr_digit(p.rest[n]) {n+=1}
        }
        if n<len(p.rest) && (p.rest[n]=='e' || p.rest[n]=='E') {
            n+=1
            if n<len(p.rest) && (p.rest[n]=='+' || p.rest[n]=='-') {n+=1}
            if n==len(p.rest) || !expr_digit(p.rest[n]) {return}
            for n<len(p.rest) && expr_digit(p.rest[n]) {n+=1}
        }
        number,valid:=strconv.parse_f64(p.rest[:n])
        if !valid || number-number!=0 || hint.kind==.Enum {return}
        p.rest=p.rest[n:]
        return {kind=.Float},expr_emit(p,.Literal,value={number=number})
    }
    n:=int(c=='$' || c=='@')
    for n<len(p.rest) && (expr_letter(p.rest[n]) || expr_digit(p.rest[n]) || p.rest[n]=='.') {n+=1}
    if c=='@' && n<len(p.rest) && p.rest[n-1]=='.' && p.rest[n]=='\'' {
        end:=strings.index_byte(p.rest[n+1:],'\'')
        if end<=0 {return}
        n+=end+2
    }
    if n==0 {return}
    word:=p.rest[:n]
    p.rest=p.rest[n:]
    if word=="true" || word=="false" {
        return {kind=.Bool},expr_emit(p,.Literal,value={number=f64(int(word=="true"))})
    }
    inst:=p.instance
    if word=="t" && expr_take(p,"(") {
        key:=expr_parse(p,depth+1,0,{}) or_return
        if !key.text || !expr_take(p,")") || inst.localize==nil {return}
        inst.translates=true
        return {kind=.String,text=true},expr_emit(p,.Translate)
    }
    length:=strings.has_suffix(word,".len")
    if length {word=word[:len(word)-4]}
    path:=word
    if path=="" {return}
    if length {
        field:=expr_length(p,path) or_return
        if inst.host==nil {field.offset,_=bind_offset(inst,field.region,field.offset,field.size)}
        return {kind=.Int},expr_emit(p,.Length,field)
    }
    if hint.kind==.Enum {
        if value,valid:=choice_parse(hint,word);valid {
            return hint,expr_emit(p,.Literal,value={number=value,text=word})
        }
    }
    field,valid:=tree_bind_field(inst,p.scope,path,.Shown)
    if !valid {
        if hint.text && expr_letter(c) && strings.index_byte(word,'.')<0 {
            return {kind=.String,text=true},expr_emit(p,.Literal,value={text=word})
        }
        return
    }
    if inst.host==nil {field.offset,_=bind_offset(inst,field.region,field.offset,field.size)}
    return field,expr_emit(p,.Read,field)
}

@(private)
EXPR_BINARY :: [?]struct {token:string,op:Expr_Op,precedence:int}{
    {"||",.Or,1},{"&&",.And,2},{"==",.Equal,3},{"!=",.Unequal,3},
    {"<=",.At_Most,4},{">=",.At_Least,4},{"<",.Less,4},{">",.Greater,4},
    {"+",.Add,5},{"-",.Subtract,5},{"*",.Multiply,6},{"/",.Divide,6},
}

// Precedence climbing emits postfix code. A recursive descent holds at most
// two operands (the condition and the first alternative) on the frame stack.
@(private)
expr_parse :: proc(p:^Expr_Parser,depth,minimum:int,hint:Bound) -> (result:Bound,ok:bool) {
    if depth>=EXPR_DEPTH {return}
    lhs:=expr_atom(p,depth,hint) or_return
    if lhs.text && expr_take(p,".len") {
        expr_emit(p,.Text_Length) or_return
        lhs={kind=.Int}
    }
    compared:=false
    for {
        found:=false
        for bin in EXPR_BINARY {
            if minimum>bin.precedence || !strings.has_prefix(strings.trim_left(p.rest," \t\r\n"),bin.token) {continue}
            expr_take(p,bin.token)
            equality:=bin.precedence==3
            if equality && compared {return}
            compared=equality
            rhs:=expr_parse(p,depth+1,bin.precedence+1,lhs if equality else Bound{}) or_return
            if lhs.text!=rhs.text || lhs.text && !equality {return}
            if equality && (lhs.kind==.Enum || rhs.kind==.Enum) && lhs.choices_type!=rhs.choices_type {return}
            if equality && lhs.kind==.Float && lhs.size==4 {
                last:=&p.instance.code[len(p.instance.code)-1]
                if last.op==.Literal {last.value.number=f64(f32(last.value.number))}
            }
            expr_emit(p,bin.op) or_return
            lhs={kind=.Bool if bin.precedence<=4 else .Float}
            found=true
            break
        }
        if !found {break}
    }
    if minimum==0 && expr_take(p,"?") {
        if lhs.text {return}
        yes:=expr_parse(p,depth+1,0,hint) or_return
        if !expr_take(p,":") {return}
        no:=expr_parse(p,depth+1,0,hint if hint.bound || yes.text else yes) or_return
        if yes.text!=no.text {return}
        expr_emit(p,.Choose) or_return
        lhs=yes
        if !yes.text && (yes.kind!=no.kind || yes.choices_type!=no.choices_type) {lhs={kind=.Float}}
    }
    return lhs,true
}

@(private)
expr_bind :: proc(inst:^Tree_Instance,scope:Bind_Scope,source:string,want:Bind_Kind,hint:Bound={}) -> (b:Bound,ok:bool) {
    if source=="" {return {},true}
    p:=Expr_Parser{inst,scope,source,len(inst.code)}
    defer if !ok {
        inst.failure.simple_path=source[0]!='$' && strings.index_any(source," +-*/<>=!?()&|")==-1
        base.truncate(&inst.code,p.first)
        tree_text_set(inst.failure.reason[:],fmt.tprintf("invalid expression '%s' near '%s': check paths, types and operators",source,p.rest))
    }
    result:=expr_parse(&p,0,0,hint) or_return
    if strings.trim_space(p.rest)!="" {return}
    if want==.Name {
        if !result.text && result.kind!=.Enum {return}
    } else if result.text && want!=.Shown {return}
    code:=inst.code[p.first:]
    if len(code)==1 && code[0].op==.Read {
        base.truncate(&inst.code,p.first)
        return result,true
    }
    result.bound,result.first,result.ops,result.region=true,u32(p.first),u32(len(code)),-1
    result.size=0
    return result,true
}

@(private)
expr_read :: proc(values:rawptr,b:Bound,copy:int) -> (v:Expr_Value) {
    field:=local_at(b,copy)
    if field.text {v.text=bound_bytes(values,field)} else {
        v.number=bound_number(values,field)
        if field.kind==.Enum {v.text=bound_choice(values,field)}
    }
    return
}

@(private)
expr_eval :: proc(inst:^Tree_Instance,values:rawptr,b:Bound,copy:int) -> Expr_Value {
    if b.ops==0 {return expr_read(values,b,copy)}
    stack:[2*EXPR_DEPTH+1]Expr_Value
    n:=0
    for &op in inst.code[b.first:][:b.ops] {
        #partial switch op.op {
        case .Read: stack[n]=expr_read(values,op.field,copy);n+=1
        case .Literal: stack[n]=op.value;n+=1
        case .Length:
            f:=local_at(op.field,copy)
            length:=int(f.count)
            if f.text {length=len(bound_bytes(values,f))} else if f.kind!=.Array {
                length=(^int)(bound_address(values,f))^
            }
            stack[n]={number=f64(length)};n+=1
        case .Text_Length: stack[n-1]={number=f64(len(stack[n-1].text))}
        case .Translate: stack[n-1].text,_=inst.localize(inst.localize_user,stack[n-1].text)
        case .Negate: stack[n-1]={number=-stack[n-1].number}
        case .Not: stack[n-1]={number=f64(int(stack[n-1].number==0))}
        case .Choose:
            n-=2
            stack[n-1]=stack[n] if stack[n-1].number!=0 else stack[n+1]
        case:
            n-=1
            a,c:=stack[n-1],stack[n]
            x,y:=a.number,c.number
            v:f64
            #partial switch op.op {
            case .Multiply: v=x*y
            case .Divide: if y!=0 {v=x/y}
            case .Add: v=x+y
            case .Subtract: v=x-y
            case .Less: v=f64(int(x<y))
            case .Greater: v=f64(int(x>y))
            case .At_Most: v=f64(int(x<=y))
            case .At_Least: v=f64(int(x>=y))
            case .Equal: v=f64(int(x==y && a.text==c.text))
            case .Unequal: v=f64(int(x!=y || a.text!=c.text))
            case .And: v=f64(int(x!=0 && y!=0))
            case .Or: v=f64(int(x!=0 || y!=0))
            }
            stack[n-1]={number=v if v-v==0 else 0}
        }
    }
    return stack[0]
}

@(private)
expr_dirty :: proc(inst:^Tree_Instance,b:Bound) -> bool {
    if b.ops==0 {return bound_dirty(inst,b)}
    for &op in inst.code[b.first:][:b.ops] {
        if op.op==.Translate && inst.locale_dirty || bound_dirty(inst,op.field) {return true}
    }
    return false
}
