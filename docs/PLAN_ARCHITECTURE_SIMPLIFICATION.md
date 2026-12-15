# Plan: Architecture and Ergonomics Simplification

Active execution plan distilled from real game ports (Subnautica, BO3 Origins, Fortnite/Katana),
direct source audits of Mirai, UE6 (`ue6-main`) comparisons and three independent adversarial
reviews.

**Status.** Wave 1, Wave 1.5, Pre-Wave 2 Gate and Wave 2 (Tracks 2A Animation, 2B VFX, 2C AI and
Navigation) are integrated on `integration/arch-simplification` with zero replay warnings.

---

## 1. Governing decisions

- **100% standard Odin.** No Odin compiler fork, no external scripting language, no `async` or
  coroutines (no function coloring, deterministic POD rollback preserved).
- **One system per job, measured modes allowed.** Keep one authoring format and API per domain.
  Distinct execution modes under that format (e.g. VFX `Stateless` vs `Stateful` layers) are
  allowed when each wins on measured cost, memory or determinism and selection is automatic.
- **Bounded declarative tables and small POD FSMs are allowed** where strictly the clearest model
  for a subsystem (e.g. animation Chooser tables, ability phases compiled onto `Ability_Window`,
  multi-step POD sequences in `Mind`). Visual node graphs, AnimGraphs and Blueprints remain banned.
- **Zero backward compatibility during this refactor.** Remove legacy converters and update
  in-repo consumers (`demo/`, `templates/`, tests) in the same task, and return a clear
  version-mismatch error on older assets. **Post-simplification policy.** Future kind version
  bumps ship a one-shot step in `cook/migrate`. Only `mirai migrate <project>` runs these steps
  for outdated assets. Ordinary opens and CLI commands never run a migration pass.
- **Single writer per workspace.** Offline CLI writes directly under a workspace lock only when no
  editor holds the project; when an editor session is open, mutations route through RPC with
  expected revision so undo history and Kai Live stay intact.
- **Strictly POD `World`.** No per-entity `[dynamic]` slices inside `World` tables/storages, no
  raw `proc` pointers inside `World`, and every `fixed` step writing `@(storage, host)` must guard
  on `time.resimulating`.
- **Scoped exception for legacy test pruning.** `AGENTS.md` keeps its strict test rule for daily
  work. Within this plan only, after `@(test_world)` generates the real runner and the rollback
  equivalence harness is green, orchestrators may delete brittle manual call-site unit tests
  (e.g. tests invoking steps manually with 20+ positional arguments) **only** when a stronger
  real-runner or contract test proves the same invariant.

---

## 2. Explicit non-goals (rejected designs)

Workers and orchestrators must **not** introduce any of the following:

- Delta-only binary `.scene` files (breaks self-contained loading, Kai single-file 3-way merge in
  `asset/scene_merge.odin`, single-file CLI queries and `serial.Migration`).
- A second VFX asset format or parallel backend for Stateless particles.
- Replacing `Mind` with a UE6-style heap/polymorphic `StateTree` (`FStateTreeInstanceStorage`).
- Splitting `.character` into three separate files on disk (keep one asset, separate CLI views).
- A generated Odin file referencing every file in `assets/` (breaks dead-asset stripping and
  forces DLL rebuilds on every texture edit).
- File-watcher live-sync competing with an open editor (destroys undo history).
- Blind percentage-based test deletion or deleting `Match_Sample` without benchmark evidence.

---

## 3. Execution waves and orchestration topology

