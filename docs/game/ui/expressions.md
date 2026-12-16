# Expressions and local state

Use expressions in `bind_visible`, `bind_disabled`, `bind_selected`, `bind_variant`,
[`bind_watch`](feedback.md#reacting-to-a-value) and
read-only `bind_value` on Progress, Switcher, List or Popup. A control that writes a value needs
one writable path. Inside `text`, put an expression in braces and an optional
format after its last colon.

```json
{
  "state": {"open": true, "tab": 0},
  "nodes": [
    {"kind": "Button", "name": "toggle", "set": {"$open": "!$open"}},
    {"kind": "Text", "text": "Tab {$tab + 1:0}", "bind_visible": "$open && $tab >= 0"},
    {"kind": "Button", "text": "Next", "set": {"$tab": "$tab + 1"}, "bind_disabled": "!$open"}
  ]
}
```

Each use of a widget starts with its own `state`. Bindings and `set` actions supplied by the
caller read the caller's state. Names start with a letter or underscore and
can also contain digits. Values are booleans, numbers or strings of up to 255 UTF-8 bytes.
A `Button` can `set` one or more local, storage or component fields using expressions or literals.
Use enum member names in either branch of a conditional assignment, as in
`"set":{"Shell.page":"$ready ? Playing : Pause"}`. For an array of two to
four `f32` values, supply the same number of elements, as in `"set":{"Map.offset":[-5,23]}`. For RGB
and RGBA byte colors supply channels from 0 to 1, as in `"set":{"Light.color":[1,0.8,0.5]}`.

Usual precedence applies to parentheses, unary `!` and `-`, `*`, `/`, `+`, `-`, comparisons
(`<`, `<=`, `>`, `>=`, `==`, `!=`), `&&`, `||` and `condition ? yes : no`. Division by zero gives
zero. Use `true`, `false`, numbers, quoted strings or a matching enum member such as
`Shell.page == Menu`. Use `.len` for element counts or a string's byte length. Each expression
can use up to 256 instructions and 24 levels of nesting.

Use [plugin values](bars-images.md#plugin-values) such as `@ability.health` or `@inventory.0`
to display a value on the bound entity without exposing an array index in a component.

## Writing game data

Bind a control to a field on the screen entity, the entity selected by `UI_Screen.entity`,
the world widget entity or a storage. A list over an array or slice can edit its items too.

```json
{"kind":"Checkbox","name":"captions","bind_value":"Options.subtitles"}
{"kind":"Button","name":"reset","set":{"Options.quality":2,"Options.subtitles":true}}
```

`ui.paths` reports `Direct` for writable fields. Controls still report `Changed` after each
write. Numeric edits respect the field's `min` and `max`. Values outside the integer type or
enum members are rejected. A `Field` commits on Enter, Tab or loss of focus. Enter also reports
`Submitted` for editable fields. Shift+Enter adds a line in a multiline field.

A `List` bound to a component table can edit its rows. Inside the list, bind to the row field,
such as `gain`. A path through an entity, such as `Target.entity.Health.current`, edits that
entity. The engine checks the destination's ownership and skips writes to `core.Remote` entities.
Read-only fields and record lookups can display data and report `Changed`. A `set` requires a
writable destination.

## Records and text

A `Progress` bound to `Status.health / Status.most` uses a fraction. A zero maximum shows an empty
bar. The same expression works inside a label, for example
`"text": "Health {Status.health / Status.most:%0}"`.

Follow a `core.Record(T)` field to read the row. If a list element has an `item` reference,
use `"bind_image": "item.icon"`, `"bind_visible": "item.rarity >= 2"` or
`"text": "{t(item.title)}"`. The `t` function looks up a `core.Text` or a string key in
the player's language. Missing translations fall back to the source language, then the key.
The label updates when the record table, translations or language change.

## Page history

To let other controls read the page, declare local state and bind a `Switcher` to it.

```json
{
  "state": {"page": "Pause"},
  "nodes": [{"kind": "Switcher", "bind_value": "$page", "children": [
    {"kind": "Box", "name": "Pause", "children": [
      {"kind": "Button", "text": "Audio", "set": {"$page": "Audio"}},
      {"kind": "Button", "text": "Resume", "set": {"Shell.page": "Playing"}}
    ]},
    {"kind": "Box", "name": "Audio", "children": [
      {"kind": "Button", "text": "Back", "back": true}
    ]}
  ]}]
}
```

Here `$page` belongs to the menu instance. Back and Cancel restore the previous value.
`Shell.page` belongs to the game storage and changes when the player chooses Resume.

## Custom widgets

Use a `Custom` node for a layout built from runtime data. Set `draw` to the name of a game
procedure marked `@(ui="...")`. The node supplies a box, a private ID scope and a copy of its
bound data. Build regular widgets inside the box. They participate in focus and pointer input.

```json
{"kind":"Custom","name":"picker","draw":"levels","direction":"column",
 "bind_value":"Campaign.unlocked","width":160}
```

```odin
@(ui="levels")
level_picker :: proc(ctx:^ui.Context,node:ui.Draw_Node) {
    count,ok:=ui.draw_value(node,i32)
    if !ok {return}
    for i in 0..<clamp(count^,0,12) {
        if ui.button(ctx,ui.id(ctx,"level",int(i)),{label="Play",width=120,height=28}).clicked {
            node.click^={clicked=true,item=i}
        }
    }
}
```

Read the selection with `gui.clicked_item(events,screen,"picker")`. Keep all input data in
the binding and treat it as read-only. The screen can reuse its previous frame while idle.
The callback borrows its context, data and click output only for this call. Use distinct
procedure names across `Custom` and `Draw`. Run `mirai ui check` after building the project.
