# Tables

| Name    | Count | Note        |
|:--------|------:|:-----------:|
| apples  |     3 | crisp       |
| pears   |    12 | *ripe*      |
| plums   |     0 | `none left` |

A table with ragged rows:

| a | b | c |
|---|---|---|
| 1 |
| 1 | 2 | 3 | 4 |
| only one cell

Escaped pipes and inline formatting:

| Expression | Meaning            |
|------------|--------------------|
| `a \| b`   | a or b             |
| **bold**   | [link](#tables)    |
| &lt;tag&gt; | an entity          |

No leading or trailing pipes:

Left | Right
:--- | ---:
x | y
z | w

## Not a table

| missing delimiter row |
| still not a table |

- [ ] A task after the tables
- [x] Another task after the tables

| Task column | Done |
|-------------|------|
| [ ] not a task in a cell | no |
