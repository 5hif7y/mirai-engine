package editor

import "core:fmt"
import "core:math"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "mirai:asset"
import "mirai:core"
import "mirai:editor/ai_store"
import "mirai:editor/history"
import "mirai:std/base"
import "mirai:ui"

AI_MESSAGE_GAP :: f32(18)
// The look of the composer and of the chips of its context, as the design has them.
AI_CHIP_HEIGHT :: f32(24)
AI_CHIP_ROOM :: f32(50) // of a chip besides its name: padding, icon, gaps, the x and the border
AI_EFFORTS :: [3]string{"low","medium","high"}
AI_EFFORT_NAMES :: [3]string{"Low","Med","High"}

@(private)
ai_chat_toggle :: proc(m:^Ai) {ai_chat_show(m,!m.chat_open);m.focus=m.chat_open}

@(private)
ai_build :: proc(s:^Session) {
    ai_connections_build(s)
    if s.ai.details!=0 {ai_details_build(s)}
    ai_hit_view_build(s)
    ai_memory_editor_build(s)
    ai_annotations_build(s)
}

// Everything about one session that the panel does not show: how long it ran,
// what it ran with, what it was given and every tool it called with its result.
@(private)
ai_details_build :: proc(s:^Session) {
    m:=s.ai;ctx:=s.gui.ctx
    task:=ai_task_find(m,m.details)
    if task==nil || ui.escape(ctx) {m.details=0;return}
    id:=shell_id(s.gui,"ai_details")
    closed:=false
    defer if closed {m.details=0}
    if ui.modal(ctx,id,{width=520,scroll=&m.details_scroll,close=&closed,own_cross=true}) {
        ui.id_push(ctx,id)
        defer ui.id_pop(ctx)
        if ui.box(ctx,{width=ui.GROW,height=ui.fixed(ui.metric(ctx,"control")),gap=8,align_y=.Center}) {
            ui.icon(ctx,ai_agent_glyph(task),ai_agent_color(task),20)
            ui.label(ctx,base.text_get(task.title[:]),ui.metric(ctx,"font_heading"),ui.tone(ctx,"text"),0,font=ui.FONT_SEMIBOLD)
            ui.spacer(ctx)
            if ui.button(ctx,ui.id(ctx,"close"),{icon=.Cross,icon_color=ui.tone(ctx,"text_muted"),variant="ghost",width=24,height=24}).clicked {m.details=0}
        }
        ai_details_rows(s,task)
    }
}

// The details of a session a row each, and its tool calls with their results:
// the dialog of the panel and the Details of the Agents tab show them.
@(private)
ai_details_rows :: proc(s:^Session,task:^Ai_Task) {
    ctx:=s.gui.ctx
    row :: proc(ctx:^ui.Context,name,value:string) {
        if ui.box(ctx,{width=ui.GROW,height=ui.FIT,gap=8}) {
            if ui.box(ctx,{width=ui.fixed(ui.metric(ctx,"label_width")),height=ui.FIT}) {ui.label(ctx,name,ui.metric(ctx,"font_small"),ui.tone(ctx,"text_label"))}
            ui.text(ctx,value,ui.prose(ctx,ui.metric(ctx,"font_small"),ui.tone(ctx,"text")))
        }
    }
    buffer:[256]u8
    names:=AI_STATE_NAMES
    row(ctx,"State",names[task.state])
    c:=&task.conversation
    running:=ai_task_finished(task)?0:ai_task_seconds(task)
    row(ctx,"Duration",fmt.bprintf(buffer[:],"%.1f s",c.seconds+running))
    if u:=c.usage;u.total>0 || u.input>0 {
        count :: proc(n:i64) -> string {
            if n<1000 {return fmt.tprintf("%d",n)}
            if n<1_000_000 {return fmt.tprintf("%.1fk",f64(n)/1e3)}
            return fmt.tprintf("%.2fM",f64(n)/1e6)
        }
        row(ctx,"Tokens",fmt.bprintf(buffer[:],"%s in · %s out · %s cached · %s total",count(u.input),count(u.output),count(u.cache_read+u.cache_write),count(u.total)))
    }
    if u:=c.usage;u.context_size>0 {
        row(ctx,"Context window",fmt.bprintf(buffer[:],"%s of %s · %d%%",fmt.tprintf("%d",u.context_used),fmt.tprintf("%d",u.context_size),int(f64(u.context_used)*100/f64(u.context_size))))
    }
    if c.usage.cost>0 {row(ctx,"Cost",fmt.bprintf(buffer[:],"$%.2f",c.usage.cost))}
    row(ctx,"Agent",fmt.bprintf(buffer[:],"%s · %s · %s effort",base.text_get(task.agent[:]),base.text_get(c.model[:]),base.text_get(c.effort[:])))
    row(ctx,"Scene context",fmt.bprintf(buffer[:],"%d of %d entities · %s",task.entities,task.entities_total,task.image?"viewport capture":"no capture"))
    if task.pid!=0 || task.exit_code!=0 {row(ctx,"Process",fmt.bprintf(buffer[:],"pid %d · exit %d",task.pid,task.exit_code))}
    if said:=base.text_get(task.said[:]);said!="" {row(ctx,"Agent printed",said)}
    if task.needs_build || task.files_changed {
        row(ctx,"Sources",task.files_changed?"files it could not keep changed; the turn cannot be reverted":"a build is needed")
    }
    ui.divider(ctx)
    calls:=0
    t:=&task.transcript
    for index in 0..<t.count {
        text,kind:=ai_transcript_line(t,index)
        if !ai_transcript_hidden(text,kind) {continue}
        calls+=1
        failed:=strings.has_prefix(text,"Tool failed: ")
        if ui.box(ctx,{width=ui.GROW,height=ui.FIT,direction=.Column,padding=ui.padding_all(8),fill=ui.tone(ctx,"card"),radius=ui.metric(ctx,"radius_control")}) {
            ui.text(ctx,text,ui.prose(ctx,ui.metric(ctx,"font_small"),failed?ui.tone(ctx,"danger"):ui.tone(ctx,"text_muted")))
        }
    }
    if calls==0 {ui.label(ctx,"No tool calls",ui.metric(ctx,"font_small"),ui.tone(ctx,"text_faint"))}
}

// The agent of the chat shown, or the one the first message starts with.
@(private)
ai_chat_provider :: proc(m:^Ai) -> (provider:Ai_Provider,connected:bool) {
    found:bool
    provider,found=ai_provider_find(m,base.text_get(m.agent[:]))
    if found {return provider,m.connections[provider].configured}
    return ai_first_provider(m)
}

@(private)
ai_first_provider :: proc(m:^Ai) -> (Ai_Provider,bool) {
    for &connection,candidate in ai_connections(m) {if connection.configured {return Ai_Provider(candidate),true}}
    return AI_CODEX,false
}

// The chat the selector of the model talks about: the main one also while an
// agent is inspected.
@(private)
ai_chat_target :: proc(m:^Ai) -> ^Ai_Task {
    task:=ai_task_find(m,m.selected)
    if task!=nil && ai_task_inspected(task) {return ai_task_find(m,m.main)}
    return task
}

// The model and effort of the chat: its own once it has turns, the ones of its
// agent for a new one.
@(private)
ai_chat_model :: proc(m:^Ai) -> (model,effort:string) {
    provider,_:=ai_chat_provider(m)
    connection:=&m.connections[provider]
    model,effort=base.text_get(connection.model[:]),base.text_get(connection.effort[:])
    if task:=ai_chat_target(m);task!=nil && string(task.conversation.provider[:task.conversation.provider_len])==ai_connection_id(m,provider) {
        c:=&task.conversation
        if c.model_len>0 {model=string(c.model[:c.model_len])}
        if c.effort_len>0 {effort=string(c.effort[:c.effort_len])}
    }
    return
}

