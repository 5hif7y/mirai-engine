package editor

import "core:encoding/json"
import "core:strings"
import "core:testing"
import "mirai:std/base"
import "mirai:ui"

@(private="file")
t3_fixture :: proc(text:string) -> json.Value {
    data,err:=json.parse_string(text,allocator=context.temp_allocator)
    assert(err==nil)
    return data
}

@(test)
t3_keeps_the_chosen_thread_until_it_settles :: proc(t:^testing.T) {
    m:=new(Ai);defer free(m)
    c:=&m.t3
    rows:=t3_fixture(`[
        {"threadId":"archived","settled":true,"updatedAt":"4"},
        {"threadId":"selected","title":"Mine","settled":false,"updatedAt":"1"},
        {"threadId":"newest","status":"running","settled":false,"updatedAt":"3"},
        {"threadId":"--bad","settled":false,"updatedAt":"5"},null]`)
    testing.expect(t,t3_list(m,rows) && c.count==3 && c.selected==2 && t3_row(c).working)
    t3_select(m,1)
    testing.expect(t,t3_list(m,rows) && base.text_get(t3_row(c).id[:])=="selected")
    stale:=t3_fixture(`{"thread":{"threadId":"wrong"},"messages":[]}`)
    testing.expect(t,!t3_show(m,stale) && !t3_ready(c))
    data:=t3_fixture(`{"thread":{"threadId":"selected","settled":false},
        "messages":[{"role":"user","text":"Build"},{"role":"assistant","text":"Done"}]}`)
    testing.expect(t,t3_show(m,data) && t3_ready(c) && c.task.transcript.count==2)
    testing.expect(t,c.task.transcript.lines[0].kind==.Prompt && c.task.transcript.lines[1].kind==.Output)
    testing.expect(t,t3_list(m,t3_fixture(`[
        {"threadId":"selected","settled":true,"updatedAt":"6"},
        {"threadId":"newest","settled":false,"updatedAt":"3"}]`)))
    testing.expect(t,c.selected==1 && base.text_get(t3_row(c).id[:])=="newest")
    testing.expect(t,c.task.transcript.count==0 && !t3_ready(c))
    testing.expect(t,t3_list(m,t3_fixture(`[{"threadId":"newest","settled":true}]`)) && t3_row(c)==nil)
    testing.expect(t,!t3_ready(c) && !t3_list(m,t3_fixture(`{}`)))
}

@(test)
t3_and_mirai_share_the_composer_but_keep_separate_drafts :: proc(t:^testing.T) {
    ctx:ui.Context
    testing.expect(t,test_ui_init(&ctx,{draw_user=draw_user}));defer ui.context_destroy(&ctx)
    g:=Editor_Ui{ctx=&ctx}
    m:=new(Ai);defer free(m)
    s:=Session{gui=&g,ai=m,has_project=true,project_root="/game"}
    m.prompt_length=copy(m.prompt[:],"Native")
    m.selected,m.main=7,7
    ai_source_set(&s,true)
    testing.expect(t,m.prompt_length==0 && m.t3.active)
    testing.expect(t,t3_list(m,t3_fixture(`[{"threadId":"1","title":"Sky","settled":false,"updatedAt":"1"}]`)))
    testing.expect(t,t3_show(m,t3_fixture(`{"thread":{"threadId":"1","settled":false},
        "messages":[{"role":"user","text":"Light"},{"role":"assistant","text":"Done"}]}`)))
    m.prompt_length=copy(m.prompt[:],"Look")
    base.text_set(m.references[0][:],"/game/a.png")
    m.reference_count=1
    text:=t3_message(&s)
    testing.expect(t,strings.contains(text,"Look") && strings.contains(text,"/game/a.png") && !strings.contains(text,"Native"))
    for _ in 0..<3 {
        ui.frame_begin(&ctx,{size={800,600}})
        ai_source_tabs(&s)
        ai_chat_content_build(&s,280,520)
        painted:=ui.frame_end(&ctx)
        testing.expect(t,!painted.overflow && ctx.stats.layout_errors==0)
    }
    testing.expect(t,ai_chat_test_paint(&ctx,"Sky")!=nil)
    m.t3.error="Offline"
    ai_composer_send(&s)
    testing.expect(t,m.prompt_length==4 && m.reference_count==1 && !m.pending)
    ai_source_set(&s,false)
    testing.expect(t,string(m.prompt[:m.prompt_length])=="Native" && m.reference_count==0 && m.selected==7)
    ai_source_set(&s,true)
    testing.expect(t,string(m.prompt[:m.prompt_length])=="Look" && m.reference_count==1 && m.t3.selected==1)
}
