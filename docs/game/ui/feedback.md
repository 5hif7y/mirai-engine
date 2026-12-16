# Interactive HUDs and world panels

## World markers

Put a `WorldMarker` on a `UI_Screen` to track a destination in the player's camera view.
For example, give the HUD a `Route.airlock` field of type `core.Entity`.

```json
{"kind":"WorldMarker","bind_target":"Route.airlock","text":"Airlock",
 "world_offset":[0,1,0],"show_distance":true,"clamp_to_screen":true,"margin":16,
 "max_distance":150,"fade_distance":20,
 "look":{"color":"#d6fff2","variants":{"offscreen":{"color":"#ffbb60"}}}}
```

- Use exactly one path. `bind_target` follows the entity's `World_Transform`.
  `"bind_position":"Route.point"` reads a `[3]f32` world point instead. Missing transforms,
  stale handles and nonfinite points hide the marker.
- `world_offset` adds meters in world axes. `show_distance` rounds the camera distance to
  whole meters. A positive `max_distance` limits range. `fade_distance` fades the marker over
  the last part of that range, here from 130 to 150 meters.
- Use `image`, `bind_image` or a [vector](controls.md#vector-images) for a custom icon.
  The default is a target symbol. The label takes the usual `text` or localized `key`.
- Off-screen and behind-camera points disappear unless `clamp_to_screen` is true. Then the
  marker stays inside the player's viewport by `margin` layout units, uses the `offscreen`
  style variant and replaces the icon with an arrow. Directly behind the camera it points down.

## Button signals

A `Button` on a HUD or [world panel](hud-panels.md#world-panel) can send a
[scene signal](../core/signals.md) on click. To send a lift to point 2, bind an entity field
and name the mover receiver by its numeric component ID.

```json
{"kind":"Button","text":"Level 2","bind_target":"Console.lift",
 "signal":{"action":"Activate","component":1,"index":2}}
```

Use `Activate`, `Deactivate`, `Toggle` or `Reset`. Only `Activate` accepts an optional nonnegative
`index`, including 0 for the origin. Omit `component` for the default receivers. Omit
`bind_target` to address the screen's bound entity or the world widget itself. A stale or empty
entity field sends nothing. The button still reports `Clicked`. The scene dispatches queued
signals in the fixed apply stage, so a paused game handles them when ticks resume.

A captured mouse aims at the center of the player's view. In `play.step`, leave the pointer
unplaced to aim there too. Hold `mouse_buttons` for the press and leave it empty for the release.

## Contextual prompts

For a changing interaction, replace `action` with `bind_action`. The path must supply text or an
enum naming an input action. An empty name collapses the prompt. Set `hold` in seconds to show
hold progress for the current action.

```json
{"kind":"Prompt","bind_action":"Interaction.action","hold":0.75,"height":24}
```

## Reacting to a value

```json
{"animations":{"drain":{"value":[0,1],"seconds":0.3,"ease":"Quad_Out"}},
 "nodes":[{"kind":"Progress","bind_value":"Ship.hull","events":{"on_decrease":"drain"}}]}
```

Each visible copy starts watching its numeric `bind_value` on first display. Later samples can
trigger `on_increase` or `on_decrease`, falling back to `on_change` when that direction has no
clip. Reactive `value` keys from 0 to 1 interpolate from the displayed value to the new sample,
even if a second change interrupts the first clip.

To flash only when entering danger, set `"bind_watch":"Ship.hull < 0.2"` and
`"events":{"on_increase":"flash"}` on the node. Define `flash` as an opacity or color clip.
The watch expression replaces the sample used by these events.
