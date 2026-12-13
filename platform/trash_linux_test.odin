#+build linux
package platform

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"

// A file or folder under the temporary folder, often a tmpfs apart from the
// home trash, goes to a trash with a .trashinfo that names where it was.
@(test)
a_file_on_any_device_goes_to_a_trash_that_names_it :: proc(t:^testing.T) {
    temp,te:=os.temp_directory(context.temp_allocator)
    if !testing.expect_value(t,te,nil) {return}
    folder,fe:=os.make_directory_temp(temp,"mirai-trash-*",context.temp_allocator)
    if !testing.expect_value(t,fe,nil) {return}
    defer os.remove_all(folder)
    data,de:=os.user_data_dir(context.temp_allocator)
    if !testing.expect_value(t,de,nil) {return}
    // Every trash the item may reach: the home one and those of each folder above it.
    roots:=make([dynamic]string,context.temp_allocator)
    append(&roots,strings.concatenate({data,"/Trash"},context.temp_allocator))
    for top:=folder;len(top)>1;top=os.dir(top) {
        append(&roots,fmt.tprintf("%s/.Trash-%d",top,posix.getuid()),fmt.tprintf("%s/.Trash/%d",top,posix.getuid()))
    }
    for name,folder_kind in ([2]string{"file.txt","game"}) {
        path:=strings.concatenate({folder,"/",name},context.temp_allocator)
        if folder_kind==1 {
            testing.expect_value(t,os.make_directory(path),nil)
            testing.expect_value(t,os.write_entire_file(strings.concatenate({path,"/a.txt"},context.temp_allocator),"a"),nil)
        } else {
            testing.expect_value(t,os.write_entire_file(path,"a"),nil)
        }
        if !testing.expectf(t,trash(path),"%s goes to the trash",name) {continue}
        testing.expectf(t,!os.exists(path),"%s left its folder",name)
        found:=false
        for root in roots {
            listed,_:=os.read_all_directory_by_path(strings.concatenate({root,"/info"},context.temp_allocator),context.temp_allocator)
            for item in listed {
                record,_:=os.read_entire_file(item.fullpath,context.temp_allocator)
                if !strings.contains(string(record),fmt.tprintf("\nPath=%s\n",path)) {continue}
                taken:=strings.trim_suffix(item.name,".trashinfo")
                moved:=strings.concatenate({root,"/files/",taken},context.temp_allocator)
                found=os.exists(moved)
                _=os.remove_all(moved)
                _=os.remove(item.fullpath)
            }
        }
        testing.expectf(t,found,"a trash holds %s and names where it was",name)
    }
}
