# Using the l4 CLI

`l4` checks, runs, renders and deploys L4 files from a terminal, a script or a CI job. This page gets you started; each command has its own page.

## Install

**With VS Code,** on macOS, Linux or Windows: install the [L4 extension](https://marketplace.visualstudio.com/items?itemName=Legalese.l4-vscode), then run **L4: Install L4 CLI** from the Command Palette.

**Without VS Code,** on a Mac with Apple silicon or on Linux, use the install script. It puts `l4` in `~/.local/bin`:

```bash
curl -fsSL https://legalese.com/l4/install.sh | sh
```

On any other system, [build it from source](#build-from-source).

Open a new terminal and check that it works:

```bash
l4 --version
```

```
1.7.122 (main, 9c9d5a6, 2026-12-23)
```

That is the release, and the commit and day it was built from. Quote this line when you report a problem. To upgrade, update the extension or run the install script again.

## Try it

Save this file as `late-fee.l4`. The other pages use it too.

[late-fee.l4](late-fee.l4)

```bash
l4 check late-fee.l4                      # is it valid L4?
l4 run late-fee.l4                        # what do the examples give?
l4 render late-fee.l4 -o late-fee.html    # a document to read or share
```

## Commands

### Check and run rules

| Command              | Use it to                                                 |
| -------------------- | --------------------------------------------------------- |
| [l4 check](check.md) | find errors in a file, without running it                 |
| [l4 run](run.md)     | see the result of every `#EVAL`, and test every `#ASSERT` |
| [l4 batch](batch.md) | run one rule on many cases from a CSV, JSON or YAML file  |
| [l4 trace](trace.md) | draw how a rule reached its answer                        |

### Find gaps and contradictions

| Command                    | Use it to                                                 |
| -------------------------- | --------------------------------------------------------- |
| [l4 verify](verify.md)     | find conditions that can never matter                     |
| [l4 coverage](coverage.md) | list every case a rule can be in, with an example of each |
| [l4 prove](prove.md)       | find out whether an `#ASSERT` holds for every value       |

### Read and share rules

| Command                | Use it to                                       |
| ---------------------- | ----------------------------------------------- |
| [l4 render](render.md) | turn rules into a document that anyone can read |
| [l4 nlg](nlg.md)       | read a file's tests and examples as sentences   |

### Follow a contract

| Command                          | Use it to                                             |
| -------------------------------- | ----------------------------------------------------- |
| [l4 lts](lts.md)                 | see who owes what now, by when, and what happens next |
| [l4 state-graph](state-graph.md) | draw the paths a contract can take                    |

### Put rules online

| Command                          | Use it to                                         |
| -------------------------------- | ------------------------------------------------- |
| [l4 install](install.md)         | get the `legalese` command, which signs you in    |
| [l4 deploy](deploy.md)           | publish a file's `@export` rules as an API        |
| [l4 redeploy](redeploy.md)       | update a deployment, without breaking who uses it |
| [l4 deployments](deployments.md) | list what is deployed                             |
| [l4 undeploy](undeploy.md)       | take a deployment down                            |

### Build tools on L4

| Command                    | Use it to                              |
| -------------------------- | -------------------------------------- |
| [l4 lsp](lsp.md)           | connect an editor other than VS Code   |
| [l4 ontology](ontology.md) | get a file's types and parties as JSON |
| [l4 ast](ast.md)           | see how L4 parsed a file               |
| [l4 format](format.md)     | find out whether a file parses         |

## What every command has in common

- **Help:** `l4 COMMAND --help` lists every option.
- **Names with spaces:** put quotes around a rule's name and leave out the backticks: `--decision 'late fee'`.
- **Results and messages:** results go to standard output, errors and warnings to standard error. [l4 batch](batch.md#when-it-does-not-start) is the exception.
- **Exit status:** 0 means that all is well. Anything else means that something failed or was found, and the command's page says what.
- **JSON:** `--json` gives output for a program to read, in `run`, `check`, `verify`, `coverage`, `prove`, `lts`, `deploy`, `redeploy` and `deployments`.
- **Today's date:** rules that use `NOW` or `TODAY` give another answer every day. Pin the clock with `--fixed-now 2025-01-31T15:45:30Z`.
- **Imports:** `IMPORT` finds the standard libraries and the files next to yours without any setup. [How IMPORT finds libraries](../../../reference/libraries/resolution.md) has the full order.

## Very large rules

Some rules grow without end: a contract whose duties double every round, or a rule that keeps calling itself. L4 stops them and says so, before they fill your computer's memory. `--max-memory` sets how far they may go:

| What grows                                                                                                    | Stops at, by default | With `--max-memory 2000` |
| ------------------------------------------------------------------------------------------------------------- | -------------------- | ------------------------ |
| duties open at once in a contract                                                                             | 2,000                | 8,000                    |
| a rule that calls itself                                                                                      | 1,000,000 calls deep | 4,000,000 calls deep     |
| [missing branches](../../../concepts/type-system/exhaustiveness.md#very-large-tables) listed for a `CONSIDER` | 200                  | 800                      |

```bash
l4 run contract.l4 --max-memory 2000
```

- The number is in megabytes, and 500 is the default.
- `check`, `run`, `lts`, `trace` and `batch` take it.
- It is a guide, not a strict limit: a large file, or several large rules in one file, can take more.

## Environment variables

| Variable                         | What it sets                                                                   |
| -------------------------------- | ------------------------------------------------------------------------------ |
| `JL4_FIXED_NOW`                  | the clock, as `--fixed-now` does, for every command                            |
| `JL4_LIBRARY_PATH`               | a folder of libraries to use instead of the built-in ones                      |
| `Z3_EXE`, `CVC5_EXE`             | where the solvers are, for [l4 prove](prove.md) and [l4 coverage](coverage.md) |
| `Z3_MEMORY_MB`                   | how much memory z3 may use                                                     |
| `L4_API_KEY`                     | the key for [your own server](deploy.md#deploy-to-your-own-server)             |
| `LEGALESE_TOKEN`, `LEGALESE_ORG` | an API key and organization, to [deploy from CI](deploy.md#deploy-from-ci)     |
| `NO_COLOR`                       | turns colour off in reports                                                    |

## Build from source

You need GHC 9.10.2 and Cabal 3.10 or later. In a clone of [l4-ide](https://github.com/legalese/l4-ide):

```bash
cabal build jl4:l4          # build it
cabal list-bin jl4:l4       # where the program is
cabal run l4 -- run FILE    # or run it without installing
```

A program you build yourself gives `dev` as its version. `l4 coverage` and `l4 prove` also need [z3](https://github.com/Z3Prover/z3): `brew install z3` or `apt install z3`.

The same repository has an interactive prompt, where you type an expression and see its result: `cabal run jl4-repl -- late-fee.l4`. Type `:help` there for its commands, or see the [jl4-repl page](https://github.com/legalese/l4-ide/tree/main/jl4-repl).

## Next steps

- [Test your rules](../testing-your-rules.md): write `#EVAL`, `#ASSERT` and `#TRACE` lines for `l4 run` to check
- [Manage rules in git and CI](../version-control-for-rules.md): run these commands on every change
