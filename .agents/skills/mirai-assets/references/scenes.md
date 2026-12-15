# Scene

Tables (`asset/scene.odin`): `entities` (id, parent, sibling order and name), one per component
type named after the component, `scene` (`Scene_Info`), prefab instance/override tables if present,
and `off`. Any other tables are preserved as is.

- `entities`: `id` (`Entity_Id`, key), `parent` (`Entity_Id`, 0 = root), `order` (`u32`, sibling
  order) and `name` (`[64]u8`, text).
- Component tables: identified by `name_hash`; columns `entity` (`u32`, increasing row index in
  `entities`) and `value` (0 bytes for tags). Matching layouts load by block copy.
- `scene` (`Scene_Info`: next id counter) and optional `Prefab_Instance`, `Prefab_Member` and
  `overrides` tables.
- `off`: `Component_Off {entity, component}` for individually disabled components (absent means all
  on; disabling a whole entity uses the `Disabled` component). Scene-wide settings (sky, sun, rules)
  are ordinary entity components.

`asset.Scene` is the editable document, independent of `World`:

- `Scene.stamp` is the content hash of the file it was read from or last written to (0 = none).
- `scene_get` migrates differing component layouts on read; `scene_set` writes in the file's layout.
  Raise [`SCENE_VERSION`](formats.md#versions) when field names cannot express a layout change.
- Removing a component or entity drops its `off` entries; `engine/scene` preserves disabled state
  across load/save.
- `scene_view` is the copy-free load view (validates row ranges and ordering); `scene_view_check`
  checks unique ids, existing parents and cycle-freedom.

## Prefab

A `.prefab` (`KIND_PREFAB`, `PREF`) has exactly one root; a `.scene` (`KIND_SCENE`, `SCEN`) is a
level even with one root. Extension and header kind must match. Both share `SCENE_VERSION`,
`asset.Scene`, columns and `scene_merge` rules.

- `scene_init` takes `kind=KIND_PREFAB` for prefabs; `scene.capture` keeps `previous`'s kind;
  `prefab_refused` enforces root count before authoring.
- `registry_prefab` reads the registry kind; `asset_prefab` checks an open asset; `prefab_root`
  checks only the hierarchy.
- Linked instances live in documents; runtime copies spawn into running worlds
  ([running scenes](../../mirai-gameplay/references/libraries.md#scene)). `Scene_Reference` targets
  a level.

## Prefab instances

Documents store effective values on every entity so a scene loads without opening its prefabs. An
instance (`asset/prefab.odin`) consists of two ordinary `@(component)` types declared in `asset`
(aliased as `scene.Prefab_Instance` and `scene.Prefab_Member`) plus the `overrides` table:

- `Prefab_Instance` on the instance root: prefab `Asset_Id` and `stamp` (resolved content hash at
  last update; 0 = unknown). Runtime-spawned copies carry `Prefab_Instance` with stamp 0 and no
  `Prefab_Member`; documents never store unlinked roots (`scene.capture` omits them), and saved
  games store no instances.
- `Prefab_Member` on every entity placed by the instance (including its root): root `Entity_Id` and
  `source` (plain integer, not `Entity_Id`, so document remapping leaves it untouched).
- `scene_instantiate` copies prefab entities with fresh ids, remaps internal references and clears
  external ones.
- `Override` rows record member differences against the prefab (`value` stays in the entity's
  table): `Field` (component + path; `""` = whole component; `component` 0 + `"name"` = entity
  name), `Added`, `Removed`, `Turned` (disabled state), and `Child` (an entity added under a member;
  not a member itself, and the only hierarchy change allowed — members are never reparented or
  deleted, only turned off with `Added` `Disabled`).
- `scene_instance_update` brings members in line with the prefab except overridden fields and
  updates `stamp`. Root parent, order and placement (`INSTANCE_PLACEMENT`) stay with the instance.
  When a prefab removes a member, any `Child` added under it reparents to the nearest surviving
  member (counting `reparented`), never deleted. Leaf diffing (`value_leaves`, `overrides_mark`,
  `override_keep` in `asset/overrides.odin`) is shared with [imported
  materials](kinds.md#what-was-imported-and-what-was-changed).
- Documents hold only the instances they directly place; nested prefab entities are members of the
  outer instance. `scene_instance_unlink` restores inner instances by `source` with their overrides.
- Newly added prefab members get a deterministic id from `(root_id, source)` across all loaders.
- `scene_overrides_derive`, `scene_overrides_apply`, `scene_child_apply` and `scene_child_revert`
  implement override derivation, applying/reverting overrides and promoting/removing added children
  on `asset.Scene`. Editor UI, gestures and undo semantics live in
  [editor prefabs](../../mirai-editor/references/prefabs.md).

## Resolution against the current prefab

A prefab's stamp is its **resolved** content hash: its file hash when all nested instances are
current, otherwise the hash a resolved save would produce. An instance is stale when its `stamp`
differs. Every consumer computes the identical stamp from the same files.

- `Prefab_Resolver` reads each prefab once via `Prefab_Files` (`Registry_Prefabs` from a registry;
  `engine/scene` from `host`'s cache).
- `resolver_check` inspects only `Prefab_Instance` for current prefabs (`Current`), resolves stale
  ones (`Stale`) to obtain their resolved stamp, and detects cycles (`Checking`). Instances of
  missing prefabs or non-prefab scenes stay as is.
- `scene_resolve` updates every stale instance and stamps it with the resolved hash (idempotent on
  re-run). Used by `engine/scene`
  ([running scenes](../../mirai-gameplay/references/libraries.md#scene)), cooking
  ([cooking](../../mirai-projects/references/build.md#asset-cooking)) and the editor
  ([prefabs](../../mirai-editor/references/prefabs.md)).
