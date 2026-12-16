package editor

import "core:encoding/json"
import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "mirai:cook/build"
import ka "mirai:cook/kai"
import "mirai:cook/shaders"
import "mirai:cook/textures"
import vcs "mirai:kai"
import "mirai:kai/remote"
import "mirai:std/subprocess"
import "mirai:ui"

Explore_Game :: struct {
    title,details,author:string,
    pixels:[dynamic]u8,
    thumbnail:u64,
    slot:int,
    params:Api_Account_Params,
    available,installed:bool,
}

@(private)
explore_image :: proc(row:^Explore_Game,encoded:string) {
    if encoded=="" || len(encoded)>87384 {return}
    a:=context.temp_allocator
    data,err:=base64.decode(encoded,allocator=a,options={.Strict})
    if err!=nil || len(data)>64<<10 {return}
    width,height,info:=textures.image_size(data)
    if info!=.None || width!=128 || height!=128 {return}
    picture,e:=textures.image_decode(data,a)
    if e!=.None {return}
    row.pixels=make([dynamic]u8,a)
    if projects_cover(picture,THUMBNAIL_LARGE,&row.pixels) {
        row.thumbnail=thumbnail_key(data)
        row.slot=-1
    }
}

@(private)
explore_read :: proc(q:^Account_Task,data:[]u8) -> string {
    bad :: "Invalid public catalog. Try Refresh."
    a:=context.temp_allocator
    catalog:vcs.Public_Catalog
    key:vcs.Key
    if json.unmarshal(data,&catalog,allocator=a)!=nil ||
       !vcs.hex_parse(catalog.key,key[:]) || key=={} {return bad}
    server:=fmt.tprintf("kai.mirai.net.ar:7350#%s",catalog.key)
    rows,e:=make([]Explore_Game,len(catalog.games),a)
    if e!=nil {return "Not enough memory to open the catalog."}
    root:=build.release_default_root()
    targets:=vcs.RELEASE_TARGETS
    for game,i in catalog.games {
        id:vcs.Game_Id
        release:vcs.Release_Id
        publisher:vcs.Principal_Id
        if !vcs.hex_parse(game.game_id,id[:]) || id=={} ||
           !vcs.hex_parse(game.release_id,release[:]) || release=={} ||
           !vcs.hex_parse(game.publisher,publisher[:]) || publisher=={} ||
           len(game.artifacts)==0 || len(game.artifacts)>3 {return bad}
        row:=&rows[i]
        row.params={server=server,game_id=game.game_id,release_id=game.release_id,
                    user_id=game.publisher}
        if root!="" {
            dir:=build.release_install_dir(root,game.game_id,game.release_id,a)
            row.installed=dir!="" && os.is_dir(dir)
        }
        platforms:=""
        size:i64
        for item in game.artifacts {
            if item.entry=="" || item.size<=0 || item.size>vcs.RELEASE_BYTES_MAX {return bad}
            label:=item.target
            switch item.target {
            case "linux_x86_64": label="Linux"
            case "windows_x86_64": label="Windows"
            case "darwin_arm64": label="macOS"
            case: return bad
            }
            platforms=platforms==""?label:fmt.tprintf("%s, %s",platforms,label)
            if row.title=="" {row.title=strings.trim_suffix(item.entry,".exe")}
            if item.target==targets[build.release_target()] {
                row.title=strings.trim_suffix(item.entry,".exe")
                row.available,size=true,item.size
            }
        }
        amount:=row.available?fmt.tprintf("%.1f MB",f64(size)/1e6):"Unavailable on this device"
        row.details=fmt.tprintf("%s   ·   %s",platforms,amount)
        if handle,ok:=vcs.account_handle(game.handle);ok {row.author=fmt.tprintf("@%s",handle)}
        else {row.author="Unlinked publisher"}
        explore_image(row,game.thumbnail)
    }
    q.games=rows
    return ""
}

