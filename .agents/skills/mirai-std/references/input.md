# std/input

Package `mirai_input` (`import si "mirai:std/input"`): the types of devices and the map of actions
that `platform`, `core`, `engine/input` and `multiplayer` share. A game uses them through
[`engine/input`](../../mirai-gameplay/references/control.md#actions).

## Actions (`input.odin`)

- The host gives codes and axes and calls `input_update` once per tick. A press released between two
  calls is not lost: it gives `pressed` and `released`.
- Of several bindings the one of greatest magnitude wins. Those of a mouse (`input_bind_delta*`)
  have neither limit nor dead zone.
- A longer [chord](../../mirai-gameplay/references/control.md#chords) takes its keys from the
  shorter.
- `Action_State` is plain and goes into snapshots.

## Devices (`devices.odin`)

New keys go at the end of `Key`: their values are stored.
