# Hierarchy, prefabs and spawning

A [prefab](../assets.md) is a `.prefab` asset with one root. Spawning copies that root and
its children. Use Create > Prefab, File > New prefab, a selection, or `scene.new` with
`kind` set to `Prefab`. The editor opens it in studio light. Code names it by its path
under `assets/` (`"pets/Dog.prefab"`) or its `base.Asset_Id`, as in `Spawn_Point.prefab`.
Every scene and prefab ships.

- `mirai generate` and builds check literal spawn paths against the project's prefabs.
- A `.scene` is a level, even with one root. Load it whole or put it under an entity with
  `scene.Scene_Reference` as a section, loaded with its scene or via `scene.section_request`.
- The section a player stands in loads first; the player is held there, drawn and at rest, until it
  joins (`core.place` still moves it). A game with its own loading zone (a lift, a screen) sets
  `scene.Section_Settings{wait=.Free}` and waits for `scene.ready_at(references,worlds,point)`, also
  ahead of a vehicle that slows.
- A scene a prefab references loads with each copy of it.

## Spawn and forget

```odin
import "mirai:engine/scene"

@(step="fixed")
game_burst :: proc(impacts:^core.Table(Impact,.Read),spawner:scene.Spawner) {
    for row in 0..<core.count(impacts) {
        at:=core.at(impacts,row).point
        scene.spawn(spawner,"arena/Burst.prefab",{position=at},transient=true)
    }
}
```

The third argument is the `core.Transform{position, rotation, scale}` of the root; a zero rotation
is none and a zero scale is 1. `parent=` hangs the root under an entity. `transient=true`: no `Id`
of its own, for effects and projectiles. The path or the `base.Asset_Id` of a prefab both work.
A spawn that fails (missing prefab or wrong kind) returns `core.NONE` and is the
problem `scene.spawn` of the parent or of the world, which says what to change. The root of a copy
has `scene.Prefab_Instance`, whose `prefab` is the id of its source prefab.

A spawn never waits for a file. A prefab the scene names in a field (a `Spawn_Point`'s, or a
`scene.Prefab_Preload` for what only code spawns) is read with the prefabs it places before tick 0.
One not loaded comes at once as its root with `scene.Prefab_Pending`, read in the background; the
first such spawn of each prefab is a `scene.spawn_pending` problem. Use its components once
`Prefab_Pending` goes; values given meanwhile win. A new scene stops the old one's reads.

## Keep the root

`scene.spawn` gives the root, to give the new entity components:

```odin
@(step="fixed",server)
game_dogs :: proc(spawner:scene.Spawner,owners:^core.Table(Owner,.Read)) {
    for row in 0..<core.count(owners) {
        dog:=scene.spawn(spawner,"pets/Dog.prefab",{position=core.at(owners,row).home})
        if dog!=core.NONE {
            core.commands_add(spawner.commands,dog,Follow{leader=core.entity_at(owners,row)})
        }
    }
}
```

- The rows appear when the function ends. `core.commands_add` gives only a component the root
  lacks; for one the prefab already has, `core.commands_added(spawner.commands,e,Follow)` returns
  the row to finish, or nil for a root that waits for its prefab, to which `commands_add` gives
  it. Put a component in the prefab when it is always there.
- Create without a prefab: `core.commands_create(commands)`, then `commands_add` (or
  `commands_add_default`, the row of the component at its default) for
  `core.Transform`, `core.Parent{entity=parent}` and the rest.

## At spawn points

A `spawn.Spawn_Point` (plugin `spawn`) is a place of the scene where its `prefab` appears. With
`players` on it is one of the players': a player's body appears at the point asked for, or else at
the next one of the players' in turn, of the prefab asked for, or else the point's, or else
`Spawn_Settings.prefab`. While such a prefab is named, each seat gets its body there with no code
([character](../character.md)). With `players` off only the game spawns there, so the point of an
enemy never gives a player its body:

```odin
import spawn "plugins:spawn/runtime"

// An enemy every 10 s, at most 3 alive: Enemy is a component its prefab carries.
@(storage)
Enemy_Clock :: struct {next:u64}

@(step="fixed",server)
enemies_appear :: proc(enemies:^core.Table(Enemy,.Read),requests:^spawn.Spawn_Requests,
    clock:^Enemy_Clock,time:core.Time) {
    if core.count(enemies)>=3 || !core.due(time,clock.next) {return}
    spawn.spawn(requests,core.NONE) // at the next point without players, of its prefab
    clock.next=core.deadline(time,10)
}
```

- `spawn.spawn(requests,core.NONE,path,point)` names a prefab or a point; without them the points
  without players are taken in turn. The copy has its own `core.Id`, so the API names it.
- A client cannot spawn: the server does, and the copy reaches the clients when its prefab
  carries `multiplayer.Replicate`.

## Hierarchy

`core.Transform` is local to the `core.Parent`; `core.World_Transform` (`position`, `rotation`)
is the result, read with `^core.Table(core.World_Transform,.Read)`. Never keep your own child list.

```odin
// hierarchy:core.Ref(core.Hierarchy)
for c:=core.first_child(hierarchy,e);c!=core.NONE;c=core.next_sibling(hierarchy,c) {...}
```

- Whole subtree, parents before children:
  `for at:=root;at!=core.NONE;at=core.subtree_next(hierarchy,root,at) {...}`.
- `core.destroy(commands,e)` destroys what hangs from e with it at the settle; take a child out
  first (`core.remove(parents,child)`) to keep it.
- Upward: `core.ancestor_with(parents,table,e)` and `core.is_under(parents,e,ancestor)`, with
  `parents:^core.Table(core.Parent,.Read)`.

## Pitfalls that fail silently

- The `Hierarchy` shows a `Parent` only after the function that wrote it ends.
