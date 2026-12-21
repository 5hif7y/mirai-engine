# Animating a character that arrives without a rig

A mesh without a skeleton gets one at import from a
[template](../../mirai-imports/references/imports.md#template-rigs-cookrig) and then plays the CC0
clips of Mesh2Motion made for that same skeleton.

## Workflow

1. **Choose the template** by its silhouette: `humanoid`, or an animal (`fox`, `horse`, `bird`,
   `dragon`, `kaiju`, `shark`, `snake`, `spider`). A template deforms to fit almost any mesh, so a
   wrong one does not fail: check it in a capture.
2. **Get the clips:** `uv run scripts/fetch_mesh2motion.py --rig human --clips idle-a,walk`
   (`--list` shows the others), then import with `asset.import` the `.glb` it leaves in
   `<project>/.mirai/library/mesh2motion/<rig>`.
3. **Import the character with `rig`** and read its `warnings`.
   - Humanoid: a covered crotch or a missed neck is fixed by importing again with `rig_crotch` or
     `rig_neck` (meters of the model). Arms fused to the torso must be separated in the mesh.
   - Animal: poor coverage means the wrong template or orientation.
4. **Place it** with `scene.write` and run `animation.retarget.bake` from the skeleton of the
   library to that of the character.
5. **Drive and look:** a humanoid with `animation.character.setup` over the baked `.anim`; an animal
   needs `skeleton.body.set` for locomotion, or just a clip with `animation.play`. Check with
   `animation.capture`.

## Invariants

- Models stand on `+Y` and face `-Z` once imported.
- A misplaced joint is fixed by importing again: `skeleton.bone.set` moves the rest pose, not the
  weights of the skin.
