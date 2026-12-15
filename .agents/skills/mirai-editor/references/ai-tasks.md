# AI chats and agents

Code: `editor/ai*.odin`, `editor/ai_store/`, `editor/acp/`, `tools/mirai/agent.odin`; UI in
[AI panel](panels.md#ai-panel).

One continuous **main chat** per project (`Ai.main`, 0 until first message; no sessions in UI),
stored in `chat.db` ([project data](#project-data)), driven over native Odin ACP v1
([ACP client](../../../../editor/acp/README.md)). Parallel work uses editor
[subagents](#subagents), not provider-native subagents. `Ai.connections` holds Codex, Claude
(official `AI_AGENT_PACKAGES` adapters), and stdio `Command` agents (`ai_connection_add`).

## Connections and installation

`editor/ai_agents.odin`. Mirai stores no credentials and never calls provider APIs directly.

- **Connected** means configured, not live or verified; expired sign-in fails on send keeping
  config.
- **Machine vs. project state:** adapters, private Bun, Codex/Claude flags and announced
  `Ai_Capabilities` live in `project.agents_folder` (`<user data>/Mirai/Editor agents/agents.json`).
  `<project>/.mirai/ai/connections.json` holds model, effort, subagent default and command agents.
- **User adapters first:** `ai_agents_refresh` prefers user-installed `codex-acp`/`claude-agent-acp`
  over Mirai's copy and never auto-updates/uninstalls them (Update prints the package manager
  command). Installs (`ai.install`, `mirai agent install`) are explicit only — never triggered on
  open, read or send.
- **Auth & models:** Codex/Claude check local CLI auth (`codex login status` / `claude auth status
  --json`); model/effort must match adapter options (no substitution; Codex uses `AI_CODEX_MODELS`).
  Switching the main-chat agent starts a new native session with [handoff](#compaction-and-handoff).

## Chat flow

During [live collaboration](collaboration.md#proposals-of-code-and-imports), the worker reuses its
private scratch folder and native ACP session across matching turns; only `agent.workspace` prepares
source checkouts and `finish` verifies code before submitting.

1. Send captures up to `AI_ENTITY_CAPACITY` selected IDs and queues a viewport region capture
   (omitted without GPU). Main chat follows `conversation.document`; subagents stay bound to their
   origin document.
2. **Steering:** Enter while running injects at the next safe point without interrupting. Unconsumed
   steers persist as `steer` deliveries for the next turn. Stop is the only cut.
3. **Workers (`AI_WORKER_CAPACITY`):** independent ACP clients with 1 worker reserved for main chat;
   idle workers exit after `AI_IDLE_SECONDS`. Up to `AI_TASK_CAPACITY` conversations stay in memory.
4. **End of turn:** public ACP chunks preview transiently (<= 768 B; thoughts never shown). Agents
   must call `finish` once (exempt: system delivery turns, `/compact`); completing ACP without
   `finish` fails the turn. Only `finish.response` renders in Markdown with `[Name](entity:ID)`,
   `[Name](asset:path)` and `[What to try](play:path)` pills.
5. **Permissions (`ai_permissions.odin`):** `mirai` tools auto-allow. Claude configures
   `AI_CLAUDE_SESSION_META` (`ask` on deletes, `asset_delete`, `panel_delete`, `kai_restore`,
   `kai_undo`; `allow` on `mv`); Codex writes `.codex/rules/mirai.rules` (`decision="prompt"`) and
   trusts the project (`CODEX_CONFIG`). Pending prompts cancel on Stop/correction.
6. **Rejections:** document switch cancels active/queued turns; continuing confirms prior review;
   revert requires origin document.

## Subagents

`agent.spawn` creates a depth-1 parallel editor subagent (`kind = Agent`, `parent = main`, valid
only from a running main-chat turn; cross-provider spawning supported) with its own worker and
[review](ai-review.md). Bound to origin document, `detached` (no composer/selection/view), knows
only its prompt; `finish.response` becomes its report. Connection resolution: `agent.spawn`
overrides > `.mirai/ai/connections.json` default (`same` | `fixed` | `pick`), never substituting
unconfigured connections.

## Deliveries and reports

Persistent `deliveries` (`report`, `steer`) survive restart. Settled subagents add a `.Report` line
and `report` delivery (held steers finish first). Main chat consumes deliveries on the next user
message, or automatically in one **system turn** (`ai_deliveries_advance`, no `finish` needed) once
idle with no running subagents, no pending review, and a succeeded prior turn.

## What a turn sends

Three blocks in `session/prompt` + reference images (`prompt.md` saves the first two; turn artifacts
live in `.mirai/ai/<conv>-<seq>/`):
- **Stable block (`ai_prompt_stable`):** role, rules, live `AI_PROMPT_SCHEMAS`, project
  instructions, and 2-level [memory](#memory). Sent once per native session (and after compaction or
  instruction changes) for prompt-cache hits.
- **Delta (`ai_delta_build`):** open document, region, visible/selected entities (derived grouped by
  authoring owner), capture, attachments, range, active asset/material doc (material docs inject the
  `material.program` guide), Play state, pins, annotations, `about`, active subagents, deliveries,
  handoff, and one-time `AI_COMPACT_NOTES_AT` reminder.
- **User message:** own block (empty on system turns).

### Assets of a message

Dropped Content Browser assets attach as chips (`AI_ATTACHMENTS`, `context.json` `assets`); dropped
Hierarchy entities join selection; timeline ranges attach via `Ai_Task.range` (`play.history`).

### Reference images

Up to `AI_REFERENCES` images downscale to `AI_REFERENCE_SIDE` (`reference-<n>.jpg`) and send as
`image` blocks (fails if `!promptCapabilities.image`). `view.viewport` returns the turn's cached
`region.png`.

## Memory

Two non-overlapping levels: versioned Markdown (durable) and `chat.db` (queryable).
- Stable block includes `AGENTS.md` (`AI_MEMORY_INDEX_BYTES`) and `USER.md`
  (`AI_MEMORY_USER_BYTES`); topic files live in `.agents/memory/<topic>.md`, skills in
  `.agents/skills`.
- `memory.save` writes atomically outside undo/review; `memory.search` queries `memory_docs`
  (rescanned on open/turn end); `memory.read` allows only topic files or `USER.md`.
- Transient working notes use `chat.note` (replace-all, carried into handoffs).

## Compaction and handoff

- **Auto-compaction:** provider-driven (`compaction_update`); completion logs `AI_COMPACTED_NOTE`
  and resends the stable block next turn. `ai.compact` runs `/compact` if advertised, else resets
  the native session for handoff.
- **Handoff (`ai_handoff_build`):** built deterministically from SQLite without LLM calls (notes,
  recent messages within budget, ended/interrupted subagents, pending review units).
- **Reopen vs. Build restart:** reopen starts a fresh native session + handoff (running subagents
  become `interrupted`); Build restart resumes native sessions once (`AI_BUILD_RESUME`). Closing
  while working confirms ([quitting](document.md#quitting-new-and-open-with-agents-working)).

## Project data

`<project>/.mirai/ai/chat.db` (`editor/ai_store`, SQLite WAL, shared across editors, no secrets).
Saves on events only (lock contention queues writes via `ai_persist_poll`). Tables: `conversations`
(`Main`, `Agent`, `Archived`), `messages` (FTS5 BM25 search via `ai.history.search`), `deliveries`,
`notes`, `pins`, `annotations`, `provenance`, `meta`, `memory_docs`. Corrupt or mismatched
`PRAGMA user_version` DBs are reported with recovery steps, never deleted.

- **Attribution & scope:** MCP HTTP tags turns via `X-Mirai-Ai-Task` (`<conv>-<seq>` or
  `agent-<serial>` in live collab), omitting `X-Mirai-Plugins` (use `call` + `engine_describe`;
  [protocol](../../mirai-agent-api/references/api.md#ai-turn-context),
  [MCP](../../mirai-agent-api/references/api.md#mcp-over-http)). Subprocesses receive
  `MIRAI_AI_TASK` + `MIRAI_API_PORT`. Closed turns reject writes; post-`finish` is read-only.
  Custom controls use `panel.save` ([project panels](panels.md#project-panels)). Turns started in
  Play inherit live player state while API edits still target the document
  ([Play](editor.md#play), [API](../../mirai-agent-api/references/methods.md#play)).

## Pins, annotations and provenance

- **Pins (`pins`):** composer chips pinned across messages and surviving compaction.
- **Annotations (`annotations`):** viewport Annotate pins on surfaces/entities (never saved in
  scene); listed in delta and managed via `annotation.list`/`remove`.
- **Provenance (`provenance`):** records last conversation/turn per entity and asset; shown in
  Details, asset docs, Content Browser dots, and `ai.provenance`.

## Agents in scene and review

`Show agents in scene` (default on) renders transient [figures](editor.md#figures-of-whoever-works)
routing around colliders (shared in [collaboration](collaboration.md#what-travels)) plus color-coded
outlines that persist until confirmed or reverted ([review](ai-review.md#finish-revert-and-retry)).

## Agents outside the editor

`editor/ai_external.odin`. External MCP/RPC clients pass `X-Mirai-Client`
([protocol](../../mirai-agent-api/references/api.md#ai-turn-context)): creates an `Archived` chat
(`external:<client>`) with figure, steps, review and per-author undo, sharing user's Play/Watch
(`collab.*` never starts/extends an external turn). Ends via `ai.turn_end` (Claude Code `Stop` hook)
or `AI_EXTERNAL_IDLE` (no `finish`, no Retry; Stop ends turn without killing external process).
Untagged calls use `EDIT_AUTHOR_API`.

## API methods

Live schemas and parameters come from `mirai rpc describe ai`, `agent`, `memory`, `annotation` and
`chat`. Task states: `queued`, `running`, `done`, `failed`, `cancelled`, `interrupted`, `declined`.

- **Turns & subagents:** `ai.task`, `ai.status`, `ai.cancel`, `ai.compact`, `ai.permission`,
  `ai.turn_end`, `agent.spawn` (`Method_Flag.Turn`, main chat only), `agent.list`, `agent.message`,
  `agent.stop`.
- **Review:** `ai.revert`, `ai.restore`, `ai.review.accept`, `ai.retry`, `finish`
  (`Method_Flag.Turn`).
- **History, memory & connections:** `ai.history`, `ai.history.search`, `ai.provenance`,
  `chat.note`, `memory.search`/`read`/`save`, `annotation.list`/`remove`, `ai.connections`,
  `ai.connect`/ `disconnect`, `ai.agent.add`/`remove`, `ai.install`, `ai.configure`.
