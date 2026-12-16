# Animation

Optional `animation` plugin (Runtime + Editor); import as `anim "plugins:animation/runtime"`.
Math: [`std/anim`](../../mirai-std/references/anim.md); bind:
[assets](../../mirai-assets/references/formats.md); imported hierarchy:
[imports](../../mirai-imports/references/imports.md#skinned-meshes); layers/actions/warping:
[actions](animation-actions.md); authoring: [authoring](animation-authoring.md). No locomotion
state machine, animation graph or locomotion blend space
([what replaces them](#what-replaces-the-state-machine)).

## Components and shared data

| Component | Role |
| --- | --- |
| `Animation` | Plays `.anim` or `.character` with `library` override, `mirror` and `root_motion` |
| `Animation_Progress` | Saved clip clock/selection materialized by `Playback` on slot capture |
| `Action_Progress` | Saves active action names, sections, clocks and pending cancellations |
| `Pose_Source` | Shares a finished pose or follows a different skeleton by bone name |
| `Bone_Attachment` | Places an entity on a bone or `Skeleton_Socket` with a local offset |
| `Camera_Bone_Driver` | Moves a camera by a weighted bone delta from rest in rig space |
| `Viewmodel_Eye` | Centers a camera-carried root on a bone of its rig at fixed and draw time |
| `Synced_Rig` | Mirrors the `master` rig's actions by name at its clock, including pauses |
| `Animation_Budget` | Update cadence/LOD ([budget](animation-budget.md)) |
| `Morph_Weights` | Blendshape weights ([morph targets](#morph-targets)) |
| `Animation_Target` | Hidden imported rigid-target identity; survives entity renames |
| `Skin_Part` | Collapses a bone and its subtree when the camera excludes its layers |
| `Hit_Zone_Set` | Names a `Hit_Zones` row with up to 16 bone-local shapes and `scene.Tags` |
| `Hit_Zone_Pose` | Derived world-space hit zones updated each tick by `animation_hit_zones` |

- A `Pose_Source` shares bones on the same skeleton or
  [follows another rig](#following-a-rig-of-another-skeleton). For other proportions,
  [retarget clips](#retarget).
- `Bone_Attachment` applies its offset after the socket transform. In Play, `attach` changes
  sockets with `blend`. During an action window, `follow_span` holds on `follow_bone` and then
  blends back.
- `Camera_Bone_Driver` applies `weight` to motion such as `tag_camera` after `animation_place`.
  Both camera drivers and enabled eyes keep their rigs fully posed at any distance.
- Start with `VIEWMODEL_EYE_DEFAULT` on a camera-carried root with a free `Transform`. Set `rig`
  to that root or a descendant, `bone` to a `Bone_Ref` and `offset.position` in bone space.
  `animation_place_viewmodel_eyes` centers the root and updates world bones and sockets.
  `animation_viewmodel_eyes` uses the interpolated pose and moves absolute attachment draws by
  the same residual as the drawn root. Keep `Draw_Offset` off the camera-to-rig path.
- `Synced_Rig` follows the master's resolved plays and stops in `animation_sample`, before either
  rig samples. The master supplies elapsed seconds on its action clock. Each rig uses its own
  `.character` and clip speed.
- `Skin_Part` with `own_hidden` leaves shadows and reflections whole
  ([own body](../../mirai-gameplay/references/control.md#following-cameras)).
- **Rigs:** an entity with a skinned `Mesh_Renderer` and no same-skeleton `Pose_Source` owns its
  pose (procedural poses need no `Animation`; prefabs create no bone entities). `rigs_update`
  reads the mesh's skeleton dependency during fixed preparation so clocks, events and poses start
  on tick 0 while geometry streams; geometry arrival only enables `animation_skin` without changing
  rig order, constraints or dynamics.
- **`.character` set:** shared per body (locomotion, chooser, layers, actions/sections, additive
  spaces, warp windows, modifiers: IK, Look, limits, [grounding](animation-grounding.md),
  [rigs](animation-rigs.md)). Limbs/pelvis come from `.skeleton` body; sections/windows reference
  clip span names, never raw seconds.
- **Bone refs & modifiers:** `Bone_Ref` accepts canonical path, unique short name, or `@part` /
  `@region` from [body map][body] (region wins over part in layer `over`); invalid/ambiguous refs
  never fall back to root. `animation_bone_bind` returns a revision-checked `Bone_Handle`.
  Contacts are IK rows with world [`Spatial_Target`][spatial]; Look aims from `offset`. Modifiers
  are driven via `Animation_Requests` ([rigs][rig-req]); deactivating fades to zero then disables
  without restarting fade on repeated controls.
- **Hit zones:** `assets/hit_zones.records` holds capsules, spheres and boxes. Test after
  physics raycasts via `hit_zones_ray` (or `zones_ray` on rewound poses for lag compensation).
  Rigs with zones are gameplay-read (never skipped by LOD).
  Zero cost when unused. See
  [rays and weapons](../../mirai-abilities/references/abilities.md#rays-and-weapons).
- **Asset/memory contract:** skeletons, skins and sets load via `host.assets_file` (sees unflushed
  assets) and refresh only on `assets_stamp` changes. Stable ticks/fades never allocate; OOM on
  load/reload keeps previous runtime and retries.

### Following a rig of another skeleton

A `Pose_Source` (`Finished`) targeting another skeleton creates a follower rig (`Rig.leader`, e.g.
modular head on body):

- Shared bones copy the leader's finished pose (by name, or path on duplicates); follower-only
  bones keep their own `Animation` under moved parents (paired at bind, never per tick).
- Followers read leader curves first where animated, falling back to their own (`rig_curve`:
  lookups, curve poses, `@field/Material_Live`); morphs read own curves first, then leader's.
- `rigs_update` topologically sorts `Playback.follow_order` for single-pass `animation_finish`;
  cycles run last (`animation.follow_rig`), zero shared bones report `animation.follow_bones`.

## Locomotion by motion matching

The optional `chooser` of a `.character` runs before `Match_Profile` search (author via
`animation.chooser.set`, inspect via [character views](animation-api.md#character-views)):

- Each `Chooser_Row` matches any bit in `modes` (0 = all), all required `tags`, and no
  `exclude_tags` (`chooser_tags` sets persistent bits; `Match_Goal.tags` adds per-tick bits).
  Highest `priority` wins, then first row. At most one `fallback=true` row (empty filters) wins
  only when all regular rows fail.
- `min_speed`/`max_speed` bound horizontal speed (0 max = unbounded); `min_angle`/`max_angle`
  bound inclusive signed yaw in `[-pi, pi]` from facing to desired travel (falling back to actual
  velocity; `min > max` wraps across `+/-pi`; both 0 = any). Missing goal uses last body speed.
- A row can require up to four named `filters`. All must match the raw values from `anim.set`
  (0 when unset). Names use up to 31 bytes and are hashed when the character loads. An empty
  name disables that slot. A rejection appears as `Filter` in `chooser_trace`.
- By default, `[min, max]` includes both endpoints and requires `min <= max`. Equal bounds match
  one value. Set `min_open=true` for `value <= max` or `max_open=true` for `value >= min`.
  Only one end may be open. The chooser ignores that bound. Active bounds must be finite.
- `Database` picks a matching library; `Clip` plays a named clip at `speed`/`loop` (row `library`
  overrides `Animation.library`). `fade` defaults to `-1` (matching blend; `0` cuts).
  `Chooser_Interrupt`: `On_Change` keeps clock across matching source/clip, `Keep_Current` lets a
  database clip continue until next search, `Force` restarts/searches on entry. Up to 128 rows
  share 64 source libraries. `animation.inspect` (`Match`) replays the query against that revision
  to report `chooser_row` and per-row `chooser_trace`.
- **Sources & blends:** up to `MATCH_CLIPS` (256) `Match_Source`s (`modes` bitmask, optional
  non-looping `entry`, explicit `speed`, `mirror` `Off`/`Both`/`Only` -> `animation.match_mirror`,
  cost `bias`, and optional phase-locked looping `blend` -> `animation.match_blend`).
- **Database:** builds `std/anim` features (+ up to 2 `extras` bone tips; missing ->
  `animation.match_extra`) on first rig load into `Character_Assets`, capped by `memory`
  (`animation.match_memory`). Looping traveling clips turned away from `-Z` on every frame report
  `animation.match_forward` once per build (fix with `Face_Rest`; intentional 2.5D side-walks
  stay quiet). Old databases free when successors build.
- **Per tick:** `match_goal` feeds mode, velocity, desired velocity, accel/braking, facing, wall
  normal and `time_to_land`. Bodyless `core.Motion` entities use `motion_goal`; `animation_physics`
  feeds `Character` entities automatically (model faces `-Z`), using support-relative velocity when
  walking/crouching, fluid-relative when swimming, takeoff support velocity across a jump until
  landing (`Match_Goal.reference` records frame velocity for rollback), and world velocity on
  un-jumped falls. Optional `lag`/`lag_half_life` spring offsets root (never into walls; closes
  only while moving `<= MATCH_LAG_CLOSE * clip_speed`).
- **Search & transitions:** every `interval`, picks lowest-cost row scaled within
  `min_rate`..`max_rate` if beating active cost by `bias` past `hold`, skipping `reselect` window
  (or full loop with `keep_loop_phase`). `spans`: `Exclude` forbids search and forces immediate
  re-search, `Block` forbids search while continuing, `Keep` holds against unforced searches
  (invalid/full spans -> `animation.match_span`). `stationary_speed` separates idle vs travel;
  entering a mode searches `entry` starts first. Transitions blend via inertialization (`blend` s).
- **Library swap & whole-body actions:** swapping `Animation.library` preserves lag/mode, keeps
  playing previous clips while compressing, and searches first with `skip_extras`. Pre-listed
  `.character` `libraries` prebuild databases (`match_prebuild`; `no_mirror` keeps handedness).
  Whole-body `play` overrides base and returns inertially ([actions][actions-life]).

### Landing

Clips with `landing_marker` (`Animation_Match.landing_modes`) match `time_to_land`
(`animation_physics` queries `character_landing`) by restricting search to rows landing within
`landing_rates` and adjusting rate each tick. Passing the marker in air resumes normal matching;
changing mode past the marker lets the tail finish.

## Additive spaces

1D/2D aim offsets or additive poses named by a layer's `space` (missing ->
`animation.layer_space`). Axes normalize to finite ranges (`blend_space_prepare`, exterior points
project to hull edge), driven by `set` parameters matching axis names; clips loop without firing
markers. Buffers reserve on bind/reload, copy per world, and keep previous output on OOM.

## What replaces the state machine

| Legacy concept | Mirai equivalent |
| --- | --- |
| Locomotion transitions | Optional chooser, then clip or mode search (`entry` for jump/land) |
| Whole-body / upper-body states | `play` action without layer / in a stack layer |
| Locomotion blend space | `Match_Source` clips + `Match_Sample` blends |
| Aim offset / breathing / mood blend | Additive layer (`space` or clip) + `set` parameter |
| Animation graph / triggers / wait | Layer stack / `play` + `Animation_Events` (`Ended`) |
| Props (door, lever) | `play_clip` + `Animation_Events` |
| Game/AI state logic | Game tables/steps; AI in `std/ai` |

Small clip sets work with `skeleton.body.detect` + `animation.character.setup` (pass explicit
`speeds` for sliding walks). Drive speed via `Walk.max_speed`, swap variants via
`Animation.library`, and align traversals with `body_move` +
[warping](animation-actions.md#warping).

## Playback, outputs and order

- Direct `.anim` with empty `clip` plays clip 0 (`ANIMATION_DEFAULT`). `library` overrides clips
  of a `.character` by name (`Missing_Clip` if absent); ignored on direct `.anim`.
- **Edit vs Play:** copying Edit drops its animation requests; starting on the same world clears
  preview clocks, matching history, actions, solver state and aged events at the first playing step
  while preserving newly sent requests/events and saved progress (paused Play / restored snapshots
  keep simulation state). Ready skeletons bind before program resolution so tick 0 can match.
- **Procedural pose ops:** a fixed `react` step ordered `after="animation_constraints"
  before="animation_place"` can call `rig_pose_ops` with the rig's bone revision for ordered
  local/rig-space additive/override/aim edits (descendants/sockets follow; add `Pose_Read` to pose
  every tick).
- **Multiple sources:** any match source, space sample, layer or action can specify `animation`
  (extra sources use `source_clip_name`; collisions -> `Invalid_Asset`; `Source_Assets` shares
  merged libraries across worlds).
- **Storages & copies:** `Playback` holds clocks, fades, dense poses, curves, root deltas and
  `Track_Map` (blending by bone, never name); `Playing.stack` allocates only when an entity layers
  beyond its base clip. `playback_copy` copies simulation state only (each copy reuses its own
  `work`/`scratch` and drops inspection `Playback.searches`). String names hash once at bind.
  Shared caches live on host (`Character_Assets`, `Skeleton_Assets`, `Skin_Runtime`); GPU deformed
  meshes live per-world in `Skin_Instances`.
- **Fixed-step order:** `animation_prepare` (`apply`) -> physics `simulate` -> `animation_sample` +
  `animation_fields` (`simulate`) -> [window: `rig_local_pose`] -> `animation_constraints` (`react`:
  root removal, warping, grounding, IK/Look, rigs, limits) -> [window: `rig_world_set`,
  [Ragdoll][ragdoll], `rig_pose_ops`] -> `animation_place` (attachments, `Rig_Poses`, sockets,
  followers) -> camera bones and viewmodel eyes -> hit zones and cues. Cinematics also read
  the placed pose.
- **Pose lifetime:** `Playback` keeps only `Local`, `Sampled`, `Previous` for rollback
  (`animation_poses_sync` rebuilds bones/sockets in `begin` after restore). World poses/sockets
  live in `life="world_host"` `Rig_Poses` (derived each tick, never copied/saved; read via
  `world_slice`, `bone_world`, `socket_world`).
- **Root motion:** `None`, `Extract`, or `In_Place` (`Pose_Lock` per fading clip; blended clips
  must match root bone/channels -> `Incompatible_Root`; seeks emit zero delta; inertialization
  corrects delta). `Animation_Events` filters markers by `Dominant`, `Weighted`
  (`event_threshold`), or `Always`.
- **GPU skinning:** `animation_skin` interpolates the last two finished poses (initializing both on
  first pose), shares the base mesh while `palette_at_bind` (allocating deformed copy + BLAS only
  once posed/morphed; large uploads stream [over frames][geom-frames]), applies `Skin_Part`
  collapse and `@field/Material_Live` values. Attachments and camera bone drivers use the same
  interpolated pose for rendering while keeping fixed-step transforms for gameplay.

## Timelines and field tracks

Non-skeletal clips (doors, lifts, dimming lights,
[cinematics](../../mirai-gameplay/references/cinematics.md)) bind each track by target text
(`bind`, `anim.odin`):

- Empty target = owning entity; name = child `Name` or `Animation_Target.path`; external entity =
  `Animation_Target.animation` pointing to the animated entity (remapped across scenes/prefabs/
  saves; long paths store text in `Animation_Path`).
- **Fields (`@field/<Component>.<field>`):** Float tracks write numbers (rounded/clamped ints),
  bools or bit-set members (`>= 0.5`); Vector tracks write `[2..4]f32`. Bound once per binding in
  `animation_fields` (after `animation_sample`; invalid target/type -> `animation.field_*`).
  Tag components (`@field/<Component>`, e.g. `Magazine/@field/Hidden`) add at `>= 0.5` and remove
  below (components with fields -> `animation.field_type`).
- **Write rules:** transform tracks are local and write after fields (never writing entities whose
  `Transform` another component owns — instead queueing `core.Places`, which teleports physics
  bodies; moving platforms use `phys.move_kinematic`). Clips write only while moving/seeking/
  fading/starting and skip unchanged values; paused/stopped/ended clips leave entities untouched.
- **Commands:** `play_clip` and `animation_command` (`Animation_Requests`) own Play playback
  (`Seek` skips past markers; `Animation_Progress` saves base clip/clock). Slot clips play in the
  layer stack (`group = 1 + slot`); named actions preempt raw clips (`Interrupted`), while raw
  clips cannot preempt active actions (`animation.clip_layer_busy`). `next_clip` chains on the
  tick after natural completion per slot.

### Material values of a rig

`@field/Material_Live.<value>` (slot 0), `<slot>.<value>`, or `*.<value>` (optional mesh name
prefix) is written in the render phase by `animation_skin` onto `Material_Live` of the rig's meshes
(and pose-sharers) — never by fixed steps, servers or rollbacks. Stopping or zero-weighting a curve
clears the override. Out-of-range slots report `animation.material_field`; overflow reports
`animation.material_values`. Modular heads read their leader's curve first (`rig_curve`).

## Morph targets

Meshes with morph tables deform per entity via `Morph_Weights` (or mesh/animation weights alone):

- **Layer order:** (1) `Morph_Target.weight` -> (2) entity `Default` -> (3) Float curve
  `"<path>/@morph/<target>"` (or bare `<target>` for face captures) -> (4) entity `Override` or
  `Additive`. `source` defaults to follower rig, `Pose_Source` rig, or nearest animated ancestor
  (modular heads read own curves first, then leader's); without `path` or `Animation_Target`,
  targets match the first `/@morph/<target>` curve. Unknown target -> `Unknown_Target` (others
  apply); duplicate/non-finite/bad mode -> `Invalid_Weights` (none apply).
- **Runtime & GPU:** `animation_morph` (after `animation_advance`) tracks current/previous weights
  in `Morph_Playback`, skips unchanged static entities (`Morph_Playing.changed`), and never
  allocates in stable ticks. `animation_skin` interpolates the last two ticks and uploads only
  changed weights; GPU applies morph deltas across all LOD levels before skinning (unskinned morph
  meshes use a 1-joint pose). Edit via `animation.morph.set`, inspect via `animation.inspect`
  (`Morphs`), bake via `animation.pose.bake`.

## Retarget

A rig playing clips authored for another `.skeleton` plays a compressed retargeted `.anim` built
once per `(anim, skeleton)` — never per tick (`asset.animation_retarget`):

- Clips whose moved bones match the rig's paths, parents and rest poses bind directly (`direct`).
- Otherwise `lib.retarget_map` pairs bones by name/path, then `Body_Map` part and spine fraction,
  applying `retarget_crotch_pose` when both bodies have pelvis, hips and feet, preserving curves/
  markers and turning off root flags if the root bone has no pair.
- **Cooked vs dev:** cook writes `<anim>.<skeleton id>.anim` (`asset.animation_retarget_id`) for
  scene/prefab pairs plus `cook.mirai` `retargets`. Uncooked pairs build asynchronously via
  `host.content_animation_retarget` into `animation_cache` (shared across rigs/worlds; rig waits
  in rest pose; bounded by `CONTENT_RETARGET_BUDGET` 64 MB, evicting idle entries ->
  `animation.retarget_budget` or `animation.retarget_skeleton` on failure — never playing
  unretargeted). Rebuilds on source/skeleton stamp change; snapshots rebind by generation.
- Runtime-generated poses (ragdoll, IK) do not retarget across proportions (`Pose_Source` follows
  shared names only). Offline editable bake: `animation.retarget.bake`
  ([bake](animation-rigs.md#bake)).

## Mirroring

`Animation.mirror` reflects the full pose and root delta after layers/actions (requires
`.skeleton`, else `animation.mirror`), pairing sides via [`mirror_name`][mirror-fn] on load and
deducing lateral plane on bind (zero tick allocs). Warping uses reflected root motion; markers and
curves keep original names.

## Problems

Runtime failures report `animation.*` codes in
[`core.Problems`](../../mirai-core/references/core.md#problems) (`engine.diagnostics`,
`animation.inspect`, `animation.preview`):

- **Assets:** `animation.asset`, `program_asset`, `skeleton`, `skin_mesh`.
- **Binding/data:** `clip`, `layer_clip`, `layer_bone`, `pose_bone`, `attachment_socket`, `attach`,
  `attach_socket`, `parameter`, `match_clip`, `layer_space`, `match_database`, `match_memory`,
  `match_blend`, `match_mirror`, `match_span`, `match_extra`, `match_forward`, `rig_*`,
  `constraint_*`, `grounding_*`, `retarget_*`, `motion_*`, `morph_*`, `action_*`, `modifier_*`,
  `match_goal`, `field_*`, `clip_layer_busy`.
- **Follow/curves/limits:** `follow_rig`, `follow_bones`, `follow_pose`, `curve_pose_bone`,
  `curve_pose_value`, `material_field`, `material_values`, `final_pose_binding`,
  `final_pose_bone`, `mirror`, `markers_lost`, `events_lost`, `animation.memory` (keeps last pose
  and retries). `Playback.stats.skipped` counts skipped `Transform` writes (not an error).

[body]: ../../mirai-std/references/anim-body.md#body-map-bodyodin
[spatial]: animation-rigs.md#spatial-targets
[rig-req]: animation-rigs.md#requests-and-diagnostics
[actions-life]: animation-actions.md#requests-and-lifecycle
[ragdoll]: ../../mirai-plugins/references/ragdoll.md
[geom-frames]: ../../mirai-rendering/references/scene.md#geometry-over-several-frames
[mirror-fn]: ../../mirai-std/references/anim.md#mirroring-mirrorodin
