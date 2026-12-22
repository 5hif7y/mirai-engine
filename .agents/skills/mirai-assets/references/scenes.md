# Scene

A scene is tables (`asset/scene.odin`): entities with their parent and order, one table per
component with its name, and those of prefabs. A component the engine does not know is kept as it
is.

- `asset.Scene` is the document to edit, without a world. It writes in the layout of the file;
  [`SCENE_VERSION`](formats.md#versions) is only for what names cannot say.
- `off` turns off a component; a whole entity uses `Disabled`. There are no settings of a scene:
  sky, sun and rules are components.

## Prefab

A `.prefab` has the same format with exactly one root. A `.scene` is a level even with one root.
Extension and kind must match, and a `Scene_Reference` names a level, never a prefab.

## Prefab instances

A scene stores the final values of its instances, so it loads without opening the prefabs, and
beside them what differs:

- `Prefab_Instance` on the root, with the prefab and the hash it was updated to; `Prefab_Member` on
  each entity of it.
- `overrides`: a field, a component added, removed or turned off, and a child added under a member.
  Members are neither deleted nor moved: they are turned off.
- Updating brings everything but what differs and the placement of the root. If the prefab lost a
  member, what hung from it goes to the nearest one left.
- A nested prefab is made of members of the outer one. A new member gets the same id in every
  loader.
- The whole value is stored on purpose: a scene with only differences could not load, merge or be
  queried by itself.
- A copy made in play has no link. In the editor:
  [prefabs](../../mirai-editor/references/prefabs.md).

## Resolution against the current prefab

The hash of a prefab is that of its content once resolved, nested ones included, so everybody finds
the same instances outdated. `scene_resolve` updates them, in the editor, when loading in
development and in the [cook](../../mirai-projects/references/build.md#asset-cooking). An instance
of a prefab that is missing stays as it is.
