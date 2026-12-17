package game

import "mirai:core"
import gui "mirai:engine/gui"
import scene "mirai:engine/scene"
import "mirai:host"

Shell_Page :: enum u8 {Menu,Pause,Playing}
Shell_Action :: enum u8 {None,Exit,Quit}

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
) {
    solo:=network.role==.Standalone
    if !solo && shell.page==.Menu {shell.page=.Playing}
    action:=shell.action
    shell.action=.None
    back:=gui.menu_pressed(events)
    switch action {
    case .Exit: host.app_exit(app,0)
    case .Quit:
        if !solo {host.app_exit(app,0);return}
        scene.request_restart(scenes)
        shell.page=.Menu
    case .None:
        if back && shell.page!=.Menu {
            shell.page=.Pause if shell.page==.Playing else .Playing
        }
    }
}
