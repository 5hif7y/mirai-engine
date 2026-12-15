package host

import "base:runtime"
import "core:log"
import "mirai:core"

// A single-field host or editor storage supplies its hook even to offline tools.
provider_is :: proc(storage:^core.Storage_Info,place:core.Place,$T:typeid) -> bool {
    if place==.World || storage.place!=place || storage.by_world || storage.info==nil {return false}
    fields,ok:=runtime.type_info_base(storage.info).variant.(^runtime.Type_Info_Struct)
    if !ok {return false}
    for i in 0..<fields.field_count {
        if fields.types[i].id!=T {continue}
        if fields.field_count!=1 || storage.info.size!=size_of(T) {
            log.errorf("%s.%s: %v must be the only field of its provider storage (found %d fields)",
                storage.library,storage.name,typeid_of(T),fields.field_count)
            return false
        }
        if storage.default==nil {
            log.errorf("%s.%s: a %v provider needs a storage default",storage.library,storage.name,typeid_of(T))
            return false
        }
        return true
    }
    return false
}
