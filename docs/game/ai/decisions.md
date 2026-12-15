# Remember a target and a plan

Each action and step gets its own zeroed frame on entry. Use `ai.act_memory(a, Data)` with
a plain struct such as `Data :: struct {attempts:u32, arrived:bool}`. The compiler checks it
fits the frame (four 64-bit words by default) and rejects pointers and entity handles even
inside nested structs, arrays and unions.

Store up to four named references per frame with `behavior.act_entity_set(a, "target", e)`.
Read one with `behavior.act_entity(a, "target")`. Setting it to `core.NONE` frees the name.
The setter returns false for invalid names (empty, over 15 bytes or containing a zero byte)
or when a fifth name would be needed. Chase uses `"target"` and offers use `"object"`.
Saved games and prefabs remap these references. A missing entity reads as `core.NONE`.

On load, each frame tries to reclaim its remapped
reservation with the saved limit, priority and use state. Check `ai.claim_held(a)` on Update
to handle a missing or unavailable target.

For a fixed list use `ai.steps(a, .Move, .Use, .Wait)`. Choose a list once on entry when
changing conditions should leave a plan intact. For example, a boss can finish the combo it
started even if the hero moves.

```odin
if a.phase == .Exit {return .Success}
if ai.entering(a) {
    if near {
        if !ai.sequence_set(a, .Slam, .Slam) {return .Failure}
        if !ai.sequence_push(a, .Roar) {return .Failure}
    } else if !ai.sequence_set(a, .Charge, .Slam) {return .Failure}
}
return ai.sequence_run(a)
```

A plan holds eight actions. Only the main action can change it. Steps can run stages of their
own, with `ai.stage_after(a, seconds)` counting from entry or the latest `ai.next_stage(a)`.
`ai.sequence_index(a)` starts at zero. `ai.sequence_count(a)` gives the length.
`ai.sequence_clear(a)` aborts the current step. Exiting the main action clears the plan.

## Inspect a decision

Call `behavior.inspect {"entity":"Guard","explain":true}` to watch one agent in the shown
world. Let it think, then repeat the call. The first response may say it is waiting.
The result includes the chosen action, proposals and their factors. `standing` is the
running action's proposal. A challenger must beat the larger of `standing + keep_margin`
and `commit`. That value is `threshold`. `interrupted` tells whether the old action lost.
The optional `sequence` shows the active step index and list. Inspecting a single running
or simulated Mind Agent also watches its decisions and shows the action, step and factors.

A zero score can explain a veto even though the action cannot win. The watch keeps up to eight
proposals and eight factors per proposal. A higher score replaces the lowest when full.
When an action ends between scheduled decisions, the watch captures the new decision immediately.
Ticks without a decision keep the last result. The inspector and `explain.recent` show
the last eight decisions, newest first. Each entry records the tick, chosen action and
score. For an interruption, compare that score with the threshold it beat. The API also
includes the strongest other proposal when available.

`ai.propose_factors` attaches measurements to a score you supply. For response curves, use
`ai.propose_considerations(t, action, weight, names, considerations, inputs)`. It proposes
and returns the combined score. Factor names follow the order of the considerations.
Switching the watched agent discards the previous breakdown. Replay leaves it unchanged.
