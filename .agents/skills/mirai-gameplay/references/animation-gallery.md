# Animation gallery

`demo/assets/animation_gallery/animation.scene` is the demo's single animation hall: the player
walks with Mirai (`assets/characters/mirai/mirai.glb`) past one numbered station per feature along
each side of the walkway. The scene is authored; `mirai content demo -- --animation-only` writes
its clips, `.character` sets, rigs and meshes ([generated content](demo.md#generated-content)).
Each station's actor plays its own `.character` (`Animation.asset`) showcasing one feature.

## Layout & invariants

- Every humanoid station uses Mirai; non-humanoid actors are the procedural spider, rig chains,
  morph jellies and a stretched taller Mirai for retargeting.
- Every station loops automatically from Play start. Press `E` at a station with a `Gallery_Panel`
  (`World_Widget`) to frame it (`camera_override`, cursor free, `Interactive`); `E` again restores
  walking. Editing a panel switches that station to manual until `Automatic` is clicked. `E` at
  the spider hands the seat to the spider and back.
- `gallery_widgets` is the sole writer of station panels/plaques (hiding via zero size); plaques
  appear only near the player. Manual adjustments and the UI queue live in the Play world and are
  discarded on stop.
- `mirai_gallery.anim` derives its walk/jog/wave/stride clips from Mirai's imported idle and walk
  without editing the glTF (hands rotate around bind pose because the source clips offset them).
- Physical Mirais (player, slope, jump) use `mirai_matching.character` driven by
  `animation_physics` (`Root_Motion_Body` and `animation_grounding`); the non-physical matching
  station drives `mirai_gallery.character` via `match_goal`.
- The warp station oscillates between goals at 0.8–1.2x (0.7–1.3x manual) of its unwarped stride
  length so feet do not slide; IK and rig world-space targets track station positions via
  `gallery_place`.

## Code (`demo/game`)

- `animation_gallery.odin`: `Animation_Gallery`, sole writer of station `Animation`
  (`gallery_animate`), autonomous walks and post-physics observation (`gallery_observe`).
- `animation_gallery_controls.odin`: bounded 64-entry UI-to-fixed queue, panel layout
  (`gallery_controls`), input (`gallery_panel_input`) and state (`gallery_panels`).
- `animation_gallery_player.odin`: `Gallery_Player`, player movement and `E` interaction
  (`gallery_interact`).
- `animation_gallery_view.odin`: `Gallery_Hud` binding for `animation_hud.ui`.
