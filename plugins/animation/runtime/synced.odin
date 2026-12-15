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

// An unqualified clock command controls active stack clips first. Otherwise it
// changes the base clock that advances actions, in the order the requests arrived.
@(private)
synced_playing :: proc(playback:core.Ref(Playback),master:core.Entity,commands:[]Animation_Command) -> bool {
    state:=constraint_playing(playback,master)
    if state==nil || state.seen!=playback.frame {return false}
    playing:=state.playing
    if len(commands)==0 || active_clip_mask(state)&((u16(1)<<STACK_SLOTS)-1)!=0 {return playing}
    selection,speed:=state.selection,state.speed
    for asked in commands {
        if asked.entity!=master || asked.clip!=0 || asked.layer!=0 || asked.overlay!=0 ||
            asked.serial!=0 {continue}
        clip_command_apply(asked,&selection,&playing,&speed)
    }
    return playing
}

@(step="fixed",loops="game editor",stage="simulate",before="animation_sample")
animation_synced_rigs :: proc(
    synced:^core.Table(Synced_Rig,.Read),playback:core.Ref(Playback),
    paces:^core.Table(core.Own_Pace,.Read),clock:core.Clock,
    actions:core.Ref(Action_Runtime),requests:^Animation_Requests,time:core.Time,
) {
    if !time.playing || actions.ptr==nil {return}
    for row in 0..<core.count(synced) {
        sync:=core.at(synced,row)
        if !sync.enabled {continue}
        slave:=core.entity_at(synced,row)
        master:=action_plan(actions.ptr,sync.master)
        own:=action_plan(actions.ptr,slave)
        if master==nil || own==nil {continue}
        playing:=synced_playing(playback,sync.master,requests.timeline.items[:])
        step_dt:=time.dt*core.pace_of(clock,paces,sync.master) if playing else 0
        state:=action_state(actions.ptr,sync.master)
        for &slot in state.slots {
            if !synced_slot(master,&slot) {continue}
            if action_named(own,master.names[slot.action].name)<0 {continue}
            play_at(requests,slave,base.text_get(master.profile.actions[slot.action].name[:]),slot.elapsed+step_dt)
        }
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
