package workspace

import "core:os"
import "core:time"
import "mirai:project"
import "mirai:std/base"

@(private)
schema_tree :: proc(folder:string,key:u64,total:^u64,depth:=0) -> bool {
    entries,error:=base.folder_list(folder,context.temp_allocator)
    if error!=nil {return depth==0 && error==.Not_Exist}
    for entry in entries {
        if schema_skip(entry.name) {continue}
        directory,size,modified:=entry.kind==.Folder,i64(entry.size),entry.modified
        if entry.kind==.Other {
            target,err:=os.stat(project.path(folder,entry.name),context.temp_allocator)
            if err!=nil {return false}
            directory=target.type==.Directory
            size,modified=target.size,time.to_unix_nanoseconds(target.modification_time)
        }
        if directory {
            if !schema_child(folder,entry.name,key,total,depth+1) {return false}
        } else if schema_source(entry.name) {
            total^+=schema_stamp(key,entry.name,size,modified)
        }
    }
    return true
}
