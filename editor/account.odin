package editor

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"
import "mirai:cook/build"
import "mirai:editor/api"
import vcs "mirai:kai"
import "mirai:kai/remote"
import "mirai:platform"
import "mirai:ui"
import sdl "vendor:sdl3"

ACCOUNT_LOSS :: "Losing all approved devices and recovery codes loses your account and handle."

Account_View :: struct {
    task,view,reply,codes,match,catalog:^Account_Task,
    catalog_problem:string,
    visible,refresh,custom,edit_name:bool,
    section,mode:int,
    handle,friend:[vcs.HANDLE_MAX+1]u8,
    handle_len,friend_len:int,
    recover:[32]u8,
    recover_len:int,
    code:[8]u8,
    code_len:int,
    approving:[32]u8,
    pair_code:[8]u8,
    pair_expires:i64,
    revoking:[64]u8,
    scroll:f32,
    checked:time.Tick,
}

Account_Labels :: struct {
    title,tab:string,
    friends:[]string,
    matches:[]Kai_Line,
}

// Form row text once per snapshot, including the sender lookup for each invitation.
account_labels :: proc(q:^Account_Task) {
    a:=context.temp_allocator
    r:=&q.labels
    r.title=fmt.tprintf("%s  @%s",q.me.display_name,q.me.handle)
    r.tab="Friends"
    if n:=len(q.invites.invites);n>0 {r.tab=fmt.tprintf("Friends (%d)",n)}
    friends,fe:=make([]string,len(q.friends.friends),a)
    matches,me:=make([]Kai_Line,len(q.invites.invites),a)
    if fe!=nil || me!=nil {q.error=.Out_Of_Memory;q.me={};return}
    for f,i in q.friends.friends {
        friends[i]=fmt.tprintf("@%s · %s · %v%s",f.handle,f.display_name,f.status,
                               f.online?" · Online":"")
    }
    for x,i in q.invites.invites {
        who:=x.from_user
        for f in q.friends.friends {
            if f.user_id==x.from_user {who=fmt.tprintf("@%s",f.handle);break}
        }
        matches[i].name=fmt.tprintf("MATCH FROM %s",who)
        matches[i].rest=fmt.tprintf("Game %s · match %s · direct peers see your network address",
                                    x.game_id[:8],x.match_id[:8])
    }
    r.friends,r.matches=friends,matches
}

account_server :: proc(t:^Kai_Team) -> string {
    return kai_typed(t.fields.server[:],t.fields.server_length)
}

account_codes_confirm :: proc(a:^Account_View) {
    remote.account_codes_saved(&a.codes.registration)
    account_task_free(a.codes)
    a.codes=nil
    a.refresh=true
}

