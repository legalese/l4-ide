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

## Which build is this?

```bash
l4 --version
```

This prints one line that names the build you are running, so you can say which one you have when you report a problem, or check that an upgrade took:

```
1.6.91 (main, a1b2c3d, 2026-10-14)
```

The line is the release, then in brackets the branch it was built from, the commit, and the day it was built. A prerelease from the `unstable` shelf names itself by its tag: `unstable-20261014-8b2f1a0 (unstable, 8b2f1a0, 2026-10-14)`.

A build that someone made from a working copy of the source is not a release, and says just `dev`.

The language server, which the editor runs as `l4 lsp`, prints the same line when it is started under the name `jl4-lsp` and asked for its version: `jl4-lsp --version`. The server also sends it to the editor as its `serverInfo` when the editor connects, and writes it to its log when it starts.

## Commands

### Check and run rules

| Command              | Use it to                                                 |
| -------------------- | --------------------------------------------------------- |
| [l4 check](check.md) | find errors in a file, without running it                 |
| [l4 run](run.md)     | see the result of every `#EVAL`, and test every `#ASSERT` |
| [l4 batch](batch.md) | run one rule on many cases from a CSV, JSON or YAML file  |
| [l4 trace](trace.md) | draw how a rule reached its answer                        |

`l4 list-exports` lists a file's `@export` rules for a script: see [l4 list-exports](list-exports.md).

### Find gaps and contradictions

| Command                    | Use it to                                                 |
| -------------------------- | --------------------------------------------------------- |
| [l4 verify](verify.md)     | find conditions that can never matter                     |
| [l4 coverage](coverage.md) | list every case a rule can be in, with an example of each |
| [l4 prove](prove.md)       | find out whether an `#ASSERT` holds for every value       |
| [l4 lint](lint.md)         | check that "subject to" is honoured                       |

### Read and share rules

| Command                | Use it to                                       |
| ---------------------- | ----------------------------------------------- |
| [l4 render](render.md) | turn rules into a document that anyone can read |
| [l4 nlg](nlg.md)       | read a file's tests and examples as sentences   |

### Follow a contract

| Command                          | Use it to                                             |
| -------------------------------- | ----------------------------------------------------- |
| [l4 lts](lts.md)                 | see who owes what now, by when, and what happens next |
| [l4 explore](explore.md)         | list every position a contract can reach              |
| [l4 state-graph](state-graph.md) | draw the paths a contract can take                    |

### Move rules to and from other notations

