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
import wire "mirai:net"
import "mirai:std/subprocess"
import "mirai:ui"

Explore_Game :: struct {
    title,tip,author:string,
    platforms:bit_set[vcs.Release_Target],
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
    server:=q.params.server
    if server=="" {
        server=vcs.server_text("kai.mirai.net.ar:7350",key,a)
    } else if _,pinned,ok:=vcs.server_parse(server);!ok || pinned!=key {
        return "Catalog key does not match the server in Team."
    }
    rows,e:=make([]Explore_Game,len(catalog.games),a)
    if e!=nil {return "Not enough memory to open the catalog."}
    root:=build.release_default_root()
    targets:=vcs.RELEASE_TARGETS
    n:=0
    games: for game in catalog.games {
        id:vcs.Game_Id
        release:vcs.Release_Id
        publisher:vcs.Principal_Id
        if !vcs.hex_parse(game.game_id,id[:]) || id=={} ||
           !vcs.hex_parse(game.release_id,release[:]) || release=={} ||
           !vcs.hex_parse(game.publisher,publisher[:]) || publisher=={} ||
           len(game.artifacts)==0 || len(game.artifacts)>len(targets) {continue}
        row:=&rows[n]
        row^={}
        row.params={server=server,game_id=game.game_id,release_id=game.release_id,
                    user_id=game.publisher}
        if root!="" {
            dir:=build.release_install_dir(root,game.game_id,game.release_id,a)
            row.installed=dir!="" && os.is_dir(dir)
        }
        size:i64
        for item in game.artifacts {
            if item.entry=="" || item.size<=0 || item.size>vcs.RELEASE_BYTES_MAX {continue games}
            found:=false
            for name,target in targets {
                if name==item.target && target not_in row.platforms {
                    row.platforms+={target}
                    found=true
                    break
                }
            }
            if !found {continue games}
            if row.title=="" {row.title=strings.trim_suffix(item.entry,".exe")}
            if item.target==targets[build.release_target()] {
                row.title=strings.trim_suffix(item.entry,".exe")
                row.available,size=true,item.size
            }
        }
        row.tip=fmt.tprintf("Install and play   ·   %.1f MB",f64(size)/1e6)
        if handle,ok:=vcs.account_handle(game.handle);ok {row.author=fmt.tprintf("@%s",handle)}
        else {row.author="Unlinked publisher"}
        explore_image(row,game.thumbnail)
        n+=1
    }
    if n==0 && len(catalog.games)>0 {return bad}
    q.games=rows[:n]
    return ""
}

@(private)
explore_url :: proc(server,service:string) -> string {
    official :: "https://mirai.net.ar/api/v1/games"
    if server=="" {return official}
    address,_,ok:=vcs.server_parse(server)
    if !ok || !wire.play_service_valid(address) {return ""}
    if service=="" {
        host:=address[:strings.last_index_byte(address,':')]
        if host=="kai.mirai.net.ar" {return official}
        return fmt.tprintf("https://%s/api/v1/games",host)
    }
    if !wire.play_service_valid(service) {return ""}
    host:=service[:strings.last_index_byte(service,':')]
    local:=host=="127.0.0.1" || host=="[::1]" || host=="localhost"
    return fmt.tprintf("%s://%s/api/v1/games",local?"http":"https",service)
}