| Wave | Scope | Topology | Parallelism |
| --- | --- | --- | --- |
| **Wave 1** | **1A:** Remove legacy asset conversion, Core & Worldgen fixes.<br>**1B:** Prefabs, Scenes & fast single-writer CLI. | 1 Neon orchestrator + Astra 6.3 workers (blocks 1A then 1B on integration branch). | Sequential foundation (all later tracks depend on it). |
| **Wave 1.5** | **Gameplay & Save:** Input, `Interactable`, `UI_Bind_Provider`, `abilities`, `locomotion`, `engine/save`. | 1 Neon orchestrator + Astra 6.3 workers on top of Wave 1. | Sequential before Wave 2 so locomotion, abilities and save contracts settle first. |
| **Wave 2** | **2A:** Animation.<br>**2B:** VFX.<br>**2C:** AI & Navigation. | 3 Neon orchestrators in 3 isolated worktrees, each with Astra 6.3 workers. | Fully parallel across disjoint packages; GPU turns coordinated per machine. |

---

## 4. Wave 1 — Foundations, Prefabs and Fast CLI

### Block 1A: Asset versions, Core and Worldgen

**Owned paths:** `core/`, `cook/build/`, `tools/mirai/`, `editor/editor.odin`,
`cook/author/command.odin`, `asset/`.

1. **Remove legacy asset conversion** (-5,035 LOC). Replace open-time upgrade hooks with a
   clear version-mismatch error (`expected vN, got vM`) when reading older binary assets. Update
   `demo/`, `templates/` and tests if any asset version changes.
2. **Fix shipped build draw/ui bug** in `cook/build/world.odin:377-385`: call `draws_read(&g, pkg)`
   inside `world_generate_world` so shipped games with dev plugins enabled never drop `@(draw)` or
   `@(ui)` callbacks.
3. **Fix systemic `World_Transform` 1-tick lag and cross-stage stale reads:**
   - Propagate dirty `World_Transform` subtrees at the close of `simulate` (before `react`,
     `animation_constraints`, `animation_place` and socket hitboxes).
   - Add a `worldgen` build-time lint detecting readers in an earlier `stage` than a writer unless
     explicitly opted in.
4. **Fix `@(require)` and staged/derived ergonomics:**
   - Advance `core.events_read` cursors **before** the `@(require)` early-return guard in
     `cook/build/world.odin:2680-2723`, and trigger `@(require)` as *active-or-dirty*
     (`count(T) > 0 || len(T.gone) > 0`) so last-entity cleanup runs once then costs zero.
   - Add read-only value-returning `core.peek(t, e) -> (T, bool)` (does not dirty `stamps`, no
     dangling pointer after `add`, handles `remove` accurately).
   - Materialize required `@(component, derived)` companion rows during the `settle` that adds the
     source component (eliminates tick-0 zero bugs like `Ability_Local`).
5. **Simplify `worldgen` attributes and enforce POD/rollback invariants:**
   - Replace the 7 lifecycle hook attributes (`copy`, `copy_kept`, `swap`, `diff`, `free`, `reset`,
     `save_prepare`) with naming conventions (`<snake>_copy`, etc., matching `NAME_DEFAULT`).
   - Remove `presentation` (0 uses), `mind` and `act`; unify the persistence/copy/replication
     matrix (`derived`, `host`, `keep`, `persist`, `transient`) into one clear lifecycle class.
   - Add `worldgen` checks forbidding `[dynamic]` per-entity slices inside `World` tables/storages
     and requiring `time.resimulating` guards on `fixed` steps writing `@(storage, host)`.
6. **Real `@(test_world)` runner and generic rollback harness:**
   - Make `@(test_world)` emit real generated `loops`/`steps` so tests stop invoking steps manually
     with positional argument lists.
   - Add a generic per-tick `World` hash comparison (straight run vs forced rollback) to
     `mirai play test`.

**Proving checks (1A):** `mirai check`, `mirai test core --no-gpu`,
`mirai test cook/build --no-gpu`, `mirai build editor`, `mirai play test`, plus regression tests
proving shipped `@(draw)`/`@(ui)`, `core.peek` after `add`/`remove`, `@(require)` event cursors,
and zero `World_Transform` lag after `simulate`.

### Block 1B: Prefabs, Scenes and Fast Single-Writer CLI

