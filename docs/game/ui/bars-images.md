# Bars, gauges and images

Use a [UI document](writing-ui.md) to bind game data and a [style](styles.md) to draw it.

## Bars

A `Progress` draws its `fill` over its `track`. Bind the number the game already stores. The
default runs from 0 to 1. Set `range` to `[empty, full, 0]` for other units. The first two
values must increase. The last is zero because a bar has no input step.

```json
{"kind":"Progress","bind_value":"@ability.health","range":[0,100,0],"style":"bar"}
```

Here 25 fills a quarter of the bar. A value above 100 shows a full bar and leaves health
unchanged. Use a ratio when the maximum changes during play.

`fill_mode` defaults to `right` and also accepts `left`, `down`, `up`, `center` or `radial`.
`radius` rounds the corners and `stroke` draws the edge.

## Segments

Set `segments` on a linear bar or its style. The node wins. Zero and one give a continuous bar.
Counts from 2 to 255 draw separate cells with a small gap. Only whole cells light up. With
eight cells, a value of 0.49 lights three and 0.5 lights four. Any value above empty lights at
least one cell, so only zero shows an empty bar. Radial gauges stay continuous.

```json
{"kind":"Progress","width":240,"height":14,"segments":8,"bind_value":"Player.charge",
 "look":{"fill":"#70ffd4","track":"#19394a","chamfer":[0,3,0,3]}}
```

Use one cell per unit of a fixed resource and set `range` to its capacity. Allow several pixels
per cell at the smallest window size. See the [tactical HUD](look.md#tactical-hud).

## Plugin values

Enable the matching plugin and use its read-only paths on the bound entity outside list rows.
For example, a screen on a player with health, a dash ability and an inventory can show

```json
{"nodes":[
  {"kind":"Progress","bind_value":"@ability.health / @ability.max.health","range":[0,1,0]},
  {"kind":"Text","text":"HP {@ability.health}   Tea {@inventory.count.tea}"},
  {"kind":"Text","text":"Dash {@ability.cooldown.dash:1}","bind_visible":"!@ability.active.dash"}
]}
```

- `@ability.health` and `@ability.attr.health` read the current attribute by its declared name.
  Before the first local values exist, the player sees the starting base within its limits.
  `@ability.max.health` reads the maximum configured on that user.
- `@ability.active.dash` tests whether `dash` is running. `@ability.cooldown.dash` gives the
  remaining seconds, or zero when ready. `@ability.cooldown_total.dash` gives its configured
  seconds. `@ability.cooldown_ratio.dash` gives the fraction remaining from 0 to 1, or zero
  when there is no cooldown.
- `@ability.charges.dash` gives the number of whole uses the current attributes can pay for
  upfront. It ignores cooldowns and ongoing costs and reads zero for a free ability.
- `@inventory.0` reads the first stack size. Slots 64 through 71 are equipment.
  `@inventory.count.tea` totals that item across the [inventory](../core/inventory.md),
  including equipment. These paths return counts. Bind labels and icons to the game's own
  text and texture fields.

Use a unique row name for each referenced ability or item. Quote names containing spaces or
hyphens in expressions, as in `@inventory.count.'Green Tea-II'`. This keeps subtraction unambiguous.
`mirai ui paths hud.ui charge Value @ability` lists paths for a node named `charge`.
`mirai ui check` checks names against the project's records. Play looks up the row again
whenever those records change.

## Gauges

Set `fill_mode` to `radial` for a ring with a width of `border`, or a disc without one.

```json
"styles": {"depth": {"fill": "#30c0ff", "track": "#ffffff33", "fill_mode": "radial",
  "border": 10, "radius": 5, "arc_start": -0.375, "arc_sweep": 0.75}}
```

- `arc_start` counts turns clockwise from the top. `0.25` starts on the right. `arc_sweep`
  gives the length in turns. A negative sweep runs counterclockwise. The default is one
  full turn. The example leaves a gap at the bottom.
- `radius` makes the ends of the ring round, those of the track and those of the fill.
- For a counterclockwise sweep use `"arc_sweep": -1`.

## Images

An `Image` uses `fit` for placement and `fill` for tint. The default white preserves the image.
Use `"look": {"extends": "icon", "fill": "#ff8000"}` for an orange icon or `bind_tint` for
linear RGBA floats or display RGBA bytes. The tint multiplies color and alpha, so `#ffffff80`
draws it half transparent. For a texture, use `radius` or `chamfer`
to shape its outline, then add `stroke` and a [glow](styles.md#tokens-and-styles). Nine-slices
keep their own corners. For a small icon use an [inline SVG path](controls.md#vector-images).

## Action prompts

Use the action name from your input bindings. A `Prompt` follows rebinding and the active input
device. Mirai draws keyboard caps, mouse buttons and gamepad symbols without a texture pack.
Set `UI_Settings.prompts` to use a `.prompts` pack and `prompt_images` for individual overrides.

```json
{"kind":"Box","direction":"row","align_y":"center","gap":8,"children":[
  {"kind":"Prompt","action":"jump","height":24},
  {"kind":"Text","text":"Jump"}
]}
```

Use [`bind_action`](feedback.md#contextual-prompts) for a changing action or `Action_Bar` for
visible buttons with actions. A prompt without a binding takes no space.

## Display fonts

For display faces, add `"fonts"` to `plugins` in `project.mirai`. Set `font` to the asset path,
for example `"font":"plugins/fonts/space_grotesk.font"`. Each face is a separate asset.

| Path under `plugins/fonts/` | Face | Example |
| --- | --- | --- |
| `chakra_petch.font` | Chakra Petch SemiBold | Instrument labels |
| `barlow_condensed.font` | Barlow Condensed SemiBold | Narrow scoreboards |
| `cinzel.font` | Cinzel SemiBold | Chapter titles |
| `space_grotesk.font` | Space Grotesk Medium | Menu headings |
| `silkscreen.font` | Silkscreen Regular | Pixel displays |
