package inventory

import "core:fmt"
import "core:strconv"
import "core:strings"
import "mirai:core"
import "mirai:host"
import "mirai:std/base"

@(storage,life="host")
Inventory_UI :: struct {provider:host.UI_Bind_Provider}
INVENTORY_UI_DEFAULT :: Inventory_UI{provider={namespace="inventory",resolve=inventory_bind,paths=inventory_paths}}

@(private)
inventory_paths :: proc(_:^core.World_Info) -> []host.UI_Bind_Path {
    paths,err:=make([]host.UI_Bind_Path,CELLS+EQUIPMENT+1,context.temp_allocator)
    if err!=nil {return nil}
    for i in 0..<CELLS+EQUIPMENT {paths[i].path=fmt.tprintf("%d",i)}
    paths[CELLS+EQUIPMENT]={"count",core.Record(Inventory_Item)}
    return paths
}

@(private)
inventory_bind :: proc(_: ^core.World_Info,path:string) -> (b:host.UI_Bind,ok:bool) {
    if strings.has_prefix(path,"count.") {
        name:=path[len("count."):]
        if name=="" || strings.index_byte(name,'.')>=0 {return}
        return {kind=.Count,read=item_count_read,record=core.Record(Inventory_Item),name=base.name_hash(name)},true
    }
    if len(path)>2 {return}
    for c in path {if c<'0' || c>'9' {return}}
    index:=strconv.parse_uint(path,10) or_return
    if index>=CELLS+EQUIPMENT {return}
    return {kind=.Count,read=slot_read,key=int(index)},true
}

@(private)
slot_read :: proc(w:core.World_Read,e:core.Entity,key:int,_:^core.Record_Set) -> (host.UI_Bind_Value,bool) {
    bag,found:=core.view(core.world_table_read(w,Inventory),e)
    if !found {return {},false}
    return {count=i64(bag.slots[key].count)},true
}

@(private)
item_count_read :: proc(w:core.World_Read,e:core.Entity,key:int,set:^core.Record_Set) -> (host.UI_Bind_Value,bool) {
    bag,found:=core.view(core.world_table_read(w,Inventory),e)
    if !found {return {},false}
    row:=set.rows[key]
    item:=core.Record(Inventory_Item){row.table,row.row}
    count:i64
    for slot in bag.slots {if slot.item==item {count+=i64(slot.count)}}
    return {count=count},true
}
