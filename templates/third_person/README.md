# Third-person level: robot hero, guards, platforms, checkpoints, saves

A small level from its start to its end, made only with the public API of the engine, to copy
from: run and jump over the islands, ride the ferry, fight the guard, raise the bridge, climb,
raise the stairs, cross the sliders and reach the star. It is played in the scene
`assets/level/main.scene`.

| Keys | |
| --- | --- |
| W A S D, left stick | Run |
| Mouse, right stick | Turn the camera |
| Space, South | Jump: hold it to go higher |
| Left button, West | Spin attack |
| Esc, Start | Pause |

## Where each thing is

| You want to change | It is in |
| --- | --- |
| How the hero moves, its camera, its health | `assets/hero/Hero.prefab`: `Walk`, `Camera_Follow`, `Ability_User` |
| How a guard moves, sees, its health | `assets/hero/Guard.prefab`: `Walk`, `Perceiver`, `Ability_User` |
| An attack: its times, what it plays, its sounds | `assets/hero/abilities.records`: `spin`, `strike`, `hit`, `death` |
| What an attack hits: its reach, damage and push | `assets/hero/hits.records` |
| Which button starts it, what interrupts it | `assets/hero/kits.records` |
| When a guard waits, chases and strikes | `game/guard.odin` |
| What a coin, a checkpoint, a fall and the star do; what a death does | `game/game.odin` |
| Menus: new game, continue, pause, the end | `game/shell.odin`, `assets/menu/*.ui` |
| The bars, the coins and the prompts | `assets/hud/hud.ui`, `assets/hud/guard.ui` |
| Which clip plays when, the actions, the footsteps | `assets/hero/robot.character`, in the editor |
| The clips of the robot, the props and the sounds | `tools/content`, run by `mirai content .` |

## How it works

- **Health** is an attribute of `Ability_User`. An attack is an ability whose window holds a hitbox,
  whose effect takes health from who has its `target_tags`. The interfaces read it with
  `@ability.health`: no code copies it. The hit gives the hero the status `hurt` for a second,
  which blocks the next one; `dead` blocks them all, so nothing interrupts a death.
- **Telegraph:** the first 0.6 s of `strike` hold no hitbox. The clip raises both fists and heats
  the `Material_Values` of the guard, and the window plays `alert.sound`.
- **Death:** a blow and a fall both empty the health. `Depleted` starts the ability `death` of the
  `Mortal`; when it completes, a guard goes and the hero loads the checkpoint.
- **Checkpoint:** touching one heals the hero and calls `save.request_checkpoint`, which keeps the
  world: the coins of the `Hero`, those left, the guards and where each platform is. CONTINUE in
  the main menu loads the same one.
- **Guards** go after whom they see within 8 m of their post (`LEASH`) and walk back to it.
  `Nav_Bounds` keep the navmesh to the islands where they fight, and `settings.mirai` loads all of
  it (`Navigation_Settings.resident` 0).
- **Platforms** are a `Mover` on a kinematic body: the ferry, the lift and the sliders loop, the
  bridge and the stairs wait for their plate.
  The coins and the star turn with one too.
- **Triggers:** the `Signals` of the plate, a `Volume`, raise the bridge or the stairs and
  light the lamp; those of a checkpoint raise its flag. No code.
- **Footsteps** are the marker `step` of the clip `Run`, which the `.character` gives a sound.

## Tests

`mirai play test .` plays `tests/scenarios`: `reach_end` crosses the level, `respawn` falls and
comes back to the checkpoint with its coins, `guard` takes a blow and kills the guard, `save_load`
quits to the menu and continues.

The robot is an original asset of Mirai, with no third-party content. Import it again with
`mirai import assets/hero/robot.glb --front negative_z`: its bones name their sides as seen from
its front, which the automatic front takes for a robot that looks back.