@(private)
explore_worker :: proc(q:^Account_Task,l:^remote.Session) -> string {
    if q.method=="explore.list" {
        r,data,_,e:=subprocess.exec({command={shaders.system_tool("curl"),"-q","--fail",
            "--silent","--max-time","15","--max-filesize","4194304",
            "https://mirai.net.ar/api/v1/games"}},context.temp_allocator)
        if e!=nil || r.exit_code!=0 {return "Cannot load public games. Try Refresh."}
        return explore_read(q,data)
    }
    p:=q.params
    id:vcs.Game_Id
    if !vcs.hex_parse(p.game_id,id[:]) {return "Invalid game ID"}
    if e:=remote.session_open_guest(l,p.server,&q.cancel);e!=.None {return vcs.error_text(e)}
    m,e:=remote.release_get(l,id)
    if e!=.None {return vcs.error_text(e)}
    if m.visibility!=.Public || ka.hex(m.release_id[:])!=p.release_id ||
       ka.hex(m.publisher[:])!=p.user_id {return "Game changed. Refresh to see the latest release."}
    game,why:=build.release_install(l,&m,"")
    if why!="" {return why}
    if sync.atomic_load(&q.cancel) {return "Cancelled"}
    _,err:=subprocess.detached({command={game.exe,"--saves-dir",game.saves_dir},
        working_dir=game.installed_dir})
    if err!=nil {return fmt.tprintf("Cannot start game (%v)",err)}
    return ""
}

// Only entering Explore or pressing Refresh arms a request. Errors consume it too.
explore_take_request :: proc(p:^Projects,busy:bool) -> bool {
    if !p.explore_pending || busy {return false}
    p.explore_pending=false
    return true
}

projects_explore :: proc(s:^Session) {
    ctx:=s.gui.ctx
    if s.kai==nil || s.kai.team==nil || s.kai.team.status==.Closed {
        kai_line(ctx,"Kai is unavailable. Check Team.")
        return
    }
    t:=s.kai.team
    a:=&t.account
    if explore_take_request(s.projects,a.task!=nil) {
        if why:=account_start(t,"explore.list",{},0);why!="" {notify(s,why)}
    }
    if ui.scroll_area(ctx,ui.id(ctx,"explore"),&s.projects.scroll,
       {width=ui.GROW,height=ui.GROW,direction=.Column,gap=8}) {
        busy:=a.task!=nil
        if busy && a.task.method=="explore.play" {kai_line(ctx,"Installing and verifying game...")}
        if s.projects.explore_pending || busy && a.task.method=="explore.list" {
            kai_line(ctx,"Loading public games...")
            return
        }
        q:=a.catalog
        if q==nil {return}
        if q.why!="" {kai_line(ctx,q.why,"danger");return}
        if len(q.games)==0 {kai_line(ctx,"No public games yet.")}
        for &row,i in q.games {
            if ui.box(ctx,{width=ui.GROW,height=ui.FIT,align_y=.Center,gap=12,
                padding=ui.padding_all(16),fill=ui.tone(ctx,"raised"),
                stroke=ui.tone(ctx,"border"),stroke_width=1,radius=8}) {
                image:=thumbnail_image_quad(s,row.slot,row.thumbnail)
                if image.kind==.Solid && row.thumbnail!=0 {
                    row.slot=thumbnail_image_put(s,row.thumbnail,.Large,row.pixels[:])
                    image=thumbnail_image_quad(s,row.slot,row.thumbnail)
                }
                projects_tile(ctx,row.title,100,false,image)
                if ui.box(ctx,{width=ui.GROW,height=ui.FIT,direction=.Column,gap=6}) {
                    ui.label(ctx,row.title,ui.metric(ctx,"font_heading"),ui.tone(ctx,"text"),
                             0,fade=true,font=ui.FONT_SEMIBOLD)
                    ui.label(ctx,row.author,ui.metric(ctx,"font"),ui.tone(ctx,"text_label"),
                             0,fade=true)
                    ui.text(ctx,row.details,ui.prose(ctx,ui.metric(ctx,"font_small"),
                            ui.tone(ctx,"text_muted")))
                }
                if row.available && ui.button(ctx,ui.id(ctx,"explore_play",i),{
                    label=row.installed?"Play":"Install and play",variant="accent",height=32,
                    disabled=busy}).clicked {
                    if why:=account_start(t,"explore.play",row.params,0);why!="" {notify(s,why)}
                }
            }
        }
    }
}
