# Proving L4 with Axeyum, in the browser and at the command line

> **Not connected on this branch (31 December 2026).** `l4 prove` is main's prover here, which asks z3 and cvc5 only, and the browser prover is not built.
> What this folder says about `--solver axeyum`, the VS Code setting and the web page holds on the branches `archive/axeyum-wiring-before-main-merge` and `archive/browser-prover-before-main-merge`.
> `faults/Check.hs` needs `L4.Prove.Restate`, which is on the first of them; the Rust driver in `driver/` needs neither.

Status, 2026-12-23: an experiment, reviewed twice.
`l4 prove` asks Axeyum only when told to, and nothing changes for anyone who does not.
The page is meant for the machine it is built on; nothing here is deployed.

What is said here of Axeyum is true of commit `b7cecdf420` (14 December 2026), the only one tried, on the dates given.

`l4 prove` asks whether an `#ASSERT` holds for every input, not only for the examples you thought of.
To answer, it puts the question to a **solver**, a program that searches for an input that makes the assertion false.
Today that is z3, a native program, so a web page cannot use it.
[Axeyum](https://github.com/mjbommar/axeyum) is a solver written in Rust that also compiles to **WebAssembly**, the form in which a browser runs compiled programs.
L4 compiles to WebAssembly too, so both can run inside one page, with no server.

The same two programs work together in four ways:

|                       | L4 native                                                | L4 in WebAssembly                |
| --------------------- | -------------------------------------------------------- | -------------------------------- |
| Axeyum native         | `l4 prove --solver axeyum`, `AXEYUM_EXE=l4-axeyum`       | `l4-prove-wasm.mjs`, under Node  |
| Axeyum in WebAssembly | `l4 prove --solver axeyum`, `AXEYUM_EXE=axeyum-wasm.mjs` | the page, or `l4-prove-wasm.mjs` |

VS Code can ask the native one too, for its hovers and its Inspector, if you choose Axeyum in its settings: see [Axeyum in VS Code](../../doc/concepts/reviewing/proving-assertions.md#axeyum-in-vs-code).

## How an answer is reached

1. L4 writes each question as a script in SMT-LIB, the language solvers share.
   This is the same code for every solver and for the browser: `jl4-core/src/L4/Prove/Engine.hs`.
2. For Axeyum only, L4 restates the question as an equivalent one over whole numbers (`jl4-core/src/L4/Prove/Restate.hs`).
   L4's questions were first written for z3, with every number a real one, and Axeyum settles more of them this way.
   It first tries a narrower question, about everyday values only.
   A counterexample found there counts; finding none there says nothing.
   Next it tries a wider question, in which a whole number may be a fraction and only some of what is true of whole numbers is said of it.
   A proof of that is a proof of the rule, because it allows every case the rule does and more; a counterexample to it may be one of the extra cases, so it says nothing.
   This is what settles a rule that rounds down once in the middle of ordinary arithmetic.
   The full question is asked last.
   As a precaution, finding no counterexample to it would not count as a proof if Axeyum had contradicted itself on the way: if it had claimed an everyday counterexample without giving its values, or if its own checker had rejected its proof of the wider question.
   Neither happened on any of the 851 questions below.
   A question that cannot be restated, because it is too large or about a type that holds itself, is sent as it is, and then only a counterexample counts, never a proof.
   The reason is that SMT-LIB leaves the value of some terms open, a division by zero for one.
   A restated question says so wherever it matters; one sent as it is may not, and a solver that has settled on a value could then find a proof that is none.
3. Axeyum answers, and L4 reads the answer back in terms of the original question.
4. L4's own evaluator checks it.
   It runs a counterexample through the rules, and reports `refuted` only if the assertion fails there.
   It tries a proof at up to 64 sample points, which can expose a wrong proof but cannot confirm a right one.

So a `refuted` rests on L4's evaluator, and a `proved` rests on Axeyum, on the restatement and on L4's translation of the rules.
Axeyum also has a checker, which accepts some of its proofs from a certificate; the report says when it did.
`l4 prove` asks z3 for no certificate, so this is more than it can say of a proof by z3.
For one kind of certificate (`unsat-arith-dpll`) the check decides any step over whole numbers by the solver's own search, so a mistake in that search could pass both.
The report says so where it applies, which it did to none of the certificates counted below.
Running a rule (`l4 run`, `#EVAL`) never asks a solver, here as elsewhere.

## Building

You need Node, Rust with the `wasm32-unknown-unknown` target, `wasm-bindgen` 0.2.123, and the GHC WebAssembly tools ([jl4-wasm](../../jl4-wasm/README.md) says how to get those).

Get Axeyum at the commit this was tested with, and link it where the driver looks for it.
Read its build scripts before you run them, as with any code from elsewhere.

```sh
git clone https://github.com/mjbommar/axeyum.git ~/axeyum
git -C ~/axeyum checkout b7cecdf420
mkdir -p experiments/axeyum/vendor
ln -s ~/axeyum experiments/axeyum/vendor/axeyum
```

Then, from the top of the repository:

```sh
experiments/axeyum/bin/build-axeyum.sh   # Axeyum, native and WebAssembly, into out/axeyum
experiments/axeyum/bin/build-l4.sh       # L4's WebAssembly module, into out/l4
cabal build exe:l4                       # the command line tool
```

The builds behind the results below were made on a Mac, the only system tried.
There, at this commit, Axeyum needs one small change, which is not in this repository: in `crates/axeyum-cnf/src/drat.rs`, skip the call to `rustix::fs::fadvise`, a hint to the disk cache that Apple systems do not have.
It does not touch the solver.
The version line says `changed` for a build from a checkout that has been altered.

## Using it

At the command line, name the solver and say where it is:

```sh
export AXEYUM_EXE=$PWD/experiments/axeyum/out/axeyum/l4-axeyum
l4 prove --solver axeyum FILE.l4
```

`AXEYUM_EXE` is one of the two programs made here, `out/axeyum/l4-axeyum` or `bin/axeyum-wasm.mjs`.
Without it, `l4 prove` looks on `PATH` for `l4-axeyum` and then for `axeyum`.
Axeyum's own command-line program, `axeyum`, also works in their place and gives the same verdicts.
With it, though, the report does not say why an answer is `unknown`, whether a certificate was accepted, or which version answered.

Axeyum's time limit is cooperative, as [its documentation says](https://github.com/mjbommar/axeyum/blob/b7cecdf420/docs/user-guide/wasm.md): it is looked at between steps, so a long step can run past it.
The two programs made here therefore keep the limit themselves, in a thread that does not wait for the solver, and stop a twentieth past it with `unknown`.
`l4 prove` also stops whatever solver it started when it ends, but nothing can do that if `l4` is killed outright (SIGKILL).
Axeyum's own program has no such stop, and could then run on.

`l4 prove` gives the native program, `l4-axeyum`, 2048 MB of memory for a question, as it gives z3.
A question that needs more is `unknown`, with "the solver ran out of memory" as the reason.
Where the proof has been found and only its certificate needs more, the proof stands, and the line under it says that there is no certificate and why.
The WebAssembly program has no limit of its own beyond the 4 GB that WebAssembly can address.
`l4 prove` sets none for Axeyum's own program, nor for an `l4-axeyum` built before 2026-12-25, which has no such flag: build it again.

With nothing native but Node:

```sh
experiments/axeyum/bin/l4-prove-wasm.mjs FILE.l4            # the report
experiments/axeyum/bin/l4-prove-wasm.mjs --json FILE.l4     # one JSON record a line
```

This reads a single file and the libraries that come with L4; it does not follow an `IMPORT` of another file of yours.

In the browser:

```sh
experiments/axeyum/bin/serve.mjs         # then open http://127.0.0.1:8791/web/
```

The server answers only to the machine it runs on.
Axeyum runs in a separate worker, so the page stays usable while it searches, and the time limit is kept by stopping that worker.

## Checking it

| Command                                           | What it checks                                                                                                                                                       |
| ------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `bin/check-page.mjs [FILE.l4 ...]`                | The page, in a headless Chrome, gives the same records as the command line.                                                                                          |
| `bin/check-verdicts.mjs --l4 L4 [FILE.l4 ...]`    | `l4 prove` with z3 and with Axeyum, on every file under `jl4/tests-cli/fixtures/prove`: no opposite verdicts, and how many questions each settles, and in what time. |
| `compare.py DIR --solver NAME=CMD ...`            | Several solvers on the same scripts: exit status 1 if any two give opposite answers.                                                                                 |
| `bin/check-wasm.mjs`                              | What L4's module does with each kind of answer a page can give it; needs no Axeyum.                                                                                  |
| `faults/faults.py --z3 Z3 --work DIR SCRIPTS ...` | Breaks the restatement in 50 ways, one at a time, and reports which check notices each.                                                                              |
| `cargo test --release`, in `driver`               | What the driver says of a proof, that a rejected certificate is no answer, and that it stops at its limits of time and memory.                                       |

`l4 prove FILE.l4 --emit-smt DIR` writes the scripts the last two read.
With `--solver axeyum` as well, it also writes what Axeyum is sent, in files ending `-axeyum-whole.smt2`, `-axeyum-everyday.smt2` and `-axeyum-wider.smt2`; give `faults.py` a folder without those.
The restatement also has unit tests, in `jl4-core/test/ProveRestateSpec.hs`, and `jl4/tests-cli/CliTest/Prove.hs` tests the command with stand-ins for Axeyum, and has z3 compare some questions with their restated forms.
In CI, a pull request that changes how `l4 prove` asks or reads a solver, or the files under `jl4/tests-cli/fixtures/prove`, runs `check-verdicts.mjs` with Axeyum itself, built at the commit above, on Linux (`.github/workflows/pr-checks.yml`, the `axeyum` job).
The WebAssembly job of the same workflow runs `check-wasm.mjs`.

## What was measured

At Axeyum b7cecdf420, with z3 4.15.4 as the reference:

- **How much it settles** (2026-12-24, at most about 4.5 seconds a question, twice, on an Apple M1 with little else to do): 704 of the 743 questions from the `l4 prove` test files, and 103 of the 108 from five encodings of real law.
  On the same machine it was 617 and 89 before that day's two changes to the restatement, and 630 and 103 after the first of them.
  The second, which puts in the values that a claim gives, cut the time for all 851 from 452 seconds to 196.
  Most of the questions it added are about dates, and none is from the encodings of real law.
  One more question takes about as long as the limit, and was settled in one of those earlier runs.
  z3, with 3 seconds each, settles 847 of the 851, and Axeyum settles one of the four it does not.
- **What the range of a whole number adds** (2026-12-25, 854 questions, now with three about a type that contains itself, which cannot be restated; 4.5 seconds each on an Apple M4 with other work to do): 815 settled, 710 of 746 and 105 of 108 from the encodings of real law.
  Without that step it was 807 of the 854 the day before, on the quieter M1.
  Eight are new and none is lost.
  A quotient that can only be one of a few numbers is written as a case for each: six months after a date is in this year or the next.
  z3 gives no opposite answer to any of the 836 that are restated, and settles two in this form that it does not settle in 3 seconds in the form before.
- **What restating does for it** (2026-12-24, but as said): 337 of the questions use a rounding or ask whether a number is whole.
  Of those Axeyum answered 124 as L4 writes them (2026-12-23), 308 as L4 asked them on 2026-12-24, and 316 as it asks them since 2026-12-25.
  Of the other 514 it answered 492 as written, and settles 499: some of its answers as written come without values that L4 can check, and L4 counts no proof of a question it could not restate.
- **Rounding down** (2026-12-23): "the rebate never rises when income rises", of the rule in `rates-rebate-buggy.l4`, which rounds down, is proved with Axeyum in about 3 seconds, through the wider question.
  As L4 writes it, z3 gives no answer in 10 seconds, nor cvc5 1.4.2 in 120.
  The credit is the question's: z3 too settles the wider one at once, but L4 does not ask z3 that.
- **Agreement** (the same run): it never gave the opposite answer to z3's, on any form of any question.
- **Certificates** (2026-12-23): its checker accepted one for 107 of its 230 proofs.
- **The restatement** (2026-12-23, the same 851 questions; z3 on every form with 2 seconds each): no answer to any form conflicted with the original's, and every counterexample read back also holds in the original script (z3 ran out of time on one).
- **A second review, of the wider question alone** (2026-12-23): it found no wrong proof.
  The reviewer proved on paper that every fact added is true of every whole number, both sides of zero and exact multiples included.
  One condition was tested and not proved: that the first rewriting never loses a case.
  9,800 random questions showed none lost.
- **A third review, of the restatement as it is since 2026-12-24**, by a reader who had not seen the reasoning behind it: it found no wrong proof.
  About 190,000 scripts of the shapes that `l4 prove` writes went to z3 as written and in every form, with no opposite answer.
  More than 90,000 of them were built to have a counterexample, so that any proof of one would have been wrong, whatever z3 says of it.
- **A fourth review, of what the ranges add** (2026-12-25): it found no wrong proof, by reading or in about 16,400 random scripts and 2,900 altered copies of L4's own questions.
  For most of the random ones z3 also said that neither script has a counterexample that the other has not.
- **Faults planted in the restatement** (2026-12-24, with 107 of the questions): all 42 are noticed.
  About half of them are noticed only by the unit tests, because no script among those shows them, or because z3 alone cannot.
  Eight more in what the ranges add (2026-12-25, with 72 questions) are noticed too, one of them only by the unit tests.
- **z3 is unaffected** (2026-12-23): on 362 files, `l4 prove`, `--json` and `--emit-smt` give exactly what they did before the engine moved.
  So do the reports with cvc5 1.4.2, on the same files: named alone, and asked where z3 gave no answer, which happened in 4 of them.

## Limits

- Axeyum leaves more of L4's questions unanswered than z3 does (the figures are above), so expect `unknown` more often.
  Its own documentation is open about this: it calls Axeyum "a research-grade Rust stack with strong foundations", not a general z3 replacement, and [lists what it does not do](https://github.com/mjbommar/axeyum/blob/b7cecdf420/docs/user-guide/limitations.md).
- It has been tried with no more than 10 seconds a question.
- The two modules are large as built here: about 74 MB for L4 (2026-12-24) and 37 MB for Axeyum, neither of them optimised for size.
- A question that calls a rule many times can be slow in the browser because of L4 and not of the solver: one test file, `maybe.l4`, takes 10 seconds there and 1.5 with the native `l4` (2026-12-24).
