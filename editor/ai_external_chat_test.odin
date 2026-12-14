package editor

import "core:strings"
import "core:testing"
import "mirai:host"
import "mirai:std/base"
import "mirai:ui"

@(test)
external_and_mirai_share_the_composer_but_keep_separate_drafts :: proc(t:^testing.T) {
    ctx:ui.Context
    testing.expect(t,test_ui_init(&ctx,{draw_user=draw_user}));defer ui.context_destroy(&ctx)
    g:=Editor_Ui{ctx=&ctx}
    m:=new(Ai);defer free(m)
    app:=new(host.App);defer free(app)
    app.allocator=context.allocator
    s:=Session{app=app,gui=&g,ai=m,has_project=true,project_root="/game"}
    m.prompt_length=copy(m.prompt[:],"Native")
    m.selected,m.main=7,7
    ai_source_set(&s,true)
    testing.expect(t,!m.external.active)
    m.external.label="Remote"
    ai_source_set(&s,true)
    testing.expect(t,m.prompt_length==0 && m.external.active)
    testing.expect(t,m.external.task.state==.Done && m.external.operation==.List)
    m.external.operation=.Idle
    m.external.count=1
    base.text_set(m.external.rows[0].title[:],"Sky")
    external_select(m,1)
    ai_transcript_add(&m.external.task.transcript,"Done",.Output)
    m.prompt_length=copy(m.prompt[:],"Look")
    base.text_set(m.references[0][:],"/game/a.png")
    m.reference_count=1
    m.range={from=12,to=42}
    text:=external_message(&s)
    testing.expect(t,strings.contains(text,"Look") && strings.contains(text,"/game/a.png") && !strings.contains(text,"Native"))
    for _ in 0..<3 {
        ui.frame_begin(&ctx,{size={800,600}})
        ai_source_tabs(&s)
        ai_chat_content_build(&s,280,520)
        painted:=ui.frame_end(&ctx)
        testing.expect(t,!painted.overflow && ctx.stats.layout_errors==0)
    }
    testing.expect(t,ai_chat_test_paint(&ctx,"Sky")!=nil)
    c:=&m.external
    base.text_set(c.loaded[:],"1")
    refresh,found:=ui.widget_rect(&ctx,shell_id(&g,"threads_refresh"))
    testing.expect(t,found && external_ready(c))
    ui.frame_begin(&ctx,{size={800,600},pointer=ui.rect_center(refresh),
                         pressed={.Left},down={.Left}})
    ai_source_tabs(&s)
    ui.frame_end(&ctx)
    testing.expect(t,c.operation==.List && c.loaded=={})
    c.operation=.Idle
    ui.frame_begin(&ctx,{size={800,600}})
    external_threads(&s,280)
    testing.expect(t,ctx.redraw==max(f64))
    ui.frame_end(&ctx)
    m.external.error="Offline"
    ai_composer_send(&s)
    testing.expect(t,m.prompt_length==4 && m.reference_count==1 && !m.pending)
    ai_source_set(&s,false)
    testing.expect(t,string(m.prompt[:m.prompt_length])=="Native" && m.reference_count==0 && m.selected==7)
    ai_source_set(&s,true)
    testing.expect(t,string(m.prompt[:m.prompt_length])=="Look" && m.reference_count==1 && m.external.selected==1)
    c.error=""
    base.text_set(c.loaded[:],"1")
    ai_composer_send(&s)
    testing.expect(t,c.operation==.List && c.request=="")
    c.operation=.Idle
    ai_composer_send(&s)
    defer delete(c.request,app.allocator)
    testing.expect(t,c.operation==.Send && c.request==text)
    testing.expect(t,strings.contains(text,"Range: ticks 12 to 42"))
    ai_source_set(&s,false)
    testing.expect(t,c.active && !external_ready(c))
}
