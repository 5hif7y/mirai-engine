# The model of Kai: changes, conflicts and operations

What `std/diff`, `kai` and `cook/kai` keep of a project's history. Record bounds are constants in
`kai/types.odin`; exceeding one returns `Too_Large`, never truncates.

## Records

- Every Kai record is one [store](../../mirai-store/SKILL.md) object: kind + version in root meta,
  `#packed` little-endian header, count-prefixed flat arrays, and a string pool (no pointers, zero
  reserved bytes). Kinds (`Object_Kind`): `Folder`, `Conflict`, `Change`, `View`, `Operation`,
  `Stat_Index`, `Note` (profile), and `Told` ([machine](org.md#the-machine)).
- Decoders validate all bounds and fields: hostile bytes return `Corrupt`; version mismatches fail
  without migration.
- A change's Ed25519 signature covers all preceding bytes. The server verifies signatures
  (`change_verify` via `history_lacking`) before any ref points to a change; local reads skip it.
- `Change_Id` persists across rewrites while the revision address is content-addressed; predecessors
  live in `Operation`, never in `Change`. Coauthors are informational; the signing author is
  accountable.
- A change carries a bounded, strictly ascending, deduplicated list of opaque attachments (e.g., AI
  turn records). Pushes upload them and sweeps keep them with the change; pulls skip them unless
  read explicitly.

## Trees

- Folder entries are files (FastCDC-chunked in the store), subfolders, or conflicts, sorted by name.
  Folder meta stores recursive file, byte, and conflict counts so conflict presence is one root
  read.
- Paths must be portable (relative, `/`, no `.`/`..`, no reserved names, no case collisions or
  file/folder name collisions; symlinks/special files ignored). Diffs and merges skip identical
  folder hashes and order paths by raw bytes (`tree_diff` sorts after walk so parent files precede
  child paths).

## Conflicts

- A conflict is a tree value (alternating side/base/.../side terms, Jujutsu algebra): equal
  side+base terms cancel, single-side conflicts collapse, and nested conflicts flatten so rebases
  compose cleanly without blocking work.
- Checkouts write the driver's partial result (text markers, or ours on disagreeing asset fields)
  and record its hash. Snapshots preserve the conflict while bytes match that hash; any subsequent
  edit (human, editor picker, or agent) resolves it. Conflicted changes can be described, rebased,
  split, published (except blocked on shared publish), and undone normally.

## Drivers and diff

- A `Driver` is a pure deterministic merge + anchor-relocation proc tried in registration order
  before built-in text and binary drivers (`Unsupported` passes to next; `DRIVER_BYTES_MAX` cap).
  Automatic lock checks probe recognition on `input.ours` with nil output so the asset driver stops
  before merging.
- Text merges use `std/diff` (interned-line histogram diff, linear memory, bounded hunk fallback for
  repetitive lines, preserving line endings). Binary files (NUL in leading bytes) conflict on
  concurrent edits.
- Mirai assets merge in `cook/kai` via `asset.scene_merge` (row-id and field-level merge preserving
  scene hierarchy; broken invariants or OOM fall back to whole-file conflict as ours;
  [editor UI](../../mirai-editor/references/kai.md#conflicts),
  [asset merge](../../mirai-assets/references/cli.md#merge)).
- Structural anchors track entities/fields via the owning driver; line anchors track text diffs.

## Operations and undo

- Every repository state transition is an `Operation` pointing to parent ops, resulting `View`
  (visible heads, workspace working copies, local bookmarks with conflict algebra), and rewritten
  changes. One operation = one store commit = one undo unit.
- Each workspace writes only its own ref under `kai-local-<repo>`. Concurrent ops across workspaces
  merge automatically on read (`op_heads_merge`) against their common ancestor.
- `undo` is itself an operation restoring the prior view while keeping later changes
  (`op_undo_target` walks to arbitrary depth; `redo` undoes the newest standing undo via
  `op_redo_target`; any new op clears redo). `undo --to <prefix>` reverts everything since that op
  in one undo (`op_undo_to`, cannot cross a prune). Undoing a published change warns
  (`Undone.published`) without touching the org server.
- Leaving an empty, undescribed working change abandons it (`working_abandon`). Rewrites
  (describe, rebase, restore, split) rebase descendants automatically. `op_log` renders history
  (`mirai kai log --ops`, `kai.log`). Graph index (`kai.Graph_Index`) is derived in memory.
- **Retention & walks:** a prune operation keeps workspace refs and ops within `OP_RETENTION`
  (30 days). `store_live` walks kept ops, views, and `Told` records through `walk_children`
  (`kai/reach.odin`). `Span` walks incremental reachability per `(address, kind)` so push, pull,
  `history_lacking` and sweep scale with new changes only. `mirai kai workspace prune`
  (`kai.workspace`) prunes and sweeps including asset library roots.

## Workspaces

- Workspace metadata and its single-process lock (`Locked` on contention) live in
  `<root>/.mirai/kai`. Multiple workspaces of one repository work concurrently in separate folders.
- The working copy is always change `@` (no staging). Snapshots stat files against `Stat_Index`,
  re-hashing only changed or racy (`SETTLED_NANOSECONDS`) files in parallel. The editor pushes
  modified paths (`workspace_touched`) to avoid full scans unless a watch overflows
  (`Touch_Mode.Full_Scan`).
- Checkouts record their target before writing, remove/update in parallel (`files_parallel`), clone
  settled matching files from sibling workspaces (`clonefile`/`FICLONE`), and recover cleanly on
  the next status/snapshot if interrupted. Obliterated files stay off disk in `Workspace.left`
  ([removed for good](org.md#removed-for-good)).
- `tree_export` exports into a private empty directory without workspace state (reusable sealed
  `Tree_Export` enables `sibling_clone` across exports; falls back to store reads with one shared
  pair of [read buffers](../../mirai-store/SKILL.md#invariants) and optional `Export_Fetch` from
  [pull](sync.md#pull)). `workspace_detach` exports one immutable revision + optional overlays for
  isolated tasks without mutating the source workspace.
- **Sibling workspaces** (`mirai kai workspace add|remove`): share the repo in another folder via
  cloning (skipping git plugin checkouts); removing snapshots first and refuses on the last
  workspace.
- **Sandboxes** (`mirai kai sandbox start|reset|stop`, `mirai session start --sandbox`): record the
  starting op in `.mirai/kai/sandbox` and reset in place via `vcs.workspace_reset` (zero bytes
  copied; backups already pushed remain as device head on server).
- **Partial workspaces** (`Workspace_State.only`, v2; `clone --only`, `workspace only [--all |
  --drop-unused]`): materialize only listed paths plus `.kaiignore` and manifest; omitted entries
  stay `STAT_ABSENT` across snapshots/commits/publishes and are skipped by server file fetches.

## What is not versioned

- **Structural ignores** (`kai/ignore.odin`, `vcs.structural`): `.mirai` at root, `.git`/`.hg`/
  `.svn`/`.jj` at any depth, git plugin checkouts from manifest `sources` (`plugins/<name>`), and
  OS litter (`.DS_Store`, `Thumbs.db`, `desktop.ini`).
- **`.kaiignore`:** single versioned root file (exact lowercase spelling; `.KAIIGNORE` fails with
  `Error.Ignore`). Exclusions only (no `!`, no `**`, no `\`, no `*` alone, no `.`/`..`, max 1024
  rules / 64 KiB). Case-insensitive ASCII matching across platforms:

  | Line | Leaves out |
  | --- | --- |
  | `name` | File or folder of that name at any depth. |
  | `folder/` | Folder of that name at any depth. |
  | `a/b`, `/a` | Root-relative path. |
  | `*` | Any character run within one path segment. |

- `Error.Ignore` halts snapshots with exact line diagnostics (`vcs.workspace_why`) so unintended
  files never enter history. `mirai new` / `kai init` write `IGNORE_DEFAULT` (including
  `SECRET_PATTERNS`, editor/tool dirs); `clone` takes main's `.kaiignore`.
- Ignored files leave the tree (`D`) on next snapshot while remaining on disk. Checkouts inspect
  both source and target `.kaiignore` (including all conflict sides) and never overwrite or delete
  ignored files; if a target file collides with a folder holding unversioned files, checkout
  refuses with `Error.Blocked` before touching disk. `mirai kai status --ignored` lists excluded
  paths and matching rules without snapshotting.

## Surfaces

`kai` (local repo/workspaces), `kai/remote` (server calls without workspace), and `cook/kai`
(project workspace operations) are shared identically by `mirai kai`, the
[editor](../../mirai-editor/references/kai.md), and `kai.*` RPC methods. Server calls open, run,
and close connections on demand (no background daemon); failures populate `t.why` with cause and
fix.

## Verbs

Each `mirai kai` verb maps 1:1 to its `kai.*` RPC method (`mirai rpc describe kai` for schemas):

| Verb | What it does | Method |
| --- | --- | --- |
| `init` | Create Kai workspace in machine store. | `kai.init` |
| `status [--ignored]` | Snapshot and list changes (`A`/`M`/`D`/`R`/`C`), sync state vs main, undo/redo preview, or ignored paths. | `kai.status` |
| `diff` | Line diff for text, field diff for assets (`@` default; `--stat` names only). | `kai.diff` |
| `log` | Change graph (`--ops` operations, `--moves` shared bookmark journal). | `kai.log` |
| `commit` | Close `@` (or selected files) and back up as device head (`--amend`, `--split`, `--offline`). | `kai.commit` |
| `switch` | Stand working copy on a change (or merge several). | `kai.switch` |
| `restore` | Copy files from another change into `@` (whole or by path). | `kai.restore` |
| `undo`, `redo` | Step backward/forward in op log (`--to <op>` reverts range in one undo). | `kai.undo`, `kai.redo` |
| `resolve` | List conflicts/fields, take a side, pick asset fields, or mark hand-edited file resolved. | `kai.resolve` |
| `bookmark` | List local/shared bookmarks and device heads; set/remove local bookmarks. | `kai.bookmark` |
| `sandbox` | In-place reversible sandbox (`start`/`reset`/`stop`). | `mirai session start --sandbox` |
| `workspace` | `add`/`remove` sibling folders, `only` sparse paths, `prune` ops + sweep store. | `kai.workspace` (prune) |
| `publish` | Commit, upload, and CAS-move shared bookmark (`--org`, `--retry`, `--revert`). | `kai.publish` |
| `clone` / `pull` | Clone org repo into new folder (`--only`) / pull shared changes into `@`. | `kai.clone`, `kai.pull` |
| `lock` | List, acquire (`--force`), or release (`--release`) server file holds. | `kai.lock` |
| `join` / `org` | Redeem invite (`kai8...`) / manage profile (`me`), orgs, members, repos, invites, tokens. | `kai.join`, `kai.org`/`member`/`repo`/`invite`/`token` |
| `serve` | Run org server ([server.md](server.md)). | none |

`kai.job` polls active transfers (`publish`, `pull`, `clone`, file-fetching `switch`/`restore`) and
`kai.cancel` stops them.

## States

Verbs that cannot act in the current workspace state fail cleanly with actionable guidance:

| State | Refused | Guidance |
| --- | --- | --- |
| No workspace | All except `init` | `mirai kai init` |
| Different store | All | Pass matching `--store` |
| Not in an org | `pull`, `lock`, `publish` without `--org` | `mirai kai publish --org <org>` |
| Clean on main | `commit` | Edit a file or add a description |
| Behind main | `publish` (`Stale`) | `mirai kai pull` then publish (or `--retry`) |
| Open conflict | `publish` | `mirai kai resolve` then publish |
| Reader role | `lock`, `publish` (`Unauthorized`) | Ask an admin for writer role |
| Server unreachable | `lock`, `publish` (`Unreachable`) | Local `commit`/`undo`/`switch`/cached `pull` still work |
