---
name: third-person
description: A worked third-person game to copy - the third_person template, with an orbit camera,
  jumps, moving platforms, enemies, checkpoints, respawn, saves and the scenarios that play it.
---

# A third-person game

`mirai new <folder> --template third_person` makes a small level that plays from start to end: a
robot that runs, jumps and attacks, guards that strike back, platforms, coins, checkpoints, menus
and HUD. Its `README.md` says which file holds each thing. Change it, do not start from nothing:

| To change | Go to |
| --- | --- |
| Pace, jump, camera, health of the hero | `assets/hero/Hero.prefab`; [Walk](character.md#walk), [camera](character/camera.md) |
| The body of the hero | its `Mesh_Renderer` and `Animation`; [animation](animation.md) |
| Attacks, hits and what they do | `assets/hero/*.records`; [ability phases](character/abilities.md) |
| What an enemy does | `game/guard.odin`; [minds](ai/mind.md) |
| What a touch and a death mean, the goal | `game/game.odin`; [triggers](character/platforms-triggers.md) |
| Platforms, doors, plates | `Mover` and `Signals` of the scene; [signals](core/signals.md) |
| The level | `assets/level/main.scene`; [scenes as text](assets/text-sources.md) |
| What proves it | `tests/scenarios`; [scenarios](testing/scenario.md) |

A prefab is changed by its document, and the scenes that place it follow:

```sh
mirai scene patch hero/Hero.prefab '{"root":"Hero","entities":[{"components":{
  "Walk":{"max_speed":7,"jump_height":2.4}}}]}'
```

## An outdoor level

Add `"terrain","foliage","water"` to `plugins` in `project.mirai` (water activates fog). Hills and
trees go in one `batch` file: [whole-scene.md](assets/whole-scene.md). A sea is everything under the
height of a plane ([water-fog.md](world/water-fog.md)):

```sh
mirai scene patch level/main.scene '{"entities":[{"name":"Sea","position":[0,-1,0],"components":{
  "Volume":{"shape":"Plane"},"Fluid":{"density":1025},"Water":{},"Fluid_Waves":{}}}]}'
```

A sunny scene needs no exposure setting and no fog: auto exposure meters the default sky and sun.
A character that falls in the water floats, so nothing below the surface touches it: to make the sea
deadly, read [its submersion](character/swimming.md).

## Pitfalls that fail silently

- The player gets its body from `Spawn_Settings.prefab` of `settings.mirai` at a `Spawn_Point` with
  `players` on: without either there is nobody to play.
- Let go in the air, the hero slows by `air_control` times its `braking`: place platforms for the
  jump you gave it, and play the level again when you change `Walk`.
- A zone that saves must ignore a body that dies in it, or each load dies again.
