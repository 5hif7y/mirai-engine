# Review of agent changes

Each unit (the main chat and each subagent) keeps a record of what its last turn changed in the
scene and the project's files (`Ai_Task.review`).

- **Attribution.** Handlers run one at a time on the main thread. The server ties a request to its
  turn by header ([protocol](../../mirai-agent-api/references/api.md#ai-turn-context)) and records
  the undo steps of that call, never the other changes of the frame.
- The record keeps its own before and after, so it outlives the undo history. The agent's
  `history.undo` undoes only its own steps ([undo by author](document.md#undo-by-author)).
- Turning a component off or on is a change like any other
  ([disabled entities](../../mirai-core/references/core.md#disabled-entities)). References are kept
  as authoring ids. Derived rows and transient fields do not enter.
- **Files** written through the API enter with their step
  ([files in the history](document.md#edits-and-undo)).
- **Code** an agent edits with its own tools (everything but `assets/` and dot folders) enters when
  the turn ends, by comparing with how the files began. If two turns changed one file, reverting it
  in the first is refused, naming the second. A file too large stays out: `files_changed` says so
  and the turn is not reverted whole.

## Change sets

`editor/history/changes.odin`, shared by the review and by the undo of an author who has steps of
others on top. A `Change_Set` holds the first before and the last after of each component row and
file. `change_sets_apply` puts the scene as before or after the sets inside the open gesture and
counts what stayed because another changed it.

## Finish, Revert and Retry

**Finish** or `ai.review.accept` keeps the scene and ends the record and outlines, without an undo
step. It lets the main chat take the reports that waited
([deliveries](ai-tasks.md#deliveries-and-reports)).

**Revert** (`ai.revert`) declines the turn in one undo step:

- **What others changed stays.** An entity another author changed later stays whole; a field or file
  whose value is not the one the turn left is kept and counted as skipped. The chat says what stays
  and why.
- An entity the turn created goes only if it is as created and nothing kept depends on it. A deleted
  one returns with its id, never replacing one that reused its place.
- The record remains, so **Restore** (`ai.restore`) brings the turn back with the same rules,
  pending again. A new message discards it.

**One by one.** An entity, a field or a file is accepted or reverted alone and leaves the record. A
field returns to its value before the turn's first step. An entity the turn created reverts only
with the turn.

**Deletions** are real: the scene, its file and Play no longer have the entity. While the review is
pending it is only an outline, and Details shows it read-only to accept the deletion or return it.
Its parent must be in the scene first.

**Walkthrough.** The strip in Details and the list over the composer pass through entities, then
files. Details of a changed entity is the usual one, with the turn's fields in its color.

**Retry** (`ai.retry`, API only) reverts a pending review and repeats the request. With
`files_changed` it is refused until they are resolved. `needs_build` reports a code change; one in
`shaders/` publishes by itself when the turn ends.

Restoring needs `Edit`, the original document and a complete record.

## The record and its capacity

- It lives in memory: closing the editor ends the review, and what the turn wrote stays in the
  working change with the turn recorded ([authors](kai.md#authors)).
- On opening a document it is reconciled with what is there: declined if the files went back (a Kai
  restore), pending if they hold what the turn left.
- A turn that was running returns `failed` and a subagent `interrupted`
  ([reopening](ai-tasks.md#compaction-and-handoff),
  [quitting](document.md#quitting-new-and-open-with-agents-working)).
- The record is capped in rows and bytes. Past it, Revert and Restore use the undo history
  ([undo by author](document.md#undo-by-author)); if that already dropped a step, Revert refuses
  rather than undoing a part.
