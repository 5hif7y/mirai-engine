# Kai in the editor

Kai's model, protocol, orgs and server are in [mirai-kai](../../mirai-kai/SKILL.md). This file is
the editor's part: the Kai tab, the launcher's repositories and the `kai.*` methods
(`editor/kai_*.odin`, `editor/api_kai*.odin`).

- Kai is [optional](../../mirai-kai/SKILL.md#start-a-project-on-kai): the editor opens `.mirai/kai`
  if it exists and never creates it by itself. Collaboration guests and `--frames` runs open none.
- Every action of the tab calls its `kai.*` method, the same procedure as the CLI
  ([verbs](../../mirai-kai/references/model.md#verbs)).

## Working copy

- **Snapshots** run once files settle, with no gesture or Play. Idle frames neither read nor
  allocate.
- **Operations** flush the editor and snapshot first, then reload the open files that changed. Kai's
  undo and redo are of the repository, not of the document.
- Each file of CHANGES has a checkbox; unchecking some splits the commit (`kai.commit` with
  `files`).
- **Game release** is there without a workspace too: Build (`release.build`) leaves local files,
  Publish or Update Game (`release.publish`) publishes, Play Build runs the installed package.
  Checking a target downloads nothing; the build brings its runtime.

## Team

- **Threads.** A watch thread keeps one connection to the project's org, backs up commits, serves
  held checkouts to members ([sources](../../mirai-kai/references/sync.md#members-as-sources)) and
  receives invitations. Transfers run one at a time on a worker that holds the workspace. Requests
  to the server run off-frame; an API handler waits for them as in [handlers that
  wait](../../mirai-agent-api/references/api.md#fields-and-waits) and fails inside a batch.
- A publish that lost the race offers Pull and publish again, Pull or Dismiss.
- **Where things are.** The launcher's Teams shows every org of the machine; the project's Team,
  only the linked one. Account registers, approves and recovers devices. Friends joins matches by
  code and always shows the network privacy warning first. One-time secrets show once with a copy
  button.
- **Projects** can pull, publish, download, clean caches (keeping `.mirai/kai`) or move a project to
  the Trash after a snapshot; it refuses unsafe, open and engine paths.
- An edited file that no driver merges is locked once by itself. Builds and imports use the org's
  shared cache when the project is linked.

## Conflicts

A conflicted asset unfolds into ours and theirs by field; Take ours or theirs resolves whole files,
and any manual edit resolves too. `kai.resolve` and `mirai kai resolve` run the same procedure
([conflicts](../../mirai-kai/references/model.md#conflicts)).

## Authors

Changes are signed by the machine. AI turns and collaboration guests become coauthors of the
snapshot that takes their edits, with the record of each turn attached to the change.
