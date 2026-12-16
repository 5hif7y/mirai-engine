# Choosing a UI tool

| Player need | Mirai capability |
| --- | --- |
| Change HUD when leaving the cockpit | Bind a [Switcher](#player-context) to the player's mode. |
| Find an off-screen goal | Track an entity or point with a [WorldMarker](feedback.md#world-markers). |
| Send a lift to a floor | Put a [signal](feedback.md#button-signals) on a Button. |
| Read a gauge on a 3D instrument | Put a [World_Widget](hud-panels.md#on-a-mesh) on its mesh slot. |
| See a rear camera inside a screen | Give a `View` node a width and height. Set `bind_value` to an entity field pointing to the camera. |
| Read time or charge | Use [text formats](#display-formats) for seconds, percentages and counts. |
| Track moving dots on a map | Paint circles and lines in a [Draw](hud-panels.md#custom-drawing) callback. |
| Recognize a static icon | Give an `Image` an inline [SVG path](controls.md#vector-images). |
| Repeat a control with different data | Import a [widget template](styles.md#widgets) with `use` and expose `params`. |
| Find the right input | Pair a [Prompt](bars-images.md#action-prompts) with a verb or use `Action_Bar` for visible buttons with actions. |

## Display formats

Keep numeric values in game data. Use the suffix inside each placeholder to format the display.
These examples assume numeric fields on a game component named `Run`.

| Text | Input | Display |
| --- | --- | --- |
| `{Run.seconds:mm:ss}` | 87 | 01:27 |
| `{Run.seconds:hh:mm:ss}` | 3687 | 01:01:27 |
| `{Run.charge:%0}` | 0.75 | 75% |
| `{Run.depth:1} m` | 4.26 | 4.3 m |
| `{Run.count:one=# lap\|other=# laps}` | 2 | 2 laps in English |

## Player context

Preview each mode by changing `$mode`. In play bind the `Switcher` to the player's mode field.
Give every possible mode a matching child name. Keep the pump reading on the
[console](look.md#diegetic-console) where the player can use it.

```json
{
  "state":{"mode":"Diving","speed":6,"air":87},
  "nodes":[{"kind":"Switcher","bind_value":"$mode",
    "float":{"to":"Safe","offset":[24,24]},"children":[
      {"kind":"Text","name":"Piloting","text":"{$speed:1} m/s"},
      {"kind":"Text","name":"Walking","text":"Pier 4"},
      {"kind":"Text","name":"Diving","text":"AIR {$air:mm:ss}"},
      {"kind":"Box","name":"Exploring"}
    ]}]
}
```

The empty exploration page leaves the landscape clear. For a menu that captures input, use
a [modal screen](../ui.md#screens) with its own [page history](expressions.md#page-history).
