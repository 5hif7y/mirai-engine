# The machine, the org and invites

Identity, org documents, roles, shared bookmarks, revert, obliterate, org audit logs, commits,
publishes, invites and tokens (`kai/machine.odin`, `kai/told.odin`, `kai/org.odin`, `kai/authority`,
`kai/remote/team.odin`, `cook/kai/team.odin`). Exceeding bounds returns `Too_Large` or
`Invalid_Argument`.

## The machine

- Each machine has one Ed25519 device key whose seed lives in owner-only `kai-identity` at the
  machine root (`store.machine_root`). New default pack layouts reuse this key in place.
  It is created exclusively on first use. Unreadable files are preserved and refused.
  Local profile and org refs belong to their own pack layout.
- `Team` (`kai/remote`) stores local non-authoritative copies in the machine's store (never synced):
  - `kai-machine/profile` (`Note`): person and device display names (`mirai kai org me`).
  - `kai-server/org-<org>` (`Told`): server address (`host:port#key`) and last-read org document.
  - `kai-server/refs-<org>-<repo>` (`Told`): last-read refs document (history kept by sweep).
  - `kai-machine/repo-<local>`: link from local repo to org repo (`team_link`).
- `t.generation` increments on server updates; `team_org_forget` drops local copies without
  touching the server. Failures populate `t.why` in temp allocator.

## The org

- An org is one server document (`authority.Org`, `org/<org hex>`): 16-byte id, name,
  `Cache_Policy`, free-org `maker`, sorted `members` (key, `kai.Role`, person/device names),
  `departed` keys, sorted `repositories` (id, name, `Repo_Access`, `min_role`, per-member `roles`),
  and open invite/token hashes. Keeping one document enforces cross-field invariants (at least one
  admin -> `Last_Admin`, unique case-insensitive repo names, atomic invite redemption) under one
  conditional write.
- Names are 1..64 UTF-8 bytes without control chars; repository names must also be valid folder
  names on all OSes (no separators/wildcards/colons/Windows device names/trailing dot or space).
  Removing a member also removes invites and tokens they created.
