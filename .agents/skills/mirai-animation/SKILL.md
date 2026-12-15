---
name: mirai-animation
description: Mirai animation - the `animation` plugin (`plugins/animation/runtime` and
  `plugins/animation/editor`) and `animation_physics`, covering `.anim` clips (markers/spans),
  skeletons, skinning, `.character` sets (motion matching with `match_goal`, declarative chooser
  rows, inertialization, layers, actions `play`/`stop`/`set`/`look`, additive aim-offset spaces,
  warping, IK, look, grounding, rigs), root motion, retargeting, mirroring, morph targets, budget,
  prop/field timelines, hit zones, authoring by intent/API, and template auto-rigging. Use when
  animating characters or objects, building locomotion or actions, porting character/weapon motion
  and events from another engine, looking for a locomotion state machine, animation graph, or
  locomotion blend space (none exist; additive aim-offset blend spaces exist in `std/anim` and
  `.character`), touching those packages/assets, or diagnosing a pose, skinning, or clip.
---

# Mirai animation

`animation` is an optional plugin (runtime and editor) over `std/anim`. The runtime evaluates poses
in the game loop; the editor edits assets through the API with names and undo history, and previews
run the same runtime on a world copy. With physics, `animation_physics` feeds `Character`
locomotion automatically.

## Map

