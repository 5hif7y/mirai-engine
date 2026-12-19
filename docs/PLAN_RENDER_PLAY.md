# Sustained gameplay rendering and iteration

Active plan. Base f527e5fb4, following the render and build investigation at 5a47c3c6d.
The December 19 study covered ten areas on a fanless M4 Air and an ASUS with an RTX 3070.
Numbers below describe short dev captures. Proposed work and acceptance tests are separate.
The original audit, raw captures and derived tables are local under bin/render-diagnosis/opus60.

## Outcome and budget

Ship one renderer that sustains 60 real frames per second in Hadal at Medium on M4, preserves
image quality and also improves Vulkan. Measure Dreamscape as a second workload. Keep engine
changes generic. Leave game-specific content and the Unreal comparison in separate projects.

For 1440×900 output, require at least 67% linear scale (965×603), TAA and hardware rays.
The existing 40% and 50% runs diagnose cost only. They do not meet the quality requirement.
Evaluate lower percentages separately when upscaling a full 1080p image to a larger output
such as 4K. Record actual input and output dimensions. Keep the fixed-scale test separate
from dynamic resolution, display pacing and frame generation. This is an acceptance criterion.
The current Medium preset still permits the controller to drop below it.

| Baseline | Mean GPU ms | Frame p95 ms | Late frames | Mean reduction to 15 ms |
|---|---:|---:|---:|---:|
| M4 cabin, 67% | 22.51 | 23.09 | 178/180 | 7.51 ms |
| M4 pilot, 67% | 25.58 | 26.61 | 178/180 | 10.58 ms |
| M4 pilot, 50% | 20.13 | 21.21 | 142/144 | 5.13 ms |
| M4 pilot, 40%, Fair | 17.56 | 18.27 | 137/144 | 2.56 ms |
| RTX pilot, 67%, first and repeat | 9.63 / 6.38 | 10.00 / 6.62 | 0/180 and 0/144 | Within budget |

The pilot needs 8.91 ms less mean GPU work just to fit 16.67 ms. Its CPU mean was 5.71 ms.
Low at 360×225 still had two late frames in 180. A fixed camera, a pause, a cool average
or the reciprocal of GPU time cannot establish sustained performance.

| Native Medium Edit | Old M4 GPU ms | New M4 GPU ms | Old RTX GPU ms | New RTX GPU ms |
|---|---:|---:|---:|---:|
| Dive | 37.46 | 28.85 | 9.15 | 5.78 |
| Surface | 62.22 | 47.25 | 12.53 | 10.02 |

Different sessions and revisions. Surface on M4 was Fair. No original active Play pair exists.
Never add estimated savings across views or nested passes. A marker includes adjacent work.
Metal timestamps can split encoders. Use frame totals and compare against repeat noise.

## First batch status

Implemented on perf/render-play-60 through 29eb6627e. Detailed grid status, single traversal,
reuse of allocated list space and shared caustic samples are in the candidate. The larger
contact group is isolated on trial/play60-shaders. Its 29.4 kB shared memory requirement and
inconclusive Vulkan gain need separate evaluation. No preset or game setting changed.

In an initial pair of Nominal M4 pilot runs with lamps on, mean GPU went from 25.719 to
23.144 ms, grid from 4.724 to 2.602 and caustics from 1.171 to 0.700. Frame p95 fell from
26.558 to 23.871 ms. Both missed 118 of 120 frames. The candidate still needs 8.14 ms less
GPU work to hit the 15 ms target. With lamps off, using spare texture capacity reduced
overflow to zero at the sampled points on both machines. The placement counter still advances
every moving frame. Warm Mac runs were slower. These short tests do not prove sustained gains.

Four focused ASUS views passed against f527e5fb4, including underwater and swell. The
in-motion lamp test covered the pilot only at fixed 67%. Next compare bounded light selection
with the current grid and repeat the matched cabin, pilot, surface and Dreamscape matrix.

## Integrated candidate and outstanding evidence

At aca1346ee the moving grid covers the world. For only shadowless lamps it is limited to
262,144 cells. The extra traversal for a lower bound across all possible normals is gone.
The smaller camera grid lost some of its benefit to more expensive off-grid lighting.
Keep the world grid. Static shots do not exercise this cost.

