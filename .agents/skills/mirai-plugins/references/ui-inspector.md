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

Inspect exact schemas and parameters with `mirai rpc describe ui.*` and `texts.*` (fields match
`ui.Tree_Node`, `ui.Node_Style`, and `ui.Tree_Image` via `engine.describe`). Key invariants:

- Agents author `.ui` JSON headlessly without opening tabs, addressing nodes by name or `#row`.
  Every write (`ui.write`, `ui.patch`) validates the full document before committing as one undo
  step; invalid writes change nothing and report the failing path (`nodes[0].children[2]: ...`).
- `ui.write` matches nodes by `(name, kind)` (unnamed by slot) preserving instance overrides;
  omitted nodes delete, omitted fields reset to defaults, and omitting `nodes` updates only
  `tokens`/`styles`/`animations` (`null` removes unused entries).
- `key: ""` auto-derives a `.strings` key from `text` ([texts](../../../../docs/game/ui/texts.md));
  pruning `use` fails while still referenced; binding paths (`bind_*`, `text`, `set`, `data`,
  widget params) validate against game types (`document_paths_check`, skipping `@` widget paths).
- Local pages ([menus](../../../../docs/game/ui/menus-settings.md#add-a-page)) bind a `Switcher`
  to `$page`; `ui.capture` renders offscreen at design size × density with forced `states`.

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

- `mirai test cook/author --no-gpu` and `mirai test plugins/ui_inspector/editor --no-gpu`.
- Live smoke (demo sandbox): open `interface/menu.ui` via `editor.document`, `capture` with
  `ui=true`, check Edit/Try/Play, `ui.capture`, and undo after a patch.
