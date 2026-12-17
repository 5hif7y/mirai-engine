package multiplayer

import "core:fmt"
import "core:os"
import "core:strings"
import "mirai:core"
import "mirai:engine/gui"
import "mirai:host"
import wire "mirai:net"
import "mirai:platform"
import "mirai:project"
import "mirai:std/base"
import "mirai:ui"

// The player recreates its world between games. Only the next request and menu survive.
@(storage,life="host")
Match_Menu :: struct {
    checked,available,shown,pending,reported,disconnected:bool,
    build,next:Open_Request,
    notice:[192]u8,
    count:[64]u8,
    scroll:f32,
}

@(private)
match_build :: proc(text:string) -> (w:Open_Request,ok:bool) {
    lines:=strings.trim_space(text)
    game:=strings.split_iterator(&lines,"\n") or_return
    version:=strings.split_iterator(&lines,"\n") or_return
    if !read_hex(strings.trim_space(game),w.game_id[:]) ||
       !read_hex(strings.trim_space(version),w.release_id[:]) ||
       w.game_id=={} || w.release_id=={} ||
       !base.text_set(w.play_service[:],strings.trim_space(lines)) {return {},false}
    w.host_online=true
    _,ok=join_read(&w)
    w.host_online=false
    return
}

@(private)
match_configure :: proc(menu:^Match_Menu,app:^host.App,s:^Net_Session) {
    // Play can stop with the panel still open. Only a requested match restart
    // carries a panel into the next world.
    if !menu.pending {
        menu.shown,menu.reported,menu.disconnected=false,false,false
        menu.scroll=0
        if menu.available {menu.notice={}}
    }
    if !menu.checked {
        menu.checked=true
        if app.engine_root!="" || app.root=="" || app.launch.scene=="" {return}
        path:=project.path(app.root,"mirai.play",allocator=context.temp_allocator)
        file,e:=os.open(path)
        if e!=nil {return}
        defer os.close(file)
        bytes:[512]u8
        n,err:=os.read(file,bytes[:])
        if err==nil && n<len(bytes) {menu.build,menu.available=match_build(string(bytes[:n]))}
        if !menu.available {base.text_set(menu.notice[:],"Invalid mirai.play. Reinstall the game.")}
    }
    if !menu.available {return}
    if menu.pending {
        menu.pending=false
        s.wanted,s.interactive=menu.next,true
        menu.next={}
    } else {
        s.wanted=menu.build
    }
}

@(private)
match_restart :: proc(menu:^Match_Menu,app:^host.App,w:Open_Request) {
    menu.next,menu.pending,menu.shown=w,true,w.host_online
    menu.reported=false
    menu.scroll,menu.notice=0,{}
    app.restart_player=true
}

@(private)
match_button :: proc(ctx:^ui.Context,key,label:string,primary:=false) -> bool {
    id:=ui.id(ctx,key)
    look:=ui.Node_Style{radius={6,6,6,6},text={size=15,color={239,243,251,255}},
                        fill={51,58,72,255},cursor=.Pointer}
    if primary {look.fill={55,99,208,255}}
    if ctx.hot==id || ctx.focus==id {look.fill={76,115,215,255}}
    return ui.button(ctx,id,{label=label,width=-1,height=36,center=true,look=&look}).clicked
}

@(private)
match_line :: proc(ctx:^ui.Context,text:string,warning:=false) {
    color:ui.Color={182,193,211,255}
    if warning {color={255,189,135,255}}
    ui.text(ctx,text,{size=14,color=color,wrap=.Words},ui.GROW,ui.FIT)
}

@(storage,queue)
Match_Menu_Requests :: struct {queue:core.Queue(bool)}

// Called from the game's pause screen. Back returns to that screen, including
// when the host panel appeared automatically after creating a match.
match_menu :: proc(menu:core.Ref(Match_Menu),requests:^Match_Menu_Requests,open,back:bool) -> bool {
    shown:=open || menu.shown && (!back || menu.disconnected)
    if shown!=menu.shown {core.push(&requests.queue,shown)}
    return shown
}

