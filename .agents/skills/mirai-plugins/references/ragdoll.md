# Ragdolls and physical animation

The optional `ragdoll` plugin depends on `animation` and `physics`. Its Runtime
(`rag "plugins:ragdoll/runtime"`) uses the public bodies, colliders, joints and requests of
[physics](../../mirai-physics/references/engine.md); it has no other solver. Its editor part
(`plugins/ragdoll/editor`) provides the [`ragdoll.setup`](#setup-by-api) method.

## Components

- `Ragdoll` goes on the rig (start from `RAGDOLL_DEFAULT`): `Animated` (kinematic bodies that
  follow the current clip sample), `Simulated` (free dynamic), `Driven` (dynamic with pose motors)
  or `Disabled` (releases control). Zero frequency or torque disables the drives without removing
  limits or anchors.
- Each dynamic body has `Ragdoll_Bone{rig,bone,offset}`, with a rigid scale-one `offset` in the
  bone's space; colliders and masses use the normal components. The `Joint` of a child body is on
  the body itself, its `b` the body of its parent bone; the constraints stay active in free
  simulation and the root moves freely. Pairs that overlap at rest get an all-free filter joint on
  an entity under the body of the pair.
- Per bone, from `RAGDOLL_BONE_DEFAULT`: `torque_scale` scales `Ragdoll.max_torque` in `Driven`,
  `friction_torque` (N m) resists the joint in `Simulated`, `weight` (0 to 1, default 1) scales
  `Ragdoll.weight` for the bone the body sets, and `kinematic` holds the body.
- **Partial ragdoll and hit reactions.** A body with `kinematic` follows the clip as those of an
  `Animated` rig do while its rig is `Simulated` or `Driven`: its motor is off, its bone keeps the
  clip, and the bodies joined to it hang from it or are driven against it (a held pelvis and
  spine with limp or driven arms). A game sets `kinematic` and `weight` in a fixed step, on the
  bones it chooses and over the time it chooses; the plugin has no regions, timed blend or
  get-up. A bone under a simulated one follows it even when its own body is held.
- Only `Ragdoll` replicates. `Ragdoll_Bone` stays local, as `Rigid_Body` does: every end reads it
  from the scene or prefab (its 512-byte `Bone_Ref` would hold 128 state words per body), so a
  game changes `kinematic` and `weight` at every end that simulates the rig.
- The definitions are stored as a scene or prefab. `ragdoll_bind` binds existing bodies as a
  transaction: it validates all entries before adding components.

## Setup by API

`ragdoll.setup` (`mirai rpc describe ragdoll.setup` for parameters) builds a rig's ragdoll from
its `.skeleton`'s
[skeleton body](../../mirai-animation/references/animation-authoring.md#skeleton-body) (detecting
it in memory if unauthored without modifying `.skeleton`; missing body or pelvis fails and asks
for `skeleton.body.set`):

- Validates rig (`Animation` + skeletal `Mesh_Renderer`, or `Pose_Source` -> rig), uniform bone
  scales, joints and masses up front; creates/replaces all bodies, colliders, joints and `Ragdoll`
  in one atomic undo step (works during Play; existing ragdoll requires `replace`, refusing to
  remove bodies containing the rig or locked by prefabs/sections).
- Builds one body at scene root per part (pelvis, spine/chest split, head, upper/lower limbs,
  hands, feet; neck/clavicles/fingers stay animated), proportional colliders grouped to the rig
  (`group = rig`), volume-distributed mass, hinge joints (elbows/knees) and swing-twist cones
  (shoulders/hips/spine/neck/wrists/ankles) with explicit `a_anchor`/`a_rotation` and `b_frame`.
- `Ragdoll_Bone.bone` stores unique bone name (else full path) so retargeted clips match across
  skeletons.

## State and errors

- `Ragdoll_State` exposes the per-body error and a bone binding tied to the skeleton's revision;
  changing rig, path or revision invalidates it.
- An invalid configuration (a `weight` that is no number from 0 to 1 among them), a missing bone,
  a removed body or removing `Ragdoll` release the manipulation and the motors. On leaving
  `Animated`, or when `kinematic` is cleared, the body keeps mass, properties and the kinematic
  velocity of the last step; held again, it takes the clip from the next tick.
- A `Driven` child also validates the binding and offset of its parent: if its path does not
  resolve, it suspends its drives with `Missing_Bone`, without reusing the previous handle.
- `set_joint_world_rotation` converts the world orientation with the frames that physics has just
  reconciled, from the first tick; the plugin does not duplicate those frames.
- What fails is a `ragdoll.*` [problem](../../mirai-core/references/core.md#problems) of the
  body, or of the world without memory or with an invalid `Ragdoll_Settings.max_bones`.

## Order and memory

- `ragdoll_prepare` (`simulate` stage, before `physics_prepare` and `animation_sample`) is the
  sole writer of the auxiliary rows: it creates them, takes the sample of the last tick and queues
  movements or drives. It keeps `anim.Pose_Read` on each rig that is not `Disabled` (and takes it
  from the rigs it gave it), so the animation poses it in full from that same tick at any
  distance ([level of
  detail](../../mirai-animation/references/animation-budget.md#level-of-detail-by-distance)).
- After physics, `ragdoll_pose` (`react` stage, `after="animation_constraints"
  before="animation_place"`) sets the bones of `Simulated` and `Driven` bodies in the finished
  pose of each rig with one `anim.rig_world_set` per rig (scratch `Ragdoll_Runtime.targets`), so
  attachments, sockets and skinning take them in the same tick, each by `Ragdoll.weight` times
  its `Ragdoll_Bone.weight`; a held body and one whose weight is 0 set nothing. It never writes
  the body transforms.
- It resolves paths only when the binding changes. `Ragdoll_Runtime.pose` is reused between rigs
  up to `Ragdoll_Settings.max_bones`; the initial reservations are transactions and stable steps do
  not allocate.

## Verification

- `mirai test plugins/ragdoll/runtime --no-gpu`, `mirai test plugins/ragdoll/editor --no-gpu`, and
  `mirai test plugins/animation/runtime --no-gpu` (final world poses and blend).
- Live smoke: `ragdoll.setup` + Simulate on a humanoid rig, and the ragdoll station of
  `physics_gallery/physics.scene` ([demo](../../mirai-gameplay/references/demo.md)).
