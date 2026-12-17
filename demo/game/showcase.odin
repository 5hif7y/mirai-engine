package game

import "mirai:core"
import "mirai:engine/scene"
import "mirai:std/base"
import anim "plugins:animation/runtime"

// The sign rides on the animated platform. The HUD reads the same sign from any distance.
@(component)
Showcase :: struct {
    label:[32]u8 `mirai:"text"`,
    lift:core.Entity,     // plays the ride clip
    platform:core.Entity, // moving child tracked by the HUD
    charge:f32 `mirai:"transient,readonly,min=0,max=1"`,
    trips:i32,
    running:bool `mirai:"transient,readonly"`,
}

@(step="fixed",stage="react")
game_showcase :: proc(
    shown:^core.Table(Showcase),playback:core.Ref(anim.Playback),requests:^anim.Animation_Requests,
    markers:core.Ref(anim.Animation_Events),signals:core.Ref(scene.Signal_Events),
) {
    it:=core.rows(shown)
    for sign,display in core.each(&it) {
        lift:=display.lift
        clock,duration,_,ready:=anim.animation_progress(playback,lift)
        if !ready || duration<=0 {continue}
        running:=anim.animation_playing(playback,lift)
        toggle:=false
        for signal in signals.items {
            if signal.target==sign && signal.component==scene.SIGNAL_ANY && signal.action==.Toggle {
                toggle=!toggle
            }
        }
        if toggle {anim.animation_command(requests,lift,.Pause if running else .Resume)}
        next:=display.ptr^
        next.running=running
        next.charge=1-abs(clock/duration*2-1)
        for marker in markers.items {
            if marker.entity==lift && marker.kind==.Marker && marker.name==base.name_hash("top") {
                next.trips+=1
            }
        }
        if next!=display.ptr^ {core.edit_at(shown,it.row)^=next}
    }
}
