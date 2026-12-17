package game

import "mirai:core"
import inp "mirai:engine/input"
import mm "mirai:std/math"

// Turns its entity around the vertical axis, the other way while the action
// reverse is held.
@(component)
Spinner :: struct {speed:f32 `mirai:"unit=rad/s"`}

// The actions of the game.
@(actions)
Action :: enum u8 {Reverse}

// Their bindings. The editor (Project Settings > Input), settings.set and the
// player keep in Input_Settings of settings.mirai only what they change of these.
action_defaults :: proc "contextless" () -> [Action]inp.Action_Bindings {
    return {.Reverse=inp.button(.R,.East)}
}

@(step="fixed")
game_spin :: proc(spinners:^core.Table(Spinner,.Read),transforms:^core.Table(core.Transform),actions:inp.Input_Of(Action),time:core.Time) {
    turn:=f32(inp.down(actions,.Reverse)?-1:1)*time.dt
    it:=core.rows(spinners)
    for e,spinner in core.each(&it) {
        local:=core.free(transforms,e)
        if local==nil {continue}
        local.rotation=mm.quat_axis_angle({0,1,0},spinner.speed*turn)*local.rotation
    }
}