`l4 export` writes a module as DMN, BPMN, OpenFisca and other notations, and `l4 import` reads other notations into L4: see [Exports](../../../exports/README.md).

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
- **Results and messages:** results go to standard output, errors and warnings to standard error. [l4 batch](batch.md#when-the-command-cannot-start) is the exception.
- **Exit status:** 0 means that all is well. Anything else means that something failed or was found, and the command's page says what.
- **JSON:** `--json` gives output for a program to read, in `run`, `check`, `coverage`, `prove`, `lts`, `explore`, `lint`, `deploy`, `redeploy` and `deployments`; [l4 verify](verify.md) takes `--format json`.
- **Limits:** the commands that work out values stop a line that runs too long: see [Stopping a line that runs too long](run.md#stopping-a-line-that-runs-too-long).
- **Today's date:** rules that use `NOW` or `TODAY` give another answer every day. Pin the clock with `--fixed-now 2025-01-31T15:45:30Z`.
- **Imports:** `IMPORT` finds the standard libraries and the files next to yours without any setup. [How IMPORT finds libraries](../../../reference/libraries/resolution.md) has the full order.

## Libraries and `JL4_LIBRARY_PATH`

When a file says `IMPORT daydate` (or `time`, `currency`, ...), the tools resolve the library module by checking, in order:

1. The `JL4_LIBRARY_PATH` environment variable (user/operator override)
2. The project root directory
3. The directory of the importing file
4. The standard library built into the `l4` you are running
5. The XDG data directory (`~/.local/share/jl4/libraries/`)
6. The libraries bundled with the VS Code extension

At each place the name must match exactly, capital letters included: `IMPORT daydate` finds `daydate.l4`, and `IMPORT dayDate` finds nothing, on every computer.
When the capitals are all that is wrong, the error says which spelling to use; see [Module not found](../../../reference/errors/README.md#module-not-found).

When `JL4_LIBRARY_PATH` is set, it takes explicit control: the built-in standard library is skipped. This matters when you work from a source checkout and want the CLI to use the checkout's libraries rather than a previously installed copy:

```bash
JL4_LIBRARY_PATH=jl4-core/libraries l4 run myfile.l4
```

Try it with a file that needs an import. Create `library-tour.l4`:

```l4
-- library-tour.l4
IMPORT daydate

`the closing date` MEANS Date 15 1 2025

#EVAL `the closing date`
```

```bash
l4 run library-tour.l4
```

```
Evaluation[1] @ library-tour.l4:6:1-25

Result:
  DATE OF 15, 1, 2025
```

See the [library reference](../../../reference/libraries/README.md) for what each library provides.

## Very large rules

Some rules grow without end: a contract whose duties double every round, or a rule that keeps calling itself.
L4 stops them and says so.
`--max-memory` raises or lowers these limits together, in proportion:

| What grows                                                                                                        | Stops at, by default                                          | With `--max-memory 2000` |
| ----------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------- | ------------------------ |
| duties open at once in a contract                                                                                 | 10,000                                                        | 40,000                   |
| a rule that calls itself                                                                                          | 1,000,000 waiting steps, about 500,000 calls of a simple rule | 4,000,000 waiting steps  |
| [missing branches](../../../concepts/type-system/exhaustiveness.md#very-large-tables) listed for a `CONSIDER`     | 128                                                           | 512                      |
| [missing clauses](../../../concepts/type-system/exhaustiveness.md#very-large-tables) of a rule written as clauses | 64                                                            | 256                      |

```bash
l4 run contract.l4 --max-memory 2000
```

- The number is in megabytes, and 500 is the default.
- `check`, `run`, `lts`, `trace` and `batch` take it.
- `--max-open` and `--max-obligations`, where you give one, set the number of duties instead, and `JL4_MAX_FRAME_DEPTH` the depth of calls.
- A rule written as clauses gets no warning past its number, so a lower `--max-memory` leaves that number at 64.
- It is a guide, and does not limit the memory of the program. To stop a line by the memory that it takes, use `--max-memory-mb` or `--max-eval-memory-mb`: see [Stopping a line that runs too long](run.md#stopping-a-line-that-runs-too-long).
- It does not change the number of steps, which `--max-steps` sets.

## Environment variables

| Variable                         | What it sets                                                                   |
| -------------------------------- | ------------------------------------------------------------------------------ |
| `JL4_FIXED_NOW`                  | the clock, as `--fixed-now` does, for every command                            |
| `JL4_LIBRARY_PATH`               | a folder of libraries to use instead of the built-in ones                      |
| `Z3_EXE`, `CVC5_EXE`             | where the solvers are, for [l4 prove](prove.md) and [l4 coverage](coverage.md) |
| `Z3_MEMORY_MB`                   | how much memory z3 may use                                                     |
| `L4_API_KEY`                     | the key for [your own server](deploy.md#deploy-to-your-own-server)             |
| `LEGALESE_TOKEN`, `LEGALESE_ORG` | an API key and organization, to [deploy from CI](deploy.md#deploy-from-ci)     |

## Build from source

You need GHC 9.10.2 and Cabal 3.10 or later. In a clone of [l4-ide](https://github.com/legalese/l4-ide):

```bash
cabal build jl4:l4          # build it
cabal list-bin jl4:l4       # where the program is
cabal run l4 -- run FILE    # or run it without installing
```

A program you build yourself gives `dev` as its version. `l4 coverage` and `l4 prove` also need [z3](https://github.com/Z3Prover/z3): `brew install z3` or `apt install z3`.

## The REPL

For interactive exploration there is a separate REPL executable. From a source checkout:

```bash
cabal run jl4-repl -- late-fee.l4
```

Then evaluate expressions live:

```
> `late fee` 1000 45
50
```

Useful REPL commands: `:help`, `:load <file>` / `:reload`, `:import <lib>` (which adds an `IMPORT` of that module to every line you type after it, without changing your file), `:type <expr>`, `:info <name>` / `:env`, `:decides` and `:queryplan` (query planning), and `:trace` / `:traceascii` / `:tracefile` (evaluation traces). See [jl4-repl's README](https://github.com/legalese/l4-ide/tree/main/jl4-repl) for the full list.
`:load` and `:reload` read the file again from disk, with every file it imports, so a change you save while the REPL runs is seen; `:reset` does the same, and also removes what `:import` added.
Until you use one of them, a line answers from the files as the REPL last read them, so after a change, `:reload` before you ask.
Only a fresh REPL sees a module added where `IMPORT` looks before the one in use, such as a `lib.l4` put in the `JL4_LIBRARY_PATH` folder while the `lib.l4` beside your file is in use (see [How IMPORT finds libraries](../../../reference/libraries/resolution.md)).

## Next steps

- [Test your rules](../testing-your-rules.md): write `#EVAL`, `#ASSERT` and `#TRACE` lines for `l4 run` to check
- [Manage rules in git and CI](../version-control-for-rules.md): run these commands on every change
