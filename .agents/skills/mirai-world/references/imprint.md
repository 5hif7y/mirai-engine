# Footprints on the ground: the `imprint` plugin

`plugins/imprint` (`Runtime`, `Shaders`; depends on `vfx` and `physics`): snow, mud, and sand
footprints and furrows with GPU vertex displacement seen by raster, shadows, reflections, and GI.

## The field

- Uses a flat-Y [`vfx`](vfx.md#grids-and-stages) `Particle_Grid` named `imprint` (`IMPRINT_GRID`)
  with `follow_view` (wrapping world clipmap whose entering cells zero cleanly), paired with a
  `Particle_Emitter` running `Imprint` (`shaders/imprint.slang`), a silent `Particle_Channel`
  `stamps` (`CHANNEL_STAMPS`), and a layer-0 `Particle_World_Texture`.
- Layer 0 encodes: `x` height offset from rest (negative = depressed, positive = berm/deposit),
  `y` compaction (0..1), `z` fluid wetness.
- Each step: cells steeper than `repose` relax by `relax` (<= 1 for stability) from the prior grid
  copy (order-independent) to keep walls smooth; `stamp` sinks to depth (never upward) and raises
  `berm` only on unstamped neighbors; `recover` and `compaction_fade` decay back to rest; an
  optional external `fluids` grid deposits/undercuts (`fluid_deposit`) and wets.

## Stamps

`Imprint_Stamp` (`bottom` offset below entity) raycasts downward each fixed tick (`imprint_stamps`,
excluding self) against rest colliders: resting presses full `depth` (`stamp_press`), `reach`
presses zero, airborne stamps nothing. `stride == 0` drags a continuous furrow; `stride > 0`
stamps alternating oval footprints of `length` offset by half `gait` (`stride_print`). Counts
stamps in `Imprint_Steps.pressed`.

## What is drawn

- `Imprint_Ground` replaces the entity's mesh and descendants up to `DEPTH` levels (covering
  terrain chunks without coupling `terrain`) with a deformable copy (`deformable_create` /
  `posed_set`) while inside the field region. Bounds expand by `depth_max`/`rise_max` along +Y so
  culling is valid from frame 1.
- `imprint_displace.comp.slang` (`Geometry` stage) reads the previous frame's world texture
  (`vfx.world_texture_place`), displaces vertices along +Y using a 2-vertex-spacing tent filter
  clamped to `depth_max`/`rise_max` and faded to 0 at region edges, and derives normals from a
  4-spacing tent to avoid single-vertex pits and diagonal sawtoothing. Renderer refits BLAS and
  keeps previous positions for motion vectors.
- Writes run on new/moved copies, buffer rebuilds, for `SETTLE` s after the last stamp, every
  `REFRESH` frames while relaxing, or every frame when `live` is set (e.g., fluid deposits).
- `Imprint_Surface` adds fine normal detail below `mesh_spacing` plus compaction/wetness tinting
  for mesh materials (terrain layers blend textures without running layer programs, so terrain
  shows vertex displacement only).
- Physics colliders remain at rest; gameplay sinking reads the `vfx` grid back as presentation.

## Scene

Entity with `imprint` grid (2–10 cm cells, `follow_view`), `Imprint` emitter, `stamps` channel,
and world texture; ground mesh/terrain with `Imprint_Ground` (and `Imprint_Surface` on mesh
materials); bodies with `Imprint_Stamp`.
