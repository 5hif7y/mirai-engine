package main

import "core:os"
import "core:strings"
import "core:testing"
import "mirai:editor/api"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"

@(test)
describe_search_matches_live_core_summaries_and_plugin_methods :: proc(t:^testing.T) {
    listing:=`{
        "core":[{"name":"scene.write","summary":"Creates entities and attaches components"}],
        "active_plugins":["playtest"],"other_plugins":["water"],
        "others":[{"plugin":"playtest","methods":"play.audit play.explore"},
                  {"plugin":"editor","methods":"scene.inspect"}]
    }`
    testing.expect_value(t,describe_search_text(listing,"unknownword"),"")
    for c in ([]struct {query,match,absent:string}{
        {"COMPONENT","scene.write: Creates entities","play.audit"},
        {"spawn","scene.write","scene.inspect"},
        {"play.audit","play.audit (playtest)","scene.write"},
        {"WATER","water (inactive plugin)","play.audit"},
    }) {
        text:=describe_search_text(listing,c.query)
        testing.expect(t,strings.contains(text,c.match) && !strings.contains(text,c.absent),text)
    }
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
