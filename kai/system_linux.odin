package kai

import "base:intrinsics"
import "core:os"
import "core:sys/linux"
import "core:sys/posix"

// What a checkout wrote reaches the disk in files_sync, all at once.
@(private)
file_sync :: proc(file:^os.File) -> bool {return true}

// Makes what a checkout wrote under root outlive a power cut, in one flush of its
// file system rather than one per file. One that has none keeps an order of its own.
@(private)
files_sync :: proc(root:string,folders:[]string) -> bool {
    folder,e:=os.open(root)
    if e!=nil {return false}
    defer os.close(folder)
    return int(intrinsics.syscall(linux.SYS_syncfs,os.fd(folder)))==0
}

@(private)
rename_exclusive :: proc(from,to:cstring) -> Rename_Result {
    e:=linux.renameat2(linux.AT_FDCWD,from,linux.AT_FDCWD,to,{.NOREPLACE})
    return rename_result(e==.NONE,posix.Errno(e))
}

@(private)
flock_exclusive :: proc(fd:uintptr) -> bool {
    return linux.flock(linux.Fd(fd),{.EX,.NB})==.NONE
}

@(private)
flock_release :: proc(fd:uintptr) {linux.flock(linux.Fd(fd),{.UN})}
