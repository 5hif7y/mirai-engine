#+build !windows
package workspace

import "core:strings"
import "core:sys/posix"
import "core:time"

// fstatat needs neither a file handle nor the absolute path of each source.
@(private)
schema_tree :: proc(folder:string,key:u64,total:^u64,depth:=0) -> bool {
    path,oom:=strings.clone_to_cstring(folder,context.temp_allocator)
    if oom!=nil {return false}
    dir:=posix.opendir(path)
    if dir==nil {return depth==0 && posix.errno()==.ENOENT}
    defer posix.closedir(dir)
    fd:=posix.dirfd(dir)
    for {
        posix.set_errno(.NONE)
        entry:=posix.readdir(dir)
        if entry==nil {return posix.errno()==.NONE}
        child:=cstring(&entry.d_name[0])
        name:=string(child)
        if schema_skip(name) {continue}
        if entry.d_type==.DIR {
            if !schema_child(folder,name,key,total,depth+1) {return false}
            continue
        }
        source:=schema_source(name)
        if !source && entry.d_type==.REG {continue}
        s:posix.stat_t=---
        if posix.fstatat(fd,child,&s,{})!=.OK {return false}
        if posix.S_ISDIR(s.st_mode) {
            if !schema_child(folder,name,key,total,depth+1) {return false}
        } else if source {
            modified:=i64(s.st_mtim.tv_sec)*i64(time.Second)+i64(s.st_mtim.tv_nsec)
            total^+=schema_stamp(key,name,i64(s.st_size),modified)
        }
    }
}
