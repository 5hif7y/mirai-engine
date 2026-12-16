package remote

import "core:testing"
import "mirai:kai"

@(test)
match_refuses_truncated_admission :: proc(t:^testing.T) {
    script :: proc(f:^Fake,c:^kai.Conn) {
        buffer:=make([]u8,kai.FRAME_MAX+kai.NOISE_TAG,context.temp_allocator)
        kind,id,_,ok:=fake_receive(f,c,buffer)
        if ok && kind==.Match_Join {fake_send(c,.Ok,id,{1,2,4})}
    }
    f:Fake
    if !testing.expect(t,fake_start(&f,script)) {return}
    defer fake_stop(&f)
    l:Session
    if !testing.expect_value(t,session_open_guest(&l,fake_name(&f)),kai.Error.None) {return}
    defer session_close(&l)
    _,e:=match_join(&l,{token={0=1},guest={guest_key={0=2}}})
    testing.expect_value(t,e,kai.Error.Corrupt)
}
