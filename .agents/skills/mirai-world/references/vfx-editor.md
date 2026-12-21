# The vfx plugin in the editor

`plugins/vfx/editor` gives the editor its support for `.particle` through
[extension points](../../mirai-editor/references/extensions.md). Schemas:
`mirai rpc describe particle`. Document, inspector and API share one representation and write with
undo ([edits](../../mirai-editor/references/document.md#edits-and-undo)).

## Particle_Emitter section

Changing a value there writes a `Particle_Override` on the entity; changing the asset or its program
writes the file. **Apply** passes the overrides to the effect and **Revert** drops them.

## Effect preview

The real simulation in a world of its own, drawn between frames
([texture views](../../mirai-rendering/references/views.md#texture-views)), never an approximation
on the CPU. An effect whose layers are all stateless seeks at once; others start again to go back.
The camera frames the reach it can calculate, so noise and programs may leave it.

## Particle document

Preview on the left and values on the right, by groups; fields that do nothing with the current ones
are hidden, and the eye keeps one out of the inspector. An invalid edit is refused and goes back.

## Debugging

- **Nothing shows:** `particle.instance.inspect` gives `why` (`culled`, `pool_full`,
  `invalid_program`, `missing_resource`, `zero_alive`...). The first call waits some frames for the
  GPU.
- **A layer that costs and does not show:** `render.audit` names it
  (`render.particle_zombie_layer`).
- `particle.inspect` says which [mode](vfx.md#automatic-layer-mode) each layer can have and why, and
  the instance the one it runs in.
- Only a sample of the particles is read back, from one world at a time; `vfx.nan` speaks of that
  sample.

## Thumbnails

Half of its life, in another world, cached in `.mirai/thumbs`.
