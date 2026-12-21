# std/anim: body, metrics and clip editing

What a skeleton means, how good a clip is and how to edit it whole. Format:
[`.skeleton`](../../mirai-assets/references/kinds.md#skeleton).

## Body map (`body.odin`)

`body_detect` knows the common naming styles and gives a confidence; it never invents a missing
part. What is `manual` survives detection. Bodies face `math.FORWARD`.

## Sampled clip (`frames.odin`)

Local poses per frame. In a loop the last one is the first of the next cycle.

## Metrics (`metrics.odin`)

- A clip in place gets its speed from the feet that rest, or from their push when it has flight.
- The height of the floor comes from the clip, not from the rest pose; penetration is measured
  against rest. A foot that slides still counts as planted.

## Editing verbs (`edit.odin`, `edit_body.odin`)

They do not touch the input and say which part was missing.

- `Retime`, `Hold` and `Extend` carry the root motion. `Smooth`, `Exaggerate` and `Make_Loop` act by
  region.
- `Offset` moves a part in the space of the body; hands and feet by IK, and the pelvis with the feet
  planted.
- `Lock_Feet` pins the feet that rest. `Face_Rest` removes a turn added by a root of another engine.
