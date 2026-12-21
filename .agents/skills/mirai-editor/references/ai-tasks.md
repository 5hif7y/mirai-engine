# AI chats and agents

Code: `editor/ai*.odin`, `editor/ai_store/`, `editor/acp/`, `tools/mirai/agent.odin`; UI in
[AI panel](panels.md#ai-panel).

A project has one continuous **main chat**, stored in [`chat.db`](#project-data) and driven over ACP
v1 ([client](../../../../editor/acp/README.md)): the UI has no sessions. Parallel work uses the
editor's [subagents](#subagents), not the provider's. Agents are Codex, Claude and any stdio
command.

## Connections and installation

Mirai stores no credentials and never calls a provider's API.

- **Connected** means configured, not verified: an expired sign-in fails on send and keeps the
  configuration.
- Adapters and what they announce are of the machine
  (`<user data>/Mirai/Editor agents/agents.json`); model, effort and the subagent default, of the
  project (`.mirai/ai/connections.json`).
- The user's own adapters go before Mirai's copy and are never updated or removed. Installing
  (`ai.install`, `mirai agent install`) is always explicit.
- Model and effort must match what the adapter offers: nothing is substituted. Switching the main
  chat's agent starts a native session with a [handoff](#compaction-and-handoff).

## Chat flow

1. Sending captures the selection and an image of the region. The main chat follows the open
   document; a subagent stays with the one it started from.
2. **Steering.** Enter while it runs adds the message at the next safe point; one not consumed goes
   to the next turn. Stop is the only cut.
3. One worker is reserved for the main chat; idle workers exit.
4. **End.** An agent must call `finish` once: ending without it fails the turn. Only its `response`
   is shown, with links `[Name](entity:ID)`, `[Name](asset:path)` and `[What to try](play:path)`.
   Thoughts are never shown. System turns and `/compact` are exempt.
5. **Permissions.** Mirai's tools are allowed; deleting, and restoring or undoing with Kai, ask
   first. Pending questions cancel on Stop.
6. Switching the document cancels its turns. A new message confirms the previous review.

In a [live session](collaboration.md#proposals-of-code-and-imports) the agent works in a private
folder, and `finish` verifies its code before submitting it.

## Subagents

`agent.spawn`, only from a running turn of the main chat, creates a parallel subagent of any
connected provider, one level deep. It knows only its prompt, has its own worker and
[review](ai-review.md), and its `finish.response` is its report.

## Deliveries and reports

Reports and pending corrections survive a restart. The main chat takes them with the user's next
message, or by itself in one system turn when it is idle, no subagent runs, no review is pending and
its last turn succeeded.

## What a turn sends

- **Stable block:** role, rules, method schemas, project instructions and [memory](#memory). It goes
  once per native session, and again after a compaction or a change of instructions, so the
  provider's prompt cache hits.
- **Delta:** what changed or is in view: document, region, selection, attachments, active asset,
  Play, pins, annotations, subagents, deliveries and handoff.
- **The user's message,** in its own block.

`prompt.md` and the turn's images stay in `.mirai/ai/<conv>-<seq>/`.

### Assets of a message

Assets dropped from the browser become chips, entities join the selection and a time range attaches
from the strip (`play.history`).

### Reference images

They are reduced and sent as `image` blocks; an agent that takes no images fails.

## Memory

Two levels that do not overlap: versioned Markdown (durable) and `chat.db` (searchable).

- `AGENTS.md` and `USER.md` go in the stable block, capped in size. Topics are
  `.agents/memory/<topic>.md`.
- `memory.save` writes outside undo and review; `memory.search` and `memory.read` find them.
- `chat.note` replaces the working notes, which handoffs carry.

## Compaction and handoff

- The provider compacts by itself; `ai.compact` asks for it, or starts a native session with a
  handoff.
- A **handoff** is built from SQLite without calling a model: notes, recent messages, subagents and
  pending reviews.
- Reopening the editor starts a native session with a handoff and running subagents end
  `interrupted`. A Build restart resumes the native sessions. Closing while they work asks first
  ([quitting](document.md#quitting-new-and-open-with-agents-working)).

## Project data

`<project>/.mirai/ai/chat.db` is SQLite, shared by every editor of the project and without secrets.
A corrupt file or one of another version is reported with how to recover, never deleted.

- **Attribution.** A turn's calls carry `X-Mirai-Ai-Task`
  ([protocol](../../mirai-agent-api/references/api.md#ai-turn-context),
  [MCP](../../mirai-agent-api/references/api.md#mcp-over-http)); subprocesses get `MIRAI_AI_TASK`
  and `MIRAI_API_PORT`. After `finish` a turn only reads, and once closed it cannot write.
- A turn started in Play inherits the live player's state, but its edits still go to the document
  ([Play](editor.md#play), [API](../../mirai-agent-api/references/methods.md#play)). Custom controls
  use `panel.save` ([project panels](panels.md#project-panels)).

## Pins, annotations and provenance

**Pins** stay in the composer across messages and compactions. **Annotations** mark points of the
viewport, never saved in the scene. **Provenance** keeps the last turn that touched each entity and
asset (`ai.provenance`).

## Agents in scene and review

`Show agents in scene` draws a [figure](editor.md#figures-of-whoever-works) per agent, also for
[collaborators](collaboration.md#what-travels), and outlines what it changed until the
[review](ai-review.md#finish-revert-and-retry) ends.

## Agents outside the editor

An MCP or RPC client that sends `X-Mirai-Client`
([protocol](../../mirai-agent-api/references/api.md#ai-turn-context)) gets an archived chat with
figure, review and its own undo, sharing the user's Play. Its turn ends with `ai.turn_end` (Claude
Code's `Stop` hook) or after a while idle, without `finish` or Retry; Stop ends the turn, not the
process. Calls without a tag are the API's author.

## API methods

`mirai rpc describe ai`, `agent`, `memory`, `annotation` and `chat` give the schemas. The states of
a task are `queued`, `running`, `done`, `failed`, `cancelled`, `interrupted` and `declined`.
`agent.spawn` and `finish` work only inside a turn.
