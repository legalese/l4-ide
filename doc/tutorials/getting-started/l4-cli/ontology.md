# l4 ontology

Prints the types in a file and its imports, and who must, may or must not do what, as JSON. Use it to build a diagram, a form or a data model from your rules.

```bash
l4 ontology FILE
```

To look at this rather than process it, open the **Data Model** tab of the L4 sidebar in VS Code, which draws the same information.

## Example

[lts-list-example.l4](../../../reference/regulative/lts-list-example.l4)

With [jq](https://jqlang.org), list each party's duties:

```bash
l4 ontology lts-list-example.l4 |
  jq -r '.actors[].actors[] | .name as $who | .clauses[] | "\($who) \(.modal) \(.eventName), within \(.due)"'
```

```
Seller MUST delivery, within 3
Buyer MUST payment, within 7
Buyer MUST payment, within 14
```

Or the types:

```bash
l4 ontology lts-list-example.l4 | jq -r '.types[] | "\(.name) (\(.kind)): \([.cases[].name] | join(", "))"'
```

```
Person (enum): Seller, Buyer
Action (enum): delivery, payment
```

## What it holds

| Key       | What it holds                                                                                         |
| --------- | ----------------------------------------------------------------------------------------------------- |
| `modules` | the file and the files it imports                                                                     |
| `types`   | each `DECLARE`d type, with its fields or choices and the line it is on                                |
| `actors`  | each party, with its duties: `MUST`, `MAY` or `SHANT`, the action, the deadline and the line it is on |

Items refer to each other by `id`: an actor's `type` is the `id` of a type.

## Exit status

| Status | Meaning                                                    |
| ------ | ---------------------------------------------------------- |
| 0      | the JSON is written                                        |
| 1      | the file has an error, or a file it imports cannot be used |

## Related pages

- [DECLARE](../../../reference/types/DECLARE.md) and [PARTY](../../../reference/regulative/PARTY.md): how to write types and parties
