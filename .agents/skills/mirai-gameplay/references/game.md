# Write a game

How to write one is in [the docs games read](../../../../docs/game/core.md), with a whole
third-person game in [third-person](../../../../docs/game/third-person.md). Live examples:
[`templates/empty/game`](../../../../templates/empty/game/game.odin),
[`templates/game/game`](../../../../templates/game/game/game.odin) and
[`demo/game`](../../../../demo/game).

## Requests and events

A library owns its data and takes requests in a queue
([queues](../../mirai-core/references/core.md#queues-and-references)):

| To | Ask | In |
| --- | --- | --- |
| Push or move a body | `phys.set_velocity`, `apply_impulse`, `move_kinematic` | `^phys.Body_Requests` |
| Teleport anything | `core.place` | `core.Placer` |
| Dash, wind, change of mode | `locomotion.add_move`, `set_mode`, `claim_mode` (every tick it drives) | `^locomotion.Locomotion_Requests` |
| Throw or knock back a character | one `locomotion.launch`, never a mode plus a move plus a velocity | `^locomotion.Locomotion_Requests` |
| Break or cut | `destruct.damage`, `slice` | `^destruct.Destruct_Requests` |
| Drive, release, block actions | `inp.drive`, `release`, `focus`, `input_block` | `^inp.Seat_Requests` |
| Change the camera, or its mode | `cam.camera_override`; `cam.camera_mode` | `^cam.Camera_Requests`; `^cam.Camera_Changes` |
| Make a body appear | `spawn.spawn`, `respawn` | `^spawn.Spawn_Requests` |
| Make a prefab | `scene.spawn`, which gives the root | `scene.Spawner` |
| Play a clip or cinematic | `anim.animation_command` | `^anim.Animation_Requests` |
| Change scene | `scene.request`, `request_path`, `request_restart` | `^scene.Scene_Requests` |
| Save or load | `save.request_save`, `request_load` | `^save.Save_Requests` |
| Send a message | `multiplayer.send` with a `@(net_message)` | `^multiplayer.Net_Outbox` |

Events (`phys.Physics_Events`, `destruct.Destruct_Events`, `gui.UI_Events`, `anim.Animation_Events`,
`save.Save_Results`, `scene.Scene_Results`, `multiplayer.Net_Connections`) arrive through
`core.Ref(...)`, once to each step. To get them in the tick they happen, the step runs in their
stage or later: `react` for physics, destruction and animation
([order](../../mirai-core/references/generator.md#order)). A message arrives in its `core.Inbox(T)`.

## Game code style rules

- One file per topic. Constants of gameplay have a name, with the unit in it or in the tag
  (`unit=m`).
- Import only `core`, `host`, `engine/*`, the `runtime` parts of active plugins, `ui`, `audio`,
  `asset`, `platform` (for the mouse) and `std/*`.
