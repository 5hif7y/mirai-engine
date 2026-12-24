#+build darwin, linux
package kai

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "mirai:std/base"
import "mirai:store"

// A child forked while a workspace is open shares its lock file: letting the
// lock go frees it all the same.
@(test)
a_released_lock_is_free_while_a_child_still_has_its_file :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"kai-lock")
    if folder=="" {return}
    path:=path_join(folder,"lock")
    lock,error:=lock_take(path)
    testing.expect_value(t,error,Error.None)
    child:=posix.dup(posix.FD(os.fd(lock.file)))
    defer posix.close(child)
    _,error=lock_take(path)
    testing.expect_value(t,error,Error.Locked)
    lock_release(&lock)
    lock,error=lock_take(path)
    testing.expect_value(t,error,Error.None)
    lock_release(&lock)
}

// A name another file has is told from a volume that cannot keep one from
// being replaced, and neither moves the file.
@(test)
a_rename_to_a_free_name_replaces_nothing :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"kai-rename-new")
    if folder=="" {return}
    from,to:=path_join(folder,"from"),path_join(folder,"to")
    testing.expect(t,os.write_entire_file(from,transmute([]u8)string("new"))==nil && os.write_entire_file(to,transmute([]u8)string("old"))==nil)
    testing.expect_value(t,file_rename_new(from,to),Rename_Result.Taken)
    testing.expect(t,os.exists(from))
    testing.expect(t,os.remove(to)==nil)
    testing.expect_value(t,file_rename_new(from,to),Rename_Result.Done)
    testing.expect_value(t,file_rename_new(from,to),Rename_Result.Failed)
    for c in ([]struct{done:bool,errno:posix.Errno,want:Rename_Result}{
        {true,.EEXIST,.Done},{false,.EEXIST,.Taken},{false,.ENOTSUP,.Unsupported},{false,.EPERM,.Unsupported},{false,.EINVAL,.Unsupported},{false,.EACCES,.Failed},{false,.EIO,.Failed},
    }) {
        testing.expectf(t,rename_result(c.done,c.errno)==c.want,"%v is %v",c.errno,rename_result(c.done,c.errno))
    }
}

// A volume that gives every file an executable bit says nothing of it: each
// keeps the one its commit has, also as it is renamed or edited.
@(test)
a_volume_without_executable_bits_keeps_those_of_the_commit :: proc(t:^testing.T) {
    folder:=base.test_folder(t,"kai-exec")
    if folder=="" {return}
    s,e:=store.open(path_join(folder,"store"))
    if !testing.expect_value(t,e,store.Error.None) {return}
    defer store.close(&s)
    root:=path_join(folder,"work")
    os.make_directory_all(root)
    put :: proc(t:^testing.T,root,name,text:string,executable:bool) {
        testing.expect(t,os.write_entire_file(path_join(root,name),transmute([]u8)text)==nil)
        testing.expect(t,os.change_mode(path_join(root,name),file_permissions(executable))==nil)
    }
    put(t,root,"run.sh","echo a script long enough\n",true)
    put(t,root,"a.txt","a text",false)
    w:Workspace
    if !testing.expect_value(t,workspace_create(&w,root,&s,identity_make()),Error.None) {return}
    defer workspace_close(&w)
    testing.expect(t,!executable_lost(root),"this volume keeps them")
    kinds :: proc(t:^testing.T,w:^Workspace,want:string) {
        // As a volume without the bit shows the state too.
        testing.expect(t,os.change_mode(path_join(w.root,STATE_FOLDER+"/workspace"),os.Permissions_All)==nil)
        report,e:=workspace_snapshot(w)
        testing.expect_value(t,e,Error.None)
        c,_:=commit_get(w.repo.s,report.revision,context.temp_allocator)
        files:=make([dynamic]File,context.temp_allocator)
        tree_files(w.repo.s,c.tree,&files,context.temp_allocator)
        got:=strings.builder_make(context.temp_allocator)
        for f in files {fmt.sbprintf(&got,"%s:%v ",f.path,f.kind)}
        testing.expect_value(t,strings.to_string(got),want)
    }
    for name in ([]string{"run.sh","a.txt"}) {testing.expect(t,os.change_mode(path_join(root,name),os.Permissions_All)==nil)}
    kinds(t,&w,"a.txt:File run.sh:Executable ")
    put(t,root,"a.txt","a text edited",true)
    put(t,root,"run.sh","echo a script edited here\n",false)
    kinds(t,&w,"a.txt:File run.sh:Executable ")
    testing.expect(t,os.rename(path_join(root,"run.sh"),path_join(root,"go.sh"))==nil)
    kinds(t,&w,"a.txt:File go.sh:Executable ")
}
