# Prove an assertion for every input

A test checks a rule at the inputs you wrote down.
A proof checks it at every input there is, and when it fails, it shows you an input where it does.

**Before you start:** [Test your rules](testing-your-rules.md), which introduces `#ASSERT`, and [ASSUME](../../reference/types/ASSUME.md).

**Complete example:** [refund-example.l4](refund-example.l4)

---

## Write a claim about any value

Suppose a refund must never be more than the price paid.
An `#ASSERT` about a price of 100 tells you nothing about the other prices.
So make the claim about _any_ price, with an `ASSUME`: a name for a value that is not given.

```l4
ASSUME `the price paid` IS A NUMBER

GIVEN price IS A NUMBER
GIVETH A NUMBER
`refund for` price MEANS price TIMES 0.9

#ASSERT `refund for` `the price paid` AT MOST `the price paid`
```

`l4 run` cannot decide this one, as it has no price to calculate with. A proof can.

---

## See the verdict

In VS Code, hover the `#ASSERT`:

```text
❌ assertion is refuted

Counterexample: `the price paid` = -0.5

The evaluator found this one: the assertion is FALSE there
```

For a negative price, the refund is larger than the price.
Now it is your turn: is the rule wrong, or the claim?
Here a price is never negative, so say that in the claim:

```l4
#ASSERT `the price paid` AT LEAST 0 IMPLIES `refund for` `the price paid` AT MOST `the price paid`
```

Hover again, and the assertion is proved.

**To keep a verdict in view,** click **Track result** above the `#ASSERT` and open the **Inspector** tab in the **L4** sidebar. It is updated when you change the rule.

**To check a whole file,** ask Legalese AI to prove its assertions, or add your `#ASSERT` lines to the file and use the command line:

```bash
l4 prove refund-example.l4
```

[l4 prove](l4-cli/prove.md) shows the report and the options.

---

## What to do with each verdict

| Verdict              | What it means                                                          | What to do                                                                                           |
| -------------------- | ---------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------- |
| ✅ proved            | it holds for every value                                               | nothing, unless a note says that the proof [says nothing](#proofs-that-say-nothing) about your rules |
| ❌ refuted           | it fails, or gives an error, at the values shown                       | correct the rule or the claim                                                                        |
| ❔ proved in part    | it holds within the limits named, and you see a value outside them     | check that value yourself, or [follow lists further](#lists-and-rules-that-call-themselves)          |
| ❔ undecided         | there is no answer; each reason comes with its line and what to change | [make it easier to decide](#an-assertion-stays-undecided)                                            |
| ⚠️ a bug in l4 prove | the solver and L4 disagree                                             | don't rely on it, and [report it](https://github.com/legalese/l4-ide/issues) with the file           |

---

## Good claims to start with

- **An amount stays in bounds:** a tax is never below 0, a refund never above the price.
- **More never gives less:** with a higher income, the tax is not lower.
- **Two rules never both apply:** nobody is both exempt and liable.
- **Two wordings mean the same:** the old and the new version of a rule give the same answer.
- **Dates keep their order:** whoever is born earlier turns 18 no later. A claim about dates is checked for every date, leap years included. A `DATETIME` that comes in is in the file's `TIMEZONE`, or in UTC if there is none.
- **It holds whenever you ask:** in a claim about an input (an `ASSUME` or a section `GIVEN`), `TODAY`, `NOW` and `CURRENTTIME` can be any time, and a counterexample names it. A claim with no input is only tested for today.

No idea yet? `l4 prove rules.l4 --all` asks about every rule, without any `#ASSERT`: does it answer for every input, and where does it `REFUSE`?

---

## When it does not go as expected

### Proofs that say nothing

A claim such as `age > 65 AND age < 18 IMPLIES …` is always true, because nobody fits the condition.
L4 adds a note when a proof says nothing about your rules.
Check that you wrote what you meant.

If the note says that what comes after `IMPLIES` is not tested, your rules never let the condition be true.

### Proofs that depend on a missing day

One month after 31 January is a day that does not exist. `add months` and `add years` then take the last day of the month; a rule of your own may do something else.
If a claim holds only because of how your rules count such a day, L4 says so and shows the date.
Check what the law intends: the last day of the month, or the first of the next.

### An assertion stays undecided

Some things cannot be worked out for every value at once, such as the length of a text, a square root or a web request.
The verdict names them, with their lines.

- **Make the value an input of its own.** Instead of working out the length of a name inside the rule, let the rule take the length.
- **Give the solver more time,** on the command line: `--timeout 60`. This helps most where two unknown amounts are multiplied.
- **Look for a rule that calls itself with no end,** if the reason is that L4 ran out of memory.
- **Try a second solver.** Install [cvc5](https://github.com/cvc5/cvc5/releases), and L4 asks it whenever the first has no answer.

### Lists and rules that call themselves

L4 first tries to prove a claim about a list for every length.
Where that does not work, it follows the list, or a rule that calls itself, for 20 steps.
`--depth 50` follows it for 50, which takes longer.

### A file with errors

On the command line, a rule with an error is left out, with the rules that use it, and the rest is checked.
In the editor, correct the errors first.

---

## How sure is a proof?

L4 first tries the claim at a set of sample values.
Where those show no failure, it asks [z3](https://github.com/Z3Prover/z3), a solver that finds a value where a claim fails, or shows that there is none.
L4 checks its answers against your rules: it calculates a counterexample from the solver again, and accepts a proof only where the claim held at the sample values.

A proof is about your rules as written.
Whether they say what the law says is still for you to judge.

---

## Next steps

- [Find gaps and contradictions](checking-rules.md): the two other checks, which need no `#ASSERT`.
- [l4 prove](l4-cli/prove.md): the options of the command, and its use in scripts.