**Owned paths:** `asset/`, `cook/prefab/`, `cook/author/`, `tools/mirai/`,
`editor/documents.odin`, `editor/kai.odin`, `host/assets_watch.odin`, `engine/scene/`.

1. **Stable entity IDs in `cook/prefab/prefab.odin:93`:** derive `own` entity IDs from a stable
   hash of the node path instead of array index `i+1` so reimporting/reordering GLB/FBX nodes never
   corrupts prefab overrides.
2. **Separate `.prefab` from `.scene`:** distinct extension and asset kind sharing the same
   internal columnar serialization, keeping self-contained resolved values + `TABLE_OVERRIDES` +
   `stamp` + Kai 3-way merge (`asset/scene_merge.odin`). Update `demo/` and `templates/`.
3. **Build-time `spawn` validation and folder-prefix cook roots:** fail `mirai generate`/build if a
   literal passed to `scene.spawn` is not a `.prefab`; infer folder cook roots from the static
   prefix of dynamic format paths containing `%` (or emit an actionable build error).
4. **Delete the 7 hand-copied mirror structs in `cook/prefab/prefab.odin:201-224`:** inject typed
   `Prefab_Decorator` hooks from `plugins/*/editor` via `World_Info`/`author` and report missing
   decorators explicitly instead of silently omitting plugin data.
5. **Fast zero-DLL offline CLI + single-writer routing:**
   - `mirai scene` (including `.prefab`), `ui`, `records` and `texts` support offline authoring
     without an editor. Scene reads and edits refresh missing or stale `world_schema.bin` from
     source without compiling the game. Source metadata and `.mirai/registry.idx` let batches
     reuse unchanged layouts and asset entries. Unrelated syntax errors do not block edits.
     Use `mirai rpc` with an open editor for visual VFX (`.particle`) and animation (`.character`).
   - Enforce single writer per workspace: if an editor session holds the project, CLI mutations
     route through RPC with expected revision (entering undo history as one step); otherwise CLI
     acquires a workspace lock and writes offline.
6. **Unify the double recursive file-watcher** (`host/assets_watch.odin:36` and
   `editor/kai.odin:247`) and eliminate destructive undo-wiping reloads in
   `editor/documents.odin:104-114`.

**Proving checks (1B):** `mirai check`, `mirai test asset --no-gpu`,
`mirai test cook/prefab --no-gpu`, `mirai test cook/author --no-gpu`,
`mirai test editor documents_test.odin prefabs_test.odin --no-gpu`, `mirai scene check`, offline
CLI batch query/patch smoke test while game code has a deliberate compile error, and live RPC
routing test verifying undo preservation when an editor session is open.

---

## 5. Wave 1.5 — Gameplay and Save

**Owned paths:** `engine/input/`, `engine/scene/interaction.odin`, `engine/gui/`, `engine/save/`,
`cook/author/ui_bindings.odin`, `plugins/abilities/`, `plugins/locomotion/`.

1. **`Interactable` raycast-first via `core.World_Queries`:**
   - For `mode == .Look`, run one probe/raycast against `core.World_Queries` up to `max_reach` and
     walk `Parent` for `Interactable` (uses physics BVH and real colliders without `engine/scene`
     importing `physics`). Keep spatial lookup for `mode == .Proximity` or collider-less targets.
   - Move `Interaction_Providers` out of `World` into `@(storage, host, by_world, shared)` so no
     raw `proc` pointers live in `World`.
2. **Semantic `UI_Bind_Provider` (`abilities`/`inventory` <-> `.ui`):**
   - Expose a generic host-side semantic binding provider registry in `host`/`engine/gui`
     (`@ability.health`, `@ability.cooldown.<name>`, `@inventory.<slot>`) implemented by plugins
     so `.ui` binds cleanly without `engine/gui` importing any plugin or `path_walk` breaking on
     indexed arrays like `Ability_Local.values[8]`.
3. **Declarative phases in `abilities`:** model multi-phase ability sequences (startup, active,
   recovery, cancelable) as chainable sections compiled directly onto `Ability_Window` (single
   runtime representation, no second timeline engine).
