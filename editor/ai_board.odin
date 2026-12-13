package editor

import "core:fmt"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import "mirai:core"
import "mirai:editor/history"
import "mirai:project"
import "mirai:std/base"
import "mirai:std/serial"
import "mirai:ui"

// One explicitly edited excerpt per participant. It lives with their peer
// and never enters another editor's chat history or automatic model context.
Chat_Excerpt :: struct {
    text:[4096]u8,
    length:int,
}

@(private)
chat_excerpt :: proc(task:^Ai_Task,all:bool) -> (out:Chat_Excerpt) {
    if task==nil {return}
    t:=&task.transcript
    view,_:=ai_thread_view(task)
    shown:=view.shown[:t.count]
    start:=0
    if !all {
        for i:=t.count-1;i>=0;i-=1 {
            if t.lines[i].kind==.Prompt && !ai_line_continues(t,i,shown[:]) {start=i;break}
        }
    }
    for i in start..<t.count {
        kind:=t.lines[i].kind
        if !shown[i] || (kind!=.Output && kind!=.Prompt) || ai_line_continues(t,i,shown[:]) {continue}
        line:=ai_message_text(t,i,shown[:])
        part:=fmt.tprintf("%s%s%s",out.length==0?"":"\n\n",kind==.Prompt?"You: ":"Agent: ",line)
        room:=len(out.text)-1-out.length
        if len(part)>room {return {}}
        out.length+=copy(out.text[out.length:],part)
    }
    return
}

@(private)
chat_share_bytes :: proc(who:u8,excerpt:^Chat_Excerpt) -> []u8 {
    w:serial.Writer
    collab_begin(&w,.Excerpt,excerpt.length+12)
    serial.write_scalar(&w,who)
    serial.write_string(&w,string(excerpt.text[:excerpt.length]))
    return serial.writer_bytes(&w)
}

@(private)
chat_share_receive :: proc(st:^Collab_State,from:int,r:^serial.Reader) {
    who:=int(serial.read_u8(r))
    text:=serial.read_string(r)
    if r.failed || serial.reader_remaining(r)!=0 || who>=COLLAB_PEERS || !utf8.valid_string(text) || strings.contains(text,"\x00") {return}
    if st.role==.Host && (from<=0 || who!=from || !collab_writes(&st.peers[from])) {return}
    if st.role==.Guest && from!=-1 {return}
    peer:=&st.peers[who]
    if !peer.used || len(text)>=len(peer.excerpt.text) {return}
    peer.excerpt.length=copy(peer.excerpt.text[:],text)
    if st.role==.Host {collab_broadcast(st,r.data)}
}

@(private)
chat_share_build :: proc(s:^Session,st:^Collab_State,width:f32) {
    ctx:=s.gui.ctx
    board:=&s.ai.board
    if st==nil || st.phase!=.Joined {
        ui.menu_header(ctx,"Join Live Collaboration to share a conversation")
        return
    }
    if st.role==.Host || st.role_in_repo>=.Writer {
        task:=ai_task_find(s.ai,s.ai.selected)
        if s.ai.t3.active {task=&s.ai.t3.task}
        if ui.box(ctx,{width=ui.GROW,height=ui.fixed(26),align_y=.Center,gap=6}) {
            ui.label(ctx,"Private draft",ui.metric(ctx,"font"),ui.tone(ctx,"text"))
            ui.spacer(ctx)
            for label,i in ([2]string{"Last turn",s.ai.t3.active?"Loaded chat":"Whole chat"}) {
                if ui.button(ctx,ui.id(ctx,"extract",i+1),{label=label,variant="field",height=24,disabled=task==nil}).clicked {
                    preview:=chat_excerpt(task,i==1)
                    if preview.length==0 {notify(s,"No complete excerpt fits. Choose a shorter turn or type a summary.")}
                    else {board.preview=preview;ctx.edit={}}
                }
            }
        }
        p:=&board.preview
        ui.text_field(ctx,ui.id(ctx,"excerpt"),p.text[:len(p.text)-1],&p.length,{live=true,multiline=true,enter_inserts=true,keep_caret=true,height=112,placeholder="Summarize a task or choose a chat excerpt..."})
        if ui.box(ctx,{width=ui.GROW,height=ui.fixed(30),align_y=.Center,gap=6}) {
            ui.label(ctx,"Visible to this session only",ui.metric(ctx,"font_small"),ui.tone(ctx,"text_muted"))
            ui.spacer(ctx)
            mine:=&st.peers[st.self].excerpt
            if mine.length>0 && ui.button(ctx,ui.id(ctx,"unshare"),{label="Unshare"}).clicked {collab_broadcast(st,chat_share_bytes(st.self,&Chat_Excerpt{}));mine^={}}
            if ui.button(ctx,ui.id(ctx,"share_now"),{label=mine.length>0?"Replace":"Share",variant="send",disabled=strings.trim_space(string(p.text[:p.length]))==""}).clicked {
                collab_broadcast(st,chat_share_bytes(st.self,p))
                mine^=p^
            }
        }
    }
    if ui.scroll_area(ctx,ui.id(ctx,"shared_turns"),&board.scroll,{height=ui.FIT,max_height=min(ctx.size.y*0.35,310),gap=8}) {
        for &peer,i in st.peers {
            if !peer.used || peer.excerpt.length==0 {continue}
            text:=string(peer.excerpt.text[:peer.excerpt.length])
            if ui.box(ctx,{width=ui.fixed(width-36),height=ui.FIT,direction=.Column,gap=6,padding=ui.padding_all(10),fill=ui.tone(ctx,"well"),radius=ui.metric(ctx,"radius_panel")}) {
                ui.label(ctx,collab_peer_name(s,i),ui.metric(ctx,"font_small"),ui.tone(ctx,"chat_send"))
                ui.text(ctx,text,ui.prose(ctx,ui.metric(ctx,"chat_size"),ui.tone(ctx,"chat_copy"),ui.FONT_BOOK),ui.GROW)
            }
        }
    }
}

