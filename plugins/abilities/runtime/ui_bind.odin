package abilities

import "core:math"
import "core:strings"
import "mirai:core"
import "mirai:host"
import "mirai:std/base"

@(storage,host)
Ability_UI :: struct {provider:host.UI_Bind_Provider}
ABILITY_UI_DEFAULT :: Ability_UI{provider={namespace="ability",resolve=ability_bind}}

@(private)
ability_bind :: proc(info:^core.World_Info,path:string) -> (b:host.UI_Bind,ok:bool) {
    kind,name:="attr",path
    if dot:=strings.index_byte(path,'.');dot>=0 {kind,name=path[:dot],path[dot+1:]}
    if name=="" || strings.index_byte(name,'.')>=0 {return}
    switch kind {
    case "attr":
        attribute:=core.name_value(info,Ability_Attribute,name) or_return
        if attribute<=0 || attribute>i64(max(u8)) {return}
        return {read=attribute_read,key=int(attribute)},true
    case "active":   b.kind,b.read=.Flag,active_read
    case "cooldown": b.read=cooldown_read
    case "charges":  b.read=charges_read
    case: return
    }
    b.record,b.name=core.Record(Ability),base.name_hash(name)
    return b,true
}

@(private)
attribute_read :: proc(w:core.World_Read,e:core.Entity,key:int,_:^core.Record_Set) -> (host.UI_Bind_Value,bool) {
    user,found:=core.view(core.world_table_read(w,Ability_User),e)
    if !found {return {},false}
    local,_:=core.view(core.world_table_read(w,Ability_Local),e)
    v,ok:=ability_value(user.ptr,local.ptr,Ability_Attribute(key))
    return {number=v},ok
}

@(private)
active_read :: proc(w:core.World_Read,e:core.Entity,key:int,set:^core.Record_Set) -> (host.UI_Bind_Value,bool) {
    state,found:=core.view(core.world_table_read(w,Ability_State),e)
    row:=&set.rows[key]
    return {flag=found && state.ability==core.Record(Ability){row.table,row.row}},true
}

@(private)
cooldown_read :: proc(w:core.World_Read,e:core.Entity,key:int,set:^core.Record_Set) -> (host.UI_Bind_Value,bool) {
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
        if !has {return {},true}
        cost:=c.amount
        for more in a.costs[i+1:] {if more.attribute==c.attribute {cost+=more.amount}}
        uses=min(uses,math.floor(value/cost))
    }
    return {number=uses if uses<max(f32) else 0},true
}
