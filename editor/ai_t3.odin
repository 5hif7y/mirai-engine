package editor

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "mirai:platform"
import "mirai:std/base"
import "mirai:std/subprocess"
import "mirai:ui"

// T3 owns the conversations. Only the selected thread has a local view, outside
// the native task list, review queue, collaboration and conversation store.
T3_Row :: struct {
    id:[192]u8,
    title:[256]u8,
    updated:[48]u8,
    working,settled:bool,
}

T3_Operation :: enum {Idle,List,Show,Send}

T3_Chat :: struct {
    active:bool,
    other:Ai_Draft,
    rows:[256]T3_Row,
    count,selected:int, // one-based selection, zero when no active thread remains
    task:Ai_Task,
    loaded:[48]u8,
    process:subprocess.Process,
    operation:T3_Operation,
    refresh,deadline:f64,
    error:string,
    output:[]u8,
    used:int,
    input:[]u8,
    sent:int,
    show_settled:bool,
    other_scroll:f32,
    menu_scroll:[2]f32,
}

@(private)
t3_row :: proc(c:^T3_Chat) -> ^T3_Row {
    return &c.rows[c.selected-1] if c.selected>0 else nil
}

@(private)
t3_select :: proc(m:^Ai,index:int) {
    c:=&m.t3
    if c.selected!=index {c.show_settled=false}
    c.selected=index
    c.task.transcript={}
    c.task.id,c.task.state=-1,.Done
    c.loaded={}
    m.scroll,m.stick,m.scroll_to=0,true,0
}

@(private)
t3_list :: proc(m:^Ai,value:json.Value) -> bool {
    items,ok:=value.(json.Array)
    if !ok {return false}
    c:=&m.t3
    old:T3_Row
    if row:=t3_row(c);row!=nil {old=row^}
    c.count=0
    selected,latest:=0,0
    // The CLI orders rows newest first. Never let old settled rows displace active ones.
    for settled in ([]bool{false,true}) {
        for item in items {
            obj,valid:=item.(json.Object)
            if !valid {continue}
            done,known:=obj["settled"].(json.Boolean)
            id,has_id:=obj["threadId"].(json.String)
            if !known || done!=settled || !has_id || id=="" || id[0]=='-' || len(id)>=len(old.id) || strings.contains_any(id,"\x00\n\r") {continue}
            title,_:=obj["title"].(json.String)
            updated,_:=obj["updatedAt"].(json.String)
            status,_:=obj["status"].(json.String)
            row:=&c.rows[c.count]
            row^={settled=done,working=status=="running" || status=="queued" || status=="preparing"}
            base.text_set(row.id[:],id)
            base.text_set(row.title[:],ai_utf8_cut(title,len(row.title)-1))
            base.text_set(row.updated[:],updated)
            c.count+=1
            if !done && (latest==0 || updated>base.text_get(c.rows[latest-1].updated[:])) {latest=c.count}
            if id==base.text_get(old.id[:]) && (!done || old.settled) {selected=c.count}
            if c.count==len(c.rows) {break}
        }
        if c.count==len(c.rows) {break}
    }
    if selected==0 {
        t3_select(m,latest)
    } else {c.selected=selected}
    return true
}

@(private)
t3_show :: proc(m:^Ai,value:json.Value) -> bool {
    c:=&m.t3
    row:=t3_row(c)
    obj,ok:=value.(json.Object)
    if !ok || row==nil {return false}
    thread,valid:=obj["thread"].(json.Object)
    messages,found:=obj["messages"].(json.Array)
    if !valid || !found {return false}
    id,_:=thread["threadId"].(json.String)
    settled,_:=thread["settled"].(json.Boolean)
    if id!=base.text_get(row.id[:]) {return false}
    if settled && !row.settled {t3_select(m,0);c.refresh=0;return true}
    t:=&c.task.transcript
    t^={}
    for item in messages {
        message,is_message:=item.(json.Object)
        if !is_message {continue}
        role,_:=message["role"].(json.String)
        text,_:=message["text"].(json.String)
        if text=="" {continue}
        switch role {
        case "user": ai_transcript_add(t,text,.Prompt)
        case "assistant": ai_transcript_add(t,text,.Output)
        }
    }
    c.loaded=row.updated
    return true
}

@(private)
t3_close :: proc(c:^T3_Chat,allocator:=context.allocator) {
    subprocess.release(&c.process)
    delete(c.output,allocator)
    delete(c.input,allocator)
    c.input,c.output=nil,nil
    c.operation=.Idle
}

