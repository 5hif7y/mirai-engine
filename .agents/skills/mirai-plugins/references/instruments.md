# Instruments

## Binding and painting

The `instruments` runtime registers named `Draw` painters. Put their plain values in a component or
storage and bind one field per node. The game owns readings, time and thresholds. The structs are in
`plugins/instruments/runtime`.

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

Angles are degrees clockwise from the top. With both bounds at zero a value is normalized; otherwise
`min < max`. Values saturate, and bad bounds or a reading that is not finite give zero. **Bind the
exact type:** only size and alignment are checked, so another type of the same size draws garbage
and one of another size draws nothing.

| Draw name | Bound type | Behavior |
| --- | --- | --- |
| `instruments.gauge` | `Gauge` | Signed sweep between `start_deg` and `end_deg`, up to one turn; equal angles mean -135 to 135. `warning` starts a band at a fraction. |
| `instruments.compass` | `Compass` | Centered on `heading_deg`, showing `span_deg` (120 by default) and up to 32 absolute `markers`. |
| `instruments.scale` | `Scale` | Centered on `value`, increasing right or up (`vertical`). |
| `instruments.radar` | `Radar` | Contacts have angle, normalized `range`, `intensity` and `age`. The game advances ages; `persistence` fades them over that many seconds. |
| `instruments.waveform` | `Waveform` | Newest sample at the right. |
| `instruments.progress_ring` | `ProgressRing` | `segments` divides it, the last one partly filled. |
| `instruments.status_light` | `StatusLight` | `Off`, `OK`, `Warn` or `Alert`. |

`push_contact` and `push_sample` overwrite the oldest entry when full (64 contacts, 256 samples) and
reject values that are not finite.

## Styling

`border` is the stroke width. The first corner radius sizes hubs, markers, pointers and contacts,
and rounds arc caps.

| Painter | Style roles |
| --- | --- |
| Gauge and progress ring | `fill` face, `track` empty arc, `mark` progress, `stroke` ticks, `knob` needle and warning |
| Compass and scale | `fill` background, `stroke` ticks, `mark` pointer and dots, `knob` triangles, `track` bars; text style for labels |
| Radar | `fill` face, `track` inner rings, `stroke` rim, `knob` sweep, `mark` contacts |
| Waveform | `fill` background, `mark` trace, `track` area |
| Status light | `stroke` border, `track` off, `mark` OK, `knob` warn, `fill` alert |

Run `mirai test plugins/instruments/runtime --no-gpu`, and `mirai ui check --project P` for a
project's bindings.