4. **Input context hygiene:**
   - Add a lint/check flagging duplicate bindings across two actions inside the same
     `Input_Context`.
   - Allow same-tick context activation/deactivation without waiting 1 tick for `stage="begin"`.
5. **`Layered_Move` completeness:** add deterministic `priority` tie-breaking and
   `Finish_Velocity` policy (preserve, clamp, zero) matching UE6 Mover ergonomics, ensuring fields
   survive prediction and rollback cleanly.
6. **`engine/save` state integrity:** audit and persist required runtime fields of
   `Locomotion_State`, `Input_Contexts` and `Action_Runtime` (`save_prepare`) so saving and loading
   mid-vehicle, mid-dash, mid-mantle or mid-action restores consistent gameplay state.

**Proving checks (Wave 1.5):** `mirai check`, `mirai test engine/input engine/scene engine/gui
engine/save plugins/abilities/runtime plugins/locomotion/runtime --no-gpu`, `mirai build editor`,
`mirai play test` (with rollback hash check), plus a save/reload round-trip test during active
locomotion/ability states.

---

## 6. Wave 2 — Three parallel domain tracks (Neon + Astra 6.3 worktrees)

All three tracks branch from the integrated Wave 1.5 tip and run in parallel in isolated worktrees.
Each track may apply the scoped legacy-test pruning exception once its real-runner and contract
tests pass.

### Track 2A — Animation

**Owned paths:** `plugins/animation/`, `plugins/animation_physics/`, `std/anim/`.

1. **Lightweight declarative `Chooser` (~120 LOC):** add bitmask/range selection rows (`mode`,
   `tags`, `speed`, `angle` -> locomotion DB or clip) inside `.character` (keep 1 asset file on
   disk, expose separate `locomotion`, `chooser/actions` and `rig` views in CLI).
2. **Generational serial on action `stop`:** replace name-based cancellation races in
   `plugins/animation/runtime/actions.odin:164-185` with a `World`-owned generational serial
   (matching `Attach_Asked.serial`) so stopping an older action never kills its replacement.
3. **Locomotion-derived grounding + span overrides:**
   - Drive `animation_physics/runtime/grounding.odin` from locomotion state
     (`standing && mode != .Swimming && mode != .Flying`) with smooth blend-in on landing instead
     of hard `0/1` overwrites.
   - Add `.Grounding` and `.IK` to `Suppressed_Layer` (`actions.odin:28`) as explicit per-span
     overrides.
4. **Automatic `mantle -> motion_warp` link:** wire ledge/mantle target handoff automatically so
   games do not duplicate warp wiring per character.
5. **Rollback POD & readability cleanup:**
   - Replace per-entity `[dynamic]` slices in `Action_State.windows` (`actions.odin:238`) and
     `Motion_Instance` (`motion_warp.odin:84-85`) with bounded fixed arrays or flat world pools.
   - Group `animation_sample`'s 31 parameters (`profiles.odin:325-337`) using `@(params)`.
   - Keep `Match_Sample` unless benchmarked coverage shows it wins on nothing.

**Proving checks (2A):** `mirai check`, `mirai test std/anim plugins/animation/runtime
plugins/animation_physics/runtime --no-gpu`, rollback equivalence test with active actions/warps,
zero-alloc snapshot check on `Action_State`/`Motion_Instance`, and grounding-during-swim/emerge
regression test.

### Track 2B — VFX

**Owned paths:** `plugins/vfx/`.

1. **Remove duplicate reflection and authoring bloat:** delete the manual `fields.odin` reflection
   file under `plugins/vfx/runtime/effect/` (255 LOC) and route editing through
   `asset.value_leaves` / `serial.value_slice`; simplify `plugins/vfx/editor/api.odin`.
