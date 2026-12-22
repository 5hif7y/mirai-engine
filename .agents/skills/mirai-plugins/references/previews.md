# Animation and sound documents

`plugins/previews/editor` opens `.anim`, `.character`, `.sound` and `.sound_set` as
[asset documents](../../mirai-editor/references/panels.md#asset-documents), gives the animation
[thumbnails](#animation-thumbnails) and the audio mixer.

## Animation document

The clips of the `.anim` in the Hierarchy tab, the chosen one on its subject over a
[time strip](../../mirai-editor/references/extensions.md#an-asset-document), and its data on the
right.

- **Markers** live in the strip: drag, add, rename or delete them, as steps of the document's
  history. Gameplay and agents read them by name.
- **Subject:** the scene entity whose `Animation` plays the asset, else the mesh of its thumbnail,
  else the active entity; any skeletal mesh can be chosen. On rigid objects tracks bind by path or
  `Name`.
- It shows the clip alone, without layers or gameplay constraints. Bones do not become entities.
- Dropping a clip on an entity gives it `Animation` with that clip.

## Character document

A `.character` opens with its parts in the Hierarchy: clip rules, searched clips, actions with their
sections and releases, layers, masks, spaces with their samples, cues, warp windows, search spans
and other libraries. The chosen row plays its clip on the body and shows its fields in Details, with
the names of the set and of its assets to choose from. `Character` holds the animation of the clips,
the search and the stride warp, and sets up an empty one from the names of its clips.

- `character_rows.odin` is the data: `PART_INFO` declares each part, and adding, removing, moving or
  renaming a row keeps what names it. A new table of the set is an entry there.
- The rows are a copy, written as one undo step once nothing holds them. One that lacks something is
  kept and Details says what it needs.
- It shows one clip at a time, without the mix of layers and masks: check that in Play or with
  `animation.preview`.
- The modifiers of the pose (IK, look, grounding, rigs) change only through
  `animation.modifier.set`.
- `editor.document` opens a row by name with `part`.

### Preview skinning

It deforms with the game's skinning compute in buffers of its own (`render.Skin_Preview_GPU`) and
touches no vertices, acceleration structure, previous pose or history of the main render. The
framing covers the whole clip.

## Animation thumbnails

They show the model the animation moves: what plays it in the first scene or prefab that depends on
it, else the skeletal mesh with most bones its tracks move, else an icon. Each is posed at half its
duration.

## Animation capture

`animation.capture` draws an entity's animation in one image, without opening the document: instants
in columns and views in rows, all framed alike, so displacement and height compare between them. It
changes neither world nor assets. It is an isolated preview: for movement with physics use `capture`
in Play.

## Sound documents

- **`.sound`**: its waveform and data. **`.sound_set`**: mode, sounds with their weight or layer,
  ranges, parameters and curves. Sliders give each parameter a value and retune what plays, so a
  crossfade is heard while moving them.
- Edits are written when the UI releases them, one step each. What the editor rejects is said in a
  toast and the rows go back to the file.

## Audio Mixer

View > Audio Mixer: a row per bus with its meter, mute, solo, gain and filters. Mute and solo act on
the editor's mixer and are never saved; gain and cutoffs write the project's `Audio_Settings`. The
snapshot row blends to one, as `audio.snapshot` does.

## Verification

- CPU: `mirai test plugins/previews/editor --no-gpu` and `mirai test editor --no-gpu`.
- GPU: `mirai test plugins/previews/editor` and `mirai test render` ([GPU
  environment][render-verif]). Optional gallery: `-define:PREVIEW_MIRAI_AVATAR=true`.
- Live: open each kind with `editor.document`, `capture` with UI, and check sound with `audio.play`,
  `audio.snapshot`, `audio.status` and `sound_set.inspect`.

[render-verif]: ../../mirai-rendering/references/verification.md#gpu-environment
