---
name: mirai-imports
description: Mirai importers that convert OBJ, glTF/GLB, USD, FBX, static and skinned meshes, morph
  targets, sockets and animations, and images (HDR, 16-bit, cubes and arrays) to .mesh, .skeleton,
  .mat, .tex and .anim, WAV and Ogg Vorbis to .sound, TrueType and OpenType fonts to .font and
  prompt manifests to .prompts with their atlases (`cook/import`, its formats
  `cook/import/obj`, `gltf`, `usd` and `fbx` (ufbx), `cook/import/sources`, `cook/textures`,
  `cook/rig` template rigs, `cook/cache`, the `mirai import` command), and the formats and whole
  sources a plugin adds to the editor (`Import_Format_Provider`, `Import_Source_Provider`). Use when
  importing or verifying a model, animation, texture, font or prompts, when changing or
  adding an import format, when importing with a plugin or when regenerating the demo's imported
  assets.
---

# Importing models and textures

Importers are *engine-time*: they read art sources and write binary assets; the game only reads
the assets.

## Map

- `project_import`, `import_source`, `Outputs`, the imported model and the CLI:
  [imports.md](references/imports.md#api).
- Which file and id each part of a source takes, documents followed when a source is imported
  again, and parts with `owner`: [Identity](references/imports.md#identity-and-reimport).
- Importing a source from anywhere into a project, the programs of materials in `shaders/` and
  the plugins that only import: [into a project](references/imports.md#into-a-project).
- Adding or changing a format (`Format`, `Reader`, `Source_Space`, version):
  [Formats](references/imports.md#formats).
- Import cache and versions: [Cache](references/imports.md#import-cache),
  [texture cache](references/imports.md#texture-cache) and
  [mesh cache](references/imports.md#mesh-cache); mips, BC format, green of normal maps and
  heightmaps: [Textures](references/imports.md#textures-cooktextures).
- [Model prefab decorators](references/imports.md#what-it-does-not-do) and provider diagnostics.
- Importing in parallel (`Import_Options.worker`) and `mirai import --profile`:
  [in parallel](references/imports.md#in-parallel).
- A character or an animal without a rig (`rig=Humanoid`, `Fox`, `Spider`..., `cook/rig`):
  [template rigs](references/imports.md#template-rigs-cookrig); how an agent animates it:
  [auto-rig](../mirai-animation/references/animation-autorig.md#workflow).
- Rules per format: [OBJ](references/imports.md#obj),
  [glTF/GLB](references/imports.md#gltf-and-glb) (skeletons, morph targets, clips, meshopt),
  [USD](references/imports.md#usd), [FBX](references/imports.md#fbx) (ufbx, its binding and its
  fixtures), [sounds](references/imports.md#sounds), [fonts](references/imports.md#fonts),
  and [prompts](references/imports.md#prompts).
- Formats of `.mesh`, `.mat`, `.tex`, `.anim` and the version rule: [asset
  types](../mirai-assets/references/formats.md#asset-types) and
  [versions](../mirai-assets/references/formats.md#versions); verifying what was written: [asset
  CLI](../mirai-assets/references/cli.md#subcommands).
- Formats and whole sources a plugin adds to the editor (`Import_Format_Provider`,
  `Import_Source_Provider`): [plugins](references/imports.md#plugin-formats) and
  [editor extension](../mirai-editor/references/extensions.md#importers-of-a-plugin). The
  Unreal content importer is the catalog plugin `unreal`, with its `unreal_*` bridges
  ([git plugins](../mirai-plugins/references/plugins.md#git-plugins-and-catalog)).

## Workflow

1. **Importing a file.** `mirai import <file> --project P [--folder F]` writes native compressed
   files (`.mesh`, `.tex`, `.mat`, `.skeleton`, `.anim`, `.sound`, `.font`, `.prompts`, the prefab
   `.prefab`, a plugin's kinds) into the project's `assets/`, and the programs of its materials to
   `shaders/<name>.slang`. They are files of the project that [Kai](../mirai-kai/SKILL.md)
   versions like any other. Review them with `mirai asset verify`, `ls` and `info`. The editor,
   the CLI and the content tools import with the same `sources.project_import`: same files,
   prefab included ([into a project](references/imports.md#into-a-project)).
2. **From code.** `sources.project_import(root,path,folder,options)` writes all; for the model
   without writing it, `importer.import_model(path,sources.FORMATS[:],options)` reads it into an
   `Imported_Model` (plain data, no engine components) and `importer.import_write` writes its
   assets; `cook/prefab.model_prefab` builds the prefab in the types of the game
   (`Import_Options.world`: the session's, or those of the project's editor library).
3. **Adding a format.** A `cook/import/<format>` package that does not import the other formats,
   with its `FORMAT :: importer.Format{...}` and a line in `sources.FORMATS`
   ([how](references/imports.md#adding-a-format)). Its own options live in it (`Format.data`).
4. **Changing a reader.** If it gives other bytes for the same source, raise `Format.version`; if
   the writer changes, `IMPORTER_VERSION`. Assets of the previous version are rebuilt on the next
   import.
5. **Importing with a plugin.** An editor plugin provides an `Import_Format_Provider` (one more
   model format) or an `Import_Source_Provider` (a source that imports whole); the editor and the
   import program of the engine add its formats to `sources.FORMATS`, which holds only the
   engine's own ([plugins](references/imports.md#plugin-formats)).
6. **Regenerating imported assets.** Import the source again: it writes over the files it wrote,
   keeping their ids, and keeps a file that already is what it would write (`--rebuild` writes
   every one) ([reimport](references/imports.md#identity-and-reimport)).

## Invariants

- **A format does not know the others** and the core knows none: the concepts of another engine
  or format are translated in its package. The core only provides the `Reader`, the model and the
  writer.
- **Source space is applied once.** The reader stores positions, transforms and UVs as the source
  says them and declares its `Source_Space`; the import bakes units, axes, mirroring and V origin
  into the geometry, transforms, bones, clips and maps. What is written is in meters and in the
  engine's axes, with no added nodes or negative scales.
- **The source unit and root scale are baked.** `--scale` can set meters per source unit in place
  of the declared unit. The uniform scale of the file's root goes into the meshes one node alone
  draws. Scales of nodes below the root, of shared meshes, skins and animated nodes stay, and only
  a mesh still drawn at a change of units warns ([root scale](references/imports.md#root-scale)).
- **Every model faces -Z, and the source is parsed once.** What faces elsewhere is turned in
  place after the read: from the `front` its settings state, or else, for a file that is a rig,
  from where its body is found facing ([front](references/imports.md#front)).
- **The source is not modified.** The same bytes and options give the same assets.
- **A source imports from anywhere into a project.** It is read where it is and never copied;
  what it makes is written under the project's `assets/` (the folder given, else the source's
  folder there, else the top), beside the other assets of its theme, never in a folder per
  asset type. A project needs no source to load, cook or ship what was imported.
- **Every output is a native file of the project**, compressed as every working document
  (`WORKING_CODECS`), with its `asset.Import_Info`; a document of a plugin's kind takes the
  extension the plugin's manifest gives it. Each file is written to the import's scratch folder
  and moved over its target once whole; a failed import gives back what it wrote over. The
  programs of materials are `shaders/<name>.slang` of the project (first line
  `//! mirai <domain> <name>`), with a copy of each shader file of an import-only plugin they
  include ([programs](references/imports.md#into-a-project)).
- **A plugin that only imports is needed only while importing.** One with no runtime part that
  reads sources (`importer.import_only`, such as `unreal` and its bridges) leaves nothing the
  project needs once the import ends.
- **The ids of an import are those of the files it wrote, and nothing derives them.** The first
  import gives random ids; importing the same source again into the same folder gives each part
  the file at its name there whose `Import_Info` names that source, kind and name, with its id
  ([identity](references/imports.md#identity-and-reimport)). A part renamed in the source is a
  new asset. Only what is surely part of a model belongs to its prefab (`owner`), and it is
  decided once ([parts](references/imports.md#parts)).
- **An import never touches another.** Two models that embed the same image get a texture each,
  encoded once in the content cache; no import writes the files of another source. Decided by
  the owner.
- **The editor never imports by itself.** An import runs when a person, an agent or a content
  tool asks for it.
- **What imports and cooks build is kept as refs into the machine store** (`cook/cache`): an
  object named by `(cache-<name>, <key>-<version>)`, found by any program or machine that shares
  the store's objects; a miss asks the caller's `cache.Source` before building, what a pass needs
  is looked up at once (`cache.lookup`, one fetch for the pass), and `cook/cache` removes nothing:
  the store owns space ([texture cache](references/imports.md#texture-cache)).
- **An import is a function of the source, its settings, the files it wrote and the game's
  types**: importing again over its own files writes the same bytes, and a document that would
  be written as it is is not written (`serial.file_write_changed`).
- **Reimporting keeps what a person changed.** A material stores what the source gave and the next
  import rewrites only that: fields changed afterwards stay, like the overrides of a prefab
  ([materials](references/imports.md#what-is-written)); a skeleton keeps its hand-set body and
  added sockets, a clip its hand-set root, any document the owner its file has. Meshes,
  textures, sounds and fonts are made again whole.
- **What an asset was built from is its `Import_Info`**: source (size and hash), writer and format
  version, and only the settings the asset is made from. Reuse reads the file there: a mesh or a
  texture whose file records what it would be built from now is kept as it is; the rest is
  rebuilt, and a texture of the same image and settings or a mesh of the same geometry and
  settings comes from the content cache.
- **In parallel, the same bytes.** What is expensive (levels, clusters and colliders of a mesh,
  levels of a texture) is built in jobs; what decides ids and files is written in a single thread,
  in the usual order. Importing with or without the job system gives the same files.
- **Without an optimizer, close and with the same bytes.** The hot loops (BLAKE3 of the payloads,
  the quadrics of simplification) do four values per instruction with `#simd[4]` and add in the
  order of the scalar loop. At the same import settings and texture quality, dev and release
  write the same bytes.
- **Importing is a transaction.** `import_model` leaves nothing if it fails (own arena, freed by
  `model_destroy`); an import that fails midway gives back every file it wrote over and removes
  those it made (`writer_rollback`). Errors name the file, the line or the prim.
- **A source does not choose what is read from disk.** A path with a control character or, on
  Windows, a device (`CON`, `NUL`, `COM1`) is not opened. Models only ask for files next to them
  or by path, never more than `MAX_SOURCE_BYTES`, and the hierarchy is bounded (`MAX_DEPTH`).
- **No memory in the caller's scratch.** Reading uses its own arena as `temp_allocator`; a model
  of any size does not exhaust the scratch of a frame or request. `Error` messages live in the
  caller's `temp_allocator`.
- **Immutable bind geometry.** A mesh keeps bind positions and normals, up to eight normalized
  weights and its own inverse binds, and references a reusable skeleton asset; the pose is applied
  once ([rig contract](references/imports.md#skinned-meshes)). glTF clips keep their tangents and
  bind nodes by escaped nominal path: reordering node indices does not change the binding, and a
  path that a clip or a skin binds and other nodes share is rejected with a diagnostic; siblings
  that share a name and that nothing binds import.
- **Each hand of a body gets a grip measured on its skin.** `grip_left` and `grip_right`
  (`cook/import/grip.odin`) lie on the palm: X toward the fingertips, Y across the palm, Z out of
  it, in meters; a source socket of that name wins and a skinned hand it cannot measure warns.
- **A mesh is a buffer indexed by slots.** Equal vertices are shared; the triangles of each slot
  occupy a contiguous range of the index; each slot keeps its source id (OBJ: `usemtl` order;
  glTF: primitive index plus one; USD: 1) and it is never inferred from editable names.
- **Reject rather than approximate.** Shear, perspective, zero scale, UVs outside
  `TEXCOORD_0/1`, Draco, meshopt indices and normals, GPU instancing, subdivision surfaces and
  time samples fail with a named error. What is ignored without breaking the source (material
  extensions with no equivalent, missing images) leaves a warning.
- **Settings are those of each import.** Whoever imports gives them; each asset's `Import_Info`
  records the hash of those it is made from. Everything that changes an asset is a setting, also
  the alpha coverage of a loose image.
- **What is imported is used as is.** Levels of detail are made on import and stored in the
  `.mesh`; loading does not recompute them.
- **Collision is the source's, as authored.** The colliders the source brings are the mesh's and
  the import makes none; a mesh without them collides only through an `Auto` collider, whose
  geometry physics derives and caches. Decided by the owner.
- **No limits of size or triangles are settings.** Texture memory is decided by what the view
  samples (mip streaming); an image above `asset.TEXTURE_MAX_SIZE` is refused, never scaled.
  Levels of detail are chosen by projected error. Decided by the owner.
- **Textures in blocks are encoded with a perceptual metric and RDO** at
  `RDO_LAMBDA_DEFAULT` unless the setting `rdo_lambda` says otherwise.
- **One algorithm, once.** Mips, color rules and block compression in
  [texture cooking](references/imports.md#textures-cooktextures); PBR conversions in
  `cook/import/pbr.odin`; triangulation,
  simplification, hulls and convex decomposition in `std/geom`; transforms with `std/math`.
- USD is composed with the prebuilt `usdcat` when it exists; without it only USDA that needs no
  composition is read.

## Verification

- `mirai test cook/import` (source space, PBR, levels, sounds, hand grips),
  `cook/import/gltf/scale_test.odin` (root scales baked, own ones kept, units warned),
  `cook/rig` (fit and weights over a body of boxes, each animal stretched by its skin, meshes
  that are neither a person nor an animal), `cook/import/obj`, `cook/import/gltf` (with the rig
  fits of `rig_test.odin` and the decoding of `meshopt_test.odin`), `cook/import/usd`,
  `cook/import/fbx` (each format with its fixtures) and `cook/import/sources` (sniffing, writing,
  cache, settings, fuzz, CLI); `cook/textures` (decoding, mips, BC blocks and their RDO lambda,
  inverted green, round trip through `.tex`, the cache, HDR, 16-bit images and layers).
  The fixtures of `assets/fixtures/` and the models of
  `demo/assets` import (without warnings) and what is written reads back with `asset`.
  Block encoding tests take the shared device under graphics validation. `--no-gpu` keeps the
  CPU cases, including source decoding, heightmaps and the uncompressed cache round trip.
- Caches: `cook/cache/cache_test.odin` (a result kept through one store is found through another
  of its root or through a source on a miss; an object not here is a miss; a lookup of many keys
  asks once; hostile names), `cook/textures/cache_test.odin` (and one texel changed changes few
  chunks of the object) and `cook/import/sources/cache_test.odin` (a texture or a mesh
  that another import built is taken from the cache or from a source; one whose file under another
  key records what it is built from now is taken without writing it, and one that records other
  encoders or another builder is built again);
  `cook/build/cook_cache_test.odin` (a cook takes the blocks of a texture from the cache of its
  content and looks the cache up once per pass).
- Parallel: import a map with `mirai import --rebuild` over a copy of an import made without the
  job system (or before the change) and compare the trees with `diff -r`: the same bytes.
- Also test `cook/prefab` if the imported hierarchy changes, and `asset` if an asset format or its
  version changes.
- Fonts and prompts: `cook/import/interface_test.odin` (rejected collections, power-of-two
  atlases without overlap) and `cook/import/sources/fuzz_test.odin`
  (damaged files are imported or refused). After changing the prompt importer, import the
  `prompts_kenney` pack again
  ([command](../mirai-plugins/references/plugins.md#first-party-plugins)) and verify it with
  `mirai asset verify`.
- Identity: `cook/import/sources/reimport_test.odin` (the parts of an import name their prefab,
  importing a source again keeps the ids of the files it wrote, a part renamed in the source is a
  new one, two
  models with the same image get a texture each and neither touches the other, when a material is
  a part of a model, a source read again with the formats of the plugins),
  `cook/import/outputs_test.odin` (the models of a whole source share their parts by name, and
  one texture of the same image whatever its name,
  importing again keeps ids and files, a document of a plugin's kind takes its extension, the
  programs go to the project's shaders), `cook/import/sources/settings_test.odin` (an asset
  records only the settings it is made from) and `cook/import/sources/write_test.odin`
  (importing again keeps what was changed in a material and takes the rest from the source; a
  failed import leaves the files as they were).
- `cook/import/sources/cli_test.odin` needs `MIRAI_ROOT` (defined by `mirai test`); run it when
  touching `cook/import/sources/command.odin`. It imports in-process with `command`; the whole
  path (`mirai import` → `mirai-import`) needs the built engine.
- The tests that compose USD (`referenced.usda`) or decode the crate (`hierarchy.usdc`) need
  `usdcat` and report that they did not run if it is missing; the process is tested with a fake
  `usdcat`.
- Plugin formats and sources: the integration tests of the plugin that provides them, with the
  providers as the editor finds them (`mirai test plugins/<plugin>/editor`).
- FBX: fixtures are written with `uv run assets/fixtures/fbx.py` (binary and ASCII of the same
  scene); after changing the reader or updating ufbx, also import the FBX files of the ufbx corpus
  (`data/` of its repository) and real files from Maya, Blender and Mixamo, and compare what is
  rejected. The binding is regenerated with `uv run scripts/ufbx_binding.py`
  ([ufbx](../../../third_party/ufbx/UPSTREAM.md)).
- `fuzz_test.odin` truncates each fixture to all its lengths and changes bytes (OBJ, glTF, GLB,
  USDA, binary and ASCII FBX, WAV, Ogg, PNG, fonts and prompts): each attempt is imported or
  rejected, without crashes, hangs or leaks. A new format extends those tests.
- A change that must give the same bytes is compared by importing with the CLI before and after
  (`--rebuild` on the second pass, or in new folders) and with `cmp` of each asset.
