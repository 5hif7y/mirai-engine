package editor

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "mirai:cook/build"
import "mirai:cook/shaders"
import vcs "mirai:kai"
import "mirai:kai/remote"
import "mirai:std/subprocess"
import "mirai:ui"
import sdl "vendor:sdl3"

// Only the login result owns strings in its task arena. Follow-up jobs copy the
// one-use ticket and the selected renewal reference by value.
Team_Billing :: struct {
    org:vcs.Org_Id,
    action:enum {Login,Checkout,Cancel},
    ticket,selection:[64]u8,
    choice:vcs.Billing_Choice,
    checkout:string,
    confirm:int,
    sandbox:bool,
}

@(private)
billing_allowed :: proc(s:^Session) -> bool {
    st:=api_state(s)
    return st==nil || !st.stepping && st.in_call==0
}

@(private)
billing_start :: proc(s:^Session,org:vcs.Org_Id) {
    t:=s.kai.team
    if !billing_allowed(s) {return}
    _,server,err:=remote.team_org(&t.team,org)
    if err!=.None || server=="" {notify(s,"Cannot find the team's server");return}
    why:=account_start(t,"team.billing",{server=server},0,{org=org})
    if why!="" {notify(s,why)}
}

// Send proofs through stdin. Never place them in a URL, argv or the clipboard.
@(private)
billing_post :: proc(server,path,body:string,out:^$T) -> bool {
    url:=build.hub_url(server,"",path)
    if url=="" || body=="" || len(body)>vcs.BILLING_CODE_SIZE {return false}
    input,writer,err:=os.pipe()
    if err!=nil {return false}
    defer os.close(input)
    n,e:=os.write(writer,transmute([]u8)body)
    os.close(writer)
    if e!=nil || n!=len(body) {return false}
    a:=context.temp_allocator
    state,data,_,pe:=subprocess.exec({stdin=input,command={shaders.system_tool("curl"),"-q",
        "--silent","--fail","--globoff","--proto","=https","--max-time","20",
        "--max-filesize","1048576","-H","X-Kai-Billing: 1","--data-binary","@-",url}},a)
    return pe==nil && state.exit_code==0 && len(data)>0 && len(data)<=1048576 &&
           json.unmarshal(data,out,allocator=a)==nil
}

@(private)
billing_choose :: proc(b:^Team_Billing,login:vcs.Billing_Login) -> bool {
    ticket:[32]u8
    if !vcs.hex_parse(login.ticket,ticket[:]) || ticket=={} {return false}
    id:=org_hex(b.org)
    for choice in login.orgs {
        if choice.id!=id {continue}
        copy(b.ticket[:],login.ticket)
        b.choice,b.sandbox=choice,login.sandbox
        return true
    }
    return false
}

@(private)
billing_worker :: proc(q:^Account_Task) -> string {
    b,server:=&q.billing,q.params.server
    failed :: "Cannot manage this subscription. Check your connection and refresh."
    switch b.action {
    case .Login:
        _,key,valid:=vcs.server_parse(server)
        if !valid {return failed}
        buf:[vcs.BILLING_CODE_SIZE]u8
        code:=vcs.billing_code(&q.identity,key,time.now(),&buf)
        login:vcs.Billing_Login
        if !billing_post(server,vcs.BILLING_LOGIN,code,&login) {return failed}
        if !billing_choose(b,login) {return "Only team admins can manage this subscription."}
    case .Checkout:
        result:vcs.Billing_Checkout
        body:=fmt.tprintf("%s%s",string(b.ticket[:]),org_hex(b.org))
        if !billing_post(server,vcs.BILLING_CHECKOUT,body,&result) ||
           !vcs.checkout_url_valid(result.url) {return failed}
        b.checkout=result.url
    case .Cancel:
        result:vcs.Billing_Cancellation
        body:=fmt.tprintf("%s%s%s",string(b.ticket[:]),org_hex(b.org),string(b.selection[:]))
        if !billing_post(server,vcs.BILLING_CANCEL,body,&result) || !result.scheduled {return failed}
    }
    return ""
}