| M4 pilot, fixed TAA | State | GPU ms | Frame p95 | Frame p99 | Late |
|---|---|---:|---:|---:|---:|
| Original with counters, 67% | Nominal | 25.719 | 26.558 | 26.911 | 118/120 |
| First batch, 67% | Nominal | 23.144 | 23.871 | 24.185 | 118/120 |
| Integrated, 67% | Nominal | 21.092 | 21.637 | 21.993 | 118/120 |
| Integrated, 50% | Fair | 15.767 | 16.310 | 17.441 | 9/300 |
| Integrated, 40% | Nominal | 13.024 | 13.478 | 15.063 | 1/300 |

The 67% GPU reduction is 18.0% in these short runs. Grid fell from 4.724 to 0.381 ms and
caustics from 1.171 to 0.705. Shade rose from 5.570 to 5.719. Mean FLIP against the first
batch was 0.000131 in one pilot capture. The 15 ms goal still requires 6.09 ms at 67%.
The lower scales override Medium, draw 720x450 and 576x360 respectively and keep TAA.
At 40%, three successive blocks of 600 frames missed 0, 4 and 1 deadlines. The worst
block p99 was 15.447 ms. Over the replay there were no dropped simulation ticks.
A fixed small target has different allocation and dispatch costs from a subregion at the
dynamic floor. No paced window or thermally sustained result follows from these tests.

- Implemented shared light evaluation, glass probe reuse, glass heap lifetimes, fog work lists,
  clear-tile skipping and local shadows for particles. The glass trial reduced combined ASUS
  surface glass markers from 3.117 to 2.479 ms. The total frame was noisy. Attribute fog,
  particle, glass and memory costs again with the combined candidate.
- Kept the existing contact group, raster test, material resolve and texture feedback policy.
  In Dreamscape the smaller triangle lists did not reduce shadow time. Splitting plain rows
  saved under 0.01 ms on the ASUS. Sparse tile feedback missed small surfaces in the Metal
  test. These trials do not evaluate far forms, cached shadows or compute material bins.
- Recorded TAA, FSR and MetalFX on the M4 with a private copy of Hadal at both scales.
  The MetalFX temporal marker was 0.513 ms at 67% and 0.448 ms at 50%. All six warm runs
  missed budget. Measure real display intervals and compare motion quality before adoption.
- Started keyed compiles earlier. One ASUS cold pair reached residency at 41.551 and 26.408 s
  with the same 172 pipelines. CPU contention may have affected the control. Late material
  frames remain. Warm residency was 456 and 452 ms. The terrain plugin owns its debris.
- The static port uses a corrected procedural cook. Tangent splitting used to lose triangle
  slots in 37 meshes. Keep the game copy separate. The installed executable is UE 5.9.0.
  UE6 ce23224a14ff is a source reference. It reorganizes light culling data, groups water
  mask reads and keeps front-layer lighting stable when no MegaLights remain visible.
  Both versions already classify materials. Comparing executable timings requires calibrated
  content, exposure, fog and equivalent shading. Neither version establishes a Bevy ranking.

## Execution order

Start with observability and three independent candidates on the same base. Profile changes
separately before integration. Work on build iteration in parallel only outside GPU measurements.
After each batch, replace the cost ranking with measurements of the integrated revision.

### 0. Comparable evidence

- Keep a clean base, independent commit per hypothesis and one integration branch. Record hashes,
  asset versions, compiler, driver, preset overrides, camera, window, render size and thermal state.
  Match migrated copies of the project. Leave user settings, open editors and Kai history alone.
- Expose the CPU grid dimensions, cell edge, word capacity and placement count in detailed status.
  Separate delayed GPU occupancy, entries, longest list and overflow from current CPU state.
  Compare placement deltas while moving and paused. Count fallback pixels in a temporary probe
  only if cell counts and shade time cannot distinguish the cause.
- Keep compact status cheap. Inspect commands, peak memory, pending work, image and GPU counters.
  Attribute outliers across passes and CPU waits together. Capture a representative GPU trace
  in Xcode or RenderDoc where available before attributing stalls to bandwidth or occupancy.
