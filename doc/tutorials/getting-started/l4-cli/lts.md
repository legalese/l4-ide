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
saleContract — after 1 event, the clock stands at 2 (the #TRACE on line 27)
    PARTY Seller DOES delivery AT 2
  Standing: in progress.

  Owed now:
    - Buyer MUST payment OF 100 — due by 9 (7 from now)

  What would discharge it (the contract ends fulfilled):
    - Buyer does payment OF 100 now (at 2) → fulfilled

  What would move things along (neither ends nor breaches it):
    - nothing happens by 9 (the clock reaches 10) → then:
          · Buyer MUST payment (EXACTLY 120) — due by 23 (13 from now)

  Next deadline: 9 (Buyer: payment OF 100)
```

[What is owed now: `l4 lts`](../../../reference/regulative/lts-list.md) explains each part of the list.

## Common tasks

- **Ask "what if?"** Add an event to the `#TRACE`, such as `PARTY Buyer DOES payment 100 AT 5`, and run it again.
- **Keep the contract's file as it is.** Put your `#TRACE` in a new file that `IMPORT`s the contract, and run `l4 lts` on that one.
- **See a contract at the start,** before anything has happened. The rule must take no inputs:

  ```bash
  l4 lts lts-list-example.l4 --contract saleContract
  ```

- **See how it got here.** `--steps` adds what the contract did with each event.

## Options

| Option             | What it does                                                                              |
| ------------------ | ----------------------------------------------------------------------------------------- |
| `--contract NAME`  | shows this rule at the start, instead of the file's `#TRACE`s; repeat it for more         |
| `--steps`          | adds what happened at each event                                                          |
| `--json`           | prints the list as JSON; see [its keys](../../../reference/regulative/lts-list.md#--json) |
| `--fixed-now TIME` | sets the time that `NOW` and `TODAY` use                                                  |

It also takes `--max-open`, `--max-steps`, `--eval-timeout` and `--max-eval-memory-mb`: see [Stopping a line that runs too long](run.md#stopping-a-line-that-runs-too-long).
It also takes `--max-memory-mb`.

## Exit status

| Status | Meaning                                                                        |
| ------ | ------------------------------------------------------------------------------ |
| 0      | the list is written, also when a contract is in breach or there is no `#TRACE` |
| 1      | the file or an import has an error, or `--contract` names no rule it can show  |

## Related pages

- [l4 state-graph](state-graph.md): all the paths a contract can take, as a picture
- [Regulative rules](../../../reference/regulative/README.md): write a contract in L4