@(private)
billing_finish :: proc(s:^Session,t:^Kai_Team,q:^Account_Task) {
    a:=&t.account
    account_task_free(a.billing)
    a.billing=q
    if q.why!="" {notify(s,q.why);return}
    if q.billing.action==.Checkout {
        tab,ok:=t.screen.(Kai_Team_Org)
        if ok && tab.org==q.billing.org && tab.tab==.Billing && s.projects!=nil &&
           s.projects.shown && s.projects.view==.Team && billing_allowed(s) &&
           !sdl.OpenURL(strings.clone_to_cstring(q.billing.checkout,context.temp_allocator)) {
            q.why="Cannot open checkout. Refresh and try again."
        }
    }
}

@(private)
billing_build :: proc(s:^Session,org:vcs.Org_Id) {
    ctx,t:=s.gui.ctx,s.kai.team
    a:=&t.account
    if !billing_allowed(s) {return}
    if a.task!=nil && a.task.method=="team.billing" {kai_line(ctx,"Checking subscription...");return}
    if ui.box(ctx,{width=ui.GROW,height=ui.fixed(32),align_y=.Center}) {
        ui.label(ctx,"Kai Pro",ui.metric(ctx,"font_heading"),ui.tone(ctx,"text"),0)
        if launcher_icon_button(ctx,ui.id(ctx,"billing_refresh"),.Refresh,
           "Refresh subscription",disabled=a.task!=nil).clicked {billing_start(s,org);return}
    }
    q:=a.billing
    if q==nil || q.billing.org!=org {return}
    if q.why!="" {kai_line(ctx,q.why,"danger");return}
    b:=&q.billing
    if b.action==.Cancel {kai_line(ctx,"Renewal cancelled. Access continues until the paid period ends.");return}
    if b.action==.Checkout {kai_line(ctx,"Refresh after completing checkout in your browser.");return}
    if b.sandbox {kai_line(ctx,"Test billing environment")}
    next:=Team_Billing{org=org,ticket=b.ticket}
    if !b.choice.pro {
        if !ui.button(ctx,ui.id(ctx,"billing_checkout"),{label="Continue to checkout",
           icon=.Link,variant="accent",disabled=a.task!=nil}).clicked {return}
        next.action=.Checkout
    } else {
        if len(b.choice.renewals)==0 {kai_line(ctx,"Pro is active without a paid renewal.")}
        for r,i in b.choice.renewals {
            if r.state=="cancelled" {kai_line(ctx,"Renewal cancelled");continue}
            ref:[32]u8
            if !vcs.hex_parse(r.ref,ref[:]) {continue}
            if ui.box(ctx,{width=ui.GROW,height=ui.fixed(34),align_y=.Center,gap=6}) {
                dt,_:=time.time_to_datetime(time.unix(r.period_end,0))
                label:=fmt.tprintf("%s · %04d-%02d-%02d",r.state,dt.year,dt.month,dt.day)
                ui.label(ctx,label,ui.metric(ctx,"font"),ui.tone(ctx,"text"),0,fade=true)
                if b.confirm==i+1 {
                    if ui.button(ctx,ui.id(ctx,"keep",i),{label="Keep Pro",variant="field"}).clicked {b.confirm=0}
                    if ui.button(ctx,ui.id(ctx,"confirm_cancel",i),{label="Confirm cancellation",
                       variant="danger",disabled=a.task!=nil}).clicked {
                        next.action=.Cancel
                        copy(next.selection[:],r.ref)
                    }
                } else if ui.button(ctx,ui.id(ctx,"cancel_renewal",i),{label="Cancel renewal",
                          variant="field",disabled=a.task!=nil}).clicked {b.confirm=i+1}
            }
        }
        if next.action!=.Cancel {return}
    }
    if why:=account_start(t,"team.billing",{server=q.params.server},0,next);why!="" {notify(s,why)}
}
