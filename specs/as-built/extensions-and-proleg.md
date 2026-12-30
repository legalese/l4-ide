# Your own commands in `l4`, and PROLEG with the burden of proof

Checked against `unstable` 3e958e4345 on 2026-12-30: its code, and runs of its library, its `l4` and both parts' examples.
`main` (release 1.7.126, and its code at ce4249398b) has neither; what of them runs there is said below.

## Part 1: your own commands and export formats

You want `l4 export size`, a format that only your office needs.

```haskell
main :: IO ()
main = mainWith noExtensions
  { extEdition = Just "ours"
  , extCommands = [MkExtCommand "hello" (info (helper <*> pure (putStrLn "hello")) (progDesc "Say hello"))]
  , extExports = [MkExtCommand "size" (info (helper <*> fmap size (strArgument (metavar "FILE"))) (progDesc "Count the imports"))]
  }

size :: FilePath -> IO ()
size file = do
  (messages, loaded) <- makeEvalConfig (FixedNowOpt Nothing) >>= \ cfg -> loadChecked cfg file
  mapM_ (Text.hPutStrLn stderr) messages
  maybe exitFailure (print . length . (.lmImports)) loaded
```

With its imports (`L4.Cli.Main`, `L4.Cli.Extensions`, `L4.Cli.Common`), this is `l4` with two additions: `myl4 run fee.l4` works, `myl4 export size fee.l4` prints how many files `fee.l4` imports, directly or not, and `myl4 --version` says `dev (ours edition)`.

- B1. `l4` itself is a library, `jl4:l4-cli`, and a program of one line, `mainWith noExtensions`.
  An addition is compiled in; nothing is loaded when the program runs.
- B2. You can add commands, `l4 export` formats, and files that `l4 explore --emit` writes.
  Each is in the help, after the built-in ones.
  A file name that would leave the folder is refused.
- B3. A format reads its file as the built-in ones do (`loadChecked`): it gets the checked file and its imports, or, after an error, only the messages, which it must print itself.
- B4. An addition cannot take the place of a built-in: a command named `run` or `a.l4`, a format `dmn`, or two of one name stop the program before it reads an argument, `--version` too, with exit status 1.
  ``two commands are named `run`: a name added by the ours extension cannot be one that a built-in or another extension already has``
- B5. Two sets of additions are joined with `<>`: `dev (ours+theirs edition)`.
- B6. Started under a name that begins `jl4-lsp`, your program is the language server alone, as `l4` is.

Meng ruled on 2026-10-30 that a second edition is built from this one and a package beside it; the library's form was chosen in building.
It needs nothing that `main` lacks: there the commands are parts of one program (`jl4/app/`), which no other package can call.

Tests: `jl4/tests-cli/CliTest/Extensions.hs`, whose test program is itself such a program; its files for `explore` need `l4 explore`.

## Part 2: PROLEG and the burden of proof

PROLEG is Ken Satoh's language for Japanese civil cases: rules, their exceptions, and who must prove what.
No L4 becomes PROLEG, and no PROLEG becomes L4: `l4 export proleg` is "Invalid argument `proleg'", exit status 1.
There is a library, `jl4-proleg`, that reads and prints PROLEG and reckons with burdens, and `burden.l4`, which does the reckoning in L4; no command uses either.

With `jl4-proleg/l4/burden.l4` beside it, for `l4` does not carry that file,

```l4
IMPORT burden

`the lease ends` MEANS conj (LIST sublet, (notProven approval))
sublet   MEANS established Plaintiff "the tenant sublet"
approval MEANS unestablished Defendant "the landlord approved it"

#EVAL resolve `the lease ends`
#EVAL `the lease ends`'s obligations
```

gives `TRUE`, and the list: the plaintiff must prove "the tenant sublet", the defendant "the landlord approved it".

### The rules

- B7. A claim carries who must prove it and whether it is proven.
  You say both; the library works out neither.
- B8. What nobody proves counts as not so, and the one who had to prove it loses by that.
  An unproven approval is an exception that falls away, and the lease ends; an unproven sublease, and it does not.
  The answer is `TRUE` or `FALSE`, never "not known": this is not how L4 treats a [fact not yet known](unknown-facts.md).
- B9. An exception can have an exception: a proven abuse defeats the defence "no abuse of confidence", and the lease ends after all.
- B10. The list of burdens is whole, however the case ends; a claim used twice is in it twice.
- B11. Who must prove and who did are two things: in the lease of the tests the defendant admits six facts, and they stay the plaintiff's to prove.
- B12. `flipBurden` gives every burden in a claim to the other party.
- B13. A claim proven false is not proven: `burden.l4` says `FALSE` of it.
  Ours in Haskell (#1634) says `True`: `resolve (prove p c (Just False))`.
- B14. The reader takes rules (`p <= q, r.`), `exception(p, e).`, facts, and the four statements of a case (`allege`, `provide_evidence`, `admission`, `plausible`).
  It draws nothing from them: no code says that what is `plausible` is proven.
  All else should be refused, with its line.
  Ours (#1634) refuses `:-`, `\+`, `>=` and 3.5, but with "expected end of input" and no line, and takes these without a word:
  - `exception(p, e) <= q.`, an exception with a condition, as a rule about something called `exception`, so that the exception is lost; so too `allege(a, plaintiff) <= b.`;
  - `exception(p).` and `plausible(a, b).`, as facts;
  - `allege(a, claimant).`: the grammar lets any term be the party, so a slip there is not seen;
  - a `/*` that is never closed: all that follows it is gone.
- B15. What is printed should read back as the same.
  Ours (#1634) loses the quotes: `minor('Alice').` is printed as `minor(Alice).`, where `Alice` is a variable, so that everybody is a minor.
  `'hand over'(x).` comes out as text that it cannot read.
  In a string it loses the backslashes: `p("a\\b").` comes back as another string, and `p("a\"b").` cannot be read back.

### Who decided, and what it needs

The record names nobody for these rules.
Open there, and first to be decided by who wants the export: how L4 says that a condition is an exception, and whose (LP-R6).
`x AND NOT approval` says neither.
PROLEG's `plaintiff` is who must prove, and never the `PARTY` of a duty.
It needs nothing that `main` lacks: `burden.l4` and the example give the same there.

Tests: `jl4-proleg/test/Burden.hs` and `Roundtrip.hs`, with `examples/lease.pl` and `minor-duress.pl`, which quote no name.
`jl4-proleg/l4/burden.l4` has four `#ASSERT`s, which no test runs.

## The design record

- Part 1: [BACKEND-PORTFOLIO-SPEC §2.5.1](../proposals/BACKEND-PORTFOLIO-SPEC.md), "Mechanism"; what can go wrong is at the head of [the module](../../jl4/app/L4/Cli/Extensions.hs).
- Part 2: [burden of proof](../../jl4-proleg/docs/burden-of-proof.md) is the theory; its §4.2 (a presumption for each claim), §6 (other languages) and §8 (standards of proof) are not built.
  [LOGIC-PROGRAMMING-BACKENDS-SPEC](../proposals/LOGIC-PROGRAMMING-BACKENDS-SPEC.md) §1.3, §5.4: the export, a plan.
