package editor

import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import "mirai:cook/build"
import ka "mirai:cook/kai"
import vcs "mirai:kai"
import "mirai:kai/remote"
import wire "mirai:net"
import "mirai:platform"
import "mirai:std/base"
import "mirai:std/subprocess"
import "mirai:ui"

// A friend supplies only a token. The configured Kai server owns the endpoint and pin.
match_code :: proc(server,token:string) -> string {
    service,key,ok:=build.release_play_endpoint(server)
    if !ok {return ""}
    c:=wire.Play_Join_Code{hub_key=wire.Key(key)}
    if !base.text_set(c.service[:],service) || !vcs.hex_parse(token,c.token[:]) {return ""}
    return wire.play_code_encode(c,context.temp_allocator)
}

match_endpoint :: proc(server,text:string) -> (wire.Play_Join_Code,string) {
    code,valid:=wire.play_code_decode(text)
    if !valid {return {},"Invalid join code. Copy it from the host again."}
    service,key,ok:=build.release_play_endpoint(server)
    if !ok || code.hub_key!=wire.Key(key) || !base.text_set(code.service[:],service) {
        return {},"Code belongs to another Play service. Check the server in Team."
    }
    return code,""
}

match_resolve :: proc(server,text:string) -> (p:wire.Play_Preview,why:string) {
    code,problem:=match_endpoint(server,text)
    if problem!="" {return {},problem}
    a,b,_:=net.resolve(base.text_get(code.service[:]))
    for ep in ([2]net.Endpoint{a,b}) {
        if ep.address==nil {continue}
        c:wire.Play_Conn
        if !wire.play_dial(&c,wire.address_from_endpoint(ep),code.hub_key) {continue}
        defer wire.play_close(&c)
        req:=wire.Play_Frame{msg=.Inspect,invite_token=code.token}
        reply:wire.Play_Frame
        if !wire.play_send(&c,&req) || !wire.play_recv(&c,&reply) || reply.msg!=.Inspect {
            continue
        }
        if reply.status!=.Ok {return {},wire.play_problem(reply.status)}
        return reply.preview,""
    }
    return {},wire.play_problem(.Failed)
}

// A code never appears in the process list or on disk.
match_launch :: proc(game:build.Release_Install,text:string) -> string {
    input,output,e:=os.pipe()
    if e!=nil {return "Cannot open a private pipe to the game."}
    defer os.close(input)
    n,we:=os.write_string(output,text)
    os.close(output)
    if we!=nil || n!=len(text) {return "Cannot send the code to the game."}
    _,err:=subprocess.detached({command={game.exe,"--saves-dir",game.saves_dir,
        "--game-id",game.game_id,"--release-id",game.release_id,"--match-stdin"},
        working_dir=game.installed_dir,stdin=input})
    if err!=nil {return fmt.tprintf("Cannot start game (%v)",err)}
    return ""
}

match_worker :: proc(q:^Account_Task,l:^remote.Session) -> string {
    p:=&q.params
    preview,why:=match_resolve(p.server,p.invite_token)
    if why!="" {return why}
    game,release:=vcs.Game_Id(preview.game_id),vcs.Release_Id(preview.release_id)
    if p.game_id!="" && (p.game_id!=ka.hex(game[:]) || p.release_id!=ka.hex(release[:]) ||
                         p.match_id!=ka.hex(preview.match_id[:])) {
        return "Invitation does not match this game or version."
    }
    p.game_id,p.release_id,p.match_id=ka.hex(game[:]),ka.hex(release[:]),ka.hex(preview.match_id[:])
    m,e:=remote.release_get(l,game,release)
    if e!=.None {return vcs.error_text(e)}
    if m.visibility!=.Public {return "This build is private."}
    for &item in m.artifacts[:m.artifact_count] {
        if item.target!=build.release_target() {continue}
        q.match_title=fmt.tprintf("%s   ·   %.1f MB",base.text_get(item.entry[:]),f64(item.size)/1e6)
        q.match_details=fmt.tprintf("Version %s   ·   Publisher %s",
                                    p.release_id,ka.hex(m.publisher[:]))
        if q.method=="match.inspect" {return ""}
        installed,problem:=build.release_install(l,&m,"",&q.transfer)
        if problem!="" {return problem}
        if sync.atomic_load(&q.cancel) {return "Cancelled"}
        problem=match_launch(installed,p.invite_token)
        if problem=="" {match_cover(p^)}
        return problem
    }
    return fmt.tprintf("This version has no build for %v.",build.release_target())
}

