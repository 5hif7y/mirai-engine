# HUD and world panels

A HUD reads data the game already keeps. Store numbers in game units and let the `.ui`
format text, control visibility and scale [bars and gauges](bars-images.md).

## HUD

```odin
@(component)
Status :: struct {message:[48]u8 `mirai:"text"`, hits:i32, health,most:f32}
```

In `hud.ui`, these nodes read `Status` from the screen entity.

```json
{"name": "panel", "kind": "Box", "style": "chip",
 "float": {"to": "Safe", "anchor": "Top_Left", "pivot": "Top_Left", "offset": [16, 16]},
 "children": [
   {"name": "message", "kind": "Text", "style": "chip_value",
    "bind_text": "Status.message", "bind_visible": "Status.message != \"\""},
   {"name": "hits", "kind": "Text", "style": "chip_label", "bind_format": "Hits {Status.hits}"},
   {"name": "health", "kind": "Progress", "style": "bar",
    "bind_value": "Status.health / Status.most"}]}
```

Use `bind_format` for numbers and units. `{Player.depth:0} m` rounds to whole meters,
`{Audio.master:%0}` shows 0.75 as 75%, and `{Status.hits:one=Hit|other=Hits}` chooses
the label. Use `bind_text` for an existing string.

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
  `data`, the bytes of what it binds (`ui.draw_value`). A frame step writes the component; the
  screen is drawn again only when it changed.
- It uses the `ui.draw_*` procedures; what it draws past the container that clips it is cut.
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

`scale` is metres per layout unit; `Status` is what its paths read.

- `facing`: `Billboard` (parallel to the screen), `Billboard_Upright` (turns about up) or `Fixed`
  (the rotation of the entity: its face shows toward the forward of the entity, -Z, as anything
  else does, so a panel on a body reads from in front of it with no turn of its own).
  `sizing=.Screen` keeps a constant size on screen at any distance.
- `depth_test` hides it behind the scene; `passive` lets the pointer through.
- A player sees the nearest panels only: use few, and hide the far ones.
- `preview` shows it in the editor while the world does not play.

## On a mesh

`target=.Mesh` draws the `.ui` into a texture that a material slot of the entity's mesh shows,
lit and fogged like the scene: `slot` is the slot, `pixels` the texels per layout unit and
`emission` above 0 makes it glow in nits.

## Input

`input=.Interactive` lets the player point at the panel (the pointer, or the center of the view
while the mouse is captured or a gamepad plays) and use its focus, keys and actions while no
screen of that player takes input. `Passive` receives only the pointer.

## Pitfalls that fail silently

- The component its paths name is missing on the entity: the widget is not shown, and the reason
  is a problem `gui.bind` in `engine.diagnostics`.
- An entity with `Hidden` hides its screen and its panels.
- A `UI_Screen` set to `Menu` or `Modal` takes the actions of the seats it covers: a HUD is
  `Passive`.
