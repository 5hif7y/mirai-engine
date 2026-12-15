# Ability phases

For consecutive windows in an `Ability` row, set `phase` to each length in seconds.
Leave `from`, `to` and `span` empty on those windows. For example,
this ability starts up for 0.1 seconds, adds 5 to health for 0.3 seconds and recovers for 0.15.

```json
{"duration":0,"windows":[
  {"phase":0.1},
  {"phase":0.3,"modify":{"attribute":"health","add":5}},
  {"phase":0.15}
]}
```

The default `World` clock adds these lengths in array order for a total of 0.55 seconds.
Set a longer `duration` to leave time for an overlapping absolute window or extra recovery.
Set `clock` to `Own` to follow the user's pace. Each clock has its own sequence starting at zero.
Normal completion waits for both sequences and the specified world duration. Set `duration` to
zero to let the phases alone determine the end. The compiled windows keep the authored
`duration` intact. A move counts time on its window's clock, including across pace changes.

To allow a follow-up during recovery, set `cancel_into` on the last phase to the tags it
accepts. An ordinary window can overlap any phases without changing their timing.
`abilities.inspect` shows the compiled windows while the ability runs. A save keeps the user's
elapsed time and the targets already hit by each window.

A window's `move` accepts `priority`, `finish_velocity` and `finish_speed` with the same rules as
[layered moves](layered-moves.md).

Show current attributes and cooldowns with [UI bindings](../ui/bars-images.md#plugin-values).
