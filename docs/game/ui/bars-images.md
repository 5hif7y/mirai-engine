# Bars, gauges and images

Use a [UI document](writing-ui.md) to bind game data and a [style](styles.md) to draw it.

## Bars

A `Progress` draws its `fill` over its `track`. Bind the number the game already stores. The
default runs from 0 to 1. Set `range` to `[empty, full, 0]` for other units. The first two
values must increase. The last is zero because a bar has no input step.

```json
{"kind":"Progress","bind_value":"Player.health","range":[0,100,0],"style":"bar"}
```

Here 25 fills a quarter of the bar. A value above 100 shows a full bar and leaves health
unchanged. Use a ratio when the maximum changes during play.

`fill_mode` defaults to `right` and also accepts `left`, `down`, `up`, `center` or `radial`.
`radius` rounds the corners and `stroke` draws the edge.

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
draws it half transparent. `shadow`, `radius`, `stroke` and `program` work as on a `Box`.
