# std/anim

Package `mirai_anim` (`import lib "mirai:std/anim"`): clips, poses, IK, retarget and procedural
animation over buffers of the caller. It knows neither the world nor the GPU. Components and
`.character`: [mirai-animation](../../mirai-animation/SKILL.md).

- Definitions (`Library`, `Blend_Space`) are built when loading and do not change while they play.
  States are plain data. Evaluating never allocates.
- What fails returns false and may leave its output half written: discard it. An output can be the
  same buffer as an input, never overlap a part of it.

## Loops (`loop.odin`)

`Ping_Pong` walks the odd passes backwards.

## Tracks, keys and clips (`track.odin`, `clip.odin`)

- One reader of values over time, for clips, cinematics and
  [UI](../../mirai-ui/references/ui.md#game-interfaces).
- **The interpolation of a key is how one arrives to it** from the previous one. `Cubic` without
  tangents never overshoots. Out of its keys a track holds its end.
- A clip lasts until its last key or marker.

## Playback and events (`player.odin`)

Markers come in the order they are crossed, once per pass. Too many passes in one step are counted
and dropped.

## Blending (`pose.odin`)

By bone, with each track bound once. Weights under 1 go toward rest. An additive is the difference
from a reference pose. Root motion counts whole passes of a loop.

## Blend spaces (`blend_space.odin`)

Clips on one or two axes; sampling gives up to three weights that add up to 1, and an outside point
goes to the edge. In 2D they cannot all be in line. A layer of a `.character` plays them
([spaces](../../mirai-animation/references/animation.md#spaces)).

## Skeletal pose (`skeleton.odin`)

Parents come before children. `pose_world` composes the whole pose and `pose_world_branch` only what
hangs from a bone, trusting that the rest is current.

## Mirroring (`mirror.odin`)

It pairs sides by name and applying it twice gives the original.

## Sync (`sync.odin`)

It passes the phase between two clips by their common markers.

## Adaptation (`ik.odin`, `retarget.odin`, `follow.odin`)

- `two_bone_ik` keeps the lengths and says apart whether it `reached`. With
  `two_bone_pole_from_pose` a higher target does not flip the knee.
- `retarget_map` pairs by name and then by part of the [body](anim-body.md). `retarget_crotch_pose`
  keeps the hips at their proportion when crouching.
- `follow_pose` copies another skeleton by bone.

## Procedural without clips (`procedural.odin`)

Planting, gait and body over contacts the caller gives; it asks nothing of physics. A foot plants in
the frame of its support, so it follows a platform. A zeroed configuration does not walk: start from
`GAIT_CONFIG_DEFAULT` and `GAIT_LEG_DEFAULT`. Order: base pose, contacts, gait, body, IK, sockets.
