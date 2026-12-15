package migrate

import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import "mirai:asset"
import "mirai:cook/workspace"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"

@(private)
sample :: proc(version:u16,value:u8) -> ([]u8,asset.Error) {
    w:serial.Writer
    serial.writer_init(&w)
    scratch:[dynamic]u8
    chunk:=asset.Build_Chunk{tag=asset.fourcc("DATA"),alignment=1,data=[]u8{value}}
    err:=asset.blob_build(&w,asset.fourcc("TEST"),version,{1,2},{3,4},{},{chunk},&scratch)
    return serial.writer_bytes(&w),err
}

@(test)
only_older_assets_follow_each_step_once_and_publish_the_final_version :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    root:=base.test_folder(t,"migrate")
    if root=="" {return}
    p:=project.Project{root=root,active=[]int{0},plugins=make([]project.Plugin,1)}
    kind:=&p.plugins[0].manifest.asset_kinds[0]
    base.text_set(kind.kind[:],"TEST")
    base.text_set(kind.extension[:],".test")
    kind.version=3
    folder:=project.folder_path(root,.Assets)
    if !testing.expect(t,os.make_directory_all(folder)==nil) {return}
    path:=project.path(folder,"example.test")
    steps:=[]Step{
        {asset.fourcc("TEST"),2,3,proc(old:^asset.Blob) -> ([]u8,asset.Error) {
            if old.data[len(old.data)-1]!=12 {return nil,.Invalid}
            return sample(3,123)
        }},
        {asset.fourcc("TEST"),1,2,proc(old:^asset.Blob) -> ([]u8,asset.Error) {
            if old.data[len(old.data)-1]!=1 {return nil,.Invalid}
            return sample(2,12)
        }},
    }
    for c in ([]struct{version:u16,value:u8,steps:[]Step,rewrites:int,mismatch:bool}{
        {3,123,steps,0,false},
        {1,1,steps,1,false},
        {2,12,steps,1,false},
        {1,1,[]Step{steps[1],{kind=asset.fourcc("ELSE")}},0,true}, // missing second step
        {1,1,nil,0,true},
        {4,1,steps,0,true},
        {0,1,steps,0,true},
    }) {
        before,err:=sample(c.version,c.value)
        if !testing.expect(t,err==.None && os.write_entire_file(path,before)==nil) {return}
        fixed:=time.unix(1670000000,0)
        testing.expect(t,os.change_times(path,fixed,fixed)==nil)
        count,problem:=run_steps(&p,c.steps)
        testing.expect_value(t,count,c.rewrites)
        testing.expectf(t,problem=="" && !c.mismatch || c.mismatch && strings.contains(problem,"version mismatch"),
                        "v%d: %s",c.version,problem)
        after,read:=os.read_entire_file(path,context.allocator)
        if !testing.expect(t,read==nil) {return}
        if c.rewrites==0 {
            stamp,_:=os.modification_time_by_path(path)
            testing.expect(t,stamp==fixed && slice.equal(before,after))
        } else {
            expected,_:=sample(3,123)
            testing.expect(t,slice.equal(expected,after))
            again,why:=run_steps(&p,steps)
            testing.expect(t,again==0 && why=="",why)
        }
    }
    lock,taken,_,_:=workspace.lock_take(workspace.writer_path(root),"another writer")
    if !testing.expect(t,taken) {return}
    defer workspace.lock_release(&lock)
    count,problem:=run(&p)
    testing.expect(t,count==0 && strings.contains(problem,"another writer"),problem)
}
