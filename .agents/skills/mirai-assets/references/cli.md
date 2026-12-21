# `mirai asset`

Reads and edits any binary asset by the schema it carries, plugin ones included. Without arguments
it lists its subcommands. Results go to stdout and errors to stderr. It exits 0 done, 1 with
problems or differences, 2 misused.

## Subcommands

- **To look:** `info` (checks the hash), `ls` (broken, duplicated and missing), `dump`, `search`
  (text in paths, keys and values), `deps` (`--users` for who uses it) and `diff` (by key and field,
  not by position).
- **To verify:** `verify` checks structure, dependencies and the rules of each kind, and for scenes
  also what the game would read differently (`mirai scene check`). A `.ui` is checked whole only
  when it loads.
- **To weigh:** `audit <folder>` gives sizes, unused assets and repeated textures; `--roots` by
  scene, and `--why <path|id>` why something ships.
- **To edit:** `set` changes values, all or none, and never adds rows. `rm` refuses if something
  uses it; with a row, it removes that row. `unpack` and `pack` for the rest. In a project they need
  the editor closed: with it open, use its methods.
- **To export:** `export <file.tex> <out.png>`.

**A scene and a `.ui` are edited as their document**, by `mirai scene` and `mirai ui`, also offline:
`read`, `write` and `patch`, with `-` for stdin. A read filtered by `--entity`, `--name` or
`--component` serves to patch by id, not to write the whole. `--dry-run` says what would change, and
`--revision R` refuses if someone changed it before.

```sh
mirai asset set level.scene 'Light[@0x20].value.intensity=7.5' 'entities[@0x20].name=Lamp'
mirai asset set leaf.mat material.alpha_mode=Blend material.maps.normal.uv_set=1
```

A value is JSON of its type; from a shell texts, enums and ids go without quotes. In a struct, what
is not named stays.

## Paths

```text
mesh.bounds_min[0]                     one-row table: field and element
levels[1].triangle_count               row by position
entities[@0x1f].name                   row by key
Transform[@0x1f].value.position        row by the key of the row it refers to (the entity)
Light                                  whole table
Light[0]                               whole row
mesh.flags.Skinned                     a bit set member, as bool
```

After the row goes the column, except in tables with a single unnamed one. Keys are hexadecimal, or
text.

## Merge

`asset.document_merge` and `asset.scene_merge` merge three versions into ours, for Kai.

- Rows pair by key and values by field; a vector is one value. If only one side changed something,
  that wins.
- In a conflict ours stays and the [editor](../../mirai-editor/references/kai.md#conflicts) resolves
  it by field. Removing on one side what the other changed is a conflict.
- Without a base every difference is a conflict. A result that breaks the rules of its kind is not
  given: the whole file conflicts.
- In scenes, a child whose parent was removed goes to the root, and instances with a repeated id
  take another.

## Editing by `unpack`/`pack`

`asset.json` is the whole asset with its schema, and each large column a file beside it. Rows can be
added or removed. `schema` goes before `tables` and `rows` must match. Without changes it gives the
same bytes.
