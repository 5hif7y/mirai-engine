# Styles, tokens and shared components

A [UI document](writing-ui.md) resolves named styles and tokens at load time.
[Responsive rules](layout.md) adjust layout and appearance as the available space changes.
The template's `assets/menu/theme.ui` is the example of tokens and styles, and its `panel.ui`,
`select_row.ui`, `check_row.ui` and `button.ui` of widgets: read them with `ui.inspect`.

## Tokens and styles

```json
{
  "tokens": {"accent": "#7050f0", "glass": "#ffffff1a", "text": "#f2f2f5"},
  "styles": {
    "base": {"font": "semibold", "size": 22, "color": "text", "italic": true},
    "button": {"extends": "base", "fill": "glass", "program": "Ui_Slant",
      "program_values": [0.32, 0, 0, 0], "transition": 0.08, "width": 360, "height": 56,
      "text_x": "center", "text_y": "center",
      "hover": {"fill": "accent"},
      "focus": {"extends": "hover", "move_x": 4}, "pressed": {"scale": 0.97},
      "disabled": {"fill": "#ffffff0d", "color": "#ffffff59"}},
    "dim": {"fill": "#0e0e10e6", "fill2": "#0e0e1040", "gradient": "right", "blur": 4}
  }
}
```

- `extends` inherits omitted fields from a local or imported style. Edits reach all its uses.
- Colors take `#rrggbb` or `#rrggbbaa`, sizes take numbers and both accept token names.
- `shadow` casts a box (`color`, `blur`, `x`, `y`). For glyphs use `text_shadow` (`color`, `x`,
  `y`). `mirai ui check` warns when a `Text` has a box shadow with transparent fills and stroke.
- `fill2` makes the fill a gradient from `fill`, downward, or toward the right with
  `"gradient": "right"`. `"italic": true` draws the text in the italic of its font; `color2`
  takes its glyphs down to that color (gold).
- `program` names a UI program that colors the fill instead (an image too: a hexagon portrait),
  and `program_values` are its first four parameters, without their defaults. The engine ones:
  `Ui_Slant` (a parallelogram, `lean`), `Ui_Polygon` (`sides`, `turn`: 6, 0.0833 is a hexagon on a
  side), `Ui_Radial_Gradient` (to `color`, `reach` from the center: a rarity glow), `Ui_Rays`
  (`count`, `turn`, `speed`, `fade`), `Ui_Shine`, `Ui_Gradient_Sweep`, `Ui_Dissolve` and
  `Ui_Radial_Wipe`. An `Image` takes `shadow`, `radius`, `stroke` and `program` as a `Box` does. A
  `Scroll` draws its bar `bar` wide, `knob` (`mark` under the pointer) over `track`, with `radius`.
- States merge per field in order from `selected` through `hover`, `focus` (keys or gamepad),
  `over`, `pressed` and `disabled`. A state can inherit with `"focus":{"extends":"hover"}`.
  If `selected` sets `fill` and `color`, a later fill keeps that color. `mirai ui check` warns
  about the contrast risk. Set both colors in the later state or use a stroke for focus.
- `move_x`, `move_y` and `scale` draw the node somewhere else without moving the layout or the
  pointer; with `transition` they animate. `rotate` (radians, clockwise) and `skew` (right per unit
  up) turn and lean it for good, a slanted banner, and the pointer finds it where it is drawn.
  `layout_transition` carries the node to a new place or size when the layout changes (an item
  inserted above it in a `List` with `bind_key`, a panel that grows), over its own seconds: change
  its size in the layout, never with an animation. `blur` blurs what is behind the node, for a
  pause screen; `cursor` is what the pointer shows over it ([cursor](cursor.md)).
- Layout goes in a style too: `width`, `height`, `direction`, `gap`, `padding`, `align_x`,
  `align_y`, `justify` and `z_order`. A node only needs to specify what differs.
  Set `responsive` on a style or a node to match a surface or container breakpoint.
- A `Text` or a `Rich_Text` with `"wrap": "words"` breaks at whatever width it ends with (`"grow"`,
  `"50%"`, a number, or `"fit"` inside something narrower) and is as high as its lines.
  `"align_y": "baseline"` on a row puts texts of different sizes on one baseline.
- `variants`: `"variants": {"gold": {"fill": "#ffd700"}}` is a look a node picks with `variant` or
  `bind_variant`.

## Share across files

A document that says `"use": ["menu/theme.ui"]` names the tokens and styles of that file. No file is
special. A node that takes a style of it follows the changes of that file when it loads.

## Widgets

A component is a widget: a `.ui` of its own, made and edited like any other, one root and what a
use says by name. `use` it and name it by its file, without an extension. This is
`assets/menu/select_row.ui`:

```json
{"use": ["menu/theme.ui"],
 "params": {"label": "label", "options": "control.text", "bind": "control"},
 "nodes": [{"name": "row", "kind": "Box", "style": "row", "children": [
   {"name": "label", "kind": "Text", "style": "row_label"},
   {"name": "control", "kind": "Selector", "style": "selector"}]}]}
```

And a screen that uses it:

```json
{"use": ["menu/theme.ui", "menu/select_row.ui"],
 "nodes": [{"name": "shadows", "kind": "select_row", "label": "Shadows",
            "options": "Off|Low|Medium|High|Ultra", "bind": "Graphics_Settings.shadows"}]}
```

- In `params`, a node name picks its main input. Here `label` sets text and `control` binds
  the selection. A field name means the root field. When a child has the same name, use `.field`
  for the root or `node.field` for the child. Use `node.parameter` to forward a nested widget
  parameter. Reading returns the full target.
- A lone Box accepts children. Otherwise put `"slot":true` on the last container whose
  subtree ends the file. `data` supplies `@` itself, fields such as `@hp` and nested fields
  such as `@stats.hp`. Registered [plugin values](bars-images.md#plugin-values) such as
  `@ability.health` read the screen entity. Use `@.ability.health` for a local field of that name.
- In the editor, Make widget exposes named texts and bindings as parameters. Edit them on
  the root's Parameters card. Each use gets a Widget card with typed pickers. Advanced holds
  data and overrides. Values follow a parameter moved or renamed.

## Animations

```json
"animations": {"pulse": {"scale": [1, 1.2], "seconds": 0.6, "ease": "Quad_In_Out",
                         "loop": "Ping_Pong"}}
```

A property (`offset`, `scale`, `rotation`, `opacity`, `color`, `value`, `frame`, `reveal`) goes
from one value to another; nodes play it with `"events": {"shown": "pulse"}`, and
the triggers are `shown`, `hidden` and `clicked`. How a node looks hovered, pressed, focused or
selected is a state of its style with a `transition`, never an animation. Keyed tracks go in
`tracks` (`[{"property": "Scale", "keys": [{"time": 0, "value": [1, 1, 0, 0]}]}]`) and a
`"kind": "Sequence"` or `"Parallel"` names others in `parts`. A key is the one of a clip of an
`.anim`: `time`, `value`, `ease` (`Linear`, `Cubic_Out`, `Back_Out`, `Bounce_Out`... the eases of
the engine) and `interpolation` (`Linear`, `Step`, `Cubic`).

## Pitfalls that fail silently

- A name that resolves to nothing fails `ui.write` with what to fix, and `ui.check` says it for
  every `.ui` of the project (a style renamed in the theme after a screen named it; a parameter
  whose node is gone; a file that uses another that uses it back or is missing).
- A `.ui` that uses another needs that file at runtime: keep it in `assets/`.
