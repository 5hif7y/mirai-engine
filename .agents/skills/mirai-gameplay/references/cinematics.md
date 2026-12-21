# Cinematics

The `cinematics` plugin (`plugins/cinematics/runtime`, depends on `animation`) stages a clip
timeline ([timelines](../../mirai-animation/references/animation.md#timelines-and-field-tracks))
for players. The
timeline is an `Animation` clip whose tracks move cameras/actors and write fields (e.g.
`<camera>/@field/Camera.fov`), controlled via `anim.animation_command`, with markers arriving in
`anim.Animation_Events`. `cinematic_advance` (`fixed`, `react`) reads `Playback` written by
`animation_advance` (in Edit it only drives actors to the playhead); `cinematic_follow` syncs
client clips to the server while `Time.playing`.

## Components

- `Cinematic`: authors the target seat and `block_mask` on the timeline entity (must also have
  `Animation`, else problem `cinematics.animation`).
- `Cinematic_State`: derived playback status and server sync anchor; recreated from playback on
  save load.
- External actors/cameras driven by the timeline carry `anim.Animation_Target` naming it (`Entity`
  references remap across scenes, prefabs and saves).

## Playback

- Auto-starts when `Animation.playing` is set; repeats with `Animation.loop`; duration equals the
  last key or marker.
- `Play` starts from 0; `Seek` moves without firing past markers; `Stop` returns to 0 and releases
  the camera override.
- A clip that stops writing leaves actors where they stand so gameplay regains control.

## Shots and actions

Markers whose target names an entity bind like tracks (`anim.animation_markers`,
`anim.animation_bound`); missing/dead targets emit `cinematics.marker_target` and are skipped.

- **Shot** (marker on a `render.Camera` entity): `cinematic_shot` picks the latest marker at or
  before playhead time. While playing/paused with an active shot and live seat, the timeline owns
  a [camera override](control.md#cameras) blended over the marker's duration and (if `block_mask`
  set) an input block on the seat. Both release on stop, completion, or no active shot.
- **Action** (marker on another entity): drives the named action via
  [`anim.play_at`](../../mirai-animation/references/animation-actions.md#requests-and-lifecycle)
  at `clip_time - marker_time` over its span (or to clip end for a point marker): holds while
  paused, scrubs accurately, stops on span exit, and does not restart if it ended early unless
  sought.
- `Cameras` and `Seats` are derived: save loads re-request overrides/blocks, but actions do not
  auto-resume after load.

## Events

All markers (including shots and actions) emit through `anim.Animation_Events` with the timeline as
`entity`. Pass `core.Time` to sinks so rollbacks (`time.resimulating`) do not double-trigger
presentation side effects ([Time](../../mirai-core/references/core.md#core-storages)).

## Networking

- `Animation` is local on every end; `cinematics` does not import networking.
- The owning end (`core.owned`) writes `Cinematic_State` only when the playback anchor (tick, time,
  rate) changes; clients seek their local clip to match the anchor.
- Timeline entities need `Replicate` + stable `Id` with matching clip/actors in the loaded scene or
  prefab.

## Editor and API

`plugins/cinematics/editor` provides the Cinematics tool and `cinematics.*` RPC methods (schemas
via `mirai rpc describe cinematics.*`). It reuses runtime `cinematic_shot` and `engine/camera`
`pose_mix`.

- The tool wraps the
  [Tracks tool](../../mirai-animation/references/animation-authoring.md#tracks-tool) for the active
  timeline with shot/action/actor creation and a Shot view toggle. Each viewport keeps its own
  orbit while showing a blended shot. It restores that orbit on exit or when the head has no
  shot. Like a winning runtime override, a valid preview marks the view as cinematic for
  [subsurface diffusion](../../mirai-rendering/references/materials.md#subsurface).
- Keys and markers belong to the clip (`animation.key.*`, `animation.track.set`,
  `animation.marker.set`); `cinematics.control` scrubs the Tracks tool in Edit or queues
  `anim.animation_command` in Play.
- Create timelines with the `cinematic` recipe (`scene.write` preset); actors are plain
  `Animation_Target` components.
