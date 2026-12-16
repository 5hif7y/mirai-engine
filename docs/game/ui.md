---
name: ui
description: HUD, main menu, pause, settings screens, world panels and keyboard focus of a Mirai
  game - .ui assets, UI_Screen, World_Widget, UI_Event, Focus_First, Graphics_Settings, options.
---

# Game UI

Imports: `gui "mirai:engine/gui"`, `render "mirai:engine/render"`, `save "mirai:engine/save"`.

**A new game already has the shell**: `game/shell.odin` (main menu, pause, graphics settings)
drawn by `assets/menu/main.ui` and `assets/menu/shell.ui`. The menu theme in `theme.ui`
holds the shared look and `tests/scenarios/shell.mirai` drives it. The `.ui` are the source: restyle
and extend them with [ui.write](ui/writing-ui.md); do not write another menu system.

## Map

- [Choose a UI tool](ui/capabilities.md) for player modes, clocks, camera views and prompts.
- [Race clock and journal](ui/pace.md) or [tactical HUD, console and discovery card](ui/look.md).
- Inline SVG icons, fields, tabs and split panes: [controls.md](ui/controls.md).
- Restyle the menus, add a page, a button or an option, apply and save settings:
  [menus-settings.md](ui/menus-settings.md).
- [HUDs, signs, world panels, mesh displays and minimaps](ui/hud-panels.md).
- [World markers, button signals and reactive HUDs](ui/feedback.md).
- Bars, arc gauges, images, action prompts and display fonts: [bars-images.md](ui/bars-images.md).
- [Styles, widgets and animations](ui/styles.md) and [display effects](ui/display-effects.md).
- A grid of slots, an inventory, dragging with mouse or gamepad: [slots-drag.md](ui/slots-drag.md).
- Write a `.ui` (ui.write): [writing-ui.md](ui/writing-ui.md); translate: [texts.md](ui/texts.md).
- Computed values, records, local state and button actions: [expressions](ui/expressions.md).
- Check a screen without playing it by hand: [testing](testing.md#ui-and-menus).
- [Screens](#screens), [Events](#events), [Focus](#focus).

## Screens

A screen is an entity with a `UI_Screen`; its `.ui` binds paths to components of that entity or
to storages. Game code can [build widgets](ui/expressions.md#custom-widgets) during layout or
[paint a canvas](ui/hud-panels.md#custom-drawing) after layout.

```odin
hud:=gui.UI_Screen{asset=hud_id}                              // Passive: draws, takes no input
menu:=gui.UI_Screen{asset=shell_id,order=10,input=.Modal}     // over the HUD, frees the pointer
```

- `input`: `Passive` (HUD), `Menu` (navigation, keys, actions), `Modal` (as Menu; the seats it
  covers get no actions and the pointer shows). A higher `order` covers a lower one.
- Set `bind_visible` on the root. When all roots hide, input and pause are released immediately.
  Hiding the entity also hides the screen. Disabling the component removes it at once.
- `back=true` makes Escape or East report `Back` while it is on top.
- `pause=true` on a `Modal` screen stops the clock while it shows, unless in a network session.
- A free cursor: [Mouse](ui/menus-settings.md#mouse); its shape and image: [cursor](ui/cursor.md).

## Events

For a game action, bind a button to an enum field of a storage. For instance, the template's
Exit button uses `"set":{"Shell.action":"Exit"}`. Consume the request once
in a frame step and reset it to `.None`. The handler stays valid when the button is renamed.
A button that only changes pages writes the page field with `set`.

A step reads item, drag and component events through `core.Ref(gui.UI_Events)`. Read events in a
frame step if the clock can stop. Pass `^gui.Gui` to check a name against the interface.

- Controls commit to writable storage and component fields before reporting `Changed`.
  Read the event for side effects. For a numeric edit, `event.previous` holds the value before
  the write. See [binding permissions](ui/expressions.md#writing-game-data).
- `gui.menu_pressed(events)` is the `menu` action (Escape, Start, rebound in `Input_Settings` like
  any other) when no interface used that Escape: what opens and closes a menu.

## Focus

Keyboard and gamepad move a ring over the controls. The first control of each page takes the
focus when the page shows (not inside a `List`), so Enter works without the mouse; a node with
`Focus_First` in its `flags` takes it instead. `Wrap_Y` on a column wraps the focus.
`gui.focus(requests,entity,"node")` (a `gui.UI_Requests` storage) moves it from code.

## Pitfalls that fail silently

- A path that names a component or field the game lacks hides the whole screen; the reason is a
  problem `gui.bind` in `engine.diagnostics`. A `.ui` that does not load is `gui.asset`.
- More screens than fit leave out the lowest `order` (`gui.overflow`): hide the unused ones.
- An open editor picks up rewritten `.ui` files at its next call.