@(private)
explore_worker :: proc(q:^Account_Task,l:^remote.Session) -> string {
    if q.method=="explore.list" {
        service,_:=os.lookup_env("MIRAI_CATALOG_SERVICE",context.temp_allocator)
        url:=explore_url(q.params.server,service)
        if url=="" {return "Check the server in Team and the catalog address."}
        r,data,_,e:=subprocess.exec({command={shaders.system_tool("curl"),"-q","--fail",
            "--silent","--globoff","--max-time","15","--max-filesize","4194304",url}},
            context.temp_allocator)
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

projects_explore :: proc(s:^Session,width:f32) {
    ctx:=s.gui.ctx
    if s.kai==nil || s.kai.team==nil || s.kai.team.status==.Closed {
        kai_line(ctx,"Kai is unavailable. Check Team.")
        return
    }
    t:=s.kai.team
    a:=&t.account
    if explore_take_request(s.projects,a.task!=nil) {
        a.catalog_problem=account_start(t,"explore.list",{server=account_server(t)},0)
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
        if a.catalog_problem!="" {kai_line(ctx,a.catalog_problem,"danger");return}
        if q==nil {return}
        if q.why!="" {kai_line(ctx,q.why,"danger");return}
        if len(q.games)==0 {kai_line(ctx,"No public games yet.")}
        columns:=explore_columns(width)
        for first:=0;first<len(q.games);first+=columns {
            if ui.box(ctx,{width=ui.GROW,height=ui.FIT,gap=10}) {
                for col in 0..<columns {
                    i:=first+col
                    if i>=len(q.games) {ui.spacer(ctx);continue}
                    row:=&q.games[i]
                    if explore_card(s,row,busy) {
                        if why:=account_start(t,"explore.play",row.params,0);why!="" {notify(s,why)}
                    }
                }
            }
        }
    }
}

@(private)
explore_columns :: proc(width:f32) -> int {
    return clamp(int((width+10)/270),1,3)
}

@(private)
explore_card :: proc(s:^Session,row:^Explore_Game,busy:bool) -> bool {
    ctx:=s.gui.ctx
    card:=ui.id(ctx,row.params.game_id)
    action:=ui.id(ctx,row.params.game_id,4)
    rect,placed:=ui.widget_rect(ctx,card)
    hot:=ctx.focus==action || placed && ui.rect_contains(rect,ctx.pointer)
    if ui.box(ctx,{id=card,track=true,width=ui.GROW,height=ui.fixed(102),align_y=.Center,gap=12,
        padding=ui.padding_all(11),fill=ui.tone(ctx,"raised"),stroke_width=1,radius=9,
        stroke=ui.tone(ctx,hot?"accent":"border")}) {
        image:=thumbnail_image_quad(s,row.slot,row.thumbnail)
        if image.kind==.Solid && row.thumbnail!=0 {
            row.slot=thumbnail_image_put(s,row.thumbnail,.Large,row.pixels[:])
            image=thumbnail_image_quad(s,row.slot,row.thumbnail)
        }
        projects_tile(ctx,row.title,80,false,image)
        if ui.box(ctx,{width=ui.GROW,height=ui.FIT,direction=.Column}) {
            ui.label(ctx,row.title,ui.metric(ctx,"font_heading"),ui.tone(ctx,"text"),
                     0,fade=true,font=ui.FONT_SEMIBOLD)
            ui.spacer(ctx,0,1)
            ui.label(ctx,row.author,ui.metric(ctx,"font_small"),ui.tone(ctx,"text_label"),
                     0,fade=true)
            ui.spacer(ctx,0,9)
            if ui.box(ctx,{width=ui.GROW,height=ui.fixed(18),gap=6,align_y=.Center}) {
                icons:=[vcs.Release_Target]User_Icon{
                    .Linux_X86_64=.Linux,.Windows_X86_64=.Windows,.Darwin_Arm64=.MacOS,
                }
                names:=[vcs.Release_Target]string{
                    .Linux_X86_64="Linux",.Windows_X86_64="Windows",.Darwin_Arm64="macOS",
                }
                for target in row.platforms {
                    id:=ui.id(ctx,row.params.game_id,int(target)+1)
                    if ui.box(ctx,{id=id,track=true,width=ui.fixed(17),height=ui.fixed(17)}) {
                        ui.icon(ctx,ui.icon_user(u8(icons[target])),ui.tone(ctx,"text_muted"),17)
                    }
                    if r,ok:=ui.widget_rect(ctx,id);ok && ui.rect_contains(r,ctx.pointer) {
                        ui.tooltip(ctx,names[target])
                    }
                }
            }
        }
        tip:=row.available?(row.installed?"Play":row.tip):"Unavailable on this device"
        active:=hot && row.available && !busy
        return ui.button(ctx,action,{icon=row.installed?.Play:.Import,icon_size=20,
            width=34,height=34,variant=active?"accent":"ghost",tip=tip,
            icon_color=ui.tone(ctx,active?"on_accent":"text_muted"),
            disabled=busy || !row.available}).clicked
    }
    return false
}