account_poll :: proc(s:^Session,t:^Kai_Team) {
    a:=&t.account
    if a.reply!=nil {account_task_free(a.reply);a.reply=nil}
    shown:=t.status==.Open && s.projects!=nil && s.projects.shown &&
           (s.projects.view==.Team || s.projects.view==.Multiplayer)
    if shown && !a.visible {a.refresh=true}
    a.visible=shown
    if q:=a.task;q!=nil {
        if !sync.atomic_load(&q.done) {return}
        if q.ticket!=0 {
            st:=api_state(s)
            if st!=nil && api.kept_waits(&st.server,q.ticket) {return}
            account_task_free(q)
            a.task=nil
            return
        }
        a.task=nil
        editor_ui_wake(s)
        switch {
        case q.method=="explore.list":
            account_task_free(a.catalog)
            a.catalog=q
        case q.method=="explore.more":
            if !explore_append_page(a.catalog,q) {account_task_free(q)}
        case game_transfer_active(q) && sync.atomic_load(&q.cancel):
            notify(s,"Download cancelled")
            account_task_free(q)
        case q.method=="explore.play" || q.method=="explore.uninstall":
            removing:=q.method=="explore.uninstall"
            if a.catalog!=nil && (q.why=="" || removing) {
                for &row,i in a.catalog.games {
                    if row.params.game_id==q.params.game_id &&
                       row.params.release_id==q.params.release_id {
                        if q.why!="" {explore_installed(&row,build.release_default_root())}
                        else if removing && row.params.release_id=="" {
                            ordered_remove(&a.catalog.games,i)
                            break
                        } else {row.installed,row.has_copies=!removing,!removing}
                    }
                }
            }
            notify(s,q.why!=""?q.why:removing?"Game uninstalled":"Opening game")
            account_task_free(q)
        case q.method=="match.inspect" || q.method=="match.play":
            account_task_free(a.match)
            a.match=q
            if q.method=="match.play" && q.why=="" {notify(s,"Opening game")}
        case q.registration.confirmation_required:
            a.codes=q
        case q.method=="account.me" || q.method=="account.pair" && q.error==.None:
            account_task_free(a.view)
            a.view=q
            if q.method=="account.pair" {
                copy(a.pair_code[:],q.pair.short_code)
                a.pair_expires=q.pair.expires_at
            }
            if q.me.user_id!="" {
                a.pair_code,a.pair_expires={},0
                if len(q.me.pending)>0 && a.approving=={} {
                    copy(a.approving[:],q.me.pending[0].request_id)
                }
            }
            if q.me.user_id!="" && t.team.name=="" {
                for d in q.me.devices {
                    if d.current {
                        if remote.team_profile_set(&t.team,q.me.display_name,d.device_name)==.None {
                            t.reread=true
                        }
                        break
                    }
                }
            }
        case:
            if q.error!=.None {notify(s,q.why)}
            else if q.method=="friends.invite" {notify(s,"Invitation sent")}
            a.refresh=true
            account_task_free(q)
        }
    }
    if !shown || a.codes!=nil {return}
    server:=account_server(t)
    if a.view!=nil && a.view.params.server!=server {
        account_task_free(a.view)
        a.view=nil
        a.pair_code,a.pair_expires={},0
        a.approving,a.revoking={},{}
    }
    if a.pair_expires>time.to_unix_seconds(time.now()) && time.tick_since(a.checked)>5*time.Second {
        a.refresh=true
    }
    if a.view!=nil && a.view.me.user_id!="" && time.tick_since(a.checked)>30*time.Second {
        a.refresh=true
    }
    if a.refresh {
        if _,_,ok:=vcs.server_parse(server);!ok {return}
        a.refresh=false
        a.checked=time.tick_now()
        if why:=account_start(t,"account.me",{server=server},0);why!="" {notify(s,why)}
    }
}

account_codes_build :: proc(s:^Session,a:^Account_View) {
    ctx:=s.gui.ctx
    // Never reuse the frame showing the codes for an API capture or simulated input.
    editor_ui_wake(s)
    if st:=api_state(s);st!=nil && (st.stepping || st.in_call>0) {return}
    if ui.modal(ctx,ui.id(ctx,"account_codes"),{width=430,gap=8,scroll=&a.scroll}) {
        kai_head(ctx,"SAVE YOUR RECOVERY CODES",-1)
        kai_line(ctx,ACCOUNT_LOSS,"danger")
        kai_line(ctx,"Each code works once. Store these privately. You cannot see them again.")
        for code in a.codes.registration.recovery_codes {
            ui.label(ctx,code,ui.metric(ctx,"font"),ui.tone(ctx,"text"))
        }
        if kai_action(ctx,"account_codes_saved","I saved these recovery codes","accent","") {
            account_codes_confirm(a)
        }
    }
}

