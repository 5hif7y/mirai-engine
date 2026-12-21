# std/serial

Binary streams, schemas, migration, paths, references and JSON guided by a schema.

- **Reading never leaves its input:** the first read that does not fit sets `failed` and the rest
  give zero. Writing past the end counts in `overflow`. A schema of a file is checked before
  anything walks its values. No input ends the process.
- **`Out_Of_Memory` is not an invalid file**: it can be tried again. Call `migration_destroy` also
  after a failure.

**Tags.** `mirai:"..."` of a field is read only by `field_tag`, for the schema, the inspector, undo
and the API. `label=` goes last, since it takes the rest. An unknown tag is an error that lists the
valid ones (`FIELD_TAGS`). `requires=Camera` on an `Entity` says what component it must have.

**Image.** What is stored is the memory of the value with padding and the rest of texts at zero, and
without its `transient` fields. If the layout is the same it is used in place.

**Migration.** From the struct of the file to that of the program:

- By name of the field, or by one it had: `mirai:"was=strength power"`. Those names travel in the
  file, so an older program also reads a newer one.
- A field without a source takes the default of its type. One without a destination is lost and
  listed (`Migration.removed`), as are those that do not convert.
- Numbers saturate. Enums and bit sets go by the name of the member. An integer with names keeps its
  number, except actions, whose numbers are generated and go by name.

**Paths.** `"a.b[2].c"`, and after a bit set the name of a member.

**Checking a value.** `value_check` names the first part a schema does not allow (not finite, out of
`min`/`max`, a reference refused). Use it with whatever comes from outside.

**Text.** Enums by name, bit sets as a list, ids in hexadecimal. What JSON cannot say has its own
form (`"nan"`, `"bits:0x…"`), so what was written is read back to the same bytes. When reading, a
missing field keeps what it had and an unknown one is an error. `text_error_message` is the text for
people.

**Unsized schemas** also take slices and strings, only in memory and as text: for the API and the
files of Mirai. `core:encoding/json` is for formats of others.
