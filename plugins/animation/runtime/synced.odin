package anim

import "mirai:core"
import "mirai:host"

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
synced_playing :: proc(playback:core.Ref(Playback),master:core.Entity,animation:Animation,
    commands:[]Animation_Command) -> bool {
    state:=constraint_playing(playback,master)
    playing,speed:=animation.playing,animation.speed
    selection:Clip_Selection
    if state!=nil && state.started {
        playing,selection,speed=state.playing,state.selection,state.speed
        if active_clip_mask(state)&((u16(1)<<STACK_SLOTS)-1)!=0 {return playing}
    }
    for asked in commands {
        if asked.entity!=master || asked.clip!=0 || asked.layer!=0 || asked.overlay!=0 ||
            asked.serial!=0 {continue}
        clip_command_apply(asked,&selection,&playing,&speed)
    }
    return playing
}

// Local and replicated requests have already chosen this tick's actions. Drive the followers
// before sampling either rig, so the order of rows in the animation table does not matter.
@(private)
actions_sync :: proc(
    actions:^Action_Runtime,synced:^core.Table(Synced_Rig,.Read),
    animations:^core.Table(Animation,.Read),playback:^Playback,events:^Animation_Events,
    requests:^Animation_Requests,paces:^core.Table(core.Own_Pace,.Read),clock:core.Clock,
    time:core.Time,sources:^Source_Assets,app:^host.App,characters:^Character_Assets,
    problems:^core.Problems,
) {
    for row in 0..<core.count(synced) {
        sync:=core.at(synced,row)
        slave:=core.entity_at(synced,row)
        if !sync.enabled || sync.master==slave {continue}
        master:=action_plan(actions,sync.master)
        own:=action_plan(actions,slave)
        if master==nil || own==nil {continue}
        state:=action_state(actions,sync.master)
        follower:=action_state(actions,slave)
        if state.retry || follower.retry || state.seen!=actions.frame ||
            follower.seen!=actions.frame {continue}
        animation,exists:=core.get(animations,sync.master)
        if !exists {continue}
        playing:=synced_playing(core.ref(playback),sync.master,animation,requests.timeline.items[:])
        world_dt:=time.dt if playing else 0
        own_dt:=world_dt*core.pace_of(clock,paces,sync.master)
        ready:=false
        for &slot in state.slots {
            if !synced_slot(master,&slot) {continue}
            index:=action_named(own,master.names[slot.action].name)
            if index<0 {continue}
            if !ready {
                description,found:=core.get(animations,slave)
                if !found || actions_sources_pending(follower,description,playback,sources,app,
                    characters,problems,time.resimulating) {break}
                ready=true
            }
            action:=&master.profile.actions[slot.action]
            dt:=world_dt if action.clock==.World else own_dt
            elapsed:=slot.late if slot.starting else slot.elapsed
            at:=slot.drive if slot.driven else elapsed+dt
            other:=&follower.slots[own.slots[index]]
            action_drive(actions,follower,index,at,slot.driven && slot.drive_seek,playback,
                events,problems,restart=slot.starting && !other.starting)
        }
        if follower.retry {continue}
        for &slot in follower.slots {
            if !synced_slot(own,&slot) || slot.starting {continue}
            name:=own.names[slot.action].name
            index:=action_named(master,name)
            if index>=0 {
                other:=&state.slots[master.slots[index]]
                if synced_slot(master,other) && int(other.action)==index {continue}
            }
            action_ask(actions,follower,int(slot.action),-1,true,0,false,playback,
                events,problems,slot.serial)
        }
    }
}

// Whether a slot plays an action of plan that it has not let go of.
@(private)
synced_slot :: proc "contextless" (plan:^Action_Plan,slot:^Action_Playing) -> bool {
    return slot.active && !slot.finishing && slot.action>=0 && int(slot.action)<len(plan.profile.actions)
}
