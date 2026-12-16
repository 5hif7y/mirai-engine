package main

import "core:slice"
import "core:testing"
import "mirai:cook/workspace"

@(test)
ui_audit_takes_a_project_and_valid_sizes_offline :: proc(t:^testing.T) {
    Case :: struct {args,expected:[]string}
    for c in ([]Case{
        {nil,{"audit","text","1280","720","1440","900","1920","1080"}},
        {{"demo","--sizes","320x200,640x480","--json"},{"audit","json","--project","demo","320","200","640","480"}},
        {{"--sizes","800x600","--project","demo"},{"audit","text","--project","demo","800","600"}},
        {{"--sizes"},nil},{{"--sizes","1280x0"},nil},{{"--sizes","-1x45"},nil},
        {{"--sizes","120x80,broken"},nil},{{"--sizes","65536x1"},nil},
        {{"--unknown"},nil},{{"one","two"},nil},{{"--project"},nil},
    }) {
        args,ok:=ui_audit_args(c.args)
        testing.expectf(t,ok==(c.expected!=nil) && slice.equal(args,c.expected),"%v: %v",c,args)
    }
    testing.expect(t,workspace.author_runtime("ui","audit") && !workspace.author_writes("ui","audit"))
}
