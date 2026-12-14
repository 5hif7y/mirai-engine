# UI inspector

Editor-only plugin `ui_inspector` (enabled in demo): opens `.ui` assets as editor documents with
hierarchy, live preview stage, inspector, and API (`plugins/ui_inspector/editor/`:
`ui_inspector_editor.odin`, `api_tree.odin`). The editor edits ordered JSON with
`cook/author/ui_json.odin`. The command line and RPC share `author.ui_apply` for document and patch
semantics.

## Document

- The asset document provider opens UTF-8 JSON sources. The inspector keeps the ordered object
  tree and a preview loaded by `uitree.read_source` in a document arena. It reloads on file, asset,
  build or history changes. Node rows follow preorder in `nodes` and `children`.
- A change writes indented JSON with the same asset id. The loader resolves imports and checks
  the result before the editor writes the bytes as one history step. Undo and redo swap the
  actual file bytes. Invalid edits show a reason and reload the previous source. A pending drag
  finishes on release, switching tabs, starting Play or a UI API call.
- Hierarchy filters and folds nodes. **Add** inserts a child of a container or a sibling of a
  leaf. Picking a widget adds its file to `use`. The arrows reorder siblings. Delete removes a
  subtree. Edit the selected name in the inspector header. Names must be unique. Local navigation,
  ghost and widget parameter references follow a rename. Selection supplies the AI chat context.
- Properties include text, a localized key, image texture and fit, layout and widget parameters.
  Use a number, `fit`, `grow` or a percentage for sizes. Padding takes a number or a JSON array.
  Reset removes a property. Edit localized text in the chosen language in the stage or inspector.
  Translations live in [texts](../../mirai-assets/references/kinds.md#texts).
- The preview uses game layout at the reference resolution with sample values from game types.
  When a path cannot resolve, the preview substitutes field names and sample list items.

### Styles

Choose a named style from this file or a file it uses. Inline fill, stroke, text color, radius and
font size edit the node's `look`. The first local change to a named style retains it in `extends`.
The swatches open the kit color picker on the resolved color. Changes preserve alpha, update the
draft and preview, and commit as one history step when the popup closes. Typing a token keeps the
reference. Picking a color overrides it on the selected node. **Tokens** lists available color and
number values. Edit animations, state rules, shared styles and widget declarations in JSON or
through the API.

## Paths

The Bindings card shows text fields for the selected control. The link button opens a searchable
list from `author.ui_paths`. Follow a source or struct to its fields, or select a compatible
value. A list child starts at its element. Widget data uses `@`. Binding errors are checked
against the loaded game. Existing broken paths can be repaired one at a time. The project check
revisits changed files and their consumers, and checks all files after a build.

## API

Agents author `.ui` files via JSON documents without opening tabs; fields match `ui.Tree_Node`,
`ui.Node_Style`, and `ui.Tree_Image` (`engine.describe`). Nodes are addressed by name or `#row`.
Invalid writes change nothing and report location (`nodes[0].children[2]: ...`).

- `ui.inspect`: dumps whole `.ui` or `node` subtree as `ui.write`-compatible JSON (`use`, `params`,
  `tokens`, `styles`, `animations`, nested `nodes` with non-default fields).
- `ui.write`: applies document in one history step (creates file if absent; `document=@file` on
  CLI). Nodes match by `(name, kind)` (unnamed by slot) and keep instance overrides; omitted nodes
  delete; omitted fields reset to type default; omitting `nodes` edits only named tokens/styles/
  animations (`null` deletes unused ones). `look` defines inline style (with `extends` for
  override). `key` marks `Localized` (`""` auto-derives key from `text` and writes `.strings`;
  [texts](../../../../docs/game/ui/texts.md)). `use` adds/prunes imported `.ui` libraries (fails if
  still referenced). Paths (`bind_*`, inline `text`, `set`, `data`, widget params) are validated
  against game types (`document_paths_check`, skipping `@` widget paths). Widget uses name their
  parameters in JSON.
- `ui.capture`: renders `.ui` offscreen at design size × density with `Scene`/`Checker`/`Color`
  background, forced `node` `states`, `variant`, `language`, `family`, and `seconds` elapsed.
- `ui.describe` lists kinds, widgets and their keys. `ui.paths` offers enum names and write
  behavior. `ui.patch` accepts one operation or a batch (`set`, `insert`, `move`, `rename`,
  `remove`) against named nodes. Validate the whole result before writing it as one history step.
  [Local pages](../../../../docs/game/ui/menus-settings.md#add-a-page) bind a `Switcher` to
  `$page`. Buttons use `set` or `back`. A `Radio` writes its `value` to `bind_value`.
- `ui.check`, `ui.path.rename`, and `texts.list`/`set`/`missing`/`export`/`import`.

```sh
mirai rpc ui.inspect asset=hud/hud.ui node=hud
mirai rpc ui.write asset=hud/hud.ui document=@hud.json
mirai rpc ui.capture asset=hud/hud.ui background=Checker \
  node=menu states='["Hovered"]' seconds=0.5
mirai texts export texts.csv && mirai texts import texts.csv
```

```json
{
  "styles": {"card": {"family": "Box", "radius": 8, "defaults": ["Box"]}},
  "nodes": [{
    "name": "hud", "kind": "Box", "style": "card",
    "children": [
      {"name": "title", "kind": "Text", "key": "hud.trips", "text": "Trips {trips}"},
      {"name": "fuel", "kind": "Progress", "bind_value": "fuel"}
    ]
  }]
}
```

## Document bar

- **Edit:** click selects; handles drag `float.offset` or fixed size with parent/sibling snapping
  (one undo step on release); double-click edits text inline in active stage language.
- **Try:** live pointer/keyboard/gamepad input isolated from editor (`ctx.nav_group`); **Play**
  replays selected node appear animations. Bar also switches background, prompt device, language,
  and reference resolution.

## Project Settings > UI

`UI_Settings` selects the prompt pack ([prompts](../../mirai-imports/references/imports.md#prompts))
and per-action texture overrides (`UI_Settings.prompt_images`, winning over pack).

## Create

Create cards **Interface** (`UI_Screen`), **Panel** (fixed `World_Widget`), and **Billboard**
(camera-facing `World_Widget`) spawn entities bound to the selected `.ui`.

## Verification

- `mirai test cook/author` covers ordered JSON, documents, widgets, paths and CLI transactions.
- `mirai test plugins/ui_inspector/editor` covers stage selection, inline text, dragging, history,
  hierarchy, widget insertion, binding checks, refused writes and API schemas.
- In a demo sandbox, open `interface/menu.ui` with `editor.document` and capture with `ui=true`.
  Check Edit, Try, Play, path suggestions and `ui.capture`. Undo a patch and inspect the source.
