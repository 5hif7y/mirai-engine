package main

import "core:os"
import "core:strings"
import "core:testing"
import "mirai:editor/api"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"

@(test)
describe_search_prints_the_full_live_matches :: proc(t:^testing.T) {
    summary:=strings.repeat("Detail. ",20,context.temp_allocator)
    listing:=strings.concatenate({
        `{"server":{"name":"mirai","version":"1"},"methods":[`,
        `{"name":"play.audit","plugin":"playtest","summary":`,serial.text_quote(summary),
        `},{"name":"scene.inspect","plugin":"editor","summary":"Reads the scene."}]}`,
    },context.temp_allocator)
    testing.expect_value(t,describe_search_text(listing),strings.concatenate({
        "  play.audit: ",summary,"\n  scene.inspect: Reads the scene.\n",
    },context.temp_allocator))
    testing.expect_value(t,describe_search_text(`{"methods":[]}`),"")
}

@(test)
describe_prefers_a_running_editor_or_explicit_port_unless_offline :: proc(t:^testing.T) {
    root:=base.test_folder(t,"describe-route")
    if root=="" {return}
    connection:=Connection{project=root,named=true}
    testing.expect(t,!describe_live(connection,false))
    testing.expect(t,describe_live({port=8000},false))
    testing.expect(t,!describe_live({port=8000},true))
    folder:=project.path(root,".mirai",allocator=context.temp_allocator)
    if !testing.expect(t,os.make_directory_all(folder)==nil) {return}
    file:=api.Port_File{project=root,pid=os.get_pid(),port=8000}
    data,encoded:=serial.text_encode(file,.Line,context.temp_allocator)
    path:=project.path(folder,api.PORT_FILE,allocator=context.temp_allocator)
    if !testing.expect(t,encoded && os.write_entire_file(path,data)==nil) {return}
    testing.expect(t,describe_live(connection,false))
    testing.expect(t,!describe_live(connection,true))
}
