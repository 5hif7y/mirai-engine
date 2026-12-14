# Menus, pause and settings

The game owns `Shell.page` (Menu, Pause, Playing). In the template the root of `menu/main.ui`
binds visibility to `Shell.page == Menu`, the root of `menu/shell.ui` to `Shell.page == Pause`
and the HUD to `Shell.page != Menu`. Pick the field, condition and member in the inspector or
set `bind_visible` in JSON. Use `mirai ui paths menu/main.ui main Visible Shell` for the members.

## Restyle

Edit the tokens and styles of `menu/theme.ui` to restyle all the screens that use them.
The widgets live beside the theme. See [widgets](styles.md#widgets).

## Add a page

Save the following patch as `audio.json`. It adds an Audio panel and a button before Quit.
The two operations succeed or fail together.

```json
[
  {"node":"Pause","insert":{"name":"Audio","kind":"Box","style":"dim","children":[
    {"name":"audio_panel","kind":"panel","heading":"Audio","width":420,"children":[
      {"name":"audio_back","kind":"button","text":"BACK","back":true}]}]}},
  {"node":"pause","before":"pause_quit","insert":{
    "name":"pause_audio","kind":"button","text":"AUDIO","navigate":"Audio"}}
]
```

```sh
mirai ui patch menu/shell.ui audio.json
mirai ui read menu/shell.ui --node Audio
mirai ui check
```

In an open editor, `mirai rpc ui.patch asset=menu/shell.ui patch=@audio.json` applies the same
edit as one undo step.

A local `Switcher` starts on the direct child named by `initial`. A button with `navigate` opens
another child of the nearest local switcher. A button with `back`, Escape or gamepad Cancel
returns to the previous page and restores focus to the button that opened it. At the first page
the screen handles Cancel. Choose one source for the current page, `initial` or `bind_value`.

Bind the switcher to `$page` and use `"set": {"$page": "Audio"}` to share the page with other
controls. Back restores the previous value. See the [example](expressions.md#page-history).

A game transition can bind a button to a storage field. For example, the Play button writes
`"choice":"Playing"` to `"bind_value":"Shell.page"`. The editor checks that member against
`Shell_Page`. The game still decides when to pause, restart a scene or exit.

## Add an option

One row of the document, no game code: a selector bound to a field of a setting
(`Graphics_Settings`, `Display_Settings`, `Audio_Volumes`, `UI_Preferences` or your own
`@(storage,setting)`) writes it, and the engine keeps it for the next run.

```json
{"name": "settings_light", "kind": "select_row", "label": "Light", "options": "Low=7|High=15",
 "bind": "Graphics_Settings.light_samples"}
{"name": "settings_aa", "kind": "select_row", "label": "Anti-aliasing",
 "options": "Off=off|TAA=taa", "bind": "Graphics_Settings.antialiasing"}
{"name": "settings_vsync", "kind": "check_row", "label": "VSync",
 "bind": "Graphics_Settings.vsync"}
```

`Label=Value` names what the option writes: a number, the name of a member of an enum, or text for
a text field. Omit options on an enum to list its members automatically. Explicit enum
options use member names even when values are sparse. Numeric fields take indices by default.
A boolean takes `true` or `false`. A button or radio uses a JSON boolean for a boolean field,
a member name for an enum and a number for a numeric field.
A selector shows an omitted enum member by name but never offers it as a choice. A control
[updates its bound field](expressions.md#writing-game-data) and reports `Changed`.

## Apply settings

From a frame step, `render.graphics_preset_apply(graphics,.Medium)` applies a preset.
Write individual fields of `Graphics_Settings` or `Display_Settings` for custom values.

`resolution`, `frame_limit`, `vsync`, `antialiasing` and `show_fps` do not count for a preset. No
setting stores the preset: `render.graphics_preset_apply` writes its fields, the fields written
after it stay on top, and `render.graphics_quality_of(graphics^)` gives the preset the fields are
at, `Custom` when a field was changed by hand. A selector bound to `Graphics_Preset.quality`
applies presets and follows manual changes automatically. The template offers
`"text":"Low|Medium|High|Ultra"`, so Custom is shown only when it describes the current fields.

`resolution` sets the line count, up to one pixel per point. Auto (0) defaults to a step below the
display (1080 draws 900, 4K 1440), `render.RESOLUTION_NATIVE` all; TAA or FSR shows them full size.
`render.graphics_views(graphics^,app.renderer)` gives the `rendered`, `shown` and `scaler`.

## Persist

The machine settings a settings page binds are kept by themselves, and a first run starts at the
preset the engine gives the machine. Choices that are the game's own go in a `@(storage,persist)`
struct of plain data ([core](../core/saves.md)).

## Pause

A `Modal` screen with `pause=true` stops the clock while it shows and gives it back when it hides.
The template enables pause on the Shell entity. The main menu has its own Modal screen, so the
world runs behind it. A network session keeps running even when the pause screen opens.
`scene.request_restart(scenes)` loads the scene again, which is how Quit to Menu starts over;
`scene.request(scenes,path)` loads another.

## Mouse

The engine captures the mouse while the seat with it drives a body whose look the mouse turns and
no `Modal` screen is up; a game does not call the window for it. For a free cursor, in the order
to try:

- Over gameplay for a moment: a `Modal` screen, the one way to free it while a body is driven.
- For good, a cursor game: leave the look without a mouse binding in `Input_Settings`, or let the
  seat drive nothing (`inp.release`, `inp.drive` to take the body back): no capture happens.
- A `Menu` or `Passive` screen leaves the mouse where it is.
- Its shape, an image of the game in place of the system's, or hiding it: [cursor](cursor.md).

## Troubleshooting

- Use `@(step="frame")` to handle actions while paused. Fixed ticks stop with the clock.
- `gui.switcher_page` means a visible Switcher has no child for the active name or index. Add the
  page or bind visibility so the switcher hides in that state.
- `gui.pause_modal` means the screen requests pause without Modal input. Set input to Modal.
- In a network game the template's Quit action leaves the game.
