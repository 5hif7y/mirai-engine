# Plugin `navigation`

Automatic tiled navmeshes, 3D air/water volumes, links, and agents (`plugins/navigation`, `Runtime`
+ `Editor`; depends on `physics`). Core mesh/volume/A*/ORCA/coarse-graph algorithms live in
[std/ai](../../mirai-std/references/ai.md#navigation).

## Meshes

- One navmesh per `Navigation_Settings` class (`radius`, `height`, `climb`, `max_slope`,
  `jump_up`, `jump_across`, `drop`, `collision` preset). Custom or sensor presets block nothing
  and report `navigation.class`. Changing class or build sizes rebuilds all tiles.
- Snapshots preserve mesh revision, build clock, queue order, and in-flight tile marks; new worlds
  requeue in-flight tiles and adopt bakes without undoing cuts. Rewind discards orphaned worker
  results immediately. Only live Play with `core.Sync_Check.on` journals single-tick
  launches/publications for exact replay; normal Play and non-matching rollbacks run builds
  normally.
- `navigation_build` (`fixed`, `react`, game+editor, `server`):
  - **Bounds & input**: bounded `Nav_Bounds` `Volume` prism (missing/unbounded reports
    `navigation.volume`), else static blocking collision AABB (edges hold within `NAV_BOUNDS_HOLD`).
    Reads blocking `phys.static_triangles` only (includes terrain/foliage; excludes
    dynamic/kinematic/characters/sensors).
  - **Dirtying & residency**: `phys.static_changes`, `Nav_Area`, `Nav_Obstacle`, bounds, or
    `nav_rebuild` mark tiles (overflow marks all). Tiles over `core.Ground_Query.unloaded` or far
    sections stay `unloaded`. In Play, dropped columns/zones reload from active scene sidecars on
    return; editor keeps all tiles.
  - **Demand** (`Navigation_Builds.demand`, per `Nav_Space`, inferred): a space builds only while
    asked by `Agents` (enabled or far `Nav_Agent` moving in that space), `Authored` (`Nav_Bounds`,
    `Nav_Area`, `Nav_Link`, `Nav_Obstacle`), `Sources` (`Nav_Source`), `Bakes` (registered sidecar),
    `Asked` (`nav_want`/`nav_rebuild`/on-demand [place queries](behavior.md#places)), or `Tools`
    (`builds_want` from overlays/`nav.{inspect,path,bake}`/`play.step` `drive`). `Asked` and `Tools`
    expire `NAV_WANT_TICKS` (600) after last request/build. Without demand, edits still mark tiles
    so nothing is lost, but no gathering/hashing/building runs. Unspawned prefabs are not scanned.
  - **Jobs & carving**: triangle hash skips unchanged tiles; empty tiles skip jobs. Priority:
    cached gate carves > waiting agents > nearest [simulation sources][src] (`NAV_TICK_TRIANGLES`/
    tick). Cached heightfields (`NAV_FIELDS`) let `Nav_Area`/`Nav_Obstacle`-only dirty tiles recarve
    without re-voxelizing (`Build_Stats.carved`). Clean ticks do zero work.
  - **Reach**: defaults to 128 m around each simulation source in Play (`resident = 0` for
    unbounded; `Nav_Source.distance` overrides per source; editor and sourceless worlds build all).
    Eviction hysteresis is `resident_remove` (default 125% = 160 m); waiting/partial agents and
    active paths keep required tiles resident.
- **Areas & obstacles**: `Nav_Area` marks surface costs (`AREA_BLOCKED`, `AREA_WALKABLE`,
  `AREA_WATER`, + game ids; `Nav_Agent.avoid` excludes). `Nav_Obstacle` (`Volume` prism or
  `Collider` AABB) enters ORCA while moving and carves after `settle` s (`0` carves cached tiles
  immediately).

[src]: ../../mirai-gameplay/references/libraries.md#sources-and-residency

## Air and water volumes

- `space = .Air` builds a [sparse octree](../../mirai-std/references/ai.md#volume-nav_volumeodin)
  from `Nav_Bounds{air=true}` minus static collision inflated by `(radius, height/2)` (default
  `Flier`).
- `space = .Water` builds from `Fluid` water planes/boxes (`phys.fluids_in`) minus dry boxes and
  collision (default `Swimmer`); fluid edits dirty touched zones.
- Voxel = `min(radius, height/2) / 4`, zone = 64³ voxels, sharing the tile dirty/hash/job/bake
  pipeline (areas and obstacles affect surface tiles only).

## Links

- `Nav_Link` joins entity to local `end` or `target` across classes (`LINK_JUMP`, `LINK_DROP`,
  `LINK_CLIMB`, `LINK_LADDER`, `LINK_DOOR`, `LINK_FLY`, + game kinds; `LINK_SWIM` synthesized at
  shores; `LINK_FLY` bridges surface and air).
- Authored links preserve attachments/refs when disabled (blocking new plans/crossings). Shared
  `capacity` spans classes and directions and releases on finish/stop/teleport/removal. Jump/drop
  arcs validate against static collision (`navigation.link_arc`).
- Generated links (`LINK_OWNER_GENERATED`) are opt-in per class via jump/drop limits (default
  `Human` generates none), validated by capsule arc, and rebuilt on nearby tile edits.

## Agents

- `Nav_Agent` with `Character` requires a capsule collider (auto-selects smallest fitting class for
  its preset, fallback Default, or explicit `class`). Dual-space agents (`Walk` + `Fly`/`Swim`)
  search mesh + volume across shores/`LINK_FLY`; deep water ground is `AREA_WATER` (blocked
  without `Swim`).
- **Bodyless walkers** (`Nav_Agent` without `Character`): same requests, paths, ORCA, and links
  (walks only, smallest fitting Default class unless named). `agents_walk` moves via
  `nav_corridor_move` clamped to detail mesh height (quantized up to one `cell_height`), writing
  `Transform` (`core.world_set`, never `core.place`) and `core.Motion`. External `core.place`
  forces a replan.
- Commands go via `Nav_Requests` (`nav_move_to`, `nav_follow`, `nav_stop`, `nav_look_at`,
  `nav_look_along`, `nav_crossing_done`, `nav_crossing_skip`); derived `Nav_Path` (navigation sole
  writer) and `Nav_Events` report status. Removing `Nav_Agent` cleans route/path/drive.
- **Group paths**: same-class/filter walkers targeting the same projected point or following the
  same entity share up to 4 reverse `Follow_Tree`s (`path_iterations` counts expanded and shared
  polys; followers exclude target from ORCA and replan if target moves > 1 tile width).
- `navigation_agents` (`fixed`, `apply`, `server`): slices A* within `path_iterations`/tick; runs
  parallel ORCA (`NAV_AGENT_HORIZON`, `avoidance_reach` from sources, wall half-planes prioritized
  over neighbors/players/obstacles; reports `navigation.memory` if scratch overflows); writes
  `input.Move_Input.world_velocity` preserving buttons (releases on stop; seated bodies require
  `Nav_Agent.seated`).
- **Replanning & errors**: replans on invalid corridor, `core.place` teleport, off-level
  (`> climb + 0.5m`), or stuck (retries before `navigation.blocked`; waiting behind a player
  replans every `2*NAV_BLOCKED` without failing). Airborne off-mesh waits to land. Goals on
  `Class_Mesh.pending` tiles path to the built edge (`Nav_Route.edge`, partial) and replan on
  publish; genuine partial paths emit `Arrived_Partial`.
- **Flight & swim**: 3D capsule center, straight-line fast path, 3D sphere ORCA (`Fly` requests
  `MODE_FLYING`; `Swim` defers mode to physics).
- **Crossings**: `navigation_crossing` (before `locomotion_prepare`, gated by
  `Nav_Crossings.count`) claims `MODE_NAV_LINK` each tick until done/dropped. Jump/Drop launch
  ballistically; Climb/Ladder move linearly; Door/game/`Nav_Agent.manual` wait for
  `nav_crossing_done` (`passthrough` suspends collision while rays still hit). Use
  `nav_crossing_target` for animation warping and `nav_crossing_skip` near the end to resume in
  place.

## Sections

`Nav_Sections` tracks `Scene_Reference.extents` (regathered in place on change; overflow reports
`navigation.memory`). Fully far tiles/zones drop with generated links; border tiles touching loaded
sections stay `unloaded`; returning sections re-mark and stitch (`nav_mesh_add_tile`).
`Class_Mesh.coarse` incrementally rebuilds section boundary portals (`NAV_COARSE_EXPANDED`/tick)
on settle; paths entering far sections stop at the entry portal (`Nav_Path.through`) and hand off
to [the far field](#the-far-field).

## The far field

Zero configuration. Moving agents (`Waiting`/`Moving`/`Crossing`) gain `scene.Roaming` so section
unload keeps them under root. Agents in far regions or at a `through` portal receive `Nav_Far` +
`core.Disabled`, stepping deterministically every `NAV_FAR_PERIOD` fixed server ticks along the
coarse graph via `core.place` (`nav_far_decide` runs mind/perceiver without rays). Returning to a
loaded section re-enables the agent on the nearest mesh/volume point with zeroed velocity.

## Baking

`nav.bake` writes sidecar `<stem>.navmesh` beside `<stem>.scene` (or active section scene) in one
undo step (`NAVM`, ID `navmesh_id(scene_id)`, no entity needed; editor refreshes existing sidecars
on settle). Section bakes store overlapping tiles/hashes/links/volumes; root holds the rest and the
full coarse graph.

Cooking resolves sidecars by `navmesh_id(scene_id)` across renames (unrelated same-name files are
ignored). Missing sidecars fall back to collision builds; `nav.bake_mismatch` flags stale classes
while compatible classes still load (damaged/wrong-version files report `navigation.bake`).

## Editor and API

- Overlays under Advanced > Navigation: `navigation`, `navigation.<class>`,
  `navigation.<class>.collision` (within `NAV_VIEW_COLLISION_REACH`), and `navigation.paths`
  (selected agents, or all active agents when selection has no `Nav_Path`). All hide in Play.
- RPCs (`mirai rpc describe nav`): `nav.{status,build,bake,inspect,path,agent,move}`. `nav.status`
  is purely observational (lists each class's `demand`); `nav.inspect` and `nav.path` raise `Tools`
  demand and report remaining `waiting` tiles. `play.step` `drive` routes via
  `editor.Route_Provider`.
