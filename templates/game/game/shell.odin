package game

import "mirai:core"
import gui "mirai:engine/gui"
import scene "mirai:engine/scene"
import "mirai:host"
import mp "plugins:multiplayer/runtime"

Shell_Page :: enum u8 {Menu,Pause,Playing,Multiplayer}
Shell_Action :: enum u8 {None,Exit,Quit,Multiplayer}

// Buttons write a page or request a game action. Local pages stay in the .ui.
@(storage,life="keep")
Shell :: struct {
    page:Shell_Page,
    action:Shell_Action,
}

// Frame steps continue while a modal screen holds the solo clock.
@(step="frame")
shell_frame :: proc(
    shell:^Shell,events:core.Ref(gui.UI_Events),network:core.Ref(core.Network),
    scenes:^scene.Scene_Requests,app:^host.App,
    matches:core.Ref(mp.Match_Menu),requests:^mp.Match_Menu_Requests,
) {
    solo:=network.role==.Standalone
    if !solo && shell.page==.Menu {shell.page=.Playing}
    action:=shell.action
    shell.action=.None
    back:=gui.menu_pressed(events)
    if mp.match_menu(matches,requests,action==.Multiplayer,back) {
        shell.page=.Multiplayer
        return
    }
    if shell.page==.Multiplayer {shell.page=.Pause;return}
    switch action {
    case .Exit: host.app_exit(app,0)
    case .Quit:
        if !solo {host.app_exit(app,0);return}
        scene.request_restart(scenes)
        shell.page=.Menu
    case .None,.Multiplayer:
        if back && shell.page!=.Menu {
            shell.page=.Pause if shell.page==.Playing else .Playing
        }
    }
}
