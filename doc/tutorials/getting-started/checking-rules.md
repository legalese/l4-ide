# Find gaps and contradictions

`#EVAL` and `#ASSERT` check the examples you write. Three checks look for what your examples miss:

| Check      | What it finds                                                                             |
| ---------- | ----------------------------------------------------------------------------------------- |
| `verify`   | conditions that can never matter, cases that are never reached, and rules nobody can meet |
| `coverage` | every case a rule can be in, with an example of each and the rule's answer                |
| `prove`    | whether an `#ASSERT` holds for **every** value, with an example where it does not         |

**Before you start:** [Test your rules](testing-your-rules.md)

**Examples:** [checking-rules-example.l4](checking-rules-example.l4) and [tax-bounds.prove.l4](tax-bounds.prove.l4)

---

## Run a check

**With Legalese AI:** open the **L4** sidebar in VS Code and switch to the **Legalese AI** tab, or type `@legalese` in VS Code's chat. Then ask in your own words:

- "Check `eligibility.l4` for conditions that can never matter."
- "Which cases of `the tax on` can no input reach?"
- "Prove the assertions in `refund.l4`."
- "What does the buyer owe in `sale.l4` once the goods are delivered?"

It checks the file as it is in your editor and tells you what it found. It does not change a rule just to make a finding go away.

**On the command line:**

```bash
l4 verify rules.l4
l4 coverage rules.l4
l4 prove rules.l4
```

**In the editor:** hover an `#ASSERT` about any value to see [whether it is proved](proving-assertions.md#see-the-verdict).

A rule with an error is left out and named, and the rest of the file is checked.

---

## `l4 verify`: conditions that cannot matter

```
  `is exempt`  1 finding
    redundant  17:27  `is a student` AND `is under 25`
                      already covered by the alternatives beside it, so it admits nothing new
```

Every student is already exempt, so the age test at line 17 changes nothing. Did the author mean something else?

| Finding         | Meaning                                                                            |
| --------------- | ---------------------------------------------------------------------------------- |
| `unsat`         | the conditions can never all hold: nobody meets the rule                           |
| `dead branch`   | an alternative that can never hold where it stands                                 |
| `vacuous`       | a scope nobody is in                                                               |
| `redundant`     | a condition the others already imply                                               |
| `repeated`      | a condition used in several places, which the rule needs in only one of them       |
| `unreachable`   | an answer no input gives                                                           |
| `never reached` | a case no input gets to, such as "65 or over" after a case for everyone 18 or over |

The report also names the rules that may `REFUSE`, or that always do. Is that what the law leaves open, or a part you still have to write?

No findings is a good sign, not a proof. What `verify` cannot work out, such as the length of a text, it takes to be possible.

---

## `l4 coverage`: every case, with an example

```
  `the tax on`  3:1  4 buckets: 3 witnessed, 1 impossible
    c1  `the income` GREATER THAN 50000  7:8
    c2  `the income` GREATER THAN 10000  8:8
    c1 c2
    T  T    witnessed   the income = 50001  gives 15000.3
    T  F    impossible
    F  T    witnessed   answers differ: 2000.2, 10000, 9999.8
                        the income = 10001  gives 2000.2
                        the income = 50000  gives 10000
                        the income = 49999  gives 9999.8
    F  F    witnessed   the income = 0  gives 0  (+2 more)
    the edge of c1
      the income = 50000  F  gives 10000
      the income = 50001  T  gives 15000.3
```

`c1` and `c2` are the rule's conditions, and each row is one combination of them: `T` for true, `F` for false. A `–` means that the condition has no value there, for example because it divides by zero.

- **witnessed:** an input that gets there, and the rule's answer. Is it the answer the law intends? Here, earning 1 more than 50,000 raises the tax from 10,000 to 15,000.30.
- **impossible:** no input gets there. Here, no income is above 50,000 but not above 10,000.
- **UNDECIDED:** it could not be worked out, and the report says why.

**The edge** of a condition is where it changes. Here, someone with exactly 50,000 still pays the lower rate. Is that what the law says?

---

## `l4 prove`: true for every value

An `ASSUME` stands for any value, so an `#ASSERT` about it is a claim about every value:

```l4
ASSUME `some income` IS A NUMBER

#ASSERT `the tax on` `some income` AT LEAST 0
#ASSERT `the tax on` `some income` AT MOST `some income` TIMES 0.3
```

```
  proved    6:1   #ASSERT `the tax on` `some income` AT LEAST 0
  refuted   7:1   #ASSERT `the tax on` `some income` AT MOST `some income` TIMES 0.3
                  counterexample: `some income` = -0.5
                  the evaluator found this one: the assertion is FALSE there
```

The second claim fails for a negative income: the rule gives 0, which is more than 30% of -0.5.

No `#ASSERT` yet? `l4 prove rules.l4 --all` checks every rule for missed cases and errors.

[Prove an assertion for every input](proving-assertions.md) shows which claims to start with, and what to do with each verdict.

---

## Next steps

- [l4 verify](l4-cli/verify.md), [l4 coverage](l4-cli/coverage.md) and [l4 prove](l4-cli/prove.md): the options of each command
- [l4 lts](l4-cli/lts.md): who owes what in a contract, and what happens if they don't
- [Manage rules in git and CI](version-control-for-rules.md): run the checks on every change