@(step="ui",stage="end",before="gui_frame_end")
match_panel :: proc(app:^host.App,menu:^Match_Menu,s:^Net_Session,g:^gui.Gui,
                    inputs:core.Ref(Remote_Inputs),requests:^Match_Menu_Requests) {
    for shown in core.take(&requests.queue) {menu.shown=shown}
    if app.renderer==nil {return}
    menu.disconnected=s.status==.Disconnected
    failed:=menu.available && (menu.disconnected ||
        s.online!=nil && s.online.closed && !s.online.revoked)
    if failed && !menu.reported {menu.shown=true}
    menu.reported=failed
    if !menu.shown {return}
    ctx:=gui.gui_context(g)
    if ctx==nil {return}
    g.pausing=true
    g.overlay_modal=true
    if ui.modal(ctx,ui.id(ctx,"match_panel"),{width=432,scroll=&menu.scroll,
                padding=22,gap=12,fill={26,30,40,255}}) {
        ui.label(ctx,"Multiplayer",21,{239,243,251,255},font=ui.FONT_SEMIBOLD)
        if s.status==.Offline {
            if !menu.available {
                if menu.notice[0]==0 {match_line(ctx,"Open an installed game to create or join a match.")}
            } else {
                match_line(ctx,"Start a fresh game. Direct connections share your network "+
                               "address with peers.")
                if match_button(ctx,"create","Create match",true) {
                    w:=menu.build
                    w.host_online=true
                    match_restart(menu,app,w)
                }
                if match_button(ctx,"join","Paste code and join") {
                    text,read:=platform.clipboard_get(app.platform)
                    w:=menu.build
                    valid:=read && base.text_set(w.match_join[:],strings.trim_space(text))
                    if _,ok:=join_read(&w);valid && ok {match_restart(menu,app,w)}
                    else {
                        base.text_set(menu.notice[:],"Invalid code or different Play service. "+
                                      "Copy a new code.")
                    }
                }
            }
        } else {
            if s.status==.Disconnected {
                match_line(ctx,s.reason_text,true)
            } else if s.mode==.Server {
                match_host_controls(ctx,s,menu,app,inputs)
            } else {
                match_line(ctx,s.status==.Connected?"Connected to host":"Joining match over direct UDP...")
            }
            if match_button(ctx,"leave","Leave match and restart solo") {
                match_restart(menu,app,menu.build)
            }
        }
        if menu.notice[0]!=0 {match_line(ctx,base.text_get(menu.notice[:]))}
        if s.status!=.Disconnected && match_button(ctx,"back","Back to pause menu") {
            menu.shown=false
        }
    }
}

@(private)
match_host_controls :: proc(ctx:^ui.Context,s:^Net_Session,menu:^Match_Menu,
                            app:^host.App,inputs:core.Ref(Remote_Inputs)) {
    m:=s.online
    if m==nil {return}
    if m.closed {
        if !m.revoked {match_line(ctx,wire.play_problem(m.invite_status),true)}
        if match_button(ctx,"retry","Create new code",true) {host_invite_create(s)}
    } else if code:=join_code(core.ref(s));code=="" {
        match_line(ctx,m.revoked?"Revoking code...":"Creating invitation...")
    } else {
        if !s.joining_closed {
            if match_button(ctx,"copy","Copy join code",true) {
                copied:=platform.clipboard_set(app.platform,code)
                message:="Copied. Paste in Mirai Multiplayer to invite friends."
                base.text_set(menu.notice[:],copied?message:"Cannot access clipboard.")
            }
        }
        if ui.box(ctx,{width=ui.GROW,height=ui.FIT,gap=8}) {
            if match_button(ctx,"policy",s.joining_closed?"Allow joining":"Close joining") {
                host_joining_set(s,s.joining_closed)
                menu.notice={}
            }
            if match_button(ctx,"revoke","Revoke code") {host_revoke_invite(s);menu.notice={}}
        }
    }
    match_line(ctx,fmt.bprintf(menu.count[:],"Players   %d   ·   You are hosting",
                               s.connections+1))
    for &p in inputs.entries {
        if p.connection==0 {continue}
        ui.id_push(ctx,ui.id(ctx,"peer",int(p.connection)))
        defer ui.id_pop(ctx)
        if ui.box(ctx,{width=ui.GROW,height=ui.FIT,gap=8,align_y=.Center}) {
            if ui.box(ctx,{width=ui.GROW,height=ui.FIT,gap=6,align_y=.Center}) {
                match_line(ctx,base.text_get(p.profile.display_name[:]))
                ui.label(ctx,string(p.profile.discriminator[:]),13,{182,193,211,255})
            }
            if ui.box(ctx,{width=ui.fixed(100),height=ui.FIT}) {
                if match_button(ctx,"kick","Remove") {host_kick(s,p.connection)}
            }
        }
    }
}
