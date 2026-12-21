# Moving floors, triggers and overlaps

## A platform that carries the character

A platform is a `scene.Mover` with a `Collider` and a kinematic `Rigid_Body`: no code. A character
standing on it travels and turns with it. This lift goes up 6 m and back, forever:

```json
{"method":"scene.write","params":{"entities":[{"name":"Lift","scale":[3,0.3,3],"components":{
 "Mesh_Renderer":{"shape":"Cube"},"Collider":{"kind":"Box","size":[0.5,0.5,0.5]},
 "Rigid_Body":{"type":"Kinematic"},
 "Mover":{"points":[{"position":[0,6,0]}],"duration":3,"ease":"Quad_In_Out",
          "auto_start":true,"loop":true,"loop_delay":1,"bounce":true,"bounce_delay":1}}}]}}
```

Its points are offsets from where it starts, up to 8, with turn and scale. To call it from a lever,
a zone or a button, leave `auto_start` off and give that entity a `scene.Signals` whose output
names the lift; from code, `scene.signal(requests,lift,.Activate)`
([signals and movers](../core/signals.md)). It is saved and goes over the network by itself.

Only a movement no path describes is moved by hand, from a `fixed` step every tick:
`phys.move_kinematic(bodies,e,position,rotation)`, with `bodies:^phys.Body_Requests`. A conveyor
belt needs no code: `Collider.surface_speed` carries what stands on it.

- `phys.Character_State` says what the character stands on: `standing`, `ground_velocity`,
  `ground_turn`. A game that writes the `look_yaw` of a body adds `core.Vertical.turn` to it, or the
  body rides the platform without turning with it.

## Trigger zones

A zone is an entity with a box, sphere or outline `Volume` and no `Collider`: the physics makes it a
sensor that blocks nothing and reports what goes in and out of it. To move, light or open something
it needs no code: `scene.Signals` on the zone with `On_Entered` and `On_Exited`. For a rule of the
game, `Heal_Zone` is a component of it, `@(component) Heal_Zone :: struct {amount:f32}`.

```json
{"method":"scene.write","params":{"entities":[{"name":"Heal zone",
 "components":{"Volume":{"shape":"Box","extents":[4,2,4]},"Heal_Zone":{"amount":10}}}]}}
```

Read the events in `stage="react"`; each pair gives one event per side:

```odin
@(step="fixed",stage="react",server)
game_zones :: proc(zones:^core.Table(Heal_Zone,.Read),events:core.Ref(phys.Physics_Events),
                   requests:^abilities.Ability_Requests) {
    for event in events.overlap_begin.items {
        zone,found:=core.get(zones,event.collider)
        if !found {continue}
        abilities.ability_effect(requests,event.other,
            {attribute=ATTRIBUTE_HEALTH,amount=zone.amount},event.collider)
    }
}
```

What has no health takes nothing ([health](abilities.md#health-hit-death-and-respawn)).
`event.collider` is the entity of the collider on this side and `event.entity` its body (the same
unless the collider is a child of a body); `other` and `other_collider` are the other side's.
`phys.Physics_Events` also has `overlap_end`, `contact_begin` and `contact_end` (a solid touch,
with `point`, `normal`, `impulse`), `sleep`, `wake` and `joint_break`.

## Who is inside now

Events fire on entry and exit, not every tick. Keep a list or count of occupants from
`overlap_begin` and `overlap_end`, or ask:

```odin
found:[16]core.Entity
filter:=phys.QUERY_FILTER_DEFAULT
filter.include_sensors=true               // include nonblocking hits
// physics:core.Ref(phys.Physics_State), a parameter of the step
count,complete:=phys.overlap_sphere(physics,center,2,found[:],filter)
```

`overlap_box`, `overlap_capsule` and `overlap_cylinder` are the other shapes; `complete` is
false if more touched than `found` holds. `phys.raycast(physics,from,direction,max,ignore)`
returns `(hit,ok)` with `hit.entity`, `hit.point`, `hit.normal`.

## Pitfalls that fail silently

- A body that crosses a thin trigger within one tick gives `overlap_begin` and `overlap_end` in
  the same tick (`crossed`): handle begin before end when counting occupants. A trigger on a
  moving body sees it only if the body is a `bullet`.
- Two static colliders never report each other; a zone over a sleeping dynamic body reports
  only once it wakes, a `Character` standing still too.
- A zone with a `Collider` reports only through that collider, which blocks unless its preset is
  `trigger`; a `Plane` or `Unbounded` volume reports nothing.
- A zone sees every category. To see only players, filter the events by a component of the
  player, or give the zone a `Collider` with a preset declared in code and `Collision_Settings`.
- A sensor carried by a moving body (a pickup, the reach of a weapon) is a `Collider` whose
  `preset` is `trigger` on that body or on its child.
