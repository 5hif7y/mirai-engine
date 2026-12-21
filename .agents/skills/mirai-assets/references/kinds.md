# Asset types in detail

Each kind is in `asset/<kind>.odin`, with its rules in `*_check`, which `mirai asset verify` runs.
Here is what its file does not say.

## Fracture

Of the plugin `destruct` ([breakables](../../mirai-physics/references/destruction.md)). Pieces are
closed convex meshes that cover the original once. A connection with strength 0 takes that of the
component. `Fracture_Builder` makes one from code, and `fracture_connect_proximity` joins by
distance.

## Mesh

- **Clusters** of up to 128 triangles, quantized over a grid of the whole mesh, so seams close. The
  normal and tangent take 32 bits together.
- **Pages** with whole groups of a level, which stream; the coarsest and all of a skin, morphs or
  leaves are always resident.
- The only levels of detail are those of its
  [DAG](../../mirai-imports/references/imports.md#levels-of-detail).
- **Colliders** are those of the [source](../../mirai-imports/references/imports.md#collision).
  Convex pieces for bodies that move come from the
  [cook](../../mirai-projects/references/build.md#asset-cooking), since a shipped game does not
  decompose.
- Morphs apply before the skin. Up to 8 weights that add up to 255.
- From code: `asset.mesh_build` and `mesh_save`.

## Skeleton

Parents before children and unique paths. It can carry the
[body](../../mirai-std/references/anim-body.md). `mesh_skeleton_check` checks a mesh against it.
Bones are not entities.

## Texture

- `Srgb` counts in `RGBA8`, `BC1` and `BC7`; the others are linear.
  [Encoding](../../mirai-imports/references/imports.md#textures-cooktextures).
- Mips go from small to large, so a part of the file is already a usable texture. A cube has its
  faces in `+X,-X,+Y,-Y,+Z,-Z`.
- `texture_open` reads what it is, `texture_decode` a range of mips and `texture_view` everything.

## Material

OpenPBR ([model](../../mirai-rendering/references/materials.md#layers-openpbr)). Without `program`
it is the standard one. `emission_mode` `Physical` is in nits.

### What was imported and what was changed

A material keeps what was imported beside what it is now, and the difference, field by field, is
what a new import respects. Setting a field back to its imported value stops it from being a change.
`material_revert` gives back the ones named. Parameters added by hand stay.

## Animation

The project keeps editable keys and the cook, compressed streams
([storage](../../mirai-std/references/anim-storage.md)). A target is text: a path or a name. Whether
it loops is not of the clip. A clip whose bones match none of its `skeleton` is refused.

## Sound

Samples without loss or the file as it is; the mixer
[decodes it while it plays](../../mirai-platform/references/audio.md#sounds).

## Sound set

`Random` picks one by weight; `Layered` plays all in step, with parameters that move gain, pitch and
filter ([audio](../../mirai-gameplay/references/libraries.md#audio)).

## Interface

JSON with `version` and `id`, edited as text, with `mirai ui` or with `ui.*`
([tree](../../mirai-ui/references/ui.md#data-tree)). The cook makes tables of it. Reader, cook and
check share `std/ui_format`.

## Font

One TTF or OTF per file ([content](../../mirai-core/references/host.md#content),
[imports](../../mirai-imports/references/imports.md#fonts)).

## Texts

`.strings` is the only store of translated texts. All of them join; of a repeated key the first file
by path wins, which `mirai texts missing` tells, as well as letters without a glyph. A language
falls back from `es-AR` to `es` and then to the first of the file. Guide:
[texts](../../../../docs/game/ui/texts.md).

## Records

Typed tables of [game data](../../mirai-core/references/core.md#game-data). One file with `declares`
gives the struct and others can add rows. A row has a random id, which references keep, and a unique
name.

## Prompts

From a family of controller and a button to a piece of a texture; `Keyboard` includes the mouse
([imports](../../mirai-imports/references/imports.md#prompts)).
