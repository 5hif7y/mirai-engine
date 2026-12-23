package hub

import "core:sync"
import "core:testing"
import "mirai:kai"
import "mirai:kai/remote"
import "mirai:std/base"

// A server serves the kinds an extension adds as its own, tells it when a
// connection that kept something ends, and ends one that asks for a kind
// nobody serves.
@(test)
an_extension_serves_its_own_kinds :: proc(t:^testing.T) {
    ECHO :: kai.Msg(kai.MSG_EXTENSION)
    Calls :: struct {opened,closed,stopped,left:int}
    for served in ([2]bool{false,true}) {
        calls:Calls
        x:Extension
        if served {
            x={
                data=&calls,
                open=proc(data:rawptr,sv:^Server) -> string {
                    (^Calls)(data).opened+=1
                    return ""
                },
                stop=proc(data:rawptr,sv:^Server) {(^Calls)(data).stopped+=1},
                close=proc(data:rawptr,sv:^Server) {(^Calls)(data).closed+=1},
                request=proc(data:rawptr,se:^Caller,kind:kai.Msg,id:u32,r:^kai.Reader) -> bool {
                    if kind!=ECHO {return false}
                    se.extension=data
                    return answer(se,id,r.data[r.at:])
                },
                leave=proc(data:rawptr,se:^Caller) {sync.atomic_add(&(^Calls)(data).left,1)},
            }
        }
        sv:Server
        if !rig_start(t,&sv,base.test_folder(t,served?"extension-on":"extension-off"),{extension=x}) {return}
        a:remote.Session
        testing.expect_value(t,remote.session_open_guest(&a,rig_name(&sv)),kai.Error.None)
        got,e:=remote.call(&a,ECHO,{1,2,3})
        if served {
            testing.expect(t,e==.None && string(got)=="\x01\x02\x03")
            _,e=remote.call(&a,kai.Msg(kai.MSG_EXTENSION+1),nil)
        }
        testing.expect_value(t,e,kai.Error.Unreachable)
        remote.session_close(&a)
        server_stop(&sv)
        testing.expect_value(t,calls,served?Calls{1,1,1,1}:Calls{})
    }
    // One that does not open keeps the server from starting, and is closed.
    calls:Calls
    sv:Server
    why,ok:=server_start(&sv,{root=rig_root(base.test_folder(t,"extension-why")),host="127.0.0.1",port=-1,extension={
        data=&calls,
        open=proc(data:rawptr,sv:^Server) -> string {return "its database is damaged"},
        close=proc(data:rawptr,sv:^Server) {(^Calls)(data).closed+=1},
    }})
    testing.expect(t,!ok && why=="its database is damaged" && calls.closed==1)
}
