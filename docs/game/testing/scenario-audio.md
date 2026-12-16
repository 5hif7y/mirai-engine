# Verify audio cues

For synthesized or imported sounds, put `{"method":"play.audio","params":{"one_shots":64}}`
immediately after the step that triggers the cue. Run the scenario with passing results enabled
in a session with a mixer. Replace `bell` with your [scenario](scenario.md) file name.

```bash
mirai rpc audio.status --wait-until mixer=true --timeout 1 --select mixer
mirai rpc play.scenario.run path=tests/scenarios/bell.mirai include_step_results=true
```

Check the audio step's `result.one_shots` for the expected asset path, trigger tick and
`outcome: "Played"`. For a looping source, look for its path in `voices`, state `Playing` and
positive `effective_gain`. A successful query alone passes the step. Make these checks in
your test harness when gating a build. The compact `mirai play test` output omits passing
results. With an active Play, call `mirai rpc play.audio` after `mirai play audit .` or the
triggering `play.step`. An audit that starts Play also stops it.

`audio.snapshot` previews a named mixer preset in Edit only. After `play.stop`, use
`mirai rpc audio.snapshot snapshot=pause` for a configured snapshot, inspect `buses`, then run
`mirai rpc audio.snapshot` to reset. A headless GPU session uses a dummy output device.
If `audio.status` reports `mixer:false`, playback is unverified. For sample-level evidence,
use `play.record` with `audio:true` and check the cue interval in `audio.wav` for signal.

For an automated check of a single known cue in a paused game, trigger it with `play.step`,
then require its path and outcome on the same latest entry. The waits exit nonzero on timeout.
Replace 30 with the tick just before the trigger to rule out an earlier instance.

```bash
set -e
mirai rpc play.audio --wait-until 'one_shots[-1].tick>30' --timeout 1
mirai rpc play.audio --wait-until 'one_shots[-1].path=audio/bell.sound' --timeout 1
mirai rpc play.audio --wait-until 'one_shots[-1].outcome=Played' --timeout 1
```
