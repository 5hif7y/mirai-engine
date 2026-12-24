#+build windows
package base

import "core:os"
import win32 "core:sys/windows"
import "core:testing"
import "core:thread"
import "core:time"

@(test)
a_save_replaces_a_file_another_handle_reads :: proc(t:^testing.T) {
    folder,_:=os.make_directory_temp("","base-held-*",context.temp_allocator)
    defer os.remove_all(folder)
    path:=os.join_path({folder,"held.scene"},context.temp_allocator) or_else ""
    Case :: struct {name:string,scanner:bool}
    for c in ([]Case{{"a reader of the engine",false},{"a scanner that does not share delete, for a moment",true}}) {
        testing.expect_value(t,file_write_atomic(path,transmute([]u8)string("before")),File_Error.None)
        release:^thread.Thread
        reader:Read_File
        if c.scanner {
            held,error:=os.open(path)
            if !testing.expect(t,error==nil,c.name) {return}
            release=thread.create_and_start_with_poly_data(held,proc(held:^os.File) {
                time.sleep(100*time.Millisecond)
                os.close(held)
            })
        } else {
            error:File_Error
            reader,error=file_open_read(path)
            if !testing.expect_value(t,error,File_Error.None) {return}
        }
        testing.expect_value(t,file_write_atomic(path,transmute([]u8)string("after")),File_Error.None)
        if reader!=nil {file_close(reader)}
        if release!=nil {
            thread.join(release)
            thread.destroy(release)
        }
        data,_:=os.read_entire_file(path,context.temp_allocator)
        testing.expectf(t,string(data)=="after","%s: %q",c.name,string(data))
    }
}

// A scanner opens the staging file as soon as it closes, before the rename.
@(test)
a_save_waits_for_a_scanner_of_its_staging_file :: proc(t:^testing.T) {
    folder,_:=os.make_directory_temp("","base-staging-*",context.temp_allocator)
    defer os.remove_all(folder)
    path:=os.join_path({folder,"held.scene"},context.temp_allocator) or_else ""
    staging:=os.join_path({folder,"held.scene.tmp"},context.temp_allocator) or_else ""
    testing.expect(t,os.write_entire_file(staging,transmute([]u8)string("after"))==nil)
    held,error:=os.open(staging)
    if !testing.expect(t,error==nil) {return}
    release:=thread.create_and_start_with_poly_data(held,proc(held:^os.File) {
        time.sleep(100*time.Millisecond)
        os.close(held)
    })
    testing.expect(t,file_replace(staging,path))
    thread.join(release)
    thread.destroy(release)
    data,_:=os.read_entire_file(path,context.temp_allocator)
    testing.expect_value(t,string(data),"after")
}

// The staging file a failed save left behind, or the one just written, held by a scanner that shares
// nothing: creating it again and opening it to read both wait for the scanner.
@(test)
a_save_waits_for_a_scanner_that_shares_nothing :: proc(t:^testing.T) {
    folder,_:=os.make_directory_temp("","base-exclusive-*",context.temp_allocator)
    defer os.remove_all(folder)
    staging:=os.join_path({folder,"held.tmp"},context.temp_allocator) or_else ""
    testing.expect(t,os.write_entire_file(staging,transmute([]u8)string("left behind"))==nil)
    for step in ([]string{"create","read"}) {
        held:=win32.CreateFileW(win32.utf8_to_wstring(staging,context.temp_allocator),win32.FILE_GENERIC_READ,0,nil,win32.OPEN_EXISTING,win32.FILE_ATTRIBUTE_NORMAL,nil)
        if !testing.expect(t,held!=win32.INVALID_HANDLE,step) {return}
        release:=thread.create_and_start_with_poly_data(held,proc(held:win32.HANDLE) {
            time.sleep(100*time.Millisecond)
            win32.CloseHandle(held)
        })
        defer {thread.join(release);thread.destroy(release)}
        if step=="create" {
            file:=staging_create(staging)
            if !testing.expect(t,file!=nil,step) {continue}
            _,error:=os.write(file,transmute([]u8)string("new"))
            testing.expect(t,error==nil && os.close(file)==nil,step)
        } else {
            file,error:=staging_open_read(staging)
            if !testing.expect_value(t,error,File_Error.None) {continue}
            size,_:=file_size(file)
            testing.expect_value(t,size,3)
            file_close(file)
        }
    }
}
