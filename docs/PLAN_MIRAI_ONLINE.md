# Mirai Online

Product and engineering plan, 15 December 2026. Proposed unless marked current. One official
Mirai service. Local creation, local Kai history, standalone exports and direct play stay usable
without a Mirai account. Hosted projects, publishing and social identity are opt-in.

**Execution gate.** Start with the [Kai recovery rehearsal](#step-0-kai-recovery-runbook).
It is independent of all product changes below. Later steps describe rollout goals. Size each
step after its predecessor's exit test. The hosting decision authorizes no purchase or outage.

## What a successful first game looks like

1. A creator clicks **Publish Game**, picks Public and ships a native build. The source project
   stays private. The creator can publish a local project without manually setting up a Kai repo.
2. **Play Build** opens the published version, even if the working copy has changed. In a
   multiplayer game **Host Game** starts a listen server. **Invite** offers friends or Copy link.
3. A friend opens the HTTPS match link in a browser. The page shows game, publisher, platform,
   download size, version, whether the host is still there and whether guests are allowed.
   A new player downloads the standalone package and explicitly launches it. No editor, SDK,
   account or separate launcher required. A native game still needs a local download.
4. The first version offers Copy join code on that page and Paste code in the game. A compatible
   installed handler may later offer Open game with the same manual fallback. Never assume that a
   browser can start an arbitrary executable or that a downloaded archive knows its invite.
5. **Play as guest** accepts a display name. A guest can join a public release's invited match
   without seeing the repo, joining an org, or registering a global name. Show Guest and a short
   session discriminator. Rejoining the same seat uses the game's existing player identity,
   never the typed name. A game decides when to spawn, whether late joins work and any lobby UI.
6. The host may close joining, revoke the link or remove guests. If direct networking fails,
   explain why, suggest another host or a reachable dedicated server. No paid hosting implied.

### The two links

| Action | Audience and lifetime | Result |
| --- | --- | --- |
| Share game | According to release visibility, stable URL | Latest compatible published release. No seat or host required. |
| Invite to game | Selected friend or anyone with a temporary match link | Exact release and a request to join the running host. No project rights. |
| List match | Later, explicit host opt-in where the game allows it | Discovery while the host renews the lease. No persistent game server. |

Use a normal HTTPS landing page outside the engine. On a clean PC, **Download and copy code**
offers a user-initiated clipboard write and displays the code if permission is denied. Provide
**Paste and join** on first launch. The page can reissue a short-lived code for a valid link.
Keep download and admission separate. No automatic clipboard reads, secrets in filenames or
per-invite executable changes. A forwarded public game URL keeps working after a match ends.

Before a large download, check that the host is advertising, guest entry is open and a build
exists for the selected platform. Show route hints from host diagnostics, never promise that
the guest can connect. Only the native UDP handshake proves it. Recheck before admission.
Do not hold a seat during download. If full or ended, offer the installed game and retry
without downloading the same version again. If a matching handler is present, let the user
open it explicitly. Validate the link again in the game, even after a browser check.

## Boundaries today

- [Kai](../.agents/skills/mirai-kai/SKILL.md) signs per device, stores org metadata locally on
  the server and keeps separate repo and derived data stores. A publish moves a shared bookmark.
  Repo visibility controls source and published history. It grants no right to ship a game.
- The editor has org invites, per-repo presence, scene co-editing, local builds of shared code,
  proposals and Join game. Kai introduces editor peers and can relay their session. Game traffic
  takes a separate direct path. Versions in source are authoritative over older notes.
- Wave 4 [peer downloads](../kai/remote/peer.odin) use simultaneous TCP open. Repository
  transfers and derived data cache (DDC) lookups have separate introductions. The hub checks
  producer permissions and toolchain compatibility before introducing DDC peers.
- Wave 4 supports local release storage or Cloudflare R2 over S3 with SigV4. The hub stages
  uploads, then writes immutable artifacts. Public requests for eligible R2 artifacts receive
  HTTP 307 to a presigned GET. Browser metadata requests remain read-only.
- The [MPAK helpers](../kai/hub/packs.odin) seal repository metadata, data and DDC separately.
  A blank node can rebuild the chunk index from object listings and trailer-only range reads
  (footer and index). Each later chunk read verifies BLAKE3. The mock S3 test covers index
  recovery. Live repository migration and recovery of the authority checkpoint need separate
  rehearsals.
- The hub stores accounts and friends in embedded SQLite. Signed game releases and match
  leases have their own authority documents. Neither grants rights to a source repository.
- The multiplayer plugin has listen and dedicated modes, invite codes and direct connections.
  [Version 3 invites](../net/invite.odin) carry LAN and public IPv4 plus direct IPv6 endpoints.

## First slice and ownership

The smallest useful proof uses trusted pilot publishers with existing device keys, one signed
native target, a private bucket, one manifest per immutable release, two HTTPS routes and a
listen server. An invited player must be able to join from a clean PC. No account signup on
the guest path. Start with an allowlist of publishers and enforce upload limits before public
distribution. A local project must be exportable without the service. Measure the proof before
adding a launcher, automatic patching, a storefront, matchmaking or billing.

Give even a pilot publisher a stable principal ID from day one. Initially bind a single verified
device to it, then add handles and devices without transferring release ownership. Record the
publisher, artifact digest and signing key per version. A published artifact has to be built
once per target, not once per recipient. Use a small pilot to measure completion, failure
reason, bytes and time from link opening to first shared simulation tick with consent. Count
new and returning clients separately. Never log invite URLs, guest names or full peer addresses.

## Identity and access

For the pilot, keep the publisher ID, authorized key and channel head in one conditional
authority document per game. Keep an expiring record per match for durable admission state.
Test recovery of both document types. Store only live presence and heartbeats in memory.

Use embedded SQLite for accounts, device bindings, short-lived pairing
requests, friendships and blocks. No external DB service. Authority documents retain release
ownership, channel heads, org membership, repo roles and history. Use stable principal IDs at
the boundary. Do not copy membership into SQL. Never keep a live SQLite file on R2. Verify
Linux ARM64 static linking and Linux x86-64 deployment before cutover.

Why SQLite here? Claiming a unique handle, binding a key and consuming an approval can be one
transaction. Kai's current conditional writes are atomic for one document. Keeping the identity
records there instead would need a single bounded directory or coordination across documents
to enforce global uniqueness. Avoid both a duplicated identity index and a new managed service.
Serialize grants against revocation at the node. Require one authoritative write per operation.
Use idempotent request IDs and reconcile orphaned uploads, never assume a cross-store commit.
For backups, fence mutations, flush Kai, capture a consistent SQLite snapshot and record the
same checkpoint with the immutable object roots. Release the fence, then copy and verify it.

- Immutable user ID, globally unique canonical ASCII handle, editable display name. Enforce
  uniqueness at insertion, reserve system names, and resolve mentions to IDs. Start with fixed
  handles. Two concurrent registrations for the same spelling or case must yield one owner.
- Each machine retains its own Ed25519 key. Enter a handle on a new PC, compare a short code
  on an approved device, then explicitly approve that device. Show pending requests when
  Mirai next opens while they remain valid. Bind approval to that key and
  request, expire it after minutes, limit attempts, show devices, allow revocation and provide
  single-use recovery codes. A handle alone proves nothing. No password or email required.
  Require confirmation that recovery codes were saved. Losing all approved devices and codes
  loses the account and handle. Warn before registration and before removing the last device.
- Authorize org roles by user, attribute writes to user and device, retain historical signature
  verification. Revocation ends live access, removes queued grants and disconnects that device.
  Preserve the last admin. Rehearse a clean re-enrollment and republish on an isolated copy,
  require proof from existing keys, never merge equal display names, and preserve an
  offline rollback snapshot. Keep per-device heads, locks and audit attribution distinct.
  Bump affected document versions and the Kai wire together. Reject incompatible clients
  with an upgrade instruction. Keep the public play service version independent of Kai.
- Projects > Team starts with New organization or Join, with the official address and key built
  in. Publish to main creates and links the repo if needed. Default org only. Allow scoped
  invites with visible role, expiry and revocation. A team invite grants project rights. A
  friend request, release test invitation or match link never does.
- Mutual friendship by handle, opt-in presence, block and remove. Friends can receive an in-app
  invitation. Existing project presence stays repo-scoped. Anonymous guests have no social
  directory. User IDs, session names and per-game player secrets have different lifetimes.
- Guest means no Mirai account. Direct peers learn network addresses. Say this before joining.
  A blocked account can reappear anonymously. Let hosts choose account-only admission, limit
  repeated joins and close invitations. Do not claim durable bans of anonymous humans.

## Ship and play

- Give a project a stable game ID and a personal or org publisher. Separate source publishing
  from game publishing in UI, CLI and RPC. Require explicit release rights. Support private
  testers, friends, unlisted links and public visibility. Start with public and private.
- Build from an identified snapshot using the existing cook and ship pipeline. Publish Game
  before the first release, Update Game when inputs change, Play Build whenever a release exists.
  A signed manifest pins immutable release ID, per-platform artifacts, size, content hashes,
  engine and network compatibility, launch entry and publisher. Build each supported target on
  a compatible machine. Never advertise a target without a verified artifact.
- Upload missing immutable objects directly to private R2 using limited grants. Verify the
  upload before atomically moving the channel head. Resume failures. Keep the prior working
  release, support rollback and pin active match versions until leases expire. A rollback moves
  a release pointer, never rewrites Kai history. Start with whole packages, add reusable packs
  only if measured download savings justify them.
- A permanent game URL resolves the current release. A temporary match URL pins a match and
  release. Publishing a match means making it joinable by invitation, with an optional public
  listing later. It never updates the build. A public build does not make every game public.
- Exchange an opaque, expiring invitation for one short-lived admission per guest. Recheck
  visibility, blocks, guest policy, capacity and version at join. A copied link is shareable
  until revoked or full. Keep host secrets out of links, telemetry and logs. Private builds
  require their own entitlement. Refresh expired download grants after a slow download.
- Verify before running or switching versions. Never silently run a download. Sign releases
  and use native platform signing where required. Show publisher identity and trust status.
  Provide reporting, withdrawal, revocation and storage limits before accepting public uploads.
  A signature gives provenance, not assurance that arbitrary native code is safe.
- Budget for Windows signing and reputation prompts, macOS Developer ID and notarization, and
  Linux runtime dependencies and executable permissions. Sign before hashing final packages.
  The distributor authenticates the manifest and identifies the publisher. The publisher owns
  native code signing. Never sign arbitrary third-party code as Mirai. Verify the first archive
  through the official HTTPS page and OS trust where available. Provide a separate digest and
  verification instructions for manual installs. Bound extraction, reject escaping paths and
  keep saves outside immutable versions. Test platform prompts on clean machines.
- A later optional library manages installs, resumable updates, version selection, saves and
  explicit removal. Do not require it for standalone distribution.

## Connectivity and layering

One authoritative game host, including an existing dedicated build. The service leases a match
while that host renews it, introduces eligible guests and then leaves gameplay to the peers.
Exchange LAN, IPv6, public IPv4, PCP and NAT-PMP candidates, probe observed endpoints and punch
UDP from the actual game socket. Race viable routes and accept an authenticated handshake only.
Timeout cleanly on restrictive NAT. No gameplay relay on any plan. Host exit closes the match.
No automatic host migration. Expose join, leave, reconnect and failure events to game code.

The host signs a lease renewal with its match key. Keep the match ID, epoch, release binding,
expiry and revocation state durable until expiry. After a node restart, connected players
continue directly. Hosts reannounce automatically and prove ownership before accepting more
guests. A closed or expired match stays closed. A single-use ticket binds the guest session key,
host key, release, match epoch and expiry. The host consumes it once, checks current capacity
and rejects stale epochs. Separate these tickets from the existing shared direct invite secret.
No account credentials enter third-party game code. A trusted client or browser mediates
account actions with game-scoped short-lived grants. Do not give a game a device signing key.

Share candidate selection and retry logic below the editor and game plugin in the engine's
network layer. Keep account, HTTP and storage I/O outside simulation. No Kai or cook import from
a shipped game. Use a small runtime-safe service client, an optional multiplayer integration
and an editor adapter. Keep server policy in the hub and permissions in one authority. No
network allocations in stable ticks. Respect [the package map](ARCHITECTURE.md#package-map).
Preserve independent LAN and direct-code play. Move the current editor relay behind a server
entitlement. Default off for Free. For Pro offer it only with a measured byte budget and caps.

The [dual-stack route collector](../net/routes.odin) normalizes and deduplicates endpoints
for the editor and the game. Retain manual, LAN, IPv6, observed and mapped paths together.
Use the actual game socket for observation, punching and handshake. Prefer dual stack where
supported. Test IPv4, IPv6 and mixed-family hosts on every supported OS.

Reuse the [existing invitation race and authenticated roaming](../net/peer.odin). The first
authenticated response wins. This optimizes join time without promising the lowest sustained
latency. Bound time and packet count. Refresh on network or mapping changes or lost connectivity,
try one fresh bind if needed, then fail clearly. Do not probe every interface on every tick.

The collector holds two preallocated batches of eight candidates. Test the footprint per peer
and bound advertisements. If more local paths are useful, try another batch within the deadline.
Keep both address families represented and expose skipped or truncated entries in diagnostics.
Extend the [connection test](../net/connection_test.odin) with five route sources, duplicates,
overflow, a dead mapping with working IPv6, an invalid response, roaming and direct timeout. Measure
across Argentine residential ISPs including CGNAT before fixing the budgets. Version affected Kai,
invitation and game formats together with their consumers.

### Browser and native connections

For the pilot use a reverse proxy such as Caddy on the official node for HTTPS, automatic
certificate renewal and the static site. Route page requests and billing callbacks to a local
service. Keep the Kai TCP listener and UDP discovery separate. Test certificate renewal,
expiry handling and link redaction before opening the site. Download from R2 in the browser.

**Confirmed native transport.** Play uses Noise over TCP in `net` for match coordination.
The shipped game must contain zero HTTP client code and import neither `kai` nor `cook`.
Keep Play separate from the Wave 5 repository protocol (`kai/18`, banner `KAI0018` plus LF).
Use ephemeral guest keys, verify the server identity and require no Kai account or project rights.
Direct gameplay stays on UDP.
Before rollout, verify the shipped dependency graph, a clean guest join, revocation and reconnect.
Budget explicitly for the HTTPS service, DNS, object client and platform packaging. The current
Kai protocol is raw TCP. A bucket is neither a UDP relay nor a match directory.

## Data placement and tiers

| Capability | Kai Free | Kai Pro |
| --- | --- | --- |
| Mirai engine, local projects, offline work, local DDC | Free | Free |
| Storage trial ceiling per org | 5 GB | 100 GB |
| DDC from authorized peers over LAN or internet | Direct | Direct |
| Persistent hosted DDC | No | Bounded, expiring |
| Game publishing, guest play links, friends | Free | Free |
| Live editing | Direct | Direct, optional capped relay |
| Gameplay | Direct UDP only | Direct UDP only |

Keep an online origin for every published revision even when all teammates are offline.
Store source packs, release artifacts and paid DDC separately in R2 with independent access,
accounting and retention. Serve downloads directly. Keep small control records on the VM.
Do not mount a bucket as a filesystem. Follow the [Kai storage plan](PLAN_KAI_PLATFORM.md)
for sealed packs, conditional writes and restore tests. Preserve org and repo isolation.
Do not make every small chunk an R2 request. Count storage, operations, backups and outbound
relay bytes separately. Warn first on modest excess, bound new writes globally, and keep reads,
exports and removal working. Plan sizes and prices require measurements before launch.

The [DDC client](../kai/cache/cache.odin) tries direct LAN peers after a local miss, then WAN
peers when enabled. Both paths are free. Producer trust requires an authorized org member on
a live watch with write access under the cache policy. Introductions recheck access. Transfers
have time and byte limits. Validate complete objects, reject executable and shader code and
check the requested mesh or texture identity before reuse. Compare hits against local rebuilds
before enabling WAN by default. Opt out of serving on metered links.

Under Wave 5, only Pro orgs have persistent hosted DDC after a peer miss. Rebuild locally
when no eligible cache has the output. Never rely on an online peer to restore a repo.
Verify source packs and their reachable objects before updating refs. Measure usage on the
server. Knowing a digest grants no access.

## One site and one paid product

Keep Mirai free. Sell Kai Pro per organization. Link the subscription to a stable org ID,
independent of who pays, their email, the number of devices and any particular game. Publishing
or joining a free game requires no subscription. No paid game sales or payouts to publishers
in this scope.

Use one official website for Mirai and Kai. Include engine downloads and docs, Kai and pricing,
game pages and match links, org invitations, account and billing, support, cancellation terms
and privacy. Keep the public pages separate from privileged account actions. A lightweight
Mirai Player can handle installs and deep links if the pilot proves manual joining too hard.
Even then, preserve independent exports, guest names and zero project access for players.

Start with [Lemon Squeezy](https://docs.lemonsqueezy.com/help/getting-started/fees) for hosted
checkout and the customer portal. Confirm store approval, payout eligibility and a real payout
before relying on it. [Argentina is listed for bank payouts][payouts]. A particular receiving
account still needs confirmation. Budget the base transaction fee, subscription surcharge,
applicable international or PayPal fees and payout costs before deciding price.

**Wave 5 billing contract.** Only a billing admin starts checkout. The operator manages plans
with `mirai kai org plan`. The hub verifies Lemon Squeezy HMAC-SHA256 webhook signatures over
the raw request body, deduplicates retries, maps trusted products to org IDs and reconciles
out-of-order events against provider state. A browser redirect cannot grant Pro.

Cancel anytime at period end. A failed payment keeps the last verified plan during a bounded
grace period. On downgrade stop new hosted DDC writes and the Pro editor relay, expire
disposable DDC first and preserve source history reads and exports even over quota. Test
cancellation, payment failure, refund, admin transfer and provider outage before taking payment.

The [public site](../web/index.html) explains both plans, retention and privacy. Mirai stores
no email, password or legal name. Accounts use device Ed25519 public keys, a handle, display
name and hashed single-use recovery codes. Kai retains no guest data after the session.
Payment details stay with the merchant of record. Keep invite paths out of logs.

[payouts]: https://docs.lemonsqueezy.com/help/getting-started/supported-countries

## Cost and continuity decision

Planning snapshot on 15 December 2026. Monthly USD before taxes unless marked otherwise.
Use Linux and 730 hours for hourly offers. Sizes vary by provider. No introductory credits.
External backup, excess usage, domain, platform signing, build machines and R2 are separate.
Verify regional checkout, commitment, IP and overage prices before paying. No purchase implied.

| Option | Indicative monthly base | Constraints and tradeoffs |
| --- | ---: | --- |
| [OCI A1](https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm), 2 OCPU, 12 GB | $0 | Home region, 200 GB combined disk, five volume backups, 10 TB outbound. Subject to capacity and idle reclamation. |
| [OCI A2](https://blogs.oracle.com/cloud-infrastructure/introducing-oci-ampere-a2-arm-cloud-compute), current 2 OCPU, 12 GB | $37.96 | 730 x (2 x $0.014 + 12 x $0.002). Same home-region disk and transfer allowances assumed. |
| OCI A2, 1 OCPU, 2 GB | $13.14 | 730 x ($0.014 + 2 x $0.002). A possible short bridge at $0.432 per 24 hours. |
| [OCI E4 x86](https://www.oracle.com/cloud/price-list/), 1 OCPU, 2 GB | $20.44 | 730 x ($0.025 + 2 x $0.0015). An OCPU is not a normalized performance measure. |
| [Google e2-micro](https://docs.cloud.google.com/free/docs/free-cloud-features), 1 GB | ~$3.65 | Eligible US regions, 30 GB standard disk. [IPv4 and network](https://cloud.google.com/vpc/network-pricing) at $0.005 per hour after one free hour. Select Standard Tier explicitly for 200 GiB free per account. |
| [AWS Lightsail](https://aws.amazon.com/lightsail/pricing/), 1 or 2 GB | $7 or $12 | Linux IPv4 bundles with 40 or 60 GB and 2 or 3 TB respectively in eligible regions. |
| [DigitalOcean](https://www.digitalocean.com/pricing/droplets), 1 or 2 GiB | $6 or $12 | 25 or 50 GiB disk, 1,000 or 2,000 GiB transfer. |
| [OVHcloud VPS-1](https://www.ovhcloud.com/en/vps/), 2 vCores, 4 GB | From $4.54 | 40 GB disk, weekly backup and 500 Mbps. Check location, contract, IPv4 and renewal. |
| [netcup VPS 500 ARM](https://www.netcup.com/en/server/arm-server/vps-500-arm-g12.5-iv-24m-eu), 2 vCores, 4 GB | EUR 7.03 | European configuration, 64 GB, IPv4, 24 months, displayed with 19% VAT. Not a US dollar quote. |

**Decision.** Move Kai to **OVHcloud VPS-1 on Linux x86-64** as the confirmed paid destination.
OCI A1 free capacity in Sao Paulo is treated as unavailable rather than waited on. Do not delay
for ARM. The same site serves global clients, so measure representative Argentine round trips,
clone times and UDP join success rather than selecting on core count. Confirm IPv4, UDP support,
initial and renewal totals, commitment and backup scope. Prefer a short contract. Switching
instruction sets entails rebuilding the server and verifying the restored data, not replacing
the desktop clients. No hosted game simulation is included in this estimate.

Oracle's [PAYG terms](https://www.oracle.com/cloud/free/faq/) retain free allowances without
a monthly minimum. The upgrade is irreversible and excess usage becomes billable. A paid
account alone does not reserve A1 capacity. Confirm costs again before any plan change.

For [R2 Standard](https://developers.cloudflare.com/r2/pricing/), direct egress is free.
Include 10 GB-month, 1 million class A and 10 million class B operations per month. Budget
$4.50 and $0.36 per additional million respectively, rounded up per class. Above the free
allowance, storage is $0.015 per GB-month, rising to $0.0185 for new subscriptions on
1 January 2027 and existing pay-as-you-go subscriptions on 15 March 2027. At 100 GB-month
total, storage costs $1.35 today or about $1.67 at the new rate. A $4.54 VPS plus that
storage is about $5.89 or $6.21 respectively before extras. Check rounding on the invoice.
Other metered services, including Workers, may add costs. Do not proxy downloads through OCI.

Treat 5 to 10 GB per month as the initial node transfer target. Meter node egress separately
from R2 downloads and direct peer traffic. Keep all optional relaying off during the pilot.
Measure a clean clone before opening registration. If the target covers all downloads, even
one full copy of the current repo set could use most of it. Confirm scope before launch.

Start with a shared storage pool. Model 5 GB per free org and 100 GB per Pro org as trial
ceilings. Publish actual limits once measured. Deduct
source history and release bytes explicitly. Meter DDC separately. Never silently destroy
history to make room. Alert at 70% and 90% of the agreed monthly spend, throttle optional
uploads first, cap new billable operations and preserve an export reserve. Provider alerts
alone do not cap bills. Keep a decision on total spend separate from a transfer target.

## Step 0 Kai recovery runbook

- Verified in OCI on 15 December. The existing A2 is running. Its free trial ends on
  **22 December 2026 at 23:59:59 UTC** (20:59:59 in Argentina), or earlier if credits run out.
  Only Sao Paulo is subscribed. A1 is image-compatible but capacity reports for both A1 sizes
  and E2 Micro returned no hosts. A2 at 1 OCPU and 2 GB reported capacity, not a reservation.
  A full boot backup is available. It has not been restored. The existing 200 GB boot disk
  consumes the entire free block allocation. A second volume may cost money.
- Destination is **OVHcloud VPS-1 (Linux x86-64)**; do not wait for OCI A1 capacity or attempt
  an in-place resize. Do not delete the Oracle instance, boot backup or billing card until an
  independent encrypted application backup is stored off-Oracle and verified on OVH.
- **Mandatory before migration or republication on OVH.** Org documents v4 have no v3
  backward compatibility and no in-place upgrade. While the old node is reachable, use its
  matching v3-compatible client to run `mirai kai org list` on every relevant machine, then
  `mirai kai org show <org>` for each organization. Compare the repository lists with the
  server inventory. Run `mirai kai clone <org> <repository> <folder>` for every remote
  repository without a local copy. Verify complete local copies and published heads with
  the owners. Stop the cutover if any repository is missing or inaccessible.
- Prepare an independent encrypted application backup immediately, including signing identity,
  authority documents, repository stores, configuration and restore instructions. An OCI boot
  snapshot alone cannot move an ARM installation to an x86 host. A backup from the same
  account is also insufficient if access is lost. Keep secrets out of source control.
- Provision OVHcloud VPS-1 (confirming quoted price, region, IPv4, UDP, latency and monthly
  contract) and verify at least 2 GB RAM for concurrent clones. No account purchase without
  owner execution.
- By 20 December rehearse restoration and by 21 December complete an approved cutover. Build
  Kai from the deployed revision for the target architecture. Use local ext4 or XFS. Restore
  offline and run `mirai kai serve --verify --root <restored-folder>`. Compare every published
  head with the original using the same revision. Keep this v3 restore for rollback. On a
  separate clean v4 root, re-enroll organizations, restore permissions and republish from
  verified local copies. Compare content and access before switching clients to v4.
  Lower the DDC limit before enabling writes on a 40 GB host and check aggregate disk
  headroom under concurrent clones. Test an isolated clone from Argentina, pull, publish,
  locks, UDP discovery and a live edit. Verify editor and Eco dependencies separately before
  retiring the old host. Keep one writer. Freeze writes, pull and republish the final changes,
  reverify, switch the endpoint, then allow writes. Preserve server key pinning and verify
  that incompatible clients receive an upgrade instruction. Replace IP-bound discovery with stable
  DNS. Roll back only after reconciling any new writes. Test recoverability again before removing
  the original.
- Current evidence is a successful local x86-64 Kai build and eight hub tests, not a production
  restore, VPS capacity guarantee or latency measurement. The server held about 6.91 GB of
  repos and no DDC payload in the sample. Its configured DDC ceiling is 50 GB per org. Reduce
  or externalize it before using a 40 GB disk. The Linux workstation's 3.12 GB cache sample
  covered multiple projects. Neither number is an estimate of every future project's size.

## Delivery and verification

| Order | Deliverable | Exit test |
| --- | --- | --- |
| 0 | Preserve Kai before the trial ends | Restore to an isolated host, verify head hashes, cut over once, rehearse rollback. |
| 1 | Publish a private project's signed build for a public pilot | Fresh native machine downloads, verifies, launches and plays offline. A public download reveals no project files. Test interrupted uploads, concurrent updates, incompatible platforms and rollback. |
| 2 | Host, share and join by HTTPS link | Two households, guest with no account or editor. Match version pinned across Update Game. Test revocation, full host, slow download, late join, lost seat, host exit and node restart. No game relay bytes. |
| 3 | Personal accounts, organizations and friends | Concurrent duplicate handles, new device, recovery, revoked device, last admin, team and friend invitations, blocking, private testers and offline work. Re-enroll an isolated org and compare every right. |
| 4 | Direct DDC and hosted source storage | LAN then WAN, all peers offline, revoked producer, corrupt or stale output. Compare local rebuild with peer hit. Restore R2 packs on a blank node before moving live repos. |
| 5 | Pro persistence and optional editor relay | Verify seller approval and a real payout before rollout. Test duplicate and reordered events, cancellation, downgrade, relay exhaustion and zero Free relay. Measure cost per org and per release, cache hit savings and operation caps. State retention before billing. |
| 6 | Optional library, patching and discovery | Verify platform-specific upgrades, declined launch, offline rollback, reporting and withdrawal. Add only when usage supports the cost. |

At release, repeat the native guest path on Windows, Linux and macOS ARM64, with real public
IPv4, dual stack, mapped ports, ordinary NAT and a deliberately unreachable pair. A blocked
route must produce a bounded, intelligible failure. Record direct success rate, download time,
join time, reconnect success and cost by origin. Test CLI, RPC and UI against the same handlers.
Run the owning Mirai checks, editor captures and live multiplayer audits for implementation.
Product metrics, cross-platform distribution, billing and network reach are still unverified.

## Review decisions

- Neon suggested proving the guest link before building accounts and using a combined download
  and copy action. Adopt both. Retain manual paste, never launch from an unread clipboard.
- Fable 5.2 proposed reusing conditional authority documents, reannouncing hosts, checking
  candidate capacity and staging LAN first. Adopt the latter three. Use SQLite transactions for
  identity uniqueness and test a consistent checkpoint. Do not put invite codes in filenames.
- Both flagged native signing and network uncertainty. Check the host before download and test
  the real guest socket after launch. Keep gameplay relay excluded even for Pro. The tradeoff
  is a measurable share of unreachable sessions. Do not market universal connectivity.
- The final reviews prioritize an isolated x86 restore, real household network measurements
  and reuse of existing networking. Verify native Noise TCP guest admission without Kai
  imports or project rights before opening the service.

## Implementation references

| Decision | Reference |
| --- | --- |
| Resize, recovery and billing | [OCI shape change](https://docs.oracle.com/en-us/iaas/Content/Compute/Tasks/resizinginstances.htm), [OCI public USD rate feed](https://apexapps.oracle.com/pls/apex/cetools/api/v1/products/?currencyCode=USD), [boot backups](https://docs.oracle.com/en-us/iaas/Content/Block/Concepts/bootvolumebackups.htm) |
| Native distribution | [Apple notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution), [Microsoft SmartScreen](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/smartscreen-reputation) |
| Object transfers | [R2 presigned URLs](https://developers.cloudflare.com/r2/api/s3/presigned-urls/), [Google network tiers](https://docs.cloud.google.com/network-tiers/docs/overview) |
| Existing engine paths | [Game packaging](../cook/build/game.odin), [net candidates](../net/peer.odin), [multiplayer sessions](../plugins/multiplayer/runtime/session.odin), [editor relay](../kai/hub/relay.odin) |