// The name of a model as the composer shows it: short, since the mark of its
// agent says whose it is.
@(private)
ai_model_name :: proc(m:^Ai,provider:Ai_Provider,value:string) -> string {
    if value=="" {return "Default model"}
    if m.connections[provider].agent==.Codex {
        names:=AI_CODEX_MODEL_NAMES
        for model,index in AI_CODEX_MODELS {if model==value {return names[index]}}
        return value
    }
    for &choice in m.models[provider][:m.model_counts[provider]] {
        if base.text_get(choice.value[:])!=value {continue}
        name:=base.text_get(choice.name[:])
        if name=="" {return value}
        return strings.trim_prefix(name,"Claude ")
    }
    return value
}

// Chooses the model or the effort of the chat shown, and of what its agent
// starts with. Another agent takes the chat with its next turn.
@(private)
ai_chat_choose :: proc(s:^Session,provider:Ai_Provider,model,effort:string) {
    m:=s.ai
    previous,_:=ai_chat_provider(m)
    if message:=ai_connection_configure(s,provider,model,effort);message!="" {notify(s,message);return}
    base.text_set(m.agent[:],ai_connection_id(m,provider))
    if previous!=provider {return}
    task:=ai_chat_target(m)
    if task==nil || task.conversation.id==0 {return}
    c:=&task.conversation
    if model!="" {ai_store.conversation_set_text(c.model[:],&c.model_len,model)}
    if effort!="" {ai_store.conversation_set_text(c.effort[:],&c.effort_len,effort)}
    ai_task_dirty(task)
    ai_task_persist(s,task)
}

@(private)
ai_chat_submit :: proc(s:^Session) {
    m:=s.ai
    if m.external.active || m.pending || m.prompt_length==0 || ai_task_busy(m,m.selected) || m.login || m.installer.pid!=0 || !s.has_project {return}
    provider,connected:=ai_chat_provider(m)
    if !connected {return}
    base.text_set(m.agent[:],ai_connection_id(m,provider))
    m.pending,m.submit_frame=true,s.frame
    m.pending_model,m.pending_effort={},{}
}

// Sends what is written. To an agent that works it joins the turn without
// interrupting it; Stop is the only way to cut one. A chat of an agent outside
// the editor is not written to: the message goes to the main chat.
@(private)
ai_chat_send :: proc(s:^Session) -> bool {
    m:=s.ai
    if m.external.active || m.prompt_length==0 {return false}
    if shown:=ai_task_find(m,m.selected);shown!=nil && ai_task_external(shown) {m.selected=m.main}
    task:=ai_task_find(m,m.selected)
    if task==nil || ai_task_finished(task) {
        ai_chat_submit(s)
        return m.pending
    }
    note:=m.about!=0?ai_about_note(m,m.about):""
    if message:=ai_task_steer(s,m,task,string(m.prompt[:m.prompt_length]),note);message!="" {notify(s,message);return false}
    m.prompt_length=0
    m.about=0
    m.focus,m.stick=true,true
    return true
}

// Ask agent of a menu: the main chat in the left panel with its composer
// focused. The selection goes with the message as its chips; assets, as
// attachments.
ai_ask :: proc(s:^Session,assets:[]base.Asset_Id={}) {
    m:=s.ai
    if m==nil || !s.has_project {return}
    if m.external.operation==.Send {notify(s,"Wait for the message to send");return}
    if !m.external.active && m.main!=0 {m.selected=m.main}
    for id in assets {ai_attachment_add(s,id)}
    m.chat_open,m.focus=true,true
    s.gui.layout.left_open=true
}

// The title of a group of models: the mark of its agent and its name.
@(private)
ai_chat_models_header :: proc(ctx:^ui.Context,agent:Ai_Agent,name:string) {
    if ui.box(ctx,{width=ui.GROW,height=ui.FIT,gap=6,padding={8,6,8,3},align_y=.Center}) {
        ai_connections_logo(ctx,agent,12)
        ui.label(ctx,name,ui.metric(ctx,"font_caption"),ui.tone(ctx,"text_faint"),0)
    }
}

// The models of the connected agents, each group under the mark and the name
// of its agent; the search keeps those whose name has it. Gives the one taken.
@(private)
ai_models_items :: proc(s:^Session,needle:string,current:Ai_Provider,chosen:string) -> (taken:Ai_Provider,model:string,picked:bool) {
    m:=s.ai;ctx:=s.gui.ctx
    any_model:=false
    for &connection,index in ai_connections(m) {
        if !connection.configured {continue}
        provider:=Ai_Provider(index)
        group:=base.text_get(connection.name[:])
        values:[64]string
        count:=0
        if connection.agent==.Codex {
            for value in AI_CODEX_MODELS {values[count]=value;count+=1}
        } else if m.model_counts[provider]==0 {
            values[0]=base.text_get(connection.model[:]);count=1
        } else {
            for &choice in m.models[provider][:min(m.model_counts[provider],len(values))] {values[count]=base.text_get(choice.value[:]);count+=1}
        }
        shown:=0
        for value in values[:count] {
            if base.contains_fold(group,needle) || base.contains_fold(ai_model_name(m,provider,value),needle) || base.contains_fold(value,needle) {shown+=1}
        }
        if shown==0 {continue}
        any_model=true
        ui.id_push(ctx,ui.id(ctx,"provider_models",index+1))
        defer ui.id_pop(ctx)
        ai_chat_models_header(ctx,connection.agent,group)
        for value,at in values[:count] {
            name:=ai_model_name(m,provider,value)
            if !base.contains_fold(group,needle) && !base.contains_fold(name,needle) && !base.contains_fold(value,needle) {continue}
            if ui.menu_item(ctx,ui.id(ctx,"model",at+1),name,{checked=current==provider && chosen==value,letter_spacing=ui.metric(ctx,"model_spacing")}) {taken,model,picked=provider,value,true}
        }
    }
    if !any_model {ui.menu_header(ctx,needle!=""?"No models match":"No connected agents")}
    return
}

// Choices side by side as one control, the chosen one lit: gives the one
// clicked, or -1.
@(private)
ai_segments :: proc(ctx:^ui.Context,id:ui.Id,names:[]string,chosen:int,disabled:=false,height:ui.Size=ui.GROW) -> int {
    clicked:=-1
    if ui.box(ctx,{width=ui.GROW,height=height,gap=2,padding=ui.padding_all(2),fill=ui.tone(ctx,"well"),radius=ui.metric(ctx,"radius_popup")}) {
        for name,index in names {
            item:=ui.id_derive(ctx,id,"segment",index+1)
            it:=ui.interact(ctx,item,{.Passive} if disabled else {.Focusable})
            on:=index==chosen
            fill:=ui.tone(ctx,"toggle_on") if on else (ui.tone(ctx,"field_hover") if it.hot && !disabled else ui.Color{})
            if ui.box(ctx,{id=item,width=ui.GROW,height=ui.GROW,align_x=.Center,align_y=.Center,fill=fill,stroke=on?ui.tone(ctx,"toggle_on_stroke"):{},stroke_width=1,radius=ui.metric(ctx,"radius_control")}) {
                ui.label(ctx,name,ui.metric(ctx,"font_small"),on?ui.tone(ctx,"text"):ui.tone(ctx,"text_muted"))
            }
            if it.clicked && !disabled && !on {clicked=index}
        }
    }
    return clicked
}

// Which of AI_EFFORTS a level is, or -1.
@(private)
ai_effort_index :: proc(effort:string) -> int {
    for value,index in AI_EFFORTS {if value==effort {return index}}
    return -1
}

// The name of a level of effort; empty if it is not one of AI_EFFORTS.
@(private)
ai_effort_name :: proc(effort:string) -> string {
    names:=AI_EFFORT_NAMES
    index:=ai_effort_index(effort)
    return index>=0?names[index]:""
}

