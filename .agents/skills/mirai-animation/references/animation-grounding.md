# Supports and procedural locomotion

`Foot_Grounding` is the `grounding` table of a `.character` set (disabled when `count == 0`),
connecting [`std/anim` procedural solvers](../../mirai-std/references/anim.md) to
[`core.World_Query`](../../mirai-core/references/core.md#world-queries) (`physics` queries; absent
query leaves poses untouched for authoring/preview). `Animated` adapts clip/retarget poses;
`Procedural` walks without clips or bone entities.

## Configuration

- Start from `FOOT_GROUNDING_DEFAULT` / `GROUNDED_LEG_DEFAULT` (zeroed config is safe but does not
  form a valid gait). One definition per `.character`, independent runtime state per rig.
- Each leg is a 3-bone hip -> knee -> foot chain (+ optional descendant `contact_bone` like toe);
  legs 0–1 default to `@hip_l`/`@knee_l`/`@foot_l`/`@toe_l` and right equivalents (`body` defaults
  to pelvis; extra legs such as spiders name bones explicitly). The actor root is never moved.
- **Probes:** `up` (rig-local vertical, normalized per tick for spherical/planet gravity),
  `trace_above`/`trace_below`, `minimum_ground_dot`, and `collision_mask` (physics channel 0
  blocking only masked [categories][cat]; triggers ignored; rig body and first ancestor body
  excluded via `ground_ignore`).
- **Foot geometry & thresholds:** `sole_height`, `foot_up` (`Procedural` aligns to normal;
  `Animated` keeps clip twist and tilts ground plane up to `max_tilt`), `contact_offset`,
  `contact_height`, `plant_speed`, `max_distance`, `pole_offset` (added to source flexion in
  `Animated`, from initial knee in `Procedural`), `contact`/`global_contact` (`0` releases all for
  jumps), `weight`/`blend_time`/`enabled`, and body limits (`adjust_body`, `body_height`,
  `max_drop`, `max_rise`, `max_tilt`). Legs stretch only via `reach`.

## Clip adaptation

- **Planting (`Animated`):** plants when animated contact `< contact_height` above rest plane,
  velocity relative to physical support `<= plant_speed` (first tick checks height only), and
  `contact * global_contact > 0.5`. Uses `replant_distance <= release_distance` hysteresis;
  releasing blends relative to the animated pose so swing lifts smoothly.
- **Target & clearance:** preserves animated contact height and twist while tilting around the
  contact point (checking both ankle and `contact_bone` if distinct). `alignment` blends over
  `blend_time` and tolerates 1–2 tick ray drops. At zero internal weight with positive requested
  strength, heel clearance still raises penetrating feet without planting; at full influence, up
  to 3 bounded IK passes lift unresolved penetrations. Tests contact points only, not sole volume.
- **Pelvis & gait:** planting cannot fix mismatched clip vs body velocity. Pelvis compensates only
  from active planted anchors (clamped by `max_drop`/`max_rise`, never tilting or applying
  `body_height`). Set `global_contact = 0` in flight.

## Gait without clips

- **Stepping (`Procedural`):** legs step by `phase` when exceeding step distance within
  `max_swinging` (phase advances only when moving or correcting deviation; started steps finish
  when stopped; `prediction` leads queries by planar velocity). Swing trajectory probes current
  ground to maintain `sole_height`. Planting weight blends the target before IK (never separate
  joint twists) and also weights body/foot tilt.
- **Contact corrections (positive gait strength + contact):**
  - *Obstructed chain:* probes hip->knee and knee->foot; adopts walkable hit if reachable without
    stretch (cancelling step), else bends pole away from non-walkable normal.
  - *Unreachable support:* runs bounded bisections toward previous anchor; if none walkable and
    free, marks `Grounding_Record.blocked` and keeps residual. (`Animated` only reports shin hits
    in `grounding_limb_hit` diagnostics.)
- **Body:** height/tilt derive from supported legs only (clamped by per-leg reach sphere and
  `max_drop`/`max_rise`; infeasible targets keep residuals without lowering weights).
  `two_bone_pole_from_pose` preserves bend plane after body adjustment
  ([IK adaptation](../../mirai-std/references/anim.md#adaptation-ikodin-retargetodin-followodin)).

## Execution and state

- `animation_physics` drives influence (`goal=false`, leaving `global_contact` intact): standing
  enables support unless swimming/flying; takeoff/swim/flight fade out over `min(0.05,
  blend_time)`; landing/emerging fades in over `blend_time` (default 0.1 s). At zero weight or
  disabled, anchors/pelvis clear, gait phase persists, and all probes skip.
- Actions can [suppress grounding/IK](animation-actions.md#suppression-and-overlay-slots) across
  the action or a named span.
- Runs after physics and root removal, before manual constraints and sockets. After body
  adjustment the full pose recomposes; each leg recomposes only its branch via
  [`pose_world_branch`](../../mirai-std/references/anim.md#skeletal-pose-skeletonodin).
- Supports store body generational id + local point/normal (tracking moving platforms; retiring
  bodies release automatically; colliders never deform). State copies with `Modifier_Runtime`.
  Problems: `animation.grounding_config`, `grounding_bones`, `grounding_solve`, `animation.memory`.

[cat]: ../../mirai-physics/references/engine.md#collision-categories-and-presets
