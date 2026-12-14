package host

import "base:runtime"
import "mirai:core"

// A single-field host or editor storage supplies its hook even to offline tools.
provider_is :: proc(storage:^core.Storage_Info,place:core.Place,$T:typeid) -> bool {
    if place==.World || storage.place!=place || storage.by_world || storage.default==nil || storage.info==nil ||
       storage.info.size!=size_of(T) {return false}
    fields,ok:=runtime.type_info_base(storage.info).variant.(^runtime.Type_Info_Struct)
    return ok && fields.field_count==1 && fields.types[0].id==T
}
