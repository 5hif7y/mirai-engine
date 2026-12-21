package game

import "core:math/linalg"
import "mirai:core"
import "mirai:std/ai"
import abilities "plugins:abilities/runtime"
import behavior "plugins:behavior/runtime"
import nav "plugins:navigation/runtime"

// The guard: it waits, chases the hero it sees and strikes from close. The strike (its
// wind up, its hitbox, its damage) is an ability.

TEAM_HERO :: behavior.Team(1)

REACH :: f32(2.0)       // m from which it strikes
STRIKE_TIME :: 1.25     // s it stands for a strike
STRIKE_REST :: 1.8      // s between strikes

@(component)
Guard :: struct {strike:core.Record(abilities.Ability)}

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
    target,_,distance:=guard_target(p,behavior.agent(t))
    if target==core.NONE {return}
    ai.propose(t,.Chase,0.5)
    if distance<REACH && ai.mind_ready(t.mind,Guard_Act.Strike,t.tick,t.dt,STRIKE_REST) {ai.propose(t,.Strike,1)}
}

guard_wait :: proc(p:^Guard_World,a:^ai.Act(Guard_Act)) -> ai.Status {return .Running}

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
