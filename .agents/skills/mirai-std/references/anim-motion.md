# Motion matching, inertial transitions and motion adaptation

Pure, allocation-free `std/anim` algorithms over caller buffers (pointer-free runtime states).
World integration and `.character` authoring live in
[mirai-animation](../../mirai-animation/references/animation.md).

## Motion matching (`matching.odin`)

- **`Match_Database`:** immutable feature table sampled at `rate` rows/s (foot pos/vel, hip vel,
  body vel, `MATCH_PAST` position, `MATCH_HORIZON` trajectory pos/dir in character frame `-Z`
  forward), normalized per feature type. `Match_Clip.mirror` reflects rows via `pose_mirror`;
  `match_query_pose` extracts pose lanes from two consecutive poses when no row is playing.
- **Extra points (`Match_Rig.extras`):** up to `MATCH_EXTRAS` bone-local tips (6 features each,
  normalized independently). Databases without extras stay at `MATCH_LANES_BASE` (8 `f32x4`), with
  extras at `MATCH_LANES_EXTRA` (12); loops unroll by `Match_Database.lanes`.
  `match_database_build` is transactional (`Memory_Limit` vs `match_database_bytes`, empty on
  error).
- **Travel & blends:** in-place clips derive travel from foot push, rooted clips from root;
  positive `Match_Clip.speed` overrides magnitude (preserving direction, or initial facing if feet
  do not push). Blended `Match_Clip`s (<= `MATCH_BLEND`, looping clips, weights in `0..1`) sample
  at matching phase fractions over weighted mean duration (`Match_Range` stores clips/weights).
  Per-range `rates` override request rate bounds; `bias` shifts by `bias_shift` so all stored
  biases stay non-negative and lower bounds stay exact (`match_cost` includes bias).
- **Trajectory (`match_trajectory`):** predicts path from locomotion accel/braking/turn rate,
  projecting velocity along any wall normal; past point comes from `Match_Trail` (tick-rate
  independent).
- **Search (`match_search`):** finds lowest-cost row and playback rate across requested modes,
  scaling query pose/extra velocities by rate and weighting trajectory/velocity by `rate^2` so
  slow clips are not penalized (`skip_extras` ignores extras across library swaps). Excludes
  non-loop tails (`match_tail`), rows within `span` of the active row (wrapping loops; all with
  `whole`), and `Match_Recent` rows. Optional `filter_stationary` (`MATCH_STILL`) separates idle
  from moving; `entry` clips are searched only in `MATCH_ENTRY_SPAN` when `Match_Request.entry` is
  set. `Match_Candidates` records per-clip best rows and `Match_Reject` reasons for inspection
  only (walks all clips).
- **Events & spans:** event requests (`event`, `event_rates`, `event_from`) restrict search to
  rows reaching the event marker within half a row (`match_event_window`). `Match_Span` rows tag
  `Match_Row_Flags` (non-blends only): search skips excluded/blocked rows (`MATCH_SPANS_OUT`)
  while preserving valid run bounds; caller evaluates active row flags (`match_row_flags`) to
  allow blocked continuation, force search on excluded, or hold kept clips.
- **Acceleration:** databases past `MATCH_LINEAR_ROWS` store hierarchical min/max run bounds to
  prune exact `f32x4` searches without changing the winning row; per-mode flags avoid scanning
  empty modes.

## Inertialization

- `Inertial_State` is plain POD; caller provides `[]Inertial_Bone` and `[]Inertial_Curve`.
- `inertial_capture` takes previous/current output, target (and optional previous target), `dt`
  and duration:
  - Capturing from already-blended `current` interrupts mid-fade cleanly without popping.
  - Residual velocity is output minus target (aligned-hemisphere log rotation for continuity past
    180 deg). Missing previous target assumes stationary; near-zero `dt` zeroes velocity; zero
    duration snaps to target. Optional per-bone `durations` (negative keeps remaining time of
    interrupted transition).
  - Each channel decays along its initial offset direction, projecting velocity onto that
    direction, zeroing velocity moving away from target, and shortening duration to `5 * len / v`
    on fast approaches so offsets never overshoot.
- `inertial_pose_apply` / `inertial_curves_apply` evaluate a quintic polynomial to zero value,
  velocity and acceleration (masked per bone; `filtered` leaves curves at target). Chained
  interruptions always honor the requested duration from the current pose (never shrinking to
  single-tick pops). Applying before advancing preserves the capture pose exactly.
- Output may alias target completely, never partially. Invalid inputs return `false` without
  publishing the capture state.

## Root motion directed at a target

- `root_motion_warp(actor, target, delta, remaining, fraction, Root_Warp)` distributes endpoint
  error from `remaining` onto local `delta` over selected channels/axes while accounting for
  non-degenerate actor scale. Weight/fraction 0 keeps `delta` exact; 1 reaches target if applied
  unobstructed. Pure data transform (no physics or transform writes).

## Orientation and stride warping

- `orientation_warp_angle` returns clamped signed angle around `up`; `stride_warp_scale` returns
  clamped velocity ratio (1 on near-zero source). Degenerate/invalid inputs fail.
- `pose_warp` mutates local pose using a separate global buffer (no aliasing, disjoint limbs):
  - Rotates pelvis and counter-rotates spine; scales each foot's travel projection from its hip
    while preserving pelvis width, leg lengths, foot world rotations and source knee flexion poles.
  - Drops pelvis along `up` by the max needed so no leg over-extends (continuous in stride;
    planted feet hit exact targets, lifted feet bound error by lift height; unreachable feet pull
    toward hip).
  - Effective stride 1 skips IK; zero angle or zero weight leaves local pose exact.
