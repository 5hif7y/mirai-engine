package editor

import "core:testing"
import "mirai:core"
import "mirai:editor/ai_store"
import "mirai:editor/api"
import "mirai:std/base"
import "mirai:std/serial"

@(private)
Ai_Api_Test_Sky :: struct {level:f32}

@(test)
the_last_live_submission_survives_reopening_without_becoming_an_undo :: proc(t:^testing.T) {
    root:=base.test_folder(t,"ai-live-files");if root=="" {return}
    db:ai_store.Store
    if !testing.expect_value(t,ai_store.open(&db,root),"") {return}
    defer ai_store.close(&db)
    c:=ai_store.Conversation{id=1}
    task:=new(Ai_Task);defer free(task)
    tr:=&task.transcript
    ai_transcript_add(tr,"First",.Prompt)
    ai_transcript_add(tr,"game/old.odin",.Source)
    ai_transcript_add(tr,"Second",.Prompt)
    ai_transcript_add(tr,"game/new.odin",.Source)
    ai_transcript_add(tr,"editor/panel.odin",.Source)
    ai_transcript_add(tr,"Checking files",.Note)
    if !testing.expect_value(t,ai_transcript_save(&db,&c,tr),"") {return}
    tr^={}
    if !testing.expect_value(t,ai_transcript_load(&db,c.id,tr),"") {return}
    task.state,task.review_finished=.Done,true
    s:Session
    r:=ai_task_result(&s,task,context.temp_allocator,true,0)
    if !testing.expect_value(t,len(r.changed_files),2) {return}
    testing.expect(t,r.changed_files[0]=="game/new.odin" && r.changed_files[1]=="editor/panel.odin")
    testing.expect(t,!r.review_pending && !r.revertible && r.transcript[3].kind=="source")
    ai_transcript_add(tr,"Third",.Prompt)
    testing.expect_value(t,len(ai_task_result(&s,task,context.temp_allocator,false,0).changed_files),0)
}

@(private)
@(test_world)
Ai_Api_Test_World :: struct {
    using world:Test_World,
    sky:Ai_Api_Test_Sky `mirai:"name=Sky"`,
}

@(test)
ai_methods_write_the_results_they_declare :: proc(t:^testing.T) {
    temporary:=context.temp_allocator
    defer {context.temp_allocator=temporary}
    world:Ai_Api_Test_World
    if !test_world_init(t,&world) {return}
    defer test_world_destroy(&world)
    m:=new(Ai);defer free(m)
    s:=Session{ai=m,info=test_world_info(&world)}
    m.task_count,m.workers[0].task=2,7
    task:=&m.tasks[0];task.id=7;task.state=.Running
    m.tasks[1].id,m.tasks[1].state=8,.Queued
    base.text_set(task.title[:],"Paint the cube")
    append(&task.review.changed_ids,base.Entity_Id(0x2a))
    append(&task.review.changed_files,"assets/cube.mat")
    defer {delete(task.review.changed_ids);delete(task.review.changed_files)}
    ai_transcript_add(&task.transcript,"Paint the cube",.Prompt)
    ai_transcript_add(&task.transcript,"",.Output)
    m.permission_count=1
    permission:=&m.permissions[0]
    base.text_set(permission.title[:],"Write cube.mat")
    base.text_set(permission.ids[0][:],"allow");base.text_set(permission.names[0][:],"Allow")
    permission.count=1
    m.connection_count=2
    base.text_set(m.connections[0].id[:],"codex");m.connections[0].agent=.Codex
    command:=&m.connections[1]
    base.text_set(command.id[:],"local");command.agent=.Command
    base.text_set(command.command[:],"agent");base.text_set(command.arguments[0][:],"--acp");command.argument_count=1
    root:=base.test_folder(t,"ai-api");if root=="" {return}
    testing.expect_value(t,ai_store.open(&m.store,root),"");defer ai_store.close(&m.store)
    saved:=ai_store.Conversation{id=1,updated_at=200}
    ai_store.conversation_set_text(saved.title[:],&saved.title_len,"Paint the cube")
    testing.expect_value(t,ai_transcript_save(&m.store,&saved,&task.transcript),"")
    testing.expect_value(t,ai_store.annotate(&m.store,1,0,"user","context","",`{"player":4}`),"")
    state:=new(Api_State);defer free(state)
    state.poll_temp=temporary
    if !testing.expect_value(t,api.server_init(&state.server,{port=0,max_methods=64,max_connections=1,max_request=16*1024,max_response=256*1024,scratch=512*1024}),api.Init_Error.None) {return}
    defer api.server_destroy(&state.server)
    ai_api_register(&s,state)
    if !testing.expectf(t,state.refused==0,"%s",state.refusal) {return}
    out_buffer:=make([]u8,64*1024,context.temp_allocator)
    // ai.history answers the conversations, or the messages of one.
    for request in ([]struct{method,params,key:string}{{"ai.status",`{}`,""},{"ai.status",`{"id":7,"from":1}`,""},{"ai.cancel",`{"id":8}`,""},{"ai.connections",`{}`,""},{"agent.list",`{}`,""},{"memory.search",`{"query":"wall"}`,""},{"annotation.list",`{}`,""},{"ai.provenance",`{"asset":"cube.mat"}`,""},{"ai.history",`{}`,"conversations"},{"ai.history",`{"id":1}`,"messages"}}) {
        method:=api.method_find(&state.server,request.method)
        if !testing.expect(t,method!=nil) {continue}
        w:serial.Writer
        serial.writer_init_fixed(&w,out_buffer)
        _,ok:=api.method_execute(&state.server,method,request.params,&w)
        text:=string(serial.writer_bytes(&w))
        if !testing.expectf(t,ok,"%s failed",request.method) {continue}
        if request.key=="" {
            testing.expect_value(t,api.result_mismatch(method.result_id,text),"")
            continue
        }
        testing.expect_value(t,api.result_mismatch(method.result_id,text),"")
        items,listed:=api.json_elements(api.json_member(text,request.key))
        testing.expectf(t,listed && len(items)>0,"%s answers %s",request.method,text)
    }
}