// Low, Med and High as one segmented row; the one of the chat lit.
@(private)
ai_chat_effort_build :: proc(s:^Session,disabled:bool) {
    m:=s.ai;ctx:=s.gui.ctx
    provider,_:=ai_chat_provider(m)
    _,effort:=ai_chat_model(m)
    values,names:=AI_EFFORTS,AI_EFFORT_NAMES
    ui.menu_header(ctx,"Reasoning")
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(26),padding={4,2,4,2},align_y=.Center}) {
        if picked:=ai_segments(ctx,ui.id(ctx,"effort"),names[:],ai_effort_index(effort),disabled);picked>=0 {ai_chat_choose(s,provider,"",values[picked])}
    }
}

// The menu of the model and the effort of the chat.
@(private)
ai_chat_models_menu :: proc(s:^Session,list:ui.Id,side:ui.Popup_Side) {
    m:=s.ai;ctx:=s.gui.ctx
    if ui.popup(ctx,list,{side=side,align_right=side==.Above,width=210,search="Search models"}) {
        current,connected:=ai_chat_provider(m)
        chosen,_:=ai_chat_model(m)
        needle,_:=ui.popup_search(ctx,list)
        if provider,model,picked:=ai_models_items(s,needle,current,chosen);picked {ai_chat_choose(s,provider,model,"")}
        ai_chat_effort_build(s,!connected)
        ui.menu_separator(ctx)
        if ui.menu_item(ctx,ui.id(ctx,"connections"),"AI connections...") {ai_connections_open(s)}
    }
}

// The model of the chat and its effort, quiet in the row of the composer, as
// one button that opens the menu of both.
@(private)
ai_chat_model_picker :: proc(s:^Session,busy:bool) {
    m:=s.ai;ctx:=s.gui.ctx
    provider,connected:=ai_chat_provider(m)
    id:=ui.id(ctx,"agent")
    size:=ui.metric(ctx,"font_small")
    if !connected {
        if _,available:=ai_first_provider(m);!available {
            if ui.button(ctx,id,{label="Connect agent",size=size,padding=5,height=28,disabled=busy}).clicked {ai_connections_open(s)}
            return
        }
    }
    model,effort:=ai_chat_model(m)
    list:=ui.id_derive(ctx,id,"menu")
    open:=ui.popup_is_open(ctx,list)
    label:=ai_model_name(m,provider,model) if connected else "Select model"
    effort_label:=ai_effort_name(effort) if connected else ""
    layout:=ui.Layout{width=ui.FIT,height=ui.fixed(28),padding={5,0,5,0},gap=6,align_y=.Center}
    it:=ui.button_begin(ctx,id,{layout=&layout,holds=true,disabled=busy,active=open})
    color:=open || it.hot && !busy?ui.tone(ctx,"text"):ui.tone(ctx,"text_body")
    ui.text(ctx,label,{size=size,color=color,letter_spacing=ui.metric(ctx,"model_spacing"),ellipsis=true,align_y=.Center},ui.fit(max=120),ui.GROW)
    if effort_label!="" {ui.label(ctx,effort_label,size,ui.tone(ctx,"text_muted"))}
    ui.icon(ctx,.Chevron_Down,ui.tone(ctx,"text_faint"),10)
    ui.button_end(ctx)
    if it.clicked && !open {
        anchor,_:=ui.widget_rect(ctx,id)
        ui.popup_open(ctx,list,anchor)
    }
    // It opens over the composer: under it there is no room.
    ai_chat_models_menu(s,list,.Above)
}

// The clock and the expansion of the chat, in the bar of the panel beside its settings.
@(private)
ai_chat_bar_buttons :: proc(s:^Session) {
    g:=s.gui;ctx:=g.ctx;m:=s.ai
    popup:=shell_id(g,"ai_history_menu")
    history:=shell_id(g,"ai_history")
    if !m.external.active && ui.button(ctx,history,{icon=.History,icon_color=ui.tone(ctx,"text_muted"),icon_size=15,variant="ghost",width=24,height=24,active=ui.popup_is_open(ctx,popup)}).clicked {
        m.history_scroll=0
        m.chat_hit_count=0
        if m.store.folder!="" {if message:=ai_history_refresh(m);message!="" {notify(s,message)}}
        anchor,_:=ui.widget_rect(ctx,history)
        ui.popup_open(ctx,popup,anchor)
    }
    corners:=m.chat_expanded?User_Icon.Corners_In:User_Icon.Corners_Out
    if ui.button(ctx,shell_id(g,"ai_expand"),{icon=ui.icon_user(u8(corners)),icon_color=m.chat_expanded?ui.tone(ctx,"text"):ui.tone(ctx,"text_muted"),icon_size=14,variant="ghost",width=24,height=24,active=m.chat_expanded}).clicked {m.chat_expanded=!m.chat_expanded}
}

AI_HISTORY_HEIGHT :: f32(320) // the most the list of History takes before it scrolls
AI_HISTORY_ROW :: f32(48)

// A finished agent: its color, its title with what the search found in it,
// how long ago it moved and how it ended.
@(private)
ai_history_row :: proc(s:^Session,id:ui.Id,color:ui.Color,title,last,needle:string,ago:i64,open:bool) -> bool {
    ctx:=s.gui.ctx
    it:=ui.popup_row(ctx,id)
    fill:=ui.tone(ctx,"toggle_on") if open else (ui.color_hover(ctx) if it.hot else ui.Color{})
    width:=AI_HISTORY_WIDTH
    if r,found:=ui.widget_rect(ctx,id);found {width=r.w}
    small:=ui.metric(ctx,"font_caption")
    if ui.box(ctx,{id=id,width=ui.GROW,height=ui.fixed(AI_HISTORY_ROW),padding={8,0,8,0},align_y=.Center,fill=fill,stroke=open?ui.tone(ctx,"toggle_on_stroke"):{},stroke_width=1,radius=ui.metric(ctx,"radius_control")}) {
        if ui.box(ctx,{width=ui.GROW,height=ui.FIT,direction=.Column,gap=2}) {
            when_:=ai_time_ago(ago)
            room:=max(width-16-9-7-ui.text_width(&ctx.font,when_,small)-10,1)
            if ui.box(ctx,{width=ui.GROW,height=ui.fixed(17),gap=7,align_y=.Center}) {
                pulse_dot(ctx,color,false,9)
                shown:=ai_chat_menu_label(ctx,title,room,ui.metric(ctx,"font_small"))
                at:=ai_index_fold(shown,needle) if needle!="" else -1
                if at>=0 && (shown==title || at+len(needle)<=len(shown)-len(ui.ELLIPSIS)) {
                    // What the search found, lit, in the run of the title.
                    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(17),align_y=.Center}) {
                        ui.label(ctx,shown[:at],ui.metric(ctx,"font_small"),ui.tone(ctx,"text"))
                        if ui.box(ctx,{width=ui.FIT,height=ui.fixed(15),align_y=.Center,fill=ui.color_alpha(ui.tone(ctx,"accent"),71),radius=2}) {
                            ui.label(ctx,shown[at:][:len(needle)],ui.metric(ctx,"font_small"),ui.tone(ctx,"text"),font=ui.FONT_SEMIBOLD)
                        }
                        ui.label(ctx,shown[at+len(needle):],ui.metric(ctx,"font_small"),ui.tone(ctx,"text"),0)
                    }
                } else {
                    ui.label(ctx,shown,ui.metric(ctx,"font_small"),ui.tone(ctx,"text"),0)
                }
                ui.label(ctx,when_,small,ui.tone(ctx,"text_muted"))
            }
            if last!="" {ui.label(ctx,ai_chat_menu_label(ctx,last,max(width-16,1),ui.metric(ctx,"font_small")),ui.metric(ctx,"font_small"),ui.tone(ctx,"text_muted"),0)}
        }
    }
    return it.clicked
}

