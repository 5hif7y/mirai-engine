# Fields, vector images and standard widgets

## Editing and copying

A `Field` uses a byte buffer with a trailing zero. Set `multiline` to wrap and scroll, and give
it a height for the viewport. The default shows three lines. Click to focus, use the wheel to
scroll and press Shift+Enter for a line break. Enter, Tab and clicking outside commit the edit.
Escape cancels. Editing accepts US keyboard ASCII. A `read_only` field still allows selection
and copying. Field events contain the first 255 bytes. Read the bound buffer for longer notes.

```json
{"kind":"Field","name":"note","bind_value":"Player.note","width":320,"height":100,
 "multiline":true,"read_only":false}
```

Set `selectable` on `Text` or `Rich_Text` to drag across words or double-click a word.
Ctrl+A and Ctrl+C select all and copy. Use Command on macOS. Copying skips markup and images.
A link can contain bold, italic and code spans that share its click target.

```json
{"kind":"Rich_Text","selectable":true,
 "text":"See <link=map><b>town</b> <i>map</i> or <code>M</code></link>."}
```

## Vector images

For device hints use [prompts](bars-images.md#action-prompts). An `Image` can take a `vector`
with absolute or relative `M L H V Q T C S A Z`. The view takes width and height (default `[24,24]`)
or an origin followed by width and height. The image centers the view and keeps its proportions.
Use the style's fill as the tint. A positive stroke width uses view units and turns off the
interior unless you set `"fill":true`. Set a separate stroke color in the style if needed.

```json
{"kind":"Image","width":32,"height":32,
 "vector":{"path":"M4 12l5 5L20 6","view":[24,24],"stroke":2}}
```

`T` and `S` reflect the preceding quadratic or cubic control point. An arc takes two radii, the
axis rotation in degrees, large-arc and sweep flags (0 or 1), and the endpoint. Only the endpoint
is relative for `a`. For example, `M4 12A8 8 0 0 1 20 12a8 8 0 0 1-16 0Z` draws a disc.

Paths flatten at load time. Fill edges fade over one device pixel. Keep each icon below 4096
flattened points and 64 KiB of path text.

## Split panes and colors

A `Split_Pane` holds exactly two children. Drag the divider to change the first pane's share
of the available space. Use `row` for side by side or `column` for top and bottom. Both panes
respect `min_pane` in layout units and share equally if space runs out. Omit `bind_value` for
a private ratio starting at one half, or bind a float or local number.

```json
{"state":{"ratio":0.35},"nodes":[
  {"kind":"Split_Pane","direction":"row","min_pane":120,"bind_value":"$ratio","children":[
    {"kind":"Text","text":"Team color"},
    {"kind":"Color_Picker","name":"team","bind_value":"Player.color"}
  ]}
]}
```

The picker edits saturation and value in the square, hue in the strip and alpha below it.
Use display RGB bytes for `[4]u8` or `ui.Color`, and linear RGB for `[4]f32`. Alpha is straight.
The `Changed` event carries display RGBA in the range zero to one.

## Reusable widgets

Enable `ui_controls` in the project's [plugin list](../plugins.md). Each control imports
`plugins/ui_controls/theme.ui` for colors, fonts and spacing. To customize a control, import
the theme, extend a style using your own tokens and pass the new style by name. Each instance
keeps its own local state. Supply content in `children` as for other [widgets](styles.md#widgets).

### Tabs and collapsible sections

Bind `items` to an array or slice of records with a text `label` and a zero-based numeric `index`.
Each index identifies a page in `children`. Clicking a tab sets `$tab` and the switcher displays
that page. Set `label` to a different text template or `tab_style` to another button style.

```json
{"use":["plugins/ui_controls/theme.ui","plugins/ui_controls/tabs.ui",
        "plugins/ui_controls/collapsible.ui"],
 "tokens":{"highlight":"#277568"},
 "styles":{"menu_tab":{"extends":"control_button","selected":{"fill":"highlight"}}},
 "nodes":[{"kind":"tabs","name":"menu","items":"Menu.tabs","tab_style":"menu_tab",
   "children":[{"kind":"Text","text":"Home"},{"kind":"Text","text":"Video"},
     {"kind":"collapsible","name":"audio","title":"Sound",
      "children":[{"kind":"Text","text":"Volume"}]}]}]}
```

A collapsible section fits its content. Its `title` toggles `$open`. Set `header_style` and
`body_style` on the instance.

### Tables

Bind `headers` to records with a `label` and an `index` as for tabs. Bind `rows` to the data.
The header and each row share the available width. Supply one grow-width cell per heading.
Use `header_style` and `row_style` to customize them. The table and tree view grow into their
parent's available height and virtualize the rows. Both accept an optional `row_key`.

For example, use `"headers":"Inventory.columns"` and `"rows":"Inventory.items"` on a `table`
named `stock`. Give it one child like `{"kind":"Text","width":"grow","text":"{price}"}` for
each column.

The arrow starts on column zero, ascending. Clicking the current heading reverses `$desc`.
Clicking another sets `$sort` and starts ascending. The game supplies the rows in that order.
Use the item of the `stock/heading` click to identify the chosen header.

### Tree views

Supply visible rows in traversal order. Each row has a text `label`, numeric
`depth` and writable boolean `open`. Each level adds one guide, up to 16. Set `depth` to another
expression and `label` to another text template as needed. The button toggles `open` and reveals
the row's slot. For a hierarchy of separate rows, have the game include descendants only while
their ancestors are open. Use `expandable` to hide the button on leaves. Set `row_style` and
`label_style` to change the appearance.

```json
{"use":["plugins/ui_controls/tree_view.ui"],"nodes":[
  {"kind":"tree_view","name":"folders","rows":"Inventory.folders","row_key":"id",
   "expandable":"has_children","children":[{"kind":"Text","text":"{description}"}]}]}
```
