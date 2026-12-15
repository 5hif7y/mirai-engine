---
name: mirai-gameplay
description: Write games with the game libraries of `engine/scene`, `engine/volume`,
  `engine/render`, `engine/input`, `engine/camera`, `engine/audio`, `engine/gui` and `engine/save`,
  with the plugins `spawn`, `spawn_physics`, `cinematics`, `streaming`, `inventory` and `modular`.
  Covers per-zone values (gravity, wind, reverb, view and fog volumes), runtime prefabs,
  action-based input, player seats, driving bodies and cameras, spawn points, saves (slots,
  autosave, checkpoints), cinematics, section streaming, inventory, equipment, crafting, named
  tags, interaction (focus, use and hold of targets, aim), debug draw, mounts and vehicles (boats,
  submarines, turrets), modules that join at ports and flood (bases, dry rooms), the `demo`
  project, and the game templates. Use when writing game code against
  those libraries, building a game from a template, or looking for where a game feature lives
  (enemies, NPCs and mining games are in `mirai-world`, attacks and skills in `mirai-abilities`).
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

1. Import `mirai:core`, the `engine/*` libraries and the `runtime` parts of the active plugins with
   aliases (`inp`, `cam`, `scene`, `spawn`, `phys`, `loco`, `multiplayer`), `mirai:host` if the
   application is needed, and `std/*`. Never `editor`, `cook/` or the `editor/` package of a
   plugin.
2. One component or storage per concept, flat. What a function derives (cursors, `ready`, `held`)
   is `transient` (not saved or replicated); what must not travel over the network is `local`.
3. The signature declares what the function reads and writes. A table owned by someone else that
   is not `shared` is not written: a request is sent to its owner (`core.place`,
   `phys.set_velocity`, `destruct.damage`, `inp.drive`, `save.request_save`, `scene.spawn`,
   `multiplayer.send`).
4. Phase of the function: simulation in `fixed`, camera and presentation in `late`, own interfaces
   in `ui`, reading to draw in `render`.
