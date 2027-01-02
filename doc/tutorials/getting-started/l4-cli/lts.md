# l4 lts

Shows where a contract stands: who owes what now, by when, and what happens if they do it or don't.

```bash
l4 lts FILE
```

It reads each [`#TRACE`](../../../reference/regulative/README.md#testing-with-trace) in the file: a contract, and what has happened so far.

## Example

A seller delivers on day 2. What now?

[lts-list-example.l4](../../../reference/regulative/lts-list-example.l4)

```bash
l4 lts lts-list-example.l4
```

```
`sale contract` — after 1 event, the clock stands at 2 (the #TRACE on line 23)
    PARTY Seller DOES delivery AT 2
  Standing: in progress.

  Owed now:
    - Buyer MUST payment OF 100 — due by 9 (7 from now)

  What would discharge it (the contract ends fulfilled):
    - Buyer does payment OF 100 now (at 2) → fulfilled

  What would move things along (neither ends nor breaches it):
    - nothing happens by 9 (the clock reaches 10) → then:
          · Buyer MUST payment 120 — due by 23 (13 from now)

  Next deadline: 9 (Buyer: payment OF 100)
```

[Tracking regulative state](../../../reference/regulative/lts-list.md) explains each part of the list.

## Common tasks

- **Ask "what if?"** Add an event to the `#TRACE`, such as `PARTY Buyer DOES payment 100 AT 5`, and run it again.
- **Keep the contract's file as it is.** Put your `#TRACE` in a new file that `IMPORT`s the contract, and run `l4 lts` on that one.
- **See a contract at the start,** before anything has happened. The rule must take no inputs:

  ```bash
  l4 lts lts-list-example.l4 --contract 'sale contract'
  ```

- **See every contract in the file at the start,** with no `#TRACE` needed. A contract that takes inputs is shown with sample values. No web requests are made, and a contract that needs one says so:

  ```bash
  l4 lts lts-list-example.l4 --all
  ```

- **See how it got here.** `--steps` adds what the contract did with each event.

- **See who can end it, and when.** For a contract that [`UNTIL` or `EXPIRES`](../../../reference/regulative/UNTIL.md) can end, **Owed now** also lists the act that ends it, and the last day:

  ```
    Owed now:
      - Alice MUST Pay OF Alice, `Ms Ng`, 1500 — due by 30 (30 from now)
      - Alice MAY `Hand back the keys` OF Alice — no deadline (this ends the part under UNTIL)
      - the last day — 100 (100 from now)
  ```

  For a [lasting duty](../../../reference/libraries/lasting.md) that is in order, look for a line such as `Alice MAY act — open until 100`: if nobody does anything, things stay in order until then. When things are out of order, such a line can be there too, but beside it stands what has to be done, or what is owed for the failure.

- **Find out whether it can still end well.** For a contract with more than one step to go, the list ends with **Looking further ahead**: the steps that complete it, and the step after which it is lost.

  ```
    Looking further ahead:
      - it can end fulfilled: Alice does pay now (at 0), then Bob does deliver now (at 0)
      - once nothing happens by 5 (the clock reaches 6), it can only end in breach
  ```

  If it says `whatever anyone does or leaves undone, it ends in breach`, nobody can keep the contract. Look for duties that contradict each other.

## Options

| Option                | What it does                                                                                                       |
| --------------------- | ------------------------------------------------------------------------------------------------------------------ |
| `--contract NAME`     | shows this rule at the start, instead of the file's `#TRACE`s; repeat it for more                                  |
| `--all`               | also shows every contract that no `#TRACE` runs, at the start                                                      |
| `--ahead N`           | how many situations to look at for **Looking further ahead** (40; 0 leaves it out)                                 |
| `--max-obligations N` | stops a contract that comes to have more than N duties open at once (10000)                                        |
| `--max-open N`        | the same number, as `l4 run` calls it; the smaller counts where both are given                                     |
| `--max-memory MB`     | raises or lowers together the limits on very large rules (500); see [Very large rules](README.md#very-large-rules) |
| `--steps`             | adds what happened at each event                                                                                   |
| `--json`              | prints the list as JSON; see [its keys](../../../reference/regulative/lts-list.md#json-output)                     |
| `--fixed-now TIME`    | sets the time that `NOW` and `TODAY` use                                                                           |

## Exit status

| Status | Meaning                                                                                                                          |
| ------ | -------------------------------------------------------------------------------------------------------------------------------- |
| 0      | the list is written, also when a contract is in breach or there is no `#TRACE`                                                   |
| 1      | the file or an import has an error (the contracts that don't use it are still listed), or `--contract` names no rule it can show |

## Related pages

- [l4 explore](explore.md): every position a contract can reach
- [l4 state-graph](state-graph.md): all the paths a contract can take, as a picture
- [Regulative rules](../../../reference/regulative/README.md): write a contract in L4