Design_Card :: struct {
    text:[256]u8 `mirai:"text"`,
    entity:u64,
    x,y:u16, // thousandths of the room for the card
}

Design_Board :: struct {cards:[16]Design_Card}

Ai_Board :: struct {
    design:Design_Board,
    loaded,blocked:bool,
    fingerprint:u64,
    preview:Chat_Excerpt,
    scroll:[2]f32,
    tab,selected,length,pending:int,
    request:Design_Card,
    draft:Design_Card,
    original:Design_Card,
    grab:[2]f32,
}

@(private)
design_path :: proc(s:^Session) -> string {
    return project.path(s.project_root,"design.mirai",allocator=context.temp_allocator)
}

@(private)
design_load :: proc(s:^Session,st:^Collab_State) -> ^Ai_Board {
    if s==nil || s.ai==nil || s.project_root=="" {return nil}
    b:=&s.ai.board
    if st!=nil && st.role==.Guest || b.loaded {return b}
    b.loaded=true
    path:=design_path(s)
    if !os.exists(path) {return b}
    text,err:=os.read_entire_file(path,context.temp_allocator)
    loaded:Design_Board
    b.blocked=err!=nil || serial.text_decode(string(text),&loaded,context.temp_allocator)!=""
    if !b.blocked {
        for &c in loaded.cards {if c.x>1000 || c.y>1000 {b.blocked=true;return b}}
        b.design=loaded
        b.fingerprint=base.hash64(text)
    }
    return b
}

@(private)
design_bytes :: proc(i:int,before,after:^Design_Card) -> []u8 {
    w:serial.Writer
    collab_begin(&w,.Design,544)
    serial.write_scalar(&w,u8(i))
    for c in ([2]^Design_Card{before,after}) {
        serial.write_string(&w,base.text_get(c.text[:]))
        serial.write_scalar(&w,c.entity)
        serial.write_scalar(&w,c.x)
        serial.write_scalar(&w,c.y)
    }
    return serial.writer_bytes(&w)
}

@(private)
design_put :: proc(s:^Session,st:^Collab_State,b:^Ai_Board,i:int,before,after:Design_Card) -> string {
    if b.blocked || b.design.cards[i]!=before {return "This card changed. Select it again."}
    if st!=nil && st.phase!=.Joined {return "Wait for the session to connect"}
    before,after:=before,after
    data:=design_bytes(i,&before,&after)
    if st!=nil && st.role==.Guest {
        if st.role_in_repo<.Writer {return "Only writers can change the board"}
        if b.pending!=0 {return "Wait for the host to save your change"}
        b.pending,b.request=i+1,after
        collab_broadcast(st,data)
        return ""
    }
    path:=design_path(s)
    if os.exists(path) {
        text,err:=os.read_entire_file(path,context.temp_allocator)
        if err!=nil || base.hash64(text)!=b.fingerprint {return "The board changed on disk. Reopen the project."}
    } else if b.fingerprint!=0 {return "The board was removed on disk"}
    next:=b.design
    next.cards[i]=after
    text,ok:=serial.text_encode(next,.Pretty,context.temp_allocator)
    if !ok || serial.file_write_atomic(path,text)!=.None {return "Could not save design.mirai"}
    b.design,b.fingerprint=next,base.hash64(text)
    if st!=nil {collab_broadcast(st,data)}
    return ""
}

