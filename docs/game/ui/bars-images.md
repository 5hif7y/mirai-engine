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
