# Supports and procedural locomotion

The `grounding` table of a `.character` puts feet on the ground through
[`core.World_Query`](../../mirai-core/references/core.md#world-queries); without physics it leaves
the pose alone. Solvers: [`std/anim`](../../mirai-std/references/anim.md).

## Configuration

- Start from `FOOT_GROUNDING_DEFAULT` and `GROUNDED_LEG_DEFAULT`: a zeroed row is safe but does not
  walk. Fields are in `plugins/animation/runtime/grounding.odin`.
- `Animated` adapts clips; `Procedural` walks without them. Legs are hip, knee and foot; the first
  two come from the body of the skeleton, and more (a spider) name their bones.
- It never moves the root. Its rays skip triggers and the body of the rig, and `collision_mask`
  picks the [categories][cat]. `up` follows the gravity of a planet.

## Clip adaptation

- A foot plants when its clip has it low and slow relative to the ground, with hysteresis to release
  it. The height and the twist of the clip stay.
- Planting does not fix a clip whose speed is not that of the body: that is of matching and warping.
- The pelvis moves only for planted feet. It tests the contact points, not the volume of the sole.

## Gait without clips

- A leg steps when it falls behind, a few at a time (`max_swinging`), and finishes the step it
  started. `prediction` looks ahead by the velocity.
- When something blocks the leg it stands there or bends away. A support out of reach is
  marked `blocked` and keeps its error instead of stretching the leg past `reach`.
- Height and tilt of the body come from the legs that stand
  ([IK](../../mirai-std/references/anim.md#adaptation-ikodin-retargetodin-followodin)).

## Execution and state

- `animation_physics` turns it on while the `Character` stands and off in the air, swimming or
  flying. An action can [suppress it](animation-actions.md#suppression-and-overlay-slots).
- It runs after physics and before manual IK and sockets.
- A support is a point in the body it stands on, so feet follow moving platforms. It copies with the
  world.
- After it moves the body the pose is composed whole, and each leg only its branch
  ([`pose_world_branch`](../../mirai-std/references/anim.md#skeletal-pose-skeletonodin)).

[cat]: ../../mirai-physics/references/engine.md#collision-categories-and-presets