AI_HISTORY_WIDTH :: f32(260)
AI_POPUP_WIDTH :: f32(304) // of the popups of the chat

// Where a search starts in text, whatever the case; -1: nowhere.
@(private)
ai_index_fold :: proc(text,needle:string) -> int {
    if needle=="" || len(needle)>len(text) {return -1}
    for i in 0..=len(text)-len(needle) {
        if strings.equal_fold(text[i:][:len(needle)],needle) {return i}
    }
    return -1
}

// How a finished agent ended, for its row: the state that is not a plain end,
// or the last thing it said.
@(private)
ai_finished_text :: proc(task:^Ai_Task,plain:[]u8) -> string {
    #partial switch task.state {
    case .Failed:      return "Failed"
    case .Cancelled:   return "Stopped"
    case .Interrupted: return "Interrupted"
    }
    return ai_entity_marks_plain(ai_transcript_last_answer(&task.transcript),plain)
}

// The clock: a search over the main chat, and the agents that finished, the
// latest first, each with how long ago it moved and how it ended. In the panel
// it is as wide as the panel; expanded, it hangs from its button.
@(private)
ai_chat_history_build :: proc(s:^Session,width:f32) {
    m:=s.ai;ctx:=s.gui.ctx
    popup:=shell_id(s.gui,"ai_history_menu")
    ui.id_push(ctx,popup)
    defer ui.id_pop(ctx)
    panel,_:=ui.widget_rect(ctx,shell_id(s.gui,"left"))
    within:=ui.Rect{panel.x+PANEL_PADDING,panel.y,panel.w-2*PANEL_PADDING,panel.h} if panel.w>0 && !m.chat_expanded else ui.Rect{}
    desc:=ui.Popup{width=min(within.w>0?within.w:width,AI_POPUP_WIDTH),within=within,side=.Below,search="Search this chat",align_right=m.chat_expanded}
    if ui.popup(ctx,popup,desc) {
        needle,changed:=ui.popup_search(ctx,popup)
        if changed {
            m.history_scroll=0
            ai_chat_hits_refresh(s,needle)
            if m.store.folder!="" {if message:=ai_history_refresh(m,0,needle);message!="" {notify(s,message)}}
        }
        now:=time.to_unix_nanoseconds(time.now())/1_000_000
        plain:[AI_LINE_BYTES]u8
        if ui.scroll_area(ctx,ui.id(ctx,"history_list"),&m.history_scroll,{height=ui.FIT,max_height=AI_HISTORY_HEIGHT}) {
            for &hit,index in m.chat_hits[:m.chat_hit_count] {
                text:=ai_chat_menu_label(ctx,string(hit.snippet[:hit.length]),max(desc.width-40,1))
                if ui.menu_item(ctx,ui.id(ctx,"hit",index+1),text) {
                    ai_chat_hit_open(s,hit.sequence)
                    ui.popup_close(ctx)
                }
            }
            ui.menu_header(ctx,"Finished agents")
            // Finished turns not saved yet, then the saved ones.
            #reverse for &task in m.tasks[:m.task_count] {
                if !ai_finished_agent(m,&task) || !base.contains_fold(base.text_get(task.title[:]),needle) {continue}
                saved:=false
                for conversation in m.history[:m.history_count] {if int(conversation.id)==task.id {saved=true;break}}
                if saved {continue}
                if ai_history_row(s,ui.id(ctx,"task",task.id),ai_agent_color(&task),ai_chat_title(base.text_get(task.title[:])),ai_finished_text(&task,plain[:]),needle,now-task.conversation.updated_at,task.id==m.selected) {
                    ai_chat_select(s,&task)
                    ui.popup_close(ctx)
                }
            }
            for &conversation in m.history[:m.history_count] {
                task:=ai_task_find(m,int(conversation.id))
                if task!=nil && !ai_task_finished(task) {continue}
                _,color:=ai_conversation_glyph(m,&conversation)
                last:=string(conversation.last[:conversation.last_len])
                if task!=nil {
                    color=ai_agent_color(task)
                    if needle=="" {last=ai_finished_text(task,plain[:])}
                }
                if ai_history_row(s,ui.id(ctx,"conversation",int(conversation.id)),color,ai_chat_title(string(conversation.title[:conversation.title_len])),last,needle,now-conversation.updated_at,int(conversation.id)==m.selected) {
                    ai_history_select(s,&conversation)
                    ui.popup_close(ctx)
                }
            }
        }
    }
}

// The title of a conversation as a menu shows it.
@(private)
ai_chat_title :: proc(title:string) -> string {return title if title!="" else "Untitled"}

// How long ago, in milliseconds, as the history says it: now, 5m, 2h, 3d, 4w.
@(private)
ai_time_ago :: proc(ms:i64) -> string {
    minutes:=max(ms,0)/60_000
    switch {
    case minutes<1:       return "now"
    case minutes<60:      return fmt.tprintf("%dm",minutes)
    case minutes<24*60:   return fmt.tprintf("%dh",minutes/60)
    case minutes<7*24*60: return fmt.tprintf("%dd",minutes/(24*60))
    }
    return fmt.tprintf("%dw",minutes/(7*24*60))
}

@(private)
ai_chat_menu_label :: proc(ctx:^ui.Context,text:string,width:f32,size:f32=0) -> string {
    size:=size if size>0 else ui.metric(ctx,"font_small")
    if ui.text_width(&ctx.font,text,size)<=width {return text}
    prefix:=ui.text_cut(&ctx.font,text,size,max(width,0))
    bytes:=ui.text_reserve(ctx,len(prefix)+len(ui.ELLIPSIS))
    if bytes==nil {return ""}
    used:=copy(bytes,prefix);used+=copy(bytes[used:],ui.ELLIPSIS)
    return ui.text_commit(ctx,string(bytes[:used]))
}

@(private)
ai_chat_style :: proc(ctx:^ui.Context,size:f32,color:string) -> ui.Text_Style {
    style:=ui.prose(ctx,size,ui.tone(ctx,color),ui.FONT_BOOK)
    style.letter_spacing=ui.metric(ctx,"chat_spacing")
    return style
}

AI_COMPOSER_PAD :: f32(9)
AI_COMPOSER_GAP :: f32(5)
AI_COMPOSER_TOOLS :: f32(30)
AI_CHAT_GAP :: f32(6)
AI_PROMPT_MAX :: f32(168) // the most the field grows to before it scrolls

// Keep two lines available before the draft grows with its text.
@(private)
ai_prompt_field :: proc(s:^Session,width,size:f32) -> ui.Text_Field {
    ctx,m:=s.gui.ctx,s.ai
    style:=ai_chat_style(ctx,size,"chat_copy")
    pad:=f32(4)
    height:=2*style.size*style.line_height
    if m.prompt_length>0 {
        text:=string(m.prompt[:m.prompt_length])
        height=max(height,ui.text_height(ctx,text,style,max(width-2*pad,1),fit=false))
    }
    return {text=style,live=true,keep_caret=true,placeholder="Message...",placeholder_color=ui.tone(ctx,"chat_hint"),
        padding=pad,height=min(height+2*pad,AI_PROMPT_MAX),bare=true,multiline=true}
}

