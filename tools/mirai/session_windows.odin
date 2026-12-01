#+build windows
package main

import "core:fmt"
import "core:os"
import "core:strings"
import win "core:sys/windows"

// Ends a process and waits for it to be gone. os.process_kill cannot with a
// handle of os.process_open, which lacks PROCESS_TERMINATE (see ODIN_WORKAROUNDS).
process_kill_pid :: proc(pid:int) -> bool {
    handle:=win.OpenProcess(win.PROCESS_TERMINATE|win.SYNCHRONIZE,false,win.DWORD(pid))
    if handle==nil {return false}
    defer win.CloseHandle(handle)
    return bool(win.TerminateProcess(handle,1)) && win.WaitForSingleObject(handle,5000)==win.WAIT_OBJECT_0
}

// Always false: os.copy_file goes through CopyFileW, which shares the blocks
// itself where the volume can (ReFS and Dev Drive).
session_file_clone :: proc(from,to:string) -> bool {return false}

// Makes link, which must not exist, a link to the folder at target (an
// absolute path): a junction (a mount point reparse point), which needs no
// privilege and which removing link deletes alone (RemoveDirectoryW).
session_folder_link :: proc(target,link:string) -> os.Error {
    full,_:=strings.replace_all(target,"/",`\`,context.temp_allocator)
    substitute:=win.utf8_to_utf16(fmt.tprintf(`\??\%s`,full),context.temp_allocator)
    printed:=win.utf8_to_utf16(full,context.temp_allocator)
    if substitute==nil || printed==nil {return .Invalid_Path}
    // REPARSE_DATA_BUFFER with its MOUNT_POINT_REPARSE_BUFFER: both names, each ended by a 0.
    Header :: struct #packed {tag:u32,length,reserved,substitute_offset,substitute_length,printed_offset,printed_length:u16}
    names:=len(substitute)+1+len(printed)+1
    size:=size_of(Header)+2*names
    if size>16*1024 {return .Invalid_Path}
    data:=make([]u8,size,context.temp_allocator)
    if data==nil {return .Out_Of_Memory}
    (^Header)(raw_data(data))^={win.IO_REPARSE_TAG_MOUNT_POINT,u16(size-8),0,0,u16(2*len(substitute)),u16(2*len(substitute)+2),u16(2*len(printed))}
    path:=([^]u16)(raw_data(data[size_of(Header):]))[:names]
    copy(path,substitute)
    copy(path[len(substitute)+1:],printed)
    os.make_directory(link) or_return
    handle:=win.CreateFileW(win.utf8_to_wstring(link,context.temp_allocator),win.GENERIC_WRITE,0,nil,win.OPEN_EXISTING,win.FILE_FLAG_OPEN_REPARSE_POINT|win.FILE_FLAG_BACKUP_SEMANTICS,nil)
    failed:os.Error
    if handle==win.INVALID_HANDLE_VALUE {failed=os.Platform_Error(win.GetLastError())} else {
        returned:win.DWORD
        if !win.DeviceIoControl(handle,win.FSCTL_SET_REPARSE_POINT,raw_data(data),win.DWORD(size),nil,0,&returned,nil) {failed=os.Platform_Error(win.GetLastError())}
        win.CloseHandle(handle)
    }
    if failed!=nil {_=os.remove(link)}
    return failed
}