- Check shader pressure, generated size, ray queries, occupancy and compiler duration together.
  Avoid shrinking one pass by moving its cost into another. Keep raw data in ignored bin outputs.

### 1. Moving lights, contact and caustics

| Candidate | Simplest implementation | Falsification or rollback |
|---|---|---|
| World light lists, original 2.2 | Retain rough and fine walks through allocation and write. Skip shadowed table fill when empty. | Moving, grouped, dense, mixed and shadowless scenes must preserve lighting. Watch register pressure and total frame. |
| Overflow | Let the shader use the capacity already reserved for list growth, bounded by the global word limit. | Hold placement and light count fixed. Reject if tree walks, shade or image get worse or memory grows. |
| Contact, 2.8 | Share the search halo over four points per thread with the same inputs and sample sequence. | Check odd dimensions, screen edges, hardware and software rays, GI, thin geometry, shared memory and time on both GPUs. |
| Caustics, 3.3 | Share half-step edge samples and the common central refraction across depths. | Check the five planes, seams, sharp and soft sun, animated waves and barriers. Reject slower synchronization even if fetches fall. |

At aca1346ee the M4 pilot at 67% spends 0.381 ms in grid work, 5.719 in shade, 1.807 in
resolve, 1.047 in contact and 0.944 in TAA. The five glass markers sum to 2.779 ms and
water caustics cost 0.705 ms. The four shadow atlas markers sum to 0.838 ms. These exclude
shadow sampling in other passes. The 15 ms GPU target requires savings across several passes.

Metal compiler events for the same workload at 3558b024c report up to 1,872 spilled bytes
in shade, 1,088 in resolve and 848 in glass light. Live register counts, occupancy and time
spent servicing spills remain unknown. The group size hint did not change spill sizes.
Keep shader variants and filtering fixed when attributing a cost to register pressure.

### 2. Bounded light selection and shading

1. If rebuild cost remains material, compare caching stationary lists and routing eligible movers
   through the existing dynamic path against one bounded camera-centred grid. First prove the
   dynamic path represents spot cones, shadows, channels, capacity and attenuation. Count all
   consumers including glass, fog, probes, particles and extension lights. No double counting.
2. For a bounded grid, cover off-screen GI and reflections, nested views, portals, origin shifts
   and transitions with a conservative lookup. Compare per-view work against the current world
   grid. Reject discontinuities, missing lights and unbounded cost with world extent.
3. Separate grid rebuild cost from lookup cost. Sweep on/off, dense overlap and sparse far lamps.
   Compare with pre-F1 Play where reproducible. Camera-only benches missed the moving case.
4. Attribute fused shade with term isolation. Revisit the common estimator for shadowed and
   shadowless lights and secondary consumers (2.3). Preserve diffuse/specular energy, subsurface,
   light colour, analytic cutoffs and bounded ray work. Test rotated samples only alongside
   history rejection. Keep current fusion and classification until replacements prove better.
5. Isolate DDGI trace, hit lighting, relocation, update budget and contact reads. Test the RTX
   contact/TAA bursts with repeated identical routes and a resource control. Compare full
   frames and event frequency. A single peak cannot identify a faulty kernel.
6. Count list entries and second walks per visible pixel. Cell averages count tree nodes
   across the world and cannot predict the work seen by the camera. Test a direct sum for
   lists of independent leaves first. Compare dense-cell sampling against it only where
   enough pixels hit dense cells. Check moving lights for flicker, bias and lost highlights.
   Omitting the whole list at 2340e9d2d changed the image and selected a different shader.
   Its 6.400 to 1.683 ms shade change is diagnostic only.

### 3. Surface materials, water and glass

- Count actual glass shadow rays by side and presence of sun maps. With maps the ordinary
  front uses the atlas. The transmitted side may trace. The g1 trial changed the sun filter
  from four taps to one, removed ray code and shortened the light stack together. Isolate
  the ray code with identical filtering and the original stack before assigning a saving.
  Glass probe reuse at 2x2 is in the candidate. A front water layer remains untested.
