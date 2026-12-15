# std/anim

Package `mirai_anim` (`import lib "mirai:std/anim"`): pure clip, pose, IK, retarget and
procedural animation over caller buffers (no ECS or GPU; depends only on `core:`, `std/base`,
`std/math`). Runtime components, layers, actions and `.character` authoring live in
[mirai-animation](../../mirai-animation/SKILL.md).

- Shared definitions (`Library`, `Blend_Space`) are built in explicit load/authoring transactions
  (`Clip_Error`/`false` on failure) and immutable during playback.
- Runtime state (`Player`, `Fader`, `Inertial_State`, `Dynamics_Point`) is pointer-free POD;
  evaluation never allocates.

## Loops (`loop.odin`)

- `Loop` and `loop_time` map playback time to a pass; `Ping_Pong` walks odd passes backwards.

## Tracks, keys and clips (`track.odin`, `clip.odin`)

- `Keyframe` + `track_evaluate` is the single keyed-value reader across clips, cinematics and
  [UI animations](../../mirai-ui/references/ui.md#game-interfaces) (using `math.Ease`).
- Interpolation/easing on a key describe arrival from the previous key. Without explicit tangents,
  `Cubic` (Hermite) clamps slopes to zero at ends, peaks and flat neighbors so segments never
  overshoot. Outside key bounds the track holds its end value; NaN time returns the first key.
- For `Rotation`, `Cubic` is Shoemake's spherical spline (`squad`, ignores slopes) and
  `Cubic_Spline` preserves glTF component tangents.
- Tracks target `(name_hash, property, slot)`. `clip_add` copies data and rejects with
  `Clip_Error`; clip duration is the last key or marker time. `clip_evaluate` serves keyed and
  compressed [streams](anim-storage.md) identically.

## Playback and events (`player.odin`)

- `Player.time` reduces modulo period to preserve precision; negative speed plays backwards.
- `player_advance` emits crossed markers in crossing order with advance fraction (`Loop` fires
  boundary markers once per pass; `Ping_Pong` counts turns once). Passes beyond
  `MAX_PASSES_PER_ADVANCE` are counted as discarded.

## Blending (`pose.odin`)

- **By bone:** `library_track_bones` maps each library track to a bone index (`-1` = none) once so
  `bones_blend`, `bones_fader_blend` and `bones_blend_additive` accumulate per-channel weighted
  sums with zero name lookup and no fixed capacity overflow. Total weight < 1 blends toward rest
  by `saturate(weight)` (`bone_transform`).
- `Fader` handles cross-fades: starting a fade mid-fade preserves the current blended pose.
- **Additives:** `bones_blend_additive` applies delta from a reference clip/time (default: own clip
  for missing bones) over base pose (add translation/scale delta, post-compose rotation).
- **Root motion (`root.odin`):** `clip_root_motion` and `fader_root_motion` (using mid-advance
  weights) return clip-space root deltas, adding full passes on `Loop`.

## Blend spaces (`blend_space.odin`)

- Immutable 1D/2D parameter spaces (`<= BLEND_MAX_SAMPLES` finite unique samples; >= 3 non-collinear
  in 2D; used for additive aim offsets in `.character`, not locomotion).
- `blend_space_prepare` is transactional (orders 1D segments / Delaunay-triangulates 2D CCW hull;
  frees all on error). Call `blend_space_validate` before publishing deserialized definitions.
- `blend_space_sample` does not allocate and returns <= 3 non-negative weights summing to 1 (1D
  clamps ends; 2D uses barycentric weights and projects exterior points to the nearest hull edge).

## Skeletal pose (`skeleton.odin`)

`Skeleton` is a caller-owned immutable view (parents precede children, `-1` = root).
`skeleton_validate` checks equal lengths, >= 1 bone, finite TRS and unit quats. No procedure
allocates.

- `skeleton_bind` maps clip tracks per bone once (`-1` = rest); `skeleton_sample` writes dense
  local poses.
- `pose_world` composes with `math.transform_compose` while validating sizes, parent order, roots
  and TRS in one pass (optionally interpolating previous/current locals and overriding bone 0 draw
  transform). `skeleton_palette` multiplies global poses by inverse bind matrices;
  `skeleton_socket` composes a socket offset.
- `pose_hierarchy_prepare` builds child/sibling links in caller buffers (`Pose_Hierarchy`, rebuild
  on parent changes) so `pose_world_branch` recomposes one bone's subtree iteratively assuming
  external world poses are current. `pose_mask_branch` writes branch weights.
- Output buffers may alias an input completely, never partially overlap. Invalid inputs return
  `false` and may leave outputs partially written (discard on failure).

## Mirroring (`mirror.odin`)

- `mirror_name` maps common L/R naming conventions; pairs are mutual and roots pair with
  themselves to define the mirror plane. `mirror_prepare` derives plane and per-bone axis
  corrections; `pose_mirror` is an involution preserving scale (`out` may alias `local`).

## Sync (`sync.odin`)

- `sync_phase` reports normalized cycle position between markers; `sync_time` maps that phase onto
  another clip by matching marker id.

## Adaptation (`ik.odin`, `retarget.odin`, `follow.odin`)

- `two_bone_ik` preserves bone lengths at partial weight, clamps unreachable targets, preserves end
  rotation, supports `Chain_Reach` soft/stretch
  ([reach](anim-rigs.md#reach-spline-and-aiming-rig_shapesodin)), and reports `reached` separately
  from numeric success. `two_bone_pole_from_pose` transports the source bend plane along the
  minimal root->end rotation so raising targets never flips knees. `skeleton_ik` / `pose_ik_apply`
  apply and recompose the root's branch via `pose_world_branch`.
- `look_at` / `aim_at` aim an offset ray through a target with angle limits (`rotation_limit`
  clamps swing/twist against reference); targets closer than the ray offset fail.
- `foot_plant` holds a caller-supplied contact anchor until release distance; `pelvis_offset`
  computes clamped vertical drop.
- `retarget_map` pairs skeletons by name (path on duplicates), then `Body_Map` part and spine
  fraction (each source bone pairs once). `retarget_prepare` / `retarget_pose` transfer local
  rotations and rest-length-scaled root/bone offsets without solving full-body IK (no output
  aliasing). `retarget_crotch_prepare` / `retarget_crotch_pose` (`retarget_crotch.odin`) keep
  pelvis-to-lowest-foot height proportional to rest during crouches (`Hips_Height` if invalid).
- `follow_prepare` / `follow_pose` copy leader local transforms when parents also pair, else world
  pose under follower parent; unpaired bones keep local transforms.
- `Pose_Accumulator` sums full poses (`pose_accumulate`, aligned hemispheres) and parent-space
  additive deltas (`pose_delta_accumulate`, log-rotations, multiplicative scales) order-
  independently (`pose_accumulated_apply`).

## Procedural without clips (`procedural.odin`)

`contextless`, allocation-free, plain-state solvers operating in one caller-chosen space (no
physics queries — callers pass contacts and `Surface_Support` transforms with unique IDs and
invertible scales; support `0` = static ground; missing support releases anchor and returns
`false`):

- **Feet (`foot_placement_update`):** plants when contact is valid and force > 0.5, tracks moving
  supports, uses `replant_distance <= release_distance` hysteresis, and stores correction as an
  offset over animated pose so releasing decays smoothly without locking to stale world anchors.
- **Gait (`gait_update`, `gait_step_position`):** coordinates N legs by phase, `swing_fraction`
  and `max_swinging`; uses `step_distance`/`max_distance` triggers; finishes started steps when
  stopped; `dt = 0` evaluates without starting steps. Zero config is invalid (start from
  `GAIT_CONFIG_DEFAULT` / `GAIT_LEG_DEFAULT`).
- **Body (`limb_height_range`, `gait_body_target`):** intersects reachable leg heights without
  stretching limbs and adapts body height/tilt over local `+Y`, ignoring swinging/inactive legs.
- **Chains:** use analytic `skeleton_ik` for 2 segments and
  [`multi_ik`](anim-rigs.md#ik-with-several-targets) for > 2. Evaluation order: base pose ->
  contacts -> gait/planting -> body -> IK/end orientation -> sockets -> palette.
