# A mind: think and its actions

A zombie that patrols a path, chases what it remembers and bites it, two at a time per target.
The entity that carries the mind: [what an enemy is](../ai.md#what-an-enemy-is).

```odin
package game

import "core:math/linalg"
import "mirai:core"
import "mirai:std/ai"
import behavior "plugins:behavior/runtime"

BITERS :: 2
Zombie_Act :: enum u8 {Patrol, Chase, Bite}

// What the zombie reads of the world: a group of parameters, as for a step.
@(params)
Senses :: struct {
    worlds:^core.Table(core.World_Transform,.Read),
    perceptions:^core.Table(behavior.Perception,.Read),
}

// The subject the agent remembers best, where it was seen, how sure, and where the agent is.
seen :: proc(w:Senses, e:core.Entity) -> (subject:core.Entity, at:[3]f32, sure:f32, here:[3]f32) {
    pose, _ := core.get(w.worlds, e)
    here = pose.position
    mine, ok := core.get(w.perceptions, e)
    if !ok {return}
    best, found := ai.memory_best(&mine.memory, here)
    if !found {return}
    return core.Entity(best.subject), best.position, best.confidence, here
}

@(params)
Zombie_World :: struct {
    world:behavior.Mind_World,
    senses:Senses,
}

@(step="fixed", server, stale="Nav_Far")
zombie_think :: proc(params:Zombie_World) {
    acts := [Zombie_Act]proc(p:^Zombie_World, a:^ai.Act(Zombie_Act)) -> ai.Status{
        .Patrol=zombie_patrol, .Chase=zombie_chase, .Bite=zombie_bite,
    }
    behavior.minds_run(params, "zombie", &acts, zombie_propose)
}

zombie_propose :: proc(p:^Zombie_World, t:^ai.Think(Zombie_Act)) {
    ai.propose(t, .Patrol, 0.1)
    subject, at, sure, here := seen(p.senses, behavior.agent(t))
    if subject == core.NONE || sure < 0.2 {return}
    ai.propose_factors(t, .Chase, 0.5, ai.factor("confidence", sure, 1))
    if linalg.length(at-here) < 1.8 && ai.reserve_free(t, subject, BITERS) {
        ai.propose(t, .Bite, 1)
    }
}

zombie_patrol :: proc(p:^Zombie_World, a:^ai.Act(Zombie_Act)) -> ai.Status {
    return behavior.patrol_act(a)
}

zombie_chase :: proc(p:^Zombie_World, a:^ai.Act(Zombie_Act)) -> ai.Status {
    subject, _, _, _ := seen(p.senses, behavior.agent(a))
    return behavior.chase_act(a, subject, 1.2) // follows a new subject; Exit stops the agent
}

zombie_bite :: proc(p:^Zombie_World, a:^ai.Act(Zombie_Act)) -> ai.Status {
    if a.phase == .Enter {
        subject, _, _, _ := seen(p.senses, behavior.agent(a))
        if !ai.token_take(a, u64(subject), BITERS) {return .Failure} // released on Exit
    }
    return ai.after(a, 0.8)
}
```

- The fixed server step calls `behavior.minds_run` once per tick. Its name argument matches
  `Mind_Agent.mind`. Order other steps against `zombie_think` with `after` and `before`.
- Put `world:behavior.Mind_World` first in the parameter group. Callbacks receive a pointer
  to that group. Use it only during the call.
- Give every enum value a procedure in `acts`. Several values can share one procedure and use
  `a.action` to tell which one is running.
- `behavior.agent(a)` is the agent; the helpers of `behavior` (`move_act`, `chase_act`,
  `patrol_act`, `path_status`, `agent_path`) read their mind through `a` or `t`. An action shows
  what it does with `anim.play` and `anim.look` ([animation](../animation.md)).
- A loaded chase requests its follow path again when the saved target resolves and navigation
  has no matching path. A loaded trip to an offer also resumes from an idle path.
- An enum holds up to 32 actions and a game declares as many minds as it needs.
- A far agent thinks every few ticks (its action runs every tick). Noticing someone and the
  events of its path wake it to think at its next tick; so does `behavior.wake(wakes, agent)`
  from a step that binds `^behavior.Mind_Wakes` (damage, an order).
- Setting `Mind_Agent.mind` to another mind (a boss's next phase) exits the running action
  (`Aborted`) with the old mind's procedures before the new mind decides.

- See [frame memory and plans](decisions.md) to store a target, run a sequence and inspect
  why an action won.

## Patrol

A path is a `Spline` ([splines](../world/splines.md)), drawn in the editor; the agent's
`behavior.Patrol{path=e}` names its entity, with `mode` `.Loop`, `.Back_And_Forth` or `.Once`.
Set `automatic=true` for a `nav.Nav_Agent` that walks the path by itself. A mind walks a
game-controlled patrol while an action returns `behavior.patrol_act(a)`. A fixed step can drive
that same patrol using `behavior.patrol_begin` to join the route, `behavior.patrol_waypoint` to
read the goal and `behavior.patrol_advance` upon arrival or to skip a point.

- It starts at the point after where it is nearest the path, so one pushed off or back from a
  chase rejoins it, and walks from point to point; the curve between two is the navmesh's way.
- A point it cannot reach (off the navmesh, no way there) is skipped for the next one.
- A path moved or edited while walked: it goes to where its point is now.
- A path of one point is a post: it walks there and stands.
- An interrupted patrol stops the agent, except in the middle of a link it crosses.
- No path to walk (no `Spline` on `path`, a point not finite): it fails with the problem
  `behavior.patrol`.
