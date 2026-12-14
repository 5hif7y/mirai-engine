package author

import "base:runtime"
import "core:os"
import "mirai:core"
import erender "mirai:engine/render"
import escene "mirai:engine/scene"
import "mirai:project"
import "mirai:std/serial"

// The file target only needs portable table layouts. In particular, this is
// never a World that can be instantiated or passed to a runtime procedure.
@(private)
scene_types :: proc(p:^Project) -> string {
    path:=project.path(p.root,".mirai","gen","world_schema.bin",allocator=context.temp_allocator)
    data,error:=os.read_entire_file(path,context.temp_allocator)
    if error!=nil || !scene_tables(p,data) {
        return "missing or invalid .mirai/gen/world_schema.bin. Run mirai generate <project> after fixing type declarations"
    }
    return ""
}

@(private)
scene_tables :: proc(p:^Project,data:[]u8) -> bool {
    context.allocator=context.temp_allocator
    r:=serial.reader_init(data)
    ws:=new(core.World_Schema)
    if ws==nil {return false}
    ws.allocator=context.allocator
    if serial.schema_read(&r,&ws.schema)!=.None || serial.read_varint(&r)!=1 {return false}
    count:=serial.read_count(&r,5)
    if r.failed {return false}
    tables,failed:=make([]core.Table_Info,count)
    values,no_values:=make([]core.Value_Schema,count)
    if failed!=nil || no_values!=nil {return false}
    n:=0
    // The root directory follows the serial.Schema (cook/build/world_schema.odin).
    for _ in 0..<count {
        index:=serial.Type_Index(serial.read_u16(&r))
        flags:=serial.read_u8(&r)
        library,name:=serial.read_string(&r),serial.read_string(&r)
        if r.failed || flags>11 || flags&3>u8(core.Place.Editor) || library=="" || name=="" {return false}
        if index==serial.TYPE_NONE {continue}
        if !serial.type_valid(&ws.schema,index) {return false}
        if flags!=u8(core.Place.World) {continue} // no storages, editor or derived tables
        tables[n]={name=name,library=library,was=ws.schema.types[index].was}
        // These engine types have structural keys or built-in component defaults.
        for id in ([]typeid{core.Transform,core.Name,core.Id,core.Parent,core.Disabled,
                            erender.Hidden,escene.Prefab_Instance,escene.Prefab_Member,
                            escene.Section_Member,erender.Material_Values,erender.Camera,
                            erender.Exposure,erender.Draw_Offset}) {
            if type_info_of(id).variant.(^runtime.Type_Info_Named).name==name {tables[n].type=id;break}
        }
        if !core.value_schema_init(ws,&values[n],index) {return false}
        n+=1
    }
    if serial.reader_remaining(&r)!=0 || n==0 {return false}
    ws.tables=values[:n]
    p.portable={schema=ws,tables=tables[:n]}
    p.info=&p.portable
    return true
}
