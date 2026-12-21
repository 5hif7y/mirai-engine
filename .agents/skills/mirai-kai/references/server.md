# The Kai server

`mirai kai serve` (and headless `mirai-kai serve`), in `kai/hub`. An unknown flag prints the
usage (`hub.SERVE_USAGE`).

## The server

- Sole authority for its orgs: documents (`kai/authority`), a chunk store per repository and a build
  cache per org. It verifies everything from clients (chunk hashes, change signatures, closures,
  roles), holds repositories in the clear and never signs changes. It is trusted with refs as a Git
  host is; device-signed heads are evidence, not prevention.
- Startup prints `server: host:port#key` (from `--public` if set) and, unless `--open`,
  `operator: <hex>`. `--open` lets anyone make free orgs, bounded to one per device, three a day per
  address, `--open-quota` each and `--max-orgs` in all.
- `--host ::` listens on both families; the port defaults to 7350. `--key` places the secrets
  outside `--root`. There is no UPnP: the address must be reachable.
- **Play.** `--play-port N` enables native Play Noise TCP with the server key (off by default). Set
  `--public-play host:port` for browser join codes. Play and HTTP have workers of their own,
  separate from Kai connections. UDP on the Kai port serves the shared echo.
- **HTTP.** `--http-addr` serves the public API and, with `--web-root`, a landing page. Use
  `--trusted-proxy` only for a proxy that supplies the client address.
- **Catalog.** `GET /api/v1/games` returns up to 100 public heads, newest first; when `next` is
  nonempty ask `?after=<next>`, a cursor the proxy must pass unchanged. The cover comes from the
  verified package; an operator overrides it with a 128x128 PNG up to 64 KiB at
  `catalog/<game_id>.png`.
- Release uploads are closed by default: `--release-allow <key_hex>` per publisher device, or
  `--release-open`. Org creation has its own `--open`.

## State on disk

Under `--root`, with one server process per root because the
[store](../../mirai-store/SKILL.md) holds pack locks:

- `key` (or `--key`): the server's Ed25519 seed and the operator secret, owner-only.
- `state/`: authority documents, replaced atomically and only if nobody wrote them meanwhile.
- `accounts.db`: embedded SQLite with accounts, device bindings, pairing, recovery code hashes and
  friends. Org membership is never copied into it.
- `releases/uploads` stages resumable uploads and `releases/objects` (or R2) holds sealed artifacts.
  `state/release_objects/` records the signing keys of artifacts shared across releases.
- `orgs/<org>/repos/<repo>` and `orgs/<org>/cache`: isolated stores.

Back up one checkpoint of all of it together: `scripts/kai_backup_restore.py`, with writers stopped.

## Object storage and recovery

Release artifacts can live in Cloudflare R2: `--r2-endpoint` (HTTPS S3) and `--r2-bucket` (private),
with `MIRAI_R2_ACCESS_KEY_ID` and `MIRAI_R2_SECRET_ACCESS_KEY` only in the server's environment.
Pass the same settings to offline verification. The server key, authority documents and SQLite
checkpoint still need their backup.

The artifact handler checks visibility, platform, length and range. R2 downloads answer HTTP 307 to
a short-lived presigned GET; ask again for a fresh URL. Keep signed URLs and invite paths out of
logs.

