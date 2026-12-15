package author

import "base:runtime"
import "core:os"
import "mirai:cook/workspace"
import "mirai:core"
import erender "mirai:engine/render"
import escene "mirai:engine/scene"
import "mirai:project"
import "mirai:std/serial"

// Portable table layouts never instantiate a runtime world.
@(private)
scene_types :: proc(p:^Project,opened:^project.Project) -> string {
    path:=project.path(opened.root,".mirai","gen",core.WORLD_SCHEMA_FILE,allocator=context.temp_allocator)
    data,error:=os.read_entire_file(path,context.temp_allocator)
    if error!=nil {return "cannot read .mirai/gen/world_schema.bin. Run mirai generate <project>"}
    sources,problem:=scene_tables(p,data)
    if problem==.Version {return ".mirai/gen/world_schema.bin version mismatch. Run mirai generate <project>"}
    if problem==.Out_Of_Memory {return "out of memory reading .mirai/gen/world_schema.bin"}
    if problem!=.None {return "invalid .mirai/gen/world_schema.bin. Run mirai generate <project>"}
    if current,ok:=workspace.schema_fingerprint(opened);!ok || current!=sources {
        return "stale .mirai/gen/world_schema.bin. Component sources changed. Run mirai generate <project>"
    }
    return ""
}

@(private)
scene_tables :: proc(p:^Project,data:[]u8) -> (sources:u64,problem:serial.Schema_Error) {
    context.allocator=context.temp_allocator
    ws:=new(core.World_Schema)
    if ws==nil {return 0,.Out_Of_Memory}
    ws.allocator=context.allocator
    entries,fingerprint,error:=core.world_schema_read(data,&ws.schema)
    if error!=.None {return 0,error}
    tables,failed:=make([]core.Table_Info,len(entries))
    values,no_values:=make([]core.Value_Schema,len(entries))
    if failed!=nil || no_values!=nil {return 0,.Out_Of_Memory}
    n:=0
    for e in entries {
        if e.type==serial.TYPE_NONE || e.storage || e.derived || e.place!=.World {continue}
        tables[n]={name=e.name,library=e.library,was=ws.schema.types[e.type].was}
        for id in ([]typeid{core.Transform,core.Name,core.Id,core.Parent,core.Disabled,
                            erender.Hidden,escene.Prefab_Instance,escene.Prefab_Member,
                            escene.Section_Member,erender.Material_Values,erender.Camera,
                            erender.Exposure,erender.Draw_Offset}) {
            named:=type_info_of(id).variant.(^runtime.Type_Info_Named)
            if named.pkg==e.library && named.name==e.name {tables[n].type=id;break}
        }
        if !core.value_schema_init(ws,&values[n],e.type) {return 0,.Out_Of_Memory}
        values[n].default_unavailable=e.default_unavailable
        n+=1
    }
    if n==0 {return 0,.Invalid_Type}
    ws.tables=values[:n]
    p.portable={schema=ws,tables=tables[:n]}
    p.info=&p.portable
    return fingerprint,.None
}
