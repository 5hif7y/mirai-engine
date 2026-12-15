# Collaboration

Code: `collab.odin`, `collab_api.odin`, `collab_project.odin`, `collab_chunks.odin`,
`collab_files.odin`, `collab_play.odin`, `collab_invites.odin`.

Several editors share one scene over `mirai:net` (independent of the `multiplayer` plugin): the
**host** owns disk files and edit order; **guests** hold the shared scene in memory. Sessions belong
to a **Kai org repository** (`org_repo_peer`, `Reader`+ only, never outsiders even on `Public`
repos). The org server introduces peers and provides the optional fallback
[Kai relay](../../mirai-kai/references/sync.md#live-sessions).

## Entering and leaving

- Host via `--share [port]`, Session > Host or `collab.host`; join via `--join <host>`, Session's
  LIVE list or `collab.join` (name, `name@device`, >= 4 hex key prefix, or empty when sole session).
  Leave via Session > Stop/Leave or `collab.leave` (restores guest's local project). Both require
  `Edit`, a store, a Kai-linked project (`No_Org`), and no open session (`Busy`); cap
  `COLLAB_PEERS`.
- **Host setup:** snapshots and refuses unresolved Kai conflicts, backs up the revision as device
  head (`ka.backup`), discovers LAN /
  [port-mapped](../../mirai-networking/references/port-mapping.md) / IPv6 / UDP-echo candidates, and
  opens the session on the org watch (`remote.live_open`). A dropped watch has `COLLAB_LINK_GRACE`
  to reconnect; losing write access or exceeding grace closes the session.
- **Guest join:** flushes local tabs (unnamed dirty docs must be saved first), closes the local
  project while keeping the window, RPC socket and tab metadata, downloads/builds the host revision
  (`Updating`), exchanges signed Ed25519 claims (`COLLAB_CLAIM` over both session keys;
  `collab_authorize` admits only server-introduced repo peers), punches direct UDP (retrying once on
  a new UDP port after 5 s; `port_retried`), falls back to the Kai relay if both fail (switching
  back once direct UDP succeeds), syncs the scene (`Syncing`), then enables editing (`Joined`).
  Cancelling during prep keeps the local project intact.
- **Roles & rejoin:** `Reader` peers view, select and play solo (edits/undo disabled; demotion
  requires rejoin; revocation disconnects). Rejoining with the same device key reclaims the client
  ID and color and closes the stale connection.
- `collab.host` and `collab.join` return immediately; poll `collab.status` for phase, `Ended`
  reasons, `relayed` flags and `join_timing`.

## Invitations between members

- The host's Session popup lists repo peers from `remote.presence` (online first, excluding self;
  joined peers move to IN SESSION) with one-click Invite (`remote.note`).
- Incoming invites queue in `Collab.invites` (1 newest per sender, cap `COLLAB_INVITES`, accent dot
  on Session button) with Accept (requires open project matching invite org+repo), Decline (notifies
  sender) and Ignore. Without an active session, the popup lists LIVE repo sessions. API:
  `collab.invite`, `collab.answer`, `collab.status`.

## The project

- Guests export the host's Kai revision into a private lock-guarded checkout
  ([export](../../mirai-kai/references/sync.md#pull)) mounting assets directly from the machine
  store (no physical `assets/` folder, no Kai workspace, so guest `player.start` and multi-process
  network Play are refused with `LIVE_PLAYER_REFUSED`). Guests compile their own platform library
  locally (reusing verified local build/shader products; never executing remote binaries — still
  trust the host since local code/tests run with user privileges). Git plugins copy the exact commit
  from local installs (`install.copy_installed`).
- **In-place build keep:** when a host rebuild preserves `core.world_layout_hash` and
  `collab_layout_hash` (and changes only code + the shared scene), `Project` sets `keep`: guests
  build behind the session (`updating`, listed `behind` on host, Play/new agent code paused until
  swap) and hot-swap the library in place without reconnecting or resending the scene (`continued`).
- **Full reconnect:** layout changes, asset-tree changes, or incompatible builds reconnect with new
  keys and a fresh scene snapshot (a failed guest build returns to the personal project).
- **Controlled host restart:** passes `--resume-live`; warned guests wait up to 90 s for the host's
  new session, preserving queued proposals in the local store. Unanswered proposals after crashes
  become `Unknown`.

## What travels

Networking runs on its own thread (`worker_start`) over `CONTROL_CHANNEL` (reliable scene/edits),
`PRESENCE_CHANNEL` (unreliable, 12 Hz camera/selection/Play state), and `CHUNK_CHANNEL` (reliable
file chunks).

- **Initial scene & late arrivals:** full `scene.capture` on enter (loaded via `scene.replace`),
  followed by host's `changed_files` since the shared revision (removals before additions to keep
  IDs). Only the host may switch scenes (sequenced snapshots; guest edits ignored until acked).
- **Field-level diffs (`COLLAB_EDIT_INTERVAL`):** pulled directly from the
  [document journal](document.md#edits-and-undo) by persistent `core.Id` and `saved_fields`
  (including live open gestures and cancellations via `Collab_State.told`). Concurrent edits to
  different fields of one component merge cleanly; conflicts on the same field converge to host
  order (`Collab_State.crossed` reconciles echoed guest edits).
- **Undo & selection:** remote edits do not enter local undo history; per-author undo reverts only
  local steps ([undo by author](document.md#undo-by-author)). Remote selections outline in peer
  color without locking anything. Remote agent figures/outlines travel via `Agents` (chats stay
  local). Guests write nothing to disk.
- **Asset edits:** writers may edit existing assets (not delete/move/switch scenes/change project
  settings or plugins); host re-checks role/path/asset validity before applying and
  [crediting the author](kai.md#authors). Open strokes <= `COLLAB_INLINE_MAX` send via
  `File_Inline`; larger/stored files transfer chunks on `CHUNK_CHANNEL` (`COLLAB_CHUNK_ASK`, sender
  serves only announced `Collab_State.served`, receiver verifies hashes; `collab.status.fetching`
  counts active transfers). Prefab instances travel as entity rows + asset file.

## Proposals of code and imports

- **Agent & IDE code proposals:** ACP workers in a live session use private scratch and call
  turn-only `agent.workspace` to open a detached source folder (excluding assets) pinned to the
  turn's revision; `finish` builds and tests before submitting. External IDEs call `collab.propose`
  with absolute `folder`, `revision` (current or last 16 host bases) and Odin `paths` under
  `game/` or `editor/` (no generated files/links/moves/deletes; validated by `live_path_check` and
  bounded by `LIVE_CHANGES`, `LIVE_PROPOSAL_BYTES`, `LIVE_PROPOSALS`, `LIVE_HELD_BYTES`).
- **Transport & auto-sync:** code proposals push a signed Kai change under a 1-hour `live/<rev>`
  ref. The host queues proposals one at a time, three-way merges changed targets, builds and runs
  project tests in a detached folder, swaps on pass (restoring files on load failure), and
  advertises the new revision. Publishing to Kai stays a separate host action.
- **Guest imports:** stage into a separate asset-only folder from the guest's store/memory registry
  (shader-generating imports require the host) and wait in `collab.proposals` for explicit host
  `collab.review` (`Accept`/`Reject`).

## Compatibility

Both ends require matching `COLLAB_VERSION`, pinned revision, source digest, and World table layout
hash (checked in Hello and after in-place guest swaps).

## The host's networked games

While hosting, host Play always serves a networked game
([networked Play](../../mirai-networking/references/multiplayer.md#networked-play)) and freezes the
starting scene in `.mirai/play/play.scene`.

1. Guest clicks **Join game** (`play.join`), requests `Play_Scene_Request`, and loads the frozen
   `Play_Scene` snapshot into a separate Play World (document/history untouched).
2. The game connects over its own direct UDP port (IPv4/IPv6; Kai relay does NOT carry game
   traffic — host menu warns when relayed). Leaving/disconnecting returns to Edit; while joined,
   local `play.start` is refused (AI turns may still run).

## Where each one plays

Solo Play/Simulate runs on a private local copy (never shared; document edits keep flowing unless
the host replaces the scene). Guests can join/leave the host's networked game from Edit (`play.join`
/ Stop / Esc). Top-bar avatars and `collab.status` (`playing`, `serving`, `in_game`) indicate who
serves, joins, or plays solo.
