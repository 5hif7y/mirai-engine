# Fields, vector images and standard widgets

## Editing and copying

A `Field` uses a byte buffer with a trailing zero. Set `multiline` to wrap and scroll, and give
it a height for the viewport. The default shows three lines. Click to focus, use the wheel to
scroll and press Shift+Enter for a line break. Enter, Tab and clicking outside commit the edit.
Escape cancels. Editing accepts US keyboard ASCII. A `read_only` field still allows selection
and copying. Field events contain the first 255 bytes. Read the bound buffer for longer notes.

```json
{"kind":"Field","name":"note","bind_text":"Player.note","width":320,"height":100,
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

Give an `Image` a `vector` in place of a texture. The path accepts absolute and relative
`M L H V Q C Z` commands. The view box defaults to `[24,24]` and takes either width and height
or an origin followed by width and height. The image centers the view and keeps its proportions.
Use the style's fill as the tint. A positive stroke width uses view units and turns off the
interior unless you set `"fill":true`. Set a separate stroke color in the style if needed.

```json
{"kind":"Image","width":32,"height":32,
 "vector":{"path":"M4 12l5 5L20 6","view":[24,24],"stroke":2}}
```

Paths flatten at load time. Keep each icon below 4096 flattened points and 64 KiB of path text.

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

Enable `ui_controls` in the project's [plugin list](../plugins.md). Import the files you need in
`use`. Each instance has its own local state. Pass content in `children` as for other
[widgets](styles.md#widgets).

```json
{"use":["plugins/ui_controls/tabs.ui","plugins/ui_controls/collapsible.ui"],
 "nodes":[{"kind":"tabs","name":"menu","first":"Home","second":"Settings","children":[
   {"kind":"Text","text":"Welcome"},
   {"kind":"collapsible","name":"audio","title":"Sound","children":[
     {"kind":"Text","text":"Volume"}
   ]}
 ]}]}
```

- `tabs.ui` supplies two headings, `first` and `second`. Their buttons set `$tab` to 0 or 1.
  Supply two pages in order for the switcher.
- `collapsible.ui` takes a `title`. Click the header to toggle `$open` and reveal the body.
- `table.ui` takes `rows`, optional `row_key`, and headings `first` and `second`. Supply two
  grow-width cells as children. Clicking a heading picks column 0 or 1 in `$sort`. The checkbox
  toggles `$desc`. The game supplies the rows in that order. To observe these choices in game
  data, bind both `sort_left` and `sort_right` to the same numeric path and `descending` to a
  boolean. The clipped list virtualizes the rows.
- `tree_view.ui` takes `rows` and an optional `row_key`. Each row needs a `label` and a writable
  boolean `open`. The checkbox reveals the indented children in the row's scope. Use `label` to
  change the text path. Set both `expanded` and `shown` to change the boolean path.

```json
{"use":["plugins/ui_controls/tree_view.ui"],"nodes":[
  {"kind":"tree_view","name":"folders","rows":"Inventory.folders","row_key":"id",
   "children":[{"kind":"Text","bind_text":"description"}]}
]}
```
