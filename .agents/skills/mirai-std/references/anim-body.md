# std/anim: body, metrics and clip editing

Pure, allocation-free functions over caller buffers (`body.odin`, `frames.odin`, `metrics.odin`,
`edit.odin`, `edit_body.odin`) providing skeleton semantics, clip quality metrics and whole-clip
editing verbs on sampled `Frames`. Storage format:
[`.skeleton`](../../mirai-assets/references/kinds.md#skeleton).

## Body map (`body.odin`)

- `Body_Map` maps each `Body_Part` to a bone index (`-1` = none) with confidence, rest up vector
  and `manual` flags preserved across detection. Bodies face `math.FORWARD` (left/right derived
  from forward + up); spine is derived via `body_spine` between pelvis and neck.
- `body_detect` parses common naming styles (Unreal, Mixamo, Biped, Rigify, mocap), excludes
  twist/IK/fingers/helpers (`BODY_EXCLUDED`), walks limbs bottom-up (picking the ancestor farthest
  from the limb line for unnamed mid-joints), infers unnamed sides spatially, and lowers confidence
  on asymmetry without inventing missing parts.
- Regions partition bones by subtree; `body_unassigned` returns leftover bones (e.g. root IK
  helpers); `body_height` scales thresholds.

## Sampled clip (`frames.odin`)

- `Frames` holds per-frame local bone poses and curves (for loops, the last frame equals the first
  of the next cycle). `frames_root` selects the rig `root` or highest translating ancestor above
  pelvis.

## Metrics (`metrics.odin`)

- **Ground & travel:** rooted clips report root velocity. In-place clips estimate ground travel by
  voting low ankle/toe frame velocities in `GROUND_CELL` bins; when no foot rests long enough
  (runs with flight phases), travel falls back to downward-weighted median foot push-back velocity
  relative to pelvis (never slowed by flight), or main-axis foot sweep if feet never drop.
- Support height is estimated from clip frames independently of rest pose; penetration is measured
  against rest.
- **Contacts (`CONTACT_*`):** a foot rests when ankle/toe is near floor with low vertical and
  ground velocity (sliding stays planted; swinging does not); looped contacts share anchors across
  the seam. Sliding, penetration, jitter, seam and joint-limit fields are documented on
  `Clip_Metrics`.

## Editing verbs (`edit.odin`, `edit_body.odin`)

`Clip_Edit` transforms a clip without mutating input (`Time_Range{}` = whole clip; missing part
reported in `Edit_Result.part`; two-bone IK accepts intermediate bones like Rigify):

- **Time (`Retime`, `Hold`, `Extend`):** resample and carry root motion (`Extend` cycles root
  advance continuously).
- **Filters (`Smooth`, `Exaggerate`, `Make_Loop`):** act per region (empty = whole body), fade at
  segment edges, wrap on loops and reflect otherwise to keep velocity; `Make_Loop` matches end
  poses and velocities while keeping root advance/turn.
- **`Offset`:** body-space direction (turns with root) scaled by `OFFSET_TURNS`/`SWINGS`/`MOVES`
  — turns head/neck/spine, points clavicle/shoulder/hip/toe (fails `Along_Part` if already
  aligned), twists elbow/knee around limb axis, IK-moves hand/foot preserving rotation, or moves
  pelvis keeping feet planted.
- **`Lock_Feet`:** pins feet horizontally on contact anchors (from clip or caller-supplied
  retarget `contacts`) with leg IK, pivoting onto toes on lift and softly reaching past
  `EDIT_SOFT_REACH` while shifting hips minimally.
- **`Mirror`:** applies `pose_mirror` per frame and mirrors roots from rest.
- **`Face_Rest`:** strips yaw around up from the highest pelvis-or-ancestor joint rotated past
  `FACE_REST_TURN` (e.g. sideways 2.5D root dummies) while keeping other locals and sways intact.
