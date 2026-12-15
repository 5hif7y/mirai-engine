---
name: mirai-editor
description: The Mirai editor (package `editor`, with `editor/acp`, `editor/ai_store` and
  `editor/history`) - session, Play, Simulate and networked Play, undo (`edits_*`, the journal),
  viewport and tools (`tool_set`/`tool_on`), inspector, content browser, prefabs, live sessions of
  a Kai repository (`--share`, `--join`), the Kai tab and `kai.*` methods, AI chats and
  extensions. Use when changing the editor, adding a tool or panel of a plugin, editing the scene
  from editor code or driving an open editor.
---

# Mirai editor

Engine-time package `editor` over the same generated world as the game: its data are `@(storage)`
of `Editor_World` and its functions are `@(step)` of the `editor` loop, just like plugins
([architecture](../../../docs/ARCHITECTURE.md)). There is no separate extension registry.

## Map

- **Session, loop, Play, Build & commands:** [session](references/editor.md#the-session),
  [Play](references/editor.md#play), [networked Play](references/editor.md#networked-play),
  [Simulate](references/editor.md#simulate),
  [Build and reload](references/editor.md#build-and-reload),
  [figures](references/editor.md#figures-of-whoever-works) and
  [commands](references/editor.md#commands-and-shortcuts).
- **Documents, sections, undo & edit procs:**
  [documents](references/document.md#document-and-scenes),
  [sections](references/document.md#sections), [file as
  state](references/document.md#the-file-is-the-editors-state), [edits and
  undo](references/document.md#edits-and-undo) and [edit
  procedures](references/document.md#world-edit-procedures).
- **Shell, viewport, Profiler, Content Browser, settings & project panels:**
  [layout](references/panels.md#layout), [AI panel](references/panels.md#ai-panel),
  [viewport](references/panels.md#viewport),
  [content browser](references/panels.md#content-browser),
  [asset documents](references/panels.md#asset-documents),
  [project settings](references/panels.md#project-settings) and
  [project panels](references/panels.md#project-panels).
- **Details inspector & reflection:** [details](references/inspector.md#details),
  [reversion](references/inspector.md#reversion-and-review),
  [rows by reflection](references/inspector.md#rows-by-reflection) and
  [material](references/inspector.md#material).
- **AI chats, subagents, memory & review:**
  [connections](references/ai-tasks.md#connections-and-installation),
  [chat flow](references/ai-tasks.md#chat-flow), [subagents](references/ai-tasks.md#subagents),
  [memory](references/ai-tasks.md#memory), [project data](references/ai-tasks.md#project-data),
  [change sets](references/ai-review.md#change-sets) and
  [finish/revert](references/ai-review.md#finish-revert-and-retry).
- **Kai tab & live collaboration:** [working copy](references/kai.md#working-copy),
  [team](references/kai.md#team), [conflicts](references/kai.md#conflicts),
  [entering/leaving](references/collaboration.md#entering-and-leaving),
  [what travels](references/collaboration.md#what-travels) and
  [proposals](references/collaboration.md#proposals-of-code-and-imports).
- **Linked prefabs & plugin extensions:** [operations](references/prefabs.md#operations),
  [overrides](references/prefabs.md#overrides), [variants](references/prefabs.md#variants),
  [package rules](references/extensions.md#package-rules),
  [viewport tool](references/extensions.md#a-viewport-tool),
  [asset document](references/extensions.md#an-asset-document) and
  [API methods](references/extensions.md#api-methods).
- **Related:** [ACP client](../../../editor/acp/README.md),
  [mirai-agent-api](../mirai-agent-api/SKILL.md), [mirai-kai](../mirai-kai/SKILL.md),
  [mirai-plugins](../mirai-plugins/SKILL.md).

## Workflow: changing the scene from the editor

1. Route all scene edits through edit procedures (`entity_create`, `entities_delete`,
   `entities_duplicate`, `entity_rename`, `entity_reparent`, `entity_order_set`,
   `entity_hidden_set`, `transform_set`, `component_add`, `component_remove`, `field_write`,
   `material_assign`). Outside a gesture each is its own undo step; inside `edits_begin`/`edits_end`
   (`editor/history`) they merge into one step (`edits_flush` commits at frame end; `edits_commit`
   outside the loop; `edits_cancel` reverts open/pending gestures).
2. Guard every new edit procedure with `if watching(s) {return}` (watched runs are read-only).
3. Created/copied entities carry `core.Id` (`core.id_new`), `core.Name` (`name_free`) and
   `core.Transform`. Follow the [tables](../mirai-core/references/core.md#tables) contract.
4. Project files written by edits (`.mat`, `.slang`, `.particle`, animation assets) enter the step
   via `file_write` and flush at step end. Play worlds, `life="runtime"`/`"save"` components, and
   derived rows without `Id` never enter undo; painting/terrain store asset revision references.
5. Update `editor/api`, plugins, `demo/` and this skill together when changing API methods, field
   tags or scene formats.

## Invariants

- **Single command catalog:** API methods are the sole catalog of commands (menus, shortcuts and
  buttons bind a method + context tokens); plugin callbacks run only for the active library
  generation, and libraries never swap while a plugin handler is on the stack.
- **Asset organization & imports:** asset folders are thematic, never auto-created by type; imports
  read external sources in place without copying them into the project.
- **Storage & package boundaries:** keep session-free logic in subpackages (`editor/acp`,
  `editor/ai_store`, `editor/history`, `cook/kai`). Pass only required storages (`^Ai`, `^Edits`),
  not `^Session`, when possible. Code outside `ai_*.odin` accesses `Ai` only through
  `editor/ai_outside.odin`. `Api` holds a pointer so the server stays pinned in memory.
- **Worlds & isolation:** `edited_world` is the document (undo/saves/Build); `shown_world` is Play
  or `Watch` when active. UI edits during Play target the Play copy; edit API always writes the
  document. Watched runs are read-only. One windowed/headless editor per binary folder per project
  (launching a window upgrades an existing headless session via `editor.show`).
- **Reflection & UI rules:** inspector, scenes, collaboration and API work by `core.World_Info`
  reflection. Notices are one-line toasts (`notify`). Editor UI animates only the caret, busy dot,
  AI composer drop on first message and settings card scroll, with help text only on headers and
  field hover. Edit tools reuse inspector widgets; active `tool_set`/`tool_on` tools own viewport
  LMB; cancelable previews check `tool_preview_active` each frame.
- **Derived entities & figures:** derived geometry without `Id` delegates selection to
  `entity_author` and stays out of Outliner/duplication. Agent/collaborator figures are transient
  visual instances; `.editor` assets (`editor/assets`) stay hidden via `asset.registry_listed`.
- **Sections & undo by author:** section load/unload updates the journal image without creating undo
  steps; editing a section in its world dims/locks everything else and shares one undo. Every
  history step is authored (user, AI turn, API) and undoes/redoes per author without overwriting
  later edits by others. Selection changes are per-author steps interleaved with world steps.
- **AI chat & credentials:** one continuous chat per project (no sessions in UI); depth-1
  subagents spawned only by main chat with 1 worker reserved for main. Enter steers mid-turn; Stop
  cuts. Stable prompt blocks send once per native session; handoffs rebuild from SQLite without LLM
  calls. Memory splits cleanly between versioned Markdown and `chat.db` (corrupt/mismatched DB is
  reported, never deleted). Mirai stores no credentials and requires explicit install actions.
  External MCP/RPC agents appear as archived chats with review and per-author undo.
- **Networking & collaboration:** `editor` has no game networking logic (`multiplayer` provides
  `Play_Provider`; online players reuse the editor's loaded library). Collab guests play solo or
  join the host's networked game (`play.join`), and never write local files.

## Verification

Editor tests need `MIRAI_COMPILER_MEMORY=14`. Run `mirai check editor` (plus touched plugin
`editor/`), then focal tests:

| Area | Focal tests (`--no-gpu` unless noted) |
| --- | --- |
| History, journal, undo & files | `mirai test editor/history --no-gpu`, `mirai test editor history_test.odin documents_test.odin edits_files_test.odin edits_memory_test.odin --no-gpu` |
| Commands, layout, panels & content | `mirai test editor commands_test.odin shell_dock_test.odin panels_test.odin content_test.odin asset_create_test.odin asset_move_test.odin --no-gpu` |
| Picking, thumbnails, materials & sections | `mirai test editor pick_test.odin thumbnails_test.odin thumbnail_subjects_test.odin materials_test.odin material_document_test.odin sections_test.odin --no-gpu` |
| Prefabs & records | `mirai test editor prefabs_test.odin --no-gpu`, `mirai test cook/records --no-gpu` |
| Kai tab & launcher | `mirai test editor kai_test.odin projects_test.odin --no-gpu` |
| Collaboration & live sessions | `mirai test editor collab_journal_test.odin collab_edit_test.odin collab_live_test.odin collab_invites_test.odin live_checkout_test.odin live_window_test.odin --no-gpu` |
| AI chat, store, ACP & review | `mirai test editor/ai_store --no-gpu`, `mirai test editor/acp --no-gpu`, `mirai test editor ai_chat_test.odin ai_runtime_test.odin ai_subagents_test.odin ai_lifecycle_test.odin ai_permissions_test.odin --no-gpu` |
| GPU / UI captures | `mirai test editor ai_scene_test.odin`, plus `capture {ui:true}` in `mirai session start --sandbox` |

Related: [rendering](../mirai-rendering/SKILL.md#verification),
[API](../mirai-agent-api/SKILL.md#verification),
[plugins](../mirai-plugins/SKILL.md#verification),
[Kai](../mirai-kai/SKILL.md#verification).
