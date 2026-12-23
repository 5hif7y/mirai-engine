#+build windows
package base

import "core:mem"
import "core:os"
import "core:slice"
import win32 "core:sys/windows"
import "core:time"

Read_File :: win32.HANDLE

// Readers share delete, so a save renames over a file another reader holds.
file_open_read :: proc(path:string) -> (Read_File,File_Error) {
    wide:=file_wide(path)
    if wide==nil {return nil,.Open}
    file:=win32.CreateFileW(wide,win32.FILE_GENERIC_READ,win32.FILE_SHARE_READ|win32.FILE_SHARE_WRITE|win32.FILE_SHARE_DELETE,nil,win32.OPEN_EXISTING,win32.FILE_ATTRIBUTE_NORMAL,nil)
    if file!=win32.INVALID_HANDLE {return file,.None}
    error:=win32.GetLastError()
    return nil,error==win32.ERROR_FILE_NOT_FOUND || error==win32.ERROR_PATH_NOT_FOUND?.Not_Found:.Open
}

file_close :: proc(file:Read_File) {win32.CloseHandle(file)}

file_size :: proc(file:Read_File) -> (i64,bool) {
    size:win32.LARGE_INTEGER
    sized:=win32.GetFileSizeEx(file,&size)
    return i64(size),bool(sized)
}

file_read_at :: proc(file:Read_File,offset:i64,out:[]u8) -> bool {
    for total:=0;total<len(out); {
        at:win32.OVERLAPPED
        at.OffsetFull=u64(offset+i64(total))
        count:win32.DWORD
        if !win32.ReadFile(file,raw_data(out[total:]),win32.DWORD(min(len(out)-total,1<<30)),&count,&at) || count==0 {return false}
        total+=int(count)
    }
    return true
}

// How long a step of a save (create the staging file, open it to read, rename it) waits for a
// scanner or an indexer that holds the file.
@(private)
HELD_PATIENCE :: time.Second

// The staging file, empty, to write. A save that failed because a scanner held its staging file could
// not remove it either, and the next one finds it, maybe held still. Denied access fails at once: here
// it is the folder's.
@(private)
staging_create :: proc(native:string) -> ^os.File {
    wide:=win32.utf8_to_wstring(native,context.temp_allocator)
    if wide==nil {return nil}
    start:=time.tick_now()
    for {
        handle:=win32.CreateFileW(wide,win32.FILE_GENERIC_WRITE,win32.FILE_SHARE_READ|win32.FILE_SHARE_WRITE,nil,win32.CREATE_ALWAYS,win32.FILE_ATTRIBUTE_NORMAL,nil)
        if handle!=win32.INVALID_HANDLE {
            file:=os.new_file(uintptr(handle),native)
            if file==nil {win32.CloseHandle(handle)}
            return file
        }
        error:=win32.GetLastError()
        if error!=win32.ERROR_SHARING_VIOLATION || !file_held(error,start) {return nil}
    }
}

// file_open_read of a staging file just closed: a scanner may hold it without sharing reads.
@(private)
staging_open_read :: proc(path:string) -> (file:Read_File,error:File_Error) {
    start:=time.tick_now()
    for {
        file,error=file_open_read(path)
        if error!=.Open || !file_held(win32.GetLastError(),start) {return}
    }
}

@(private="file")
Rename_Info :: struct {flags:u32,root:win32.HANDLE,name_bytes:u32,name:[1]u16}

// A rename with POSIX semantics replaces a file that readers hold open with FILE_SHARE_DELETE; a
// scanner or an indexer that opened either file without sharing delete holds it a moment, so
// opening the staging file and renaming it both retry (Godot retries the same way). A file system
// without POSIX renames (FAT) takes the plain replace.
@(private)
file_replace :: proc(from,to:string) -> bool {
    FILE_RENAME_INFO_EX :: win32.FILE_INFO_BY_HANDLE_CLASS(22)
    FILE_RENAME_FLAG_REPLACE_IF_EXISTS :: 0x1
    FILE_RENAME_FLAG_POSIX_SEMANTICS :: 0x2
    wide_from:=file_wide(from)
    native,native_error:=file_path(to)
    if native_error!=nil || wide_from==nil {return false}
    target:=win32.utf8_to_utf16(native,context.temp_allocator)
    info_bytes,alloc_error:=mem.alloc_bytes(int(offset_of(Rename_Info,name))+size_of(u16)*(len(target)+1),align_of(Rename_Info),context.temp_allocator)
    if target==nil || alloc_error!=nil {return false}
    info:=(^Rename_Info)(raw_data(info_bytes))
    info^={flags=FILE_RENAME_FLAG_REPLACE_IF_EXISTS|FILE_RENAME_FLAG_POSIX_SEMANTICS,name_bytes=u32(size_of(u16)*len(target))}
    copy(info_bytes[offset_of(Rename_Info,name):],slice.to_bytes(target))
    start:=time.tick_now()
    staging:=win32.INVALID_HANDLE
    for {
        staging=win32.CreateFileW(wide_from,win32.DELETE|win32.SYNCHRONIZE,win32.FILE_SHARE_READ|win32.FILE_SHARE_WRITE|win32.FILE_SHARE_DELETE,nil,win32.OPEN_EXISTING,win32.FILE_ATTRIBUTE_NORMAL,nil)
        if staging!=win32.INVALID_HANDLE {break}
        if !file_held(win32.GetLastError(),start) {return false}
    }
    defer win32.CloseHandle(staging)
    class:=FILE_RENAME_INFO_EX
    for !win32.SetFileInformationByHandle(staging,class,info,win32.DWORD(len(info_bytes))) {
        switch error:=win32.GetLastError();error {
        case win32.ERROR_INVALID_PARAMETER,win32.ERROR_NOT_SUPPORTED,win32.ERROR_INVALID_FUNCTION:
            if class==.FileRenameInfo {return false}
            class,info.flags=.FileRenameInfo,1
        case:
            if !file_held(error,start) {return false}
        }
    }
    return true
}

// Whether another handle holds the file and there is patience left since start; pauses if so.
@(private="file")
file_held :: proc(error:win32.DWORD,start:time.Tick) -> bool {
    if error!=win32.ERROR_SHARING_VIOLATION && error!=win32.ERROR_ACCESS_DENIED {return false}
    if time.tick_since(start)>HELD_PATIENCE {return false}
    win32.Sleep(1)
    return true
}

@(private="file")
file_wide :: proc(path:string) -> win32.wstring {
    native,error:=file_path(path)
    return error==nil?win32.utf8_to_wstring(native,context.temp_allocator):nil
}
