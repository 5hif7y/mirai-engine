# Level of detail, presentation rate and numeric jobs

## Level of detail by distance

`lod_decide` (`lod.odin`) runs in `animation_sample` before clocks, choosing `Rig_Lod` from
distance to `scene.Simulation_Sources` and `Animation_Budget_Config` — never from views (identical
across worlds, rollback copies, servers and clients):

- Past `2 * cadence_near`, rigs step on `ai.cadence_period` (up to `cadence_slowest`) phased by
  entity index: `skip` skips posing/pose jobs, `wait` skips unforced matching searches. Past
  `cosmetic_distance`, `plain` skips grounding, bone dynamics, twists and correctives.
- Clocks, markers, events, actions, root motion and warping always run every tick; skipped rigs
  retain `Local`/`Sampled`/`World`, carry `Local[0]` with their entity, and set `Previous = Local`
  so interpolation never moves backwards.
- Chains (`Pose_Source`, attached rigs) inherit their leader's decision and pose in full whenever
  any rig in the chain changes playback or has no pose yet (`lod_settle`). After skipped ticks,
  inertia resumes across elapsed seconds (`Playing.skipped`/`waited`) and dynamics/grounding
  restart cleanly (`lod_restart`).
- **Always full:** gameplay-read rigs and their chains (`Bone_Attachment`, `Camera_Bone_Driver`,
  `Field_Playback`, `Hit_Zone_Set`, `Pose_Read` e.g. ragdoll). On dedicated servers (no Ui/Render
  phase), only gameplay-read rigs pose; out of Play or with zero distances, all rigs pose in full.

## Animation_Budget

`Animation_Budget` (on the `Animation` rig; `Pose_Source` meshes share it) throttles render-frame
palette updates via `period` (0 = automatic `budget_interval` from screen-space pixel motion of
bounds in `core.View`, keeping visual smoothness independent of frame rate) and `significance`.
`Animation_Budget_Config` sets `max_palette_updates` (0 = unlimited), `job_grain` and `parallel`.

- **Selection (`budget_select`):** prioritizes waited ratio + significance (tie-break by entity
  index) so low-significance meshes never starve; forces new, reloaded, rebound or Edit palettes;
  resets ages if frame goes backwards; sorts only when the cap excludes eligible palettes. Throttled
  palettes keep previous skin output while world placement still updates. Presentation-only (never
  affects simulation/replay; does not cull visibility or drop bones).
- `Budget_Runtime` copies for Play/snapshots and reuses `budget_prepare` buffers in stable frames.

## Parallel execution

- **`animation_skin`:** owner thread prepares assets/GPU and builds `Pose_Palette_Work` entries for
  `pose_palette_batch` (same path for 0 workers, `parallel=false`, `<= job_grain`, or scheduler).
  `Palette_Workspace` caches verified non-overlapping memory ranges and rejects any write-aliasing
  across subsets. Workers interpolate TRS, run `pose_world`, and emit skin matrices with zero
  allocations or world/GPU access; after the [std/jobs](../../mirai-std/references/jobs.md)
  barrier, owner uploads valid palettes and publishes draws (failures -> `animation.skin_*`; bad
  policy disables budget that frame -> `animation.budget_policy`).
- **`animation_sample`:** owner advances clocks/events/actions/layers, fans out independent pose
  jobs (writing only entity state, per-job `Pose_Scratch` and `Pose_Faults`, zero allocs), then
  owner reports faults in entity order and finishes root motion/warping. Output is invariant to
  `job_grain`, worker count and `parallel`.

## Profiling

Inspect via `profile.zone` on Play captures:
- `animation_sample`: `animation.clocks` (matching/events), `animation.poses`
  (`animation.pose.sample` + `animation.pose.blend` across `main` and `workers`, overlapping wall
  time), `animation.root` (faults/root/warping).
- `animation_constraints` (main rigs), `animation_place` (attachments/followers).
- `animation_skin`: `animation.mesh.prepare`, `animation.mesh.palettes`, `animation.mesh.publish`.
