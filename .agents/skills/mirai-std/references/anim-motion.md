# Motion matching, inertial transitions and motion adaptation

In the world: [mirai-animation](../../mirai-animation/references/animation.md).

## Motion matching (`matching.odin`)

- **Database:** poses, velocities and trajectories sampled from the clips, facing `-Z`, normalized
  by kind and immutable. The travel of a clip in place comes from its feet, and `speed` corrects it.
- **Trajectory:** predicted from the acceleration, braking and turn of the locomotion, and along a
  wall when there is one.
- **Search:** the row with the least cost and the rate to play it. Slow clips are not penalized. It
  skips tails, what just played and rows of spans that forbid it; `entry` clips are looked at only
  when entering.
- With `event` it looks for rows that reach a marker in the time that is left (landing).
- `Match_Candidates` explains a search and costs more: only to inspect.
- Bounds by blocks discard rows without changing which one wins.

## Inertialization

- `inertial_capture` stores the difference between the pose shown and the new one, with its
  velocity, and it decays to zero smoothly while only the new clip plays.
- Interrupting halfway captures from what is seen, so there is no jump, and it takes the whole
  duration asked. It never overshoots.
- Without a previous target it is taken as still.

## Root motion directed at a target

`root_motion_warp` spreads what is missing over what remains of the motion. It arrives if nothing
stops it.

## Orientation and stride warping

`pose_warp` turns the pelvis, turns back the spine and stretches the steps from the hips, keeping
the length of the legs.