- `mirai kai org new <name> --server host:port#key [--operator hex]` creates an org with this
  device as admin (requires operator secret unless server runs `--open`, which limits free orgs to
  1/device, 3/address/day, `--open-quota`, and `--max-orgs`; [server](server.md#the-server)).
- `Org_Read` returns the full doc to admins; non-admins see only readable repos (no invites/tokens);
  role `None` members see only peer members sharing a repo; non-members get `Missing` unless a repo
  is public.

## Roles

| Role | Reads | Writes |
| --- | --- | --- |
| `None` | Public repos, repos listing it | Per-repo granted writes only |
| `Reader` | Org repos and holds | None |
| `Writer` | Org repos and holds | Uploads, shared bookmarks, locks, cache, new repos |
| `Admin` | All repos, invites, tokens, audit log | Members, roles, repos, invites, tokens, force locks, rules, obliterate |

- The server refreshes a connection's role at most every `ROLE_SECONDS` (2 s).
- Effective repository role (`authority.org_repo_role`): org `Admin` -> `Admin`; explicit repo
  override -> that role; else org role if `>= min_role` and access != `Listed`; else `Reader` if
  `Public`; else none. Unreadable repos return `Missing` to org readers and `Unauthorized` to
  outsiders (`authority.repo_seen`), enforced across `Org_Read`, `Refs_Read`, `Graph`, chunks and
  `Watch`.
- Public repo outsiders (`!authority.org_repo_peer`) see only published bookmarks and reachable
  history — never device heads, holds, journal or peer introductions. Each repository uses its own
  store on the server so chunks never leak across repos.

## Who a repository is for

- Repository access (`Org`, `Public`, `Listed`), optional `--least <role>`, and per-member overrides
  (`none` explicitly excludes an org member) live in the org document, managed by admins via
  `mirai kai org repo <org> access <repo> ...` (`kai.repo`). Writers can list new repos; only
  admins change access on listed repos.

## Shared bookmarks and device heads

- Each repo keeps `authority.Refs` (`refs/<org>/<repo>`): shared bookmarks (`main`, etc.), device
  heads (per key), holds ([locks](sync.md#locks)), the last `MOVES_MAX` (256) bookmark moves
  (`moves` journal), and `obliterated` tombstones. Active uploads live in `authority.Uploads`.
- `Bookmark_Move` requires CAS (`expect` -> `next`), strict forward ancestry (`Diverged` otherwise;
  no `--force`), complete server closure, and no blocking holds. `Head_Set` moves only the caller's
  own device head (no forward restriction).
- `mirai kai bookmark` lists shared bookmarks and other devices' heads as `person@device` (valid
  targets for `switch` and `pull`).
- Member device heads never expire by age; they retire once reachable from a bookmark or
  `DEPARTED_DAYS` (30) after leaving the org (`Org.departed`, `DEPARTED_MAX`).

## Revert and the journal

- `mirai kai log --moves [bookmark] [-n N]` (`kai.log` with `moves`) prints the bookmark journal.
- `mirai kai publish [bookmark] --revert <change>` (`kai.publish` with `revert`) creates a new
  forward change over the bookmark with the tree of an earlier journal entry, uploads without moving
  the device head, and records `why = Revert`. Refuses changes the bookmark never visited; the
  working copy stays untouched until `pull`.

## Removed for good

- Admin-only `mirai kai org repo <org> obliterate <repo> <path> [--change <id>] [--including-tip]
  --confirm <repo>` adds target object hashes to `Refs.obliterated` (max `OBLITERATED_MAX`, 4096),
  logs an `Obliterate` move on `main` and an org audit entry, and sweeps immediately with `reclaim`
  (paths still in `main` require `--including-tip`, which first publishes a removal change).
- Obliterated hashes are declared tombstones ignored by sweep, `--verify` and `history_lacking`
  (`Span.obliterated`), never rewriting history. Moving a ref to a tree naming a tombstone or
  uploading it fails `Gone`. Member stores reclaim them on next pull; checkouts skip them with
  `<path> was permanently removed by admin` (`Workspace.left`).

## The org's log

- Every visible authority write appends one line (`timestamp`, actor key, repo or `-`, action) to
  immutable CAS-updated segments `log/<org>/<n>` (rolled at `AUDIT_SEGMENT`, 256 KiB). Device heads
  and own locks are omitted. Admins read via `mirai kai org audit <org> [-n N]` (up to
  `AUDIT_READ_MAX`, 512 KiB).

## Commit and publish

- **Commit** (`mirai kai commit [-m text] [path...]`, `kai.commit`): closes `@` (or splits named
  paths) locally without needing the server.
- **Backup:** automatically uploads the newest unbacked commit (`backup_pending`) as this device's
  head (`person@device`) without moving `main`. `mirai kai commit` waits `BACKUP_WAIT` (2 s) for
  dial/handshake (`--offline` skips); the editor's watch thread backs up after workspace ops/jobs
  ([editor team](../../mirai-editor/references/kai.md#team)).
- **Publish** (`mirai kai publish [bookmark] [-m text] [--org O] [--retry]`, `kai.publish`): checks
  conflicts, unpushed git plugin pins (`cook/install` `pin_unpushed`), role, secret-named paths on
  public repos, and bookmark ancestry (`publish_descends`) BEFORE mutating the op log. Refusals
  leave `@` open and untouched. On success, uploads as device head, CAS-moves the bookmark, drops
  this device's locks on published paths, and closes `@` in one op.
- **Public secret guard:** publishes and backups to public repos check server-side visibility live
  and refuse any unpushed change (even if later deleted) adding paths matching `SECRET_PATTERNS`
  (`.env`, `.env.*`, `*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.jks`, `*.keystore`, `id_rsa`/`dsa`/
  `ecdsa`/`ed25519`, `credentials.json`, `.npmrc`, `.netrc`), naming up to 3 paths and the fix
  (`.kaiignore` + `mirai kai undo`).
- Unlinked projects explain how to link (`link_missing_why`); `publish --org` / `org repo add`
  lists and links; `project_clone` creates a workspace for an org repo in an empty/new folder.

## Invites and joins

- Admins create single-use invites (`mirai kai org invite <org> [--role R] [--name person]`,
  default `writer`, `INVITE_SECONDS` = 72 h, max 30 days): server stores only the hash of a 32-byte
  secret and prints `kai8<base32(org, secret, host:port#key)>` once.
- Joining (`mirai kai join <text>`) pins the server key from the invite, redeems inside Noise
  (`Invite_Redeem`), and atomically adds the device and deletes the invite. Admins can revoke open
  invites (`Invite_Drop`, `kai.invite`).

## Tokens

- Non-member org credentials with scopes `Read`, `Cache_Read`, `Cache_Write` (`mirai kai org token
  <org> new|remove`, default 30 days, max 366, printed once as `kait...`, stored as hash).
- `Token_Use` binds up to `TOKENS_PER_SESSION` (4) tokens per connection; revoked/expired tokens
  drop within `ROLE_SECONDS`. CI/build machines pass `MIRAI_KAI_TOKEN` (`cook/kai.TOKEN_ENV`) for
  shared cache access ([the cache](sync.md#the-cache)); tokens do not push or pull workspaces.
