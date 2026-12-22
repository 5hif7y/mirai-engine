# The model of Kai: changes, conflicts and operations

What `std/diff`, `kai` and `cook/kai` keep of a project's history. Exceeding a bound returns
`Too_Large`, never truncates.

## Records

- Every Kai record is one [store](../../mirai-store/SKILL.md) object with its kind and version in
  the root meta. Hostile bytes return `Corrupt`; a version mismatch fails without migration.
- A change's Ed25519 signature covers all preceding bytes. The server verifies it before any ref
  points to the change; local reads skip it.
- `Change_Id` persists across rewrites while the revision address is content-addressed; predecessors
  live in `Operation`, never in `Change`. Coauthors are informational: the signing author is
  accountable.
- A change carries a bounded list of opaque attachments (AI turn records). Pushes upload them and
  sweeps keep them with the change; pulls skip them unless read explicitly.

## Trees

- Folder entries are files, subfolders or conflicts, sorted by name. The folder keeps recursive
  counts, so knowing whether a tree has conflicts is one read.
- Paths must be portable: relative, `/`, no `.` or `..`, no reserved names, no collisions of case or
  between file and folder. Symlinks and special files are ignored.

## Conflicts

- A conflict is a value in the tree (alternating side and base terms, Jujutsu's algebra): equal
  terms cancel, one side collapses and nested conflicts flatten, so rebases compose without blocking
  work.
- Checkouts write the driver's partial result (text markers, or ours on disagreeing asset fields)
  and record its hash. Snapshots keep the conflict while the bytes match; any edit resolves it.
  Conflicted changes can be described, rebased, split and undone; a shared publish refuses them.

## Drivers and diff

- A `Driver` is a pure, deterministic merge and anchor relocation, tried in registration order
  before the built-in text and binary ones (`Unsupported` passes to the next). Lock checks probe it
  with a nil output, so a driver recognizes its input before merging.
- Text merges keep line endings. Binary files (NUL in the leading bytes) conflict on concurrent
  edits.
- Mirai assets merge by row id and field, preserving the hierarchy; what breaks an invariant falls
  back to a whole-file conflict as ours ([editor
  UI](../../mirai-editor/references/kai.md#conflicts), [asset
  merge](../../mirai-assets/references/cli.md#merge)).
- Structural anchors follow entities and fields through the owning driver; line anchors follow text.

## Operations and undo

- Every state transition is an `Operation` with its parents and the resulting `View` (visible heads,
  working copies, local bookmarks). One operation = one store commit = one undo.
- Each workspace writes only its own ref. Concurrent operations of several workspaces merge on read
  against their common ancestor.
- `undo` is itself an operation that restores the prior view while keeping later changes; any new
  operation clears redo. `undo --to` reverts everything since an operation in one undo and cannot
  cross a prune. Undoing a published change warns and does not touch the org server.
- Leaving an empty, undescribed working change abandons it. Rewrites rebase descendants.
- **Retention.** `mirai kai workspace prune` keeps the operations of the last 30 days
  (`OP_RETENTION`), then sweeps with the asset library as roots. Push, pull and sweep walk only what
  is new (`Span`).

## Workspaces

- Metadata and the single-process lock (`Locked`) live in `<root>/.mirai/kai`. Several workspaces of
  one repository work concurrently in separate folders.
- The working copy is always change `@` (no staging). Snapshots hash only files whose stat changed.
  The editor names the paths it touched; if a watch overflows the snapshot walks everything.
- A checkout records its target before writing and recovers on the next status if interrupted. It
  clones matching files from sibling workspaces when the file system can. Obliterated files stay off
  disk ([removed for good](org.md#removed-for-good)).
- `workspace_detach` exports one immutable revision, with optional overlays, for an isolated task
  without touching the source workspace. Exports reuse the store's
  [read buffers](../../mirai-store/SKILL.md#invariants) and can fetch what is missing
  ([pull](sync.md#pull)).
- **Siblings** (`mirai kai workspace add|remove`) share the repository in another folder, without
  the git plugin checkouts. Removing snapshots first and refuses on the last workspace.
- **Sandboxes** (`mirai kai sandbox start|reset|stop`, `mirai session start --sandbox`) record the
  operation they start from and reset in place, copying nothing. Backups already pushed remain as
  the device head on the server.
- **Partial workspaces** (`clone --only`, `workspace only [--all | --drop-unused]`) hold the listed
  paths plus `.kaiignore` and the manifest. Omitted entries stay in snapshots, commits and publishes
  as `STAT_ABSENT`: absent is never deleted.

## What is not versioned

- **Structural** (`kai/ignore.odin`): `.mirai` at the root, `.git`/`.hg`/`.svn`/`.jj` at any depth,
  the checkouts of git plugins and operating system litter.
- **`.kaiignore`:** one versioned file at the root, in exact lowercase. Exclusions only: no `!`, no
  `**`, no `\`, no lone `*`, no `.` or `..`; up to 1024 rules and 64 KiB. It ignores ASCII case, so
  every platform leaves out the same.

  | Line | Leaves out |
  | --- | --- |
  | `name` | File or folder of that name at any depth. |
  | `folder/` | Folder of that name at any depth. |
  | `a/b`, `/a` | Root-relative path. |
  | `*` | Any character run within one path segment. |

- Name in it the bulk exports that can be extracted again, never art a person made. A pull without
  them is complete for play and editing; only a reimport needs them.
- A bad file halts snapshots with the line at fault (`Error.Ignore`), so unintended files never
  enter history. `mirai new` and `kai init` write a default with secret patterns and tool folders.
- A file that comes to be ignored leaves the tree (`D`) and stays on disk. Checkouts respect the
  rules of source and target (all sides of a conflicted `.kaiignore`), never overwrite or delete an
  ignored file, and refuse with `Error.Blocked` before touching the disk if a target file collides
  with a folder that holds unversioned files. `mirai kai status --ignored` lists paths and rules.

## Surfaces

`kai` (local repository), `kai/remote` (server calls without a workspace) and `cook/kai` (workspace
operations) are shared by `mirai kai`, the [editor](../../mirai-editor/references/kai.md) and the
`kai.*` methods. Server calls open, run and close a connection on demand (no daemon). A failure
leaves cause and fix in `t.why`.

## Verbs

`mirai kai` prints the forms and `mirai rpc describe kai` the schemas. Each verb is the `kai.*`
method of its name, except `sandbox` (`mirai session start --sandbox`) and `serve`
([server.md](server.md)). `kai.workspace` only prunes. `kai.org`, `kai.member`, `kai.repo`,
`kai.invite` and `kai.token` are the parts of `org`. What the names do not say:

- `status` shows the changes (`A`/`M`/`D`/`R`/`C`), where the project is against main and what undo
  and redo would do; it snapshots, `--ignored` does not.
- `diff` compares text by line and assets by field. `log --ops` lists operations and `log --moves`
  the journal of shared bookmarks.
- `commit` closes `@` (or the given files) and backs it up as this device's head; `--offline` skips
  the backup.
- `switch` stands the working copy on a change or merges several; `restore` copies files into `@`.
- `publish` commits, uploads and moves the shared bookmark; `pull` brings the shared changes into
  `@`; `clone` starts from an org repository in a new folder.
- `kai.job` polls transfers and `kai.cancel` stops them.

## States

| State | Refused | Guidance |
| --- | --- | --- |
| No workspace | All except `init` | `mirai kai init` |
| Different store | All | Pass matching `--store` |
| Not in an org | `pull`, `lock`, `publish` without `--org` | `mirai kai publish --org <org>` |
| Clean on main | `commit` | Edit a file or add a description |
| Behind main | `publish` (`Stale`) | `mirai kai pull` then publish (or `--retry`) |
| Open conflict | `publish` | `mirai kai resolve` then publish |
| Reader role | `lock`, `publish` (`Unauthorized`) | Ask an admin for writer role |
| Server unreachable | `lock`, `publish` (`Unreachable`) | Local work and cached `pull` go on |
