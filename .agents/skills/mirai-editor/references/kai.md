# Kai in the editor

Kai's model, protocol, teams and server are in [mirai-kai](../../mirai-kai/SKILL.md). This file is
the editor's part: the Kai tab, the launcher's repositories and the `kai.*` methods
(`editor/kai_*.odin`, `editor/api_kai*.odin`).

- Kai is [optional](../../mirai-kai/SKILL.md#start-a-project-on-kai): the editor opens `.kai`
  if it exists and never creates it by itself. Collaboration guests and `--frames` runs open none.
- Every action of the tab calls its `kai.*` method, the same procedure as the CLI
  ([verbs](../../mirai-kai/references/model.md#verbs)).

## Working copy

- **Snapshots** run once files settle, with no gesture or Play. Idle frames neither read nor
  allocate.
- **Operations** flush the editor and snapshot first, then reload the open files that changed. Kai's
  undo and redo are of the repository, not of the document.
- **BRANCHES** marks the [branch](../../mirai-kai/references/model.md#branches) the project is on
  (its tab says `main @ <commit>`). A click on another switches to it (`kai.switch`); `kai.branch`
  with `new`, `remove`, `close`, `protect` or `unprotect` acts on one, one per call; `folder` goes
  with `new`, and `<name>@team` with `remove` (and `force`), `protect` and `unprotect` is the
  team's. The publish button names the branch and is off on no branch. `kai.status` reports `branch`
  and `shared`, the team's side of it.
- **Permissions.** An AI chat asks before `kai.branch`, as before every method that takes something
  away (`AI_DELETING_TOOLS`, `editor/ai_permissions.odin`), whatever the arguments.
- A picked commit of the log offers Switch, Merge (`kai.merge`), Revert (`kai.revert`)
  and Drop (`kai.drop`), and the last one Amend (`kai.commit` with `amend`).
- Each file of CHANGES has a checkbox; unchecking some splits the commit (`kai.commit` with
  `files`).
- **Game release** is there without a workspace too: Build (`release.build`) leaves local files,
  Publish or Update Game (`release.publish`) publishes, Play Build runs the installed package.
  Checking a target downloads nothing; the build brings its runtime.

## Team

- **Threads.** A watch thread keeps one connection to the project's team, backs up commits, serves
  held checkouts to members ([sources](../../mirai-kai/references/sync.md#members-as-sources)) and
  receives invitations. Transfers run one at a time on a worker that holds the workspace. Requests
  to the server run off-frame; an API handler waits for them as in [handlers that
  wait](../../mirai-agent-api/references/api.md#fields-and-waits) and fails inside a batch.
- A publish that lost the race offers Pull and publish again, Pull or Dismiss.
- **Where things are.** The launcher's Teams shows every team of the machine; the project's Team,
  only the linked one. Account registers, approves and recovers devices. Friends joins matches by
  code and always shows the network privacy warning first. One-time secrets show once with a copy
  button.
- **Projects** can pull, publish, download, clean caches (keeping `.kai`) or move a project to
  the Trash after a snapshot; it refuses unsafe, open and engine paths.
- **Automatic locks.** An edited file that no driver merges is locked once by itself. When the
  server refuses because another holds it, the editor takes the edit back and names the holder: it
  could not be published. The edit is recorded first, so Undo brings it back. Only an edit seen as
  it was made goes; many files at once, or one written again within `KAI_UNDONE_QUIET`, is a tool's
  work and stays with a warning.
- Builds and imports use the team's shared cache when the project is linked.

## Conflicts

A conflicted asset unfolds into ours and theirs by field; Take ours or theirs resolves whole files,
and a manual edit resolves too, of a text once no marker line is left. `kai.resolve` and
`mirai kai resolve` run the same procedure
([conflicts](../../mirai-kai/references/model.md#conflicts)).

## Authors

Changes are signed by the machine. AI turns and collaboration guests become coauthors of the
snapshot that takes their edits, with the record of each turn attached to the commit.
