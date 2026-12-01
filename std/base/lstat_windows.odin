package base

import "core:os"
import win "core:sys/windows"

// os.lstat that reports a symbolic link or a junction as .Symlink: on Windows
// os.lstat reads the reparse tag of the path and then drops it, so every link
// comes back as the folder or file it points to (ODIN_WORKAROUNDS). Other
// reparse points (cloud placeholders, deduplicated files) stay what they hold.
lstat :: proc(path:string,allocator:=context.allocator) -> (info:os.File_Info,error:os.Error) {
    info=os.lstat(path,allocator) or_return
    if info.type==.Symlink {return}
    native:=file_path(path) or_return
    wide:=win.utf8_to_wstring(native,context.temp_allocator)
    if wide==nil {return info,.Invalid_Path}
    if win.GetFileAttributesW(wide)&win.FILE_ATTRIBUTE_REPARSE_POINT==0 {return}
    found:win.WIN32_FIND_DATAW
    handle:=win.FindFirstFileW(wide,&found)
    if handle==win.INVALID_HANDLE_VALUE {return}
    win.FindClose(handle)
    // dwReserved0 holds the reparse tag of an entry with FILE_ATTRIBUTE_REPARSE_POINT.
    if found.dwReserved0==win.IO_REPARSE_TAG_SYMLINK || found.dwReserved0==win.IO_REPARSE_TAG_MOUNT_POINT {info.type=.Symlink}
    return
}
