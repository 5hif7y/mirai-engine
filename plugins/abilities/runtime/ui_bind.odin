package abilities

import "core:fmt"
import "core:math"
import "core:strings"
import "mirai:core"
import "mirai:host"
import "mirai:std/base"

@(storage,life="host")
Ability_UI :: struct {provider:host.UI_Bind_Provider}
ABILITY_UI_DEFAULT :: Ability_UI{provider={namespace="ability",resolve=ability_bind,paths=ability_paths}}

@(private)
ability_paths :: proc(info:^core.World_Info) -> []host.UI_Bind_Path {
    paths:=make([dynamic]host.UI_Bind_Path,context.temp_allocator)
    for attr in core.names_of(info,Ability_Attribute) {
        if attr.value<=0 || attr.value>i64(max(u8)) {continue}
        append(&paths,host.UI_Bind_Path{path=attr.name},host.UI_Bind_Path{path=fmt.tprintf("max.%s",attr.name)})
    }
    for prefix in ([]string{"active","cooldown","cooldown_total","cooldown_ratio","charges"}) {
        append(&paths,host.UI_Bind_Path{prefix,core.Record(Ability)})
    }
    return paths[:]
}

@(private)
ability_bind :: proc(info:^core.World_Info,path:string) -> (b:host.UI_Bind,ok:bool) {
    kind,name:="attr",path
    if dot:=strings.index_byte(path,'.');dot>=0 {kind,name=path[:dot],path[dot+1:]}
    if name=="" || strings.index_byte(name,'.')>=0 {return}
    switch kind {
    case "attr","max":
        attribute:=core.name_value(info,Ability_Attribute,name) or_return
        if attribute<=0 || attribute>i64(max(u8)) {return}
        return {read=maximum_read if kind=="max" else attribute_read,key=int(attribute)},true
    case "active":   b.kind,b.read=.Flag,active_read
    case "cooldown": b.read=cooldown_read
    case "cooldown_total": b.read=cooldown_total_read
    case "cooldown_ratio": b.read=cooldown_ratio_read
    case "charges":  b.read=charges_read
    case: return
    }
    b.record,b.name=core.Record(Ability),base.name_hash(name)
    return b,true
}

// Entity bindings require the authored user and attributes. Runtime rows may
// still be absent before preparation, when bases apply and nothing is running.
@(private)
attribute_read :: proc(w:core.World_Read,e:core.Entity,key:int,_:^core.Record_Set) -> (host.UI_Bind_Value,bool) {
    user,found:=core.view(core.world_table_read(w,Ability_User),e)
    if !found {return {},false}
    local,_:=core.view(core.world_table_read(w,Ability_Local),e)
    v,ok:=ability_value(user.ptr,local.ptr,Ability_Attribute(key))
    return {number=v},ok
}

@(private)
maximum_read :: proc(w:core.World_Read,e:core.Entity,key:int,_:^core.Record_Set) -> (host.UI_Bind_Value,bool) {
    user,found:=core.view(core.world_table_read(w,Ability_User),e)
    if !found {return {},false}
    for entry in user.attributes {
        if int(entry.attribute)==key {return {number=entry.max},true}
    }
    return {},false
}

@(private)
active_read :: proc(w:core.World_Read,e:core.Entity,key:int,set:^core.Record_Set) -> (host.UI_Bind_Value,bool) {
    if _,ok:=core.view(core.world_table_read(w,Ability_User),e);!ok {return {},false}
    state,found:=core.view(core.world_table_read(w,Ability_State),e)
    row:=&set.rows[key]
    return {flag=found && state.ability==core.Record(Ability){row.table,row.row}},true
}

@(private)
cooldown_read :: proc(w:core.World_Read,e:core.Entity,key:int,set:^core.Record_Set) -> (host.UI_Bind_Value,bool) {
    if _,ok:=core.view(core.world_table_read(w,Ability_User),e);!ok {return {},false}
    track,found:=core.view(core.world_table_read(w,Ability_Tracking),e)
    time:=core.world_storage_read_of(w,core.Time)
    if !found || time.ptr==nil {return {},true}
    row:=&set.rows[key]
    ability:=core.Record(Ability){row.table,row.row}
    for c in track.cooldowns {
        if c.ability==ability && c.until>time.tick {
            return {number=f32(c.until-time.tick)*time.dt},true
        }
    }
    return {},true
}

@(private)
cooldown_total_read :: proc(_:core.World_Read,_:core.Entity,key:int,set:^core.Record_Set) -> (host.UI_Bind_Value,bool) {
    a:=record_at(core.Records(Ability){set},key)
    if a==nil {return {},false}
    return {number=a.cooldown},true
}

@(private)
cooldown_ratio_read :: proc(w:core.World_Read,e:core.Entity,key:int,set:^core.Record_Set) -> (host.UI_Bind_Value,bool) {
    total,ok:=cooldown_total_read(w,e,key,set)
    if !ok {return {},false}
    left,found:=cooldown_read(w,e,key,set)
    if !found || !(total.number>0) {return {},found}
    return {number=min(left.number/total.number,1)},true
}

// Whole uses covered by the upfront costs, independent of cooldowns and ongoing drains.
@(private)
charges_read :: proc(w:core.World_Read,e:core.Entity,key:int,set:^core.Record_Set) -> (host.UI_Bind_Value,bool) {
    a:=record_at(core.Records(Ability){set},key)
    user,found:=core.view(core.world_table_read(w,Ability_User),e)
    if !found || a==nil {return {},false}
    local,_:=core.view(core.world_table_read(w,Ability_Local),e)
    uses:=max(f32)
    for c,i in a.costs {
        if !(c.amount>0) {continue}
        value,has:=ability_value(user.ptr,local.ptr,c.attribute)
        if !has {return {},false}
        cost:=c.amount
        for more in a.costs[i+1:] {if more.attribute==c.attribute {cost+=more.amount}}
        uses=min(uses,max(0,math.floor(value/cost)))
    }
    return {number=uses if uses<max(f32) else 0},true
}
