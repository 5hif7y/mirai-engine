# Animation authoring by code and API

All authoring goes through `animation.*` and `skeleton.*` JSON-RPC/MCP methods. Query schemas via
`mirai rpc describe animation.` / `skeleton.`; method tiers and common errors live in
[animation-api.md](animation-api.md).

## Intent first

Declare intent first; drop to keys and tables only for fine tuning:

1. `skeleton.body.detect` (override exceptions with `skeleton.body.set`).
2. `animation.character.setup` to generate `.character` (locomotion, look-at, feet, hands,
   gestures).
3. `animation.request` for runtime intents (`locomote`, `look`, `reach`, `gesture`) and modifier
   controls.
4. `animation.analyze` (clip quality metrics + suggested verb fixes) and `animation.clip.edit`.
5. Isolated `animation.preview`/`animation.capture` for quick clip checks; Play `capture`
   filmstrips (`debug`) + `animation.inspect` + `animation.history` for live physics/locomotion.

## Files and history

- Every `create`, `set`, `patch`, bake and edit supports `dry_run:true` to validate without
  writing.
- `path` is asset-relative: `create` rejects existing files; `set` replaces preserving asset id
  (`replaced:true`, last writer wins). Responses serialize before writing; oversized responses
  abort without writing.
- Each call is one undo step attributed to the AI turn (flushed at step end); runtime and preview
  read through the registry so Play sees unflushed edits. Play/Simulate requests are transient.
- Validation failures include `data.{path,code,expected,actual,fix}`. Unknown fields, capacity
  overflows and non-finite values reject before the handler; unknown enums list valid members.

## Skeleton body

- `skeleton.body.detect` persists body parts and up axis in `.skeleton` (returning confidence,
  missing parts and `fix`). Import auto-detects; without a stored body, `clip.edit`, `analyze`,
  `character.setup` and `ragdoll.setup` detect transiently in memory.
- `skeleton.body.set` marks parts `manual` so they survive re-detection and reimport. Rigs face
  `-Z` (override non-turned imports via `asset.import {front}`). Unknown bones suggest close names.

## Clips: verbs and metrics

- `animation.analyze` measures travel, contacts, sliding, penetration, jerk, seam and joint limits,
  returning ready-to-apply `fixes` verbs
  ([metrics](../../mirai-std/references/anim-body.md#metrics-metricsodin)).
- `animation.clip.edit` applies verbs in order, resampling to `rate` while preserving curves, root
  and shifted markers (`loop:"Auto"` checks seam). Empty `edits` copies a clip as-is into `path`
  (new or same-skeleton `.anim`, else `Other_Skeleton`; `replace:true` overwrites same name).

## Character

`animation.character.setup` builds a `.character` from a rig's skeleton body and clip library (or
standalone `skeleton` + `library`):

- Classifies clips by name tokens (`idle`/`stand`/`walk`/`jog`/`run`/`sprint` -> walk; `start`/
  `stop`/`turn`/`pivot` non-looping; `fall`/`air` -> fall; `jump`/`takeoff` -> fall entry; `land`
  -> walk entry; `swim`, `fly`/`hover`; other in-place clips -> gestures). Mode ids come from
  `Locomotion_Mode` (requires physics, else `Missing_Plugin`).
- Exceeding `.character` capacity fails with `Capacity` + `fix` (never drops clips silently; narrow
  with `clips`). `speeds` overrides measured foot-travel speeds; `blends` adds phase-locked
  looping blends replacing individual entries; `biases`, `extras` and `libraries` (`no_mirror`)
  configure matching.
- Stored skeleton body emits portable `@part`/`@region` names; transient detection writes raw bone
  names. Existing `.character` requires `replace:true` (preserves id). Capabilities (`locomotion`,
  `look`, `hands`, `feet`, `gestures`) report `Ready`/`Partial`/`Missing` + `fix`.
- Shared calibration lives in `plugins/animation/runtime/calibrate.odin`: content tools and games
  call `anim.character_calibrate` + `content.document_write(..., anim.character_document)` (name
  classification only; explicit gestures).

## Clips and timeline

- `animation.clip.create`/`set` manage clip headers/root; `track.set`, `key.set` (bypasses
  `track.set` capacity), `marker.set` (timed spans via `duration`; cinematic targets via `target`),
  and `key.capture` (keys transform + `@field` values in one step) edit timelines. Rotations are
  finite non-zero XYZW quaternions.

### Tracks tool

`plugins/animation/editor/tracks.odin` (`editor.tool` `tracks`; `animation.request {seek}` scrubs
in Edit) holds only view state; every gesture invokes `animation.*` methods as one undo step.
Releasing the transform gizmo on a keyed entity auto-keys via `animation.key.capture` inside the
move's undo step. Cinematics embeds it via `tracks_open`/`tracks_rows`.

## Inspection

- `animation.inspect` reads `Rig`, `Match`, `Modifiers`, `Actions`, `Motion`, `Morphs`, `Pose`,
  plus `diagnostics` (pass hex entity handle for spawned Play entities; unsupported parts return
  `{available:false, code, reason}`; broken sets return `Program_Error`).
- In paused Play, Details > Animation, `animation.inspect` (`Match`), preview and history read the
  same decision: `requested.mode`/`desired` update every tick; `clip`/`mode` describe the base
  under any whole-body action (`forced`). `outcome` distinguishes `Selected`, `Continued`,
  `No_Alternative`, `Missing_Mode`, `No_Candidate`; `search.candidates` lists per-feature costs and
  rejections.
- `Pose` returns `Finished` or `Sampled` world/local transforms for paths, unique names, `@part`
  or sockets. `animation.history` replays Play history without mutating live state.

## Skeletons, sockets and profiles

- Skin weights live in `.mesh`; `skeleton.*` edits `.skeleton` hierarchy, sockets (`Bone_Attachment`
  on equipped entities) and body only. `skeleton.create` requires parents before children;
  `skeleton.bone.add` appends preserving mesh indices (optional `clips` rebinds leaf track paths);
  removing/reparenting requires a new skeleton.
- `animation.modifier.set` edits `.character` modifier tables by key; `modifier.poses` extracts
  facial `curve_poses` from a multi-pose clip; `space.set`/`space.sample` author/evaluate additive
  spaces; `retarget.bake` bakes a retargeted `.anim` between skeletons.

## Per-instance control and preview

- `animation.play` assigns `Animation` asset/clip (`Missing_Clip` if absent). `animation.request`
  (same schema as `animation.preview`) drives `stop`/`seek`, layer/axis parameters, `actions`,
  modifier `goals`/`controls`, warp targets and intents (in Edit only `stop` runs; others point to
  `animation.preview`).
- Modifier controls scale weights independently of targets (`enabled:false` fades out); goals name
  operations listed by `animation.inspect {parts:["Modifiers"]}` (ambiguous names fail).
- `animation.preview` clones the world and runs ticks without touching documents or Play;
  `animation.capture` renders that **isolated preview without physics or world collision**
  ([previews](../../mirai-plugins/references/previews.md#animation-capture)).
- `animation.pose.bake` bakes `start..end` on a preview copy (including curves, morphs
  `<path>/@morph/<target>` and markers).
