# The machine, the org and invites

Code: `kai/{machine,told,org}.odin`, `kai/authority`, `kai/remote/team.odin`, `cook/kai/team.odin`.

## The machine

- Each machine has one Ed25519 device key whose seed lives in the owner-only `kai-identity` at the
  machine root (`store.machine_root`), created exclusively on first use and shared by every store
  layout. An unreadable file is preserved and refused, never replaced.
- `Team` (`kai/remote`) keeps local copies of what the server last said (`Told`): the org documents,
  the refs of each repository and the links from local to org repositories. They let a machine work
  offline, are never synced and have no authority. `team_org_forget` drops them without touching the
  server. `mirai kai org me` sets the person and device names.

## The org

- An org is one server document (`authority.Org`): members with roles, who left, repositories with
  their access, and the hashes of open invites and tokens. It is one document, not a record per
  member, because its rules span records under a single conditional write: at least one admin
  (`Last_Admin`), repository names unique whatever their case, an invite and its member at once.
- Names are 1..64 UTF-8 bytes without control characters; repository names must also be valid folder
  names on every system. Removing a member also removes the invites and tokens they created.
- `mirai kai org new <name> --server host:port#key [--operator hex]` creates an org with this device
  as admin. It needs the operator secret unless the server runs `--open`
  ([limits](server.md#the-server)).
- `Org_Read` returns the full document to admins. Others see only the repositories they can read,
  without invites or tokens; role `None` sees only members who share a repository; an outsider gets
  `Missing` unless a repository is public.

## Roles

| Role | Reads | Writes |
| --- | --- | --- |
| `None` | Public repos, repos listing it | Per-repo granted writes only |
| `Reader` | Org repos and holds | None |
| `Writer` | Org repos and holds | Uploads, shared bookmarks, locks, cache, new repos |
| `Admin` | All repos, invites, tokens, audit log | Members, roles, repos, invites, tokens, force locks, rules, obliterate |

- The server reads a connection's role again at most every 2 s (`ROLE_SECONDS`): that bounds how
  long a removed member or a dropped token keeps access.
- **Role in a repository** (`authority.org_repo_role`, the one rule): org `Admin`; else the
  repository's own role for that member; else the org role if it reaches `min_role` and the access
  is not `Listed`; else `Reader` if `Public`; else none. An unreadable repository is `Missing` to
  org readers and `Unauthorized` to outsiders, everywhere the server answers.
- Outsiders of a public repository see only published bookmarks and the history they reach: never
  device heads, holds, the journal or introductions to peers. Each repository has its own store on
  the server, so chunks never leak across repositories.

## Who a repository is for

Access (`Org`, `Public`, `Listed`), `--least <role>` and per-member roles (`none` excludes an org
member) are set by admins with `mirai kai org repo <org> access <repo> ...` (`kai.repo`). Writers
can list new repositories; only admins change the access of listed ones.

## Shared bookmarks and device heads

- Each repository keeps one document (`authority.Refs`): shared bookmarks, one head per device,
  holds ([locks](sync.md#locks)), the journal of the last 256 moves and the obliterated files.
- `Bookmark_Move` is a compare-and-swap that needs forward ancestry (`Diverged` otherwise; there is
  no `--force`), the complete closure on the server and no blocking hold. A device moves only its
  own head, in any direction.
- `mirai kai bookmark` lists other devices' heads as `person@device`, valid for `switch` and `pull`.
- A member's head never expires by age. It retires once a bookmark reaches it, or 30 days
  (`DEPARTED_DAYS`) after its device left the org.

## Revert and the journal

- `mirai kai log --moves [bookmark] [-n N]` prints the journal.
- `mirai kai publish [bookmark] --revert <change>` publishes a new forward change with the tree of
  an earlier entry. It refuses changes the bookmark never visited, and leaves the working copy and
  the device head untouched.

## Removed for good

- Admin-only, and it sweeps at once. It marks every version of a path as removed (up to
  `OBLITERATED_MAX` files) and logs it. A path still in `main` needs `--including-tip`, which first
  publishes a change without it.

  ```text
  mirai kai org repo <org> obliterate <repo> <path> [--change <id>] [--including-tip] \
    --confirm <repo>
  ```
- The marks are tombstones that the sweep, `--verify` and history checks accept: history is never
  rewritten. A ref to a tree that names one, or an upload of one, fails `Gone`. Members reclaim them
  at their next pull and checkouts skip them with a warning.

## The org's log

Every write of the authority that others see appends time, actor, repository and action to immutable
segments. Device heads and own locks are omitted. Admins read it with
`mirai kai org audit <org> [-n N]`.

## Commit and publish

- **Commit** closes `@` (or splits the named paths) locally, without the server.
- **Backup.** A commit is uploaded by itself as this device's head without moving `main`; there is
  no `push` command. `mirai kai commit` waits 2 s for the connection (`--offline` skips it); the
  editor backs up from its watch thread ([editor team](../../mirai-editor/references/kai.md#team)).
- **Publish** checks conflicts, unpushed git plugin pins, role, secret names and ancestry BEFORE
  touching the operation log. A refusal leaves `@` open. On success the move also drops this
  device's locks on the published paths, and `@` closes in one operation.
- **Public secret guard.** Publishes and backups to a public repository ask the server for its live
  visibility and refuse any unpushed change, even one deleted later, that adds a path matching
  `SECRET_PATTERNS` (`.env`, private keys, keystores, credentials). The fix is `.kaiignore` plus
  `mirai kai undo`.
- `publish --org` or `org repo add` links a project to an org.

## Invites and joins

- Admins create single-use invites (`mirai kai org invite <org> [--role R] [--name person]`; writer
  and 72 h by default, 30 days at most). The server stores only the hash of the secret; the text
  (`kai8...`: org, secret, server address and key) is printed once.
- `mirai kai join <text>` pins the server key from the invite and redeems it inside Noise, which
  adds the device and deletes the invite atomically. Admins can revoke open invites.

## Tokens

- For bearers that are not members (build machines), with scopes `Read`, `Cache_Read` and
  `Cache_Write`: `mirai kai org token <org> new|remove`, 30 days by default, 366 at most, printed
  once as `kait...` and stored as a hash.
- CI passes `MIRAI_KAI_TOKEN` for the shared cache ([the cache](sync.md#the-cache)). Tokens do not
  push or pull workspaces.
