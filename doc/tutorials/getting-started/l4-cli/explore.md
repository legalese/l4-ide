# l4 explore

Lists every position a contract can reach, and how it gets there. Use it to look for a way through that you did not mean, or to check that something always holds.

```bash
l4 explore FILE
```

[l4 lts](lts.md) looks at one moment of a contract. `l4 explore` starts at the beginning and tries every act and every missed deadline, again and again, until nothing new turns up.

## Example

A seller must deliver, and then a buyer must pay.

[lts-list-example.l4](../../../reference/regulative/lts-list-example.l4)

```bash
l4 explore lts-list-example.l4
```

The answer begins with the number of positions, and lists them. Each has a name, `s0` to `s5`, and the shortest way to it:

```
`sale contract`, explored from its outset at 0: 6 states, 9 transitions

s4  depth 2, residual r4
    first reached by:
      PARTY Seller DOES delivery AT 0
      WAITUNTIL OF 8
    ledgers: nothing kept
```

Then come the steps from one position to the next:

```
Transitions (9):
  s0 -> s1  PARTY Seller DOES delivery
  s0 -> s2  time passes the deadline 3 (WAITUNTIL 4)
  s1 -> s3  PARTY Buyer DOES payment OF 100
  s1 -> s4  time passes the deadline 7 (WAITUNTIL 8)
  s2 -> s2  terminal
  s3 -> s3  terminal
  s4 -> s3  PARTY Buyer DOES payment OF 120
  s4 -> s5  time passes the deadline 21 (WAITUNTIL 22)
  s5 -> s5  terminal
```

`Residuals` says what is still owed in each position: `r3` is `FULFILLED`, and `r2` and `r5` are breaches.

**Read the last line first.** It starts with `Coverage:` and says whether the list is complete:

```
Coverage: 6 states, 9 transitions; frontier exhausted; nothing refused; nothing untried; …
```

`frontier exhausted`, `nothing refused` and `nothing untried` together mean that it is. Anything else names what is missing, and the exit status is not 0.

[l4 explore](../../../reference/regulative/explore.md) in the reference explains every line of the answer, which moments are tried, and what can be missed.

## Common tasks

- **Look at one contract of the file.** The rule must take no inputs:

  ```bash
  l4 explore lts-list-example.l4 --contract 'sale contract'
  ```

- **Check that something always holds.** Write it as a rule that gives a BOOLEAN from what the contract has recorded, and name it after `--always`. If some run breaks it, you get that run as a `#TRACE` that you can paste into your file. See [Checking properties](../../../reference/regulative/explore.md#checking-properties).

- **Go on from what has happened so far.** `--from-trace` starts after the events of each `#TRACE`, and not at the beginning.

- **Stop a contract that goes on and on.** Each step is tried by running the whole contract again, so a large one takes minutes and a lot of memory. `--max-depth 6` looks at the first six steps only, and `--max-states 500` at no more than 500 positions. The `Coverage:` line then says that there was more.

- **Draw it.** `--dot` prints the graph for [Graphviz](https://graphviz.org/download/):

  ```bash
  l4 explore lts-list-example.l4 --dot | dot -Tsvg > sale.svg
  ```

## What it does not follow yet

A contract that [`UNTIL` or `EXPIRES`](../../../reference/regulative/UNTIL.md) can end is not explored, and neither is a [lasting duty](../../../reference/libraries/lasting.md).
The command says so, explores the other contracts of the file, and exits 1. Use [l4 lts](lts.md) for these.

## Exit status

| Status | Meaning                                                                                     |
| ------ | ------------------------------------------------------------------------------------------- |
| 0      | the list is complete, and everything you asked to check holds                               |
| 1      | the file or an option has an error, or a contract can't be explored                         |
| 2      | something was left out: an act with a number or a text that is open, or a step it can't try |
| 3      | `--max-depth` or `--max-states` stopped it                                                  |
| 4      | something you asked to check does not hold; the run that breaks it is printed               |
| 5      | the list is complete, but one of the checks can't be answered from it                       |

## Related pages

- [l4 lts](lts.md): where a contract stands after what has happened
- [l4 state-graph](state-graph.md): the paths of a contract as it is written, without running it
