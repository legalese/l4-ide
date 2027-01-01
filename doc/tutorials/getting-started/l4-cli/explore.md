# l4 explore

Lists every position a contract can reach, and how it gets there. Use it to look for a way through that you did not mean, or to check that something always holds.

```bash
l4 explore FILE
```

[l4 lts](lts.md) looks at one moment of a contract. `l4 explore` starts at the beginning and tries every act and every missed deadline, again and again, until nothing new turns up or a limit is reached.

It explores each contract that a [`#TRACE`](../../../reference/regulative/README.md#testing-with-trace) in the file names, from its start. It says nothing about the other contracts of the file. To explore one that no `#TRACE` names, use `--contract`. A contract that takes inputs needs a `#TRACE`, because that is where the inputs are.

## Example

A seller must deliver, and then a buyer must pay.

[lts-list-example.l4](../../../reference/regulative/lts-list-example.l4)

```bash
l4 explore lts-list-example.l4
```

The answer begins with the number of positions, and lists them. Each has a name, `s0` to `s5`, and the shortest way to it:

```
`sale contract`, explored from its outset at 0: 6 states, 9 transitions
…
s4  depth 2, residual r4
    first reached by:
      PARTY Seller DOES delivery AT 0
      WAITUNTIL OF 8
    ledgers: nothing kept
…
```

Here the seller delivered at once and then nothing happened until day 8, so the buyer's time to pay, which ended on day 7, is over.
The output calls a position a _state_, a step from one to another a _transition_, and what is still owed in a position its _residual_. A position where the contract is over is _terminal_.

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

**Read the `Coverage:` line first.** It says what was left out. Each contract has its own, at the end of its part of the answer:

```
Coverage: 6 states, 9 transitions; frontier exhausted; nothing refused; nothing untried; …
```

`frontier exhausted`, `nothing refused` and `nothing untried` together mean that no act and no step that it knows of was left out.
That is not a proof that there is no other way through: each act is tried at chosen moments only, and by default those are whole numbers; and some gaps are not reported.
`REFUSED`, `UNTRIED` or `NOT exhausted` means that the list is not complete, or may not be. The line says what is missing, and the exit status is not 0. (For a duty with no deadline it says only that there is no deadline to miss.)

If the line also says `write-only cells dropped`, positions that differ only in those records were counted as one. The exit status can still be 0. `--keep` with the name of the record keeps such positions apart.

[l4 explore](../../../reference/regulative/explore.md) in the reference explains every line of the answer, which moments are tried, and what can be missed [without a word](../../../reference/regulative/explore.md#loud-and-silent-failures).

## Common tasks

- **Look at one contract of the file.** The rule must take no inputs:

  ```bash
  l4 explore lts-list-example.l4 --contract 'sale contract'
  ```

- **Check that something always holds.** This works for a contract that records what happens in it, with `RECORD` or the like. Write what must hold as a rule that gives a BOOLEAN from those records, and name it after `--always`. If a run breaks it, you get that run as a `#TRACE` that you can paste into your file. [explore-example.l4](../../../reference/regulative/explore-example.l4) has such a rule, and a contract that breaks it:

  ```bash
  l4 explore explore-example.l4 --always 'every dinner was accepted while open'
  ```

  [Checking properties](../../../reference/regulative/explore.md#checking-properties) says how to write one.

- **Go on from what has happened so far.** `--from-trace` starts after the events of each `#TRACE`, and not at the beginning.

- **Stop a contract that keeps reaching new positions,** such as one whose price rises each time. Each step is tried by running the whole contract again, so a large one takes minutes and a lot of memory. `--max-depth 6` looks at the first six steps only, and `--max-states 500` at no more than 500 positions. The `Coverage:` line then says that there was more.

- **Draw it.** `--dot` prints the graph for [Graphviz](https://graphviz.org/download/), one for each contract, so name the one that you want:

  ```bash
  l4 explore lts-list-example.l4 --contract 'sale contract' --dot | dot -Tsvg > sale.svg
  ```

## What it does not follow yet

- **A contract that can be ended.** When a contract has [`UNTIL` or `EXPIRES`](../../../reference/regulative/UNTIL.md) in it, or a [lasting duty](../../../reference/libraries/lasting.md), the command says so and does not explore it. If the ending only comes up later in the contract, it explores the part before that and names the rest as `UNTRIED`. [l4 lts](lts.md) does follow these.
- **A file that asks what became of a duty,** with `EVER FAILED`, `OUTSTANDING` and [the like](../../../reference/regulative/norm-log-read.md). None of its contracts is explored, and [l4 lts](lts.md) does not list them either. Use [l4 run](run.md).

## Exit status

| Status | Meaning                                                                                                                                                  |
| ------ | -------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 0      | nothing was refused, untried or cut off by a limit, and everything you asked to check holds; also when the file has no `#TRACE` and nothing was explored |
| 1      | the file or an option has an error, or a contract can't be explored                                                                                      |
| 2      | something was left out: an act whose number or text the rule leaves open, a duty with no deadline, or a step or moment that it did not try               |
| 3      | it stopped at the limit on steps (100, or your `--max-depth`) or on positions (10,000, or your `--max-states`)                                           |
| 4      | something you asked to check does not hold; for `--always`, the run that breaks it is printed                                                            |
| 5      | nothing was refused, untried or cut off by a limit, but one of the checks can't be answered from the list                                                |

If more than one is true, you get the first of 1, 4, 2, 3 and 5. So after a 4, look at the `Coverage:` line as well.

## Related pages

- [l4 lts](lts.md): where a contract stands after what has happened
- [l4 state-graph](state-graph.md): the paths of a contract as it is written, without running it
