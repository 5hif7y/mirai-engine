#+build windows
package base

import "core:os"
import win "core:sys/windows"

// Windows can clone blocks during a native copy on ReFS. A volume without
// that support still gives the caller a private file. Never replace a target.
file_clone :: proc(from,to:string,mode:os.Permissions) -> bool {
    a,ea:=file_path(from)
    b,eb:=file_path(to)
    if ea!=nil || eb!=nil {return false}
    wa:=win.utf8_to_wstring(a,context.temp_allocator)
    wb:=win.utf8_to_wstring(b,context.temp_allocator)
    return wa!=nil && wb!=nil && bool(win.CopyFileW(wa,wb,true))
}