- Core runtime, `.character` sets, motion matching, chooser, landing, additive spaces, FSM
  replacements, retarget, mirroring, timelines, morphs & problems:
  [components](references/animation.md#components-and-shared-data),
  [locomotion](references/animation.md#locomotion-by-motion-matching),
  [timelines & morphs](references/animation.md#timelines-and-field-tracks),
  [retarget](references/animation.md#retarget),
  [problems](references/animation.md#problems).
- Layer stack, actions (`play`/`stop`/`set`/`look`), span suppression, overlays, root motion &
  warping: [layers](references/animation-actions.md#the-layer-stack),
  [actions](references/animation-actions.md#requests-and-lifecycle),
  [warping](references/animation-actions.md#warping).
- Rigs, spatial targets, poles, Multi IK, Spline IK, bone dynamics, twist, correctives, curve
  poses & retarget bake: [operations](references/animation-rigs.md#operations),
  [curve poses](references/animation-rigs.md#curve-poses),
  [bake](references/animation-rigs.md#bake).
- Foot grounding (clip adaptation & procedural gait):
  [configuration](references/animation-grounding.md#configuration),
  [clip adaptation](references/animation-grounding.md#clip-adaptation),
  [gait](references/animation-grounding.md#gait-without-clips).
- Distance LOD, `Animation_Budget`, parallel skinning/sampling & profiling:
  [LOD](references/animation-budget.md#level-of-detail-by-distance),
  [budget & jobs](references/animation-budget.md#animation_budget).
- Authoring by intent & API, skeleton body, clip verbs, Tracks tool & inspection:
  [authoring](references/animation-authoring.md#intent-first),
  [Tracks tool](references/animation-authoring.md#tracks-tool),
  [API methods](references/animation-api.md#animation-api-methods).
- Auto-rigging unrigged characters/animals with template rigs + Mesh2Motion:
  [auto-rig](references/animation-autorig.md#workflow).
- Neighboring skills: [std/anim math & storage](../mirai-std/SKILL.md),
  [physics & `Character`](../mirai-physics/SKILL.md),
  [debugging cheatsheet](../mirai-agent-api/SKILL.md#debugging-and-verification-cheatsheet),
  [audio cues](../../../docs/game/audio/cues.md),
  [animation gallery](../mirai-gameplay/references/animation-gallery.md#animation-gallery),
  [imports](../mirai-imports/SKILL.md),
  [previews](../mirai-plugins/references/previews.md#animation-document),
  [own pace](../mirai-core/references/core.md#core-storages).

## Workflow

1. **Locate the layer:** pure math in `std/anim`; components, storages and loop steps in
   `plugins/animation/runtime`; physics bridge in `plugins/animation_physics`; authoring/API/preview
   in `plugins/animation/editor`.
2. **Author a `.character` by intent:** detect/override the body (`skeleton.body.detect`/`set`),
   build one `.character` set over its `.anim` (`animation.character.setup`), edit/fix clips with
   `animation.analyze` + `animation.clip.edit`, and refine with `animation.chooser.set` /
   `action.set` / `space.set` / `motion.set` / `modifier.set`. Idle + walk is enough (rate range +
   stride warp bridge speeds); jumps/lands are `entry` clips of a mode, never FSM states
   ([what replaces the FSM](references/animation.md#what-replaces-the-state-machine)).
3. **Drive at runtime:** `animation_physics` feeds `Character` locomotion (and `mantle` warp)
   automatically; bodyless `core.Motion` uses `motion_goal`; custom movers call `match_goal`. Game
   code triggers actions, aim offsets and look-at via `play`, `stop`, `set`, `look` in
   `Animation_Requests` and reads `Animation_Events` (keep the `play` serial to stop that
   occurrence). Name clip spans on `.anim` for sections, windows, warps and `span_suppressions`.
4. **Porting from another engine:** carry notifies via glTF `extras.markers` (use
   `Animation.event_policy = .Dominant` for blended clips), import extra clip files against the
   existing `skeleton`, keep root + named warp spans (e.g. `mantle`) for traversal, and bake
   clip-only graph logic into `.anim` while mapping gameplay-driven logic to `.character` layers or
   actions. Note any runtime-derived constants beside chosen game values.
5. **Verify visually & numerically:** use `animation.capture` only for quick isolated clip checks;
   verify live locomotion/grounding/skinning in Play with `capture` filmstrips
   (`debug: ["skeleton","match","bounds","collision","trajectory"]`), `animation.inspect`,
   `animation.history` and `render.inspect_entity`. Version asset/schema changes and regenerate
   `demo/tools/content`.

## Invariants

- **No locomotion state machine, animation graph, or locomotion blend space** (additive aim-offset
  blend spaces DO exist in `std/anim` and `.character`). Physics owns mode and velocity; animation
  reads `match_goal` each tick without keeping a copy.
- **One locomotion goal:** optional chooser selects a database or clip (highest priority, then
  first row; unmatched falls back to default search). Inspect via `animation.asset.inspect`
  sections `Locomotion`, `Chooser`, `Actions`, `Rig`.
- **Two authored kinds:** `.anim` clips and one shared `.character` set per body. Limbs/pelvis live
  in `.skeleton` body (tables name bones only to override); all timed spans (sections, windows,
  warps, match rules) are duration markers on `.anim` referenced by name.
- **One stack, one play, one queue:** layers, whole-body/layered `play` actions, `stop`, `set`,
  `look`, modifiers and warp targets all flow through `Animation_Requests`; events arrive in
  `Animation_Events`. Root motion is a channel of the stack (`body_move` actions share it to
  physics; all root layers move the base root bone).
- **Replication & saves:** owning end records `play`/`stop`/sections in `Animation_Played` so
  replicas play at the right tick offset. Saves store active actions and serials in
  `Action_Progress` (seeding the serial counter before new plays, ignoring stale stops, and
  resuming open windows without repeating starts/markers). `Animation` fields set initial
  clip/clock; Play commands own runtime changes and retain requests while sources load.
- **Zero stable-frame allocations:** buffers reserve at load/bind and release on retire; match
  databases build at load within memory cap. Changes across stack slots and matching jumps blend
  via inertialization (only the new clip evaluates); only parameter-driven layer weights fade.
- **Registry & compression:** runtime, editor and previews read assets through the registry
  (`host.assets_file`/`registry_read`), never disk paths, seeing unflushed undo steps. Project
  `.anim` stores exact keys; runtime plays ACL-compressed streams cached in background jobs (scene
  loads/Play wait for referenced `.anim`; late-swapped libraries keep playing previous clips while
  compressing).
- **Deterministic LOD & GPU skinning:** fixed-tick LOD depends only on distance to
  `Simulation_Sources` (never views); clocks, events, root motion and gameplay-read rigs always run
  in full. Skinning and morphs run together on GPU.
- **Pose sharing & retargeting:** `Pose_Source` shares finished poses (same skeleton) or follows by
  bone name (different skeleton, e.g. modular head). Different-proportion rigs retarget `.anim`
  once on load/cook (shared per library+skeleton; never per-tick). Contacts are IK/grounding; faces
  use `Curve_Pose` + morphs + `@field/Material_Live`.
- **Pruned/unified surfaces (do not reintroduce):** multi-bone chains use `Multi_IK` (no
  `Chain_IK`); command clips use the layer stack; material curves use `@field/Material_Live` (no
  `Curve_Material`); retargeting lives in `Source_Assets` (no `Chain_Retarget` or
  `Pose_Source.stage`); no `Distance_Key` or `Curve_Drive`.
- **Problems, not counters:** runtime failures call `core.report` with `animation.*` codes and
  actionable fixes.

## Verification

| Area | Focal command |
| --- | --- |
| Types | `mirai check plugins/animation/runtime plugins/animation/editor plugins/animation_physics/runtime -collection:plugins=plugins` |
| Runtime CPU | `mirai test plugins/animation/runtime [file_test.odin] --no-gpu` (`character_test`, `matching_test`, `actions_test`, `motion_warp_test`, `rig_shapes_test`, `dynamics_test`, `lod_test`, `budget_test`, `retarget_test`, `follow_test`, `runtime_test`, `skeleton_test`, `source_content_test`) |
| Physics bridge & grounding | `mirai test plugins/animation_physics/runtime --no-gpu` and `mirai test demo/game grounding_physics_test.odin --no-gpu` |
| Editor & API | `mirai test plugins/animation/editor --no-gpu -collection:plugins=plugins` + `mirai rpc describe animation.` on built demo editor |
| Offline asset bindings | `mirai asset verify <project>` (checks `.character` clip existence and `.anim`/`.skeleton` bone bindings offline) |
| Auto-rig | `mirai test cook/rig` and `mirai test cook/import/gltf --no-gpu` |
| GPU skinning & morphs | `mirai test plugins/animation/runtime skin_test.odin` and `mirai test render` with validation |
| Visual / live locomotion | Play `capture` filmstrip (`debug: ["skeleton","match","bounds","collision","trajectory"]`) + `render.inspect_entity` (`skinned`, `skin_updated`) + `animation.inspect` (`Match`/`Pose`) |