// In the expanded chat the right column takes the place of the status line.
ai_chat_content_build :: proc(s:^Session,width,height:f32,expanded:=false) {
    m:=s.ai
    ctx:=s.gui.ctx
    size:=ui.metric(ctx,"chat_size")
    id:=shell_id(s.gui,"ai_chat")
    ui.id_push(ctx,id)
    defer ui.id_pop(ctx)
    if rect,found:=ui.widget_rect(ctx,id);found {m.chat_rect=rect}
    if ui.box(ctx,{id=id,width=ui.fixed(width),height=ui.fixed(max(height,140)),direction=.Column,gap=AI_CHAT_GAP,track=true}) {
        task:=ai_task_find(m,m.selected)
        remote:=m.external.active
        if remote {task=&m.external.task}
        inspected:=!remote && task!=nil && ai_task_inspected(task)
        agents_height:=AI_INSPECT_HEAD if inspected else (0 if expanded else ai_chat_agents_height(s,width,height))
        if remote {agents_height=28;external_threads(s,width)}
        else if inspected {ai_chat_inspect_build(s,task,width)}
        else if !expanded {ai_chat_agents_build(s,width,height)}
        inner:=width-2*AI_COMPOSER_PAD
        prompt:=ai_prompt_field(s,inner,size)
        all_context_rows:=ai_composer_context_rows(s,inner)
        context_rows:=min(all_context_rows,min(4,max(int((height-258-agents_height)/(AI_CHIP_HEIGHT+AI_COMPOSER_GAP)),0)))
        context_height:=f32(context_rows)*(AI_CHIP_HEIGHT+AI_COMPOSER_GAP)
        if all_context_rows>context_rows {context_height+=18}
        current:=!remote && task!=nil && ai_task_current(s,task)
        // Under the thread, over the composer: the review of the session.
        under:=f32(0)
        if current {
            if part:=ai_chat_task_actions_height(s,task);part>0 {under=part+AI_CHAT_GAP}
        }
        composer:=prompt.height+2*AI_COMPOSER_PAD+AI_COMPOSER_GAP+AI_COMPOSER_TOOLS
        transcript_height:=max(height-composer-AI_CHAT_GAP-agents_height-(AI_CHAT_GAP if agents_height>0 else 0)-context_height-under,8)
        switch {
        case task!=nil:
            // The first message takes the composer from the middle down to its place.
            rise:=f32(0)
            if !remote && m.composer_drop_at>0 {
                t:=clamp(f32((ctx.time-m.composer_drop_at)/AI_COMPOSER_DROP),0,1)
                if t>=1 {m.composer_drop_at=0} else {
                    ui.redraw_at(ctx,ctx.time)
                    rest:=m.chat_rect.y+height-composer-context_height
                    rise=clamp((rest-m.composer_drop_from)*(1-t)*(1-t)*(1-t),0,max(transcript_height-8,0))
                }
            }
            if ui.box(ctx,{width=ui.GROW,height=ui.fixed(transcript_height-rise),padding={AI_THREAD_MARGIN,0,0,0}}) {
                ai_transcript_draw(s,m,task,transcript_height-rise,width-2*AI_THREAD_MARGIN,size)
            }
            if current {ai_chat_task_actions(s,task,width)}
            ai_composer_build(s,inner,context_rows,prompt)
            m.composer_empty_y=0
        case agents_height==0:
            ai_chat_empty_build(s,inner,transcript_height,context_rows,prompt)
        case:
            m.composer_empty_y=0
            if ui.box(ctx,{width=ui.GROW,height=ui.fixed(transcript_height)}) {}
            ai_composer_build(s,inner,context_rows,prompt)
        }
    }
    ai_quick_menu(s)
    // An asset dropped on the chat goes with the next message, and an entity
    // joins the selection, which goes too.
    g:=s.gui
    if m.external.operation==.Send || g.drag.kind!=.Asset && g.drag.kind!=.Entity {return}
    area:=m.chat_rect
    if drag_over(g,area) {
        if ui.box(ctx,{width=ui.fixed(area.w),height=ui.fixed(area.h),float={to=.Surface,offset={area.x,area.y},layer=ui.LAYER_PANEL},fill=ui.color_alpha(ui.tone(ctx,"accent"),18),stroke=ui.color_alpha(ui.tone(ctx,"accent"),140),stroke_width=1.5,radius=ui.metric(ctx,"radius_popup")}) {}
    }
    if drag_dropped(g,area) {
        switch g.drag.kind {
        case .Asset:  ai_attachment_add(s,g.drag.asset_id)
        case .Entity: if g.drag.entity!=core.NONE {history.selection_add(s.selection,g.drag.entity);m.focus=true}
        case .None,.Preset:
        }
        g.drag={}
    }
}

// The draft keeps its place when there is not enough room for the mark and shortcuts.
@(private)
ai_chat_empty_build :: proc(s:^Session,width,room:f32,context_rows:int,prompt:ui.Text_Field) {
    ctx:=s.gui.ctx
    top:=max(room*0.5-AI_CHAT_GAP,0)
    s.ai.composer_empty_y=s.ai.chat_rect.y+top+AI_CHAT_GAP
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(top),align_x=.Center,align_y=.End,padding={0,0,0,14}}) {
        if top>=AI_EMPTY_MARK+14 {ui.icon(ctx,ui.icon_user(u8(User_Icon.Mirai_Shape)),ui.tone(ctx,"well_stroke"),AI_EMPTY_MARK)}
    }
    ai_composer_build(s,width,context_rows,prompt)
    if room-top<36+2*AI_CHAT_GAP {return}
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(36),align_x=.Center,align_y=.Center,gap=14}) {
        if ai_chat_shortcut(ctx,ui.id(ctx,"mention"),"@","Context") {ai_quick_open(ctx,false)}
        if ai_chat_shortcut(ctx,ui.id(ctx,"commands"),"/","Commands") {ai_quick_open(ctx,true)}
    }
}

@(private)
ai_chat_shortcut :: proc(ctx:^ui.Context,id:ui.Id,key,label:string) -> bool {
    layout:=ui.Layout{width=ui.FIT,height=ui.fixed(26),padding={6,0,6,0},gap=6,align_y=.Center}
    it:=ui.button_begin(ctx,id,{layout=&layout,holds=true})
    defer ui.button_end(ctx)
    size:=ui.metric(ctx,"font_small")
    side:=size+10
    if ui.box(ctx,{width=ui.fixed(side),height=ui.fixed(side),padding={0,0,0,2},
        stroke=ui.tone(ctx,"well_stroke_hover"),stroke_width=1,radius=ui.metric(ctx,"radius_control")}) {
        ui.text(ctx,key,{size=size,color=ui.tone(ctx,"text_body"),align_x=.Center,align_y=.Center},ui.GROW,ui.GROW)
    }
    ui.label(ctx,label,size,ui.tone(ctx,it.hot?"text":"text_muted"))
    return it.clicked
}

@(private) AI_THREAD_MARGIN :: f32(8) // of the thread from the sides of the panel, beyond its padding
@(private) AI_COMPOSER_DROP :: 0.22  // seconds the composer takes from the middle down on the first message
@(private) AI_EMPTY_MARK :: f32(88) // side of the mark over it

// The rows of chips the context of the next message takes at width: the
// selection, the values of a material, the reference images, the assets and
// the ticks of the Play.
@(private)
ai_composer_context_rows :: proc(s:^Session,width:f32) -> int {
    rows:=ai_selection_context_rows(s,width)+ai_material_chip_rows(s,width)
    rows+=ai_reference_rows(s,width)+ai_attachment_rows(s,width)+ai_range_rows(s.ai)
    if s.ai.external.active {return rows}
    return rows+ai_annotation_group_rows(s,width)+ai_pin_rows(s,width)+ai_about_rows(s.ai)
}

