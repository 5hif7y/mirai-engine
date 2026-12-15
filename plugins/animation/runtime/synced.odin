package anim

import "mirai:core"
import "mirai:std/base"

// Plays on this rig the actions its master plays, those of the same names of its own .character,
// at the time of the master, and ends those the master does not play: a first-person weapon that
// reloads with the arms that hold it. Its own clips, layers and modifiers stay its own.
@(component,description="Plays on this rig the actions its master plays, by name from its own .character, at the time of the master: a weapon that reloads with the arms that hold it.")
Synced_Rig :: struct {
    master:core.Entity,
    enabled:bool,
}
SYNCED_RIG_DEFAULT :: Synced_Rig{enabled=true}

// Before the tick samples: what the master played until the last tick, one tick on.
@(step="fixed",loops="game editor",stage="apply",before="animation_sample")
animation_synced_rigs :: proc(synced:^core.Table(Synced_Rig,.Read),actions:core.Ref(Action_Runtime),requests:^Animation_Requests,time:core.Time) {
    if !time.playing || actions.ptr==nil {return}
    for row in 0..<core.count(synced) {
        sync:=core.at(synced,row)
        if !sync.enabled {continue}
        slave:=core.entity_at(synced,row)
        master:=action_plan(actions.ptr,sync.master)
        if master==nil {continue}
        state:=action_state(actions.ptr,sync.master)
        for &slot in state.slots {
            if !synced_slot(master,&slot) {continue}
            play_at(requests,slave,base.text_get(master.profile.actions[slot.action].name[:]),slot.elapsed+time.dt)
        }
        own:=action_plan(actions.ptr,slave)
        if own==nil {continue}
        for &slot in action_state(actions.ptr,slave).slots {
            if !synced_slot(own,&slot) {continue}
            name:=own.names[slot.action].name
            played:=false
            for &other in state.slots {if synced_slot(master,&other) && master.names[other.action].name==name {played=true;break}}
            if !played {stop(requests,slave,base.text_get(own.profile.actions[slot.action].name[:]),serial=slot.serial)}
        }
    }
}

// Whether a slot plays an action of plan that it has not let go of.
@(private)
synced_slot :: proc "contextless" (plan:^Action_Plan,slot:^Action_Playing) -> bool {
    return slot.active && !slot.finishing && slot.action>=0 && int(slot.action)<len(plan.profile.actions)
}