2. **Standard data-driven modules in the uber-shader:** add 6-8 common composable behaviors
   (vortex, orbit, curl noise, radial burst, ribbon fade/taper, velocity align, drag/damping,
   sheet flipbook) so typical effects stop spawning dozens of custom `//! mirai vfx` shaders.
3. **Rollback safety and audit hygiene:**
   - Guard `particles_tick` (`vfx.odin:175-213`) against `time.resimulating` before mutating
     `Particle_Sync`.
   - Add an audit rule in `plugins/vfx/editor/audit.odin` reporting zombie layers (0 births or
     0 pixels rendered).
4. **Unified per-layer `Stateless` analytical mode:**
   - Under the **same `.particle` format, modules and renderer**, evaluate eligible layers
     analytically as `f(t, seed)` automatically by default (zero simulation pool slots, O(1)
     pre-warm and instant scrubbing).
   - Auto-promote a layer to `Stateful` GPU simulation whenever it enables collisions, positional
     force/fluid fields (`Particle_Medium`), world-space moving trails/ribbons, sub-emitters or
     stateful custom programs.
   - Document measured frame time, pool memory and pre-warm gains via `mirai bench` at track close
     (holding the GPU turn).

**Proving checks (2B):** `mirai check`, `mirai test plugins/vfx/runtime plugins/vfx/editor
--no-gpu`, GPU validation + `mirai bench` comparison (Stateless vs Stateful) on a GPU turn, and
audit regression test catching zombie layers.

### Track 2C — AI and Navigation

**Owned paths:** `plugins/behavior/`, `plugins/navigation/`, `std/ai/`.

1. **Upgrade `Mind` POD without leaving flat data:**
   - Add typed per-mind memory overlay over `[MIND_WORDS]u64` with `#assert(size_of)` plus typed
     `Entity` references that remap automatically across prefab instantiation and save/load
     (`minds.odin:508`).
   - Add clean POD multi-step sub-sequences for ordered tasks (move -> use Smart Object -> wait)
     inside `Mind` without heap containers.
   - Compute detailed `explain` factor breakdowns **on-demand** in a `@(storage, host, by_world)`
     debug storage for the inspected entity (never bloating `Mind` rollback snapshots).
2. **Composable 3D viewport debug overlays:** replace exclusive inspection view modes in
   `plugins/behavior/editor/view.odin:44` with composable overlay flags so humans and agents can
   inspect NavMesh, Perception cones, Smart Object gizmos and active paths/targets simultaneously.
3. **Reliable `Navigation_Bake` and defaults:**
   - Move `Navigation_Bake` from a loose entity component (`bake.odin:23-29`) to a scene-owned
     sidecar asset cooked during build/cook.
   - Report an explicit `nav.bake_mismatch` `core.Problem` in `bake_read` (`bake.odin:234-253`)
     whenever tiles are rejected for setting/filter mismatch (never return silent success).
   - Default `Navigation_Settings.resident` (`navigation.odin:114`) to a bounded active radius
     around players/streaming focus instead of `0` (rebuild entire world at runtime).

**Proving checks (2C):** `mirai check`, `mirai test std/ai plugins/behavior/runtime
plugins/navigation/runtime --no-gpu`, prefab/save entity-remapping test for `Mind` memory,
`nav.bake_mismatch` rejection test, and `explain` factor-breakdown test.

---

## 7. Integration close (after Wave 2)

1. Merge Tracks 2A, 2B and 2C into the integration branch one by one (`mirai check`, touched
   packages `--no-gpu`, `mirai play test`, `mirai scene check`).
2. Run one clean GPU validation pass (`mirai render check --fast` + VFX `Stateless` vs `Stateful`
   `mirai bench` numbers + `demo` live play audit).
3. **Post-simplification baseline.** The `cook/migrate` registry starts empty. With the editor
   closed, `mirai migrate <project>` takes the writer lock and scans project assets once. It
   applies each older file's ordered steps in memory and writes only the final version. Tests
   cover an ordered v1 to v3 chain, a repeat pass with zero rewrites and version mismatches.