account_build :: proc(s:^Session) {
    t:=s.kai.team
    a:=&t.account
    ctx:=s.gui.ctx
    f:=&t.fields
    if t.view.default_server=="" || a.custom {
        kai_field(ctx,"account_server",f.server[:],&f.server_length,"Server (host:port#key)")
    }
    v:=a.view
    if v!=nil && v.params.server!=account_server(t) {v=nil}
    if a.codes!=nil {
        kai_line(ctx,"Save and confirm your recovery codes.")
        return
    }
    if a.task!=nil && v==nil {
        kai_line(ctx,"Connecting...")
        return
    }
    if v==nil || v.me.user_id=="" {
        kai_head(ctx,"ACCOUNT",-1)
        if v!=nil && v.error!=.None && v.error!=.Unauthorized {kai_line(ctx,v.why,"danger")}
        if account_server(t)=="" {return}
        if left:=a.pair_expires-time.to_unix_seconds(time.now());left>0 {
            kai_line(ctx,fmt.tprintf("Compare %s on an approved device · expires in %ds",
                                    string(a.pair_code[:]),left),"text")
        }
        modes:=[]string{"Register","Pair","Recover","Refresh"}
        if i:=kai_buttons(s,"account_mode",modes,active=a.mode);i>=0 {
            if i==3 {a.refresh=true} else {a.mode=i}
        }
        kai_field(ctx,"account_handle",a.handle[:],&a.handle_len,"@handle")
        if a.mode==0 {
            kai_field(ctx,"account_name",f.name[:],&f.name_length,"Display name")
        }
        kai_field(ctx,"account_device",f.device[:],&f.device_length,"Device name")
        if a.mode==0 {kai_line(ctx,ACCOUNT_LOSS,"danger")}
        if a.mode==2 {
            kai_field(ctx,"account_recover",a.recover[:],&a.recover_len,
                      "Recovery code",password=true)
        }
        handle:=kai_typed(a.handle[:],a.handle_len)
        device:=kai_typed(f.device[:],f.device_length)
        name:=kai_typed(f.name[:],f.name_length)
        labels:=[3]string{"Create account","Request pairing","Use recovery code"}
        why:=""
        if handle=="" || device=="" || a.mode==0 && name=="" || a.mode==2 && a.recover_len!=32 {
            why="Complete the account fields"
        }
        if kai_action(ctx,"account_submit",labels[a.mode],"accent",why) {
            common:=fmt.tprintf(`"handle":%s,"device":%s`,kai_quote(handle),kai_quote(device))
            switch a.mode {
            case 0: kai_ask(s,"account.register",`{{%s,"display_name":%s}}`,common,kai_quote(name))
            case 1: kai_ask(s,"account.pair",`{{%s}}`,common)
            case 2:
                kai_ask(s,"account.recover",`{{%s,"recovery_code":%s}}`,common,
                        kai_quote(string(a.recover[:a.recover_len])))
                a.recover,a.recover_len={},0
            }
        }
        return
    }
    m:=&v.me
    kai_head(ctx,v.labels.title,-1)
    now:=time.to_unix_seconds(time.now())
    for d in m.pending {
        if d.expires_at<=now {continue}
        ui.id_push(ctx,ui.id(ctx,d.request_id))
        defer ui.id_pop(ctx)
        kai_line(ctx,fmt.tprintf("Pair %s · key %s · expires in %ds",d.device_name,
                                d.public_key[:12],d.expires_at-now),"text")
        if string(a.approving[:])!=d.request_id {
            if kai_action(ctx,"review_pair","Review device","field","") {
                copy(a.approving[:],d.request_id)
                a.code,a.code_len={},0
            }
            continue
        }
        kai_field(ctx,"pair_code",a.code[:],&a.code_len,"Code from the new device")
        if i:=kai_buttons(s,"pair_decide",{"Approve","Deny"},disabled=a.task!=nil);i>=0 {
            if i==0 && a.code_len!=8 {notify(s,"Enter the eight-digit code");continue}
            kai_ask(s,"account.approve",
                `{{"request_id":%s,"public_key":%s,"short_code":%s,"deny":%t}}`,
                kai_quote(d.request_id),kai_quote(d.public_key),
                kai_quote(string(a.code[:a.code_len])),i==1)
            a.approving,a.code,a.code_len={},{},0
        }
    }
    labels:=[3]string{"Account & devices",v.labels.tab,"Refresh"}
    if i:=kai_buttons(s,"account_tabs",labels[:],active=a.section);i>=0 {
        if i==2 {a.refresh=true} else {a.section=i}
    }
    if a.section==1 {account_friends_build(s,v,now);return}
    if st:=api_state(s);st==nil || !st.stepping && st.in_call==0 {
        if kai_action(ctx,"billing_code","Copy Kai Pro code","field","") {
            _,key,ok:=vcs.server_parse(v.params.server)
            buf:[vcs.BILLING_CODE_SIZE]u8
            if ok && platform.clipboard_set(s.app.platform,
               vcs.billing_code(&t.team.identity,key,time.now(),&buf)) {
                notify(s,"Paste only on your Kai site. This billing code expires in 2 minutes.")
            } else {notify(s,"Could not copy a Kai Pro code")}
        }
    }
    if a.edit_name {
        kai_field(ctx,"account_display",f.name[:],&f.name_length,"Display name")
        if i:=kai_buttons(s,"account_save",{"Save name","Cancel"});i>=0 {
            if i==0 {
                kai_ask(s,"account.profile",`{{"display_name":%s}}`,
                        kai_quote(kai_typed(f.name[:],f.name_length)))
            }
            a.edit_name=false
        }
    } else if kai_action(ctx,"account_edit","Edit display name","ghost","") {
        f.name_length=copy(f.name[:],m.display_name)
        a.edit_name=true
    }
    active:=0
    for d in m.devices {if d.revoked_at==0 {active+=1}}
    kai_head(ctx,"DEVICES",active)
    for d in m.devices {
        ui.id_push(ctx,ui.id(ctx,d.public_key))
        defer ui.id_pop(ctx)
        what:=d.current?"This device":d.revoked_at!=0?"Revoked":"Approved"
        if ui.box(ctx,{width=ui.GROW,height=ui.fixed(30),gap=6,align_y=.Center}) {
            kai_row_names(ctx,d.device_name,what,ui.tone(ctx,"text"))
            if d.revoked_at==0 && ui.button(ctx,ui.id(ctx,"revoke"),{label="Revoke",
               variant="ghost",height=26,tip=d.public_key}).clicked {
                copy(a.revoking[:],d.public_key)
            }
        }
        if d.revoked_at!=0 || string(a.revoking[:])!=d.public_key {continue}
        if active==1 {kai_line(ctx,"Last active device. "+ACCOUNT_LOSS,"danger")}
        if i:=kai_buttons(s,"revoke_confirm",{"Confirm revoke","Cancel"});i>=0 {
            if i==0 {
                kai_ask(s,"account.revoke",`{{"public_key":%s,"force":%t}}`,
                        kai_quote(d.public_key),active==1)
            }
            a.revoking={}
        }
    }
}

