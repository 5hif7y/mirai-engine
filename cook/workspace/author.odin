package workspace

import "mirai:project"

// Each working copy owns its edits, independent of the checkout's shared build locks.
writer_path :: proc(root:string) -> string {
    return project.path(root,".mirai","writer.lock",allocator=context.temp_allocator)
}

// Both the CLI dispatcher and the offline author use the same command classes.
author_writes :: proc(kind,verb:string) -> bool {
    switch kind {
    case "scene","ui": return verb=="write" || verb=="patch"
    case "records": return verb=="create" || verb=="write" || verb=="patch"
    case "texts": return verb=="set" || verb=="import"
    }
    return false
}

author_runtime :: proc(kind,verb:string) -> bool {
    return verb=="check" && (kind=="scene" || kind=="ui" || kind=="records") || kind=="ui" && verb=="paths"
}

// Repeating asset/document pairs or text triples uses a single project and lock.
author_stride :: proc(verb:string) -> int {
    switch verb {
    case "read","import": return 1
    case "write","patch": return 2
    case "set": return 3
    }
    return 0
}