match_start :: proc(s:^Session,method:string,p:Api_Account_Params) {
    t:=s.kai.team
    if why:=account_start(t,method,p,0);why!="" {notify(s,why);return}
    if method=="match.inspect" {
        account_task_free(t.account.match)
        t.account.match=nil
    }
}

match_invitation :: proc(s:^Session,server:string,x:Api_Match_Invite,join:bool) {
    code:=match_code(server,x.invite_token)
    if code=="" {notify(s,"Invalid invitation");return}
    if !join {
        if !platform.clipboard_set(s.app.platform,code) {notify(s,"Cannot copy code")}
        else {notify(s,"Join code copied")}
        return
    }
    projects_view_set(s,.Multiplayer)
    match_start(s,"match.inspect",{server=server,game_id=x.game_id,release_id=x.release_id,
                                  match_id=x.match_id,invite_token=code})
}

projects_matches :: proc(s:^Session) {
    ctx:=s.gui.ctx
    if s.kai==nil || s.kai.team==nil || s.kai.team.status==.Closed {
        kai_line(ctx,"Open Team to configure Kai.")
        return
    }
    t:=s.kai.team
    a:=&t.account
    if ui.scroll_area(ctx,ui.id(ctx,"matches"),&s.projects.scroll,
       {width=ui.GROW,height=ui.GROW,direction=.Column,gap=8}) {
        match_list(s,t,a)
    }
}

@(private)
match_list :: proc(s:^Session,t:^Kai_Team,a:^Account_View) {
    ctx:=s.gui.ctx
    server:=account_server(t)
    kai_head(ctx,"MULTIPLAYER",-1)
    if server=="" {kai_line(ctx,"Set your server in Team to open an invitation.");return}
    busy:=a.task!=nil
    if i:=kai_buttons(s,"matches_action",{"Paste join code","Refresh invitations"},
                      accent=0,disabled=busy);i>=0 {
        if i==1 {a.refresh=true}
        else {
            text,ok:=platform.clipboard_get(s.app.platform)
            text=strings.trim_space(text)
            if !ok || len(text)==0 || len(text)>427 {notify(s,"Copy a join code first");return}
            match_start(s,"match.inspect",{server=server,invite_token=text})
        }
    }
    if busy && !game_transfer_active(a.task) {kai_line(ctx,"Checking Play...")}
    v:=a.view
    if v!=nil && v.params.server!=server {v=nil}
    if q:=a.match;q!=nil && q.params.server==server {
        if q.why!="" {kai_line(ctx,q.why,"danger")}
        else {
            kai_line(ctx,q.match_title,"text")
            kai_line(ctx,q.match_details)
            kai_line(ctx,"Only run games from publishers you trust. "+
                         "Direct peers see your network address.")
            if kai_buttons(s,"match_open",{"Install and join"},accent=0,disabled=busy)==0 {
                match_start(s,"match.play",q.params)
            }
            if v!=nil {
                for f in v.friends.friends {
                    if f.status!=.Accepted {continue}
                    ui.id_push(ctx,ui.id(ctx,f.user_id))
                    defer ui.id_pop(ctx)
                    if kai_buttons(s,"send", {fmt.tprintf("Invite @%s",f.handle)},disabled=busy)==0 {
                        p:=q.params
                        code,_:=wire.play_code_decode(p.invite_token)
                        p.user_id,p.invite_token=f.user_id,ka.hex(code.token[:])
                        match_start(s,"friends.invite",p)
                    }
                }
            }
        }
    } else {kai_line(ctx,"In a published game, press F8 to create a match and copy its code.")}
    if v==nil || v.me.user_id=="" {
        kai_line(ctx,"Use Team to sign in for friend invitations. "+
                     "Joining by code needs no account.")
        return
    }
    account_invitations(s,v,time.to_unix_seconds(time.now()))
}