// The message and what goes with it: over the field, up to context_rows of
// chips of what it takes; under it, the model and its effort, an image to
// attach, the context window used, and send or stop.
@(private)
ai_composer_build :: proc(s:^Session,width:f32,context_rows:int,prompt:ui.Text_Field) {
    m:=s.ai
    ctx:=s.gui.ctx
    field:=ui.id(ctx,"prompt")
    shown:=ai_task_find(m,m.selected)
    remote:=m.external.active
    subagent:=!remote && shown!=nil && ai_task_subagent(shown)
    prompt:=prompt
    if remote {prompt.placeholder=m.external.placeholder;prompt.disabled=m.external.operation==.Send}
    if subagent {prompt.placeholder=ui.text_store(ctx,fmt.tprintf("Message %s...",ai_chat_menu_label(ctx,ai_chat_title(base.text_get(shown.title[:])),max(width-72,1),prompt.text.size)))}
    if ui.box(ctx,{id=ui.id(ctx,"composer"),width=ui.GROW,height=ui.FIT,direction=.Column,padding=ui.padding_all(AI_COMPOSER_PAD),gap=AI_COMPOSER_GAP,fill=ui.tone(ctx,"well"),stroke=m.external.accent if remote && ctx.edit.id==field else ui.tone(ctx,ctx.edit.id==field?"chat_focus":"well_stroke"),stroke_width=1,radius=ui.metric(ctx,"chat_corner"),track=true}) {
        left:=context_rows
        images:=min(ai_reference_rows(s,width),left)
        ai_references_build(s,width,images)
        left-=images
        assets:=min(ai_attachment_rows(s,width),left)
        ai_attachments_build(s,width,assets)
        left-=assets
        if !remote {
            pins:=min(ai_pin_rows(s,width),left)
            ai_pins_build(s,width,pins)
            left-=pins
            about:=min(ai_about_rows(m),left)
            ai_about_build(s,width,about)
            left-=about
        }
        material:=min(ai_material_chip_rows(s,width),left)
        ai_material_chips_build(s,width,material)
        left-=material
        if !remote {
            groups:=min(ai_annotation_group_rows(s,width),left)
            ai_annotation_groups_build(s,width,groups)
            left-=groups
        }
        ai_range_build(s,width,left)
        left-=min(left,ai_range_rows(m))
        ai_selection_context_build(s,width,min(left,ai_selection_context_rows(s,width)))
        if m.focus {ui.edit_request(ctx,field);m.focus=false}
        if ctx.edit.id==field && !prompt.disabled && .Primary in ctx.input.modifiers && .V in ctx.input.keys_pressed && ai_reference_paste(s) {
            ctx.input.keys_repeated-={.V}
        }
        result:=ui.text_field(ctx,field,m.prompt[:AI_MESSAGE_BYTES-1],&m.prompt_length,prompt)
        if result.changed && result.editing && ctx.edit.cursor==m.prompt_length {
            if trigger:=ai_quick_trigger(string(m.prompt[:m.prompt_length]));trigger!=0 {
                ai_quick_open(ctx,trigger=='/')
            }
        }
        // Enter sends, Shift+Enter adds a line, and Enter with nothing
        // written keeps the result of the turn that waits for review.
        if result.committed && .Enter in ctx.input.keys_pressed {
            if m.prompt_length>0 {ai_composer_send(s)}
            else if task:=ai_task_find(m,m.selected);!remote && task!=nil && ai_task_reviewable(task) && task.question==.None {
                ai_task_finish(s,m,task)
            }
        }
        if ui.box(ctx,{width=ui.GROW,height=ui.fixed(AI_COMPOSER_TOOLS),gap=3,align_y=.Center}) {
            busy:=!remote && ai_task_busy(m,m.selected)
            _,connected:=ai_chat_provider(m)
            if !subagent && m.external.operation!=.Send {
                if ui.button(ctx,ui.id(ctx,"pick_entities"),{icon=.Target,icon_size=14,width=24,height=24,
                    active=m.picking,tip="Pick an entity or drag a rectangle",disabled=s.mode!=.Edit || s.viewport==nil}).clicked {
                    m.picking=!m.picking
                    if m.picking {
                        m.chat_expanded=false
                        if tool_on(s,AI_ANNOTATE_TOOL) {tool_set(s,AI_ANNOTATE_TOOL,false)}
                    }
                }
                if ui.button(ctx,ui.id(ctx,"attach"),{icon=.Plus,icon_color=ui.tone(ctx,"text_muted"),icon_size=14,width=24,height=24}).clicked {ai_quick_open(ctx,false)}
            }
            ui.spacer(ctx)
            if remote {
                ui.label(ctx,m.external.brand,ui.metric(ctx,"font_small"),m.external.accent)
            } else if !subagent {
                ai_context_window_build(s,width)
                ai_chat_model_picker(s,busy)
            }
            // While the agent works the button stops it; something written is sent instead.
            if remote {
                ready:=external_ready(&m.external) && m.prompt_length>0 && s.has_project
                look:=ui.Node_Style{radius=AI_COMPOSER_TOOLS/2,fill=m.external.accent if ready else ui.tone(ctx,"well_stroke")}
                if ui.button(ctx,ui.id(ctx,"send"),{icon=ui.icon_user(u8(User_Icon.Up)),icon_color=ui.tone(ctx,"text"),icon_size=17,look=&look,width=AI_COMPOSER_TOOLS,height=AI_COMPOSER_TOOLS,disabled=!ready}).clicked {ai_composer_send(s)}
            } else if busy && m.prompt_length==0 {
                if ui.button(ctx,ui.id(ctx,"stop"),{icon=.Stop,icon_size=11,variant="send",width=AI_COMPOSER_TOOLS,height=AI_COMPOSER_TOOLS}).clicked {
                    if task:=ai_task_find(m,m.selected);task!=nil {ai_task_cancel(s,m,task)}
                }
            } else if ui.button(ctx,ui.id(ctx,"send"),{icon=ui.icon_user(u8(User_Icon.Up)),icon_size=17,variant="send",width=AI_COMPOSER_TOOLS,height=AI_COMPOSER_TOOLS,disabled=m.pending || m.prompt_length==0 || !connected || m.login || m.installer.pid!=0 || !s.has_project}).clicked {ai_chat_send(s)}
        }
    }
}

// Tokens as the context says them: 840, 124k, 1.2M.
@(private)
ai_tokens_short :: proc(n:i64) -> string {
    if n<1000 {return fmt.tprintf("%d",n)}
    if n<1_000_000 {return fmt.tprintf("%dk",n/1000)}
    return fmt.tprintf("%.1fM",f64(n)/1e6)
}

// How much of its context window the chat has used, as its agent reports it:
// the percent, which opens how many tokens that is and Compact now.
@(private)
ai_context_window_build :: proc(s:^Session,width:f32) {
    m:=s.ai;ctx:=s.gui.ctx
    task:=ai_task_find(m,m.selected)
    if task==nil {return}
    u:=task.conversation.usage
    if u.context_size<=0 {return}
    fraction:=clamp(f64(u.context_used)/f64(u.context_size),0,1)
    percent:=int(f64(u.context_used)*100/f64(u.context_size))
    id:=ui.id(ctx,"context_window")
    popup:=ui.id_derive(ctx,id,"popup")
    open:=ui.popup_is_open(ctx,popup)
    it:=ui.interact(ctx,id,{.Focusable})
    if ui.box(ctx,{id=id,width=ui.FIT,height=ui.fixed(24),padding={5,0,5,0},align_y=.Center,fill=open?ui.tone(ctx,"raised"):(it.hot?ui.color_hover(ctx):{}),radius=ui.metric(ctx,"radius_control")}) {
        ui.label(ctx,fmt.tprintf("%d%%",percent),ui.metric(ctx,"font_caption"),open?ui.tone(ctx,"text"):(percent>=80?ui.tone(ctx,"danger"):ui.tone(ctx,"text_faint")))
    }
    if it.clicked && !open {
        // Over the composer, not over the percent inside it.
        anchor,_:=ui.widget_rect(ctx,ui.id(ctx,"composer"))
        ui.popup_open(ctx,popup,anchor)
    }
    popup_width:=min(width,AI_POPUP_WIDTH)
    if ui.popup(ctx,popup,{side=.Above,width=popup_width,within=m.chat_rect,align_right=true,padding=12,gap=10}) {
        if ui.box(ctx,{width=ui.GROW,height=ui.FIT,gap=8,align_y=.Center}) {
            ui.label(ctx,"Context",ui.metric(ctx,"font"),ui.tone(ctx,"text"),0,font=ui.FONT_MEDIUM)
            ui.label(ctx,fmt.tprintf("%s of %s tokens",ai_tokens_short(u.context_used),ai_tokens_short(u.context_size)),ui.metric(ctx,"font_caption"),ui.tone(ctx,"text_muted"))
        }
        if ui.box(ctx,{width=ui.GROW,height=ui.fixed(4),fill=ui.tone(ctx,"well"),radius=2}) {
            if ui.box(ctx,{width=ui.fixed(f32(fraction)*(popup_width-24)),height=ui.fixed(4),fill=ui.tone(ctx,"accent"),radius=2}) {}
        }
        if ui.button(ctx,ui.id(ctx,"compact"),{label="Compact now",variant="accent",width=-1,height=28,size=ui.metric(ctx,"font_small"),center=true}).clicked {
            if message:=ai_chat_compact(s,task);message!="" {notify(s,message)}
            ui.popup_close(ctx,popup)
        }
    }
}

