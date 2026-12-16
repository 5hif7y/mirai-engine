# HUD and world panels

When seated at a console, put gauges on the display the player faces. Use a `World_Widget`
on its material slot. The [console example](look.md#diegetic-console) includes a switch.
Reserve the screen HUD for information the player needs while looking away.

## HUD

Pair a [Prompt](bars-images.md#action-prompts) with a verb or a [vector](controls.md#vector-images).
The [tactical HUD](look.md#tactical-hud) pairs a segmented meter with monospaced digits.

```odin
@(component)
Status :: struct {message:[48]u8 `mirai:"text"`, hits:i32, health,most:f32}
```

```json
{"name": "panel", "kind": "Box", "style": "chip",
 "float": {"to": "Safe", "anchor": "Top_Left", "pivot": "Top_Left", "offset": [16, 16]},
 "children": [
   {"name": "message", "kind": "Text", "style": "chip_value",
    "text": "{Status.message}", "bind_visible": "Status.message != \"\""},
   {"name": "hits", "kind": "Text", "style": "chip_label", "text": "Hits {Status.hits}"},
   {"name": "health", "kind": "Progress", "style": "bar",
    "bind_value": "Status.health / Status.most"}]}
```

Use `text` for numbers and units. `{Player.depth:0} m` rounds to whole meters,
`{Audio.master:%0}` shows 0.75 as 75%, and `{Status.hits:one=Hit|other=Hits}` chooses
the label. Use `{Status.message}` for an existing string.

A zero maximum shows an empty bar. For a `core.Record(T)` reference, use `item.icon` and
`{t(item.title)}` to [read the row and localize its title](expressions.md#records-and-text).

Write the [UI document](writing-ui.md) and put the screen and its data on one entity.

```json
{"method":"scene.write","params":{"entities":[{"name":"Hud","components":{
 "UI_Screen":{"asset":"hud/hud.ui"},"Status":{"message":"Hit the wall"}}}]}}
```

- Start at a world storage or a component on the screen entity. Set `UI_Screen.entity`
  to follow another entity. Paths can index arrays (`Hotbar.slots.2.count`) or follow an
  entity reference (`Hero.target.Health.value`).
- Float against `Safe` to avoid notches or `Surface` to use the full window. Floating nodes
  size `grow` and percentage widths against that area.
- Use a `List` with `bind_items` to repeat a node. If items can move, set `bind_key` to an
  ID or other unique field so focus, state and transitions follow each item. Arrays of
  entities already have a key.
- A screen on a seat or its body appears only in that player's view. Other screens cover the
  full window unless `player` selects a particular view.
- Set `clip` on a bounded `List` or place it directly in a matching `Scroll`. A `Column` can mix
  row heights and a `Row` can mix widths. Use `Grid` or equal-width `Wrap` for tiles.
  After sampling up to 32 items, the list builds visible rows and one neighbour on each side.
  The scrollbar estimates unvisited rows and updates as they appear.

## Custom drawing

A `Draw` node reserves space for a custom widget such as a minimap. Set `draw` to the name
of the drawing procedure and `bind_value` to the data it needs.

```json
{"name": "map", "kind": "Draw", "draw": "minimap", "style": "map",
 "bind_value": "Minimap", "width": 160, "height": 160}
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

- The procedure draws from `node` alone: its `rect`, the colors and text of its style and
  `data`, the bytes of what it binds (`ui.draw_value`). It runs only when the screen changed.
- It uses the `ui.draw_*` procedures; what it draws past the container that clips it is cut.
- `node.radius` is per corner: a negative one is a `chamfer` cut `ui.draw_rounded_corners` takes.
- A `draw` no procedure has is refused by `mirai ui check` and is a problem `gui.draw`.

## World panel

An entity with a `World_Widget` shows a `.ui` at its place; its paths name components of that
entity first, so one `.ui` serves every entity that has them.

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

`target=.Mesh` draws the `.ui` into a texture that a material slot of the entity's mesh shows,
lit and fogged like the scene: `slot` is the slot, `pixels` the texels per layout unit and
`emission` above 0 makes it glow in nits.

## Input

`input=.Interactive` lets the player point at the panel (the pointer, or the center of the view
while the mouse is captured or a gamepad plays) and use its focus, keys and actions while no
screen of that player takes input. `Passive` receives only the pointer.

## Troubleshooting

- `gui.overflow` in `engine.diagnostics` names a full buffer or limit. Eligible buffers grow
  between frames. If it persists, reduce nesting or hide unused screens and distant panels.
- Missing components hide the widget and produce `gui.bind`. `Hidden` hides screens and panels.
- A `Menu` or `Modal` takes seat actions. Use `Passive` for a HUD.
