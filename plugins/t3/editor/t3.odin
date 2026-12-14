package t3_editor

import "base:runtime"
import "core:encoding/json"
import "core:strings"
import "mirai:editor"
import "mirai:platform"
import "mirai:std/base"
import "mirai:std/subprocess"

@(private)
t3_list :: proc(m:^editor.Ai,value:json.Value) -> bool {
    items,ok:=value.(json.Array)
    if !ok {return false}
    c:=&m.external
    old:editor.External_Row
    if row:=editor.external_row(c);row!=nil {old=row^}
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
            base.text_set(row.title[:],editor.ai_utf8_cut(title,len(row.title)-1))
            base.text_set(row.updated[:],updated)
            c.count+=1
            if !done && (latest==0 || updated>base.text_get(c.rows[latest-1].updated[:])) {latest=c.count}
            if id==base.text_get(old.id[:]) && (!done || old.settled) {selected=c.count}
            if c.count==len(c.rows) {break}
        }
        if c.count==len(c.rows) {break}
    }
    if selected==0 {
        editor.external_select(m,latest)
    } else {c.selected=selected}
    return true
}

@(private)
t3_show :: proc(m:^editor.Ai,value:json.Value) -> bool {
    c:=&m.external
    row:=editor.external_row(c)
    obj,ok:=value.(json.Object)
    if !ok || row==nil {return false}
    thread,valid:=obj["thread"].(json.Object)
    messages,found:=obj["messages"].(json.Array)
    if !valid || !found {return false}
    id,_:=thread["threadId"].(json.String)
    settled,_:=thread["settled"].(json.Boolean)
    if id!=base.text_get(row.id[:]) {return false}
    if settled && !row.settled {row.settled=true;editor.external_select(m,0);return true}
    t:=&c.task.transcript
    t^={}
    for item in messages {
        message,is_message:=item.(json.Object)
        if !is_message {continue}
        role,_:=message["role"].(json.String)
        text,_:=message["text"].(json.String)
        if text=="" {continue}
        switch role {
        case "user": editor.ai_transcript_add(t,text,.Prompt)
        case "assistant": editor.ai_transcript_add(t,text,.Output)
        }
    }
    c.loaded=row.updated
    return true
}

@(storage,free="t3_free")
Transport :: struct {
    allocator:runtime.Allocator,
    process:subprocess.Process,
    deadline:f64,
    output:[]u8,
    used,sent:int,
}

t3_free :: proc(x:^Transport) {
    subprocess.release(&x.process)
    if x.output!=nil {delete(x.output,x.allocator)}
    x^={}
}

@(private)
t3_begin :: proc(s:^editor.Session,x:^Transport,op:editor.External_Operation) {
    c:=&s.ai.external
    path,found:=editor.ai_executable_find("t3")
    if !found {c.error="T3 CLI unavailable";return}
    command:=[]string{path,"thread","list","--project",s.project_root,"--json"}
    if op!=.List {
        row:=editor.external_row(c)
        if row==nil {return}
        id:=base.text_get(row.id[:])
        if op==.Send {command={path,"thread","send",id,"-","--json"}}
        else {command={path,"thread","show",id,"--messages","4","--json"}}
    }
    p,err:=subprocess.start({command=command,working_dir=s.project_root},pipes=.Separate)
    if err!=nil {c.error="Could not start T3";return}
    x.process,c.operation,x.deadline=p,op,platform.clock_seconds()+20
    x.used,x.sent,c.error=0,0,""
    if op!=.Send {subprocess.stdin_close(&x.process)}
    if x.output==nil {
        output,failure:=make([]u8,2<<20,s.app.allocator)
        if failure!=nil {t3_free(x);c.operation=.Idle;c.error="Not enough memory";return}
        x.output=output
    }
}

@(step="input",after="editor_begin")
t3_poll :: proc(s:^editor.Session,x:^Transport) {
    m:=s.ai
    if m==nil || m.closing || !s.has_project || s.app==nil || s.app.platform==nil {return}
    c:=&m.external
    c.label,c.brand,c.placeholder,c.accent="T3","T3 Code","Message T3...",{77,156,255,255}
    if c.operation!=.Send && (!c.active || !m.chat_open) {c.operation=.Idle}
    op:=c.operation
    if op==.Idle {
        if x.process.pid!=0 {subprocess.release(&x.process)}
        return
    }
    defer if op==.Send && c.operation!=.Send {
        delete(c.request,s.app.allocator)
        c.request=""
    }
    if x.process.pid==0 {
        c.operation=.Idle
        window:=platform.input_frame(s.app.platform).window
        if op!=.Send && (!window.focused || window.minimized) {return}
        x.allocator=s.app.allocator
        t3_begin(s,x,op)
        return
    }
    if x.sent<len(c.request) {
        x.sent+=subprocess.write(&x.process,transmute([]u8)c.request[x.sent:])
        if x.sent==len(c.request) {subprocess.stdin_close(&x.process)}
    }
    discard:[4096]u8
    _,_=subprocess.read(&x.process,.Stderr,discard[:])
    n,_:=subprocess.read(&x.process,.Stdout,x.output[x.used:])
    x.used+=n
    state,err:=subprocess.wait(&x.process,0)
    if err==.Timeout && platform.clock_seconds()<x.deadline && x.used<len(x.output) {return}
    if state.exited {
        n,_=subprocess.read(&x.process,.Stdout,x.output[x.used:])
        x.used+=n
    }
    subprocess.release(&x.process)
    c.operation=.Idle
    if op==.Send {
        if err!=nil || state.exit_code!=0 || x.sent!=len(c.request) {
            c.loaded={}
            c.error="Check T3 before retrying"
            editor.notify(s,"Send unconfirmed. Check the thread before retrying.")
            return
        }
        m.draft={}
        m.focus,m.stick=true,true
        c.operation=.Show
        return
    }
    if err!=nil || state.exit_code!=0 || x.used==len(x.output) {
        c.error="T3 unavailable for this project"
        return
    }
    data,bad:=json.parse_string(string(x.output[:x.used]),allocator=context.temp_allocator)
    if bad!=nil || !(t3_list(m,data) if op==.List else t3_show(m,data)) {
        c.error="Invalid T3 response"
        return
    }
    row:=editor.external_row(c)
    if op==.List && row!=nil && (c.loaded=={} || row.updated!=c.loaded) {c.operation=.Show}
}