@(private)
t3_begin :: proc(s:^Session,op:T3_Operation,message:string="") -> bool {
    c:=&s.ai.t3
    path,found:=ai_executable_find("t3")
    if !found {c.error="T3 CLI unavailable";return false}
    command:=[]string{path,"thread","list","--project",s.project_root,"--json"}
    if op!=.List {
        row:=t3_row(c)
        if row==nil {return false}
        id:=base.text_get(row.id[:])
        if op==.Send {command={path,"thread","send",id,"-","--json"}}
        else {command={path,"thread","show",id,"--messages","40","--json"}}
    }
    p,err:=subprocess.start({command=command,working_dir=s.project_root},pipes=.Separate)
    if err!=nil {c.error="Could not start T3";return false}
    c.process,c.operation,c.deadline=p,op,platform.clock_seconds()+20
    c.used,c.sent,c.error=0,0,""
    if message!="" {
        input,failure:=make([]u8,len(message),s.app.allocator)
        if failure!=nil {t3_close(c,s.app.allocator);c.error="Not enough memory";return false}
        c.input=input
        copy(c.input,message)
    } else {subprocess.stdin_close(&c.process)}
    if c.output==nil {
        output,failure:=make([]u8,2<<20,s.app.allocator)
        if failure!=nil {t3_close(c,s.app.allocator);c.error="Not enough memory";return false}
        c.output=output
    }
    return true
}

// A busy thread accepts the message in its queue. Read back only when the
// conversation changed, so idle chats do not constantly rebuild Markdown.
@(private)
t3_poll :: proc(s:^Session) {
    m:=s.ai
    c:=&m.t3
    now:=platform.clock_seconds()
    if c.operation==.Idle {
        if !c.active || !m.chat_open || now<c.refresh {return}
        c.refresh=now+12
        t3_begin(s,.List)
        return
    }
    if c.sent<len(c.input) {
        c.sent+=subprocess.write(&c.process,c.input[c.sent:])
        if c.sent==len(c.input) {subprocess.stdin_close(&c.process)}
    }
    discard:[4096]u8
    _,_=subprocess.read(&c.process,.Stderr,discard[:])
    n,_:=subprocess.read(&c.process,.Stdout,c.output[c.used:])
    c.used+=n
    state,err:=subprocess.wait(&c.process,0)
    if err==.Timeout && now<c.deadline && c.used<len(c.output) {return}
    if state.exited {
        n,_=subprocess.read(&c.process,.Stdout,c.output[c.used:])
        c.used+=n
    }
    subprocess.release(&c.process)
    op:=c.operation
    c.operation=.Idle
    c.refresh=now+10
    if op==.Send {
        defer {delete(c.input,s.app.allocator);c.input=nil}
        if err!=nil || state.exit_code!=0 || c.sent!=len(c.input) {
            c.error="Check T3 before retrying"
            notify(s,"Send unconfirmed. Check the thread before retrying.")
            return
        }
        m.prompt_length,m.reference_count,m.attachment_count=0,0,0
        m.range={}
        m.focus,m.stick=true,true
        c.loaded,c.refresh={},0
        return
    }
    if err!=nil || state.exit_code!=0 || c.used==len(c.output) {
        c.error="T3 unavailable for this project"
        return
    }
    data,bad:=json.parse_string(string(c.output[:c.used]),allocator=context.temp_allocator)
    if bad!=nil || !(t3_list(m,data) if op==.List else t3_show(m,data)) {
        c.error="Invalid T3 response"
        return
    }
    if row:=t3_row(c);row!=nil {
        if row.working {c.refresh=now+3}
        if op==.List && (c.loaded=={} || row.updated!=c.loaded) {t3_begin(s,.Show)}
    }
}

@(private)
t3_message :: proc(s:^Session) -> string {
    m:=s.ai
    b:=strings.builder_make(context.temp_allocator)
    strings.write_string(&b,ai_command_message(string(m.prompt[:m.prompt_length])))
    fmt.sbprintf(&b,"\n\nMirai project: %s\n",s.project_root)
    front:=asset_document_in_front(s)
    if front!=nil {
        fmt.sbprintf(&b,"Document: %s\n",asset_document_path(s,front))
        for i in 0..<front.picked_count {fmt.sbprintf(&b,"Picked: %s\n",base.text_get(front.picked[i][:]))}
        for chip in ai_material_chips(s) {fmt.sbprintf(&b,"Material: %s\n",chip.label)}
    } else if s.document!=nil {fmt.sbprintf(&b,"Scene: %s\n",document_path(s.document))}
    if front==nil && s.selection!=nil && s.edit_world!=nil {
        w:=shown_world(s)
        for e in s.selection.entities {
            fmt.sbprintf(&b,"Entity: %s (%s)\n",entity_name(w,e),ai_entity_id_text(w,entity_author(w,e)))
        }
    }
    for id in m.attachments[:m.attachment_count] {
        path,_:=ai_attachment_file(s,id)
        if path!="" {fmt.sbprintf(&b,"Asset: %s\n",path)}
    }
    for &image in m.references[:m.reference_count] {
        fmt.sbprintf(&b,"Local image: %s\n",base.text_get(image[:]))
    }
    if ai_range_rows(m)>0 {strings.write_string(&b,ai_range_text(&m.range))}
    return strings.to_string(b)
}

