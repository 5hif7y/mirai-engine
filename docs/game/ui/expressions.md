# Expressions and local state

Use expressions in `bind_visible`, `bind_disabled`, `bind_selected`, displayed `bind_text` and
read-only `bind_value` on Progress, Switcher, List or Popup. A control that writes a value needs
one writable path. Inside `text` or `bind_format`, put an expression in braces and an optional
format after its last colon.

```json
{
  "state": {"open": true, "tab": 0},
  "nodes": [
    {"kind": "Checkbox", "name": "toggle", "bind_value": "$open"},
    {"kind": "Text", "text": "Tab {$tab + 1:0}", "bind_visible": "$open && $tab >= 0"},
    {"kind": "Button", "text": "Next", "set": {"$tab": 1}, "bind_disabled": "!$open"}
  ]
}
```

Each use of a widget starts with its own `state`. Bindings and `set` actions supplied by the
caller read the caller's state. Names start with a letter or underscore and
can also contain digits. Values are booleans, numbers or strings of up to 255 UTF-8 bytes.
A `Button` can `set` one or more local or storage fields to matching scalar values. Use a
member name for an enum. Keep game component changes in the game loop.

Usual precedence applies to parentheses, unary `!` and `-`, `*`, `/`, `+`, `-`, comparisons
(`<`, `<=`, `>`, `>=`, `==`, `!=`), `&&`, `||` and `condition ? yes : no`. Division by zero gives
zero. Use `true`, `false`, numbers, quoted strings or a matching enum member such as
`Shell.page == Menu`. Use `.len` for element counts or a string's byte length. Each expression
can use up to 256 instructions and 24 levels of nesting.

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
