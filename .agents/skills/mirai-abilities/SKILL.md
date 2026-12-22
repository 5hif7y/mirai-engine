---
name: mirai-abilities
description: Attacks, combos, dashes, blocks, spells, guns, hit reactions, health and damage in
  Mirai with the `abilities` plugin (GAS-like) - ability and kit records, attributes, effects,
  statuses, hitboxes, rays, weapons, cooldowns, input buffer. Use to build them, or when an
  ability does not start.
---

# Mirai abilities

`abilities` is an optional plugin (runtime and editor) over `physics` and `animation`. An ability
is a row of game data. The runtime evaluates the compiled sheet against the user's start tick,
own clock and active clip spans.

## Map

- The sheet (input, requirements, costs, timeline windows, hitboxes, moves, cues) and the kit:
  [sheets](references/abilities.md#sheets).
- Which ability starts (candidates, input buffer, cancel windows, interrupts, priority, `next`):
  [selection](references/abilities.md#selection).
- Statuses, attributes, modifiers and effects (damage, knockback, a reaction, damage over time,
  stacks, cleanse, immunity, scaling by the source):
  [attributes and effects](references/abilities.md#attributes-and-effects).
- Events, animation, layered moves, hitboxes against physics and a weapon drawn into the hand
  (`Ability_Held`): [what it asks of others](references/abilities.md#what-it-asks-of-others); fast
  dashes and swings that sweep between ticks: [selection](references/abilities.md#selection).
- Hitscan weapons: ray hitboxes, pellets and spread, hit zones and headshots, self hitboxes (a
  reload), recoil kicks, the muzzle cue and a weapon wielded as a user of its own:
  [rays and weapons](references/abilities.md#rays-and-weapons); the zones themselves:
  [animation](../mirai-animation/SKILL.md).
- Network, rollback, replicas and the lag compensation of rays:
  [network](references/abilities.md#network).
- `abilities.inspect`, `abilities.check`, `abilities.use`, and authoring with `records.*`:
  [API](references/abilities.md#api).
- Rows of game data, `core.Record`, `@(names)` and `@(name_bits)`:
  [core](../mirai-core/SKILL.md); the animation an ability plays (an action of the `.character`,
  `play`): [animation](../mirai-animation/SKILL.md); layered moves and the `Character`:
  [physics](../mirai-physics/SKILL.md); input actions and seats:
  [control](../mirai-gameplay/references/control.md#actions).

## Workflow

1. The game declares its names in code: statuses (`STATUS_STUNNED :: abilities.Ability_Status(1)`),
   tags (`Ability_Tag`), attributes (`Ability_Attribute`, 0 is none) and cues (`Ability_Cue`).
2. Make tables of rows of the plugin's types (`records.create` with `rows_of` `Ability` or
   `Ability_Kit`) and write the rows with `records.add` and `records.set` (or a CSV with
   `records.import`): one `Ability` per technique and one `Ability_Kit` per weapon or character.
   Then `abilities.check` until it returns no problems.
3. Give the character an `Ability_User` with its kit and attribute entries; the seat that drives
   it fires the inputs. The animation of each ability is an action of the `.character` of its
   `Animation`.
4. Sounds and particle births are data: `on_begin` of a window and `on_hit` of an effect
   (`audio.Cue`, [cues](../../../docs/game/audio/cues.md)). The game reacts to `Ability_Events`
   for the rest (cue ids for a camera shake or a decal; `Depleted` for death or a broken weapon)
   and asks through `Ability_Requests` (`ability_use`, `ability_cancel`, `ability_effect`,
   `ability_kit_set`).
5. In Play, `abilities.inspect` says what runs, what is open and what blocks each candidate.

## Invariants

- **No state machine and no transition graph.** What may follow an ability is decided by its open
  cancel windows and by the kit's interrupts against the tags of the candidate, and the highest
  priority wins. `next` only adds one candidate when an ability completes. When an input counts
  (`input.after`) and whether it waits (`input.wait`) are data of the sheet: the game does not watch
  inputs to ask for the next technique.
- **One ability runs per user.** A weapon is a user of its own (`Ability_Wielded`) that runs beside
  its wielder's.
- **Sheets are game data outside the `World`**: Play and rollback copy only the rows of the users.
  Times are seconds in data and ticks at run time.
- **One writer.** `abilities_step` writes `Ability_State`, `Ability_Tracking` and `Ability_Local`;
  everything else asks through `Ability_Requests`.
- **Rows are split by who can work them out.** `Ability_User` is authored. `Ability_State` and
  `Ability_Tracking` replicate and are written only on a change, so a steady tick sends nothing.
  `Ability_Local` (statuses, current values, own time, buffer, hits) is worked out at each end and
  never sent. Saves and the world hash include it, so resuming a window does not hit twice.
- **Phases compile once** into windows (`sheets_refresh`); never add a phase cursor to a user.
- **Read attributes with `ability_value`**, which also answers before the local row exists. The UI
  reads the same through `@ability.<attribute>` and `@ability.max.<attribute>`.
- **The end that decides an entity runs its abilities** (`core.owned`): a client predicts its own
  character, the server decides what hits others.
- **One-shot presentation is a cue of the sheet** (`on_begin`, `on_hit`); the plugin never imports
  `vfx`. Slow motion (`core.Own_Pace`) and gravity are of the game and of locomotion.
- An invalid sheet, kit or effect never runs and is a problem of its user (`abilities.*`);
  `abilities.check` gives the same text.

## Verification

- Types: `mirai check plugins/abilities/runtime` and `plugins/abilities/editor`
  (`-collection:plugins=plugins`).
- Runtime tests: `mirai test plugins/abilities/runtime` (`abilities_test.odin`, `rays_test.odin`,
  `movement_test.odin`).
- Lag compensation: `mirai test plugins/abilities_multiplayer/runtime`.
- Recipe smoke: `mirai play test templates/game --rollback`.
- Live RPC (`abilities.check`/`inspect`/`use`): build `demo` editor and run in a Play session on a
  sandbox copy.
