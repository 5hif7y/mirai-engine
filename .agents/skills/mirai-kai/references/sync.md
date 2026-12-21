# Sync: the connection, backup, publish and pull

Code: `kai/{noise,wire,chunks}.odin`, `kai/remote/`, `kai/cache/`, `kai/hub/server.odin` and
`cook/kai/`. The public HTTP API and native Play have separate endpoints.

## The connection

- Noise NNhfs (X25519 + ML-KEM-768, ChaChaPoly, SHA-256) over one TCP stream, prologue `kai/20`
  (`NOISE_PROLOGUE`). The banner `KAI0020` (`WIRE_BANNER`) precedes the handshake, so a version
  mismatch fails at once with `Error.Version` ("update Mirai") on both ends.
- Both ends sign the handshake hash with their Ed25519 device key. Clients dial `host:port#<key>`
  (IPv6 in brackets) and refuse another key: no CA or TLS. Ephemeral keys are zeroed on return.
- After the handshake each frame is a length and one sealed payload; a malformed one ends the
  connection. An error that is not a refusal closes the session (`Unreachable`, or `Corrupt` for a
  malformed answer).

## Requests and refusals

The requests are the kinds of `kai/wire.odin`; a connection serves them in order. The zero
repository (`kai.CACHE`) is the org's cache. Refusals become `kai.Error`; the ones that need
explaining:

- `Moved` and `Diverged` give `Stale`: pull and publish again.
- `Locked` names the holder and the path; `Stale` on a lock says main has another version.
- `Busy` gives `Unreachable`, `Full` gives `No_Space`, and `Gone` (obliterated) gives `Missing`.

Chunks travel as the store keeps them, without encoding again, and are checked against their address
on receipt.

## Push

The upload behind backups and publishes:

- It asks the server what it lacks and what room the quota leaves, so an oversized push sends
  nothing (`No_Space`); it resumes where it was cut.
- `Head_Set` moves the head only when its whole closure is on the server and every new change has a
  valid signature.
- Objects first, refs last: an upload needs no trust and only the last step needs the authority.

## Publish

- The closed change is written to the store alone, uploaded as the device head, and then the
  bookmark moves by compare-and-swap. Any failure leaves the operation log and `@` untouched; a lost
  race keeps what it uploaded.
- If the process dies between the server's move and the local operation, the next `pull` closes `@`
  without a conflict. `--retry` pulls first and aborts if conflicts appear.

## Pull

- A machine keeps the whole history of changes and folders of what it pulled, so `log`, `status` and
  merge bases work offline. File bodies come when needed: `switch`, `restore`, content `diff`; a
  partial workspace fetches only its paths.
- `pull [bookmark|person@device]` fetches the files of the target and of the merge bases, then
  merges local work into a new working change. An offline pull integrates what an earlier one
  brought.

## Members as sources

- Large downloads take chunks from the server and, at once, from members whose open editor holds the
  same revision of `main`. It is an accelerator, never on the path of correctness: what a peer lacks
  or a meeting that fails (symmetric NAT) comes from the server. There is no relay for chunks,
  because the server already holds everything a bookmark reaches.
- The two ends meet by a TCP simultaneous open from the port of their server connection, so nothing
  listens on a member's machine. The server introduces them, giving each the other's key for that
  meeting: a peer cannot check membership by itself, and a removed member is introduced to nobody.
  Outsiders of a public repository are never introduced.
- A peer serves only chunks in the closure of the introduced revision, never refs or cache keys.
- `kai.status` reports `members_met` and `members_sent`.

## Locks

- A **lock** is a writer's hold on a path or folder with no expiry. It is `Stale` if the file is
  behind `main` and `Locked` if another holds it (`--force` for admins). Publishing those paths or
  `lock --release` ends it.
- A **rule** is an admin's standing hold (`org repo hold`) for named holders or a least role; it
  persists across publishes.
- Holds block the move of a bookmark on the server, never a local commit or backup. The editor locks
  a file no driver merges (or over 64 MiB) once, on its first edit.

## Watch and notes

- An open editor keeps one connection watching each org. A removed member stops receiving events at
  once. Presence lives in server memory.
- `remote.note` delivers a small bounded message to a member's open editors; it carries the
  invitations of [live sessions](../../mirai-editor/references/collaboration.md).

## Live sessions

- A session belongs to a repository and lives as long as the host's watching connection. The host
  needs `Writer`. Only members with a role in the repository see it, even if it is public.
- Joining exchanges session keys and UDP candidates; a UDP echo on the Kai port shows each end its
  own endpoint and never amplifies.
- Direct editing is on every plan. Only a [Pro org](server.md#org-plans-and-billing) with relay
  budget can relay, after the direct attempts fail, and only sealed editor datagrams under the
  [server limits](server.md#limits-and-quotas). The guest drops the relay once an authenticated
  [direct path](../../mirai-networking/references/networking.md#connections) carries fresh data.
  Gameplay always uses direct UDP.

## The cache

- Order: local derived data (DDC), direct peers on either plan, the hosted DDC for Pro, a local
  rebuild. An outage never prevents or delays an offline build; the client backs off.
- **Trust.** A writer can publish a wrong output for a key and no protocol fixes that. So writing is
  its own scope, the first output of a key stands (every machine gets the same bytes), the cache is
  per org, and an admin purges what was set since a date (`org cache --since`). A policy of tokens
  only requires a token even from writers.
- Clients verify chunks and the whole object, and accept only matching mesh and texture ids, kinds
  and versions: never executable or shader code. A rejected result is a miss.
- Keys hold the engine and format versions, never the host platform: meshes and textures cook to the
  same format everywhere. GPU block encoders may differ in bits; the first write wins.
- The hub introduces LAN peers first (same observed IP), then WAN if `MIRAI_DDC_WAN=1`.
  `MIRAI_DDC_METERED=1` or `MIRAI_DDC_NO_SERVE=1` stop serving. Producers must be members with
  writer rights or bear a valid cache-write token.

## With the server away

`status`, `diff`, `log`, `commit`, `switch` and `restore` of local revisions, `undo`, `redo`,
`resolve`, sandboxes, sibling workspaces, `prune`, a cached `pull` and builds all work. Backups,
publishes, fresh pulls and clones, administration, locks and shared cache lookups need the server.
