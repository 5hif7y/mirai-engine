---
name: mirai-gameplay
description: Write a Mirai game with the libraries of `engine/` (scene, input, camera, audio, gui,
  save, volume, render) and the plugins spawn, cinematics, streaming, inventory and modular. Use
  for prefabs, seats, actions, cameras, spawn points, saves, sections, interaction, HUD, mounts,
  the demo and the templates.
---

# Mirai gameplay

The game is a project library (`game/`) or a plugin library (`plugins/<n>/runtime/`) whose
`@(step=...)` functions transform the world; the libraries of `engine/` are the same thing, with
the same attributes and no private paths. Declaration and parameter binding:
[core](../mirai-core/SKILL.md).

## Map

- Game authoring & queues: [game docs](../../../docs/game/core.md),
  [requests, events & style](references/game.md#requests-and-events).
- Engine libraries: [scene](references/libraries.md#scene),
  [scene references](references/libraries.md#scene-references),
  [streaming](references/libraries.md#plugin-streaming),
  [render](references/libraries.md#render), [input](references/libraries.md#input),
  [audio](references/libraries.md#audio), [gui](references/libraries.md#gui),
  [save](references/libraries.md#save), [volume](references/libraries.md#volume),
  [modular](references/libraries.md#plugin-modular).
- Helpers & plugins: [tags, interaction & debug draw](../../../docs/game/core/gameplay.md),
  [waiting](../../../docs/game/core/waiting.md), [inventory](../../../docs/game/core/inventory.md),
  [vehicles](../../../docs/game/character/vehicles.md),
  [modules](../../../docs/game/world/modules.md).
- Seats, driving, actions, cameras & spawn points: [seats](references/control.md#seats),
  [actions](references/control.md#actions), [contexts](references/control.md#contexts),
  [chords](references/control.md#chords), [driving](references/control.md#driving),
  [spawn points](references/control.md#spawn-points), [cameras](references/control.md#cameras),
  [networking](references/control.md#networking).
- Cinematics (`cinematics` plugin): [cinematics](references/cinematics.md#components)
  ([editor & API](references/cinematics.md#editor-and-api)).
- Demo, templates & scenarios: [templates](references/demo.md#templates),
  [demo](references/demo.md#demo), [AI arenas](references/demo.md#ai-arenas),
  [animation gallery](references/animation-gallery.md#animation-gallery),
  [generated content](references/demo.md#generated-content),
  [portal game](references/demo.md#portal-game),
  [scenarios](../../../docs/game/testing/scenario.md)
  ([player testing](../mirai-agent-api/SKILL.md#testing-like-a-player)).
- Neighboring skills: [core & `Own_Pace`](../mirai-core/SKILL.md),
  [physics & locomotion](../mirai-physics/SKILL.md),
  [animation](../mirai-animation/SKILL.md), [abilities](../mirai-abilities/SKILL.md),
  [vfx, AI minds & terrain](../mirai-world/SKILL.md),
  [networking](../mirai-networking/SKILL.md).

## Workflow

1. Import `mirai:core`, the `engine/*` libraries, the `runtime` parts of the active plugins and
   `std/*`, with aliases (`inp`, `cam`, `scene`, `spawn`, `phys`, `loco`); never `editor`, `cook/`
   or the `editor/` part of a plugin.
2. One flat component or storage per concept. What a function derives is `transient` (neither saved
   nor replicated); what must not travel the network is `local`.
3. The signature says what a function reads and writes. Data of another library that is not `shared`
   is asked to its owner ([requests](references/game.md#requests-and-events)).
4. Phase: simulation in `fixed`, camera and presentation in `late`, reading to draw in `render`.
5. Stage of `fixed` ([order](../mirai-core/references/generator.md#order)): gameplay goes in
   `intent` without saying so. What reacts to contacts or damage of the tick goes in `react`, and
   what it pushes there to `Destruct_Requests` breaks in the same tick. What only the server or a
   single-player game decides carries `server`, instead of asking `core.Network`.
6. `time.dt` in `fixed`; `frame.dt` and `frame.alpha` elsewhere (in the editor loop `time.dt` is 0).
   A sound or a message is a request its library serves once, also through a rollback: the game does
   not check `time.resimulating` for them.
7. Runtime prefab: `scene.spawn(spawner,path_or_id,...)`, finished in the same function with
   `core.commands_put` ([scene](references/libraries.md#scene)).
8. Code names an asset by its path (`scene.spawn`, `audio.play`, `host.assets_id`); data holds its
   `base.Asset_Id`. A literal path that names no asset fails the build, and the game ships what its
   literals name ([assets](../../../docs/game/assets.md)).

## Invariants

- **A library is the only writer of its data**; the rest is asked. `engine/input` writes
  `Seat.body`; `engine/camera` the views, the cameras that follow and the `Move_Input` of the bodies
  seats drive; physics the `Transform` of bodies; locomotion the move of characters.
- **Input arrives through actions** (`@(actions)` enums read with `inp.Input_Of(E)`), never keys.
  The menu is the `Menu` action of the engine (`gui.menu_pressed`); pausing and freeing the mouse
  are of `UI_Screen` (`pause`, `input=.Modal`), never game code.
- **A player is a seat**, of this machine or of a connection, without telling them apart. Any entity
  can be driven. The mover alone turns the body toward its look. Player bodies appear at
  `Spawn_Point`s, not through game code ([control](references/control.md#seats)).
- **Interaction ranks every candidate together** (direct hits, cone, proximity, providers) by
  priority, and a direct hit wins ties. A plugin adds its own with a
  `@(storage,life="host",shared)` that holds a `scene.Interaction_Provider`.
- **A zone is a `Volume`, which is only a shape, plus a component with its `Zone`**; the base value
  is the unbounded one ([volume](references/libraries.md#volume)). Rules of a level are components
  of a root entity, so they replicate and save: `@(storage,scene)` does not exist.
- **What cannot be done is a problem of an entity**, `core.report` with how to fix it, not a counter
  ([problems](../mirai-core/references/core.md#problems)).
- **The server decides, in `fixed`**; a client only applies to what it owns (`core.owned`).
- Inventory counts for UI come from `@inventory.<slot>` and `@inventory.count.<item>`, never from a
  copy of the game.
- A change in `engine/*` updates its section here, `demo/`, `demo/tools/content` and `templates/` in
  the same task.

## Verification

- Types: `mirai check demo/game -collection:plugins=plugins`, `mirai check templates/game/game`,
  and `mirai check demo`.
- Scene, save, render, volume & audio: `mirai test engine/scene engine/save engine/render
  engine/volume engine/audio --no-gpu` (plus `mirai test audio` for mixer filters/reverb).
- Input, seats, cameras & spawn: `mirai test engine/input engine/camera plugins/spawn/runtime
  --no-gpu` and `mirai test std/input`.
- Plugins: `mirai test plugins/inventory/runtime plugins/cinematics/runtime
  plugins/vehicles/runtime plugins/modular/runtime --no-gpu`; active character resume/layers in
  `mirai test plugins/locomotion/runtime plugins/animation/runtime --no-gpu`; multiplayer mounts
  and aim in `mirai test plugins/multiplayer/runtime --no-gpu`.
- GPU extraction/visuals: [rendering verification](../mirai-rendering/SKILL.md#verification).
- Demo & templates: [demo verification](references/demo.md#verification),
  `templates/game` headless (`--no-gpu --frames 120`), and
  [generated content](references/demo.md#generated-content) after demo asset edits.