@(private)
design_sync :: proc(s:^Session,st:^Collab_State,from:int) {
    peer:=&st.peers[from]
    for &other,i in st.peers {
        if other.used && other.excerpt.length>0 {collab_queue(peer,chat_share_bytes(u8(i),&other.excerpt))}
    }
    if b:=design_load(s,st);b!=nil {
        for &c,i in b.design.cards {
            if c.text[0]!=0 {collab_queue(peer,design_bytes(i,&Design_Card{},&c))}
        }
    }
}

@(private)
design_receive :: proc(s:^Session,st:^Collab_State,from:int,r:^serial.Reader) {
    if st.role==.Host && (from<=0 || from>=COLLAB_PEERS || !collab_writes(&st.peers[from])) {return}
    if st.role==.Guest && from!=-1 {return}
    i:=int(serial.read_u8(r))
    before,after:Design_Card
    for c in ([2]^Design_Card{&before,&after}) {
        text:=serial.read_string(r)
        if len(text)>=len(c.text) || !utf8.valid_string(text) || strings.contains(text,"\x00") {return}
        base.text_set(c.text[:],text)
        c.entity,c.x,c.y=serial.read_u64(r),serial.read_u16(r),serial.read_u16(r)
        if c.x>1000 || c.y>1000 || text=="" && c^!={} {return}
    }
    if r.failed || serial.reader_remaining(r)!=0 {return}
    b:=design_load(s,st)
    if b==nil || i>=len(b.design.cards) {return}
    if st.role==.Guest {
        if b.pending==i+1 {
            if b.request!=after {
                b.draft,b.original,b.selected,b.length=b.request,after,i+1,base.text_len(b.request.text[:])
                notify(s,"The host could not save this card. Check the latest board before trying again.")
            }
            b.pending=0
        }
        b.design.cards[i]=after
        return
    }
    if why:=design_put(s,st,b,i,before,after);why!="" {
        collab_queue(&st.peers[from],design_bytes(i,&after,&b.design.cards[i]))
    }
}

@(private)
ai_board_button :: proc(s:^Session) {
    ctx:=s.gui.ctx
    id,popup:=shell_id(s.gui,"ideas"),shell_id(s.gui,"ideas_popup")
    if ui.button(ctx,id,{icon=.Layers,icon_color=ui.tone(ctx,"text_muted"),icon_size=15,width=24,height=24,active=ui.popup_is_open(ctx,popup)}).clicked {
        anchor,_:=ui.widget_rect(ctx,id)
        ui.popup_open(ctx,popup,anchor)
    }
    width:=min(660,ctx.size.x-32)
    if ui.popup(ctx,popup,{width=width,padding=12,gap=10,align_right=s.ai.chat_expanded,own_keys=true}) {
        st:=collab_state(s)
        b:=design_load(s,st)
        if b==nil {ui.menu_header(ctx,"Open a project first");return}
        tabs:=[2]string{"Game design","Shared chat"}
        if picked:=ai_segments(ctx,ui.id(ctx,"mode"),tabs[:],b.tab,height=ui.fixed(30));picked>=0 {b.tab=picked}
        if b.tab==1 {chat_share_build(s,st,width);return}
        if b.blocked {ui.menu_header(ctx,"Could not read design.mirai");return}
        design_canvas(s,st,b,width-24)
    }
}

