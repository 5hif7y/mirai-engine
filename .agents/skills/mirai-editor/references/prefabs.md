# Linked prefabs

Code: `prefabs.odin`, `api_prefab.odin`. The format and resolution rules are in
[scenes](../../mirai-assets/references/scenes.md#prefab).

- A prefab is a `.prefab` with one root. Dropping one places a linked instance; dropping a `.scene`
  places a `Scene_Reference`.
- Instances are ordinary entity rows (`Prefab_Instance` on the root, `Prefab_Member` on every
  member, both hidden from Details and `scene.write`), so undo, collaboration, Play and saving carry
  them without code of their own.

## Operations

They need `Edit` and act on one instance in one gesture: other entities are untouched and members
that survive keep their handles. Prefab files they write are part of the undo step, reverted only in
order.

- **Create** (`prefab.create`) writes a new `.prefab` and links the selection as its first instance;
  several entities go in a group. It never overwrites.
- **Apply** (`prefab.apply`) moves the overrides into the prefab and updates every instance and the
  prefabs that contain it; `target:"Base"` goes on to the base of a [variant](#variants).
- **Revert** (`prefab.revert`) restores the prefab's values and deletes what was added.
- **Unlink** (`prefab.unlink`) leaves plain entities; inner instances stay linked unless
  `recursive`.
- **Refresh** (`prefab.refresh`) updates stale instances in one step; opening a document does it.
- A click on a member from outside selects the root and a double click the member; once inside, a
  click selects members.

## Prefab document

A `.prefab` opens in its own tab with its own history and a preview sunlight
([studio light](panels.md#studio-light)). Saving needs exactly one root (`Not_One_Root`).

## Overrides

- Kinds: `field`, `added`, `removed`, `turned` (component on or off) and `child` (an entity added
  under a member). The root's `Transform` is placement, never an override.
- They are derived against the prefab on demand, never written by hand, and saved on flush.
- An instance whose prefab, or one inside it, changed is `stale`. Refreshing keeps overrides and
  deletes the nodes the prefab removed, with what was added under them. A missing file marks the
  instance `missing` and leaves it intact. Arrows: [inspector](inspector.md#reversion-and-review).

## Hierarchy of an instance

What is created, pasted or moved under an instance becomes an added entity. Members other than the
root cannot be deleted, moved out or made a prefab of: disable them. `scene.write` with `delete`
disables them. Duplicating a root makes another instance; duplicating a member, an added entity.

## Nested prefabs

A document holds only its top-level instances; the inner ones live in the outer prefab's file.
`prefab.inspect` lists them in `links`. A prefab that contains itself fails with `Cycle`.

## Variants

A variant is an ordinary `.prefab` whose root is an instance of another, its **base**, to any depth.
Creating one (`prefab.variant.create`) does not place it in the document. Apply on its instance
writes the variant; Apply to base then pushes those overrides to the base and leaves on the variant
the entities it added (`Not_Variant` if it is none).

## Errors

A component whose migration fails stops the operation before anything is written. Bad input gives
`INVALID_PARAMS`, anything else `SERVER_ERROR`
([API](../../mirai-agent-api/references/methods.md#prefabs)).
