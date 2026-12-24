package serial

import "core:mem"
import "core:os"
import "core:strings"
import "core:time"
import "mirai:std/base"
import "mirai:std/subprocess"

// Files as std/base opens, reads and replaces them.
File_Error :: base.File_Error
Read_File :: base.Read_File
Atomic_File :: base.Atomic_File
file_open_read :: base.file_open_read
file_close :: base.file_close
file_size :: base.file_size
file_read_at :: base.file_read_at
file_write_atomic :: base.file_write_atomic
file_atomic_begin :: base.file_atomic_begin
file_atomic_write :: base.file_atomic_write
file_atomic_commit :: base.file_atomic_commit
file_atomic_abort :: base.file_atomic_abort

// The whole file, in memory of the allocator with the alignment asked for.
file_read :: proc(path:string,allocator:=context.allocator,alignment:=WRITER_ALIGNMENT,limit:=i64(max(int))) -> (data:[]u8,error:File_Error) {
    if alignment<=0 || alignment&(alignment-1)!=0 {return nil,.Invalid_Alignment}
    file:=file_open_read(path) or_return
    defer file_close(file)
    size,sized:=file_size(file)
    if !sized {return nil,.Read}
    if size>limit {return nil,.Too_Large}
    if size==0 {return nil,.None}
    bytes,alloc_error:=mem.alloc_bytes_non_zeroed(int(size),alignment,allocator)
    if alloc_error!=nil {return nil,.Out_Of_Memory}
    if !file_read_at(file,0,bytes) {
        mem.free_bytes(bytes,allocator)
        return nil,.Read
    }
    return bytes,.None
}

// The first bytes of a file, as many as fit the buffer, and its size.
file_read_head :: proc(path:string,buffer:[]u8) -> (head:[]u8,size:i64,error:File_Error) {
    file:=file_open_read(path) or_return
    defer file_close(file)
    sized:bool
    size,sized=file_size(file)
    if !sized {return nil,0,.Read}
    head=buffer[:min(i64(len(buffer)),size)]
    if !file_read_at(file,0,head) {return nil,size,.Read}
    return head,size,.None
}

// A range of a file. Fails when the file ends before it.
file_read_range :: proc(path:string,offset:i64,out:[]u8) -> File_Error {
    file:=file_open_read(path) or_return
    defer file_close(file)
    return file_read_at(file,offset,out)?.None:.Read
}

// file_write_atomic of data unless the file at path already holds exactly
// those bytes: then nothing is written and written is false.
file_write_changed :: proc(path:string,data:[]u8,sync:=false) -> (written:bool,error:File_Error) {
    if file_holds(path,data) {return false,.None}
    error=file_write_atomic(path,data,sync)
    return error==.None,error
}

// Whether the file at path is exactly data, read in pieces.
@(private="file")
file_holds :: proc(path:string,data:[]u8) -> bool {
    file,open_error:=file_open_read(path)
    if open_error!=.None {return false}
    defer file_close(file)
    size,sized:=file_size(file)
    if !sized || size!=i64(len(data)) {return false}
    buffer:[1<<16]u8
    for at:=0;at<len(data);at+=len(buffer) {
        piece:=buffer[:min(len(buffer),len(data)-at)]
        if !file_read_at(file,i64(at),piece) || mem.compare(piece,data[at:at+len(piece)])!=0 {return false}
    }
    return true
}

// Past this age a staging file is left over even if its pid runs: the system
// gave the pid of the process that wrote it to another one.
STAGING_STALE :: time.Hour

// Removes the staging files of file_write_atomic for path that no process is
// writing: those of a process that ended, and those older than STAGING_STALE.
// The one of a process that runs, this one included, is kept.
file_remove_stale :: proc(path:string) {
    folder,name:=os.split_path(path)
    if name=="" {return}
    entries,error:=os.read_all_directory_by_path(folder if folder!="" else ".",context.temp_allocator)
    if error!=nil {return}
    now:=time.now()
    for entry in entries {
        pid,staging:=staging_pid(entry.name,name)
        if !staging || entry.type!=.Regular {continue}
        if time.diff(entry.modification_time,now)<STAGING_STALE && subprocess.process_alive(pid) {continue}
        _=os.remove(entry.fullpath)
    }
}

// The pid in the name of a staging file of file_write_atomic for a file named name.
@(private)
staging_pid :: proc(entry,name:string) -> (pid:int,staging:bool) {
    if len(entry)<len(name)+len(".0.tmp") || entry[:len(name)]!=name || entry[len(name)]!='.' || !strings.has_suffix(entry,".tmp") {return}
    digits:=entry[len(name)+1:len(entry)-len(".tmp")]
    if len(digits)>10 {return}
    for c in transmute([]u8)digits {
        if c<'0' || c>'9' {return}
        pid=pid*10+int(c-'0')
    }
    return pid,pid>0
}
