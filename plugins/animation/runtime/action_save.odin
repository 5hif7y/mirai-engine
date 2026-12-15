package anim

import "mirai:core"
import "mirai:std/base"

// Action and section names are hashes in the character set. A plan, a layer
// index and a clip handle are only meaningful in the runtime that bound them.
Saved_Action :: struct {
    serial,action,section,origin_section,next_clip:u64,
    time,origin,elapsed,late:f32,
    starting,entering,cancel_pending:bool,
}

@(component,derived,save,description="The actions to resume when the character set of a saved game loads.")
Action_Progress :: struct {
    character:base.Asset_Id `mirai:"readonly,hidden"`,
    slots:[STACK_SLOTS]Saved_Action `mirai:"readonly,hidden"`,
}

action_runtime_save_prepare :: proc(runtime:^Action_Runtime,world:core.World_Ref) -> bool {
    saved:=core.world_table_of(world,Action_Progress)
    animations:=core.world_table_of(world,Animation)
    if saved==nil || animations==nil {return true}
    if playback:=core.world_storage_read_of(core.world_read(world),Playback);playback.ptr!=nil && playback.previewed {
        return true
    }
    for e,row in saved.entities[:core.count(saved)] {
        animation,found:=core.get(animations,e)
        if !found || animation.asset!=saved.values[row].character {core.remove(saved,e)}
    }
    for &state in runtime.states {
        animation,found:=core.get(animations,state.entity)
        if !found || state.plan<0 || int(state.plan)>=len(runtime.plans) {continue}
        plan:=&runtime.plans[state.plan]
        if plan.asset!=animation.asset {continue}
        progress:=Action_Progress{character=plan.asset}
        any_active:=false
        for &slot,i in state.slots {
            if !slot.active || slot.finishing {continue}
            if slot.action<0 || int(slot.action)>=len(plan.names) ||
                int(slot.section)>=len(plan.sections) ||
                !slot.starting && int(slot.origin_section)>=len(plan.sections) {return false}
            progress.slots[i]={
                serial=slot.serial,action=plan.names[slot.action].name,next_clip=slot.next_clip,
                section=plan.sections[slot.section] if slot.section>=0 else 0,
                origin_section=plan.sections[slot.origin_section] if !slot.starting && slot.origin_section>=0 else 0,
                time=slot.time,origin=slot.origin,elapsed=slot.elapsed,late=slot.late,
                starting=slot.starting,entering=slot.entering,cancel_pending=slot.cancel_pending,
            }
            any_active=true
        }
        if any_active {
            if !core.add(saved,state.entity,progress) {return false}
        }
    }
    return true
}

@(private)
action_named :: proc(plan:^Action_Plan,name:u64) -> int {
    for named,i in plan.names {if named.name==name {return i}}
    return -1
}

@(private)
action_section_index :: proc(plan:^Action_Plan,action:int,name:u64) -> int {
    if name!=0 {
        for section,i in plan.profile.sections {
            if int(section.action)==action && plan.sections[i]==name {return i}
        }
    }
    return -1
}

@(private)
action_saved_serial :: proc(saved:^core.Table(Action_Progress,.Read)) -> (highest:u64) {
    if saved==nil {return}
    for &progress in saved.values {
        for &slot in progress.slots {
            if slot.action!=0 {highest=max(highest,slot.serial)}
        }
    }
    return
}

// A save can have actions whose clips take several ticks to load. Reserve their
// serials before any gameplay request can take one, even while a rig is disabled.
@(step="input fixed",loops="game editor",stage="begin",after="animation_requests_serve",
  stale="Action_Progress")
animation_serials_restore :: proc(actions:^Action_Runtime,saved:^core.Table(Action_Progress,.Read),
    requests:^Animation_Requests,problems:^core.Problems) {
    actions.serial=max(actions.serial,action_saved_serial(saved))
    requests.play_serial=max(requests.play_serial,actions.serial)
    // A timeline can seek a restored action before its first sample binds the character.
    for row in 0..<core.count(saved) {
        entity:=core.entity_at(saved,row)
        for &slot,i in saved.values[row].slots {
            if slot.action==0 || slot.serial==0 ||
                action_requested_serial(requests,entity,slot.action)!=0 {continue}
            if append(&requests.playing,Action_Identity{entity,slot.action,slot.serial,u8(i)})!=1 {
                memory_problem(problems,entity,"its saved action serials")
                return
            }
        }
    }
}

// Consume each saved row once, after binding and before serving new plays and stops.
// A set still loading keeps its row, including across another save.
@(private)
action_progress_resume :: proc(runtime:^Action_Runtime,saved:^core.Table(Action_Progress),
    animations:^core.Table(Animation,.Read),problems:^core.Problems) {
    for row in 0..<core.count(saved) {
        e:=core.entity_at(saved,row)
        state:=action_state(runtime,e)
        if state!=nil && state.seen==runtime.frame && state.retry {continue}
        progress:=&saved.values[row]
        core.remove(saved,e)
        if state==nil || state.seen!=runtime.frame || state.plan<0 || int(state.plan)>=len(runtime.plans) {continue}
        plan:=&runtime.plans[state.plan]
        animation,found:=core.get(animations,e)
        if !found || animation.asset!=progress.character || plan.asset!=progress.character {continue}
        for &slot in progress.slots {
            if slot.action==0 {continue}
            index:=action_named(plan,slot.action)
            section:=action_section_index(plan,index,slot.section)
            origin:=action_section_index(plan,index,slot.origin_section)
            if index<0 || slot.section!=0 && section<0 || slot.origin_section!=0 && origin<0 ||
                !(slot.time>=0 && finite(slot.time) && slot.origin>=0 && finite(slot.origin) &&
                slot.elapsed>=0 && finite(slot.elapsed) && slot.late>=0 && finite(slot.late)) ||
                state.slots[plan.slots[index]].active {
                core.report(problems,e,"animation.action_restore",
                    "a saved action has an invalid clock or no longer matches the character set")
                continue
            }
            definition:=&plan.profile.actions[index]
            serial:=slot.serial
            if serial==0 {
                if runtime.serial==max(u64) {
                    core.report(problems,e,"animation.action_restore","action serials exhausted")
                    continue
                }
                serial=runtime.serial+1
            }
            runtime.serial=max(runtime.serial,serial)
            state.slots[plan.slots[index]]={
                serial=serial,active=true,action=i16(index),section=i16(section),origin_section=i16(origin),
                time=slot.time,origin=slot.origin,elapsed=slot.elapsed,late=slot.late,
                next_clip=slot.next_clip,cancel_pending=slot.cancel_pending,
                starting=slot.starting,entering=slot.entering,seeking=true,
                speed=definition.speed,fade_out=definition.fade_out,
            }
        }
    }
}
