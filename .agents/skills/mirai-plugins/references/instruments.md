# Instruments

## Binding and painting

Enable `"instruments"` in the project's plugin list. The runtime registers seven named `Draw`
painters. Put their plain values in a game component or storage and bind one field per node.
The game owns the readings, time and thresholds. Multiple nodes can read the same field.

```odin
import instruments "plugins:instruments/runtime"

@(component)
HUD :: struct {
    dial:instruments.Gauge,
    radar:instruments.Radar,
    wave:instruments.Waveform,
}

update_display :: proc(hud:^HUD,rpm,sample,bearing:f32) {
    hud.dial={value=rpm,max=6000,ticks=12,warning=0.85}
    instruments.push_sample(&hud.wave,sample)
    instruments.push_contact(&hud.radar,{angle_deg=bearing,range=0.6,intensity=1})
}
```

Example document for `mirai ui write`:

```json
{
  "styles":{"dial":{"fill":"#26231e","stroke":"#ecd59f","track":"#81765d",
    "knob":"#ce6d44","mark":"#d2af63","radius":5,"border":3}},
  "nodes":[{"kind":"Draw","draw":"instruments.gauge","bind_value":"HUD.dial",
    "width":160,"height":160,"style":"dial"}]
}
```

Angles are degrees clockwise from the top. For Gauge, ProgressRing and Waveform, leave both
bounds at zero for normalized values. Otherwise set `min < max`. Values saturate at either end.
Invalid bounds or nonfinite readings give zero progress. A missing binding, wrong byte size or
invalid rectangle draws nothing. Bind the exact type since `ui.draw_value` checks size and
alignment only.

| Draw name | Bound type | Behavior |
| --- | --- | --- |
| `instruments.gauge` | `Gauge` | Set `start_deg` and `end_deg` for a signed sweep up to one turn. Equal angles select -135 to 135. `ticks` gives 0–120 divisions. `warning` starts a band at a fraction strictly between 0 and 1. Modes are `Both`, `Arc` and `Needle`. |
| `instruments.compass` | `Compass` | Center on `heading_deg`. `span_deg` defaults to 120. Set `count` and up to 32 absolute bearings in `markers`, each with `angle_deg` and a `style` of `Dot`, `Triangle` or `Bar`. |
| `instruments.scale` | `Scale` | Center on `value`, increasing right or up (`vertical`). `step` defaults to 1, `divisions` to 10 and `major_every` to 5. Counts stop at 120. |
| `instruments.radar` | `Radar` | Set `sweep_deg` and 1–16 `rings`. Each contact has `angle_deg`, normalized `range` and `intensity`, and `age` in seconds. Advance ages in the game. Positive `persistence` fades contacts linearly to zero over that many seconds. |
| `instruments.waveform` | `Waveform` | Samples span the width, newest at right. Set `fill` to shade down to the lower bound. |
| `instruments.progress_ring` | `ProgressRing` | Starts at `start_deg`. Use 2–120 `segments` for a divided ring with a partially filled last segment. |
| `instruments.status_light` | `StatusLight` | `state` selects `Off`, `OK`, `Warn` or `Alert`. |

`push_contact` and `push_sample` reject nil destinations and nonfinite inputs. They overwrite
the oldest entry after 64 contacts or 256 samples. In either buffer the oldest entry is at
`first` and the next `count - 1` entries wrap at the array length. Clear both indices to reset.

## Styling

Set `border` for stroke width (one layout unit when absent). The first corner radius sizes
the gauge hub, compass markers, ruler pointer and radar contacts, and enables round arc caps
when positive. Rectangular backgrounds and lamps use all four corners, including chamfers.

| Painter | Style roles |
| --- | --- |
| Gauge and progress ring | `fill` face, `track` empty arc, `mark` progress, `stroke` ticks, `knob` needle and warning |
| Compass and scale | `fill` background, `stroke` ticks, `mark` pointer and dots, `knob` triangles, `track` bars. Set `font`, `size`, `color` and text effects for labels. |
| Radar | `fill` face, `track` inner rings, `stroke` rim, `knob` sweep, `mark` contacts |
| Waveform | `fill` background, `mark` trace, `track` area |
| Status light | `stroke` border, `track` off, `mark` OK, `knob` warn, `fill` alert |

Run `mirai test plugins/instruments/runtime --no-gpu` for geometry, styles, bounded buffers
and hostile data. Check project bindings with `mirai ui check --project P` after building.
