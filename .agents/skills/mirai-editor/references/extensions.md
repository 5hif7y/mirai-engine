# Extending the editor

A plugin or project editor package (`plugins/<name>/editor/`, `editor/`) contributes `@(storage)`,
`@(component)` and `@(step)` to `Editor_World` ([plugins](../../mirai-plugins/SKILL.md),
[generator](../../mirai-core/references/generator.md)). It imports `mirai:editor` and its
`runtime/`; game code never imports it.

A `*_Provider` is an Editor storage with that single field, filled by its default. The editor reads
it again on each code reload and keeps no stale pointers. Its fields are documented in `editor/`.

## Package rules

- Data is flat `@(storage)`; define `<snake>_free` for custom cleanup. An editor `@(component)`
  lives in `Editor`, so scene or Play data belongs in `runtime/`.
- Steps default to the `editor` loop. The generator rejects editor steps in `game` and editor types
  in `fixed`.
- UI steps begin with `if !g.begun || editor.playing(s) {return}`.
- Order against [the editor's steps](editor.md#the-editor-loop): clicks in `input`
  `after="editor_begin"`; edits, picking and lines in `frame` `after="editor_tools"`; panels in `ui`
  `after="editor_panels"`.

## A viewport tool

1. Register it with `editor.tool_entry(s, name, label, icon, shortcut)` in `Api_Provider.register`
   ([commands](editor.md#commands-and-shortcuts)); check `editor.tool_on`.
2. Handle extra keys only without modifiers, modals, popups or a text edit; `editor.tool_keys`
   claims keys the editor also uses, such as Delete.
3. Take the pointer from `editor.tool_pointer` and hits from `editor.pick_point` or `pick_ray`
   (`batches=true` also hits
   [instance batches](../../mirai-rendering/references/scene.md#instance-batches)).
4. Bracket a stroke with `edits_begin` / `edits_end` / `edits_cancel`
   ([document](document.md#edits-and-undo)).
5. `editor.tool_gizmo` moves what is not an entity. `editor.tool_lend` lends the viewport to the
   selection's gizmo while the panel stays.
6. Brushes share `editor/brush.odin` (ring, F and Shift+F to adjust, pen pressure and eraser).
7. **External files** (terrain, foliage): `editor/revision_history.odin` syncs asset files with the
   revision a component stores, on undo and redo.
8. **Live geometry** ([terrain](../../mirai-world/references/terrain.md)): show the stroke as a
   generated mesh in the frame's extras, freed before `render_sync`, and confirm it with
   `editor.file_write` (in undo) or `editor.file_set` (revisions of your own).

## Cancelable previews

An exclusive gesture tied to the name of a tool, for a result the user confirms:

- `tool_preview_begin` needs `Edit` and the active tool. Check `tool_preview_active` each frame
  before writing and release temporary resources if it is false; keep no row pointers.
  `tool_preview_end` confirms as one undo or reverts.
- Inside, edit procedures work and `edits_end` or `edits_commit` do not confirm. Details is
  read-only.
- It cancels by itself on tool switch, Play, scene replacement, code reload, a selection or write
  from the API, Esc or Ctrl+Z.

## A panel

- **Tool panel:** `editor.tool_panel(g, id)` in `ui` `after="editor_panels"` replaces Details, and
  `editor.details_build` embeds it. A panel of its own opens from View with `command_bind`.
- **Custom canvas:** `editor.drawing(...)`; its `user` must live until the paint, so keep it in a
  storage.
- **Fields of a storage:** `editor.held_field_row` draws a field with the tags of the
  [inspector](inspector.md#rows-by-reflection). Take `type_info_of` from the plugin's own library.
  It writes in place unless `write` records undo.
- Reuse `editor/kit` and the cards and folds of the inspector.

## An asset document

`editor.Asset_Document_Provider` opens a plugin's assets in tabs ([view](panels.md#asset-documents),
[previews](../../mirai-plugins/references/previews.md),
[vfx](../../mirai-world/references/vfx-editor.md#particle-document)).

- Build the UI while `editor.asset_document_active(s)`, with `asset_workspace` and `asset_toolbar`.
  Write with `editor.file_write` when a gesture ends and read again when the active document
  changes.
- `create` returns the bytes of a new asset in the temporary allocator; Create and `asset.create`
  use it. `between` runs between frames, for offscreen renders ([effect
  preview](../../mirai-world/references/vfx-editor.md#effect-preview)).
- `timeline_strip` and `Asset_Playback` give a time strip. Bind shortcuts with `Binding.document`,
  and tell the AI what is chosen with `asset_document_pick`.

```odin
@(storage)
My_Doc :: struct {provider: editor.Asset_Document_Provider}

MY_DOC_DEFAULT :: My_Doc{provider = {
    kinds = {0 = MY_KIND}, count = 1, flat = {0},
    creates = {0}, create = my_asset_create,
}}
```

## Asset types of a plugin

`asset_kinds` in `plugin.mirai`
([manifests](../../mirai-projects/references/projects.md#manifests)) generates the constants of each
type. `extension` goes without a dot in `asset.list` and with it in a `kind=` tag
([inspector](inspector.md#rows-by-reflection)); `field` makes `Asset_Id` fields of that name take
it. `editor.Asset_Click_Provider` and `editor.Asset_Menu_Provider` add what a card does.

## Thumbnails of an asset type

`editor.Thumbnail_Provider` ([thumbnails](panels.md#previews)): `subject` says what to draw, then
`triangles` gives geometry or `image` premultiplied RGBA between frames. The references and bytes of
the subject are the cache key, so everything that changes the image must be in them. Example:
[previews](../../mirai-plugins/references/previews.md#animation-thumbnails).

## Create cards

`editor.Card_Provider` shows [recipes](document.md#recipes) in Create. A card names its `recipe`,
which gives the label; without the file it is omitted. `chosen` fills an empty asset field from the
browser, `facing` turns it to the camera and `surface` puts +Y on the surface's normal.

```odin
@(storage)
Decals_Cards :: struct {provider: editor.Card_Provider}

decals_cards_default :: proc() -> (cards: Decals_Cards) {
    cards.provider.cards[0] = {
        recipe = "decal", group = "Logic", color = {245, 170, 120, 255},
        component = decals.Decal, surface = true,
    }
    return
}
```

## An inspection mode

Declare it every frame, in `frame`, with `editor.view_mode_declare`; one not declared falls back to
Lit ([inspection mode](panels.md#inspection-mode)).

- `record` runs in [`Inspect`](../../mirai-rendering/references/views.md#extension-stages) over the
  lit image and binds only what `uses` declares. A non-empty `reason` disables the mode.
- `overlay = true` makes it an independent toggle: check `editor.view_overlay_enabled(s, name)`
  before adding geometry. Play suppresses overlays.

```odin
@(step="frame")
portals_view_mode :: proc(s: ^editor.Session, m: ^Portals_View_Mode, r: ^erender.Renderer) {
    m.pipeline = erender.stage_pipeline(r, {stage = .Inspect, shader = "portals_nested"})
    reason := "" if m.pipeline != 0 else "Generate project shaders for portals_nested.comp"
    editor.view_mode_declare(s, {
        name = "nested", label = "Nested views", group = "Advanced",
        icon = .Split, reason = reason, record = portals_nested_record, user = m,
        uses = {{resource = .Image, access = .Write}},
    })
}
```

## API methods

`editor.Api_Provider` registers methods with `editor.api_method_register`. Pass `type_info_of` from
the plugin's own library: each library has its own type table. `mirai build editor` validates them.

- A handler acts on `editor.shown_world`, or wraps document and file edits in `api_edit_begin` /
  `api_edit_end`. One that uses a [preview](#cancelable-previews) checks `api_guard` first and
  confirms or cancels within the call.
- Give a method with a button its `entry`. Keep evaluation in the runtime
  ([API](../../mirai-agent-api/references/api.md),
  [animation API](../../mirai-animation/references/animation-api.md)).

```odin
@(storage)
My_Api :: struct {provider: editor.Api_Provider}

MY_API_DEFAULT :: My_Api{provider = {register = my_register}}

my_register :: proc(s: ^editor.Session) {
    editor.tool_entry(s, "paint", "Paint", .Brush, {key = .B, set = true})
    editor.api_method_register(s, {
        name = "my.op", summary = "Runs my op.",
        params = type_info_of(My_Params), result = type_info_of(My_Result), run = my_op,
    })
}
```

## Runs the API drives

- `editor.Run_Provider` follows runs driven by ticks and keeps its state by `Run.id`; drive them
  with `editor.play_tick`
  ([`playtest`](../../mirai-plugins/references/plugins.md#first-party-plugins)).
- `editor.Edit_Follow_Provider` derives changes into the undo step about to be recorded; not during
  undo.
- `editor.Body_Provider` says how a body stands and measures; `editor.Route_Provider` routes
  `play_drive_to`.
- `editor.Audit_Provider` answers `scene.audit` and `play.audit`: `audit` reports problems, `shown`
  what should be visible, and `leave_out` hides one entity in the renderer only, never in the
  simulated world, so the audit counts its pixels by difference.

## Importers of a plugin

They run on the import worker, and the same in `import_library` builds, reading sources in place
([import](../../mirai-imports/SKILL.md),
[plugin formats](../../mirai-imports/references/imports.md#plugin-formats)). A file nobody claims is
an error.

- `editor.Import_Format_Provider` adds a file format.
- `editor.Import_Source_Provider` adds an importer that claims a path and its first bytes before the
  formats do.

## A component with an inspector

A runtime `@(component)` appears by itself in Details, `component.list` and the scene API
([rows](inspector.md#rows-by-reflection)). A `core.Entity` field is a slot, saved and remapped as an
`Id`.

- `editor.Inspector_Provider` replaces a section or a field, or embeds a component inside another
  (`within`), which then has no section, API or Add of its own. Write with `field_write`.
- `editor.Component_Provider` adds companions when a component is added and gives its first value
  from the entity, also through the API.

## Names a field takes

A text field tagged `names=clip` shows the names that exist instead of a box to type in.
`editor.Names_Provider.list` returns those of a `Names_Query` in the temporary allocator, and `ok`
false for a kind it does not know. The query has the entity and the component of the field, or no
entity for a table of game data, whose rows take the names of the whole project. A panel that knows
better sets `Held_Values.names`. A kind nobody lists stays a text.

`animation` lists `action`, `clip`, `marker`, `span`, `bone`, `bone_name`, `socket`, `point` (a
socket or a bone) and `locomotion_mode`. A string column of a `.records` takes one in its `type`.

## Simulation and pose confirmation

- `editor.Simulation_Provider` (`physics`) moves bodies for the gizmo and settles them. Without it
  Simulate runs, but nothing drags or settles.
- `simulation_apply` and `simulation_apply_poses` write poses into the document in one undo,
  validated whole before writing, and never create entities.
- `simulate_until_rest` and `settle_begin` .. `settle_write` run a [limited
  Simulate](editor.md#simulate) for tools that drop or place.

## A plugin's game and player processes

- `editor.Play_Provider` (`multiplayer`) starts, pumps and stops networked games and offers them to
  a collaboration. `play_begin` can refuse a run before the editor enters Play. The snapshot given
  to `scene_arrived` is borrowed for the call, and nil if there was no valid scene.
- The editor owns the player processes ([networked Play](editor.md#networked-play)).
- `editor.Preferences_Provider` keeps a plugin's preferences ([preferences](panels.md#preferences)).
