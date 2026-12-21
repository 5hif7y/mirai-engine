# Lag compensation

A client shows what it does not drive interpolated, a little in the past, so a shot must be judged
where the shooter saw the target: the server rewinds the targets.

## With weapons: nothing to write

Put `multiplayer.Rewind` on what can be hit (the bodies of players) and shoot with a weapon of
`abilities` ([weapons.md](../character/weapons.md)). The server judges each pellet at the tick the
player who fired saw, against the hit zones of the targets then (headshots included), and a wall
stops it. The game calls nothing. `Net_Settings.rewind_entities` is how many entities with `Rewind`
a tick remembers; more are reported as a problem.

## By hand, for a test that is not a weapon

`rewind_raycast` tests **only the entities with `Rewind`**. Alone, it hits through walls: cast
first a ray at the world and let what it finds limit the distance. Give players a category of their
own ([players.md](players.md)), so that ray does not stop at where they are now.

```odin
import net_phys "plugins:physics_multiplayer/runtime"   // joins physics and multiplayer by itself

// The nearest player along a line, no farther than the first wall, as connection saw it.
rewound_hit :: proc(inputs:core.Ref(multiplayer.Remote_Inputs),history:^multiplayer.Rewind_History,
    physics:core.Ref(phys.Physics_State),marked:^core.Table(multiplayer.Rewind,.Read),time:core.Time,
    connection:multiplayer.Connection,shooter:core.Entity,origin,direction:[3]f32,
) -> (hit:phys.Hit,ok:bool) {
    reach:=f32(100)
    walls:=phys.query_hits(phys.collision_layers(phys.CATEGORY_DEFAULT)) // what stops a shot
    if wall,blocked:=phys.raycast(physics,origin,direction,reach,shooter,walls);blocked {
        reach=wall.distance
    }
    tick,seen:=multiplayer.rewind_tick(inputs,connection,time)
    if !seen {tick=f64(time.tick)}                        // no input yet: judge in the present
    return net_phys.rewind_raycast(history,physics,marked,tick,origin,direction,reach,shooter)
}
```

- Call it from a `@(step="fixed",server)`. `connection` is that of the `multiplayer.Net_Seat` on the
  shooter's seat, and origin and direction come from `inp.aim`.
- `rewind_tick` gives the tick, with fraction, the shooter showed the others at, never older than
  its `max_seconds` argument. The server corrects a client that claims more past than its link can
  explain.
- Nothing in the world moves back. For another test, `multiplayer.rewind_pose(history,target,tick)`
  gives the pose (the one before a teleport), and `phys.raycast_at` a ray against one entity as if
  it were at a pose.

## Pitfalls

- By hand it remembers the pose of the entity, not of its bones; weapons use the hit zones.
- What the shooter's client predicted (what it was pushing, `Replicate.predict`) was on its screen
  in the present, not at the rewound pose: judge it in the present.
- Not for your own body: the client predicts it, the server judges it as it is.
