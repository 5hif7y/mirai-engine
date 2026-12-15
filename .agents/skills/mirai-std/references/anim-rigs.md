# Skeletal chains and modifiers

Extends [std/anim](anim.md) with allocation-free chain and rig solvers over caller buffers (no ECS;
failures return `false` and partial outputs must be discarded). Inputs validate on entry; internal
recompositions use `pose_world` or `pose_world_branch`. Runtime integration lives in
[mirai-animation](../../mirai-animation/references/animation-rigs.md).

## Chains

- `skeleton_chain` (`skeleton.odin`) resolves a parent-child `root -> end` bone path into a caller
  buffer (fails on missing path, 1-bone chain, or short buffer).

## IK with several targets

`multi_ik` solves up to `MULTI_IK_EFFECTORS` effectors over an arbitrary subtree via iterative CCD
with optional root translation (`Fixed` vs `Translate` capped by `max_root_translation`, disabled
at stiffness 1):

- Only enumerated joints rotate, each supporting a preferred-pose bias and per-axis rest limits
  (`Free`, `Limited`, `Locked` via `joint_limit_axes`; two locked axes form a hinge). Effector
  orientation respects its joint's limits and stiffness if enumerated.
- Turning a joint recomposes only its branch (`pose_world_branch` on caller `Pose_Hierarchy`), so
  cost is independent of bones outside the subtree; ancestors and siblings stay untouched.
- Per effector: `use_pole` pre-bends collinear chains by `MULTI_IK_POLE_BEND` and twists the top
  joint around the root-to-effector axis each pass (skipping turns clamped by joint limits so poles
  never fight hinges); `reach` applies `chain_reach` before passes and measures residual against
  the softened target. Non-finite/negative reach or `soft_distance > chain` are rejected.
- Validates reference pose, current pose, actor transform and effector subtree membership even
  with zero joints. Reports per-effector residuals and `reached` (requires both position and angle
  tolerances; unreachable targets return valid pose with `reached = false`).

## Bone dynamics

- `dynamics_point_step` integrates a tip with implicit attraction and drag, then projects onto a
  fixed-length sphere around the animated pivot, returning swing rotation and contact residual.
- Sphere, plane and inside-sphere contacts project by spherical caps; capsules refresh nearest
  centerline point during projection.
- `dynamics_transport` transfers point history across rig motion with separate translation/rotation
  fractions; wind, fluid density and current are caller-supplied.

## Twist distribution

- `twist_angle` extracts local twist around a non-null axis relative to reference.
- `skeleton_twist` distributes normalized non-negative twist fractions globally along a chain
  disjoint from the source bone (compensating parent twist, keeping source pose and local
  translations/scales).

## Reach, spline and aiming (`rig_shapes.odin`)

- `chain_reach` applies smooth soft-reach past `length - soft_distance` plus stretch up to
  `max_stretch` into local translations (shared by `multi_ik` and `two_bone_ik` to prevent knee
  snapping).
- `spline_chain` places chain points on a cubic Bezier (`SPLINE_SEGMENTS`, extending straight past
  end); `skeleton_spline_ik` aims each bone toward the next, keeping `up` and distributing `twist`
  by distance.
- `aim_at` extends `look_at` by rolling the `up` axis toward `world_up` around the offset ray.
