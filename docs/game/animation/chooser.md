# Choose a database or a clip

The optional `chooser` table lives in the same `.character`. A `Chooser_Row` can select another
matching library (`Database`) or play a named `Clip` directly. Filter by locomotion modes, speed
in m/s, signed angle from facing to travel in radians, required `tags` and `exclude_tags`, and up
to 4 named parameter `filters` driven by `anim.set`. The highest priority wins. Equal priorities
keep the first matching row. Set `fallback=true` on one unfiltered row to choose it only when every
regular row fails, regardless of its priority. Without a fallback the usual search resumes, or the
base clip plays if there are no match clips.

Speed and angle bounds are inclusive. A zero `max_speed` has no upper limit. With no goal this
tick, the chooser uses the last horizontal body speed. Set both angles to zero to accept any
direction. Angles lie in [-π, π]. A minimum above the maximum crosses the back of the character,
so `min_angle: 2.36` and `max_angle: -2.36` select travel within about 45 degrees of backward.
Each named parameter filter matches `[min, max]` inclusively (equal bounds match one value; an
unset parameter reads `0`). Set `min_open` or `max_open` (not both) for a one-sided bound, and a
failing filter reports `Filter` in `chooser_trace`.

An explicit row `library` takes precedence over `Animation.library` for either target. Omit it
to use the instance library or the character default. The `fade` is in seconds. The default
`-1` inherits the matching blend, `0` cuts immediately and a positive value sets the blend time.

Set `interrupt` to a `Chooser_Interrupt` value to control what happens on entry to a row.

| Value | Behavior |
| --- | --- |
| `On_Change` (default) | Keep the clock when two clip rows resolve to the same source and clip. Search when the database changes. |
| `Keep_Current` | Let a playing database clip continue until the next search. |
| `Force` | Restart the clip or search immediately, even for the same source. |

For example, use `mirai rpc` to check a row that chooses a walking clip while carrying a box.
The set's animation library must contain the clip. Omit `dry_run` to replace the chooser.

```bash
mirai rpc --project . animation.chooser.set '{
  "path":"anims/hero.character","dry_run":true,
  "rows":[{"modes":["WALKING"],"tags":1,"target":"Clip","clip":"Carry"}]
}'
```

Call `anim.chooser_tags(requests,e,1)` on pickup and `anim.chooser_tags(requests,e,0)` on drop.
Each call replaces the persistent mask. A scripted walker can add bits for one tick through
`Match_Goal.tags`. In Play, `animation.inspect` part `Match` shows the zero-based `chooser_row`
or -1 when no row won. Its `chooser_trace` lists each row in order with the first failed filter,
the reason it lost the ranking, or `Selected`. A fallback skipped because another row matched
shows `Normal_Match`.

Use `animation.asset.inspect` with that asset and a `section`. `Locomotion` shows matching and
warp windows. `Chooser` shows the ordered rows and their total. `Actions` shows layers, actions,
sections, span suppressions, spaces and cues. `Rig` shows counts and the requested modifier
`table`. Each view includes the asset ID, path and animation. Omit `section` for the full set.
