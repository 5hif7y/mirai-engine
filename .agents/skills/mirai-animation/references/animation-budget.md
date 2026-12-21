# Level of detail, presentation rate and numeric jobs

## Level of detail by distance

Each rig decides what it can skip from its distance to `scene.Simulation_Sources`, never from a
view, so every end and every replay decide the same
([settings](../../../../docs/game/animation/rigs.md#many-characters)).

- Far rigs pose and search matching only some ticks, and drop grounding, dynamics, twists and
  correctives. Clocks, markers, events, root motion and warping run every tick.
- Rigs joined by `Pose_Source` or attachments decide together.
- Always whole: rigs whose pose gameplay reads (`Bone_Attachment`, `Hit_Zone_Set`, `Pose_Read`,
  fields, cameras). A dedicated server poses only those.

## Animation_Budget

`Animation_Budget` spaces out the frames that present a new pose, by the motion it has on screen or
by a fixed `period`. It is only presentation: it does not change the simulation, and the entity
still moves. With a cap in `Animation_Budget_Config`, the ones that waited longest go first, so none
starves.

## Parallel execution

The main thread advances clocks and events; independent poses go to
[jobs](../../mirai-std/references/jobs.md), which write only their entity. The result does not
depend on the number of workers. The palettes of the skin do the same, and a job never touches the
world or the GPU.

## Profiling

`profile.zone` in Play: `animation.clocks`, `animation.poses` and `animation.root` inside
`animation_sample`, and `animation.mesh.*` inside `animation_skin`. The zones of workers overlap the
wall time.
