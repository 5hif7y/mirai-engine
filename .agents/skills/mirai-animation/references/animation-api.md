# Animation API methods

`animation.*` and `skeleton.*` live in `plugins/animation/editor` (`animation.capture` in
`previews`). Query exact method lists and parameter schemas with `mirai rpc describe animation.`
and `mirai rpc describe skeleton.`. Authoring workflow:
[animation-authoring.md](animation-authoring.md); general API rules:
[methods.md](../../mirai-agent-api/references/methods.md).

- **Intent layer:** `skeleton.body.detect/set`, `animation.character.setup`, `animation.request`,
  `animation.clip.edit`, `animation.analyze`.
- **Inspection & capture:** `animation.inspect` (`Match`/`Pose`/`Actions`/`Modifiers`/`Motion`/
  `Morphs`/`Rig`), `animation.history`, `animation.asset.inspect`, isolated `animation.preview`/
  `animation.capture`, and real-Play `capture` filmstrips (`debug`).
- **Low-level authoring:** `animation.clip.*`, `track.set`, `key.set`, `key.capture`, `marker.set`,
  `skeleton.*`, `chooser.set`, `action.set`, `space.set`, `motion.set`, `modifier.set`,
  `morph.set`, `pose.bake`, `retarget.bake`.

## Character views

`animation.asset.inspect` (Edit) pages one `.character` asset by `section` (`offset`/`limit`):

| Section | Returned alongside asset ID, path and animation |
| --- | --- |
| `Locomotion` | Match settings, clips, spans, libraries, databases, warp settings and windows |
| `Chooser` | Ordered chooser rows and total |
| `Actions` | Layers, actions, sections, span suppressions, spaces and cues |
| `Rig` | Modifier counts and requested `table` |
| `Default` | All sections above |

`animation.chooser.set` replaces only the chooser (`dry_run:true` validates without writing; empty
`rows` clears it; registered mode names; explicit `library` overrides `Animation.library`). See
[chooser filters](animation.md#locomotion-by-motion-matching) and
[span suppression](animation-actions.md#suppression-and-overlay-slots).

A row can combine four filters. This example requires stance 2, a ledge height from 1 to 1.8
inclusive, a depth of at most 0.6 and a distance of at least 2.

```json
{"filters":[
  {"name":"stance","min":2,"max":2},
  {"name":"ledge","min":1,"max":1.8},
  {"name":"depth","min_open":true,"max":0.6},
  {"name":"distance","min":2,"max_open":true}
]}
```

Set values in Play via `animation.request`, e.g. `"parameters":[{"name":"distance","value":3}]`.
Inspect the authored ranges in `animation.asset.inspect` (`Chooser`) and which rows matched in
`animation.inspect` (`Match`).

## Common errors

- Requesting parameters, targets, actions or intents in Edit -> needs Play/Simulate (`fix` points
  to `animation.preview`).
- Using `animation.capture` to debug physics/grounding -> isolated preview with no physics/world;
  use Play `capture` filmstrips (`debug`) instead.
- Expecting immediate disk writes -> assets flush at undo-step end (registry sees unflushed edits).
- Passing numeric indices/slots/counts -> API uses names and derives counts from lists.
- Expecting `locomote` to move the body -> physics/game controller moves it.
- Looking for locomotion FSMs/graphs/blend spaces -> use `.character` motion matching, layers and
  actions ([what replaces the FSM](animation.md#what-replaces-the-state-machine)).
- Playing a match clip via `actions` -> declare an action entry via `animation.action.set` first.
- Putting section/window seconds in `.character` -> author timed markers (`animation.marker.set`
  with `duration`) on `.anim` and reference by name.
- Exceeding `animation.track.set` capacity -> use `animation.key.set` per key.
- `Capacity` in `animation.character.setup` -> pass `clips` subset; test with `dry_run:true`.
- Copying clips between same-skeleton `.anim` libraries -> call `animation.clip.edit` with empty
  `edits` and target `path` instead of reimporting.
