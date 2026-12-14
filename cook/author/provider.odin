package author

import "base:runtime"
import "mirai:core"

// A plugin supplies a provider as the sole field of an Editor storage.
// Its default is available from the library even without an editor session.
provider_is :: proc(storage:^core.Storage_Info,$T:typeid) -> bool {
    if storage.place!=.Editor || storage.default==nil || storage.info==nil ||
       storage.info.size!=size_of(T) {return false}
    fields,ok:=runtime.type_info_base(storage.info).variant.(^runtime.Type_Info_Struct)
    return ok && fields.field_count==1 && fields.types[0].id==T
}
