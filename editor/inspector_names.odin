package editor

import "core:fmt"
import "core:mem"
import "mirai:core"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:editor/kit"
import "mirai:ui"

// The names a text field takes (`names=clip` in its tag): what declares them, a
// plugin, lists them for the field, so nobody writes a clip, a bone or an
// action by hand. A name nothing has any more shows as missing, and one typed
// in the search is taken as it is: what it names may come later.

// Whose names a field asks for.
Names_Query :: struct {
    session:^Session,
    world:core.World_Ref,
    kind:string,          // of the names: the names= of the field
    current:string,       // what the text holds
    entity:core.Entity,   // whose component has the field; NONE: a table of game data, whose rows no entity owns
    component:typeid,     // that component
    value:rawptr,         // and its value; of a panel, the Held_Values it names (user)
}

// A storage of an editor package whose sole field is this lists the names of
// the kinds it knows, in the temporary allocator; ok is false for the others.
Names_Provider :: struct {
    list:proc(q:Names_Query) -> (names:[]string,ok:bool),
}

@(private)
names_listed :: proc(q:Names_Query) -> (names:[]string,ok:bool) {
    p:=providers(q.session)
    for &provider in p.names[:p.name_count] {
        if names,ok=provider.list(q);ok {return}
    }
    return
}

// The names of the field of what the rows show.
@(private)
inspect_names :: proc(c:^Inspect,kind:string,current:="") -> (names:[]string,ok:bool) {
    if kind=="" {return}
    q:=Names_Query{session=c.s,world=c.w,kind=kind,current=current}
    if c.source!=nil && c.source.names!=nil {
        q.value=c.source.user
        if names,ok=c.source.names(q);ok {return}
    }
    if len(c.entities)>0 && c.t!=nil {q.entity,q.component,q.value=c.entities[len(c.entities)-1],c.t.type,c.value}
    return names_listed(q)
}

// The list of the names a text of a fixed size takes. True when it changed the text.
name_choice :: proc(ctx:^ui.Context,id:ui.Id,names:[]string,text:[]u8) -> (changed:bool) {
    current:=base.text_get(text)
    options:=make([dynamic]string,0,len(names)+2,context.temp_allocator)
    append(&options,"None")
    selected:=0 if current=="" else -1
    for name in names {
        if name==current {selected=len(options)}
        append(&options,name)
    }
    typed:string
    if ui.dropdown(ctx,id,{list=options[:]},&selected,{width=-1,height=ui.metric(ctx,"row"),searchable=true,empty=fmt.tprintf("%s (missing)",current)},&typed) && selected>=0 {
        typed=options[selected] if selected>0 else ""
        changed=true
    }
    if !changed && typed=="" {return}
    mem.zero_slice(text)
    base.text_set(text,typed)
    return true
}

// A text that names something: a list of the names there are. False when nothing lists that kind.
@(private)
name_row :: proc(c:^Inspect,label,kind:string,offset:uintptr,count:int) -> bool {
    names,ok:=inspect_names(c,kind,base.text_get(c.value[offset:][:count]))
    if !ok {return false}
    ctx:=c.s.gui.ctx
    if kit.property(ctx,label) {
        buffer:=make([]u8,count,context.temp_allocator)
        copy(buffer,c.value[offset:][:count])
        if name_choice(ctx,ui.id(ctx,"name",int(offset)+1),names,buffer) {inspect_write(c,int(offset),buffer)}
    }
    return true
}

// An integer whose bits have names, in their order: a box for each that has one.
@(private)
name_bits_row :: proc(c:^Inspect,info:serial.Type,label,kind:string,offset:uintptr) -> bool {
    names,ok:=inspect_names(c,kind)
    if !ok {return false}
    members:=make([dynamic]serial.Choice,0,len(names),context.temp_allocator)
    for name,bit in names {if name!="" && bit<int(info.size)*8 {append(&members,serial.Choice{name,i64(bit)})}}
    ctx:=c.s.gui.ctx
    bits:[8]u8
    mem.copy(&bits,&c.value[offset],int(info.size))
    if bit_set_field(ctx,ui.id(ctx,"name_bits",int(offset)+1),label,bits[:info.size],members[:]) {inspect_write(c,int(offset),bits[:info.size])}
    return true
}
