# Ability phases

For a sequence of timed sections, set `clock` to `Phase` on each window of an `Ability` row.
Use `to` for the length of that section in seconds. Leave `from` and `span` empty. For example,
this ability starts up for 0.1 seconds, adds 5 to health for 0.3 seconds and recovers for 0.15.

```json
{"windows":[
  {"clock":"Phase","to":0.1},
  {"clock":"Phase","to":0.3,"modify":{"attribute":"health","add":5}},
  {"clock":"Phase","to":0.15}
]}
```

The engine adds the positive lengths in array order and sets the duration to 0.55 seconds.
To allow a follow-up during recovery, set `cancel_into` on the last phase to the tags it
accepts. An ordinary window can overlap any phases without changing their timing.
`abilities.inspect` shows the resulting start and end times while the ability runs.

Show current attributes and cooldowns with [UI bindings](../ui/bars-images.md#plugin-values).
