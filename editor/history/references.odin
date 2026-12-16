package history

import "base:intrinsics"
import "mirai:core"
import "mirai:engine/scene"
import "mirai:std/base"

// The journal image mirrors runtime rows, including the fields waiting for a section.
// An undo step instead keeps the same stable ids as a change set.
@(private)
journal_pending :: proc(w:core.World_Ref) -> ^scene.Unresolved_References {
    return core.world_storage_read_of(core.world_read(w),scene.Unresolved_References).ptr
}

journal_pending_take :: proc(edits:^Edits,w:core.World_Ref) -> bool {
    pending:=journal_pending(w)
    if pending==nil {clear(&edits.pending.items);return true}
    if resize(&edits.pending.items,len(pending.items))!=nil {return false}
    copy(edits.pending.items[:],pending.items[:])
    return true
}

@(private)
reference_ids :: proc(edits:^Edits,w:core.World_Ref,id_table,table:int,e:core.Entity,
                      value:rawptr,pending:^scene.Unresolved_References) {
    hash:=base.name_hash(w.info.tables[table].name)
    for at in w.info.schema.tables[table].entities {
        field:=(^u64)(uintptr(value)+uintptr(at))
        target:=core.Entity(intrinsics.unaligned_load(field))
        id:=journal_id(edits,w,id_table,target) if target!=core.NONE else
            scene.unresolved_target(pending,e,hash,at)
        intrinsics.unaligned_store(field,u64(id))
    }
}

@(private)
reference_entity :: proc(w:core.World_Ref,id:base.Entity_Id) -> core.Entity {
    target:=change_entity(w,id)
    if target!=core.NONE {
        dormant:=core.world_table_of(w,scene.Dormant)
        if dormant!=nil && core.raw_row(core.raw(dormant),target)>=0 {return core.NONE}
    }
    return target
}

// Materialize a canonical row. A missing row clears all its pending fields.
@(private)
references_put :: proc(w:core.World_Ref,table:int,e:core.Entity,value:rawptr) {
    pending:=core.world_storage_of(w,scene.Unresolved_References)
    hash:=base.name_hash(w.info.tables[table].name)
    for at in w.info.schema.tables[table].entities {
        scene.unresolved_forget(pending,e,hash,at)
        if value==nil {continue}
        field:=(^u64)(uintptr(value)+uintptr(at))
        id:=base.Entity_Id(intrinsics.unaligned_load(field))
        target:=reference_entity(w,id)
        if id!=0 && target==core.NONE && pending!=nil {
            append(&pending.items,scene.Unresolved_Reference{e,hash,at,id})
        }
        intrinsics.unaligned_store(field,u64(target))
    }
}