@(private)
ai_selection_context_width :: proc(ctx:^ui.Context,w:core.World_Ref,e:core.Entity,width:f32) -> f32 {
    return min(width,math.ceil(ui.text_width(&ctx.font,entity_name(w,e),ui.metric(ctx,"font_small")))+AI_CHIP_ROOM+AI_CHIP_PIN_ROOM)
}

@(private)
ai_selection_context_rows :: proc(s:^Session,width:f32) -> int {
    // A document in front talks about what is picked in it, not about the scene.
    if front:=asset_document_in_front(s);front!=nil {
        if front.kind==asset.KIND_MATERIAL || front.picked_count==0 {return 0}
        used:=f32(0);rows:=1
        for i in 0..<front.picked_count {
            size:=min(width,math.ceil(ui.text_width(&s.gui.ctx.font,base.text_get(front.picked[i][:]),ui.metric(s.gui.ctx,"font_small")))+AI_CHIP_ROOM)
            if used>0 && used+size>width {rows+=1;used=0}
            used+=size+5
        }
        return rows
    }
    if s.selection==nil || len(s.selection.entities)==0 {return 0}
    used:=f32(0);rows:=1
    w:=shown_world(s)
    for e in s.selection.entities {
        size:=ai_selection_context_width(s.gui.ctx,w,e,width)
        if used>0 && used+size>width {rows+=1;used=0}
        used+=size+5
    }
    return rows
}

@(private)
ai_selection_context_build :: proc(s:^Session,width:f32,rows:int) {
    ctx:=s.gui.ctx
    if front:=asset_document_in_front(s);front!=nil {
        if front.kind==asset.KIND_MATERIAL {return}
        used:=f32(0);row:=0
        for i in 0..<front.picked_count {
            label:=base.text_get(front.picked[i][:])
            size:=min(width,math.ceil(ui.text_width(&ctx.font,label,ui.metric(ctx,"font_small")))+AI_CHIP_ROOM)
            if used>0 && used+size>width {ui.box_end(ctx,{});row+=1;used=0}
            if row>=rows {break}
            if used==0 {ui.box_begin(ctx,{width=ui.GROW,height=ui.fixed(AI_CHIP_HEIGHT),gap=5,align_y=.Center})}
            if ui.box(ctx,{width=ui.fixed(size),height=ui.fixed(AI_CHIP_HEIGHT),padding={5,0,5,0},gap=4,align_y=.Center,fill=ui.tone(ctx,"field"),radius=ui.metric(ctx,"radius_control")}) {
                ui.icon(ctx,asset_document_icon(s,front),ui.tone(ctx,"text_muted"),12)
                ui.label(ctx,ai_chat_menu_label(ctx,label,max(size-AI_CHIP_ROOM+12,1),ui.metric(ctx,"font_small")),ui.metric(ctx,"font_small"),ui.tone(ctx,"text_muted"),size-28)
            }
            used+=size+5
        }
        if used>0 {ui.box_end(ctx,{})}
        return
    }
    if s.selection==nil {return}
    w:=shown_world(s)
    remove:=core.NONE
    used:=f32(0);row:=0;shown:=0
    for e,index in s.selection.entities {
        size:=ai_selection_context_width(ctx,w,e,width)
        if used>0 && used+size>width {ui.box_end(ctx,{});row+=1;used=0}
        if row>=rows {break}
        if used==0 {ui.box_begin(ctx,{width=ui.GROW,height=ui.fixed(AI_CHIP_HEIGHT),gap=5,align_y=.Center})}
        if ui.box(ctx,{width=ui.fixed(size),height=ui.fixed(AI_CHIP_HEIGHT),padding={5,0,5,0},gap=4,align_y=.Center,fill=ui.tone(ctx,"field"),radius=ui.metric(ctx,"radius_control")}) {
            icon,_:=entity_icon(s,w,e)
            name:=entity_name(w,e)
            label:=ai_chat_menu_label(ctx,name,max(size-AI_CHIP_ROOM-AI_CHIP_PIN_ROOM,1),ui.metric(ctx,"font_small"))
            look:=ui.Node_Style{radius=2,text={size=ui.metric(ctx,"font_small"),color=ui.tone(ctx,"text_muted")}}
            if ui.button(ctx,ui.id(ctx,"context",index+1),{label=label,icon=icon,icon_color=ui.tone(ctx,"text_muted"),icon_size=12,padding=-1,variant="ghost",width=size-28-AI_CHIP_PIN_ROOM,height=AI_CHIP_HEIGHT-2,size=ui.metric(ctx,"font_small"),look=&look}).clicked {focus_selection(s,w)}
            ai_chip_pin(s,ui.id(ctx,"pin_context",index+1),AI_PIN_ENTITY,ai_entity_id_text(w,entity_author(w,e)),name)
            if ui.button(ctx,ui.id(ctx,"remove_context",index+1),{icon=.Cross,icon_color=ui.tone(ctx,"text_muted"),icon_size=10,padding=-1,variant="ghost",width=12,height=12,look=&look}).clicked {remove=e}
        }
        used+=size+5;shown+=1
    }
    if used>0 {ui.box_end(ctx,{})}
    if len(s.selection.entities)>shown {
        text:=ui.text_commit(ctx,fmt.bprintf(ui.text_reserve(ctx,32),"+%d selected",len(s.selection.entities)-shown))
        ui.label(ctx,text,ui.metric(ctx,"font_small"),ui.tone(ctx,"text_faint"))
    }
    if remove!=core.NONE {history.selection_toggle(s.selection,remove)}
}

// What the next message takes of the document of a material, as chips: the
// values picked, the channel the preview shows and the variant set last.
// Taking one out unpicks it, shows the lit sphere or forgets the variant.
@(private)
Ai_Material_Chip :: struct {label:string,pick:int} // pick: of Ai_Material_Context.picks; -1: the channel; -2: the variant

@(private)
ai_material_chips :: proc(s:^Session) -> []Ai_Material_Chip {
    if !material_document_shown(s) {return nil}
    m:=&s.ai.material
    chips:=make([dynamic]Ai_Material_Chip,0,m.pick_count+2,context.temp_allocator)
    for i in 0..<m.pick_count {append(&chips,Ai_Material_Chip{readable(base.text_get(m.picks[i][:])),i})}
    if channel:=base.text_get(m.channel[:]);channel!="" {append(&chips,Ai_Material_Chip{fmt.tprintf("%s channel",readable(channel)),-1})}
    if variant:=base.text_get(m.variant[:]);variant!="" {append(&chips,Ai_Material_Chip{fmt.tprintf("Variant %s",variant),-2})}
    return chips[:]
}

