package game

import "core:math/linalg"
import "mirai:core"
import "mirai:std/ai"
import abilities "plugins:abilities/runtime"
import behavior "plugins:behavior/runtime"
import nav "plugins:navigation/runtime"

// The guard: it waits at its post, chases the hero it sees near it and strikes from close. The
// strike (its wind up, its hitbox, its damage) is an ability.

TEAM_HERO :: behavior.Team(1)

REACH :: f32(2.0)       // m from which it strikes
STRIKE_TIME :: 1.25     // s it stands for a strike
STRIKE_REST :: 1.8      // s between strikes
LEASH :: f32(8)         // m from its post that it goes after someone: on its island

@(component)
Guard :: struct {
    strike:core.Record(abilities.Ability),
    post:[3]f32 `mirai:"readonly"`, // where it started, which a save keeps
}

Guard_Act :: enum u8 {Wait,Chase,Strike}

@(params)
Guard_World :: struct {
    world:behavior.Mind_World, // first: the helpers of behavior read it
    guards:^core.Table(Guard,.Read),
    perceptions:^core.Table(behavior.Perception,.Read),
    requests:^abilities.Ability_Requests,
}

@(step="fixed",server)
guard_think :: proc(params:Guard_World) {
    acts:=[Guard_Act]proc(p:^Guard_World,a:^ai.Act(Guard_Act)) -> ai.Status{.Wait=guard_wait,.Chase=guard_chase,.Strike=guard_strike}
    behavior.minds_run(params,"guard",&acts,guard_propose)
}

@(step="fixed",server)
guard_posts :: proc(guards:^core.Table(Guard),worlds:^core.Table(core.World_Transform,.Read)) {
    it:=core.rows(guards)
    for e,guard in core.each(&it) {
        if world,placed:=core.get(worlds,e);placed && guard.post=={} {core.edit_at(guards,it.row).post=world.position}
    }
}

// Whom the guard remembers best, and how far it was seen.
guard_target :: proc(p:^Guard_World,e:core.Entity) -> (target:core.Entity,at:[3]f32,distance:f32) {
    mine,_:=core.get(p.perceptions,e)
    here,_:=core.get(p.world.worlds,e)
    best,found:=ai.memory_best(&mine.memory,here.position)
    if !found {return core.NONE,{},max(f32)}
    return core.Entity(best.subject),best.position,linalg.length(best.position-here.position)
}

guard_propose :: proc(p:^Guard_World,t:^ai.Think(Guard_Act)) {
    ai.propose(t,.Wait,0.1)
    target,at,distance:=guard_target(p,behavior.agent(t))
    guard,_:=core.get(p.guards,behavior.agent(t))
    if target==core.NONE || linalg.length(at-guard.post)>LEASH {return}
    ai.propose(t,.Chase,0.5)
    if distance<REACH && ai.mind_ready(t.mind,Guard_Act.Strike,t.tick,t.dt,STRIKE_REST) {ai.propose(t,.Strike,1)}
}

guard_wait :: proc(p:^Guard_World,a:^ai.Act(Guard_Act)) -> ai.Status {
    guard,_:=core.get(p.guards,behavior.agent(a))
    here,_:=core.get(p.world.worlds,behavior.agent(a))
    // At its post it asks for no path: far from the player its navmesh is not loaded.
    if linalg.length(here.position-guard.post)<1 {return .Running}
    return behavior.move_act(a,guard.post)
}

guard_chase :: proc(p:^Guard_World,a:^ai.Act(Guard_Act)) -> ai.Status {
    target,_,_:=guard_target(p,behavior.agent(a))
    return behavior.chase_act(a,target,REACH*0.8)
}

guard_strike :: proc(p:^Guard_World,a:^ai.Act(Guard_Act)) -> ai.Status {
    e:=behavior.agent(a)
    if a.phase==.Enter {
        _,at,_:=guard_target(p,e)
        nav.nav_look_at(p.world.requests,e,at)
        guard,_:=core.get(p.guards,e)
        abilities.ability_use(p.requests,e,guard.strike)
        ai.commit(a,2)
    }
    return ai.after(a,STRIKE_TIME)
}
