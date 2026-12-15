# Rigs and chain modifiers

The `.character` tables `twist`, `bone_dynamics`, `dynamics_colliders`, `multi_ik`, `spline_ik`,
`correctives`, `follow` and `curve_poses` extend
[`.character` modifiers](animation.md#components-and-shared-data) as shared rows (no per-operation
components; mismatched `CHARACTER_VERSION` is rejected). Math:
[std/anim](../../mirai-std/references/anim-rigs.md). Row names are unique per table, use
`*_DEFAULT` constants, and name bones via `Bone_Ref`.

## Spatial targets

`Spatial_Target` is the sole target type for IK, Look, Multi IK effectors, Spline IK controls,
Follow and [warp windows](animation-actions.md#warping):

- `kind`: `World`, `Entity`, `Bone` or `Socket` with local TRS offset (`Spatial_Definition` stores
  kind/name/offset on the set; entity arrives per instance via `spatial_point`/`entity`/`bone`/
  `socket`).
- Bone/socket targets read `Playing.sampled` of this tick (warping reads previous tick), resolved
  once on bind (zero tick allocs). Unresolved targets skip the operation that tick and report
  `Missing_Target` in `modifier_request_error`.

## Poles

IK and Multi IK `pole` points (`rig_pole`) are unscaled meters in rig entity orientation/position
(ignoring parent scale so 0.01-scaled cm rigs keep consistent poles; default `{0, 1, -1}` bends
human knees/elbows forward). Missing entity/parent `Transform` skips pole ops and reports
`animation.rig_parent`.

## Operations

- **Spline IK:** cubic Bezier over 4 targets keeping `up` and distributing `twist` (extends
  straight if curve is shorter than chain; reports residual in `end`).
- **Corrective (`Pose_Corrective`):** drives a helper `bone` from a `driver` bone's local delta
  from rest via `Twist`, `Swing` or `Cone` mapped across `[min_angle, max_angle]` (optional
  `smooth`), applying weighted additive local position/rotation/scale. Self-drives and cycles are
  rejected at validation/bind; skipped under `lod.plain`.
- **Follow:** copies target position/rotation/scale (each optional); `keep_world` preserves
  current bone offset when targets switch.
- **Twist:** distributes a source bone's animated twist along a disjoint chain (uniformly or per
  weight).
- **Bone Dynamics:** simulates `roots` subtrees (with `excluded` subtrees or explicit `tips`),
  grading stiffness, damping, radius, gravity and wind along branches (leaves extend by
  `dummy_bone_length`). Shared bone-local `dynamics_colliders` (sphere, capsule along local `+Y`,
  plane on `+Y`, inside-sphere) constrain tips while preserving bone length; `cone_limit_deg` in
  `(0, 180)` clamps swing half-angle. Resets on deactivation, skipped posing, or `>
  teleport_distance` jump.
- **Multi IK:** sole solver for chains > 2 bones (`Fixed` or `Translate` root resolved by name;
  omitting joints includes all bones from effectors to root). Per-effector `use_pole` bends toward
  rig-space `pole` without fighting joint limits; `reach` (`soft_distance`, `max_stretch`) softens
  and stretches before solving (blended by op weight). Omitting effector name targets the sole
  effector. Long chains near full extension need more iterations than default (e.g. 64 for 9
  bones).

## Curve poses

Facial animation uses Float curves driving bone poses and morphs (no control-rig evaluator or
curve expression engine in the plugin; bake control rigs to curves/poses/morphs):

- `Curve_Pose` rows (`curve`, `bone`, `delta`) blend `full` transforms first (normalized past 1),
  then sum additive parent-space deltas order-independently (author from a multi-pose clip via
  `animation.modifier.poses`; ARKit captures map directly by curve name).
- Followers read leader curves first, then own (`rig_curve`); morphs read own first, then leader
  ([morph targets](animation.md#morph-targets)). Curve indices cache per row and re-search only
  when curve layout changes. Material flips/glows use
  [`@field/Material_Live`](animation.md#material-values-of-a-rig).

## Order and state

- **Evaluation order:** root removal -> leader follow -> curve poses -> grounding -> IK/Look ->
  Multi IK -> twist -> bone dynamics -> Spline IK -> correctives -> Follow -> limits ->
  attachments.
- `Modifier_Runtime` (per world, generational entity index) keeps bindings, influence, overrides
  and solver scratch only for rigs with modifiers/attachments; creating/retiring a rig leaves
  others untouched, and profile reloads preserve requests by name. Multi IK weight 1 keeps solver
  world poses directly; partial weights blend and recompose.

## Requests and diagnostics

- `modifier` queues `Modifier_Request` with hashed rig/kind/name/effector identifiers (`goal=true`
  sets target/force/contact; `goal=false` adjusts influence independently). Replacing one effector
  keeps others; requests follow names across row reorders.
- Inspect via `animation.inspect` (`Modifiers`, plus `diagnostics` for fade/solver) or
  `animation_rig_diagnostic` (validity, position/penetration residual, angular error, iterations,
  `reached`).

## Bake

`animation.retarget.bake` writes an editable retargeted `.anim` via `lib.retarget_map` (name/path,
then `Body_Map` + spine fraction; unpaired bones keep rest):

- Preserves destination translations/scales, curves, slots and markers; remaps root bone or clears
  root flags if unpaired (never guesses by proximity).
- Automatically runs `Lock_Feet` over source foot-contact frames when both skeletons have both
  legs; optional `crotch_floor` applies `retarget_crotch_pose` (fails if either skeleton lacks
  pelvis/hips/feet; only raises pelvis).
- Publishes as a new asset transaction without mutating sources.
