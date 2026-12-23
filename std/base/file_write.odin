package base

import "core:fmt"
import "core:os"

File_Error :: enum u8 {
    None,
    Not_Found,
    Open,
    Read,
    Write,
    Rename,
    Too_Large,
    Out_Of_Memory,
    Invalid_Alignment, // not a power of two
}

// Writes a temporary file next to the destination and renames it over it: a
// reader sees the previous file or the new one, never a part of either. sync
// also waits for the device before the rename, which survives a power loss.
file_write_atomic :: proc(path:string,data:[]u8,sync:=false) -> File_Error {
    f:=file_atomic_begin(path) or_return
    if !file_atomic_write(&f,data) {file_atomic_abort(&f);return .Write}
    return file_atomic_commit(&f,sync)
}

// A file written in pieces next to its destination and renamed over it in
// file_atomic_commit, as file_write_atomic writes one whole: a reader sees the
// previous file or the new one. Its paths are in the temporary allocator.
Atomic_File :: struct {
    file:   ^os.File,
    native: string, // of the staging file
    staging:string,
    path:   string,
}

file_atomic_begin :: proc(path:string) -> (f:Atomic_File,error:File_Error) {
    staging:=fmt.tprintf("%s.%d.tmp",path,os.get_pid())
    native,native_error:=file_path(staging)
    if native_error!=nil {return {},.Open}
    file,open_error:=os.open(native,{.Write,.Create,.Trunc},os.Permissions_Read_All+{.Write_User})
    if open_error!=nil {return {},.Open}
    return {file=file,native=native,staging=staging,path=path},.None
}

// False when the device refuses the bytes: the file is then only aborted.
file_atomic_write :: proc(f:^Atomic_File,data:[]u8) -> bool {
    for written:=0;written<len(data); {
        count,write_error:=os.write(f.file,data[written:])
        if write_error!=nil || count<=0 {return false}
        written+=count
    }
    return true
}

// Closes the file and renames it over its destination. reader, when given,
// receives a handle that reads the file written, opened before the rename, so
// it is that file whatever replaces the destination later; nil on failure.
file_atomic_commit :: proc(f:^Atomic_File,sync:=false,reader:^Read_File=nil) -> File_Error {
    synced:=!sync || os.sync(f.file)==nil
    closed:=os.close(f.file)==nil
    f.file=nil
    if !closed || !synced {
        os.remove(f.native)
        return .Write
    }
    if reader!=nil {
        opened,open_error:=file_open_read(f.staging)
        if open_error!=.None {os.remove(f.native);return .Open}
        reader^=opened
    }
    if !file_replace(f.staging,f.path) {
        if reader!=nil {file_close(reader^);reader^=nil}
        os.remove(f.native)
        return .Rename
    }
    return .None
}

file_atomic_abort :: proc(f:^Atomic_File) {
    if f.file!=nil {os.close(f.file)}
    f.file=nil
    os.remove(f.native)
}