5. Stage of `fixed` ([order](../mirai-core/references/generator.md#order)): gameplay goes in
   `intent` without saying so. Before it, in `begin` and `input`: the network, the seats and their
   actions, spawns, who drives what, and the `Move_Input` of whoever drives a seat; after it, in
   `apply`: the camera of the focused player, spawns and animation preparation.
   In `simulate`, physics feeds the current body motion to animation sampling.
   - Root motion that moves a body (`animation_physics.Root_Motion_Body`, action `body_move`, the
     climb of a mantle) becomes layered moves in `stage="apply"` from the pose sampled on the
     preceding tick; the feet ground by themselves from `Character_State.standing`.
   - A game that reacts to contacts or damage of the tick goes in `stage="react"`; what it pushes
     to `Destruct_Requests` there breaks in the same tick.
   - What only the server or a single-player game decides carries `server` instead of asking
     `core.Network` ([attributes](../mirai-core/references/generator.md#attributes)).
6. `time.dt` (`core.Time`) in `fixed`; `frame.dt` and `frame.alpha` (`core.Frame_Time`) in
   `frame`/`late`/`render`; in the editor loop `time.dt` is 0. An effect that is not simulation is
   a request its library serves once: a sound is pushed with `audio.play(sounds, ...,
   by=entity)`, which a rollback that replays the tick (`time.resimulating`) does not play twice
   but plays when only the corrected tick asks it, like `multiplayer.send`; the game does not ask.
7. Runtime prefab: `scene.spawn(spawner, path_or_id, ...)` with `core.Commands`; its rows wait
   until the end of the function and are finished with
   `core.commands_added`; a prefab not loaded yet reports that its root is pending
   ([scene](references/libraries.md#scene)). A `transient=true` spawn has no persistent
   `Id`. A [save](references/libraries.md#save) gives it a temporary identity in the document.
8. Game code names an asset by its path in the assets wherever a call takes one (`scene.spawn`,
   `scene.request`, `audio.play`), and a field it fills by
   `host.assets_id`; data fields hold its `base.Asset_Id`. A path literal of the project's code
   that names no asset fails `build`, `edit`, `play` and `check` where it is written, and the game
   ships what the literals of its game code name ([assets](../../../docs/game/assets.md)).

## Invariants

- **Flat data, no dynamic ownership in components.** A storage may have dynamic arrays if it
  provides `<snake>_copy` and `<snake>_free` or if `core.value_copy`/`value_free` suffice (dynamic
  arrays and slices; not maps or pointers).
- **A library is the only writer of its own data.**
  - `engine/input`: `Seat.body`. `engine/camera`: `render.View_Camera`, `Camera_Follow`, the lens
    derived follow state, the lens and `Transform` of each following camera and the
    `Move_Input` of the bodies the local seats drive; a mode is requested with `cam.camera_mode`.
  - `physics`: `Transform` of the bodies; locomotion, the `Character_Move` of the characters (in a
    custom mode, the one its owner claims it with).
  - `animation_sample`/`animation_advance`: buffers and results of `Playback`.
  - The rest is requested.
- **Input arrives through actions**, members of an enum `@(actions)` of each library, with their
  kind and default bindings beside the enum (`<enum>_defaults() -> [E]inp.Action_Bindings`, by the
  naming rule of defaults; never a storage), read by member through `inp.Input_Of(E)`;
  nobody writes an action's number. What Project Settings > Input, `settings.set` or the player
  changes is the machine setting `Input_Settings`, layered like any setting.
  The menu of the game is the engine's `Menu` action (`gui.menu_pressed`); pausing and capturing
  the mouse are the engine's too (`UI_Screen.pause`, `input=.Modal`), never game code.
- **Expose inventory counts through the plugin.** `Inventory_UI` resolves `@inventory.0` and
  `@inventory.count.<item>` for the bound entity. Include equipment in totals. Resolve item
  records again when their generation changes. The game supplies labels and icons separately.
- **Rank interaction candidates together.** Compare direct Look hits, cone points, Proximity
  and spatial providers by priority. Prefer a direct hit on ties. Resolve the nearest target
  from `World_Hit.collider` and measure reach at the surface. Use the same collider ancestry for
  requested point sight checks. Keep third-person Look targets in front of the actor.
  Expose a spatial query as the default of a `@(storage,life="host",shared)` struct holding only
  `scene.Interaction_Provider`. The scene discovers it through `host.provider_is` on every
  world, including resimulation. Read the world's index without allocating in the query.
- **Finish contributing layers deterministically.** Use the highest priority explicit finish,
  then Zero, then the tighter Clamp. Drop that finish if an override drives the next tick.
- **Seats and movement.** A player is a seat (`inp.Seat`), of this machine or of a connection,
  without telling them apart; it carries its actions and the one link to what it drives
  (`Seat.body`); any entity can be driven, and the camera of a body is the active one under it,
  not one of what rides it (a body rides an `inp.Mount` while its seat drives a vehicle). The
  `Move_Input` of a body is one request for every driver: a move in the world and the yaw to face.
  The seat's comes from its actions toward the forward of the camera it sees (`camera_drive`); an
  AI or the game writes it for the bodies no seat drives. The mover turns the body toward its look
  at its own rate (locomotion: the `turn_speed` of its `Walk`, `Fly` or `Swim`), or as its root
  motion turns it (`Layered_Move.turn`); nobody else turns it. A mode of the engine (swimming,
  flying) is requested with `locomotion.set_mode`; a mode of the game is claimed with its move every
  tick it drives (`locomotion.claim_mode`). Player bodies appear at the
  `Spawn_Point`s with `players` on of the `spawn` plugin when a player prefab is named, not through
  game code; a point with `players` off serves what the game spawns (enemies) and never gives a
  seat its body. The number of local players is of the run ([control](references/control.md)).
- **Volumes: a shape only, one algorithm and an unbounded base value.** A `Volume` is a shape and
  its extents, nothing else. Gravity, wind, reverb, view and fog change per zone with a single
  algorithm: each value carries its `Zone` (blend, priority, whether it adds to or replaces what is
  below), and the base value is a value without bounds. An unbounded volume under a referenced
  section applies only inside the box of that section, read from its `Scene_Reference`. With
  physics a box or sphere `Volume` reports the bodies that go in and out: that event is the one
  way a zone tells the game something entered. No `@(storage,scene)`: level rules are components
  of a root entity, which are replicated and saved.
- **What draws the far shape of an entity is not unloaded with its section.** An entity with a
  `@(component,far)` component (a terrain, a foliage) stays on with what hangs from it, and the
  library that draws it keeps only its far shape, without colliders or the near part.
- `scene.spawn` and asset loading are transactions, and a spawn reads no file: what it needs that
  is not loaded is read in jobs and fills the root later.
- **What fails at runtime is a problem of an entity**, not a counter: a library that rejects a
  request or cannot do something calls `core.report` with the entity, a `library.cause` code and
  how to fix it, and `engine.diagnostics` lists it
  ([problems](../mirai-core/references/core.md#problems)). A game reports its own the same way.
- **Everything the server decides goes through `fixed` functions** that run on the server or
  without a network; a client only applies (`core.owned`: without `core.Remote`).
- When changing a library of `engine/*`, update its section of this skill and the consumers
  (`demo/` with its `tools/content`, `templates/`) in the same task.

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
