package editor

import "core:fmt"
import "core:strings"
import "mirai:std/base"
import "mirai:ui"

// A plugin owns the conversations. Only the selected thread has a local view, outside
// the native task list, review queue, collaboration and conversation store.
External_Row :: struct {
    id:[192]u8,
    title:[256]u8,
    updated:[48]u8,
    working,settled:bool,
}

External_Operation :: enum {Idle,List,Show,Send}

External_Chat :: struct {
    active:bool,
    other:Ai_Draft,
    rows:[256]External_Row,
    count,selected:int, // one-based selection, zero when no active thread remains
    task:Ai_Task,
    loaded:[48]u8,
    label,brand,placeholder:string,
    accent:ui.Color,
    request:string, // owned until the send finishes
    operation:External_Operation,
    error:string,
    show_settled:bool,
    other_scroll:f32,
    menu_scroll:[2]f32,
}

external_row :: proc(c:^External_Chat) -> ^External_Row {
    return &c.rows[c.selected-1] if c.selected>0 else nil
}

external_select :: proc(m:^Ai,index:int) {
    c:=&m.external
    if c.selected!=index {c.show_settled=false}
    c.selected=index
    c.task.transcript={}
    c.task.id,c.task.state=-1,.Done
    c.loaded={}
    m.scroll,m.stick,m.scroll_to=0,true,0
}

@(private)
external_message :: proc(s:^Session) -> string {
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

external_ready :: proc(c:^External_Chat) -> bool {
    row:=external_row(c)
    return row!=nil && !row.settled && c.error=="" && c.loaded!={} && c.operation==.Idle
}

@(private)
ai_composer_send :: proc(s:^Session) {
    c:=&s.ai.external
    if !c.active {ai_chat_send(s);return}
    if !external_ready(c) || s.ai.prompt_length==0 || !s.has_project {return}
    message,err:=strings.clone(external_message(s),s.app.allocator)
    if err!=nil {notify(s,"Could not prepare message");return}
    c.request,c.operation=message,.Send
    s.gui.ctx.edit={}
}

@(private)
ai_source_set :: proc(s:^Session,remote:bool) {
    m:=s.ai
    c:=&m.external
    if c.active==remote || remote && c.label=="" || m.pending || c.operation==.Send {return}
    c.operation=remote?.List:.Idle
    if remote && c.selected==0 {external_select(m,0)}
    m.draft,c.other=c.other,m.draft
    m.scroll,c.other_scroll=c.other_scroll,m.scroll
    m.stick,m.focus,m.picking,m.scroll_to=true,true,false,0
    c.active=remote
    s.gui.ctx.edit={}
}

@(private)
ai_source_tabs :: proc(s:^Session) {
    ctx,m:=s.gui.ctx,s.ai
    c:=&m.external
    if c.label=="" {return}
    for remote in ([]bool{false,true}) {
        active:=c.active==remote
        button:=ui.Button{label=remote?c.label:"Mirai",width=remote?40:68,height=24,
            variant="tab",active=active,size=ui.metric(ctx,"font_small"),center=true,
            disabled=m.pending || c.operation==.Send}
        if !remote {button.icon=ui.icon_user(u8(User_Icon.Mirai_Shape));button.icon_size=14}
        if ui.button(ctx,shell_id(s.gui,remote?"source_external":"source_mirai"),button).clicked {
            ai_source_set(s,remote)
        }
    }
    if c.active && ui.icon_button(ctx,shell_id(s.gui,"threads_refresh"),.Refresh,24,
        "ghost","Refresh threads",disabled=c.operation!=.Idle).clicked {
        c.operation,c.loaded=.List,{}
    }
}

@(private)
external_threads :: proc(s:^Session,width:f32) {
    ctx,m:=s.gui.ctx,s.ai
    c:=&m.external
    id:=ui.id(ctx,"thread")
    list:=ui.id(ctx,"threads")
    row:=external_row(c)
    title:="Select a thread"
    if row!=nil {title=base.text_get(row.title[:])}
    status:="Active"
    switch {
    case c.error!="": title,status=c.error,"Retry"
    case c.operation==.Send: status="Sending"
    case c.operation!=.Idle: status="Loading"
    case row==nil: status="Browse"
    case row.settled: status="Settled"
    case row.working: status="Working"
    }
    if ui.button(ctx,id,{label=ai_chat_menu_label(ctx,title,max(width-98,12),ui.metric(ctx,"font_small")),
        icon=.History,icon_size=14,icon_color=c.accent,detail=status,width=-1,height=28,
        size=ui.metric(ctx,"font_small"),variant="field",disabled=c.operation!=.Idle}).clicked {
        c.operation=.List
        if c.error!="" {c.loaded={};return}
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
                    {shortcut=r.settled?"Settled":(r.working?"Working":"Active"),
                     disabled=c.operation!=.Idle}) && c.selected!=i+1 {
                    external_select(m,i+1)
                    c.operation=.Show
                }
            }
        }
        if ui.menu_item(ctx,ui.id(ctx,"settled"),c.show_settled?"Hide settled":"Show settled",{}) {
            c.show_settled=!c.show_settled
        }
    }
    if c.operation!=.Idle {ui.redraw_at(ctx,ctx.time+0.1)}
}
