# Run the checks

`#EVAL` and `#ASSERT` check the examples you write. Three checks look for what your examples miss:

| Check      | Finds                                                                    |
| ---------- | ------------------------------------------------------------------------ |
| `verify`   | conditions that can never matter, and rules nobody can meet              |
| `coverage` | every case a rule can be in, with an example input for each              |
| `prove`    | whether an `#ASSERT` holds for **every** value of the `ASSUME`s it reads |

You can run them three ways:

| Where                             | `verify` | `coverage` | `prove`                 |
| --------------------------------- | -------- | ---------- | ----------------------- |
| [Legalese AI](#legalese-ai)       | yes      | yes        | yes                     |
| [The editor](#editor)             |          |            | one `#ASSERT` at a time |
| [The command line](#command-line) | yes      | yes        | yes                     |

For a contract, ask [what is owed](#what-a-contract-owes) instead.

[Find gaps and contradictions](checking-rules.md) shows what each check reports and how to read it.

## Legalese AI

In VS Code, open the **L4** sidebar and switch to the **Legalese AI** tab, or type `@legalese` in VS Code's chat. Then ask in your own words:

- "Check `eligibility.l4` for conditions that can never matter."
- "Which cases of `the tax on` can no input reach?"
- "Prove the assertions in `refund.l4`."

Legalese AI runs the check on the file as it is in your editor, unsaved changes included, and tells you what it found and where.

- **A finding is about your rules as written**, and often about the text they come from. Legalese AI points it out; it does not change a rule just to make the finding go away.
- **A file with an error is checked as far as it goes.** The rules with an error, and those that use them, are left out and named.
- **It runs only when asked**, by you or by Legalese AI as part of a task. Nothing runs when you edit.
- **A check that takes more than two minutes is stopped.** Ask for a smaller one, such as one rule, or less time for the solver.

### What a contract owes

Legalese AI can also list who owes what in a contract, by when, and what happens if they don't:

- "What does the buyer owe in `sale.l4` once the goods are delivered?"
- "What happens in `loan.l4` if a payment is missed?"

It reads the `#TRACE`s in a file: each one is a contract and what has happened so far. To ask about a contract without changing its file, keep the `#TRACE`s in a file of their own that `IMPORT`s it. A file with no `#TRACE` works too: Legalese AI can list every contract in it as it stands at the start. On the command line this is `l4 lts`: see [Tracking regulative state](../../reference/regulative/lts-list.md).

## Editor

The editor proves one `#ASSERT` at a time: one that reads an `ASSUME`, which the evaluator cannot decide because it needs a value.

**Hover** the `#ASSERT` to see its verdict:

| The hover shows                | Meaning                                              |
| ------------------------------ | ---------------------------------------------------- |
| ✅ assertion is proved         | it holds for every value                             |
| ❌ assertion is refuted        | it fails, and the hover shows a value where it fails |
| ❔ assertion is proved in part | it holds within the limits the hover names           |
| ❔ assertion is undecided      | the check could not tell, and the hover says why     |

**Track** it to keep the verdict in view: click **Track result** above the `#ASSERT`, and open the **Inspector** tab in the **L4** sidebar. The verdict appears under the assertion's result, and is updated a moment after you stop typing, while the Inspector is on screen.

## Command line

Each check takes a file:

```bash
l4 verify rules.l4
l4 coverage rules.l4
l4 prove rules.l4
```

Each prints a report and ends with an exit status a script can test, so you can run the checks on every change. [In scripts and CI](checking-rules.md#in-scripts-and-ci) lists the statuses.

## Requirements

- `coverage` and `prove` use the z3 solver. The VS Code extension comes with it, and so does the `l4` it installs; for another `l4`, [Find gaps and contradictions](checking-rules.md) says how to get it.
- Legalese AI needs you to sign in with Legalese Cloud: see [Draft rules with Legalese AI](../llm-integration/composing-l4-with-ai.md).

## Next steps

- [Find gaps and contradictions](checking-rules.md): read what each check reports
- [Prove an assertion for every input](proving-assertions.md): `prove` in depth