@(private)
ai_material_chip_rows :: proc(s:^Session,width:f32) -> int {
    chips:=ai_material_chips(s)
    if len(chips)==0 {return 0}
    ctx:=s.gui.ctx
    used:=f32(0);rows:=1
    for chip in chips {
        size:=min(width,math.ceil(ui.text_width(&ctx.font,chip.label,ui.metric(ctx,"font_small")))+AI_CHIP_ROOM)
        if used>0 && used+size>width {rows+=1;used=0}
        used+=size+5
    }
    return rows
}

@(private)
ai_material_chips_build :: proc(s:^Session,width:f32,rows:int) {
    if rows<=0 {return}
    ctx:=s.gui.ctx
    chips:=ai_material_chips(s)
    remove:=-3
    used:=f32(0);row:=0
    for chip,i in chips {
        size:=min(width,math.ceil(ui.text_width(&ctx.font,chip.label,ui.metric(ctx,"font_small")))+AI_CHIP_ROOM)
        if used>0 && used+size>width {ui.box_end(ctx,{});row+=1;used=0}
        if row>=rows {break}
        if used==0 {ui.box_begin(ctx,{width=ui.GROW,height=ui.fixed(AI_CHIP_HEIGHT),gap=5,align_y=.Center})}
        if ui.box(ctx,{width=ui.fixed(size),height=ui.fixed(AI_CHIP_HEIGHT),padding={5,0,5,0},gap=4,align_y=.Center,fill=ui.tone(ctx,"field"),radius=ui.metric(ctx,"radius_control")}) {
            look:=ui.Node_Style{radius=2,text={size=ui.metric(ctx,"font_small"),color=ui.tone(ctx,"text_muted")}}
            ui.icon(ctx,.Material,ui.tone(ctx,"text_muted"),12)
            ui.label(ctx,ai_chat_menu_label(ctx,chip.label,max(size-AI_CHIP_ROOM,1),ui.metric(ctx,"font_small")),ui.metric(ctx,"font_small"),ui.tone(ctx,"text_muted"),size-40)
            if ui.button(ctx,ui.id(ctx,"remove_material",i+1),{icon=.Cross,icon_color=ui.tone(ctx,"text_muted"),icon_size=10,padding=-1,variant="ghost",width=12,height=12,look=&look}).clicked {remove=chip.pick}
        }
        used+=size+5
    }
    if used>0 {ui.box_end(ctx,{})}
    w:=&s.materials.document
    switch {
    case remove>=0: material_pick_toggle(w,base.text_get(s.ai.material.picks[remove][:]),true)
    case remove==-1: w.channel=.Lit
    case remove==-2: w.chosen,w.applied=0,{}
    }
}

// Commands remain short in the draft and history. Only the agent receives the recipe.
@(private)
AI_QUICK :: [?]struct {command,label,text:string} {
    {"/playtest","Automatic","Playtest the current scene yourself. Use your own local Play, exercise the main interaction with inputs, observe the result and run play.audit. If available, use play.qa.start before acting, play.observe and play.qa.report. Report what you actually tested, any blockers and reproduction steps. Stop only the run you started."},
    {"/guided","Play together","Guide me through a playtest of the current scene. Offer a Play link and one concrete check at a time. Ask me what happened using finish with choices, then inspect the run before the next check."},
    {"/tweak","Create controls","Create a project panel with labeled controls."},
    {"/inspect","Diagnose","Inspect the current scene and explain what is happening without changing it."},
    {"/design","Game design","Help me work through this game design idea without implementing it yet."},
}

@(private)
ai_command_message :: proc(message:string) -> string {
    if message=="" || message[0]!='/' {return message}
    for item in AI_QUICK {
        if !strings.has_prefix(message,item.command) {continue}
        rest:=message[len(item.command):]
        if rest=="" || rest[0]==' ' || rest[0]=='\n' {return fmt.tprintf("%s\n\n%s",item.text,message)}
    }
    return message
}

@(private)
ai_quick_trigger :: proc(text:string) -> u8 {
    n:=len(text)
    if text=="/" {return '/'}
    if n>0 && text[n-1]=='@' && (n==1 || text[n-2]==' ' || text[n-2]=='\n') {return '@'}
    return 0
}

@(private)
ai_quick_open :: proc(ctx:^ui.Context,commands:bool) {
    anchor,_:=ui.widget_rect(ctx,ui.id(ctx,"composer"))
    ui.popup_open(ctx,ui.id(ctx,commands?"command_list":"context_list"),anchor)
}

@(private)
ai_quick_insert :: proc(s:^Session,text:string) {
    m:=s.ai
    at:=m.prompt_length
    if ai_quick_trigger(string(m.prompt[:at]))!=0 {at-=1}
    if at>0 && text!="" && m.prompt[at-1]!=' ' && m.prompt[at-1]!='\n' {
        if at+len(text)+1>=AI_MESSAGE_BYTES {notify(s,"The message is full");return}
        m.prompt[at]=' ';at+=1
    }
    if at+len(text)>=AI_MESSAGE_BYTES {notify(s,"The message is full");return}
    m.prompt_length=at+copy(m.prompt[at:],text)
    s.gui.ctx.edit={}
    m.focus=true
}

@(private)
ai_quick_menu :: proc(s:^Session) {
    ctx:=s.gui.ctx
    if s.ai.open_commands {s.ai.open_commands=false;ai_quick_open(ctx,true)}
    commands:=ui.id(ctx,"command_list")
    if ui.popup(ctx,commands,{side=.Above,width=232,search="Search commands"}) {
        needle,_:=ui.popup_search(ctx,commands)
        for item,i in AI_QUICK {
            if !base.contains_fold(item.label,needle) && !base.contains_fold(item.command,needle) {continue}
            if ui.menu_item(ctx,ui.id(ctx,"quick",i+1),item.command,{shortcut=item.label}) {
                ai_quick_insert(s,fmt.tprintf("%s ",item.command))
            }
        }
    }
    list:=ui.id(ctx,"context_list")
    if ui.popup(ctx,list,{side=.Above,width=244,search="Find an entity"}) {
        needle,_:=ui.popup_search(ctx,list)
        if needle=="" {
            if ui.menu_item(ctx,ui.id(ctx,"screenshot"),"Capture viewport",{icon=ui.icon_user(u8(User_Icon.Camera)),
                disabled=s.viewport==nil || s.ai.chat_expanded || s.ai.reference_count>=AI_REFERENCES}) {
                ai_quick_insert(s,"")
                s.ai.capture_next=true
            }
            if ui.menu_item(ctx,ui.id(ctx,"recipes"),"Commands...",{icon=.Sparkle}) {s.ai.open_commands=true}
            if ui.menu_item(ctx,ui.id(ctx,"image"),"Attach image...",{icon=.Texture,disabled=s.ai.reference_count>=AI_REFERENCES}) {
                ai_quick_insert(s,"")
                ai_reference_ask(s)
            }
            if s.document!=nil && ui.menu_item(ctx,ui.id(ctx,"scene"),"Current scene",{icon=.Scene}) {
                ai_quick_insert(s,fmt.tprintf("@%s ",document_path(s.document)))
            }
        }
        if s.edit_world==nil {return}
        w:=shown_world(s)
        count:=0
        if names:=core.world_table_read(core.world_read(w),core.Name);names!=nil {
            for e in names.entities {
                name:=entity_name(w,e)
                if name=="" || !base.contains_fold(name,needle) {continue}
                ref:=ai_entity_id_text(w,entity_author(w,e))
                if ref=="" {continue}
                count+=1
                label:=ai_chat_menu_label(ctx,name,152,ui.metric(ctx,"font_small"))
                if ui.menu_item(ctx,ui.id(ctx,"entity",int(e)+1),label,{shortcut=ref[max(0,len(ref)-5):]}) {
                    ai_quick_insert(s,fmt.tprintf("@%s (%s) ",name,ref))
                    break
                }
                if count==7 {break}
            }
        }
        if count==0 {ui.menu_header(ctx,"No matching entities")}
    }
}
