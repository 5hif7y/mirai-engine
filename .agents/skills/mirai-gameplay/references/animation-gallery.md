# Animation gallery

`demo/assets/animation_gallery/animation.scene` is the animation hall of the demo: one numbered
station per feature, looping by itself from the start of Play. `mirai content demo --
--animation-only` writes its clips, sets, rigs and meshes; the scene is authored.

- `E` at a station with a panel frames it and frees the cursor. Editing the panel makes the station
  manual until `Automatic`. `E` at the spider drives it.
- Every humanoid is Mirai (`assets/characters/mirai/mirai.glb`), and what a panel changes is lost on
  Stop.
- The player and the slope and jump stations move with physics (`animation_physics`); the matching
  station without physics uses `match_goal`.
- The warp station keeps its goals between 0.8 and 1.2 of the original stride, so feet do not slide.

The code is `demo/game/animation_gallery*.odin`: `gallery_animate` alone writes the `Animation` of
the stations.