`kai/hub/packs.odin` seals chunks into MPAK files, separate for repository metadata, repository data
and DDC, and rebuilds the index of a prefix from their trailers alone; each later read checks the
chunk's BLAKE3. The server does not keep repositories in them yet
([pending](../../../../docs/PLAN_KAI.md#1-repositories-on-a-bucket)), and they restore chunk
locations only: refs, accounts and membership come from the checkpoint.

## Org plans and billing

One monthly subscription (USD 12) covers an organization: by default 100 GiB of repositories and
20 GiB of hosted cache, against 5 GiB and no hosted cache for free. Only Pro has persistent hosted
DDC and the optional capped editor relay. Both plans have direct peer DDC, direct editing and game
publishing; gameplay has no relay. Roles are independent of the plan.

- Admins buy or cancel in Teams (Upgrade to Pro, Manage subscription) or with
  `mirai kai org checkout <org>`, whose result is private. `mirai kai org plan <org>` shows the
  effective plan. Operator grants survive subscription changes and have no renewal.
- **Security.** The device signs a code that names the hub key and expires in two minutes; login
  consumes it and returns only administered orgs and one ticket. Device and admin role are checked
  again before acting, and a cancellation also against the subscription's signed webhook snapshot.
  No website session grants project access, and no redirect, email or invitation grants Pro: only a
  verified webhook or the operator.
- **Transitions.** Cancelling keeps Pro through the paid period and a failed payment starts a
  bounded grace period. On a downgrade hosted DDC writes stop and DDC expires first; source history
  stays readable and exportable above quota. A full refund ends access.

To run billing, configure a private monthly product in Polar and:

- `MIRAI_POLAR_ORGANIZATION_ID`, `MIRAI_POLAR_PRODUCT_ID`, `MIRAI_POLAR_ACCESS_TOKEN`
  (`checkouts:write` and `subscriptions:write`) and `MIRAI_POLAR_WEBHOOK_SECRET`.
- For embedded payment, `MIRAI_BILLING_ORIGINS`: comma-separated HTTPS origins without trailing
  slashes, the same hosts as in the provider's embed settings. Forward `X-Kai-Origin`.
- A private `--http-addr` behind HTTPS. Forward POST `/api/v1/billing/{login,checkout,cancel}` with
  `X-Kai-Billing` from the same site, without logging or caching bodies, and
  `/api/v1/billing/webhooks/polar` with the original body, length and webhook headers.
- Polar API version 2026-10, subscribed to `subscription.created`, `subscription.updated`,
  `subscription.active`, `subscription.canceled`, `subscription.uncanceled`, `subscription.revoked`,
  `subscription.past_due`, `subscription.paused`, `subscription.resumed`, `order.paid` and
  `order.refunded`. Retry missed events from Polar's delivery log.
- `--polar-sandbox` with separate credentials and root for tests. Never mix live and test events.

Signed checkout metadata depends on the operator secret: plan a migration before rotating it.

## Checking a server's folder

- `mirai kai serve --verify [--root <folder>]` runs with the server stopped, writes nothing, prints
  a line per problem and exits 1 on any. It checks that every document decodes, that every bookmark,
  head and cache key reaches whole, hash-verified objects (but for tombstones), and that the stores
  scrub clean.
- Harnesses in `kai/hub/`: `verify_test.odin` stops at named points (`Pause_Point`);
  `kill_test.odin` kills servers mid-operation
  (`KAI_KILL_DEATHS=200 KAI_KILL_RECLAIM=1 mirai test kai/hub kill_test.odin --no-gpu`);
  `soak_test.odin` runs publishes against reclaiming sweeps (`KAI_SOAK_SECONDS=600
  KAI_SOAK_SWEEPS=1000 mirai test kai/hub soak_test.odin --no-gpu --timeout 1500`).

## Stopping

The server exits 0 on SIGTERM or SIGINT (Windows: Ctrl+C or Break, closing the console, or the
`mirai-kai-stop-<pid>` event). It finishes requests and uploads under way for up to 10 s and closes
its stores.

## Limits and quotas

- **Before identity:** deadlines for the handshake and the first request, and bounds on unproved
  connections in all and per address. After it, limits are per key. Outsiders share few seats, with
  short frames. The values are constants in `kai/hub`; measure scaling with
  `KAI_SEATS=<N> mirai test kai/hub seats_test.odin --no-gpu`.
- **Watchers:** a watcher that does not drain its outbox is disconnected. The
  [live relay](sync.md#live-sessions) is capped in routes, per host and in bytes, and never uses
  more than half an outbox, so control events are not starved. It is off without `--relay-enable`.
- **Quotas** count the repositories of an org together: `--pro-quota` for Pro, `--quota` for orgs
  the operator made, `--open-quota` for those of `--open`, else `--free-quota`. `--pro-cache-quota`
  bounds the hosted cache. Sizes are measured at most once a minute; the upload's end enforces them.

## Sweep and retention

Every hour the server sweeps each org's stores and reclaims nothing live:

- It keeps what bookmarks, heads and the revisions of live sessions reach, including refs moved
  during the sweep, and what an active upload sent (up to 7 quiet days, 14 in all).
- A reachable object that is missing or does not read stops the reclamation of that repository
  (`Swept.incomplete`); tombstones do not count.
- Nothing a bookmark reaches is ever dropped. Heads retire as in
  [device heads](org.md#shared-bookmarks-and-device-heads).
- The cache applies the shared [cache policy](../../mirai-store/references/store.md#caches) with
  `--cache-ttl` (14 days) and `--pro-cache-quota`.
- `--reclaim` sweeps in full at startup and on every cycle, but for what an earlier process wrote
  within `store.GRACE`.

## Deployment

Upgrade the hub, launcher and publishing clients together: wire `kai/20`, manifest v3 and MREL v2
archives, `mirai-play/2`. Back up first. Install a signed release from Explore before reopening
publishing. Older manifests lack a signed tree and cannot be reused, installed or rolled back to:
republish all three targets with the same game ID and publisher account.

- `mirai build kai` builds `bin/mirai-kai` natively; `mirai build kai --target linux_arm64` (needs
  `ld.lld`) cross-builds a static `bin/mirai-kai-linux-arm64`. Both Linux targets link SQLite
  statically.
- Moving a server with org documents of an older version follows the
  [recovery runbook](../../../../docs/PLAN_MIRAI_ONLINE.md#step-0-kai-recovery-runbook).
- The store needs local ext4 or xfs, never overlayfs or NFS.
- Open TCP 7350 (Noise, no TLS), UDP 7350 (live session and Play echo) and the Play port (TCP 7351).
- For a restricted Play pilot keep the server key, root and accounts, and append
  `--play-port 7351 --public-play HOST:7351 --release-allow PUBLISHER_DEVICE_PUBLIC_KEY_HEX`.
  Confirm that an unlisted device cannot upload. Removing them disables new uploads and Play
  coordination; existing public releases stay public.
- Explore needs `GET /api/v1/games` over HTTPS on the Kai hostname, or `MIRAI_CATALOG_SERVICE` with
  a pinned Kai server (an explicit loopback uses HTTP). The catalog key must match any configured
  pin.
- Clients default to the pinned official server `kai.mirai.net.ar:7350`, and Play to TCP 7351 there.
  Override with `MIRAI_KAI_SERVER=HOST:7350#SERVER_PUBLIC_KEY_HEX` (or Settings) and
  `MIRAI_PLAY_SERVICE=HOST:PORT`. A match code can change neither the address nor the trusted key.

```ini
[Unit]
Description=Kai server
After=network-online.target
Wants=network-online.target

[Service]
User=kai
ExecStart=/opt/kai/mirai-kai-linux-arm64 serve --root /var/lib/kai \
  --public kai.example.com:7350 \
  --quota 200000000000 --pro-cache-quota 21474836480
Restart=on-failure

[Install]
WantedBy=multi-user.target
```

The first start logs the `server:` and `operator:` that `mirai kai org new` needs; later devices
join by [invite](org.md#invites-and-joins).
