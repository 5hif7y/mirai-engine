package t3_editor

import "core:encoding/json"
import "core:testing"
import "mirai:editor"
import "mirai:host"
import "mirai:platform"
import "mirai:std/base"


@(private="file")
t3_fixture :: proc(text:string) -> json.Value {
    data,err:=json.parse_string(text,allocator=context.temp_allocator)
    assert(err==nil)
    return data
}

@(test)
t3_keeps_the_chosen_thread_until_it_settles :: proc(t:^testing.T) {
    m:=new(editor.Ai);defer free(m)
    c:=&m.external
    rows:=t3_fixture(`[
        {"threadId":"archived","settled":true,"updatedAt":"4"},
        {"threadId":"selected","title":"Mine","settled":false,"updatedAt":"1"},
        {"threadId":"newest","status":"running","settled":false,"updatedAt":"3"},
        {"threadId":"--bad","settled":false,"updatedAt":"5"},null]`)
    testing.expect(t,t3_list(m,rows) && c.count==3 && c.selected==2 && editor.external_row(c).working)
    editor.external_select(m,1)
    testing.expect(t,t3_list(m,rows) && base.text_get(editor.external_row(c).id[:])=="selected")
    stale:=t3_fixture(`{"thread":{"threadId":"wrong"},"messages":[]}`)
    testing.expect(t,!t3_show(m,stale) && !editor.external_ready(c))
    data:=t3_fixture(`{"thread":{"threadId":"selected","settled":false},
        "messages":[{"role":"user","text":"Build"},{"role":"assistant","text":"Done"}]}`)
    testing.expect(t,t3_show(m,data) && editor.external_ready(c) && c.task.transcript.count==2)
    testing.expect(t,c.task.transcript.lines[0].kind==.Prompt && c.task.transcript.lines[1].kind==.Output)
    testing.expect(t,t3_list(m,t3_fixture(`[
        {"threadId":"selected","settled":true,"updatedAt":"6"},
        {"threadId":"newest","settled":false,"updatedAt":"3"}]`)))
    testing.expect(t,c.selected==1 && base.text_get(editor.external_row(c).id[:])=="newest")
    testing.expect(t,c.task.transcript.count==0 && !editor.external_ready(c))
    testing.expect(t,t3_list(m,t3_fixture(`[{"threadId":"newest","settled":true}]`)) && editor.external_row(c)==nil)
    testing.expect(t,!editor.external_ready(c) && !t3_list(m,t3_fixture(`{}`)))
}


@(test)
unfocused_minimized_and_failed_chats_do_not_start_processes :: proc(t:^testing.T) {
    m:=new(editor.Ai);defer free(m)
    app:=new(host.App);defer free(app)
    app.platform=new(platform.Platform);defer free(app.platform)
    app.allocator=context.allocator
    s:=editor.Session{app=app,ai=m,has_project=true}
    x:Transport
    defer t3_free(&x)
    c:=&m.external
    c.active,m.chat_open=true,true
    w:=&app.platform.input.frame.window
    for state in 0..<4 {
        w.focused=state!=0
        w.minimized=state==1
        m.chat_open=state!=2
        if state==3 {c.error="offline"}
        t3_poll(&s,&x)
        testing.expect(t,x.process.pid==0 && c.operation==.Idle && c.refresh==0)
        testing.expect(t,c.paused==(state!=3))
    }
    testing.expect(t,c.error=="offline")
}
