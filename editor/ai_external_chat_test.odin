package editor

import "core:strings"
import "core:testing"
import "mirai:std/base"
import "mirai:ui"

@(test)
external_and_mirai_share_the_composer_but_keep_separate_drafts :: proc(t:^testing.T) {
    ctx:ui.Context
    testing.expect(t,test_ui_init(&ctx,{draw_user=draw_user}));defer ui.context_destroy(&ctx)
    g:=Editor_Ui{ctx=&ctx}
    m:=new(Ai);defer free(m)
    s:=Session{gui=&g,ai=m,has_project=true,project_root="/game"}
    m.prompt_length=copy(m.prompt[:],"Native")
    m.selected,m.main=7,7
    ai_source_set(&s,true)
    testing.expect(t,!m.external.active)
    m.external.label="Remote"
    ai_source_set(&s,true)
    testing.expect(t,m.prompt_length==0 && m.external.active)
    testing.expect(t,m.external.task.state==.Done)
    m.external.count=1
    base.text_set(m.external.rows[0].title[:],"Sky")
    external_select(m,1)
    ai_transcript_add(&m.external.task.transcript,"Done",.Output)
    m.prompt_length=copy(m.prompt[:],"Look")
    base.text_set(m.references[0][:],"/game/a.png")
    m.reference_count=1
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
    m.external.error="Offline"
    ai_composer_send(&s)
    testing.expect(t,m.prompt_length==4 && m.reference_count==1 && !m.pending)
    ai_source_set(&s,false)
    testing.expect(t,string(m.prompt[:m.prompt_length])=="Native" && m.reference_count==0 && m.selected==7)
    ai_source_set(&s,true)
    testing.expect(t,string(m.prompt[:m.prompt_length])=="Look" && m.reference_count==1 && m.external.selected==1)
}
