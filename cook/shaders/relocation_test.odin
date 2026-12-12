package shaders

import "core:os"
import "core:testing"
import "core:time"
import "mirai:std/base"

@(test)
a_generation_checks_copied_bytes_even_when_timestamps_lose_precision :: proc(t:^testing.T) {
    root:=base.test_folder(t,"shader-stamp")
    if root=="" {return}
    g:=new(Generation,context.temp_allocator)
    g.project=path_join(root,"original",allocator=context.temp_allocator)
    g.cache=path_join(g.project,".mirai/shader-cache",allocator=context.temp_allocator)
    sources_init(&g.sources,context.temp_allocator)
    earlier:=time.unix(500,123456000)
    names:=TOOL_NAMES
    for &tool,id in g.tools {
        tool=path_join(root,names[id],allocator=context.temp_allocator)
        fixture_write(t,root,names[id],"tool")
        if !testing.expect(t,os.change_times(tool,earlier,earlier)==nil) {return}
    }
    relative:=".mirai/shaders/stage"
    fixture_write(t,g.project,relative,"a\r\nb")
    stage:=path_join(g.project,relative,allocator=context.temp_allocator)
    if !testing.expect(t,stamp_write(g,"request",path_join(root,"staging",allocator=context.temp_allocator),{stage},
        {engine="engine",shaders=1,slang=SLANG_VERSION})) {return}
    copied:=path_join(root,"guest",allocator=context.temp_allocator)
    old_stamp:=path_join(g.cache,STAMP_FILE,allocator=context.temp_allocator)
    g.project=copied
    g.cache=path_join(copied,".mirai/shader-cache",allocator=context.temp_allocator)
    if !testing.expect(t,os.make_directory_all(g.cache)==nil) {return}
    new_stamp:=path_join(g.cache,STAMP_FILE,allocator=context.temp_allocator)
    if !testing.expect(t,os.copy_file(new_stamp,old_stamp)==nil) {return}
    stage=path_join(copied,relative,allocator=context.temp_allocator)
    for c in ([]struct{code,tool:string,current:bool}{
        {"a\r\nb","tool",true},
        {"a\rb\n","tool",false},
        {"a\r\nb","edit",false},
        {"a\r\nb","tool",true},
    }) {
        fixture_write(t,copied,relative,c.code)
        fixture_write(t,root,names[.Slangc],c.tool)
        for path in ([]string{stage,g.tools[.Slangc]}) {
            if !testing.expect(t,os.change_times(path,earlier,earlier)==nil) {return}
        }
        _,valid:=stamp_current(g,"request",context.temp_allocator)
        testing.expect_value(t,valid,c.current)
    }
    if !testing.expect(t,os.remove(stage)==nil) {return}
    _,missing:=stamp_current(g,"request",context.temp_allocator)
    testing.expect(t,!missing,"an output left in the old checkout cannot satisfy the stamp")
}
