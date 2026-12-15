# Linked prefabs

Code: `prefabs.odin`, `api_prefab.odin`. Binary format, `Prefab_Instance`/`Prefab_Member` storage
and resolution rules live in [mirai-assets scenes](../../mirai-assets/references/scenes.md#prefab).

- A prefab is a single-root `.prefab` asset (dropping a `.prefab` places a linked instance;
  dropping a `.scene` places a `Scene_Reference`). Only an unsaved document can change kind via
  `scene.write`.
- Instances live as ordinary entity rows (`Prefab_Instance` on root, `Prefab_Member` on every
  member, hidden from Details and `scene.write`), so undo, collaboration, Play copies and saves
  carry them automatically. `prefab_link_of` looks up an entity's instance; `prefab_members` walks
  its subtree.

## Operations

All operations require `Edit` and act on one instance inside one gesture (`prefab_work_begin` ->
`asset` ops -> `prefab_work_put` via `scene.update`): unrelated entities are untouched and surviving
members keep handles. Prefab files written by Create / Create variant / Apply buffer in the
registry as part of the undo step (reverted only in order) and flush at step end. Opening a scene
refreshes stale instances silently before loading into `World`.

- `prefab_create` (`prefab.create`): creates a new `.prefab` (no overwrite) and links the selection
  as its first instance (multi-selection wraps in a group keeping world poses; disabled on internal
  instance members).
- `prefab_instantiate`: places a linked instance with fresh IDs (drag/Assets, or `scene.write` with
  `prefab`).
- `prefab_apply` (`prefab.apply`): pushes overrides (and added subtrees) into the prefab, updates
  all instances and enclosing prefabs; `target:"Base"` continues to a [variant](#variants)'s base.
- `prefab_variant_create` (`prefab.variant.create`): writes a new [variant](#variants) asset.
- `prefab_revert` (`prefab.revert`): restores prefab values and deletes added entities.
- `prefab_unlink` (`prefab.unlink`): turns members into plain entities, exposing nested instances
  (or unlinking them too with `recursive`).
- `prefab_refresh` (`prefab.refresh`): updates stale instances in one step (auto-run when showing a
  document with stale instances).
- **Details & selection:** linked root header shows colored icon (double-click opens prefab) plus
  Save variant, Apply changes, Unlink, Revert all (and Apply to base + "Variant of" on variants),
  preserving root placement. Clicking a member from outside selects the root (double-click selects
  member); once inside the instance, single-click selects members directly.

## Prefab document

Double-clicking a `.prefab` opens it in its own tab beside the scene (`Document.prefab`) with its
own history, family/variants menu, and [studio light](panels.md#studio-light) preview sunlight
(renderer-only, never alters entities/bounds/history). Saving rejects prefabs without exactly one
root (`Not_One_Root`).

## Overrides

- Override kinds: `field` (`Component.field` or `name`), `added`, `removed`, `turned`, `child`
  (entity added under a member). Turning off a member records an `added` `Disabled` component.
  Root `Transform` is placement, never an override.
- Overrides are derived on demand (`asset.scene_overrides_derive`, `prefab_overrides_of`) against
  cached bases (`Prefabs.bases` keyed by prefab + stamp) and written on flush.
- **Staleness:** an instance whose stamp differs from `prefab_stamp` (its prefab or a nested prefab
  changed) is `stale`; `prefab.refresh` updates members while keeping overrides, deleting nodes the
  prefab removed (with their added children). Missing prefab files mark the instance `missing` and
  leave it intact. Revert arrows: [inspector](inspector.md#reversion-and-review).

## Hierarchy of an instance

Anything created/pasted/moved under an instance becomes an added entity. Non-root members
(`prefab_member_locked`) cannot be deleted, reparented out of the instance, or made a new prefab
root (disable them instead; `scene.write` with `delete` disables members and fails on reparenting).
Duplicating a root creates a new instance; duplicating a member creates an added entity.

## Nested prefabs

A document holds only its top-level instances; inner instances live inside the outer prefab file
and are reconstructed via member `source` on Unlink and `prefab.inspect` (`links`). `prefab_apply`
propagates outward to enclosing prefabs; self-containing cycles fail with `Cycle`.

## Variants

A variant is an ordinary `.prefab` whose root is an instance of another prefab (its **base**,
detected by `asset.prefab_variant_base`, nestable to any depth). Creating a variant writes a clean
instance at the origin (1 undo step, not placed in the document). On a variant instance, Apply
writes to the variant; Apply to base writes to the variant then pushes those selection overrides to
the base (`Not_Variant` if not a variant), leaving variant-added entities on the variant.

## Errors

Failed component migration (`Out_Of_Memory` / `Rejected`) aborts inspector defaults, Apply, and
document capture before writing. API mapping (`Prefab_Error`): missing/invalid entity, path, id,
instance, or non-variant (`Not_Variant`) -> `INVALID_PARAMS`; all other failures -> `SERVER_ERROR`
([API](../../mirai-agent-api/references/methods.md#prefabs)).
