# Animating a character that arrives without a rig

Unrigged (or non-animating) characters and animals are rigged at import with a
[template rig](../../mirai-imports/references/imports.md#template-rigs-cookrig) and animated with
Mesh2Motion CC0 clips that share that skeleton. The agent chooses the matching template, reviews
fit warnings, and verifies in capture.

## Workflow

1. **Choose template:** `humanoid` for bipeds, or by animal silhouette (`fox`, `horse`, `bird`,
   `dragon`, `kaiju`, `shark`, `snake`, `spider`). Deformed templates fit almost any mesh, so
   verify the choice visually in capture.
2. **Fetch clip library:** run `uv run scripts/fetch_mesh2motion.py --rig human --clips
   idle-a,walk` (`--list` for other rigs/clips). It downloads to
   `<project>/.mirai/library/mesh2motion/<rig>` and builds `<rig>.glb`. Import with `asset.import`
   to produce the source `.anim` and `.skeleton`.
3. **Import character with `rig`:** inspect returned `warnings` for fit assumptions.
   - Humanoid: fix covered crotch or missed neck by reimporting with `rig_crotch` / `rig_neck`
     (model meters). Arms fused to the torso cannot be fixed by parameters — separate them in the
     mesh.
   - Animal: poor coverage means wrong template family or wrong orientation (model must stand on
     `+Y`, facing `-Z`).
   - Reimporting the same source writes to its original output location even if `folder` changes.
4. **Place & bake clips:** place the character prefab via `scene.write`, then run
   `animation.retarget.bake` from the library `.skeleton` to the character `.skeleton` (no
   `character` needed: matching names and template rest transfer rotations while preserving
   character bone lengths).
5. **Drive & verify:**
   - Humanoid: `animation.character.setup` with the baked `.anim` as `library`, then verify with
     `animation.capture`.
   - Animal: `character.setup` needs `skeleton.body.set` for locomotion; otherwise assign a clip
     with `animation.play` and check with `animation.capture`.

## Invariants

- Character rest pose matches the template, so library clips and bakes apply cleanly without
  correcting mesh arm angles.
- Fix misfit joints by reimporting with adjusted parameters — `skeleton.bone.set` changes rest
  pose, not skin bind weights.
- Models must stand on `+Y` facing `-Z` once imported; humanoids must have arms separated from the
  torso.