- Profile the heavy native cameras separately. M4 surface transparency alone costs 20.35 ms,
  10.21 at 67%. The pilot's 4.23 ms is a different budget. Split copies, mip generation,
  layer raster, decode, overflow, probes, through-light and specular before further fusion.
- Test incidence at 2×2 with per-pixel normals, sky, foam and specular. Preserve thin glass,
  underwater boundaries, reflection, absorption, smoke ordering, motion and composition masks.
  Skip overflow only with proof. Compare a single front water sheet sharing opaque lighting
  against general layers. Keep full layers when the scene needs them. No SSR.
- Resolve costs about 6 ms at native M4. Test sparse texture feedback with convergence checks,
  sparse layer storage, then simple versus layered material specialization before evaluation.
  Lighting classification after resolve cannot recover material work. Compare pixel and quad
  bins for derivative-heavy programs. Measure pipeline count, cold load and code size too.
- Reopen the minimal G-buffer only with one material evaluation, including masked terrain,
  blends, decals, skinning and motion. Test selective FP16 with precision and image checks.
  Reject variants that shift cost to visibility, increase total traffic or erase simple paths.

### 4. Fog, particles, foliage and geometry

- Preserve the Medium fog win (native dive 10.24 to 3.07 ms). Measure active columns, history
  reset frequency and far-grid occupancy. Compare compacted indirect lighting (3.2) to early
  exits. Split sun visibility history from fast-changing terms if it improves motion.
- Exercise dense particle volumes and sprites behind walls. Verify shared volume lighting,
  shadowed lamps and temporal response with moving lights. The small fixture is insufficient.
- Use Dreamscape meadow and tower at Medium. The earlier GPU changes were about -0.1% and -4%.
  Meadow p99 grew 1.895 ms across three pairs. Disabling grass kept 90.5% of its foliage shadow
  triangles. Attribute grass, swaying trees, terrain streaming, overdraw and alpha tests separately.
- Test far forms and cutoff distances for the 1,073 swaying trees. Check silhouette, fade, sway
  bounds and distant coverage. Compare distant opaque treatment only where coverage supports it.
  Test static/dynamic shadow reuse and staggered far levels with their own transforms, checking
  invalidation on wind, light, streaming and camera changes. Track invalidated tiles and triangles.
- Keep compact mesh pages. Revisit disk savings against the original 20–35% ambition with error
  bounds for normals and tangents. Only test hierarchical culling when measured cluster counts
  justify traversal. Include animated bounds and whole-mesh exceptions in geometry accounting.

### 5. Frame graph, temporal reconstruction and presentation

- Derive required targets, lifetimes and aliasing from actual view uses. Extend transient
  ownership to glass where legal. Verify overflow, missing declarations, failure propagation,
  allocation-free warmed frames, multiple views and validation. The old transient pool change
  (50.6 to 18.75 MiB) is a memory result. Keep Metal serial until a trace supports concurrency.
  Glass layers now take the transient heap from their declared uses; CPU placement at 965×603
  estimated 9.0 MiB saved before adding the probe target. Device memory remains unmeasured.
- Check shared motion, depth, exposure, jitter, reset, reactive and composition inputs for TAA,
  FSR and MetalFX. On failure display only completed output. Cover cuts, glass, moving water,
  fine wires, vegetation, UI and disocclusion. Isolate each history/filter change independently.
- Compare TAA, FSR and MetalFX at 67% or higher with matched output and quality.
  Include post placement, DOF and optional lens effects. Measure reconstruction plus the savings
  it enables. Check saved 720-line player overrides, resize, dynamic bounds and pacing on real
  refresh rates. Keep generated frames separate. Do not reopen the existing HDR investigation.

### 6. Shaders, builds and the authoring surface

- Preserve the Slang CPU reduction (132 to about 92 seconds, elapsed 16.5 to 12.8). Repeat
  cold and warm driver pipeline runs on current code with and without startup keys. Measure
  elapsed time to complete images, missing variants, residency and first interaction. Record
  exact commit and isolate compile duration. Driver calls overlap. The historical 51.74 to
  14.43 seconds to residency does not prove 154 CPU seconds saved.