account_match_url :: proc(server,token:string) -> string {
    address,_,valid:=vcs.server_parse(server)
    bytes:[32]u8
    if !valid || !vcs.hex_parse(token,bytes[:]) {return ""}
    port:=strings.last_index_byte(address,':')
    if port<=0 {return ""}
    host:=address[:port]
    for c in host {
        if !(c>='a' && c<='z' || c>='A' && c<='Z' || c>='0' && c<='9' ||
             c=='.' || c=='-' || c=='[' || c==']' || c==':') {return ""}
    }
    return fmt.tprintf("https://%s/play/%s",host,token)
}

account_friends_build :: proc(s:^Session,v:^Account_Task,now:i64) {
    ctx:=s.gui.ctx
    a:=&s.kai.team.account
    kai_line(ctx,"Team invites grant project rights. Friends and match invites never do.")
    presence:=v.me.presence_opt_in
    if kai_action(ctx,"presence",presence?"Hide online status":"Show online status to friends",
                  "field","") {
        kai_ask(s,"account.profile",`{{"presence":%s}}`,kai_quote(presence?"off":"on"))
    }
    kai_field(ctx,"friend_handle",a.friend[:],&a.friend_len,"@handle")
    if i:=kai_buttons(s,"friend_add",{"Add friend","Block"},disabled=a.friend_len==0);i>=0 {
        kai_ask(s,i==0?"friends.request":"friends.block",`{{"handle":%s}}`,
                kai_quote(kai_typed(a.friend[:],a.friend_len)))
        a.friend_len=0
    }
    account_invitations(s,v,now)
    for f,index in v.friends.friends {
        ui.id_push(ctx,ui.id(ctx,f.user_id))
        defer ui.id_pop(ctx)
        kai_line(ctx,v.labels.friends[index],"text")
        user:=f.user_id
        switch f.status {
        case .Incoming:
            switch i:=kai_buttons(s,"respond",{"Accept","Decline","Block"});i {
            case 0,1: kai_ask(s,"friends.respond",`{{"user_id":"%s","accept":%t}}`,user,i==0)
            case 2: kai_ask(s,"friends.block",`{{"user_id":"%s"}}`,user)
            }
        case .Outgoing,.Accepted:
            switch kai_buttons(s,"friend",{"Remove","Block"}) {
            case 0: kai_ask(s,"friends.remove",`{{"user_id":"%s"}}`,user)
            case 1: kai_ask(s,"friends.block",`{{"user_id":"%s"}}`,user)
            }
        case .Blocked:
            if kai_action(ctx,"unblock","Unblock","field","") {
                kai_ask(s,"friends.block",`{{"user_id":"%s","unblock":true}}`,user)
            }
        }
    }
}

account_invitations :: proc(s:^Session,v:^Account_Task,now:i64) {
    ctx:=s.gui.ctx
    for x,index in v.invites.invites {
        if x.expires_at<=now {continue}
        ui.id_push(ctx,ui.id(ctx,x.invite_id))
        defer ui.id_pop(ctx)
        kai_head(ctx,v.labels.matches[index].name,-1)
        kai_line(ctx,v.labels.matches[index].rest)
        switch kai_buttons(s,"match",{"Review and join","Copy code","Web page"}) {
        case 0: match_invitation(s,v.params.server,x,true)
        case 1: match_invitation(s,v.params.server,x,false)
        case 2:
            url:=account_match_url(v.params.server,x.invite_token)
            if url=="" || !sdl.OpenURL(strings.clone_to_cstring(url,context.temp_allocator)) {
                notify(s,"Could not open the match page. Copy the code and join in game.")
            }
        }
    }
}
