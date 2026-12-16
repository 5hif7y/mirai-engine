# Signals and movers

Give a lever `scene.Interactable` and `scene.Signals`. Each of its 16 output slots names an
event, a target entity and an action. Leave the target empty to skip a slot. Several slots can
listen for the same event. Only the named entity receives the action.

```odin
lift_move:=scene.MOVER_DEFAULT
lift_move.point_count=2
lift_move.points[0].position.y=3
lift_move.points[1].position.y=6
lift_move.duration=1.5
lift_move.ease=.Quad_In_Out
core.add(movers,lift,lift_move)

core.add(bindings,lever,scene.Signals{outputs={
    0={event=.On_Interacted,target=lift,component=scene.SIGNAL_MOVER,
       action=.Activate,indexed=true,index=2},
    1={event=.On_Interacted,target=lamp,action=.Toggle},
}})
```

## Authoring in Details

Select a mover and use **Add Point** to extend its path. Select a point in Details or click
its marker in the viewport to move it with the Move gizmo. Click the origin to move the
entity again. **Relative** shows offsets in the parent's axes. **Absolute** shows world
positions. Both edit the same stored offsets.

To set a point from a pose, click **Capture Origin**, move, rotate or scale the entity, and
click **Capture** on the point. This stores the pose and returns the entity to the remembered
origin. Capture records the shortest turn. Enter an axis and signed angle for a full spin.
**Preview** plays the path in Edit mode. Drag the progress slider to sample the trip or use
**Reset** to return to the authored pose. Capturing during preview uses the displayed pose.

Under **Outputs**, click **Add Output** and pick the target in the viewport or Outliner.
The first binding adds Signals. A single known receiver defaults to **Toggle**. For a
target with several receivers, choose the component and action. With **Activate**, check
**Index** to visit a specific point, including 0 for the origin.

## Delivery

- A completed interaction emits `On_Interacted`. With physics, an overlapping collider or volume
  emits `On_Entered` and `On_Exited` for each pair that begins or ends.
- Game code receives `^scene.Signal_Requests`. Call `scene.signal(requests,lift,.Activate,0)`
  to visit the origin or `scene.signal(requests,door,.Toggle)` to operate a door. The call
  returns false for an invalid request or a full queue. Use `scene.emit` to fire an entity's
  matching outputs.
- The fixed `apply` stage dispatches in queue order after interaction. Physics overlaps and
  mover outputs go to the next tick. A game receiver reads `core.Ref(scene.Signal_Events)`
  in `react`. Check each item's target and accept `scene.SIGNAL_ANY` or your own component id.
  Declare an id in code, for example `SIGNAL_BELL :: scene.Signal_Component(32)`.
- Signals are local. For a replicated target marked `core.Remote` on the client, send the
  player's intent to the server, validate it there and call `scene.signal` on the server.
  Client dispatch skips that target and reports `scene.signal_authority` once per entity.
- With the default filter, movers and point, spot and rectangle lights respond. Select
  `render.SIGNAL_MESH_RENDERER` explicitly to switch that mesh's visibility. A light or mesh
  remembers its original enabled state for `Reset`. On replicated entities the server sends
  the switch state. Put the light or mesh on both ends in the scene or prefab.

## The path

The entity's initial local transform is point 0. Give it one to eight more points.
Positions are offsets from the origin in parent space, in meters. Scale multiplies the
original scale. A zero vector leaves it unchanged. Give a turn as a signed
`rotation_angle_deg` about `rotation_axis` in the previous point's frame. A fan can turn
720 degrees about `{0,1,0}` on a single segment.

Each segment takes `duration` seconds. Use `ease` for the curve or enable `step` to hold
the previous value until the next key. Timings round to fixed ticks. Set `auto_start` for a
mover that starts on its own. A trip waits `start_delay` before moving.

- `Activate` travels forward or resumes. Enable `indexed` on a binding to visit a particular
  point. The trip follows intermediate segments in either direction and stops at that point.
- `bounce` returns to the origin after `bounce_delay`. With `loop`, repeat the whole trip
  after `loop_delay`. A loop without bounce wraps to the beginning.
- `Deactivate` with `on_deactivate=Auto` returns a one-way mover to the origin and pauses
  a looping or bouncing one. Choose `Return` or `Pause` to override it.
- `Toggle` reverses a one-way trip or pauses and resumes a loop or bounce.
- `sticky` accepts one trip until `Reset`. Reset snaps back to the initial transform and
  leaves the mover idle, ready for activation.

A mover emits `On_Started` when a trip starts or resumes, `On_Point_Reached` at every stop
it passes, `On_Completed` at the end of a trip or loop cycle, and `On_Reset` on reset.

A free entity moves directly. Give a moving collider a kinematic or dynamic `Rigid_Body`
to carry riders. A rigid body drives contacts as a kinematic platform, including
while paused. Completion, reset or removal releases it to its authored physics mode. Put the
path on both ends in the scene or prefab. `Mover_State` saves and replicates the origin and
tick anchor on replicated entities. Rollback restores the same path position and queued actions.
