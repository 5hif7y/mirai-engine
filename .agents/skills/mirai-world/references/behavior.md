# Plugin `behavior`

Decision services over the world (`plugins/behavior`, `Runtime` + `Editor`; depends on `physics`
and `navigation`): minds by name, perception, smart objects, place queries, influence maps, and
`behavior.*` RPCs. Core mind loop, utility considerations, hysteresis/commit, sequences, and
reservations live in [std/ai](../../mirai-std/references/ai.md#decisions-minds-mindodin).

## Minds

- A mind declares an enum, an action table indexed by it, and a think proc. A `@(step="fixed",
  server)` system takes a
  [parameter group](../../mirai-core/references/generator.md#parameter-groups) with
  `world: behavior.Mind_World` first and calls `behavior.minds_run(params, "guard", &acts,
  guard_propose)` (see [game example](../../../../docs/game/ai/mind.md)). Inactive worlds do not
  decide; editor history replays decisions; clients skip the server step.
- `minds_run` registers each mind name in shared host `Minds` on first tick (storing action names
  for the editor). Per-world `Mind_Rows` partitions agents by mind and regroups on table reshapes
  or mind switches.
- `Mind_State.owner` tracks which mind owns the active `ai.Mind`. Switching `Mind_Agent.mind` lets
  the old owner `Exit` (`Aborted`, releasing claims) and clears state before the new mind ticks.
  Unregistered mind names emit `behavior.mind` via `minds_unknown` (`fixed`, `apply`, `server`).
- Scenes author only `Mind_Agent.mind`; derived `Mind_State` is saved with its `ai.Mind`, owner,
  and up to four remappable entity refs per frame via `act_entity_set`/`act_entity` (1–15 bytes,
  `core.NONE` clears; `chase_act` uses `"target"`, `offer_act` uses `"object"`). On load, frames
  reclaim saved reservation targets or clear missing keys; chase/offer actions re-request idle
  paths. Store scalar state in `ai.act_memory`.
- Helpers read `Mind_World` via `ai.Mind_Context.user` and agent via `agent(a)`: `move_act`,
  `chase_act`, `patrol_act`, `path_status`, `agent_path`, `offer_act`, `cross_act`. Actions drive
  animation with `anim.play`/`anim.look` through `^anim.Animation_Requests` in the parameter group.
- **Cadence & waking**: `think` throttles by distance to
  [simulation sources](../../mirai-gameplay/references/libraries.md#sources-and-residency) (never
  the view) via `Behavior_Settings.think_near`..`think_slowest`; running actions still tick every
  tick and re-think on exit. `minds_wake` (`fixed`, `input`, after `perception_update`, sole writer
  of `Mind_Woken`) forces an immediate think bypassing cadence and commit on `Perception_Events`,
  prior-tick `nav.Nav_Events`, or game `wake` (`^Mind_Wakes`).
- **Far & network**: `Nav_Far` agents decide on the tick after `nav.nav_far_decide` with
  reservation leases lasting until their next decision (sleeping sections skip). Minds run
  server-only; animations replicate via
  [animation actions](../../mirai-animation/references/animation-actions.md#requests-and-lifecycle).

## Enemies with minds

Recipes live in `demo/game/ai_arena.odin` ([demo
arenas](../../mirai-gameplay/references/demo.md#ai-arenas)). `think` reads components/perception and
proposes; actions write.

- **Patrol / chase / attack**: `Patrol` references a `volume.Spline` entity (`patrol_act`); chase
  via `chase_act` on `perception_best`; timed attacks via `ai.after`.
- **Hordes**: gate attacks on `ai.reserve_free` and claim on `Enter` with `ai.token_take`; others
  surround at range until a slot frees (auto-released on `Exit`).
- **Phased bosses & combos**: health shifts proposal scores; `ai.commit` protects attacks; combos
  pick sub-actions with `ai.steps`; stun is a component field outscoring everything except death.
- **Tactical bots & scenery**: cover via `Offers` place query (not visible + low enemy influence +
  path); pickups via `offer_act` + `commit`; doors/fences via `Nav_Link` offer + `cross_act`.

## Smart objects

- `Smart_Object` exposes up to `SMART_OFFERS` offers (`Smart_Use` `USE_*`, local `at`, facing yaw,
  `enter`, capacity, max uses, cooldown, teams, required `Nav_Agent.abilities`). `Smart_Index`
  caches spatial lookups by use and invalidates on table changes or rollback restores.
- An offer is open (`smart_offer`, `smart_nearest`, or `Offers` place query) if unspent, off
  cooldown, matching team/abilities, and either held, free, or displaceable by higher
  `Smart_User.priority` before `ai.claim_use` locks it. Displaced holders detect loss on their next
  `Update` and fail.
- `offer_act` reserves the nearest open offer, navigates `enter` -> `at` (retrying farther offers
  on path failure), marks it in use, faces yaw (`nav_look_at`), and releases on `Exit`. Call
  `smart_used` to consume a use (`smart_update`, `fixed`, `react`, `server`, sole writer of
  `Smart_State`).
- On `Nav_Link` offers, `Nav_Link.capacity` is the sole concurrency limit (`cross_act` makes no
  claim and ignores offer `users`); `cross_act` waits while closed/cooling and finishes with
  `nav.nav_crossing_skip`.

## Influence maps

- `Influence` is world storage (copied in snapshots, replayed normally) enabled by
  `Behavior_Settings.influence_enabled` over a fixed center/size/cell footprint (disabling frees
  the grid and skips cover rays; scene replacement resets it). Works even without minds/observers.
- Stamps `Perceivable`s into the first `INFLUENCE_TEAMS` layers (`influence_cells`/tick,
  `influence_falloff`/m). Cover casts `influence_rays`/tick (9 rays/cell: ground + 8 directions,
  blocked by `Behavior_Settings.sight_layers`, prioritizing around `Perceivable`s); without ready
  physics or room for a whole cell, cover reads unknown while team layers keep spreading.
- Query via `influence_at(maps, point, teams)` and `cover_at`.

## Perception

- `Perceiver` (sight range, half-angle, eye height, hearing, forget time, `aware` 360 radius,
  noticed `Team`s) observes `Perceivable` (team, aim height). `Sight` spatial scratch rebuilds from
  `Perceivable` (only teams noticed by active observers) on live and replay ticks; idle ticks with
  nothing to observe/hear/remember skip work.
- `perception_update` (`fixed`, `input`, `server`, sole writer of `Perception`) shares
  `Behavior_Settings.rays` across perceivers in round-robin turns (resuming where cut off),
  applies `SIGHT_KEEP` hysteresis at cone/range edges, processes `Noises` (global if `listener`
  set; unteamed reaches all; supports `age`), and decays memory only on the perceiver's turn
  (destroyed subjects clear immediately). Emits `Perception_Events`.
- Far perceivers (`nav.Nav_Far`, disabled only with their entity — explicitly disabled perceivers
  clear memory and skip) run sight without rays when their mind decides. Memory and ray cursors
  reset on save load.

## Places

- `place_query` scores candidate positions (rings/arc/grid/`ai.places_mesh`), entities
  (request/`Perceivable`/`Remembered` memory), or open smart-object offers via utility tests
  (distance, angle, `Visible` ray, single-Dijkstra `ai.nav_costs` path length, influence, cover)
  and writes `Place_Result`. Measures run cheapest-first with multiplicative veto/upper-bound
  pruning (exact equivalence to full evaluation).
- Missing/destroyed query targets yield `Empty` (destroyed requesters drop); only the newest queued
  query per agent runs. `places_run` (`fixed`, `react`, `server`, after `navigation_build`, sole
  writer of `Place_Result`) and immediate `place_pick` share `Behavior_Settings.queries`/tick
  (`Place_Pending` rolls back cleanly; retry `Waiting` picks next tick).
- **Meshes on demand** (`place_waits`): queries without a lasting navmesh asker request tiles via
  `nav.nav_want` (`Asked`) or `nav.builds_want` (`Tools`) and return `Waiting` (re-queued behind
  other queries so none stall) until needed tiles build. Unloaded collision or tiles beyond navmesh
  reach do not stall queries; without `navigation.ready`, candidates remain unfiltered.

## Game steps

- Read observations via `perceived` / `perception_best` on `^core.Table(behavior.Perception, .Read)`
  (valid until table settle). Zero `sight_layers` defaults to all solid layers excluding sensors.
- Share reservations from fixed server steps via `^behavior.Claims` (`attack_token`/`smart_key`,
  `claim_renew`, `claim_use`, `claim_release`), `Smart_View` (`Smart_Offers` + `Claims`), and
  `^behavior.Smart_Uses`.
- Submit queries on `^behavior.Place_Requests` (0 = queue full) and correlate `Place_Result` by
  request number. For scripted patrols, use `patrol_begin` / `patrol_waypoint` / `patrol_advance`
  on `behavior.Patrol` (or set `Patrol.automatic` for navigation-owned patrol).

## API

Run `mirai rpc describe behavior` for schemas of `behavior.{minds,inspect,perception,offers,
influence,query,history}`. Non-obvious behavior:

- `behavior.inspect` with `explain: true` watches one agent per world in host-only `Mind_Explain`
  (outside rollback; top 8 proposals + 8 recent summaries, newest first; switching target clears
  the watch). Repeat after a live decision to read proposals/vetoes/factors.
- `behavior.perception` with `subject` runs on-demand `sight_why` (never recorded); `behavior.query`
  may return `Waiting` while on-demand navmesh tiles build (retry) and accepts `explain` for
  per-candidate vetoes. Query past ticks via `play.seek` or `behavior.history`.
- Viewport overlays (`behavior.perception`, `behavior.smart_objects`, `behavior.targets`) compose,
  default to all active agents when none are selected, and auto-hide in Play.
- Runtime-spawned entities need `core.Id` to be addressed by RPC. There is no RPC event-send
  method; write game component fields instead.
