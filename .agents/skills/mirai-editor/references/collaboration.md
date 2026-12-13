# Collaboration

Code: `collab.odin`, `collab_api.odin`, `collab_project.odin` (the session's thread with the org's
server and the keys of the session), `collab_chunks.odin` and `collab_files.odin` (the files that
travel), `collab_play.odin` (the host's networked games) and `collab_invites.odin` (invitations
between the members of the project's Kai org).

- Several editors share one's scene. The **host** owns the file and orders the edits; a **guest**
  receives the whole scene on entering and keeps its copy in memory.
- A session is one of a **repository of the project's Kai org**: only members with a role of their
  own in it (`org_repo_peer`, `Reader` or more) see and join it, never outsiders, also on a
  `Public` repository. The org's server lists the sessions and introduces the editors; the session
  normally runs over direct UDP (`net`). A failed direct handshake can use the bounded
  [Kai relay](../../mirai-kai/references/sync.md#live-sessions).
- It is edit collaboration: each editor plays its own copy, or joins the host's networked game
  ([where each one plays](#where-each-one-plays)). It uses only the `net` transport (`mirai:net`),
  which belongs to the engine, not the `multiplayer` plugin's game network: collaborating does not
  depend on the project's plugins.

## Entering and leaving

- A session is hosted with `--share [port]`, Session > Host or `collab.host`, and joined with
  `--join <host>`, Join on a row of Session's LIVE list or `collab.join` (`host`: a name,
  name@device or at least 4 hex digits of its key; empty: the only session). The name comes from
  `--name`, the Name field of Session or `name` of the API. It is left with Session > Stop (host)
  or Leave (guest), or `collab.leave`, which restores the guest project. `--share` and `--join` wait
  up to `COLLAB_ASKED_WAIT` for the project's workspace to know its org.
- Hosting and joining require `Edit`, the store the editor started with (`--store`, else the
  machine's), a project with an assets folder that is a Kai workspace of an org's repository
  (`No_Org`) and no open session (`Busy`). `COLLAB_PEERS` editors fit. Joining replaces the project
  in the current window. Only share with trusted writers. Their code and tests run locally
  without a review prompt. A workspace isolates files, not native code.
- **Hosting** records the working copy and refuses unresolved Kai conflicts before offering a
  revision, including after a build (`collab_revision`). Its thread (`Collab_Link`) backs it up
  as this device's head (`ka.backup`: main does not move), asks the server's echo where its UDP
  comes from, and opens the session on its watching connection (`remote.live_open`) with its key
  of the session and its addresses: its network (`address_lan`), what its router mapped
  ([port mapping](../../mirai-networking/references/port-mapping.md), waited for up to
  `COLLAB_MAPPING_WAIT`) or its global IPv6, and what the echo saw. A dropped watch has
  `COLLAB_LINK_GRACE` to reconnect. Kai restores the announcement, the host refreshes roles
  and relayed guests renew their routes. Losing write access or exhausting the grace period
  closes the host transport and disconnects guests. The reason stays in `collab.status`.
- Joining flushes all tabs, including uncommitted edits, before preparing and before replacing
  the local project. Save unnamed dirty documents first. The guest never switches the personal
  Kai workspace. The editor closes the project, keeping the window, RPC socket and tab list.
  Returning opens the local files from disk without the previous undo history.
- `Updating` finds the host by device key, downloads its revision into a private directory and
  builds the project locally. `Connecting` asks the server to introduce that exact device at
  that revision. Both peers send datagrams (`live_punch`). The guest tries all three possible
  endpoints, including IPv6 even when the server saw another address through a tunnel.
  If the direct handshake times out after five seconds, the guest tries one new UDP port.
  It repeats the echo, introduction and signed handshake for the same host device and
  revision without downloading or rebuilding. A refusal or cancellation ends the attempt.
  `collab.status` reports the current `port` and whether the guest retried (`port_retried`).
  The guest keeps the bound socket across builds. Each new project starts a fresh
  authenticated connection and worker after the previous worker stops. Leaving closes the socket.
  Each guest has its own punch schedule. `Syncing` waits for the host's scene,
  then `Joined` enables editing. Cancel during preparation keeps the personal editor open.
- **Who is admitted.** Each end has a key of the session (`wire.dh_key`); the guest's claim is its
  Kai Ed25519 device key signing `COLLAB_CLAIM` and both session keys (`collab_claim`). The host's
  `net.Host` admits (`collab_authorize`) only a key the server introduced, of a guest with a role
  in the repository, whose claim is valid; one that arrives before the server's introduction
  waits (`Pending`) and is admitted once it comes. Its changes are recorded under that device key
  ([authors](kai.md#authors)).
- **Readers** see the scene, move, select and play locally. Scene and file edits, undo and redo
  are disabled. The host checks the sender's role and edit author. A promotion takes effect with
  a new Welcome. On demotion to Reader the writer must rejoin for a fresh snapshot. Revocation
  disconnects the guest.
- **When both direct attempts time out**, the introduced guest can request a relay on the
  existing Kai connection. The host still owns the session. Only this pair's encrypted packets
  use the relay. Peers keep probing UDP and switch back on an authenticated direct response.
  A reconnect to the same host can resume this route with new keys. `collab.status` reports
  `relayed` for the session and each peer, plus counters in `transport.relay`.
- **Rejoining.** Each editor has an id (`Collab.client`, in the Hello). Only the same device key
  can reclaim that id. An editor that enters again while
  the host holds its previous connection takes its place and its color, and that connection is
  closed with what it had selected. Whoever leaves the session's list retains nothing.
- `collab.host` and `collab.join` return at once. Query `collab.status` for the phase; `Ended`
  gives the reason the session stopped and what to do. During a reconnect, an edit fails with
  a request to wait for the connection. Once joined, a refusal to edit indicates a reader.

## Invitations between members

- `collab_invites.odin`. A host's Session popup lists under MEMBERS the members the org's server
  says have a role of their own in the repository (`remote.presence`, which the team's watch reads
  on watching, on each `Presence` or `Org` event and after a reconnect: `kai_watch_presence`), but
  this device, the online first with a green dot (an editor of theirs watches the org now, however
  many connections it holds) and the offline after with a muted one. Invite on an online member
  sends in one click a note through the org's server (`remote.note`) that reaches that member's
  connected editors; an offline one cannot be invited from the popup, and with the server away
  disconnected editors appear offline. Members who join move to IN SESSION. A direct connection
  keeps them online while their personal project's watch is closed. Leaving clears the seat and
  a new invitation can be sent once their personal project reconnects.
- Each frame the editor takes the notes the team's watch received
  ([Kai in the editor](kai.md#team)) into `Collab.invites`, dropping those whose sender is no
  member of the org: one invitation per sender, the newest, up to `COLLAB_INVITES`. While one
  waits the Session button shows an accent dot in place of the green one, and the popup lists
  INVITATIONS (who invites, to which repository) with Accept (joins the sender's session; a
  refused join keeps the invitation), Decline (tells the sender by note and drops it) and Ignore
  (drops it, telling nobody, blocking nothing). Accept, by the popup or `collab.answer`, joins only
  while the open project is of the invitation's org and repository (`collab_invite_fits`): a join
  uses the open project's link, so an invitation of another org or repository says to open that
  project and stays.
- Without a session, the popup lists under LIVE the sessions others host of the open repository,
  as the watch read them (`kai_watch_sessions`, again on each `Sessions` event), each with Join.
- `collab.status` gives `sessions`, `members` (with `online` and `joined`) and `invites`;
  `collab.invite` offers to a member and `collab.answer` answers an invitation, each by a name or at
  least 4 hex digits of a key.
- Tests: `collab_invites_keep_one_offer_per_sender_and_mark_declines`,
  `collab_members_put_the_online_first_and_leave_this_device_out`,
  `collab_invites_fit_only_the_project_of_their_org_and_repository`,
  `collab_invite_answers_move_the_invitation` and
  `the_share_popup_lists_invitations_with_their_answers` (`collab_invites_test.odin`);
  `collab_notes_read_back_and_refuse_what_is_none` (the note's bytes) and a member shown online,
  a note delivered and everyone offline with the server away through a server in
  `editor_kai_publishes_through_the_server_and_a_launcher_clones_it` (`kai_test.odin`).

## The project

- The host backs up a Kai revision for the active build. The guest downloads its graph and
  [exports](../../mirai-kai/references/sync.md#pull) into a fresh private directory, fetching
  only the chunks it still needs after local copies and reads. The registry mounts assets
  directly from the machine store. The guest checkout has no physical assets directory, so a
  guest plays the session's game in its editor: `player.start` and a network Play that needs a
  separate `mirai-player` (online players or a dedicated server) are refused
  (`LIVE_PLAYER_REFUSED`). When a kept session advances a revision, memory drops each file the
  revision now holds as memory had it (`asset.registry_store_settle`); only what differs stays.
  The temporary directory has no Kai workspace. A lock protects live checkouts while the next
  join removes abandoned directories. The machine store can retain downloaded content.
- Guest code runs locally with the user's privileges. The host must be trusted. The temporary
  project isolates files from the personal project. It does not sandbox native code.
  The guest needs a library for its platform. Git plugins require the same installed source and
  commit locally. `install.copy_installed` checks out that commit from the local repository
  without using the host's URL or copying local edits. An editor library is platform specific.
- Every guest compiles its own library. Only the machine's local
  [project library cache](../../mirai-projects/references/build.md#fingerprint) is reused;
  native code never comes from another machine.
- Ordinary edits travel over the session. Play uses the loaded project until an explicit host
  Build succeeds. A failed compilation leaves the published revision unchanged. When the host
  loads changed code, it advertises a new backup revision and guests stop Play. The host waits
  for Play to end and edits and files to settle before sharing. The digest follows Kai's ignore
  rules, including the Git plugin checkouts the manifest names.
- **A build of the same World keeps its guests.** When the host's new library lays out every
  place of the World as the one before (`core.world_layout_hash` and `collab_layout_hash` both
  unchanged, so nothing migrated), `Project` carries `keep`. Each joined guest stays in the
  session, `behind` in the roster, with its connection, keys, journal and files. The host holds
  the session's traffic only while its revision goes up (`publish_ms`); what both ends edit
  meanwhile travels after. The guest builds that revision behind the session (`updating`).
  Until it loads, Play, the host's game and new agent code are refused there. At a quiet frame
  it takes the library in place and says Hello again on the same connection. The host clears
  `behind` once revision, source digest and layout match: no new session and no snapshot.
  The last revision named wins: a notice cancels a build under way, which restores the sources
  it changed, and a build already made loads first.
- **Any other build reconnects.** A changed layout (`keep` 0), a revision that changes more
  than code and the shared scene's file, a guest build of another layout or a session that
  ended meanwhile: the guest reauthenticates with new session keys and receives a fresh
  snapshot. A newer revision during preparation takes precedence. A guest whose build fails
  returns to its personal project with the reason.
- Alongside source changes the guest can accept a saved copy of the same shared scene,
  including one created by an import, if its identity, flags and ownership still match.
  A verified build in the private checkout can replace the library in place, retaining the
  application, socket and active tasks. A changed simulation layout goes through the host's
  migration checks. Changes to Shared or Editor storage require a new application. A full
  replacement ends active tasks and resets guest undo. A different asset tree uses a fresh
  checkout. After closing the database the editor moves the guest's chat folder only between
  checkouts of the same live client and host. Leaving drops this temporary history.
  Both paths can reuse verified local build products and shader generation.
  This is the personal project on first join and the temporary project on reconnect. It reads
  generated files only, skips a busy CLI build and checks the rebased records against the
  host's exported sources. Personal edits, Kai metadata, chats and locks stay out of the copy.
  A headless window keeps the connection choices for Codex and Claude in its API session.
  Custom commands stay project-local.
- A controlled host restart announces the interruption and passes `--resume-live` to the new
  editor. It verifies the project, org, device and code before sharing. Guests that received
  the notice wait up to 90 seconds for that host's new session. A normal Stop or crash ends
  the session. A controlled restart preserves queued proposals in the local store. The new
  editor rechecks queued code and keeps imports for review. The host records the writer in
  Kai and confirms the loaded proposal to the same device and client after it rejoins.
  Other disconnects mark unanswered proposals as `Unknown`. Check the shared files before
  resubmitting. A restart deferred until an API call answers keeps the candidate being loaded.
- `collab.status` reports the build revision, source digest and whether this is a temporary
  project. Its guest `join_timing` runs from Join or receipt of a new revision to the first
  applied snapshot, or to the library swap of a session that went on (`continued`).
  `interrupted_ms` is how long the guest could not edit: the swap alone when continued, the
  switch and sync when the session lasted until a reconnect, otherwise all of `total_ms`.
  The host's build and backup precede the timer; the host reports the backup as `publish_ms`.
  `reloaded` is true only for a successful in-place reload.
  See `live_checkout_test.odin`, `live_window_test.odin` and `collab_live_test.odin`
  (`a_build_of_the_same_world_keeps_the_guest_and_its_edits`,
  `a_build_of_another_world_reconnects_the_guest`,
  `a_kept_guest_is_current_at_the_hosts_revision_only`).

## What travels

- **The whole scene**, once on entering: what `scene.capture` writes, as one message over the
  reliable channel. The guest loads it with `scene.replace`: one that does not fit whole leaves its
  world as it was and ends the session. The files it needs are the temporary copy, at the host's
  revision ([the project](#the-project)).
- The network half of the session runs in its own thread (`worker_start`): an editor busy for a
  while (generating a game's world, a long frame) keeps responding and nobody gives it up for gone.
- Channels: `CONTROL_CHANNEL` (reliable: the scene, edits and messages), `PRESENCE_CHANNEL`
  (unreliable) and `CHUNK_CHANNEL` (reliable: the chunks of files). The session's UDP is wrapped
  (`remote.live_transport`) so the server's echo and the punches never reach the session.
- Reliable messages wait in each peer's queue (`Collab_Peer.out`) and stream into the channel as
  it drains (`message_send` with `sent`); the pieces they arrive in are joined in
  `Collab_Peer.incoming`. Collaboration never cuts a message itself: the transport does.
- **The differences**, every `COLLAB_EDIT_INTERVAL`: per component and entity, identified by
  `core.Id`, the fields of each row that changed (`core.Entity` fields as `Id`), the whole row when
  the others have none, whether it was turned off or on by itself and the `Id`s of the rows that
  left. Only the tables a scene stores. An entity reborn with its `Id` (a prefab operation replaces
  the world) does not leave: the rows of its previous handle do not delete it.
- **By field.** A field is what `saved_fields` lists of the component: each non-`transient` field,
  those of a nested struct one by one, an array whole. Whoever receives a difference writes those
  fields and leaves the rest of the row as it has it, so two editors that change different fields
  of one component of one entity both keep their change.
- They come out of the [document's journal](document.md#edits-and-undo), without a copy of the
  world: the rows the journal took since the previous read (commits, undo, redo), with what they
  held before and the `Id` of an entity that is no longer there; those the world and the journal
  do not share yet (an open gesture travels live); and those that were counted that way in the
  previous send (`Collab_State.told`, with what was told of them), so that a cancellation also
  travels. Each is compared with what the others have of it and only what differs goes; the off
  state travels when it differs from the one the others have.
- **Presence**, every 1/12 s over the unreliable channel: camera, up to 16 selection ids (in Edit
  only), whether it is in a Play or Simulate of its own, whether it plays the host's game and, if
  it serves a networked game, what its plugin offers of it (`Play_Provider.offer`).
- The other editors are drawn as the agents' [figure](editor.md#figures-of-whoever-works), in their
  color: the eyes at their camera and turned toward where it looks, with their initial and their
  name. They are forgotten after 3 s without data.
- Whoever is in their own Play or Simulate also carries a ring under the figure and shows no
  selection; whoever plays the host's game, the ring in the host's color.
- **Selecting holds nothing.** What another editor selected is outlined in their color
  (`collab_highlights`), also over the selection of whoever looks, and that is all: every editor
  and every agent edits it like the rest.
- **Each editor's agents** (`collab_agents.odin`, `Agents` message, reliable): figure, color,
  glyph, name and what the turn changed while awaiting review (up to `COLLAB_AGENT_IDS`). Each
  editor sends its own on changing and every so often while it has any, so whoever enters later
  sees them, and the host forwards them. The others draw the figure and outline what changed; the
  chat stays with whoever launched it. In the AI panel, Layers > Shared chat lets writers
  explicitly share an editable plain-text excerpt of a turn, conversation or task summary
  (up to 4095 bytes). Only one excerpt per peer is visible to this session, including late
  arrivals. Unshare removes the displayed copy. It never becomes automatic agent context.
- **Game design** (AI panel > Layers) stores up to 16 movable idea cards in `design.mirai`
  in the project root. Select a card, edit or drag, then Save. Link selection records the
  entity ID. Ask AI inserts the idea into a private draft. The host saves each card after
  checking writer access and its previous contents. Guest changes arrive through the reliable
  channel, and guests keep cards in memory. A different edit of that card requires refreshing
  the selection.
- **Prefab instances** have no channel of their own: they are rows of their entities and travel
  as edits, and the prefab an operation wrote travels as the asset file it is. Between
  the two an editor may hold instances of a file it does not have yet: they read as stale and no
  end refreshes them by itself ([overrides](prefabs.md#overrides)).
- **Pings** (`collab_ping.odin`): [figures](editor.md#pings).
- **Asset files** (`collab_files.odin`). A writer can edit existing assets, including an
  imported material or a painted texture. Only the host can manage project files, switch scenes
  or change the kind of the document. Project settings, plugins and panel definitions are fixed
  until the session ends. Guests can edit entities, open asset documents, set local preferences
  and [propose imports](#proposals-of-code-and-imports). To let a guest edit a section, the host
  opens the section as the shared scene.
- **Transfer.** During an open stroke, files up to `COLLAB_INLINE_MAX` travel directly in
  `File_Inline`. Larger in-memory strokes wait for the gesture to end so that only the final
  image enters the store. For stored files the sender sends the path, address,
  size and presence in `File`. On `CHUNK_CHANNEL` the recipient asks for missing chunks in groups
  of up to `COLLAB_CHUNK_ASK`. The sender serves only chunks of files it announced
  (`Collab_State.served`). The receiver checks their addresses. The `fetching` field of
  `collab.status` counts transfers in progress.
- **Acceptance.** The host checks the writer's connection, role and target path when a transfer
  starts and again before applying it. A guest cannot remove a file, write through a mount or
  link, replace the shared scene, send invalid asset data or change its identity, owner, flags,
  type, version or import metadata. The host [credits the author](kai.md#authors) and forwards
  the edit after applying it. Guests keep changes in their registries in memory until they leave.
- **Late arrivals.** After the scene, the host sends the current state of paths changed through
  the editor since the shared revision (`Collab_State.changed_files`), including files already
  flushed to disk. Removals precede additions so a moved asset keeps its id. A new shared build
  establishes a new base.
- The tests in `collab_live_test.odin` include
  `a_guest_the_server_introduced_joins_directly_and_files_travel_as_chunks`
  and `a_reader_edits_nothing_and_a_revoked_guest_is_let_go`. The tests in `prefabs_test.odin`
  cover permissions, late arrivals and transfers across role and connection changes with
  `guests_edit_assets_but_only_the_host_changes_the_project_and_scene`,
  `a_late_guest_gets_flushed_moves_and_deletions_in_memory` and
  `only_the_same_writer_can_finish_an_asset_edit`.
- Bar avatars in [panels](panels.md#layout).

Edits:

- Playing does not cut collaboration: Play and Simulate run on a copy, so the differences come
  from the document and those of others are applied while someone plays. If the host replaces the
  scene, the run of whoever receives it stops ([Play](editor.md#play)).
- A guest sends its edits to the host, which applies them and forwards them to all, sender
  included: all converge to the host's order, which decides a field two editors changed. Before
  applying what arrives, each editor sends its own. What was applied is taken by the journal field
  by field, without a step or reader: it does not come back as its own.
- A guest already has what comes back of its own edits, or something newer, and skips it; except in
  the rows another editor wrote while they were on their way (`Collab_State.crossed`), where the
  host put its edit after theirs: there it writes it again, but for the fields it is editing now.
  Rows use the persistent entity ID. A deletion crosses every component so an echoed undo can
  restore them under the new handle. Each identity payload must agree with its operation's ID.
- The edits of others do not enter the history of whoever receives them, nor in a gesture it had
  open: the step of that gesture holds its own fields. Each editor's undo undoes its own steps and
  keeps what the others wrote afterwards, also in the field it wrote
  ([undo by author](document.md#undo-by-author)); what it changes travels like any edit.
- A guest writes nothing: its host writes the document and the asset files
  ([the file is the state](document.md#the-file-is-the-editors-state)).

## Proposals of code and imports

- **Live edits.** Scene tools use the current editor and its edit history. Other editors see the
  results immediately, even when the agent still has code to fix. A failed build does not undo
  scene edits. Use components from the running build until the new revision is active.
- **Private code.** The ACP worker starts in private scratch and can resume the same conversation
  there across turns within the live session. Scene and query turns export nothing. The turn-only
  `agent.workspace` tool (`agent_workspace` over MCP) opens a detached source folder under
  scratch, pinned to the turn's starting revision. Use its returned `folder` for file tools.
  `build.start`, `build.check` and `build.test` use those sources. `finish` builds and runs
  project test packages when code changed. Failures go back to the agent for correction.
  The editor removes the detached folder when the turn ends. Both these checkouts and host
  validation folders under `Mirai/tasks` exclude assets. Use trusted agent programs only.
  A working directory cannot confine an arbitrary executable.
- **External IDEs.** A host or guest writer can edit a separate folder based on
  `collab.status.host_revision`. Call `collab.propose` with `folder` (absolute), `revision`
  (that 64-digit hex base, or one of the recent bases the host still rebases) and `paths` (for
  example, `["game/main.odin","editor/tools.odin"]`). Only the named files are submitted.
  Writers can edit or add regular Odin sources under `game/` and `editor/`. Generated files,
  links, moves and deletions are excluded.
- **Transport.** Agents and IDE writers sign a Kai change with one parent, push its objects and
  set `live/<revision>` for one hour. The reliable proposal carries only the base, revision and
  ref. The host accepts the current base and the last 16 published bases for turns in flight.
  It checks the ref, signer and parent, diffs the trees, checks paths and limits,
  then fetches the changed files. The author drops the ref on resolution. Expiry covers lost
  replies and failed cleanup. An import still carries its validated asset data for host review.
- **Automatic sync.** The host queues code from all writers, including its own agent. One change
  at a time is combined with the active sources, built and tested in a detached workspace.
  A changed target uses the original Kai object for a three-way merge. Unresolved overlaps fail. The
  host rechecks the author, paths, file hashes and combined source digest before writing. It waits
  for Play and outstanding file operations to finish, then builds and loads the result. A failed
  load restores the previous files unless another writer has since changed them. A successful load
  advertises a revision to the guests. Publishing to the repository remains a separate host action.
- **Imports.** Guest imports use a separate folder and contain only assets. The stage copies
  what earlier imports of the source wrote, and stands in for other names, from the guest's
  registry: store objects and memory, never an assets folder (`live_stage_copy_imported`).
  Clips resolve skeletons in that registry. The host reviews
  each import in Session and accepts or rejects it. Imports generating shader programs require
  the host. Only accepted files enter the project and the live edit stream.
- **Paths.** Relative, `/` only, no part empty, `.`, `..`, hidden (`.x`), ending in a dot or a
  space, with `\:*?"<>|` or control bytes, or a name Windows reserves (`CON`, `COM1`...); at
  most `LIVE_PATH_BYTES`. Checked by the guest and again by the host (`live_path_check`).
- **Limits.** `LIVE_CHANGES` files and `LIVE_PROPOSAL_BYTES` per proposal. The host holds up to
  `LIVE_PROPOSALS` waiting, `LIVE_PROPOSALS_EACH` from one author and `LIVE_HELD_BYTES`; past them,
  and for a Reader or a malformed message, it answers `Rejected` with the reason at once.
- **Status.** Session and `collab.proposals` show the host's queue. Supply `id` for a diff.
  Code goes from `Unchecked` through `Checking`, `Passed` and `Loading` automatically. The guest
  sees its last `LIVE_SENT` submissions in `sent` with an outcome (`Waiting`, `Accepted`,
  `Rejected`, `Unknown`) and reason. Only `Import` takes
  `collab.review` with `id`, `answer` (`Accept` or `Reject`) and optional `reason`. A turn's
  submitted paths persist as `source` lines and appear in `ai.status` under `changed_files`.
  They describe the submission even if the host rejects it and never grant undo over shared code.

## Compatibility

- Both ends require the same `COLLAB_VERSION`. Hello carries the pinned revision, a project
  source digest and a hash of the World tables: the name and type layout of each, whether a
  scene stores it and the fields it saves. A mismatched editor cannot receive the scene or
  join the host's game. Use matching engine versions. A guest the host kept through a build
  says Hello again with what it loaded, and a mismatch then disconnects it.

## When the host changes scene

Only the host replaces the shared scene. Each snapshot has a sequence number per connection.
The host accepts edits from a guest after it acknowledges the latest snapshot in order.

## The host's networked games

While the host shares its scene, its Play always serves the networked game
([networked Play](../../mirai-networking/references/multiplayer.md#networked-play)), even without
online players. The host freezes the starting scene in `.mirai/play/play.scene`.

1. A guest chooses **Join game**. It waits for the host's router to answer, then requests the
   snapshot for the game number in the host's offer (`Play_Scene_Request`).
2. The host replies with the bytes it saved when Play started (`Play_Scene`). A guest that joined
   the session later gets the same bytes and scene ID, even after more edits. An empty reply means
   the game or its snapshot is gone.
3. The guest validates the snapshot and loads it directly into a new Play World in its editor.
   Its editable World, document, history and files stay in place. A reply for another game or a
   cancelled join cannot start Play.
4. The client tries the session's IPv4 and IPv6 addresses with the game's listening port.
   A router mapping overrides that port only for global IPv4. Standalone invitation codes
   still carry IPv4 only. The game uses a separate UDP port. A Kai relay can carry the editor
   session but the game still needs a direct route to the server. While the session uses the
   relay, the host's menu warns the guest of this requirement next to **Join game**.
   Stop, disconnect, failure or the end of the game returns to Edit.
   While joined, a local `play.start` cannot replace or reuse the guest's game. A turn may
   still start its own run.

## Where each one plays

- Each editor plays its own copy: a Play or Simulate is a world of its own, which neither travels
  nor changes anyone's, and nobody else sees it. Edits keep traveling while it plays.
- A guest joins the host's game with **Join game** of its figure's menu or `play.join`, as a
  `multiplayer` client with its own seat and its prediction, and leaves with **Leave game**, Esc or
  Stop. Joining starts from Edit.
- The bar marks each other editor according to where it plays: the network icon in its color if it
  serves a game, in the host's color if it plays the host's, and Play if it plays alone. The header
  of its menu says so (`serves a game`, `plays the game of …`, `plays alone`); `collab.status`
  gives it in `playing`, `serving` and `in_game`.

## Limits

- A controlled restart can restore the session. Crashes lose pending changes in the host queue.
- A build keeps its guests only without any World migration: a storage that changes layout
  reconnects them even when no table did, as does a revision with changed asset files.
  A reconnect can drop the edits a guest made that the host had not received.
- Cancelling a guest build waits for its compiler to stop before the frame goes on.
- Only the host's networked game is joined, and a game is seen by whoever plays it: the Play of
  another editor is not shown.
- `collab.status` and the `collab` summary of `engine.status` report role, phase, editors and
  counters.
