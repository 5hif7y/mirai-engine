# Foliage

Plugin `foliage` (`Runtime`, `Editor`, `Shaders`; depends on `pcg` and `physics`): rendering and
physics sink for CPU-placed `Pcg_Graph` cells (Macro/Meso tiers) via
[instance batches][batches] and [impostors](#far-impostor-and-crown) plus one static body per cell.
Source rules, paint, zones, and ground caches belong to `plugins/pcg`.

[batches]: ../../mirai-rendering/references/scene.md#instance-batches

## Entity and looks

- Entity with `Pcg_Graph{source=.pcg}` and `Foliage` (`@(component,far)`) draws generated cells in
  `pcg.graph_frame` (missing graph reports `foliage.graph`; optional `Volume` bounds placement).
- `Foliage{wind, flutter, shadows, rays, preset}` configures mesh layers. Prefab layers draw each
  `Mesh_Renderer`, sway via root `Foliage_Sway`, and collide via prefab colliders (or mesh hulls),
  so promoting an instance spawns an identical prefab.
- `looks_make` builds one `Look` per source layer; cells rebuild when `pcg.Pcg_Generated` cell
  `revision` changes.

## Drawing

- `foliage_render` (`late`, `end`) draws 1 batch/cell/layer/prefab-part/block (max
  `BLOCK_INSTANCES`) in `Foliage_Resident` (`life="world_host"`, freed in `foliage_release`).
  Rebuilds only on cell revision, marks, bands, frame, looks, `batches_epoch`, or asset change;
  stable frames do zero work. Layer meshes admit at `RESIDENT_ADMIT` x reach so cells build before
  fading in.
- **Atomic cell versions**: `Cell_Next` stages hidden blocks nearest-first within
  `INSTANCES_A_FRAME` (one cell partly open in `Build_Work.open`), keeping unchanged blocks via
  `batch_print`, and swaps whole via `cell_show` (`batch_publish`) once ready so versions never
  mix. Input changes cancel (`cell_next_cancel`). Any stage/crown/memory failure cancels the whole
  version atomically (`cell_next_refuse`, reporting `foliage.{batch,crown,memory}`) and backs off
  `REFUSED_WAIT`..`REFUSED_WAIT_MAX` frames (reset on input change) so broken cells never starve
  other cells. Impostors write whole on show (`impostors_set`).
- `placed_group` retains draw-order point IDs so `foliage_picked(resident, batch, index)` resolves
  the visible `pcg.Pcg_Instance` even while a newer cell version prepares.
- **Filler, fade & density LOD**: `Graphics_Settings.detail` (`FOLIAGE_DETAIL`) scales distances
  and thins tail IDs of `filler` layers (collision never thins). Layers with cull but no fade
  auto-fade from `FADE_START` x cull. Each cell picks a `density_band` from count/`expected` to
  pull impostor transitions closer (`DENSITY_LOD_MIN`) in dense cells.
- Prefab shear/mirror error > `PREFAB_ERROR` reports `foliage.prefab_transform`; unreadable or
  meshless prefabs report `foliage.prefab`.

## Far: impostor and crown

Layers with `0 < impostor_distance < cull_distance` (or cull 0) bake once per `(asset, frame_size)`
into app-shared `Foliage_Kinds` (`far.odin`) after `render.mesh_renderer_settled` (reused by Play):

- **Octahedral impostors**: `render.impostor_capture` renders `IMPOSTOR_GRID`² upper-hemisphere
  views sized at `impostor_distance`; materials compile the `impostor` use via `.pcg`
  `program_uses`. Mesh crossfades over `IMPOSTOR_BLEND` into Hi-Z-culled `Gbuffer` impostors
  (`foliage_impostor_cull.comp`).
- **Crowns & rays**: far cells swap mesh batches for `Rays_Only` crowns (`crown_build`), merging
  into one `Shared_Crown` past `CELL_CROWN_REACH` x mesh reach. Unloaded sections (`scene.Far_Kept`)
  render far shapes without physics.

## Micro scatter on the GPU

`Micro` layers (grass, pebbles, flowers) scatter purely on GPU via `engine/render` (`micro.odin`,
`Foliage_Micro`, `life="world_host"`; headless skips work/memory):

- **Tiles**: `Scatter` `Micro` layers placing a `.mesh` (prefabs/Cascade/Grammar report
  `foliage.micro`), resident by `cull_distance` x detail up to `MICRO_SLOTS` nearest-first, sharing
  `Pcg_Ground` tiles via `pcg.source_reach`.
- **Generate once**: keyed by `(graph_key, ground_rev, occupied_hash, candidates)`; regenerates up
  to `MICRO_TILES_A_FRAME`/frame via `foliage_micro_gen.comp` (`Simulate`), compacting survivors
  with atomics (no readback). `Generated_Cell.occupied` pre-suppresses Macro/Meso footprints so
  felling a tree does not sprout grass at its stump.
- **Draw & distance thinning**: each look uses one GPU-filled [batch][filled] (`batch_reserve`);
  `foliage_micro_fill.comp` (`Instances`) culls, thins past `micro_thin_onset` (`MICRO_THIN_PIXELS`
  height, chance `(onset/d)^2`, widening kept blades by `rsqrt(chance)` up to `MICRO_THIN_WIDEN` to
  preserve cover), and shrinks smoothly between fade and cull. Micro meshes skip BVH, shadow maps,
  and picking.

## Wind

- `volume.Wind` drives the [vertex hook][hook] (`foliage_vertex.slang`, `foliage_sway.slang`):
  vertex color R = bend, R x G = flutter. Crossing gusts (`foliage_gust`) and turbulence stay
  bounded inside `hook_reach`/`shadow_sway`, reading whole multiples of per-instance `foliage_beat`
  so motion vectors match.
- Wind fades over the last quarter of `render.wind_distance(renderer)` (`GRAPHICS_WIND_DISTANCE`:
  30/60/120/250 m; off = 0). Shadow casters `>= SHADOW_SWAY_HEIGHT` sway in sun cascades where
  motion exceeds texel size; rays always hit foliage at rest ([what sways][sway]).
- `Foliage_Sway` on standalone `Mesh_Renderer` entities draws via the same hook
  (`Drawn_Elsewhere`, batched per 64 m `SWAY_CELL`). `Foliage_Bender` stamps `Foliage_Trample`
  around the first streaming source.
- Outside that field, `foliage_reach` bounds view and shadow boxes by wind alone using the box
  height above the pivot and the turbulence and flutter allowance in `hook_vertex`. Beyond wind
  range too, it uses the rest box. The field can be far from the eye in another view.

[hook]: ../../mirai-rendering/references/views.md#extension-hooks-and-constants
[filled]: ../../mirai-rendering/references/scene.md#instance-batches
[sway]: ../../mirai-rendering/references/lights.md#what-sways-in-the-maps

## Collision

- `foliage_physics` (`fixed`, after `physics_prepare`/`pcg_update`, before `physics_places`,
  skipped during `time.resimulating`) creates one [owned static body][owned] per cell (shape user =
  `Placed.id`). Both `Foliage_Physics` and `pcg.Pcg_Ground` copy with the World so Play copies do
  not rebuild bodies or re-probe ground.
- Every kept cell collides regardless of detail, built nearest `scene.Simulation_Sources` first
  (`PHYSICS_INSTANCES_A_TICK`/tick). Pure suppressions destroy only removed shapes
  (`cell_only_lost`); other edits rebuild the cell. Errors report `foliage.collision` /
  `foliage.physics`.

[owned]: ../../mirai-physics/references/engine.md#owned-bodies

## Play: take out, promote, mark

- Prefab root `scene.Interactable` or `foliage_interactable_set` exposes per-plant interaction
  points resolved via `foliage_interaction_find(target, instance)`.
- Removal (`pcg.pcg_suppress_request`) and promotion (`foliage.foliage_promote`) write replicated,
  rollback-safe `pcg.Pcg_Suppressed`. Marks (`foliage.foliage_mark`, e.g., burnt/wet) store in
  replicated `Foliage_Marked` pages keyed by entity `Id` (overflow -> `foliage.requests`, missing
  `Id` -> `foliage.mark`). Hit lookup: `foliage.hit_of(phys_state, hit)`.

## Editor

Editing lives in `Pcg_Graph`. `foliage_cells` inspection mode outlines generated cells near the
view. Read-only `foliage.query` (`mirai rpc describe foliage`) settles the graph and lists layer
counts and instances in a box.
