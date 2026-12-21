# Recorded geometry playback

`physics_cache` records rigid geometry with its poses and piece changes in a `.physics_cache`, a
[portable asset](../../mirai-assets/references/formats.md). Playback draws it without bodies,
solver, fracture events or gameplay. The snapshots of `physics` are for rollback and do not use this
format.

## Recording

- A `Cache_Recorder` reserves its capacities; recording poses within them reuses memory and only new
  geometry allocates. A rejected frame is not added.
- `record_mesh` registers an immutable geometry under `object,piece`; new geometry gets another
  identity. `record_frame` takes the visible pieces, with times that increase from zero and poses
  relative to the origin of the recording. An absent piece is not drawn and can come back.
- The automatic bridge `physics_cache_destruct` records destructibles (`capture_destructible`)
  through their [public queries][destruct]. With `Geometry_Unavailable` the piece is not ready:
  retry later, off the stable path.
- `cache_save` writes atomically. Opening validates every range and needs neither the `.fracture`
  nor the world that produced it.
- It also bakes authored motion of rigid pieces. It is not a cache of deformed vertices; for fixed
  meshes there is the [animation plugin](../../mirai-animation/references/animation.md).

## Relation with animation

Neither plugin depends on the other. `Animation` animates properties of existing targets, with
layers, blends, markers and root motion. `Geometry_Playback` brings geometry, materials, poses and
presence in one asset, drawn as visual instances without an entity per piece, and has no events or
root motion. Each keeps its own time.

## Playback

An entity with `Transform` and `Geometry_Playback` (start from `GEOMETRY_PLAYBACK_DEFAULT`) plays an
asset; its transform places the recording and `rate<0` plays it in reverse. The time lives in
`World`, so Play and rollback copy it. The plugin is the only writer of that component during the
loop; the game asks:

```odin
cache.play(requests,e,rate=-1,restart=true)
cache.pause(requests,e)
cache.seek(requests,e,0.75)
cache.rate(requests,e,0.5)
```

- `restart` begins at the end a rate leaves from. Without loop it stops at an end; with loop it goes
  to the opposite one.
- Loading prepares every mesh, so stable playback neither allocates nor rebuilds. Loaded sources
  stay, up to `CACHE_SOURCES`.
- In Edit it shows the pose of the authored time.
- A player that does not draw is a `physics_cache.*`
  [problem](../../mirai-core/references/core.md#problems).

## Verification

- `mirai test plugins/physics_cache/runtime --no-gpu` and
  `mirai test plugins/physics_cache_destruct/runtime --no-gpu`.
- A visual smoke needs player and editor (Edit and Play), because the editor has its own draw loop.

[destruct]: ../../mirai-physics/references/engine-destruct.md#reflection-queries-and-events