@(private)
t3_ready :: proc(c:^T3_Chat) -> bool {
    row:=t3_row(c)
    return row!=nil && !row.settled && c.error=="" && c.loaded!={} && c.operation!=.Send
}

@(private)
ai_composer_send :: proc(s:^Session) {
    c:=&s.ai.t3
    if !c.active {ai_chat_send(s);return}
    if !t3_ready(c) || s.ai.prompt_length==0 || !s.has_project {return}
    if c.operation!=.Idle {subprocess.release(&c.process);c.operation=.Idle}
    if t3_begin(s,.Send,t3_message(s)) {s.gui.ctx.edit={}}
}

T3_BLUE :: ui.Color{77,156,255,255}

@(private)
ai_source_set :: proc(s:^Session,t3:bool) {
    m:=s.ai
    c:=&m.t3
    if c.active==t3 || m.pending || c.operation==.Send {return}
    if c.operation!=.Idle {subprocess.release(&c.process);c.operation=.Idle}
    m.draft,c.other=c.other,m.draft
    m.scroll,c.other_scroll=c.other_scroll,m.scroll
    m.stick,m.focus,m.picking,m.scroll_to=true,true,false,0
    c.active,c.refresh=t3,0
    s.gui.ctx.edit={}
}

@(private)
ai_source_tabs :: proc(s:^Session) {
    ctx,m:=s.gui.ctx,s.ai
    c:=&m.t3
    for remote in ([]bool{false,true}) {
        active:=c.active==remote
        color:=ui.tone(ctx,"text_muted")
        if active {color=T3_BLUE if remote else ui.tone(ctx,"accent")}
        look:=ui.Node_Style{text={size=ui.metric(ctx,"font_small"),font=ui.FONT_SEMIBOLD,color=color},radius=6}
        if active {look.fill=ui.color_alpha(color,28)}
        button:=ui.Button{label=remote?"T3":"Mirai",width=remote?40:68,height=24,
            center=true,look=&look,disabled=m.pending || c.operation==.Send}
        if !remote {button.icon=ui.icon_user(u8(User_Icon.Mirai_Shape));button.icon_size=14}
        if ui.button(ctx,shell_id(s.gui,remote?"source_t3":"source_mirai"),button).clicked {
            ai_source_set(s,remote)
        }
    }
}

@(private)
t3_threads :: proc(s:^Session,width:f32) {
    ctx,m:=s.gui.ctx,s.ai
    c:=&m.t3
    id:=ui.id(ctx,"thread")
    list:=ui.id(ctx,"threads")
    row:=t3_row(c)
    title:="Select a thread"
    if row!=nil {title=base.text_get(row.title[:])}
    status:="Active"
    switch {
    case c.error!="": title,status=c.error,"Retry"
    case c.operation==.Send: status="Sending"
    case row==nil: status=c.operation==.Idle?"Browse":"Loading"
    case row.settled: status="Settled"
    case row.working: status="Working"
    }
    if ui.button(ctx,id,{label=ai_chat_menu_label(ctx,title,max(width-98,12),ui.metric(ctx,"font_small")),
        icon=.History,icon_size=14,icon_color=T3_BLUE,detail=status,width=-1,height=28,
        size=ui.metric(ctx,"font_small"),variant="field",disabled=c.operation==.Send}).clicked {
        if c.error!="" {c.refresh=0}
        c.menu_scroll={}
        anchor,_:=ui.widget_rect(ctx,id)
        ui.popup_open(ctx,list,anchor)
    }
    if ui.popup(ctx,list,{width=clamp(width,260,430),search="Find a thread"}) {
        needle,changed:=ui.popup_search(ctx,list)
        if changed {c.menu_scroll={}}
        if ui.scroll_area(ctx,ui.id(ctx,"thread_rows"),&c.menu_scroll,{height=ui.FIT,max_height=AI_HISTORY_HEIGHT}) {
            for &r,i in c.rows[:c.count] {
                if r.settled && !c.show_settled {continue}
                name:=base.text_get(r.title[:])
                if !base.contains_fold(name,needle) {continue}
                label:=ai_chat_menu_label(ctx,name,clamp(width,260,430)-100,ui.metric(ctx,"font_small"))
                if ui.menu_item(ctx,ui.id(ctx,"thread_row",i+1),label,
                    {shortcut=r.settled?"Settled":(r.working?"Working":"Active"),disabled=c.operation==.Send}) {
                    if c.operation!=.Idle {subprocess.release(&c.process);c.operation=.Idle}
                    t3_select(m,i+1)
                    c.refresh=0
                }
            }
        }
        if ui.menu_item(ctx,ui.id(ctx,"settled"),c.show_settled?"Hide settled":"Show settled",{}) {
            c.show_settled=!c.show_settled
        }
    }
    ui.redraw_at(ctx,ctx.time+(0.1 if c.operation!=.Idle else max(c.refresh-platform.clock_seconds(),0)))
}
