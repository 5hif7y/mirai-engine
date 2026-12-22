# Choose a database, a clip or a space

The optional `chooser` table lives in the same `.character`. A `Chooser_Row` can select another
matching library (`Database`), play a named `Clip` or blend a named `Space` of clips. Filter by
locomotion modes and up to 6 named parameter `filters`. The first row that
matches wins, so put the narrow ones first. Set `fallback=true` on one unfiltered row, anywhere, to
choose it only when every regular row fails. Without a fallback the usual search resumes, or the
base clip plays if there are no match clips.

A filter matches `[min, max]` inclusively: equal bounds match one value, and `min_open` or
`max_open` (not both) leaves one side free. Its `name` is a parameter the game sets with
`anim.set` (0 until then) or one of these, which the engine fills:

| Name | Value |
| --- | --- |
| `speed` | m/s across the ground |
| `angle` | Radians from where the body faces to where it goes, positive to the left. A minimum above the maximum crosses the back: 2.36 to -2.36 is within 45 degrees of backward. |
| `turn` | Radians per second it turns, positive to the left |
| `climb` | m/s up |

A `Database` row can narrow what it searches. With `search` it takes the clips of that mode bit
instead of the ones of the body: give a group of clips, such as the starts of a walk, a bit no mode
uses (8 to 31) in their `modes`, and only the rows that name it reach them.

An explicit row `library` takes precedence over `Animation.library` for either target. Omit it
to use the instance library or the character default. The `fade` is in seconds. The default
`-1` inherits the matching blend, `0` cuts immediately and a positive value sets the blend time.

A row that changes the database searches at once. Two rows that play the same clip of the same
source keep its clock. To restart a clip, play it as an [action](actions.md).

In the editor, open the `.character` from the Content Browser: `Clip rules` lists these rows in
their order, each plays its clip when you choose it, and its fields offer the clips, spaces and
parameters that exist. The `previews` plugin opens it.

For example, use `mirai rpc` to check a row that chooses a walking clip while carrying a box.
The set's animation library must contain the clip. Omit `dry_run` to replace the chooser.

```bash
mirai rpc --project . animation.chooser.set '{
  "path":"anims/hero.character","dry_run":true,
  "rows":[{"modes":["WALKING"],"target":"Clip","clip":"Carry",
    "filters":[{"name":"carrying","min":1,"max":1}]}]
}'
```

Call `anim.set(requests,e,"carrying",1)` on pickup and `anim.set(requests,e,"carrying",0)` on drop.

## Blend a walk by speed and direction

Matching is the default for locomotion. Use a space when the pose must follow a parameter without
a jump: a swimmer that pitches, an animal that banks, a limp by health. It also walks a character
with a few loops, but slides more between speeds and has no starts, stops or pivots.

1. `animation.space.set` with `x` named `angle` and `levels` named `speed`, and one sample per loop:
   its angle, its `level` in m/s and its clip. Loops must start at the same point of the step.
2. `animation.chooser.set` with two rows: the idle as a `Clip` with `speed` up to 0.1, then the
   `Space`. Do not blend the idle into the walk, which drags the feet.
3. Check with `animation.space.sample`, and in Play with `animation.inspect`, whose `Match` shows
   the `space`, its `place` and the `clips` that play.

In Play, `animation.inspect` part `Match` shows the zero-based `chooser_row`
or -1 when no row won. Its `chooser_trace` lists each row in order with the first failed filter,
`Earlier_Row` when one before it won, or `Selected`. A fallback skipped because another row matched
shows `Normal_Match`.

Use `animation.asset.inspect` with that asset and a `section`. `Locomotion` shows matching and
warp windows. `Chooser` shows the ordered rows and their total. `Actions` shows layers, actions,
sections, span suppressions, spaces and cues. `Rig` shows counts and the requested modifier
`table`. Each view includes the asset ID, path and animation. Omit `section` for the full set.
