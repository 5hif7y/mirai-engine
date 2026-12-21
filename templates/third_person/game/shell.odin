package game

import "mirai:core"
import gui "mirai:engine/gui"
import save "mirai:engine/save"
import "mirai:engine/scene"
import "mirai:host"

Shell_Page :: enum u8 {Menu,Pause,Playing,Won}
Shell_Action :: enum u8 {None,New,Continue,Quit,Exit}

// Buttons write a page or request a game action. Local pages stay in the .ui.
@(storage,life="keep")
Shell :: struct {
    page:Shell_Page,
    action:Shell_Action,
}

// Frame steps continue while a modal screen holds the clock.
@(step="frame")
shell_frame :: proc(
    shell:^Shell,events:core.Ref(gui.UI_Events),scenes:^scene.Scene_Requests,
    saves:^save.Save_Requests,results:core.Ref(save.Save_Results),app:^host.App,
) {
    action:=shell.action
    shell.action=.None
    switch action {
    case .Exit: host.app_exit(app,0)
    case .Quit: scene.request_restart(scenes);shell.page=.Menu
    case .New: save.request_checkpoint(saves);shell.page=.Playing // where the first death goes back to
    case .Continue: save.request_load_checkpoint(saves);shell.page=.Playing
    case .None:
        if gui.menu_pressed(events) && (shell.page==.Playing || shell.page==.Pause) {
            shell.page=.Pause if shell.page==.Playing else .Playing
        }
    }
    // No checkpoint to go back to: the level from its start.
    for result in results.items {
        if result.op==.Load && result.error!=.None {scene.request_restart(scenes)}
    }
}
