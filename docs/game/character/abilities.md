# Abilities: health, hits, death and phases

## Health, hit, death and respawn

Health is an attribute of the `Ability_User` of the entity, not a component of the game: hits,
healing, immunity, saves, the network and the UI work with it already. Enable `abilities`. This is
all the code of a player that dies, waits 3 seconds and appears again whole:

```odin
ATTRIBUTE_HEALTH :: abilities.Ability_Attribute(6)
ATTRIBUTE_SPEED :: abilities.Ability_Attribute(2) // Ability_User.speed names it: it scales the walk
STATUS_DEAD :: abilities.Ability_Status(1)        // rows with it in blocked_by do not start
CUE_DEAD :: abilities.Ability_Cue(1)

@(step="fixed",stage="react",server)
game_deaths :: proc(events:core.Ref(abilities.Ability_Events),players:^core.Table(Player,.Read),
                    requests:^abilities.Ability_Requests,spawns:^spawn.Spawn_Requests,
                    commands:core.Commands) {
    for event in events.items {
        e:=event.entity
        #partial switch event.kind {
        case .Depleted: // the attribute reached 0, once
            if event.attribute!=ATTRIBUTE_HEALTH {continue}
            if !core.has(players,e) {core.destroy(commands,e);continue} // an enemy just goes
            abilities.ability_cancel(requests,e)
            abilities.ability_effect(requests,e,{seconds=3,cue=CUE_DEAD,
                statuses=abilities.status_bit(STATUS_DEAD),
                modify={attribute=ATTRIBUTE_SPEED,more=-1}}) // it cannot walk
        case .Effect_End: // the 3 seconds are over
            if event.cue!=CUE_DEAD {continue}
            abilities.ability_effect(requests,e,{attribute=ATTRIBUTE_HEALTH,amount=100})
            spawn.respawn(spawns,e)
        }
    }
}
```

- **Health:** an entry of `Ability_User.attributes` in the prefab,
  `{"attribute":"health","base":100,"max":100}`, with `regen` and `regen_delay` if it comes back.
- **Hit:** the effect of a hitbox, a row (`"attribute":"health","amount":-25`), which a sword or a
  [gun](weapons.md) carries. From code (a fall, a trap) it is the same effect:
  `abilities.ability_effect(requests,target,{attribute=ATTRIBUTE_HEALTH,amount=-25},source)`.
- **Show it:** `@ability.health` in a `.ui` ([bars](../ui/bars-images.md#plugin-values)), the
  `on_hit` cue of the effect for the sound, and `anim.play(animations,e,"Death")` in `.Depleted`.
- Write nothing yourself when it changes: every change is an effect. Read it in code with
  `abilities.ability_value`.

## Phases

For consecutive windows in an `Ability` row, set `phase` to each length in seconds.
Leave `from`, `to` and `span` empty on those windows. For example,
this ability starts up for 0.1 seconds, adds 5 to health for 0.3 seconds and recovers for 0.15.

```json
{"duration":0,"windows":[
  {"phase":0.1},
  {"phase":0.3,"modify":{"attribute":"health","add":5}},
  {"phase":0.15}
]}
```

The default `World` clock adds these lengths in array order for a total of 0.55 seconds.
Set a longer `duration` to leave time for an overlapping absolute window or extra recovery.
Set `clock` to `Own` to follow the user's pace. Each clock has its own sequence starting at zero.
Normal completion waits for both sequences and the specified world duration. Set `duration` to
zero to let the phases alone determine the end. The compiled windows keep the authored
`duration` intact. A move counts time on its window's clock, including across pace changes.

To allow a follow-up during recovery, set `cancel_into` on the last phase to the tags it
accepts. An ordinary window can overlap any phases without changing their timing.
`abilities.inspect` shows the compiled windows while the ability runs. A save keeps the user's
elapsed time and the targets already hit by each window.

A window's `move` accepts `priority`, `finish_velocity` and `finish_speed` with the same rules as
[layered moves](layered-moves.md).

Show current attributes and cooldowns with [UI bindings](../ui/bars-images.md#plugin-values).
