# Animation API methods

`animation.*` and `skeleton.*` live in `plugins/animation/editor`; schemas with
`mirai rpc describe animation.` and `skeleton.`. Workflow: [authoring](animation-authoring.md);
general rules: [methods](../../mirai-agent-api/references/methods.md).

- **By intent (start here):** `skeleton.body.detect`, `animation.character.setup`,
  `animation.request`, `animation.clip.edit`, `animation.analyze`.
- **To look:** `animation.inspect`, `animation.history`, `animation.asset.inspect`, the isolated
  `animation.preview` and `animation.capture`, and a `capture` of Play.
- **To fine tune:** the `.set` methods of clips, tracks, keys, markers, chooser, actions, spaces,
  warps, modifiers and morphs.

## Character views

`animation.asset.inspect` pages one `.character` by `section`: `Locomotion`, `Chooser`, `Actions`,
`Rig`, or all of them without one. `animation.chooser.set` replaces the rows of the chooser, and an
empty list clears it ([rows and an example](../../../../docs/game/animation/chooser.md)). Parameters
are set in Play with `animation.request` (`"parameters":[{"name":"distance","value":3}]`); part
`Match` of `animation.inspect` says why each row won or failed.

## Common errors

- Parameters, targets, actions and intents need Play or Simulate; in Edit use `animation.preview`.
- `animation.capture` has no physics and no world: grounding and collisions are seen only in a
  `capture` of Play with `debug`.
- Files are written when the undo step ends; the registry already sees the edit.
- `locomote` does not move the body: physics or the controller does.
- A clip of matching is not an action: declare one with `animation.action.set`.
- `Capacity` in `character.setup`: pass the `clips` you want.
- To copy clips between libraries of one skeleton, `animation.clip.edit` with empty `edits` and
  another `path`.
