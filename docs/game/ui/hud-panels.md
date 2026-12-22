# HUD and world panels

## HUD

[Health](../character/abilities.md) is an attribute of the screen's entity, and the template already
counts hits in digits and cells. Save this [document](writing-ui.md) as `hud/hud.ui`.

```json
{"use":["menu/theme.ui"],"nodes":[
  {"kind":"Box","style":"chip","direction":"column","width":300,"padding":18,"gap":8,
   "float":{"to":"Safe","offset":[16,16]},"children":[
    {"kind":"Rich_Text","style":"chip_value","text":"{Status.message}",
     "bind_visible":"Status.message != \"\""},
    {"kind":"Box","width":"grow","align_y":"baseline","justify":"space_between","children":[
      {"kind":"Text","style":"chip_label","text":"HEALTH"},
      {"kind":"Text","style":"counter","text":"{@ability.health:0} / {@ability.max.health:0}"}]},
    {"kind":"Progress","style":"tally","bind_value":"@ability.health / @ability.max.health"}]}]}
```

Put `UI_Screen` and its data on one entity. A zero maximum shows an empty bar.

```json
{"method":"scene.write","params":{"entities":[{"name":"Hud","components":{"Status":{},
 "UI_Screen":{"asset":"hud/hud.ui"},
 "Ability_User":{"attributes":[{"attribute":"health","base":100,"max":100}]}}}]}}
```

- Bind a world storage or a component on the screen entity. Set `UI_Screen.entity` to follow
  another entity. Paths can index arrays (`Hotbar.slots.2.count`) or follow entity references
  (`Hero.target.Wallet.coins`). For records see [localized titles](expressions.md#records-and-text).
- `{Player.depth:0} m` rounds to whole meters, `{Audio.master:%0}` shows 0.75 as 75%, and
  `{Status.hits:one=Hit|other=Hits}` chooses the label.
- Float against `Safe` to avoid notches or `Surface` for the full window. Percentage and `grow`
  sizes use that area. Screens on a seat or its body appear only for that player. Other screens
  cover the window unless `player` selects a view.
- Repeat a node with `List` and `bind_items`. Set `bind_key` to a unique ID so focus, state and
  transitions follow reordered items. Arrays of entities already have a key.
- Set `clip` on a bounded `List` or put it directly in a matching `Scroll`. A `Column` can mix row
  heights and a `Row` can mix widths. Use `Grid` or equal-width `Wrap` for tiles. The list samples
  up to 32 items, builds visible rows and one neighbour each side, then updates its scrollbar
  estimate as new rows appear.

## HUD craft and verification

- Pair `"mono"` digits with semibold labels or a [display face](bars-images.md#display-fonts)
  from `plugins/fonts`. Try `"letter_spacing":0.1` on capitals. Use a baseline row with
  `space_between` to keep changing values flush right without padding the label with spaces.
- Draw icons with an inline [`vector`](controls.md#vector-images). For a reticle, center an
  `Image` on `Safe` and leave the aim point clear between four short strokes. Pair verbs with
  a [Prompt](bars-images.md#action-prompts) like `{"kind":"Prompt","action":"use"}` so the hint
  follows remapping and device changes.
- Run `mirai ui check --project .`. With `ui_inspector` and a GPU editor session, capture the
  [tactical HUD](look.md#tactical-hud) saved as `hud/power.ui` over bright and dark scenery.

```json
{"method":"ui.capture","params":{"asset":"hud/power.ui","background":"Scene",
 "size":[1280,720],"seconds":0.75,"path":".mirai/captures/power.png"}}
```

Inspect the PNG at actual size for clipped glow, merged cells and safe margins. Compare with
`seconds` set to 0 to check both ends of the [pulse](look.md#warning-and-danger). Captures use
sample data. Verify live values and prompts in Play.

## Custom drawing

A `Draw` node reserves space for a widget. Name its procedure in `draw` and data in `bind_value`.

```json
{"kind":"Draw","draw":"minimap","style":"map","bind_value":"Minimap","width":160,"height":160}
```

```odin
@(component)
Minimap :: struct {marks:[16][2]f32, count:i32}
@(draw="minimap")
minimap_draw :: proc(ctx:^ui.Context, node:ui.Draw_Node) {
    ui.draw_rounded(ctx, node.rect, 6, node.fill)
    marks, ok := ui.draw_value(node, Minimap)
    if !ok {return}
    r, dot := node.rect, node.mark
    for at in marks.marks[:marks.count] {ui.draw_circle(ctx, {r.x, r.y} + at*{r.w, r.h}, 3, dot)}
}
```

Draw only from the node's rect, style and bound data; frame steps trigger redraw and clips apply.
`node.radius` is per corner (negative values are `chamfer` cuts for `ui.draw_rounded_corners`). A
missing procedure fails `mirai ui check` and reports `gui.draw`.

## World panel

A `World_Widget` binds its own entity first, so many panels can share one `.ui`.

```json
{"method":"scene.write","params":{"entities":[{"name":"Sign","position":[-3,1.6,2],"components":{
 "World_Widget":{"asset":"arena/sign.ui","size":[220,70],"scale":0.01,
  "facing":"Billboard_Upright","pivot":"Bottom_Center"},
 "Status":{"message":"Hit the wall"}}}]}}
```

- `scale` is metres per layout unit. Use `sizing=.Screen` for constant size at any distance.
- `Billboard` faces the screen, `Billboard_Upright` turns about up and `Fixed` faces local -Z.
- `depth_test` hides panels behind the scene. `passive` lets the pointer through.
- Players see the nearest panels. Use `preview` to see them outside Play.

## On a mesh

`target=.Mesh` draws a [console](look.md#diegetic-console) on material `slot` with scene fog and
lighting. Set `pixels` in texels per layout unit and `emission` in nits.

## Input

`Interactive` accepts focus, keys and actions unless a screen takes input. Gamepads and captured
mice aim at view center. `Passive` receives only the pointer.

## Troubleshooting

- `gui.overflow` in `engine.diagnostics` names a full buffer or limit. Eligible buffers grow
  between frames. If it persists, reduce nesting or hide unused screens and distant panels.
- Missing components hide the widget and produce `gui.bind`. `Hidden` hides screens and panels.
- A `Menu` or `Modal` takes seat actions. Use `Passive` for a HUD.