- Prioritize water, glass and fog variants. Test per-material usage pruning, stale key removal,
  shared shader modules and stage-cache hits across machines. Verify software rays, offline
  builds, compiler identity, cache integrity and empty builds. Evaluate prebuilt shader libraries
  only where first-launch data warrants the build dependency.
- Track cold, incremental, core, gameplay, shader include, plugin switch and first edit after
  splitting a group. Grouping helped builds but the first edit grew from 12.1 to 19.8 s on M4.
  Compare hot reload, link waits, per-library memory and cache misses on all desktop platforms.
- Review bridge plugins by actual owner and independent use. Collapse redundant boundaries when
  dependency direction and optional builds survive. Infer automatic dependencies, show explicit
  author choices by default and expose reasons on demand. Measure surface area across games too.
  Status: pickers hide automatic plugins; `project.get detail` and `describe` give reasons.
  `terrain_debris` folded into `terrain`. The other 11 bridges each add an edge if folded.
- Verify engine versus game packaging and install cost independently. Keep the rejected 0.09%
  dictionary experiment closed. Test streaming and CPU main-thread changes in a game build.

### 7. External comparison

Before each UE6 comparison on the ASUS, fast-forward ue6-main with
`git pull --ff-only origin ue6-main`. Verify HEAD against the remote branch and record the
hash. Report a blocked update before citing an older checkout. On December 19 the remote
was d24b059802cb. The earlier audit used ce23224a14ff. In that range MegaLights changed
inline dispatch group selection in 87c7549c0a. Its sampling and denoising were unchanged.
Use the updated source for world grids, Nanite material bins, Substrate classification,
Single Layer Water and MegaLights. Compare Bevy 2dd36e6
clusters and meshlets, Godot a7f39f7 clusters and volumes, meshoptimizer LOD and AMD variable
shading. Consult clustered shading, decoupled sampling, stochastic transparency and volumetric
lighting research for the matching experiment. Record provenance for any derived code.

The UE 5.9 import ran without rendering. The owner cancelled the graphical comparison.
There is no Unreal GPU result. The study disabled static lighting. UE6 can select a base
pass without lightmaps and omit static-lighting permutations. Compare equivalent lighting
policies and actual passes rather than counting the features an engine supports.

The original static comparison protocol follows for reference.
Export the 49 procedural meshes before quantization plus transforms, materials, terrain, PCG,
lights, water, exposure, fog and cameras from Odin. Calibrate scale and orientation with test
cards. Freeze wave phase and add a moving light rig. Use the same ASUS, matched build class,
camera, output and warm-up. Compare equal features and equal perceived quality separately.
The original 5–9 working day estimate covers a static slice after editor setup. A full game
port and relative engine performance are outside what a static slice can demonstrate.

## Verification and release decision

1. Use one GPU job per machine, no competing compiles during comparison, invisible Linux display,
   fixed game ticks, same camera, content, quality and warm-up. Reject pending work, dropped ticks,
   validation in timing, or unequal measured thermal states. Unknown is missing telemetry.
2. In Hadal replay moored cabin and the depth scenario through power, helm, 218 dive ticks and
   60 release ticks. Compare four ticks idle versus two holding L and two released. Step both
   arms identically and verify the game camera and ticks. Keep pause as a diagnostic control.
   Test dive (6,20,-2) toward (0,17,-2) and surface (5,29,-12) toward (0,24,-15) separately.
3. Run native Dreamscape tower and meadow plus motion, demo controls and dense lights. Start with
   focused tests. For decisions alternate base and candidate at least three pairs, 300 measured
   frames after settling, more for rare tails. Record GPU mean, CPU, p50/p95/p99, late count,
   longest burst, peak memory and quality. Compare matched images and temporal sequences.
4. Keep a repeatable whole-frame gain with no material regression elsewhere, or equivalent
   performance and quality with simpler total code. Record rejected hypotheses and remove
   experimental switches. Validate Metal and Vulkan. Run one batch integration suite, one fast
   render check and the dev bench against main at close. Separate inherited failures by base.
5. Before claiming sustained 60, verify paced standalone gameplay with GPU headroom (15 ms),
   frame p95 and p99 within 16.67 ms, actual present intervals and late bursts. Check thermal
   stability under sustained load. Short captures qualify candidates only.