@(private)
design_canvas :: proc(s:^Session,st:^Collab_State,b:^Ai_Board,width:f32) {
    ctx:=s.gui.ctx
    height:=clamp(ctx.size.y-330,140,378)
    w:=min(186,width*0.44)
    room:=[2]f32{max(width-w-16,1),height-96}
    size:=ui.metric(ctx,"font_small")
    writable:=st==nil || st.phase==.Joined && (st.role==.Host || st.role_in_repo>=.Writer)
    empty:=-1
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(height),fill=ui.tone(ctx,"well"),radius=ui.metric(ctx,"radius_panel"),align_x=.Center,align_y=.Center}) {
        count:=0
        for &card,i in b.design.cards {
            if card.text[0]==0 {if empty<0 {empty=i};continue}
            count+=1
            id:=ui.id(ctx,"idea",i+1)
            it:=ui.interact(ctx,id)
            chosen:=b.selected==i+1
            if it.pressed && b.pending==0 {
                rect,_:=ui.widget_rect(ctx,id)
                b.grab=ctx.input.pointer-[2]f32{rect.x,rect.y}
                b.selected,b.draft,b.original,b.length=i+1,card,card,base.text_len(card.text[:])
                chosen=true
            }
            at:=&card
            if chosen {at=&b.draft}
            pos:=[2]f32{8,8}+room*[2]f32{f32(at.x),f32(at.y)}/1000
            if it.active && chosen && !it.pressed && writable {
                rect,_:=ui.widget_rect(ctx,id)
                delta:=ctx.input.pointer-b.grab-[2]f32{rect.x,rect.y}
                next:=(pos+delta-[2]f32{8,8})*1000/room
                b.draft.x,b.draft.y=u16(clamp(next.x,0,1000)),u16(clamp(next.y,0,1000))
            }
            if ui.box(ctx,{id=id,width=ui.fixed(w),height=ui.fixed(80),direction=.Column,padding=ui.padding_all(10),gap=5,fill=ui.tone(ctx,"popup"),stroke=ui.tone(ctx,chosen?"chat_send":"well_stroke"),stroke_width=1,radius=ui.metric(ctx,"radius_panel"),float={to=.Parent,offset=pos}}) {
                title:=fmt.tprintf("Idea %d",i+1)
                if at.entity!=0 {title=fmt.tprintf("Linked · %016x",at.entity)}
                ui.label(ctx,title,size,ui.tone(ctx,"chat_send"),w-20)
                body:=ui.prose(ctx,size,ui.tone(ctx,"chat_copy"),ui.FONT_BOOK)
                body.ellipsis=true
                ui.text(ctx,base.text_get(at.text[:]),body,ui.GROW,ui.GROW)
            }
        }
        if count==0 {ui.label(ctx,"Write the first idea below",size,ui.tone(ctx,"text_muted"))}
    }
    if b.selected==0 && empty>=0 {
        b.draft.x,b.draft.y=u16(empty%3*490),u16(empty/3*245%1001)
    }
    ui.text_field(ctx,ui.id(ctx,"idea_text"),b.draft.text[:255],&b.length,{live=true,keep_caret=true,placeholder="Describe a mechanic, a location or a goal...",multiline=true,height=58,read_only=!writable})
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(28),align_y=.Center,gap=5}) {
        if b.selected!=0 && ui.button(ctx,ui.id(ctx,"cancel"),{label="Cancel"}).clicked {b.selected,b.draft,b.original,b.length=0,{},{},0;return}
        if b.length>0 && ui.button(ctx,ui.id(ctx,"ask"),{label="Ask AI"}).clicked {
            link:=""
            if b.draft.entity!=0 {link=fmt.tprintf(" (entity %016x)",b.draft.entity)}
            ai_quick_insert(s,fmt.tprintf("Discuss this design%s: %s",link,string(b.draft.text[:b.length])))
            ui.popup_close(ctx)
            return
        }
        ui.spacer(ctx)
        if !writable {ui.label(ctx,"Read only",size,ui.tone(ctx,"text_muted"));return}
        e:=history.selection_active(document_selection(s))
        if ui.button(ctx,ui.id(ctx,"link"),{icon=.Link,label=b.draft.entity!=0?"Unlink":"Link selection",disabled=e==core.NONE && b.draft.entity==0}).clicked {
            if b.draft.entity!=0 {b.draft.entity=0} else {b.draft.entity=u64(api_entity_id(edited_world(s),e))}
        }
        index:=b.selected!=0?b.selected-1:empty
        remove:=b.selected!=0 && ui.button(ctx,ui.id(ctx,"delete_idea"),{icon=ui.icon_user(u8(User_Icon.Trash)),width=26}).clicked
        save:=ui.button(ctx,ui.id(ctx,"save_idea"),{label=b.selected!=0?"Save":"Add idea",variant="send",disabled=index<0 || strings.trim_space(string(b.draft.text[:b.length]))==""}).clicked
        if remove || save {
            next:=b.draft
            for &byte in next.text[b.length:] {byte=0}
            if remove {next={}}
            if why:=design_put(s,st,b,index,b.original,next);why!="" {notify(s,why)}
            else {b.selected,b.draft,b.original,b.length=0,{},{},0;ctx.edit={}}
        }
    }
}
