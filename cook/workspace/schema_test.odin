package workspace

import "core:os"
import "core:testing"
import "core:time"
import "mirai:project"
import "mirai:std/base"

@(test)
schema_currency_uses_source_names_sizes_and_modification_times_without_reading_contents :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    root:=base.test_folder(t,"schema-stamps")
    if root=="" {return}
    p:=project.Project{root=root,engine_root=project.path(root,"engine")}
    folder:=project.path(root,"game","nested")
    if !testing.expect(t,os.make_directory_all(folder)==nil) {return}
    stamp :: proc(t:^testing.T,p:^project.Project) -> u64 {
        hash,ok:=schema_fingerprint(p)
        testing.expect(t,ok)
        return hash
    }
    empty:=stamp(t,&p)
    path:=project.path(folder,"component.odin")
    fixed:=time.unix(1670000000,0)
    testing.expect(t,os.write_entire_file(path,"one")==nil && os.change_times(path,fixed,fixed)==nil)
    added:=stamp(t,&p)
    testing.expect(t,added!=empty)
    testing.expect(t,os.write_entire_file(path,"two")==nil && os.change_times(path,fixed,fixed)==nil)
    testing.expect(t,os.write_entire_file(project.path(folder,"ignore_test.odin"),"test")==nil)
    testing.expect_value(t,stamp(t,&p),added)
    testing.expect(t,os.write_entire_file(path,"three")==nil && os.change_times(path,fixed,fixed)==nil)
    resized:=stamp(t,&p)
    testing.expect(t,resized!=added)
    testing.expect(t,os.change_times(path,fixed,time.unix(1670000020,0))==nil)
    modified:=stamp(t,&p)
    testing.expect(t,modified!=resized)
    other:=project.path(folder,"renamed.odin")
    testing.expect(t,os.rename(path,other)==nil)
    testing.expect(t,stamp(t,&p)!=modified)
    testing.expect(t,os.remove(other)==nil)
    testing.expect_value(t,stamp(t,&p),empty)
}
