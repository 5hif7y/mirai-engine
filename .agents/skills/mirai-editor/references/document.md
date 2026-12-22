# Document, edits and selection

Code: `editor/document*.odin`, `editor/asset_documents.odin`, `editor/edits*.odin`,
`editor/history.odin`, `editor/selection.odin`, `editor/world.odin` and session-free
`editor/history`.

## Document and scenes

- Opening a scene stops Play, resets history and selection, and leaves the world intact on failure.
  One scene is open at a time, beside any number of prefabs
  ([prefab document](prefabs.md#prefab-document)).
- A new file asks for its path first (`scene.new` takes `path`).
- Replacing the scene asks when agents work or collaboration is active; the API does not. A
  collaboration guest writes nothing and leaves the session to open another scene
  ([collaboration](collaboration.md)).

### Tabs

Each tab owns its world, history, selection, camera, inspector and prefab state; the
[chat](ai-tasks.md) and project settings are shared. Generated storages hold only the active tab, so
switching happens between frames and stops Play. Activating a tab updates stale prefab instances and
keeps its history.

### Asset documents

Tabs of an asset beside the scenes ([UI](panels.md#asset-documents),
[provider](extensions.md#an-asset-document)).

- Each has its own history, lost on close. The front document covers the scene, which stays the
  target of the API, agents and `history.*`; bringing one to front stops Play, Watch, tools and
  gestures.
- UI writes outside a scene gesture enter that history. A file someone else changed keeps its disk
  content on undo and redo. A document closes when its asset leaves the registry.

### Quitting, New and Open with agents working

Quitting asks while agents work; New and Open also when collaboration is active; closing a tab never
asks. Quitting asks nothing about files, because the [Kai](kai.md#working-copy) working copy holds
them. Accepting rejects agent calls at once and ends the
[review records](ai-review.md#the-record-and-its-capacity).

## Sections

Dropping a `.scene` places a `Scene_Reference` with its children in one undo
([scene references](../../mirai-gameplay/references/libraries.md#scene-references)); not in prefabs,
nor a scene inside itself.

- Children are read-only in the host scene and stay out of its file.
- **Edit in its world** (`editor.section_edit`) dims and locks everything else. It shares the undo,
  new entities without a parent go inside it, and the flush saves the root and the sections edited.
- **Environment preview** (`editor.section_preview`) overrides Sky, Sun and unbounded volumes in the
  editor only: unsaved, ignored in Play.
- **Section view** (`editor.section_view`, [World](panels.md#world)) loads or unloads for the editor
  only, outside undo. What loading adds enters the image of the journal without a step.

```sh
mirai rpc editor.section_edit '{"entity":"<ref>"}'
mirai rpc editor.section_preview '{"entity":"<ref>"}'
mirai rpc history.undo '{}'
```

## The file is the editor's state

- **Flush.** Changed assets, then the document, are written atomically shortly after an edit and at
  the end of each API call, when no gesture is open and nothing plays. There is no unsaved state to
  keep. Failures warn once and retry. `.slang` is written at once. Play writes nothing until Stop.
- **External changes.** The document compares id and content hash, so touching an unchanged file
  keeps the history. Replacing, editing or deleting it blocks writes and reports a conflict, with
  the open world and its undo intact: restore the file or save elsewhere to keep local edits, or
  accept the disk with **Mirai > Reload from disk** or `document.reload`, which resets undo only if
  it loads.
- An untitled document asks for a file once. Use a Kai sandbox for tests
  ([verification](../../../../AGENTS.md#verification)).

## Failures

The crash report is `<project>/.mirai/editor-crash.txt` (or `MIRAI_CRASH_REPORT`,
[platform](../../mirai-platform/references/platform.md#crashes)). It ends with the last inputs,
commands, API calls and undo steps, oldest first. `MIRAI_CHECK_WRITES` catches writes to rows nobody
requested.

## Edits and undo

`editor/history/journal.odin`, `editor/edits.odin`, `editor/edits_files.odin`.

- The **journal** keeps an image of the saved tables and compares it with what `core.changes`
  reports, so the cost follows the change, and a step stores both sides. It tracks authoring rows
  only: derived rows without `Id` never enter, and `transient` fields survive undo and redo.
- Its readers are independent: undo and redo, [AI review](ai-review.md), [prefabs](prefabs.md) and
  [collaboration](collaboration.md#what-travels).
- **Gestures.** `edits_begin` .. `edits_end` groups a gesture, committed at the end of the frame;
  outside the loop use `edits_commit`. `edits_cancel` reverts what is open. API writes go inside
  `api_edit_begin` .. `api_edit_end`. A gesture on a UI field begins with `r.began`.
- **Project files.** `file_write` puts a file in the step, with before and after; very large ones
  skip the history. Undo keeps a file edited externally and says so. `file_set` skips the history,
  for tools that keep revisions of their own.
- Play edits are not recorded. History is capped in steps and bytes: the oldest go first.

### Undo by author

Each step belongs to the user (`EDIT_AUTHOR_USER`), an AI turn or the API (`EDIT_AUTHOR_API`).

- **Undo** takes the author's newest standing step. If it is on top it swaps in order. If not, it
  reverts by ids in a new step ([change sets](ai-review.md#change-sets)) and keeps what others wrote
  later, counted in `kept`. A created entity leaves only if it is whole and nothing refers to it.
- **Redo** restores the author's newest undo. A new edit drops only that author's redo.
- Steps that write prefab files or components that are not plain data undo in order only.
- A mutating method commits the user's open gesture and cancels active tools first.

### Selection in undo

Selection changes are steps interleaved with those of the world, per author. They hold no rows, do
not dirty the document and do not travel.

### Programs

Writing a `.slang` publishes the project's programs; undo, redo and review rewrite and publish
again.

## World edit procedures

`editor/world.odin`. They act on the shown world, and each is an undo step outside an open gesture.
Guard a new one with `if watching(s) {return}`.

- `entities_delete` protects prefab members. `entities_duplicate` copies authoring subtrees and
  remaps inner references. `entity_reparent` keeps the world pose and rejects cycles, zero scale and
  locked members. `component_turn` turns a component off keeping its values.
- **Identity.** `core.Id` is stable and what files keep; `core.Entity` is a handle of one world.

```odin
opened, ready := editor.edit_open(s, "Add prop")
if !ready {return}
defer editor.edit_close(s, opened)
e := editor.entity_create(s, {
    recipe = "cube", name = "Crate",
    transform = {position = {0, 1, 0}, rotation = 1, scale = {1, 1, 1}},
})
editor.entity_reparent(s, e, core.NONE)
```

## Recipes

A recipe is a single-entity `.prefab` in a `recipes/` folder of the engine or a plugin, placed as a
copy without a link. Author it as data with `mirai scene write` and move it there. Lights face -Z.

## Selection

`Selection.entities` is ordered and the last is the active one; `serial` keys caches. The highlight
covers what hangs from the selection, off while playing. Gestures: [viewport](panels.md#viewport),
[outliner](panels.md#outliner).
