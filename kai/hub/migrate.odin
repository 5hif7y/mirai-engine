package hub

import "core:fmt"
import "core:os"
import "core:strings"
import "mirai:kai/authority"

// The one step from the folder of a server of wire kai/20 (team documents of
// version 5 and refs documents of version 2) or kai/21 (refs documents of
// version 3) to this one's, and of what the extension keeps there. Only
// `kai serve --migrate` runs it, with no server on the folder: a server refuses
// the older formats. Every document is read before any is written, and what the
// extension keeps goes last: a run that was cut is run again. Empty when done,
// else why not.
server_migrate :: proc(root:string,x:=Extension{}) -> (why:string) {
    state:=strings.concatenate({root,"/state"},context.temp_allocator)
    if !os.is_dir(state) {return "the folder holds no state of a Kai server"}
    if x.migrate_begin!=nil {
        if why=x.migrate_begin(x.data,root);why!="" {return}
    }
    why=documents_migrate(state)
    if x.migrate_end!=nil {
        if last:=x.migrate_end(x.data,why=="");why=="" {why=last}
    }
    return
}

@(private)
documents_migrate :: proc(state:string) -> (why:string) {
    folder:Folder
    if !folder_init(&folder,state,context.allocator) {return "memory ran out"}
    defer folder_destroy(&folder)
    Doc :: struct {name:string,bytes:[]u8,version:authority.Version}
    docs:=make([dynamic]Doc,context.temp_allocator)
    b:=folder_backing(&folder)
    for x in MIGRATED {
        names,e:=b.list(b.data,x.prefix,context.temp_allocator)
        if e!=.None {return "the documents of the server do not list: nothing was changed"}
        for name in names {
            if !doc_named(name) {continue}
            old,at,oe:=b.get(b.data,name,context.temp_allocator)
            if oe!=.None {return fmt.tprintf("%s does not read (%v): nothing was changed",name,oe)}
            held,reads:=authority.doc_version(x.kind,old)
            oldest:=authority.DOC_MIGRATES
            if held!=0 && (held<oldest[x.kind] || held>reads) {
                return fmt.tprintf("%s is of version %d and this step takes %d to %d: nothing was changed",
                                   name,held,oldest[x.kind],reads)
            }
            next,de:=authority.doc_migrate(x.kind,old)
            if de!=.None {
                return fmt.tprintf("%s is damaged (version %d, %v): restore it from a backup; nothing was changed",
                                   name,held,de)
            }
            if raw_data(next)!=raw_data(old) {append(&docs,Doc{name,next,at})}
        }
    }
    for d in docs {
        if _,pe:=b.put(b.data,d.name,d.bytes,d.version);pe!=.None {return "a document could not be written: check the disk, then run it again"}
    }
    return ""
}
