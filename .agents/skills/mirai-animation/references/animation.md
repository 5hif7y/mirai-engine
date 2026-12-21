# Animation

Optional `animation` plugin; import `anim "plugins:animation/runtime"`. Guides for games:
[animation](../../../../docs/game/animation.md),
[chooser](../../../../docs/game/animation/chooser.md),
[actions](../../../../docs/game/animation/actions.md) and
[rigs](../../../../docs/game/animation/rigs.md). Math:
[`std/anim`](../../mirai-std/references/anim.md).

## Components and shared data

Two authored kinds: `.anim` clips, and one `.character` per body with its locomotion, chooser,
layers, actions, spaces and modifiers. Limbs and pelvis come from the body of the `.skeleton`;
everything timed is a marker with a duration on the clip, referenced by name, never seconds in the
set.

- **A rig** is an entity with a skinned mesh and no `Pose_Source` of its same skeleton. Procedural
  poses need no `Animation`. It binds from the skeleton, so clocks and events start at tick 0 while
  the geometry still streams.
- **`Pose_Source`** shares the finished pose of a rig of the same skeleton, or
  [follows](#following-a-rig-of-another-skeleton) one of another by bone name. For other
  proportions, [retarget](#retarget).
- **`Bone_Attachment`** puts an entity on a bone or socket. `anim.attach` changes the socket with a
  blend.
- **`Synced_Rig`** plays by name the actions of its `master` on the same clock (a weapon with its
  hands).
- **Cameras:** `Camera_Bone_Driver` adds the motion of a bone to a camera; `Viewmodel_Eye` centers a
  rig carried by the camera on a bone, also at draw time. Keep `Draw_Offset` off the path between
  them.
- **`Skin_Part`** hides a bone and what hangs from it in its own camera only
  ([own body](../../mirai-gameplay/references/control.md#following-cameras)).
- **`Hit_Zone_Set`** names a row of shapes on bones with tags. Ask `hit_zones_ray` after the physics
  ray, or `zones_ray` over a past pose
  ([rays](../../mirai-abilities/references/abilities.md#rays-and-weapons)).
- **`Bone_Ref`** is a path, a unique short name, `@part` or `@region` of the
  [body][body]. One that does not resolve never falls back to the root.
- `Animation_Progress` and `Action_Progress` are what a save carries of the clip and of the actions.
- Assets are read through the registry, which sees edits not yet flushed. A reload that fails for
  memory keeps the previous one and retries.

### Following a rig of another skeleton

A modular head on a body: the bones both have by name copy the finished pose of the leader, and the
others keep the animation of the follower under their moved parents. Curves read the leader first,
morphs read their own first. Cycles and rigs without shared bones are problems.

## Locomotion by motion matching

Physics decides mode and velocity; animation picks the clip that fits. With `animation_physics` a
`Character` feeds it alone. A mover without a body uses `core.Motion` (`motion_goal`) or calls
`match_goal` each tick. The model faces `-Z`.

- **Search:** each `interval` the cheapest pose of the clips of the mode wins if it beats the one
  that plays. Its rate stretches between `min_rate` and `max_rate`, so idle plus walk is already a
  character. `entry` clips start a mode (jump, landing). Clip spans can forbid, block or hold the
  search. A change blends by inertialization.
- **Speeds** are relative to the ground, to the fluid when swimming, and to the support left when
  jumping.
- **Chooser:** optional rows that pick a library or a clip before the search
  ([guide](../../../../docs/game/animation/chooser.md)).
- **Variants:** changing `Animation.library` keeps the state and plays the old clips while the new
  ones compress. List the libraries in the set to have their databases ready.
- `animation.match_forward` marks a library whose clips do not walk toward `-Z`: fix it with
  `Face_Rest`.

### Landing

Clips with a `landing_marker` are searched by the time left to touch the ground and adjust their
rate to it. Past the marker, a change of mode lets the tail finish; in the air matching resumes.

## Spaces

A `space` of the set places clips on one or two axes and samples up to three at a time by the
parameters named as its axes (`anim.set`). A point outside goes to the edge. Its clips loop and fire
no markers. A layer plays it (`Stack_Layer.space`), over the whole body or a branch:

- `Additive`, for aim offsets and moods.
- `Override`, to blend by parameters poses that locomotion does not cover. Whether such a layer
  serves as the base of the whole body is being tested: try it before choosing clips with `if` in
  game code, and do not promise more than what a capture shows.

## What replaces the state machine

| You look for | Use |
| --- | --- |
| Transitions of locomotion | Search by mode, with `entry` clips and the chooser |
| A full or upper body state | An action, without layer or in one |
| A blend space of locomotion | Matching with its rates and `blend` pairs; by explicit parameters, a layer with a [space](#spaces) |
| Aim offset, breathing, mood | An additive layer and `anim.set` |
| Triggers and waits | `play` and `Animation_Events` (`Ended`) |
| A door or a lever | `play_clip` and its events |

Picking locomotion clips by hand with `if` and `play` is never the answer: put them in the set.

## Playback, outputs and order

- A `.character` plays the clips of its library, or of `Animation.library` by name. A plain `.anim`
  with an empty `clip` plays its first.
- `Animation` says how it starts; in Play `animation_command`, `play_clip` and `play` drive it. A
  named action displaces a loose clip of its slot, never the opposite.
- **Order of `fixed`:** `animation_prepare`, physics, `animation_sample` and fields, then
  `animation_constraints` (warping, grounding, IK, look, rigs), `animation_place` (attachments,
  followers), cameras, hit zones and cues.
- **Your own bones:** a step before `animation_constraints` edits `rig_local_pose`; one between it
  and `animation_place` uses `rig_world_set` or `rig_pose_ops`. Give the rig `Pose_Read` so it poses
  every tick.
- **World poses** are read with `bone_world` and `socket_world`. They are derived each tick and
  never copied or saved.
- **Events** of blended clips are filtered by `Animation.event_policy` (`Dominant`, `Weighted`,
  `Always`).
- **Root motion** is `None`, `Extract` or `In_Place`; blended clips must have the same root bone.
- What draws is interpolated between the last two poses; gameplay reads that of the tick.

## Timelines and field tracks

Clips without a skeleton (doors, lifts, lights,
[cinematics](../../mirai-gameplay/references/cinematics.md)) bind each track by its target: empty is
the entity, a name is a child, and an external entity names the timeline in its `Animation_Target`.

- **`@field/<Component>.<field>`** writes numbers, booleans, members of a set and vectors.
  `@field/<Component>` of a tag adds it from 0.5 up and removes it below.
- A clip writes only while it moves, seeks, fades or starts: stopped or ended, it leaves the entity
  to the game.
- A `Transform` with an owner is asked as a place, which teleports the body. A platform that carries
  bodies uses `phys.move_kinematic` or a `scene.Mover`.

### Material values of a rig

`@field/Material_Live.<value>` of the clip of a rig sets values of its materials when it draws
(`<slot>.<value>` or `*.<value>` for other slots). It never runs in fixed steps nor on servers, and
stopping the curve removes it.

## Morph targets

The weight of a target is, in order: that of the mesh, the `Default` of the entity, the curve
`<path>/@morph/<target>` of the clip, and the `Override` or `Additive` of the entity
(`Morph_Weights`). A bare `<target>` curve also matches, for facial captures. An unknown target is
reported and the rest apply; a duplicate or non-finite weight applies none.

## Retarget

A rig that plays clips of another skeleton uses a converted `.anim`, made once per pair, never per
tick. Clips whose bones match in path, parents and rest play as they are; the others pair by name
and then by the part of the body.

- The cook writes the pairs that scenes and prefabs show; those only code makes go in `retargets` of
  `cook.mirai`. In development they are built in the background, with the rig in its rest pose. A
  failure is a problem and never plays the original.
- Poses made at run time (ragdoll, IK) do not retarget to other proportions. To edit the result,
  [bake](animation-rigs.md#bake) it.

## Mirroring

`Animation.mirror` reflects the pose and its root motion, pairing sides by
[name][mirror-fn]. Without sided names it plays as it is (`animation.mirror`). Markers and curves
keep their names.

## Problems

Everything that fails at run time is an `animation.*` problem
([core](../../mirai-core/references/core.md#problems)) with its cause and fix, in
`engine.diagnostics` and `animation.inspect`. Without memory the last pose stays and it retries.

[body]: ../../mirai-std/references/anim-body.md#body-map-bodyodin
[mirror-fn]: ../../mirai-std/references/anim.md#mirroring-mirrorodin
