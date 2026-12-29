-- | Black-box tests for @l4 explore@ (REGULATIVE-LOWERING-SPEC.md §4, WP1;
-- §5, WP2): the exit status a CI job reads, and the coverage line it ends
-- with. The graphs and the checks' verdicts are pinned in
-- @jl4/tests/LtsExplore.hs@; what only the binary can show is that an
-- incomplete exploration, a violated property and an unanswered one do not
-- exit 0 (§4.2: "a CI job cannot read a refused run as green"), and that a
-- printed counterexample, pasted into the file, is reproduced by @l4 run@
-- (§5.4); and that @--emit@ (§6.1, WP3) writes its files without changing
-- the status, gives fairness only to the actor @--fair@ names, makes the
-- relation total where a bound left a state with no edge, and refuses a
-- @--fair@ that names nothing.
module CliTest.Explore (spec, fixtures) where

import Control.Monad (forM_, unless)
import Data.Char (isDigit)
import Data.Aeson (Value (..), eitherDecodeStrict)
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Foldable (for_, toList)
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, sort, tails)
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import System.Directory (copyFile, listDirectory)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common

brief :: FilePath
brief = "examples" </> "explore" </> "brief"

-- | The fixtures of smucclaw/l4-ide#1081, the instants an act is tried at.
instants :: FilePath
instants = "tests-cli" </> "fixtures" </> "explore-instants"

-- | The fixtures of smucclaw/l4-ide#1087, a breached position that still has a
-- part waiting.
breached :: FilePath
breached = "tests-cli" </> "fixtures" </> "explore-breached"

-- | The fixture of legalese/l4-ide#1324, an @ROR@ that the machine runs apart
-- from its other alternative.
heldApart :: FilePath
heldApart = "tests-cli" </> "fixtures" </> "explore-held-apart"

startFixtures :: FilePath
startFixtures = "tests-cli" </> "fixtures" </> "explore-start"

-- | @--from-trace@: exploring from the position a @#TRACE@'s events leave.
fromTrace :: FilePath
fromTrace = "tests-cli" </> "fixtures" </> "explore-from-trace"

-- | The fixtures of smucclaw/l4-ide#1106, a rule under a § heading.
sections :: FilePath
sections = "tests-cli" </> "fixtures" </> "lts-sections"

-- | The fixtures of smucclaw/l4-ide#1107, a deadline written as a name or an
-- expression.
deadlines :: FilePath
deadlines = "tests-cli" </> "fixtures" </> "explore-deadlines"

-- | The fixtures of legalese/l4-ide#1103, duties whose party is a STRING.
partyTypes :: FilePath
partyTypes = "tests-cli" </> "fixtures" </> "lts-party-types"

-- | legalese/l4-ide#1166: two obligations of one rule that differ only in a
-- value of the act.
sameNorm :: FilePath
sameNorm = "tests-cli" </> "fixtures" </> "lts-same-norm"

-- | legalese/l4-ide#1358: a party that is a record, and nothing has evaluated
-- its fields.
recordParty :: FilePath
recordParty = "tests-cli" </> "fixtures" </> "explore-record-party"

-- | Review of smucclaw/l4-ide#1107: the kept answer of a constant that reads
-- a ledger, called four ways.
keptAnswers :: FilePath
keptAnswers = "tests-cli" </> "fixtures" </> "explore-kept-answers"

-- | Review of smucclaw/l4-ide#1107: rules that read the run, in an imported
-- file.
imported :: FilePath
imported = "tests-cli" </> "fixtures" </> "explore-imported"

-- | Review of smucclaw/l4-ide#1107: properties that read a ledger through a
-- rule, called three ways.
propertyReaders :: FilePath
propertyReaders = "tests-cli" </> "fixtures" </> "explore-property-readers"

-- | Review of smucclaw/l4-ide#1107: acts the what-if cannot replay.
actions :: FilePath
actions = "tests-cli" </> "fixtures" </> "explore-actions"

-- | legalese/l4-ide#1433: an input that never ends, worked out before any event.
memory :: FilePath
memory = "tests-cli" </> "fixtures" </> "explore-memory"

-- | What `l4 run` printed for each directive, in order: @FULFILLED@, @BREACHED@,
-- @OPEN@ (an obligation still standing: a result that starts with a party), or
-- @OTHER: ...@ for anything else, an evaluation error included, so that a
-- failed run cannot pass as an act the contract passed over.
runResults :: String -> [String]
runResults out = [ classify (dropWhile (== ' ') next) | "Result:" : next : _ <- tails (map (filter (/= '\r')) (lines out)) ]
  where
    classify l
      | "FULFILLED" `isPrefixOf` l = "FULFILLED"
      | "DEONTIC BREACHED" `isPrefixOf` l = "BREACHED"
      | "PARTY " `isPrefixOf` l || "(PARTY " `isPrefixOf` l = "OPEN"
      | otherwise = "OTHER: " <> take 60 l

-- | Contracts with a part that can be ended.
endings :: FilePath
endings = "examples" </> "lts" </> "endings.l4"

fixtures :: [FilePath]
fixtures =
  [ endings ]
  <> [ brief </> f | f <- ["d1-naive.l4", "d2-reread.l4", "d3-atomic.l4", "refused-number.l4", "properties.l4"] ]
  <> [ instants </> f | f <- ["clocks.l4", "window.l4", "half.l4", "adjacent.l4", "open.l4", "flip3.l4", "room.l4", "lapse.l4", "merged.l4", "lapse-fixed.l4", "cap-re.l4", "own-lapse.l4", "frac-re.l4", "fx-fork.l4", "fx-barrier.l4", "succ2.l4", "hidden.l4", "succ4.l4", "cap-shift.l4", "frac-start.l4", "frac-wait.l4", "frac-stamp.l4"] ]
  <> [ breached </> f | f <- ["sale.l4", "resell.l4", "continuation.l4", "which-reason.l4", "which-reason-computed.l4", "which-reason-party.l4", "which-reason-unrelated.l4", "which-reason-name.l4", "lost-alike.l4", "lost-alike-order.l4", "lost-distinct.l4", "lost-twice.l4", "lost-named.l4", "lost-where.l4", "lost-passed.l4", "lost-fold.l4", "lost-inline.l4", "lost-shant.l4", "lost-every.l4", "group.l4", "group-ends.l4", "group-window.l4", "barrier.l4", "earlier-call.l4", "resumed-late.l4", "lost-field-literal.l4", "lost-either.l4", "lost-either-ban.l4", "lost-nested.l4", "pending-connective.l4", "barrier-breach.l4", "lost-twice-field.l4", "lost-where-field.l4", "lost-passed-field.l4", "lost-fold-field.l4", "lost-must-hence-field.l4", "lost-must-lest-field.l4", "lost-shant-field.l4", "lost-field-shared.l4", "lost-field-two-acts.l4", "lost-bare-act.l4"] ]
  <> [ heldApart </> "late-signer.l4" ]
  <> [ fromTrace </> f | f <- ["sale.l4", "carry.l4", "dated.l4", "expression.l4", "ended.l4"] ]
  <> [ sections </> f | f <- ["sectioned.l4", "two-sections.l4", "root-and-section.l4", "same-heading.l4", "nested-ambiguous.l4", "different-types.l4", "two-at-top.l4", "two-unnamed.l4", "root-and-two.l4", "unnamed-and-named.l4", "number-first-sections.l4", "number-first-top.l4", "top-number-section-contract.l4", "top-contract-section-number.l4", "top-and-section-deontic-types.l4", "two-sections-deontic-types.l4", "inner-inner.l4", "single-number-top.l4", "single-number-section.l4", "root-and-unnamed.l4", "root-unnamed-and-named.l4", "root-unnamed-number.l4", "two-top-same-type.l4", "mixed-spellings.l4", "two-top-deontic-types.l4", "local-imported.l4", "local-imported-lib.l4", "aka-heading.l4", "synonym-single.l4", "synonym-root-and-section.l4", "number-no-giveth-section.l4", "no-giveth-top-and-section.l4", "two-non-contracts.l4"] ]
  <> [ partyTypes </> f | f <- ["two-string-duties.l4"] ]
  <> [ sameNorm </> "sized.l4" ]
  <> [ memory </> f | f <- ["price.l4", "deadline.l4", "closed.l4", "after-another.l4"] ]
  <> [ deadlines </> f | f <- ["shapes.l4", "given.l4", "carried.l4", "armed.l4", "ledger.l4", "called.l4", "section-given.l4", "section-reader.l4", "clock.l4", "locals.l4", "slow.l4", "dated.l4", "section-default.l4"] ]
  <> [ recordParty </> f | f <- ["actor-line.l4", "actor-line-enum.l4", "unread.l4", "unread-enum.l4", "placeholder.l4", "computed.l4", "computed-literal.l4", "every.l4", "later-part.l4", "cached-field.l4", "cached-field-all.l4", "address.l4", "address-swapped.l4", "later-part-reader.l4", "later-part-term.l4", "later-part-party.l4"] ]
  <> [ keptAnswers </> f | f <- ["positional.l4", "named.l4", "genitive.l4", "wrapper.l4", "recording.l4", "bare.l4", "who-acted-last.l4", "not-asked.l4", "guard-records.l4"] ]
  <> [ imported </> f | f <- ["readers.l4", "deadlines.l4", "kept.l4", "property.l4", "taken.l4", "taken-via.l4", "hop1.l4", "hop2.l4", "section-act.l4", "replay.l4", "supplier.l4", "section-supplied.l4", "hop-a.l4", "hop-b.l4", "hop-c.l4", "my lib supplied.l4", "caf\233 supplied.l4", "odd-space-supplied.l4", "odd-accent-supplied.l4", "section-party-supplied-lib.l4", "section-party-supplied-main.l4"] ]
  <> [ propertyReaders </> f | f <- ["positional.l4", "with.l4", "genitive.l4"] ]
  <> [ actions </> f | f <- ["section-given.l4", "section-party.l4", "section-party-in-place.l4", "local-function.l4", "section-default.l4", "section-siblings.l4"] ]

-- | The acceptance run of the fixtures' README: the clock bounded at
-- closing, the cells the properties read kept.
acceptance :: [String]
acceptance =
  [ "--until", "75600"
  , "--keep", "open at acceptance", "--keep", "dinners bought", "--keep", "dinners cancelled"
  , "--keep", "dinner status record", "--keep-latest", "belief", "--keep-latest", "plan"
  ]

-- | The brief's safety and reachability properties, P1 to P4. P2 and P4 read
-- `dinners cancelled`, which none of the brief's designs writes (one set of
-- properties serves several designs), so a run that names them says so.
safety :: [String]
safety =
  [ "--until", "75600"
  , "--unwritten", "dinners cancelled"
  , "--always", "every dinner was accepted while open"
  , "--always", "at most one dinner is bought"
  , "--reachable", "Alice's belief is stale"
  , "--stays", "one dinner is bought"
  ]

-- | A one-party contract with no #TRACE whose only COMMIT is on the tick of
-- its deadline, so that cell is written on a path that merges into a state
-- already seen.
lateContract :: [String]
lateContract =
  [ "DECLARE Who IS ONE OF W"
  , "DECLARE Move IS ONE OF go"
  , ""
  , "GIVETH A DEONTIC Who Move"
  , "`late` MEANS"
  , "    PARTY W"
  , "    MUST  go"
  , "    WITHIN 10"
  , "    HENCE FULFILLED"
  , "    LEST  COMMIT `missed` IS TRUE HENCE FULFILLED"
  ]

-- | The printed #TRACE that follows the comment line naming the property:
-- the comment, the #TRACE line and its indented events.
traceAfter :: String -> String -> [String]
traceAfter property out =
  case dropWhile (not . (("-- `" <> property <> "`") `isPrefixOf`)) (lines out) of
    comment : rest -> comment : takeWhile (\ l -> "#TRACE" `isPrefixOf` l || "    " `isPrefixOf` l) rest
    [] -> []

-- | The residual `l4 run` reaches by these events from the outset of this
-- fixture's contract, as one line, without the instants it says a declared
-- breach took effect at. `l4 run`'s text ends such a breach with @AT 2@
-- (smucclaw/l4-ide#1167, ruled by Meng 2026-12-15: the instant goes in the
-- text output), and the graph's state keys, which are machine-readable output,
-- have never held it, so the comparison holds modulo declared-breach instants
-- (decided by Claude 2026-12-15, pending Meng's review). A declared breach is
-- the one breach whose instant the graph does not key a state on.
reachedBy :: FilePath -> FilePath -> String -> [String] -> IO String
reachedBy bin fixture name events = withSystemTempDirectory "l4-explore-reach" \ dir -> do
  original <- readFile fixture
  let own = takeWhile (not . ("#TRACE" `isPrefixOf`)) (lines original)
  writeFile (dir </> "t.l4") (unlines (own <> ["#TRACE " <> name <> " AT 0 WITH"] <> map ("  " <>) events))
  Output rcode rout _ <- runL4 bin ["run", dir </> "t.l4"]
  rcode `shouldBe` ExitSuccess
  pure (unwords (withoutDeclaredInstants (words (filter (/= '\r') (unlines (withoutClockLines (takeWhile (not . null) (drop 1 (dropWhile (/= "Result:") (lines rout))))))))))

-- | Words with every @AT <instant>@ taken out: a number, or a date and its
-- weekday (@AT 2026-07-01, Wednesday@), with the time of day an instant that
-- is not a whole day adds (@AT 2026-07-01, Wednesday, 10:30 UTC@). The
-- contracts these tests read print no other @AT@.
withoutDeclaredInstants :: [String] -> [String]
withoutDeclaredInstants = \ case
  "AT" : date : weekday : rest | isDateWord date -> withoutDeclaredInstants (afterTimeOfDay weekday rest)
  "AT" : n : rest | isNumberWord n -> withoutDeclaredInstants rest
  w : rest -> w : withoutDeclaredInstants rest
  [] -> []
  where
    -- a comma after the weekday means a time of day follows, and then @UTC@
    afterTimeOfDay :: String -> [String] -> [String]
    afterTimeOfDay weekday rest = case (reverse weekday, rest) of
      (',' : _, _time : "UTC" : rest') -> rest'
      _ -> rest
    isNumberWord, isDateWord :: String -> Bool
    isNumberWord n = not (null n) && all (\ c -> isDigit c || c `elem` ("./-" :: String)) n
    isDateWord d = case reverse d of
      ',' : d' -> isNumberWord d'
      _ -> False

-- | The states of @explore@'s text, each as its id, its residual's id, whether
-- it is marked terminal, and the events by which it is first reached. A state
-- reads @sN  depth D, residual rK[, terminal]@, then @first reached by:@ and the
-- events, then @ledgers:@.
statesOf :: String -> [(String, String, Bool, [String])]
statesOf out = go (lines out)
  where
    go (l : rest)
      | "s" `isPrefixOf` l, "  depth " `isInfixOf` l =
          let ws = words (map (\ c -> if c == ',' then ' ' else c) l)
              sid = case ws of { (w : _) -> w; [] -> "" }
              rid = case dropWhile (/= "residual") ws of { (_ : r : _) -> r; _ -> "" }
              events = map (drop 6) (takeWhile (not . ("    ledgers:" `isPrefixOf`)) (drop 1 rest))
          in (sid, rid, "terminal" `elem` ws, events) : go rest
      | otherwise = go rest
    go [] = []

-- | The residuals of @explore@'s text by id, each on one line: a residual that
-- is printed over several lines continues on lines indented past its id.
residualTexts :: String -> [(String, String)]
residualTexts out = collect (takeWhile (not . null) (drop 1 (dropWhile (not . ("Residuals (" `isPrefixOf`)) (lines out))))
  where
    collect [] = []
    collect (l : rest) =
      let (more, rest') = span (isPrefixOf "      ") rest
      in case words l of
           (rid : ws) -> (rid, unwords (ws <> concatMap words more)) : collect rest'
           [] -> collect rest'

-- | The transitions of @explore@'s text: from, to, label.
edgesOf :: String -> [(String, String, String)]
edgesOf out =
  [ (a, b, unwords label)
  | l <- takeWhile (not . null) (drop 1 (dropWhile (not . ("Transitions (" `isPrefixOf`)) (lines out)))
  , (a : "->" : b : label) <- [words l] ]

lastLine :: String -> String
lastLine = \ s -> case lines s of
  [] -> ""
  ls -> last ls

replaceAll :: String -> String -> String -> String
replaceAll from to = go
  where
    go [] = []
    go s@(c : cs)
      | from `isPrefixOf` s = to <> go (drop (length from) s)
      | otherwise = c : go cs

-- | A number with a fractional part, anywhere in the text.
hasFraction :: String -> Bool
hasFraction s = or [ isDig a && b == '.' && isDig c | (a, b, c) <- zip3 s (drop 1 s) (drop 2 s) ]
  where isDig ch = ch >= '0' && ch <= '9'

-- | The events by which the graph first reaches the state whose residual
-- holds all of these phrases, as the @#TRACE@ lines that replay them, and
-- the residual itself on one line. @explore@'s text shows each state as
-- @sN  depth D, residual rK@ then @first reached by:@ and the events, and
-- each residual as @rK  text@.
statePath :: [String] -> String -> Maybe ([String], String)
statePath phrases out = do
  (k, residual) <- case [ (takeWhile (/= ' ') (drop 3 l), unwords (words (drop 2 (dropWhile (/= ' ') (drop 2 l)))))
                        | l <- residualBlock, all (`isInfixOf` l) phrases ] of
    (hit : _) -> Just hit
    []        -> Nothing
  header <- case [ i | (i, l) <- zip [0 :: Int ..] ls, "  depth " `isInfixOf` l, residualId l == Just ("r" <> k) ] of
    (i : _) -> Just i
    []      -> Nothing
  let events = takeWhile (not . ("    ledgers:" `isPrefixOf`)) (drop (header + 2) ls)
  pure (map (drop 6) events, residual)
  where
    ls = lines out
    -- "s7  depth 2, residual r7, terminal" names residual r7
    residualId l = case dropWhile (/= "residual") (words (map (\ c -> if c == ',' then ' ' else c) l)) of
      (_ : r : _) -> Just r
      _           -> Nothing
    residualBlock = takeWhile (not . null) (drop 1 (dropWhile (not . ("Residuals (" `isPrefixOf`)) ls))

spec :: FilePath -> Spec
spec bin = describe "l4 explore" $ do
  it "refuses a --at, --now, --until or --grid too long to write out in full" $
    forM_ ["--at", "--now", "--until", "--grid"] $ \flag -> do
      Output code _ serr <- runL4 bin ["explore", instants </> "half.l4", flag, "0." <> replicate 1025 '1']
      (flag, code) `shouldBe` (flag, ExitFailure 1)
      serr `shouldSatisfy` ("at most 1024 zeros or decimal places" `isInfixOf`)

  -- a time stamp that is not a whole number is used as written; the note says
  -- what `l4 explore` will not do with it
  describe "a time stamp in a #TRACE that is not a whole number" $ do
    it "breach-clocks.l4: `l4 run` and `l4 check` print a note, once for each such stamp, and the exit status is the same" $
      forM_ ["run", "check"] \ verb -> do
        Output code _ serr <- runL4 bin [verb, "examples" </> "ok" </> "breach-clocks.l4"]
        code `shouldBe` ExitSuccess
        length (filter ("lint/fractional-trace-stamp" `isInfixOf`) (lines serr)) `shouldBe` 2
        serr `shouldSatisfy` ("`l4 explore` does not read it" `isInfixOf`)
        serr `shouldSatisfy` ("`--grid 0.2`, a step that divides this stamp, also tries the multiples of 0.2." `isInfixOf`)
        serr `shouldSatisfy` (not . ("tries whole instants only" `isInfixOf`))
        serr `shouldSatisfy` ("DiagnosticSeverity_Information" `isInfixOf`)

    it "frac-start.l4: a start that is not a whole number gets no note, because `l4 explore` reads it as its clock and names what that leaves untried" $ do
      forM_ ["run", "check"] \ verb -> do
        Output code _ serr <- runL4 bin [verb, instants </> "frac-start.l4"]
        code `shouldBe` ExitSuccess
        serr `shouldSatisfy` (not . ("fractional-trace-stamp" `isInfixOf`))
      Output code' sout _ <- runL4 bin ["explore", instants </> "frac-start.l4"]
      sout `shouldSatisfy` ("explored from its outset at 0.5" `isInfixOf`)
      sout `shouldSatisfy` ("PARTY P DOES a AT 0.5" `isInfixOf`)
      code' `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("an instant it needs (3.5) is not a whole number" `isInfixOf`)
      lastLine sout `shouldSatisfy` ("the clock where it stands, are tried; --grid N tries the multiples of N" `isInfixOf`)

    it "frac-wait.l4: after time passes a deadline that is a fraction, the act that follows is tried at the clock there, a fraction, and the deadline it then needs is named" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "frac-wait.l4"]
      map (filter (/= '\r')) (lines sout) `shouldSatisfy` elem "      PARTY Q DOES b AT 3.5"
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("not a whole number" `isInfixOf`)

    it "frac-stamp.l4: the --grid step the note names is one under which the explorer tries the stamp, and a step that does not divide it never does" $ do
      Output code _ serr <- runL4 bin ["check", instants </> "frac-stamp.l4"]
      code `shouldBe` ExitSuccess
      let marker = "`--grid "
          steps = [ takeWhile (/= '`') (drop (length marker) t) | t <- tails serr, marker `isPrefixOf` t ]
          triedAt38 sout = elem "      PARTY P DOES a AT 3.8" (map (filter (/= '\r')) (lines sout))
      steps `shouldBe` ["0.2"]
      forM_ steps \ step -> do
        Output _ sout _ <- runL4 bin ["explore", instants </> "frac-stamp.l4", "--grid", step]
        sout `shouldSatisfy` triedAt38
      -- a step of 0.5 is not one the stamp is a multiple of: green, and no act at 3.8
      Output code' sout' _ <- runL4 bin ["explore", instants </> "frac-stamp.l4", "--grid", "0.5"]
      code' `shouldBe` ExitSuccess
      sout' `shouldSatisfy` (not . triedAt38)

    it "half.l4 under --grid 0.5: acts are tried at the halves between whole instants (the explorer's side of what the note says)" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "half.l4", "--grid", "0.5"]
      code `shouldBe` ExitSuccess
      forM_ ["0", "0.5", "1", "1.5", "2", "2.5"] \ t ->
        map (filter (/= '\r')) (lines sout) `shouldSatisfy` elem ("      PARTY P DOES a AT " <> t)
      lastLine sout `shouldSatisfy` ("time on a grid of 0.5" `isInfixOf`)

    it "must-example.l4: whole stamps get no note" $ do
      Output code _ serr <- runL4 bin ["run", ".." </> "doc" </> "reference" </> "regulative" </> "must-example.l4"]
      code `shouldBe` ExitSuccess
      serr `shouldSatisfy` (not . ("fractional-trace-stamp" `isInfixOf`))

  it "explores D1 to the probes' 12 states and 21 transitions, ends with the coverage line, and exits 0" $ do
    Output code sout _ <- runL4 bin (["explore", brief </> "d1-naive.l4"] <> acceptance)
    code `shouldBe` ExitSuccess
    lastLine sout `shouldSatisfy` ("Coverage: 12 states, 21 transitions; frontier exhausted; nothing refused; nothing untried" `isPrefixOf`)

  it "explores D3 to 10 states and 21 transitions and exits 0" $ do
    Output code sout _ <- runL4 bin (["explore", brief </> "d3-atomic.l4"] <> acceptance)
    code `shouldBe` ExitSuccess
    lastLine sout `shouldSatisfy` ("Coverage: 10 states, 21 transitions; frontier exhausted" `isPrefixOf`)

  it "refuses refused-number.l4's NUMBER payload by name and exits 2" $ do
    Output code sout _ <- runL4 bin (["explore", brief </> "refused-number.l4"] <> acceptance)
    code `shouldBe` ExitFailure 2
    let line = lastLine sout
    line `shouldSatisfy` ("Coverage: " `isPrefixOf`)
    line `shouldSatisfy` ("REFUSED 1: `act` of type Act, constructor `ledger records Bob's purchase` (its field `recorded at` is a NUMBER" `isInfixOf`)

  it "exits 3 when the depth bound stops it, and says so" $ do
    Output code sout _ <- runL4 bin (["explore", brief </> "d1-naive.l4", "--max-depth", "2"] <> acceptance)
    code `shouldBe` ExitFailure 3
    lastLine sout `shouldSatisfy` ("frontier NOT exhausted" `isInfixOf`)

  it "puts the coverage line on stderr too when the graph is JSON" $ do
    Output code sout serr <- runL4 bin (["explore", brief </> "refused-number.l4", "--json"] <> acceptance)
    code `shouldBe` ExitFailure 2
    sout `shouldSatisfy` ("\"coverage\"" `isInfixOf`)
    lastLine serr `shouldSatisfy` ("Coverage: " `isPrefixOf`)

  it "exits 1 on a --contract that names no rule" $ do
    Output code _ serr <- runL4 bin ["explore", brief </> "d1-naive.l4", "--contract", "no such rule"]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("no rule named `no such rule`" `isInfixOf`)

  -- Three silent failures that the adversarial pass of 2026-10-26 reproduced
  -- (each exited 0 and printed a confident line), now loud or true.
  describe "a part that UNTIL or EXPIRES can end" $ do
    it "is not explored, and that is said, when it is there from the start" $ do
      Output code sout serr <- runL4 bin ["explore", endings, "--contract", "the agreement"]
      code `shouldBe` ExitFailure 1
      sout `shouldBe` ""
      serr `shouldSatisfy` ("l4 explore does not follow that yet" `isInfixOf`)
    it "is untried, and named, when an act leads to it" $ do
      Output code sout _ <- runL4 bin ["explore", endings, "--contract", "a trial, then the agreement"]
      code `shouldBe` ExitFailure 2
      sout `shouldSatisfy` ("UNTRIED" `isInfixOf`)
      sout `shouldSatisfy` ("l4 explore does not follow that yet" `isInfixOf`)

  describe "what used to pass without a word" $ do
    it "exits 1 on an --until before the outset, instead of holding every property of the one state" $ do
      Output code _ serr <- runL4 bin ["explore", brief </> "d1-naive.l4", "--until", "0", "--always", "every dinner was accepted while open"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("is before the outset at 64800" `isInfixOf`)

    it "exits 1 when a property, --emit or --fair is asked of a file with no #TRACE, and 0 when nothing was asked" $
      withSystemTempDirectory "explore-notrace" $ \ dir -> do
        let file = dir </> "late.l4"
        writeFile file (unlines lateContract)
        Output plain sout _ <- runL4 bin ["explore", file]
        plain `shouldBe` ExitSuccess
        sout `shouldSatisfy` ("Nothing to explore" `isInfixOf`)
        Output asked _ serr <- runL4 bin ["explore", file, "--always", "no such rule at all"]
        asked `shouldBe` ExitFailure 1
        serr `shouldSatisfy` ("Nothing was checked" `isInfixOf`)
        Output fair _ _ <- runL4 bin ["explore", file, "--emit", dir </> "out", "--fair", "W"]
        fair `shouldBe` ExitFailure 1

    it "names, on the coverage line, a cell written only on a path that merges into a state already seen" $
      withSystemTempDirectory "explore-merge" $ \ dir -> do
        let file = dir </> "late.l4"
        writeFile file (unlines lateContract)
        Output _ sout _ <- runL4 bin ["explore", file, "--contract", "late"]
        lastLine sout `shouldSatisfy` ("write-only cells dropped: OFFICIAL's `missed`" `isInfixOf`)

  describe "--always, --reachable, --stays, --eventually (WP2)" $ do
    it "D1 violates P1 by check, Bob's purchase, buy, prints it as a #TRACE, and exits 4" $ do
      Output code sout _ <- runL4 bin (["explore", brief </> "d1-naive.l4"] <> safety)
      code `shouldBe` ExitFailure 4
      sout `shouldSatisfy` ("always `every dinner was accepted while open`: violated after 3 events" `isInfixOf`)
      drop 1 (traceAfter "every dinner was accepted while open" sout) `shouldBe`
        [ "#TRACE `the arrangement` AT 64800 WITH"
        , "    PARTY World DOES `Alice checks whether dinner is bought` AT 64800"
        , "    PARTY World DOES `ledger records Bob's purchase` AT 64800"
        , "    PARTY World DOES `Alice buys dinner` AT 64800"
        ]
      lastLine sout `shouldSatisfy` ("Coverage: 12 states, 21 transitions; frontier exhausted" `isPrefixOf`)

    it "the counterexample, pasted into D1, is reproduced by l4 run: the official record ends open at acceptance FALSE" $ do
      Output _ sout _ <- runL4 bin (["explore", brief </> "d1-naive.l4"] <> safety)
      let printed = traceAfter "every dinner was accepted while open" sout
      length printed `shouldBe` 5
      withSystemTempDirectory "l4-explore-replay" \ dir -> do
        original <- readFile (brief </> "d1-naive.l4")
        copyFile (brief </> "properties.l4") (dir </> "properties.l4")
        -- the file's own traces are taken out, so the run prints only the pasted one
        let own = takeWhile (not . ("§ `D1: the traces`" `isPrefixOf`)) (lines original)
        writeFile (dir </> "d1-naive.l4") (unlines (own <> [""] <> printed))
        Output code out _ <- runL4 bin ["run", dir </> "d1-naive.l4"]
        code `shouldBe` ExitSuccess
        let official = takeWhile (not . null) (drop 1 (dropWhile (/= "Official record:") (lines out)))
        map (takeWhile (/= '[')) official `shouldBe`
          [ "  COMMIT `dinner status record` IS opened   "
          , "  COMMIT `dinner status record` IS taken   "
          , "  COMMIT `dinners bought` IS `dinner for two`   "
          , "  COMMIT `open at acceptance` IS FALSE   "
          ]

    it "D2 violates P1 by check, re-read, Bob's purchase, buy" $ do
      Output code sout _ <- runL4 bin (["explore", brief </> "d2-reread.l4"] <> safety)
      code `shouldBe` ExitFailure 4
      drop 2 (traceAfter "every dinner was accepted while open" sout) `shouldBe`
        [ "    PARTY World DOES `Alice checks whether dinner is bought` AT 64800"
        , "    PARTY World DOES `Alice reads the ledger again` OF TRUE AT 64800"
        , "    PARTY World DOES `ledger records Bob's purchase` AT 64800"
        , "    PARTY World DOES `Alice buys dinner` AT 64800"
        ]

    it "D3 holds P1, P2 and P4, reaches P3, and exits 0" $ do
      Output code sout _ <- runL4 bin (["explore", brief </> "d3-atomic.l4"] <> safety)
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("Checks (4): 4 hold" `isInfixOf`)

    it "a liveness property is unknown, never guessed, and exits 5" $ do
      Output code sout _ <- runL4 bin ["explore", brief </> "d3-atomic.l4", "--until", "75600", "--eventually", "Alice has bought or stopped"]
      code `shouldBe` ExitFailure 5
      sout `shouldSatisfy` ("eventually `Alice has bought or stopped`: unknown (liveness: run the emitted model)" `isInfixOf`)

    it "with --json the checks are in the graph's object and the summary goes to stderr too" $ do
      Output code sout serr <- runL4 bin (["explore", brief </> "d1-naive.l4", "--json"] <> safety)
      code `shouldBe` ExitFailure 4
      sout `shouldSatisfy` ("\"checks\"" `isInfixOf`)
      sout `shouldSatisfy` ("\"labels\"" `isInfixOf`)
      serr `shouldSatisfy` ("Checks (4): 1 violated, 3 hold" `isInfixOf`)

    it "exits 1 on a property that names no rule, or an --if-always with no --eventually before it" $ do
      Output code _ serr <- runL4 bin ["explore", brief </> "d1-naive.l4", "--always", "no such rule"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("no rule named `no such rule`" `isInfixOf`)
      Output code' _ serr' <- runL4 bin ["explore", brief </> "d1-naive.l4", "--if-always", "the ledger is open"]
      code' `shouldBe` ExitFailure 1
      serr' `shouldSatisfy` ("must come straight after one" `isInfixOf`)

  -- §4.1, ruled 2026-10-26: what a run's observers can tell apart is what
  -- it keeps in a state. A property input named for a cell nothing writes is
  -- refused (it is empty in every state, as a misspelt one would be) unless
  -- --unwritten names the cell; and --emit with no property named keeps the
  -- cells the file's properties read, since the emitted model's consumer
  -- is unseen.
  describe "unwritten cells and the cells an emitted model keeps (§4.1)" $ do
    it "refuses a property input named for a cell nothing writes, naming the property and the cell, and exits 1 before exploring" $ do
      Output code sout serr <- runL4 bin ["explore", brief </> "d1-naive.l4", "--until", "75600", "--always", "at most one dinner is bought"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("--always `at most one dinner is bought`: its input `dinners cancelled` is named for a cell that no RECORD, COMMIT or ATTEST in the file or its imports writes" `isInfixOf`)
      serr `shouldSatisfy` ("--unwritten 'dinners cancelled'" `isInfixOf`)
      sout `shouldBe` ""

    it "lifts the refusal for the cell --unwritten names, and the graph is the one that property's cells make: 10 states, not 12" $ do
      Output code sout _ <- runL4 bin ["explore", brief </> "d1-naive.l4", "--until", "75600", "--always", "at most one dinner is bought", "--unwritten", "dinners cancelled"]
      code `shouldBe` ExitSuccess
      lastLine sout `shouldSatisfy` ("Coverage: 10 states, 18 transitions; frontier exhausted" `isPrefixOf`)

    it "does not lift it for a cell --unwritten does not name, so a misspelt exemption leaves the refusal in place" $ do
      Output code _ serr <- runL4 bin ["explore", brief </> "d1-naive.l4", "--until", "75600", "--always", "at most one dinner is bought", "--unwritten", "dinners canceled"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("its input `dinners cancelled`" `isInfixOf`)

    it "refuses a misspelt input, which held on a cell nobody wrote before this rule" $
      withSystemTempDirectory "explore-typo" $ \ dir -> do
        copyFile (brief </> "d1-naive.l4") (dir </> "d1-naive.l4")
        props <- readFile (brief </> "properties.l4")
        writeFile (dir </> "properties.l4") (replaceAll "open at acceptance" "open at acceptence" props)
        Output code _ serr <- runL4 bin ["explore", dir </> "d1-naive.l4", "--until", "75600", "--always", "every dinner was accepted while open"]
        code `shouldBe` ExitFailure 1
        serr `shouldSatisfy` ("its input `open at acceptence` is named for a cell that no RECORD, COMMIT or ATTEST" `isInfixOf`)

    it "leaves a bare run as it was: D1 is 10 states, with no --emit and no property" $ do
      Output code sout _ <- runL4 bin ["explore", brief </> "d1-naive.l4", "--until", "75600"]
      code `shouldBe` ExitSuccess
      lastLine sout `shouldSatisfy` ("Coverage: 10 states, 18 transitions; frontier exhausted" `isPrefixOf`)

    it "keeps, for an emitted model with no property named, every cell the file's properties read: D1's .aut has 12 states, and stderr lists the cells" $
      withSystemTempDirectory "l4-explore-emit-keep" \ dir -> do
        Output code _ serr <- runL4 bin ["explore", brief </> "d1-naive.l4", "--until", "75600", "--emit", dir]
        code `shouldBe` ExitSuccess
        serr `shouldSatisfy` ("--emit with no property named keeps, in the state, every cell a property of the file or its imports reads: `belief`, `dinner status record`, `dinners bought`, `open at acceptance`, `plan`" `isInfixOf`)
        aut <- readFile (dir </> "d1_naive.aut")
        take 1 (map (filter (/= '\r')) (lines aut)) `shouldBe` ["des (0,21,12)"]

    it "keeps only the named property's cells when --emit has one named: the same D1 is 10 states, and stderr does not claim otherwise" $
      withSystemTempDirectory "l4-explore-emit-named" \ dir -> do
        Output code _ serr <- runL4 bin ["explore", brief </> "d1-naive.l4", "--until", "75600", "--always", "at most one dinner is bought", "--unwritten", "dinners cancelled", "--emit", dir]
        code `shouldBe` ExitSuccess
        serr `shouldSatisfy` (not . ("keeps, in the state" `isInfixOf`))
        aut <- readFile (dir </> "d1_naive.aut")
        take 1 (map (filter (/= '\r')) (lines aut)) `shouldBe` ["des (0,18,10)"]

  describe "--emit and --fair (WP3)" $ do
    it "writes D3's thirteen files, gives Alice's two moving acts weak fairness, and exits as it would without --emit" $
      withSystemTempDirectory "l4-explore-emit" \ dir -> do
        Output code _ serr <- runL4 bin (["explore", brief </> "d3-atomic.l4"] <> safety <> liveness <> ["--emit", dir, "--fair", "Alice"])
        -- a liveness property is unknown in process, so 5, as without --emit
        code `shouldBe` ExitFailure 5
        serr `shouldSatisfy` ("Emitted to " `isInfixOf`)
        files <- listDirectory dir
        sort files `shouldBe` sort
          ( [ "d3_atomic.aut", "d3_atomic.tla", "d3_atomic.cfg", "d3_atomic.smv", "d3_atomic.dot", "d3_atomic.pnml" ]
            <> [ "d3_atomic." <> p <> ".cfg"
               | p <- [ "Always_every_dinner_was_accepted_while_open", "Always_at_most_one_dinner_is_bought"
                      , "Never_Alice_s_belief_is_stale", "Stays_one_dinner_is_bought"
                      , "Eventually_Alice_has_bought_or_stopped"
                      , "Eventually_one_dinner_is_bought_if_always_the_ledger_is_open", "Eventually_Bob_has_bought" ] ] )
        tla <- readFile (dir </> "d3_atomic.tla")
        tla `shouldSatisfy` ("FairSpec == Spec /\\ WF_vars(World_Alice_checks_whether_dinner_is_bought) /\\ WF_vars(World_Alice_buys_dinner_OF_TRUE)\n" `isInfixOf`)
        smv <- readFile (dir </> "d3_atomic.smv")
        length [ () | l <- lines smv, "JUSTICE " `isPrefixOf` l ] `shouldBe` 2
        aut <- readFile (dir </> "d3_atomic.aut")
        take 1 (lines aut) `shouldBe` ["des (0,21,10)"]

    it "with no --fair, makes no action fair, and says so in the model" $
      withSystemTempDirectory "l4-explore-emit" \ dir -> do
        Output code _ _ <- runL4 bin ["explore", brief </> "d3-atomic.l4", "--until", "75600", "--emit", dir]
        code `shouldBe` ExitSuccess
        tla <- readFile (dir </> "d3_atomic.tla")
        tla `shouldSatisfy` ("none was named, so no action is fair" `isInfixOf`)
        tla `shouldSatisfy` ("FairSpec == Spec\n" `isInfixOf`)
        smv <- readFile (dir </> "d3_atomic.smv")
        smv `shouldSatisfy` (not . ("JUSTICE " `isInfixOf`))

    it "gives a state the depth bound left with no edge an unexplored self-loop in the .tla and .smv, and none in the .aut" $
      withSystemTempDirectory "l4-explore-emit" \ dir -> do
        Output code _ _ <- runL4 bin ["explore", brief </> "d3-atomic.l4", "--until", "75600", "--max-depth", "1", "--emit", dir]
        code `shouldBe` ExitFailure 3
        tla <- readFile (dir </> "d3_atomic.tla")
        tla `shouldSatisfy` ("INCOMPLETE: " `isInfixOf`)
        tla `shouldSatisfy` ("lastAct' = \"unexplored\"" `isInfixOf`)
        smv <- readFile (dir </> "d3_atomic.smv")
        smv `shouldSatisfy` ("next(act) = unexplored" `isInfixOf`)
        aut <- readFile (dir </> "d3_atomic.aut")
        aut `shouldSatisfy` (not . ("unexplored" `isInfixOf`))

    it "exits 1 on a --fair that names no act, and on --fair without --emit" $
      withSystemTempDirectory "l4-explore-emit" \ dir -> do
        Output code _ serr <- runL4 bin ["explore", brief </> "d3-atomic.l4", "--until", "75600", "--emit", dir, "--fair", "Bobby"]
        code `shouldBe` ExitFailure 1
        serr `shouldSatisfy` ("--fair Bobby: names no party" `isInfixOf`)
        Output code' _ serr' <- runL4 bin ["explore", brief </> "d3-atomic.l4", "--fair", "Alice"]
        code' `shouldBe` ExitFailure 1
        serr' `shouldSatisfy` ("needs --emit" `isInfixOf`)

  -- smucclaw/l4-ide#1087: a breached position that still has a part waiting.
  describe "a breached position that still has a part waiting (#1087)" $ do
    it "withoutDeclaredInstants takes out a number, a date, and a date with a time of day, with whatever follows them left alone" $ do
      withoutDeclaredInstants (words "BY Tenant BECAUSE \"x\" AT 30 ROR PARTY Alice") `shouldBe`
        words "BY Tenant BECAUSE \"x\" ROR PARTY Alice"
      withoutDeclaredInstants (words "BY Tenant AT 2026-07-01, Wednesday ROR PARTY Alice") `shouldBe`
        words "BY Tenant ROR PARTY Alice"
      withoutDeclaredInstants (words "BY Tenant AT 2026-07-01, Wednesday, 10:30 UTC ROR PARTY Alice") `shouldBe`
        words "BY Tenant ROR PARTY Alice"
      withoutDeclaredInstants (words "BY Tenant AT 2026-07-01, Wednesday, 10:30:15.5 UTC") `shouldBe`
        words "BY Tenant"

    it "sale.l4: after the buyer's breach the state waits on the seller, is not terminal, offers the seller's act and the seller's deadline, and the position `l4 run` reaches by the tick is in the graph" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "sale.l4"]
      code `shouldBe` ExitSuccess
      lastLine sout `shouldSatisfy` ("nothing untried" `isInfixOf`)
      case [ (sid, rid, term) | (sid, rid, term, ["WAITUNTIL OF 3"]) <- statesOf sout ] of
        [(sid, rid, term)] -> do
          term `shouldBe` False
          lookup rid (residualTexts sout) `shouldSatisfy` maybe False ("[still waiting on: Seller MUST deliver WITHIN 2]" `isInfixOf`)
          [ l | (a, _, l) <- edgesOf sout, a == sid ] `shouldBe`
            ["PARTY Seller DOES deliver", "time passes the deadline 5 (WAITUNTIL 6)"]
          let towards = [ b | (a, b, l) <- edgesOf sout, a == sid, "WAITUNTIL 6" `isInfixOf` l ]
              residualOf b = lookup b [ (sid', rid') | (sid', rid', _, _) <- statesOf sout ] >>= \ r -> lookup r (residualTexts sout)
          got <- reachedBy bin (breached </> "sale.l4") "sale" ["(WAITUNTIL 3)", "(WAITUNTIL 6)"]
          map residualOf towards `shouldBe` [Just got]
        other -> expectationFailure ("expected one state first reached by WAITUNTIL OF 3, got " <> show (length other))

    it "sale.l4 with --json: every act names its party, act and modals, a tick lapses every duty it passes (earliest first), and the states that blame someone say whom" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "sale.l4", "--json"]
      code `shouldBe` ExitSuccess
      let key = Key.fromString
          text k o = case KeyMap.lookup (key k) o of Just (String t) -> Just (T.unpack t); _ -> Nothing
          texts k o = case KeyMap.lookup (key k) o of Just (Array xs) -> Just [ T.unpack t | String t <- toList xs ]; _ -> Nothing
          objects k o = case KeyMap.lookup (key k) o of Just (Array xs) -> [ e | Object e <- toList xs ]; _ -> []
          number k o = KeyMap.lookup (key k) o
      case eitherDecodeStrict (TE.encodeUtf8 (T.pack sout)) of
        Right [graph] -> do
          let edges = objects "transitions" graph
              acts = [ e | e <- edges, text "kind" e == Just "act" ]
              ticks = [ e | e <- edges, text "kind" e == Just "tick" ]
              whoseOf e = [ (text "party" w, text "modal" w, number "rank" w) | w <- objects "whose" e ]
          acts `shouldSatisfy` (not . null)
          forM_ acts $ \ e -> do
            text "party" e `shouldSatisfy` (/= Nothing)
            texts "modals" e `shouldBe` Just ["MUST"]
          -- the tick named for the seller's 5 passes the buyer's 2 as well, from the outset
          [ whoseOf e | e <- ticks, number "deadline" e == Just (Number 5), number "from" e == Just (Number 0) ]
            `shouldBe` [[(Just "Buyer", Just "MUST", Just (Number 0)), (Just "Seller", Just "MUST", Just (Number 1))]]
          sort [ texts "breach" s | s <- objects "states" graph, number "breached" s == Just (Bool True) ]
            `shouldBe` [Just ["Buyer"], Just ["Buyer"], Just ["Buyer", "Seller"], Just ["Seller"]]
        other -> expectationFailure ("expected one graph object, got " <> show (fmap length other))

    it "barrier.l4 with --json: before any member has acted, the tick that lapses them names each as `Tenant OF …` and not known" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "barrier.l4", "--json"]
      code `shouldBe` ExitSuccess
      let key = Key.fromString
          text k o = case KeyMap.lookup (key k) o of Just (String t) -> Just (T.unpack t); _ -> Nothing
          objects k o = case KeyMap.lookup (key k) o of Just (Array xs) -> [ e | Object e <- toList xs ]; _ -> []
      case eitherDecodeStrict (TE.encodeUtf8 (T.pack sout)) of
        Right [graph] ->
          [ [ (text "party" w, KeyMap.lookup (key "known") w) | w <- objects "whose" e ]
          | e <- objects "transitions" graph, text "kind" e == Just "tick", KeyMap.lookup (key "from") e == Just (Number 0) ]
            `shouldBe` [[(Just "Tenant OF \8230", Just (Bool False)), (Just "Tenant OF \8230", Just (Bool False))]]
        other -> expectationFailure ("expected one graph object, got " <> show (fmap length other))

    it "group.l4 with --json: a group's own deadline missed breaches with nobody named, and the edges into it are the tick past that deadline, with an empty whose" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "group.l4", "--json"]
      code `shouldBe` ExitSuccess
      let key = Key.fromString
          text k o = case KeyMap.lookup (key k) o of Just (String t) -> Just (T.unpack t); _ -> Nothing
          objects k o = case KeyMap.lookup (key k) o of Just (Array xs) -> [ e | Object e <- toList xs ]; _ -> []
      case eitherDecodeStrict (TE.encodeUtf8 (T.pack sout)) of
        Right [graph] -> do
          let bare = [ s | s <- objects "states" graph, KeyMap.lookup (key "breached") s == Just (Bool True), KeyMap.lookup (key "breach") s == Just (Array mempty) ]
              into = [ e | s <- bare, e <- objects "transitions" graph, text "kind" e /= Just "terminal", KeyMap.lookup (key "to") e == KeyMap.lookup (key "id") s ]
          into `shouldSatisfy` (not . null)
          [ e | e <- into, text "kind" e /= Just "tick" || KeyMap.lookup (key "deadline") e /= Just (Number 5) || KeyMap.lookup (key "whose") e /= Just (Array mempty) ] `shouldBe` []
        other -> expectationFailure ("expected one graph object, got " <> show (fmap length other))

    -- legalese/l4-ide#1311: due on one day, and not one position
    it "group-window.l4: a prohibition that is not over at its group's deadline is told apart from one that is" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "group-window.l4", "--contract", "c", "--always", "never late"]
      code `shouldBe` ExitFailure 4
      sout `shouldSatisfy` ("always `never late`: violated" `isInfixOf`)
      Output _ listed _ <- runL4 bin ["explore", breached </> "group-window.l4", "--contract", "c"]
      length [ () | l <- lines listed, "[not over at the group's deadline: P SHANT x" `isInfixOf` l ] `shouldBe` 1

    -- legalese/l4-ide#1314: a run that this one needs, in a PROVIDED or as what
    -- the next step goes on from, does not move this one's clock
    it "explore-inner-run.l4: the clock is that of the contract asked for, whatever other runs it needs" $ do
      let file = "tests-cli" </> "fixtures" </> "explore-inner-run.l4"
      Output code sout _ <- runL4 bin ["explore", file, "--contract", "guarded", "--always", "never in time"]
      code `shouldBe` ExitFailure 4
      sout `shouldSatisfy` ("always `never in time`: violated" `isInfixOf`)
      Output _ listed _ <- runL4 bin ["lts", file, "--steps"]
      [ l | l <- lines listed, "the clock stands at" `isInfixOf` l ] `shouldBe`
        [ "guarded — after 2 events, the clock stands at 2 (the #TRACE on line 48)"
        , "guarded — after 1 event, the clock stands at 1 (the #TRACE on line 52)"
        , "`goes on` — after 1 event, the clock stands at 1 (the #TRACE on line 55)"
        , "named — after 1 event, the clock stands at 6 (the #TRACE on line 83)"
        , "carried — after 1 event, the clock stands at 3 (the #TRACE on line 86)" ]
      length [ () | l <- lines listed, "Q MUST x — due by 3 (2 from now)" `isInfixOf` l ] `shouldBe` 2
      -- a BREACH of the rule's own, after a record and reached by name, and an
      -- act that holds what another run left at 40, which only the answer's
      -- printing works out (both found by the review of this change)
      [ l | l <- lines listed, "BREACH declared" `isInfixOf` l ] `shouldBe` [ "    at —: BREACH declared by P" ]
      -- the steps of the other run stay in the list, marked
      listed `shouldSatisfy` ("    at 7, in another run: P does y at 7; P MUST — done; on to what follows" `isInfixOf`)

    it "group-ends.l4: the deadline of a group ends its members' duties also where nothing else says so, and the tick past it is explored" $
      forM_ ["ban", "permission", "lost already"] \ contract -> do
        Output code sout _ <- runL4 bin ["explore", breached </> "group-ends.l4", "--contract", contract]
        (contract, code) `shouldBe` (contract, ExitSuccess)
        lastLine sout `shouldSatisfy` ("nothing untried" `isInfixOf`)

    -- legalese/l4-ide#1324: with the ROR held apart, the log the transition's replay writes repeats
    -- what the other alternative did with the history, further on than the point where it parts
    -- from the position's; that is not what the act or the tick caused, so the edges are the
    -- control's, in which the two alternatives are run in step
    it "late-signer.l4: held apart from its other alternative, an ROR gives its edges what it gives them run in step" $ do
      Output code sout _ <- runL4 bin ["explore", heldApart </> "late-signer.l4", "--from-trace", "--max-depth", "1", "--json"]
      -- cut at the depth bound: incomplete, which is exit status 3
      code `shouldBe` ExitFailure 3
      let key = Key.fromString
          text k o = case KeyMap.lookup (key k) o of Just (String t) -> Just (T.unpack t); _ -> Nothing
          objects k o = case KeyMap.lookup (key k) o of Just (Array xs) -> [ e | Object e <- toList xs ]; _ -> []
          edgeKindsOf g = [ (text "kind" e, KeyMap.lookup (key "whose") e) | e <- objects "transitions" g ]
      case eitherDecodeStrict (TE.encodeUtf8 (T.pack sout)) of
        Right [held, inStep] -> do
          edgeKindsOf held `shouldSatisfy` (not . null)
          edgeKindsOf held `shouldBe` edgeKindsOf inStep
          -- an act in time is not owed to anyone's lapse
          [ w | (Just "act", Just w) <- edgeKindsOf held, w /= Array mempty ] `shouldBe` []
        other -> expectationFailure ("expected two graph objects, got " <> show (fmap length other))

    it "sale.l4: the breach with the seller still waiting and the breach with nothing waiting are two states, and the second is terminal" $ do
      Output _ sout _ <- runL4 bin ["explore", breached </> "sale.l4"]
      let blamedBuyer = [ (term, r) | (_, rid, term, _) <- statesOf sout, Just r <- [lookup rid (residualTexts sout)]
                        , "DEONTIC BREACHED" `isPrefixOf` r, "BY Buyer" `isInfixOf` r, not ("BY Seller" `isInfixOf` r) ]
      sort [ term | (term, r) <- blamedBuyer, "still waiting" `isInfixOf` r ] `shouldBe` [False]
      sort [ term | (term, r) <- blamedBuyer, not ("still waiting" `isInfixOf` r) ] `shouldBe` [True]

    it "resell.l4: the issue's contract: the buyer's breach does not lift the seller's prohibition, and resell after it adds the seller's blame" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "resell.l4"]
      -- exit 2 for what it always was: a SHANT with no WITHIN offers no tick, and says so
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("UNTRIED 1: time runs out on resell (no WITHIN" `isInfixOf`)
      lastLine sout `shouldSatisfy` (not . ("(unread)" `isInfixOf`))
      case [ (sid, rid, term) | (sid, rid, term, ["WAITUNTIL OF 3"]) <- statesOf sout ] of
        [(sid, rid, term)] -> do
          term `shouldBe` False
          lookup rid (residualTexts sout) `shouldSatisfy` maybe False ("[still waiting on: Seller SHANT resell]" `isInfixOf`)
          let towards = [ b | (a, b, l) <- edgesOf sout, a == sid, "resell" `isInfixOf` l ]
              residualOf b = lookup b [ (sid', rid') | (sid', rid', _, _) <- statesOf sout ] >>= \ r -> lookup r (residualTexts sout)
          -- the same position the evaluator reaches by the tick and the act, and by the act alone at 3
          later <- reachedBy bin (breached </> "resell.l4") "`the sale`" ["(WAITUNTIL 3)", "PARTY Seller DOES resell AT 3"]
          alone <- reachedBy bin (breached </> "resell.l4") "`the sale`" ["PARTY Seller DOES resell AT 3"]
          map residualOf towards `shouldBe` [Just later]
          alone `shouldBe` later
        other -> expectationFailure ("expected one state first reached by WAITUNTIL OF 3, got " <> show (length other))

    it "continuation.l4: an obligation armed after the breach is named as untried (exit 2), and its state is not called terminal" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "continuation.l4"]
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("UNTRIED 1: (unread) Seller" `isInfixOf`)
      lastLine sout `shouldSatisfy` ("armed after the breach" `isInfixOf`)
      case [ term | (_, rid, term, _) <- statesOf sout, Just r <- [lookup rid (residualTexts sout)], "(unread)" `isInfixOf` r ] of
        [term] -> term `shouldBe` False
        other -> expectationFailure ("expected one state that waits on an unread norm, got " <> show (length other))

    -- legalese/l4-ide#1273: a duty an earlier call left waiting counts from
    -- where that call ended, and not from the start of the trace that goes on
    describe "resumed-late.l4: a contract resumed later than it was left" $ do
      let late = breached </> "resumed-late.l4"
      it "explore counts each duty from where it was left, so it finds the act that can only be done before the day it once took for the deadline" $ do
        for_ ["left", "unread", "beside", "named"] $ \ contract -> do
          Output code sout _ <- runL4 bin ["explore", late, "--contract", contract, "--at", "4", "--always", "never cured"]
          (contract, code) `shouldBe` (contract, ExitFailure 4)
          sout `shouldSatisfy` ("always `never cured`: violated" `isInfixOf`)
        -- and l4 run agrees
        Output _ ran _ <- runL4 bin ["run", late]
        ran `shouldSatisfy` ("COMMIT `cured` IS TRUE" `isInfixOf`)
      it "lts says when each duty is due, one that is past included, and run says no clock for duties that stand at two" $ do
        Output _ listed _ <- runL4 bin ["lts", late]
        [ drop 4 l | l <- lines listed, "    - " `isPrefixOf` l, "due by" `isInfixOf` l, "—" `isInfixOf` l, not ("→" `isInfixOf` l) ] `shouldBe`
          [ "- P MUST x — due by 5 (1 from now)"
          , "- P MUST x — due by 7 (WITHIN 5 OF 2)"
          , "- P MUST x — due by 10 (6 from now; the window opens at 6)"
          , "- P MUST x — due by 5 (1 from now)"
          , "- Q MUST y — due by 13 (9 from now)"
          , "- P MUST x — due by 5 (4 ago)"
          , "- P MUST x — due by 6 (AFTER one OF 1 WITHIN 4)" ]
        -- nothing can happen before the start: the event that shows a miss at 5
        -- comes at 9, when R's day to cure is over too
        [ dropWhile (== ' ') l | l <- lines listed, "the clock reaches" `isInfixOf` l, "by 5" `isInfixOf` l, "9" `isInfixOf` l ] `shouldSatisfy` any ("R is in breach" `isInfixOf`)
        Output _ ran _ <- runL4 bin ["run", late]
        [ dropWhile (== ' ') l | l <- lines ran, "NOTE: the clock stands at" `isInfixOf` l ] `shouldBe` (replicate 4 "NOTE: the clock stands at 2" <> ["NOTE: the clock stands at 1"])

    -- legalese/l4-ide#1260: what an earlier call returned can hold more than it says
    describe "earlier-call.l4: the answer of an earlier call, explored" $ do
      let earlier = breached </> "earlier-call.l4"
          unreadOf sout = [ l | l <- lines sout, "  - (unread)" `isPrefixOf` l ]
      it "a breach with a duty still running is not called finished: the duty is named, the exit is 2, and a property its failure breaks is unknown, not held" $ do
        Output code sout _ <- runL4 bin ["explore", earlier, "--contract", "rest", "--at", "2", "--always", "never flagged"]
        code `shouldBe` ExitFailure 2
        lastLine sout `shouldSatisfy` ("UNTRIED 1: (unread) Q MUST" `isInfixOf`)
        lastLine sout `shouldSatisfy` ("left running by an earlier call" `isInfixOf`)
        sout `shouldSatisfy` ("always `never flagged`: unknown" `isInfixOf`)
        Output _ listed _ <- runL4 bin ["explore", earlier, "--contract", "rest", "--at", "2"]
        [ term | (_, _, term, _) <- statesOf listed ] `shouldBe` [False]
        -- and l4 run does break it, on the first #TRACE in the file
        Output _ ran _ <- runL4 bin ["run", earlier]
        ran `shouldSatisfy` ("COMMIT `flag` IS TRUE" `isInfixOf`)
      it "an open choice with a side lost names what still runs on the lost side, and only that" $ do
        Output code sout _ <- runL4 bin ["explore", earlier, "--contract", "rest of choice", "--at", "5"]
        code `shouldBe` ExitFailure 2
        map (take 19) (unreadOf sout) `shouldBe` ["  - (unread) R MUST"]
      it "a contract that begins in breach beside a duty is not called finished either" $ do
        Output code sout _ <- runL4 bin ["explore", earlier, "--contract", "born in breach", "--at", "0"]
        code `shouldBe` ExitFailure 2
        map (take 14) (unreadOf sout) `shouldBe` ["  - (unread) Q"]
      it "(the control: an earlier call that hides nothing is explored in full, and the property's violation is found)" $ do
        Output code sout _ <- runL4 bin ["explore", earlier, "--contract", "rest, all open", "--at", "1", "--always", "never flagged"]
        code `shouldBe` ExitFailure 4
        lastLine sout `shouldSatisfy` ("nothing untried" `isInfixOf`)
      it "--from-trace: once the duty has been missed or done, nothing is said to be running, and neither event is called passed over" $ do
        Output code sout _ <- runL4 bin ["explore", earlier, "--from-trace"]
        code `shouldBe` ExitSuccess
        unreadOf sout `shouldBe` []
        length [ () | l <- lines sout, "no history event passed over" `isInfixOf` l ] `shouldBe` 2

  -- smucclaw/l4-ide#1081: which instants an act is tried at.
  -- legalese/l4-ide#1225, case 3: two histories that declare different reasons for a breach
  -- on a lost side are two states, each saying the reason a run gives it
  describe "the BECAUSE of a declared breach on a lost side (#1225, case 3)" $ do
    forM_ [("which-reason.l4", "which reason"), ("which-reason-name.l4", "by name")] \ (file, contract) ->
      it (file <> ": each order of carol's two acts is a state of its own, and says what l4 run says") $ do
        Output code sout _ <- runL4 bin ["explore", breached </> file, "--contract", contract]
        -- the sites of which-reason-name.l4 write names for their reasons, which may hold one text
        code `shouldSatisfy` (`elem` [ExitSuccess, ExitFailure 2])
        forM_ [ ["PARTY carol DOES stop AT 0", "PARTY carol DOES go AT 1", "PARTY gus DOES go AT 1"]
              , ["PARTY carol DOES go AT 0", "PARTY carol DOES stop AT 1", "PARTY gus DOES go AT 1"] ] \ history -> do
          run <- reachedBy bin (breached </> file) ("`" <> contract <> "`") history
          case [ r | (_, rid, _, path) <- statesOf sout, path == history, Just r <- [lookup rid (residualTexts sout)] ] of
            [r] -> r `shouldBe` run
            other -> expectationFailure ("expected one state first reached by " <> show history <> ", got " <> show (length other))

    it "which-reason-computed.l4: a reason that is worked out is not kept, and the graph says so (exit 2)" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "which-reason-computed.l4", "--contract", "which reason"]
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("the BECAUSE of a declared breach on a lost side" `isInfixOf`)

    -- legalese/l4-ide#1377: a failure of a side that was lost is in the key by where it was
    -- written, and by the obligation whose step reached it, so two histories that lost
    -- different sides are two states, whatever the failures print
    let historiesOfFour =
          [ ["PARTY carol DOES go AT 0", "PARTY dave DOES stop AT 1", "PARTY carol DOES halt AT 1", "PARTY gus DOES go AT 1"]
          , ["PARTY carol DOES halt AT 0", "PARTY carol DOES go AT 1", "PARTY dave DOES stop AT 1", "PARTY gus DOES go AT 1"] ]
    -- one act, `go`, reveals the failure on either side, so `stopA` then `go` and `stopB` then `go` end at
    -- one state unless the key holds which side lost: these are the first paths of the two states that
    -- `l4 run` tells apart (the second was reached by the first on `unstable`)
    let historiesOfEither =
          [ ["PARTY carol DOES stopA AT 0", "PARTY dave DOES quit AT 1", "PARTY carol DOES stopB AT 1"]
          , ["PARTY carol DOES stopB AT 0", "PARTY carol DOES stopA AT 1", "PARTY dave DOES quit AT 1"] ]
        historiesOfEitherBan =
          [ ["PARTY carol DOES stopA AT 0", "PARTY dave DOES quit AT 1", "PARTY carol DOES go AT 1"]
          , ["PARTY carol DOES stopB AT 0", "PARTY carol DOES go AT 1", "PARTY dave DOES quit AT 1"] ]
    -- the note on sites that print alike (#1407) stays beside the key (legalese/l4-ide#1457), so a contract of that
    -- kind exits 2, and what the key says for each history is still checked against `l4 run`
    let printAlike = "lost-side failures whose BREACH sites print alike"
    forM_ [ ("lost-alike-order.l4", "four", "177 states, 689 transitions", historiesOfFour, True)
          , ("lost-twice.l4", "four", "177 states, 689 transitions", historiesOfFour, True)
          , ("lost-where.l4", "four", "177 states, 689 transitions", historiesOfFour, True)
          , ("lost-passed.l4", "four", "177 states, 689 transitions", historiesOfFour, True)
          , ("lost-fold.l4", "four", "177 states, 689 transitions", historiesOfFour, True)
          , ("lost-either.l4", "either", "59 states, 232 transitions", historiesOfEither, True)
          , ("lost-nested.l4", "nested", "59 states, 232 transitions", historiesOfEither, True)
          , ("lost-either-ban.l4", "either ban", "90 states, 289 transitions", historiesOfEitherBan, False)
          , ("lost-shant.l4", "bans", "212 states, 758 transitions"
            , [ ["PARTY dave DOES stop AT 0", "PARTY carol DOES halt AT 0", "PARTY carol DOES go AT 1", "PARTY gus DOES go AT 1"]
              , ["PARTY carol DOES go AT 0", "PARTY dave DOES stop AT 1", "PARTY carol DOES halt AT 1", "PARTY gus DOES go AT 1"] ], False)
          ] \ (file, contract, size, histories, noted) ->
      it (file <> ": the failures of two sides that print alike are two states (" <> size <> "), and each history's state says what l4 run says" <> (if noted then ", and the graph says that sites print alike (exit 2)" else " (nothing untried)")) $ do
        Output code sout _ <- runL4 bin ["explore", breached </> file, "--contract", contract]
        if noted
          then do
            code `shouldBe` ExitFailure 2
            lastLine sout `shouldSatisfy` (printAlike `isInfixOf`)
          else do
            code `shouldBe` ExitSuccess
            lastLine sout `shouldSatisfy` ("nothing untried" `isInfixOf`)
        sout `shouldSatisfy` ((contract <> ", explored from its outset at 0: " <> size) `isInfixOf`)
        forM_ histories \ history -> do
          run <- reachedBy bin (breached </> file) ("`" <> contract <> "`") history
          case [ r | (_, rid, _, path) <- statesOf sout, path == history, Just r <- [lookup rid (residualTexts sout)] ] of
            [r] -> r `shouldBe` run
            other -> expectationFailure ("expected one state first reached by " <> show history <> ", got " <> show (length other))

    forM_ [ ("lost-alike.l4", "nested", "115 states, 397 transitions", True)
          , ("lost-named.l4", "nested", "124 states, 424 transitions", True)
          , ("lost-distinct.l4", "distinct", "45 states, 141 transitions", False)
          , ("which-reason-name.l4", "by name", "45 states, 141 transitions", True) ] \ (file, contract, size, noted) ->
      it (file <> ": the graph has " <> size <> (if noted then ", and the note on sites that print alike (exit 2)" else " and nothing untried, with no note on sites that print alike")) $ do
        Output code sout _ <- runL4 bin ["explore", breached </> file, "--contract", contract]
        sout `shouldSatisfy` ((contract <> ", explored from its outset at 0: " <> size) `isInfixOf`)
        if noted
          then do
            code `shouldBe` ExitFailure 2
            lastLine sout `shouldSatisfy` (printAlike `isInfixOf`)
          else do
            code `shouldBe` ExitSuccess
            lastLine sout `shouldSatisfy` ("nothing untried" `isInfixOf`)
            sout `shouldNotSatisfy` ("print alike" `isInfixOf`)

    -- legalese/l4-ide#1457: two shapes that the key does not tell apart and that the note names; the other two
    -- shapes of that issue are exit 0, and are said so on the page
    forM_ [("pending-connective.l4", "pend"), ("barrier-breach.l4", "two")] \ (file, contract) ->
      it (file <> ": a shape the key does not tell apart (legalese/l4-ide#1457) is named by the note on sites that print alike (exit 2)") $ do
        Output code sout _ <- runL4 bin ["explore", breached </> file, "--contract", contract]
        code `shouldBe` ExitFailure 2
        lastLine sout `shouldSatisfy` (printAlike `isInfixOf`)

    it "lost-inline.l4: the sites of a contract written inline in the #TRACE are counted (exit 2), and its graph is 177 states" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "lost-inline.l4"]
      code `shouldBe` ExitFailure 2
      sout `shouldSatisfy` ("177 states, 689 transitions" `isInfixOf`)
      sout `shouldSatisfy` (printAlike `isInfixOf`)

    it "lost-every.l4: one BREACH under EVERY ... UPON EACH, declared for each member, is as many failures as members (82 states)" $ do
      Output _ sout _ <- runL4 bin ["explore", breached </> "lost-every.l4", "--contract", "two"]
      sout `shouldSatisfy` ("two, explored from its outset at 0: 82 states, 271 transitions" `isInfixOf`)
      sout `shouldNotSatisfy` ("print alike" `isInfixOf`)

    it "lost-field-literal.l4: an act with a field that violates a prohibition is keyed by the values the machine had forced, and nothing is said (legalese/l4-ide#1436)" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "lost-field-literal.l4", "--contract", "two sides"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("two sides, explored from its outset at 0: 15 states, 33 transitions" `isInfixOf`)
      lastLine sout `shouldSatisfy` ("nothing untried" `isInfixOf`)

    it "lost-field-shared.l4: an act that is too large to write by its values (a value that shares itself) is written as the #TRACE wrote it, and nothing is said (legalese/l4-ide#1528)" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "lost-field-shared.l4", "--from-trace"]
      code `shouldBe` ExitSuccess
      lastLine sout `shouldSatisfy` ("nothing untried" `isInfixOf`)

    it "lost-field-two-acts.l4: two acts of one party at one instant, one too large to write by its values, are held in the order they came, and nothing is said (legalese/l4-ide#1528)" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "lost-field-two-acts.l4", "--from-trace"]
      code `shouldBe` ExitSuccess
      lastLine sout `shouldSatisfy` ("nothing untried" `isInfixOf`)

    it "lost-bare-act.l4: acts that no rule reads, which differ in a field, are told apart (legalese/l4-ide#1528)" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "lost-bare-act.l4", "--contract", "bare"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("bare, explored from its outset at 0: 136 states, 580 transitions" `isInfixOf`)
      lastLine sout `shouldSatisfy` ("nothing untried" `isInfixOf`)

    -- legalese/l4-ide#1436: acts that have a field (`pay five`, `pay seven`) on the two sides of an ROR. The key line held
    -- the act as it printed, with a heap address for a field, and left it out; it holds the values where the machine had
    -- forced them (comparing the act with the pattern does), and each side by where its operand is written, so the histories
    -- that lost different sides are two states and each says what `l4 run` says. The first paths of the states that a key
    -- without the side joined to another (160, 178 and 195 states before; the first lines of `historiesOfField`)
    let historiesOfField =
          [ ["PARTY carol DOES pay OF 7 AT 0", "PARTY carol DOES pay OF 5 AT 1", "PARTY dave DOES stop AT 1", "PARTY gus DOES stop AT 1"]
          , ["PARTY carol DOES pay OF 7 AT 0", "PARTY gus DOES stop AT 0", "PARTY carol DOES pay OF 5 AT 1", "PARTY dave DOES stop AT 1"] ]
    forM_ [ ("lost-twice-field.l4", "177 states, 689 transitions", historiesOfField, True)
          , ("lost-where-field.l4", "177 states, 689 transitions", historiesOfField, True)
          , ("lost-passed-field.l4", "177 states, 689 transitions", historiesOfField, True)
          , ("lost-fold-field.l4", "177 states, 689 transitions", historiesOfField, True)
          , ("lost-must-hence-field.l4", "195 states, 707 transitions", historiesOfField, True)
          , ("lost-must-lest-field.l4", "21 states, 73 transitions", [], True)
          , ("lost-shant-field.l4", "212 states, 758 transitions"
            , [ ["PARTY dave DOES stop AT 0", "PARTY carol DOES pay OF 7 AT 0", "PARTY carol DOES pay OF 5 AT 1", "PARTY gus DOES stop AT 1"]
              , ["PARTY dave DOES stop AT 0", "PARTY carol DOES pay OF 7 AT 0", "PARTY carol DOES pay OF 5 AT 10", "PARTY gus DOES stop AT 10"] ], False)
          ] \ (file, size, histories, noted) ->
      it (file <> ": acts with a field on the two sides: " <> size <> ", each history's state says what l4 run says" <> (if noted then ", and the note on sites that print alike (exit 2)" else " (nothing untried)")) $ do
        Output code sout _ <- runL4 bin ["explore", breached </> file, "--contract", "four"]
        sout `shouldSatisfy` (("four, explored from its outset at 0: " <> size) `isInfixOf`)
        if noted
          then do
            code `shouldBe` ExitFailure 2
            lastLine sout `shouldSatisfy` (printAlike `isInfixOf`)
          else do
            code `shouldBe` ExitSuccess
            lastLine sout `shouldSatisfy` ("nothing untried" `isInfixOf`)
        forM_ histories \ history -> do
          run <- reachedBy bin (breached </> file) "`four`" history
          case [ r | (_, rid, _, path) <- statesOf sout, path == history, Just r <- [lookup rid (residualTexts sout)] ] of
            [r] -> r `shouldBe` run
            other -> expectationFailure ("expected one state first reached by " <> show history <> ", got " <> show (length other))

    it "which-reason-party.l4: the note does not depend on the words in a party's name" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "which-reason-party.l4", "--contract", "which reason"]
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("the BECAUSE of a declared breach on a lost side" `isInfixOf`)

    it "which-reason-unrelated.l4: a BECAUSE that is worked out elsewhere in the file is no reason to say anything" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "which-reason-unrelated.l4", "--contract", "which reason"]
      code `shouldBe` ExitSuccess
      lastLine sout `shouldSatisfy` ("nothing untried" `isInfixOf`)

    it "which-reason.l4: a reason written out is kept, and nothing is untried" $ do
      Output code sout _ <- runL4 bin ["explore", breached </> "which-reason.l4", "--contract", "which reason"]
      code `shouldBe` ExitSuccess
      lastLine sout `shouldSatisfy` ("nothing untried" `isInfixOf`)

  describe "the instants an act is tried at (#1081)" $ do
    it "clocks.l4: the position in which both deadlines fall together is in the graph, nothing is untried, and l4 run reaches the same position by the printed path" $
      withSystemTempDirectory "l4-explore-instants" \ dir -> do
        Output code sout _ <- runL4 bin ["explore", instants </> "clocks.l4"]
        code `shouldBe` ExitSuccess
        lastLine sout `shouldSatisfy` ("frontier exhausted; nothing refused; nothing untried" `isInfixOf`)
        case statePath ["MUST b WITHIN 5 HENCE", "MUST c WITHIN 5 HENCE"] sout of
          Nothing -> expectationFailure ("no state holds both deadlines at 5 days out:\n" <> sout)
          Just (events, residual) -> do
            original <- readFile (instants </> "clocks.l4")
            let own = takeWhile (not . ("#TRACE" `isPrefixOf`)) (lines original)
            writeFile (dir </> "clocks.l4") (unlines (own <> ["#TRACE clocks AT 0 WITH"] <> map ("  " <>) events))
            Output rcode rout _ <- runL4 bin ["run", dir </> "clocks.l4"]
            rcode `shouldBe` ExitSuccess
            let got = unwords (words (unlines (withoutClockLines (takeWhile (not . null) (drop 1 (dropWhile (/= "Result:") (lines rout)))))))
            got `shouldBe` residual

    it "clocks.l4 has no fractional instant, on a grid of 1 either, and says how many instants it tried" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "clocks.l4"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` (not . hasFraction)
      lastLine sout `shouldSatisfy` ("instants: " `isInfixOf`)
      Output gcode gout _ <- runL4 bin ["explore", instants </> "clocks.l4", "--grid", "1"]
      gcode `shouldBe` ExitSuccess
      gout `shouldSatisfy` (not . hasFraction)
      statePath ["MUST b WITHIN 5 HENCE", "MUST c WITHIN 5 HENCE"] gout `shouldSatisfy` (/= Nothing)

    it "window.l4: --grid 1 tries ship inside the window that opens at 3 and reaches FULFILLED" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "window.l4", "--grid", "1"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("PARTY Ben DOES ship" `isInfixOf`)
      lastLine sout `shouldSatisfy` ("nothing untried" `isInfixOf`)

    it "open.l4: --grid 1 with no deadline and no --until says it stopped, and exits 2; with --until 10 it reaches FULFILLED, and the only thing untried is what was untried before" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "open.l4", "--grid", "1"]
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("no deadline and no --until" `isInfixOf`)
      lastLine sout `shouldSatisfy` (not . ("nothing untried" `isInfixOf`))
      Output code' sout' _ <- runL4 bin ["explore", instants </> "open.l4", "--grid", "1", "--until", "10"]
      sout' `shouldSatisfy` ("PARTY Ben DOES ship" `isInfixOf`)
      -- a MAY with no WITHIN has no deadline to tick past, which the explorer has always listed as untried
      code' `shouldBe` ExitFailure 2
      lastLine sout' `shouldSatisfy` ("UNTRIED 1: time runs out on ship (no WITHIN" `isInfixOf`)

    it "half.l4: a deadline that is not a whole number leaves instants untried, says so, and exits 2" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "half.l4"]
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("not a whole number" `isInfixOf`)
      -- what is tried by default and under --grid, not "only whole instants"
      lastLine sout `shouldSatisfy` ("by default only whole instants, and the clock where it stands, are tried; --grid N tries the multiples of N" `isInfixOf`)
      lastLine sout `shouldSatisfy` (not . ("and only whole instants are tried" `isInfixOf`))
      lastLine sout `shouldSatisfy` (not . ("nothing untried" `isInfixOf`))

    it "--max-instants 2 cuts a grid of 1 on clocks.l4, says how, and exits 2" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "clocks.l4", "--grid", "1", "--max-instants", "2"]
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("instant cap of 2" `isInfixOf`)

    it "--grid 2 on deadlines at 3 and 7 says they are off the grid, and exits 2" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "clocks.l4", "--grid", "2"]
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("off the grid of 2" `isInfixOf`)

    it "flip3.l4: the state where Q's deadline passed alone (an anchored deadline) is reachable, and the explorer finds it" $ do
      Output _ sout _ <- runL4 bin ["explore", instants </> "flip3.l4", "--reachable", "Q missed first"]
      sout `shouldSatisfy` ("reachable `Q missed first`: holds" `isInfixOf`)

    it "room.l4: a tie that needs a chain of acts is named and not searched by default (exit 2), and --chains searches it" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "room.l4"]
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("ties through chains of acts, for " `isInfixOf`)
      lastLine sout `shouldSatisfy` ("--chains tries them" `isInfixOf`)
      -- and what --chains does not reach, with the way that does
      lastLine sout `shouldSatisfy` ("--grid 1 tries every whole instant up to a deadline or --until" `isInfixOf`)
      lastLine sout `shouldSatisfy` (not . ("nothing untried" `isInfixOf`))
      Output ccode csout _ <- runL4 bin ["explore", instants </> "room.l4", "--chains"]
      -- exit 2 still: the norms armed after a breach (#1087) are named and cannot be read; the chain is not
      ccode `shouldBe` ExitFailure 2
      lastLine csout `shouldSatisfy` ("(unread)" `isInfixOf`)
      lastLine csout `shouldSatisfy` (not . ("ties through chains" `isInfixOf`))
      -- the chain made the graph larger, not smaller
      let states l = read (takeWhile (/= ' ') (drop (length ("Coverage: " :: String)) l)) :: Int
      states (lastLine csout) `shouldSatisfy` (> states (lastLine sout))

    it "lapse-fixed.l4: a lapse of a deadline that no act started is tied with the acts of its state, and the position it reaches is in the graph" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "lapse-fixed.l4"]
      -- exit 2 for the norms armed after a breach (#1087), which are named and cannot be read; not for a tie
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("(unread)" `isInfixOf`)
      lastLine sout `shouldSatisfy` (not . ("ties through chains" `isInfixOf`))
      got <- reachedBy bin (instants </> "lapse-fixed.l4") "lapsef" ["PARTY P DOES a AT 5", "(WAITUNTIL 7)"]
      unwords (words (filter (/= '\r') sout)) `shouldSatisfy` (got `isInfixOf`)

    it "cap-re.l4: a cut that only a second visit to a state makes is named (exit 2), and is not made with room for one more instant" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "cap-re.l4", "--max-instants", "3"]
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("past the instant cap" `isInfixOf`)
      -- with room for one more instant the cap names nothing (exit 2 stays, for the norms armed after a breach)
      Output _ wout _ <- runL4 bin ["explore", instants </> "cap-re.l4", "--max-instants", "4"]
      lastLine wout `shouldSatisfy` (not . ("past the instant cap" `isInfixOf`))

    it "own-lapse.l4: the act whose own lapse arms a cure is tied with it in the chain note, a loud false alarm that --chains clears (exit 2, then exit 0)" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "own-lapse.l4"]
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("ties through chains of acts, for PARTY T DOES t" `isInfixOf`)
      Output ccode csout _ <- runL4 bin ["explore", instants </> "own-lapse.l4", "--chains"]
      ccode `shouldBe` ExitSuccess
      lastLine csout `shouldSatisfy` ("nothing untried" `isInfixOf`)

    it "succ4.l4: a chain tie with the cure of an act's own lapse, which the act's continuation re-arms, is named by default (exit 2) and --chains reaches it" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "succ4.l4"]
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("ties through chains of acts, for PARTY T DOES t" `isInfixOf`)
      Output ccode csout _ <- runL4 bin ["explore", instants </> "succ4.l4", "--chains"]
      -- exit 2 for the cure armed behind a breach (#1087), named and not readable: not for a chain
      ccode `shouldBe` ExitFailure 2
      lastLine csout `shouldSatisfy` ("(unread)" `isInfixOf`)
      lastLine csout `shouldSatisfy` (not . ("ties through chains" `isInfixOf`))
      let tAtTwo = [ l | l <- lines (filter (/= '\r') csout), "PARTY T DOES t AT 2" `isInfixOf` l ]
      tAtTwo `shouldSatisfy` (not . null)

    it "cap-shift.l4: a state reached again at a LATER window says the shortfall of the larger visit, whichever came first" $ do
      let need k = do
            Output code sout _ <- runL4 bin ["explore", instants </> "cap-shift.l4", "--max-instants", show (k :: Int)]
            pure (code, lastLine sout)
      (c2, l2) <- need 2
      c2 `shouldBe` ExitFailure 2
      l2 `shouldSatisfy` ("PARTY B DOES b at the instants past the instant cap (it needs 3 more instants than the instant cap of 2 allows" `isInfixOf`)
      (c3, l3) <- need 3
      c3 `shouldBe` ExitFailure 2
      l3 `shouldSatisfy` ("it needs 2 more instants than the instant cap of 3 allows" `isInfixOf`)
      (c5, l5) <- need 5
      -- exit 2 for what is armed behind a breach (#1087), and no cap note any more
      c5 `shouldBe` ExitFailure 2
      l5 `shouldSatisfy` ("(unread)" `isInfixOf`)
      l5 `shouldSatisfy` (not . ("instant cap" `isInfixOf`))

    it "frac-re.l4: a state reached again names its fraction once, not once for each fraction its visits find" $ do
      Output _ sout _ <- runL4 bin ["explore", instants </> "frac-re.l4"]
      let occurrences needle hay = length [ () | i <- [0 .. length hay - length needle], needle `isPrefixOf` drop i hay ]
      occurrences "PARTY B DOES b at instants that are not whole numbers" (lastLine sout) `shouldBe` 1

    it "succ2.l4: an act that re-arms its own lapse is tried at the tie with the cure the lapse arms: t at 3 is in the graph" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "succ2.l4"]
      -- exit 2 for the cure armed behind a breach (#1087), named and not readable; not for a missing tie
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("(unread)" `isInfixOf`)
      lastLine sout `shouldSatisfy` (not . ("ties through chains" `isInfixOf`))
      let tAtThree = [ l | l <- lines (filter (/= '\r') sout), "PARTY T DOES t AT 3" `isInfixOf` l ]
      tAtThree `shouldSatisfy` (not . null)

    it "hidden.l4: two reasons under one label in one state are both named" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "hidden.l4"]
      code `shouldBe` ExitFailure 2
      let occurrences needle hay = length [ () | i <- [0 .. length hay - length needle], needle `isPrefixOf` drop i hay ]
      occurrences "no WITHIN: the obligation has no deadline to tick past" (lastLine sout) `shouldBe` 1
      occurrences "the BEFORE date was never evaluated" (lastLine sout) `shouldBe` 1

    it "cap-re.l4 --max-instants 2: a state reached again at an earlier clock says the shortfall it has there, the larger" $ do
      Output _ sout _ <- runL4 bin ["explore", instants </> "cap-re.l4", "--max-instants", "2"]
      lastLine sout `shouldSatisfy` ("PARTY B DOES b at the instants past the instant cap" `isInfixOf`)
      lastLine sout `shouldSatisfy` ("it needs 2 more instants than the instant cap of 2 allows" `isInfixOf`)

    it "fx-fork.l4, fx-barrier.l4: a lapse of a deadline fixed at the outset, inside an EVERY, ties the act of its state with the cure: pia's act at 5 is in the graph" $
      forM_ ["fx-fork.l4", "fx-barrier.l4"] \ f -> do
        Output code sout _ <- runL4 bin ["explore", instants </> f]
        -- exit 2 for the refund armed after a breach (#1087), named and not readable; not for a missing tie
        code `shouldBe` ExitFailure 2
        lastLine sout `shouldSatisfy` ("(unread)" `isInfixOf`)
        lastLine sout `shouldSatisfy` (not . ("ties through chains" `isInfixOf`))
        let piaAtFive = [ l | l <- lines (filter (/= '\r') sout), "pia" `isInfixOf` l || "Pia" `isInfixOf` l, " AT 5" `isSuffixOf` l ]
        piaAtFive `shouldSatisfy` (not . null)

    it "merged.l4 --chains --max-states 20: the states the bound keeps out are counted as states, no more than the graph has past the bound" $ do
      Output _ full _ <- runL4 bin ["explore", instants </> "merged.l4", "--chains"]
      Output code cut _ <- runL4 bin ["explore", instants </> "merged.l4", "--chains", "--max-states", "20"]
      -- the state bound is named whatever the exit status (2 outranks 3 when something is also untried)
      code `shouldSatisfy` (/= ExitSuccess)
      lastLine cut `shouldSatisfy` ("frontier NOT exhausted" `isInfixOf`)
      let states l = read (takeWhile (/= ' ') (drop (length ("Coverage: " :: String)) l)) :: Int
          notAdded l = case words (snd (breakOn "frontier NOT exhausted:" l)) of
            (_ : _ : _ : n : _) -> read n :: Int
            _                   -> -1
          breakOn needle hay = case [ i | i <- [0 .. length hay - length needle], needle `isPrefixOf` drop i hay ] of
            (i : _) -> splitAt i hay
            []      -> (hay, "")
      notAdded (lastLine cut) `shouldSatisfy` (<= states (lastLine full) - 20)
      notAdded (lastLine cut) `shouldSatisfy` (> 0)

    it "clocks.l4: no chain, so nothing is said about chains" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "clocks.l4"]
      code `shouldBe` ExitSuccess
      lastLine sout `shouldSatisfy` (not . ("chains" `isInfixOf`))

    it "lapse.l4: a deadline started by a lapse is named by default (exit 2), and --chains holds the positions the evaluator reaches by it" $ do
      Output code sout _ <- runL4 bin ["explore", instants </> "lapse.l4"]
      code `shouldBe` ExitFailure 2
      lastLine sout `shouldSatisfy` ("ties through chains of acts, for PARTY P DOES a" `isInfixOf`)
      Output ccode csout _ <- runL4 bin ["explore", instants </> "lapse.l4", "--chains"]
      -- exit 2 still, for the norms armed after a breach (#1087), which are named and cannot be read; the chain is not
      ccode `shouldBe` ExitFailure 2
      lastLine csout `shouldSatisfy` ("(unread)" `isInfixOf`)
      lastLine csout `shouldSatisfy` (not . ("ties through chains" `isInfixOf`))
      forM_ [ ["PARTY P DOES a AT 2", "(WAITUNTIL 6)"], ["PARTY P DOES a AT 3", "(WAITUNTIL 7)"] ] \ events -> do
        got <- reachedBy bin (instants </> "lapse.l4") "lapse" events
        unwords (words (filter (/= '\r') csout)) `shouldSatisfy` (got `isInfixOf`)

    it "merged.l4: a state reached again at an earlier clock is explored again, so the positions the evaluator reaches by 4 and 5 events are in the graph" $
      forM_ [[], ["--chains"]] \ flags -> do
        Output _ sout _ <- runL4 bin (["explore", instants </> "merged.l4"] <> flags)
        forM_ [ [ "PARTY T DOES t AT 0", "PARTY T DOES confirm AT 0", "PARTY Q DOES q AT 0", "PARTY B DOES b AT 0" ]
              , [ "PARTY T DOES t AT 0", "PARTY T DOES confirm AT 0", "PARTY Q DOES q AT 0", "PARTY B DOES b AT 0", "(WAITUNTIL 3)" ]
              , [ "PARTY T DOES t AT 0", "PARTY T DOES confirm AT 0", "PARTY Q DOES q AT 0", "PARTY B DOES b AT 3", "(WAITUNTIL 7)" ] ] \ events -> do
          got <- reachedBy bin (instants </> "merged.l4") "m" events
          unwords (words (filter (/= '\r') sout)) `shouldSatisfy` (got `isInfixOf`)

    it "l4 lts on adjacent.l4: the tick past the deadline at 3 is the clock reaching 4, not 3.5, and does not reach the deadline at 4" $ do
      Output code sout _ <- runL4 bin ["lts", instants </> "adjacent.l4", "--contract", "adjacent"]
      code `shouldBe` ExitSuccess
      let ls = map (filter (/= '\r')) (lines sout)
      ls `shouldSatisfy` any ("nothing happens by 3 (the clock reaches 4) \8594 P is in breach" `isInfixOf`)
      ls `shouldSatisfy` all (not . ("3.5" `isInfixOf`))

  -- the explorer's X2: the clock an exploration starts at
  describe "the clock an exploration starts at (X2)" $ do
    it "negstart.l4: a start of -5 is the clock, so an act at -5 is in time and the tick past the deadline is at -1" $ do
      Output code sout _ <- runL4 bin ["explore", startFixtures </> "negstart.l4"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("explored from its outset at -5" `isInfixOf`)
      sout `shouldSatisfy` ("PARTY P DOES a AT -5" `isInfixOf`)
      sout `shouldSatisfy` (not . ("AT 0" `isInfixOf`))
      sout `shouldSatisfy` ("WAITUNTIL OF -1" `isInfixOf`)

    it "nonliteral.l4: a start that is not a literal is read: AT (10 + 5) is 15, and the tick is at 19" $ do
      Output code sout _ <- runL4 bin ["explore", startFixtures </> "nonliteral.l4"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("PARTY P DOES a AT 15" `isInfixOf`)
      sout `shouldSatisfy` (not . ("AT 0" `isInfixOf`))
      sout `shouldSatisfy` ("WAITUNTIL OF 19" `isInfixOf`)

    it "unreadable.l4: a start that has no value is refused (exit 1), not taken for 0" $ do
      Output code sout serr <- runL4 bin ["explore", startFixtures </> "unreadable.l4"]
      code `shouldBe` ExitFailure 1
      (sout <> serr) `shouldSatisfy` ("is neither a number nor a date the explorer can read" `isInfixOf`)

    it "frac-neg.l4: below 0 a state reached again still names its fraction once, whatever its sign" $ do
      Output code sout _ <- runL4 bin ["explore", startFixtures </> "frac-neg.l4"]
      code `shouldBe` ExitFailure 2
      let occurrences needle hay = length [ () | i <- [0 .. length hay - length needle], needle `isPrefixOf` drop i hay ]
      occurrences "PARTY B DOES b at instants that are not whole numbers" (lastLine sout) `shouldBe` 1

  -- smucclaw/l4-ide#1106: `l4 lts --contract` looked only at the top level
  describe "a rule under a § heading (#1106)" $ do
    it "sectioned.l4: l4 lts --contract finds the rule, as l4 explore --contract does" $ do
      Output code sout serr <- runL4 bin ["lts", sections </> "sectioned.l4", "--contract", "pay on time"]
      code `shouldBe` ExitSuccess
      serr `shouldNotSatisfy` ("no top-level rule" `isInfixOf`)
      sout `shouldSatisfy` ("`pay on time` \8212 before anything has happened" `isInfixOf`)
      sout `shouldSatisfy` ("Next deadline: 10 (Alice: pay)" `isInfixOf`)
      Output ecode esout _ <- runL4 bin ["explore", sections </> "sectioned.l4", "--contract", "pay on time"]
      ecode `shouldBe` ExitSuccess
      esout `shouldSatisfy` ("3 states, 4 transitions" `isInfixOf`)

    -- ruled by Meng 2026-11-29 (card S2, Explore Deadline Rulings): a bare name that two sections
    -- define is refused, as the language refuses a mention of it outside both,
    -- and a top-level rule is taken over a section's of its own type. What else
    -- the lookup does is decided by Claude 2026-11-30, pending Meng's review,
    -- and was checked shape by shape against the language (a `#TRACE `the
    -- duty` AT 0 WITH` before the first section); each fixture's header says
    -- what the language does with it, and which of the two a test pins. Every
    -- pick is asserted by the deadline of the rule taken, which differs
    -- between the rules of a file, so a swapped pick fails.
    let refusalOf fixture = do
          Output code sout serr <- runL4 bin ["lts", sections </> fixture, "--contract", "the duty"]
          Output ecode esout eserr <- runL4 bin ["explore", sections </> fixture, "--contract", "the duty"]
          (code, ecode) `shouldBe` (ExitFailure 1, ExitFailure 1)
          -- nothing listed, nothing explored
          (sout, esout) `shouldBe` ("", "")
          -- both commands say the same thing, whatever the line ends are
          filter (/= '\r') serr `shouldBe` filter (/= '\r') eserr
          pure (filter (/= '\r') serr)
        opening = "--contract: `the duty` names more than one rule that takes no inputs, so I cannot tell which you mean:\n"
        pickHint sample = "To pick one, put a #TRACE with its qualified name before the first section heading (for example #TRACE " <> sample <> " AT 0 WITH) and run the command without --contract, or give one of the rules another name.\n"
        renameHint = "To be sure of picking one, give one of the rules another name.\n"
        topNotes ls = "The rules at lines " <> ls <> " have no qualified name: to be sure of picking one of them, give it another name.\n"
        topNote n = "The rule at line " <> n <> " has no qualified name: to be sure of picking it, give it another name.\n"
        refusedAs fixture candidates hint = do
          serr <- refusalOf fixture
          filter (/= '\r') serr `shouldBe` opening <> concatMap (\ c -> "  " <> c <> "\n") candidates <> hint
        -- `l4 lts FILE` lists the #TRACE the refusal suggested, and its owed
        -- act, in one block: the heading and the first line under it together.
        -- The fixtures carry that #TRACE where the refusal says to put it,
        -- before the first section heading.
        hintWorks fixture heading owed = do
          Output code sout _ <- runL4 bin ["lts", sections </> fixture]
          code `shouldBe` ExitSuccess
          filter (/= '\r') sout `shouldSatisfy` ((heading <> "\n  Standing: in progress.\n\n  Owed now:\n    - " <> owed) `isInfixOf`)
        pickedWith fixture d = forM_ ["lts", "explore"] \ cmd -> do
          Output code sout serr <- runL4 bin [cmd, sections </> fixture, "--contract", "the duty"]
          code `shouldBe` ExitSuccess
          serr `shouldNotSatisfy` ("--contract" `isInfixOf`)
          sout `shouldSatisfy` if cmd == "lts"
            then (("due by " <> show d <> " (" <> show d <> " from now)") `isInfixOf`)
            else (("time passes the deadline " <> show d <> " (WAITUNTIL " <> show (d + 1 :: Int) <> ")") `isInfixOf`)

    it "two-sections.l4: two rules called `the duty` are refused by both commands, each candidate listed by its qualified name and line, with the way to pick one" $
      refusedAs "two-sections.l4" ["First.`the duty` (line 17)", "Second.`the duty` (line 23)"] (pickHint "First.`the duty`")

    it "two-sections.l4: the refusal's way works, a #TRACE with the qualified name before the first section lists, and explores, the rule it names" $ do
      hintWorks "two-sections.l4" "Second.`the duty` \8212 before anything has happened, the clock stands at 0 (the #TRACE on line 11)" "Alice MUST ship \8212 due by 20 (20 from now)"
      hintWorks "two-sections.l4" "First.`the duty` \8212 before anything has happened, the clock stands at 0 (the #TRACE on line 12)" "Alice MUST pay \8212 due by 10 (10 from now)"
      Output ecode esout _ <- runL4 bin ["explore", sections </> "two-sections.l4"]
      ecode `shouldBe` ExitSuccess
      let fromMarker marker out = case [ t | t <- tails out, marker `isPrefixOf` t ] of { (t : _) -> t; [] -> "" }
          firstDeadline out = case [ takeWhile (`elem` ['0' .. '9']) (drop (length key) t) | t <- tails out, key `isPrefixOf` t ] of { (d : _) -> d; [] -> "" }
          key = "time passes the deadline "
      firstDeadline (fromMarker "Second.`the duty`, explored from its outset at 0" esout) `shouldBe` "20"
      firstDeadline (fromMarker "First.`the duty`, explored from its outset at 0" esout) `shouldBe` "10"

    it "two-sections.l4: a rule only one section defines is still found, two headings down" $ do
      Output ncode nsout _ <- runL4 bin ["lts", sections </> "two-sections.l4", "--contract", "the nested duty"]
      ncode `shouldBe` ExitSuccess
      nsout `shouldSatisfy` ("Alice MUST ship \8212 due by 30 (30 from now)" `isInfixOf`)
      Output necode nesout _ <- runL4 bin ["explore", sections </> "two-sections.l4", "--contract", "the nested duty"]
      necode `shouldBe` ExitSuccess
      nesout `shouldSatisfy` ("time passes the deadline 30 (WAITUNTIL 31)" `isInfixOf`)

    it "nested-ambiguous.l4: a rule in a section and one in a section inside it are two candidates, the inner one by its whole path" $
      refusedAs "nested-ambiguous.l4" ["First.`the duty` (line 12)", "First.Inner.`the duty` (line 18)"] (pickHint "First.`the duty`")

    it "same-heading.l4: two sections of one heading share a qualified name, so the refusal lists them by line and says to rename, not to write a #TRACE" $
      refusedAs "same-heading.l4" ["Terms.`the duty` (line 12)", "Terms.`the duty` (line 18)"] renameHint

    -- the suggested #TRACE is one that only the rule it is for can be written
    -- by: a spelling that an AKA name of another section also gives is not
    -- offered (before the first section heading a #TRACE of it is refused as
    -- ambiguous, and from the end of the file it silently lists the other rule)
    it "aka-heading.l4: a section whose AKA name is another section's heading: the suggested #TRACE names the spelling only one rule has, and the other rule is to be renamed" $ do
      refusedAs "aka-heading.l4" ["Terms.`the duty` (line 18)", "Other.`the duty` (line 24)"]
        (pickHint "Other.`the duty`" <> "Terms.`the duty` names more than one of these rules (lines 18 and 24): to be sure of picking one of those, give it another name.\n")
      hintWorks "aka-heading.l4" "Other.`the duty` \8212 before anything has happened, the clock stands at 0 (the #TRACE on line 13)" "Alice MUST ship \8212 due by 20 (20 from now)"

    -- the top-level rule is taken over a section's, as the language reads a mention of it
    it "root-and-section.l4: a rule at the top level and one under a heading are not ambiguous, the top-level one is taken" $ do
      -- the file's own #TRACE, a mention of `the duty` at the top level
      Output ncode nsout _ <- runL4 bin ["lts", sections </> "root-and-section.l4"]
      ncode `shouldBe` ExitSuccess
      nsout `shouldSatisfy` ("Alice MUST pay \8212 due by 5 (5 from now)" `isInfixOf`)
      pickedWith "root-and-section.l4" 5
      Output _ nsout' _ <- runL4 bin ["lts", sections </> "root-and-section.l4", "--contract", "the duty"]
      nsout' `shouldNotSatisfy` ("ship" `isInfixOf`)

    it "root-and-two.l4: a rule at the top level and two sections of its name: the top-level one is taken, with several candidates under headings" $
      pickedWith "root-and-two.l4" 10

    -- ruled by Meng 2026-11-29 (card S2): rules in two sections are refused, the suggested #TRACE works
    it "two-unnamed.l4: two sections with no heading share the empty qualified name, so the refusal lists them by line and says to rename (ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings)" $
      refusedAs "two-unnamed.l4" ["`the duty` (line 12)", "`the duty` (line 18)"] renameHint

    -- ruled by Meng 2026-11-29 (card S2): root and section resolve as the language does, and the language calls a
    -- top-level rule beside one in a section with no heading ambiguous
    it "root-and-unnamed.l4: a top-level rule and one in a section with no heading are as near as each other, which the language calls ambiguous: refused, listing both, to rename (ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings)" $
      refusedAs "root-and-unnamed.l4" ["`the duty` (line 10)", "`the duty` (line 16)"] renameHint

    -- ruled by Meng 2026-11-29 (card S2): root and section resolve as the language does; the wording of the
    -- hint is decided by Claude 2026-11-30, pending Meng's review: the example names the named rule, and a line says that
    -- to be sure of picking one of the two near rules, it is to be given another name
    it "root-unnamed-and-named.l4: a top-level rule, one in a section with no heading and one in a named section: refused, the example #TRACE names the named one, and either near rule is to be given another name to be picked surely (refusal ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings; hint decided by Claude 2026-11-30, pending Meng's review)" $ do
      refusedAs "root-unnamed-and-named.l4" ["`the duty` (line 10)", "`the duty` (line 16)", "Named.`the duty` (line 22)"] (pickHint "Named.`the duty`" <> topNotes "10 and 16")
      hintWorks "root-unnamed-and-named.l4" "Named.`the duty` \8212 before anything has happened, the clock stands at 0 (the #TRACE on line 7)" "Alice MUST pay \8212 due by 30 (30 from now)"

    -- decided by Claude 2026-11-30, pending Meng's review: a top-level contract and a number in a section with no
    -- heading are as near as each other. The language takes the contract here (a `#TRACE `the duty` AT 0 WITH`
    -- before the first section runs the one with deadline 10); this lookup refuses, since both count as at the
    -- top level and it takes a top-level rule only when it is the only one there
    it "root-unnamed-number.l4: a top-level contract and a number in a section with no heading: refused, listing both, to rename, since both count as at the top level and only one may, where the language takes the contract (decided by Claude 2026-11-30, pending Meng's review)" $
      refusedAs "root-unnamed-number.l4" ["`the duty` (line 8)", "`the duty` (line 14)"] renameHint

    it "two-sections-deontic-types.l4: two sections with contracts of different DEONTIC types are refused, and the suggested #TRACE works (ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings)" $ do
      refusedAs "two-sections-deontic-types.l4" ["First.`the duty` (line 15)", "Second.`the duty` (line 21)"] (pickHint "First.`the duty`")
      hintWorks "two-sections-deontic-types.l4" "First.`the duty` \8212 before anything has happened, the clock stands at 0 (the #TRACE on line 10)" "Alice MUST pay \8212 due by 10 (10 from now)"

    it "inner-inner.l4: First.Inner and Second.Inner are two candidates by their whole paths, and the suggested #TRACE works (ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings)" $ do
      refusedAs "inner-inner.l4" ["First.Inner.`the duty` (line 18)", "Second.Inner.`the duty` (line 27)"] (pickHint "First.Inner.`the duty`")
      hintWorks "inner-inner.l4" "First.Inner.`the duty` \8212 before anything has happened, the clock stands at 0 (the #TRACE on line 10)" "Alice MUST pay \8212 due by 10 (10 from now)"

    it "mixed-spellings.l4: two sections of one heading and a third: the suggested #TRACE names the third (ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings), and the pair is told to rename (decided by Claude 2026-11-30, pending Meng's review)" $ do
      refusedAs "mixed-spellings.l4" ["Terms.`the duty` (line 16)", "Terms.`the duty` (line 22)", "Other.`the duty` (line 28)"]
        (pickHint "Other.`the duty`" <> "Terms.`the duty` names more than one of these rules (lines 16 and 22): to be sure of picking one of those, give it another name.\n")
      hintWorks "mixed-spellings.l4" "Other.`the duty` \8212 before anything has happened, the clock stands at 0 (the #TRACE on line 11)" "Alice MUST pay \8212 due by 40 (40 from now)"

    -- decided by Claude 2026-11-30, pending Meng's review: taken, as on unstable
    forM_ [ ("unnamed-and-named.l4", "a rule in a section with no heading, which counts as the top level, and one in a named section: the top-level one is taken")
          , ("synonym-single.l4", "a single contract typed through a synonym of DEONTIC is a contract, and is taken")
          ] \ (f, what) ->
      it (f <> ": " <> what <> " (decided by Claude 2026-11-30, pending Meng's review)") $
        pickedWith f 10

    -- ruled by Meng 2026-11-29 (card S2 as printed): a bare name that two sections define is refused.
    -- The language takes the contract in the first two and calls the name ambiguous in the third (a rule written
    -- with no GIVETH after the #TRACE matches any type); the lookup does not guess by type. What is pinned here beyond the
    -- refusal is the example #TRACE, which skips a rule that is no contract, decided by Claude 2026-11-30,
    -- pending Meng's review.
    forM_ [ ("different-types.l4", "a contract and a number in two sections (contract first)", "the language takes the contract", ["First.`the duty` (line 12)", "Second.`the duty` (line 18)"], pickHint "First.`the duty`")
          , ("number-first-sections.l4", "a number and a contract in two sections (number first): the suggested #TRACE names the contract", "the language takes the contract", ["First.`the duty` (line 12)", "Second.`the duty` (line 17)"], pickHint "Second.`the duty`")
          , ("number-no-giveth-section.l4", "a number written with no GIVETH in a section beside a contract in another", "the language calls the name ambiguous", ["One.`the duty` (line 10)", "Two.`the duty` (line 15)"], pickHint "Two.`the duty`")
          ] \ (f, what, lang, candidates, hint) ->
      it (f <> ": " <> what <> ": refused, listing every rule of the name (refusal ruled by Meng 2026-11-29, card S2 of Explore Deadline Rulings; " <> lang <> "; the example #TRACE skips the rule that is no contract, decided by Claude 2026-11-30, pending Meng's review)") $
        refusedAs f candidates hint

    -- decided by Claude 2026-11-30, pending Meng's review: more than one rule of the name, where the
    -- top-level rule would be taken, and the lookup will not guess which: a top-level rule beside a number, a
    -- contract with no declared type or typed through a synonym, a section's contract of another type, or two
    -- rules at the top level
    forM_ [ ("two-at-top.l4", "a contract and a number at the top level", ["`the duty` (line 10)", "`the duty` (line 14)"], renameHint)
          , ("number-first-top.l4", "a number and a contract at the top level", ["`the duty` (line 10)", "`the duty` (line 13)"], renameHint)
          , ("top-number-section-contract.l4", "a number at the top level and a contract in a section: the top-level number is offered no rename, since a rename would not make --contract take it", ["`the duty` (line 10)", "First.`the duty` (line 15)"], pickHint "First.`the duty`")
          , ("top-contract-section-number.l4", "a contract at the top level and a number in a section: no #TRACE is suggested, since the section's rule is no contract", ["`the duty` (line 10)", "First.`the duty` (line 16)"], renameHint)
          , ("two-top-same-type.l4", "two rules of one type at the top level", ["`the duty` (line 10)", "`the duty` (line 14)"], renameHint)
          , ("two-top-deontic-types.l4", "two top-level contracts of different DEONTIC types", ["`the duty` (line 10)", "`the duty` (line 14)"], renameHint)
          , ("synonym-root-and-section.l4", "a top-level contract typed through a synonym of DEONTIC beside a section's typed DEONTIC", ["`the duty` (line 10)", "First.`the duty` (line 16)"], pickHint "First.`the duty`" <> topNote "10")
          , ("no-giveth-top-and-section.l4", "a top-level contract with no GIVETH beside a section's with one", ["`the duty` (line 8)", "First.`the duty` (line 14)"], pickHint "First.`the duty`" <> topNote "8")
          ] \ (f, what, candidates, hint) ->
      it (f <> ": " <> what <> ": refused, listing every rule of the name (decided by Claude 2026-11-30, pending Meng's review)") $
        refusedAs f candidates hint

    it "top-and-section-deontic-types.l4: a top-level contract and a section's of another DEONTIC type are refused, as the language ranks by nearness only among rules of one type; the suggested #TRACE works, and the top-level one is told to be given another name to be sure of picking it (decided by Claude 2026-11-30, pending Meng's review)" $ do
      refusedAs "top-and-section-deontic-types.l4" ["`the duty` (line 11)", "First.`the duty` (line 19)"] (pickHint "First.`the duty`" <> topNote "11")
      hintWorks "top-and-section-deontic-types.l4" "First.`the duty` \8212 before anything has happened, the clock stands at 0 (the #TRACE on line 14)" "Carol MUST deliver \8212 due by 30 (30 from now)"

    -- decided by Claude 2026-11-30, pending Meng's review: a name only
    -- rules of no contract type have is refused with each type and line
    forM_ [ ("single-number-top.l4", "a name that only a NUMBER has", "`the duty` is not a contract: its type is NUMBER (line 10).\n")
          , ("single-number-section.l4", "a name that only a NUMBER has, in a section", "`the duty` is not a contract: its type is NUMBER (line 12).\n")
          ] \ (f, what, expected) ->
      it (f <> ": " <> what <> " is refused with its type and line, not handed to the evaluator (decided by Claude 2026-11-30, pending Meng's review)") $ do
        serr <- refusalOf f
        filter (/= '\r') serr `shouldBe` "--contract: " <> expected

    -- that a bare name in two sections is refused, exit 1, is ruled (card S2); the form of the refusal is not: this test
    -- pins the words "is not a contract" and the type and line of each rule, which replace S2's printed form (each
    -- candidate's spelling, and how to pick one), decided by Claude 2026-11-30, pending Meng's review
    it "two-non-contracts.l4: a name two sections give a NUMBER and a STRING is refused, exit 1, as card S2 rules for a bare name in two sections (ruled by Meng 2026-11-29), but in place of S2's printed form it says neither is a contract and gives each type and line, not handed to the evaluator (decided by Claude 2026-11-30, pending Meng's review)" $ do
      serr <- refusalOf "two-non-contracts.l4"
      filter (/= '\r') serr `shouldBe` "--contract: `the duty` is not a contract: its rules have the types NUMBER (line 11), STRING (line 16).\n"

    -- a known limit, as on unstable: a local rule and an imported one of one
    -- name, which the language calls ambiguous, the local one is taken
    it "local-imported.l4: a rule of this file and one of a file it imports: the local one is taken, a known limit (decided by Claude 2026-11-30, pending Meng's review)" $
      pickedWith "local-imported.l4" 20

    it "a name no section defines: both refuse it in the same words, and exit 1" $ do
      Output code _ serr <- runL4 bin ["lts", sections </> "two-sections.l4", "--contract", "no such duty"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("--contract: no rule named `no such duty` that takes no inputs" `isInfixOf`)
      Output ecode _ eserr <- runL4 bin ["explore", sections </> "two-sections.l4", "--contract", "no such duty"]
      ecode `shouldBe` ExitFailure 1
      eserr `shouldSatisfy` ("--contract: no rule named `no such duty` that takes no inputs" `isInfixOf`)

  -- legalese/l4-ide#1103: a WAITUNTIL is compared with the party of a duty
  -- that is still open, and a party that is a STRING, as these two rules'
  -- parties are, was refused. The tick between the two deadlines, the clock
  -- reaching 6 with the duty due at 20 still open, was the one that stopped.
  describe "duties by string parties (#1103)" $ do
    forM_ ["either duty", "both duties"] \ contract -> do
      it ("two-string-duties.l4: l4 lts tries the tick between the deadlines of " <> contract) $ do
        Output code out _ <- runL4 bin ["lts", partyTypes </> "two-string-duties.l4", "--contract", contract]
        code `shouldBe` ExitSuccess
        out `shouldSatisfy` ("nothing happens by 5 (the clock reaches 6) \8594" `isInfixOf`)
        out `shouldNotSatisfy` ("What could not be tried" `isInfixOf`)
        out `shouldNotSatisfy` ("Trying to check equality" `isInfixOf`)
        out `shouldSatisfy` ("Next deadline: 5 (\"alice\": sign)" `isInfixOf`)

      it ("two-string-duties.l4: l4 explore leaves nothing untried in " <> contract <> ", and has the tick between the deadlines") $ do
        Output code out _ <- runL4 bin ["explore", partyTypes </> "two-string-duties.l4", "--contract", contract]
        code `shouldBe` ExitSuccess
        out `shouldSatisfy` ("time passes the deadline 5 (WAITUNTIL 6)" `isInfixOf`)
        out `shouldSatisfy` ("nothing untried" `isInfixOf`)
        out `shouldNotSatisfy` ("Trying to check equality" `isInfixOf`)

    it "two-string-duties.l4: the tick leaves the second duty open, due 14 from the clock at 6" $ do
      Output code out _ <- runL4 bin ["lts", partyTypes </> "two-string-duties.l4", "--contract", "either duty"]
      code `shouldBe` ExitSuccess
      let ls = map (filter (/= '\r')) (lines out)
      ls `shouldSatisfy` any ("nothing happens by 5 (the clock reaches 6) \8594 then:" `isInfixOf`)
      ls `shouldSatisfy` any ("\"bob\" MUST pay \8212 due by 20 (14 from now)" `isInfixOf`)

  -- legalese/l4-ide#1358: a party that is a record had the heap address of each
  -- of its fields in the state when nothing had evaluated them, and the
  -- addresses are new each time round: a graph that closes with `ONE OF`
  -- parties did not close, and one duty was named twice. Each record contract
  -- is held to its `ONE OF` twin: the same states and transitions.
  describe "a party that is a record nothing has evaluated (#1358)" $ do
    let isAddress w = case w of
          '&' : rest -> let (ds, behind) = span isDigit rest in not (null ds) && take 1 behind == "@"
          _          -> False
        hasAddress out = any isAddress (words out)
        sizeOf out = [ drop 1 (dropWhile (/= ':') l) | l <- lines out, ", explored from its outset at " `isInfixOf` l ]

    it "actor-line.l4: the line that says whose record a RECALL means holds the parties' fields, not their addresses, and the graph closes as its ONE OF twin does" $ do
      Output code out _ <- runL4 bin ["explore", recordParty </> "actor-line.l4", "--contract", "loop"]
      Output ecode eout _ <- runL4 bin ["explore", recordParty </> "actor-line-enum.l4", "--contract", "loop"]
      (code, ecode) `shouldBe` (ExitSuccess, ExitSuccess)
      sizeOf out `shouldBe` [" 5 states, 9 transitions"]
      sizeOf out `shouldBe` sizeOf eout
      out `shouldSatisfy` ("frontier exhausted" `isInfixOf`)
      out `shouldSatisfy` ("nothing untried" `isInfixOf`)
      out `shouldSatisfy` ("the record of Person OF \"Bob\", 2]" `isInfixOf`)
      hasAddress out `shouldBe` False

    it "unread.l4: a duty behind a breach is named once, by the party as the source writes it, and not by the addresses of its fields" $ do
      Output code out _ <- runL4 bin ["explore", recordParty </> "unread.l4", "--contract", "sale"]
      Output ecode eout _ <- runL4 bin ["explore", recordParty </> "unread-enum.l4", "--contract", "sale"]
      (code, ecode) `shouldBe` (ExitFailure 2, ExitFailure 2)
      sizeOf out `shouldBe` [" 13 states, 27 transitions"]
      sizeOf out `shouldBe` sizeOf eout
      lastLine out `shouldSatisfy` ("UNTRIED 1: (unread) Person OF \"Cy\", 3 (as written) MUST" `isInfixOf`)
      hasAddress out `shouldBe` False

    -- found by the review of this change: a part of a recorded value that is worked out
    -- when it is needed is a placeholder for a reader that evaluates nothing, a text
    -- written as an ellipsis, and it was read as that text: two different parties were
    -- one state, and a property that a run breaks was said to hold
    it "placeholder.l4: a recorded part worked out later is not read as a text, and a property a run breaks is violated" $ do
      Output code out _ <- runL4 bin ["explore", recordParty </> "placeholder.l4", "--contract", "start", "--always", "never closed"]
      code `shouldBe` ExitFailure 4
      out `shouldSatisfy` ("always `never closed`: violated" `isInfixOf`)
      out `shouldNotSatisfy` ("holds in every one" `isInfixOf`)
      -- and without a property the placeholder says what it is: compared by name only
      Output pcode pout _ <- runL4 bin ["explore", recordParty </> "placeholder.l4", "--contract", "start"]
      pcode `shouldBe` ExitFailure 2
      pout `shouldSatisfy` ("positions that differ only in what a name stands for" `isInfixOf`)

    -- a party whose fields are computed and that nothing has evaluated is printed with the
    -- heap address of each field, as before: such a field can be a recorded part that is
    -- worked out as of the moment it was recorded, and no text of its expression stands for
    -- that. A verdict is the same as for the contract with the fields written out
    it "computed.l4: a party with computed fields has the verdict of its literal twin" $ do
      Output code out _ <- runL4 bin ["explore", recordParty </> "computed.l4", "--contract", "task", "--always", "never closed"]
      Output lcode lout _ <- runL4 bin ["explore", recordParty </> "computed-literal.l4", "--contract", "task", "--always", "never closed"]
      (code, lcode) `shouldBe` (ExitFailure 4, ExitFailure 4)
      out `shouldSatisfy` ("always `never closed`: violated" `isInfixOf`)
      lout `shouldSatisfy` ("always `never closed`: violated" `isInfixOf`)

    -- found by the second review: a recorded part worked out as of its moment (a later part)
    -- is not the text of its expression, and two parties that differ only there are two states
    it "later-part.l4: two parties that differ only in a recorded part worked out later are two states, and a property a run breaks is violated" $ do
      Output code out _ <- runL4 bin ["explore", recordParty </> "later-part.l4", "--contract", "start", "--always", "never closed"]
      code `shouldBe` ExitFailure 4
      out `shouldSatisfy` ("always `never closed`: violated" `isInfixOf`)

    -- found by the third review: a field that read the ledger is cached while what it read is
    -- unchanged, and is not the party's field once the ledger has changed
    forM_ ["cached-field.l4", "cached-field-all.l4"] \ f ->
      it (f <> ": a field that is worked out again when the ledger changes is not read as it was, and a property a run breaks is violated") $ do
        Output code out _ <- runL4 bin ["explore", recordParty </> f, "--contract", "start", "--always", "never closed"]
        code `shouldBe` ExitFailure 4
        out `shouldSatisfy` ("always `never closed`: violated" `isInfixOf`)

    -- legalese/l4-ide#1375: a heap address is no identity across two positions, and a graph
    -- whose key holds one says so
    it "address.l4: two parties that print one heap address are one state, and the graph says so (exit 2) where it said that a property holds" $ do
      Output code out _ <- runL4 bin ["explore", recordParty </> "address.l4", "--contract", "start", "--always", "never closed"]
      code `shouldBe` ExitFailure 2
      out `shouldSatisfy` ("compared by name only: `a party written by its heap address`" `isInfixOf`)
      out `shouldNotSatisfy` ("holds in every one" `isInfixOf`)
      Output scode sout _ <- runL4 bin ["explore", recordParty </> "address-swapped.l4", "--contract", "start", "--always", "never closed"]
      scode `shouldBe` ExitFailure 4
      sout `shouldSatisfy` ("always `never closed`: violated" `isInfixOf`)

    it "every.l4: an unread duty of a member of an EVERY is named by its place in the roll, not by addresses" $ do
      Output code out _ <- runL4 bin ["explore", recordParty </> "every.l4", "--contract", "lost fork"]
      code `shouldBe` ExitFailure 2
      lastLine out `shouldSatisfy` ("(unread) member" `isInfixOf`)
      hasAddress out `shouldBe` False

  -- legalese/l4-ide#1376: the placeholder a recorded part holds for a reader that evaluates
  -- nothing is no text, to the evaluator's own readers too
  describe "a recorded part that ran out of recording steps is no text (#1376)" $ do
    it "later-part-reader.l4: l4 run does not answer a pattern match on it, and says what it needs" $ do
      Output _ out _ <- runL4 bin ["run", recordParty </> "later-part-reader.l4"]
      out `shouldSatisfy` ("I could not continue evaluating" `isInfixOf`)
      out `shouldNotSatisfy` ("FULFILLED" `isInfixOf`)

    -- `readRefTerm`: an equality on an unknown read the two placeholders as one term
    it "later-part-term.l4: l4 run does not take two recorded parts, both placeholders, for one term" $ do
      Output _ out _ <- runL4 bin ["run", recordParty </> "later-part-term.l4"]
      out `shouldSatisfy` ("I could not continue evaluating" `isInfixOf`)
      out `shouldNotSatisfy` ("FULFILLED" `isInfixOf`)

    -- the explorer's candidate party
    it "later-part-party.l4: l4 explore does not try the act of a party that is a placeholder" $ do
      Output _ out _ <- runL4 bin ["explore", recordParty </> "later-part-party.l4", "--contract", "c", "--always", "never closed"]
      out `shouldNotSatisfy` ("PARTY \"\8230\"" `isInfixOf`)

  -- smucclaw/l4-ide#1107: a WITHIN written as a name or an expression was
  -- never worked out, so its breach was never explored and the list could not
  -- name its deadline. Each spelling is held to its literal twin: the same
  -- text, but for the contract's name and the WITHIN as written.
  describe "a deadline written as a name or an expression (#1107)" $ do
    let explored c f = runL4 bin ["explore", deadlines </> f, "--contract", c]
        listed c f = runL4 bin ["lts", deadlines </> f, "--contract", c]
        twins f lit c = do
          Output lcode lout _ <- explored lit f
          Output code out _ <- explored c f
          lcode `shouldBe` ExitSuccess
          code `shouldBe` ExitSuccess
          exploreTwin out `shouldBe` exploreTwin lout
          Output llcode llout _ <- listed lit f
          Output lscode lsout _ <- listed c f
          llcode `shouldBe` ExitSuccess
          lscode `shouldBe` ExitSuccess
          ltsTwin lsout `shouldBe` ltsTwin llout
          pure (out, lsout)
    it "shapes.l4: a named constant, arithmetic on literals, and a name for arithmetic explore and list as the literal does" $
      forM_ ["named", "sum", "named sum"] \ c -> do
        (out, lsout) <- twins "shapes.l4" "literal" c
        out `shouldSatisfy` ("3 states, 4 transitions" `isInfixOf`)
        out `shouldSatisfy` ("time passes the deadline 10 (WAITUNTIL 11)" `isInfixOf`)
        lsout `shouldSatisfy` ("Alice MUST pay \8212 due by 10 (" `isInfixOf`)
        lsout `shouldSatisfy` ("Next deadline: 10 (Alice: pay)" `isInfixOf`)

    it "shapes.l4: a deadline whose working out divides by zero is not known, and neither tool crashes" $ do
      let why = "working out the WITHIN failed (Division by zero in the operation: DIVIDED BY), so its deadline is not known here"
      Output code out _ <- explored "raises" "shapes.l4"
      code `shouldBe` ExitFailure 2
      out `shouldSatisfy` (("time runs out on pay, in 1 state: " <> why) `isInfixOf`)
      Output lcode lout _ <- listed "raises" "shapes.l4"
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` (("time runs out on Alice MUST pay \8212 " <> why) `isInfixOf`)
      lout `shouldSatisfy` ("Next deadline: not known here" `isInfixOf`)

    it "given.l4: a WITHIN that reads the rule's own input is not worked out" $ do
      let why = "the WITHIN reads `period`, an input of the rule, which the contract has not worked out yet, so its deadline is not known here"
      Output code out _ <- runL4 bin ["explore", deadlines </> "given.l4"]
      code `shouldBe` ExitFailure 2
      out `shouldSatisfy` (why `isInfixOf`)
      Output lcode lout _ <- runL4 bin ["lts", deadlines </> "given.l4"]
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` (why `isInfixOf`)

    it "carried.l4: a named deadline carried past a breach explores as the literal does" $ do
      Output lcode lout _ <- explored "sale literal" "carried.l4"
      Output code out _ <- explored "sale named" "carried.l4"
      lcode `shouldBe` ExitSuccess
      code `shouldBe` ExitSuccess
      exploreTwin out `shouldBe` exploreTwin lout
      out `shouldSatisfy` ("12 states, 26 transitions" `isInfixOf`)
      out `shouldSatisfy` ("[still waiting on: Seller MUST deliver WITHIN 2]" `isInfixOf`)

    it "armed.l4: armed by HENCE, beside an AFTER, and counted OF a named instant, each as its literal twin" $ do
      _ <- twins "armed.l4" "then literal" "then named"
      (_, opened) <- twins "armed.l4" "after literal" "after named"
      opened `shouldSatisfy` ("Next deadline: 15 (Alice: ship)" `isInfixOf`)
      (_, anchored) <- twins "armed.l4" "of literal" "of named"
      anchored `shouldSatisfy` ("Next deadline: 8 (Alice: ship)" `isInfixOf`)
      Output code out _ <- runL4 bin ["lts", deadlines </> "armed.l4"]
      code `shouldBe` ExitSuccess
      out `shouldSatisfy` ("Bob MUST ship \8212 due by 12 (`ten days` from now)" `isInfixOf`)
      out `shouldSatisfy` ("Next deadline: 12 (Bob: ship)" `isInfixOf`)

    it "armed.l4 and ledger.l4: a named AFTER, and a name that reads a ledger, are not worked out" $ do
      Output code out _ <- explored "named after" "armed.l4"
      code `shouldBe` ExitFailure 2
      out `shouldSatisfy` ("time runs out on ship, in 1 state: the AFTER was never evaluated and is not a literal" `isInfixOf`)
      Output lcode lout _ <- explored "ledger read" "ledger.l4"
      lcode `shouldBe` ExitFailure 2
      lout `shouldSatisfy` ("the WITHIN reads `recorded period`, which reads a ledger, so it is worked out only in a run and its deadline is not known here" `isInfixOf`)

    it "ledger.l4: a RECALL written in the WITHIN, or in its OF anchor, is not worked out either" $ do
      forM_ [("direct read", "the WITHIN"), ("direct anchor", "the anchor of the WITHIN")] \ (c, what) -> do
        let why = what <> " reads a ledger with RECALL, so it is worked out only in a run and its deadline is not known here"
        Output code out _ <- explored c "ledger.l4"
        code `shouldBe` ExitFailure 2
        out `shouldSatisfy` (why `isInfixOf`)
        Output lcode lout _ <- listed c "ledger.l4"
        lcode `shouldBe` ExitSuccess
        lout `shouldSatisfy` (why `isInfixOf`)
        lout `shouldSatisfy` ("Next deadline: not known here" `isInfixOf`)

    -- review of #1107: a name the check met only as a variable or the head
    -- of a positional application missed a ledger read reached any other way
    it "called.l4: a rule that reads a ledger, named with WITH, through a wrapper, or as a genitive, is not worked out" $
      forM_ [("named call", "recorded period"), ("wrapped", "wrapper"), ("genitive", "period for")] \ (c, rule) -> do
        let why = "the WITHIN reads `" <> rule <> "`, which reads a ledger, so it is worked out only in a run and its deadline is not known here"
        Output code out _ <- explored c "called.l4"
        code `shouldBe` ExitFailure 2
        out `shouldSatisfy` (("time runs out on pay, in 1 state: " <> why) `isInfixOf`)
        out `shouldNotSatisfy` ("time passes the deadline 50" `isInfixOf`)
        Output lcode lout _ <- listed c "called.l4"
        lcode `shouldBe` ExitSuccess
        lout `shouldSatisfy` (why `isInfixOf`)
        lout `shouldSatisfy` ("Next deadline: not known here" `isInfixOf`)

    -- review of #1107: a section GIVEN supplied by a WITH was read at a
    -- default value (30, and 35 through the OF anchor, where the run's
    -- deadline is 20 for both)
    it "section-given.l4: a WITH elsewhere in the module keeps every read of the GIVEN untried, the plain deal's too (the scan is module-wide)" $
      forM_ [ ("the deal", "the WITHIN", "the period", "30")
            , ("the plain deal", "the WITHIN", "the period", "30")
            , ("anchored deal", "the anchor of the WITHIN", "the start", "35") ] \ (c, what, given, wrong) -> do
        let why = what <> " reads `" <> given <> "`, a section GIVEN, which a WITH can supply, so it is worked out only in a run and its deadline is not known here"
        Output code out _ <- explored c "section-given.l4"
        code `shouldBe` ExitFailure 2
        out `shouldSatisfy` (("time runs out on pay, in 1 state: " <> why) `isInfixOf`)
        out `shouldNotSatisfy` (("time passes the deadline " <> wrong) `isInfixOf`)
        Output lcode lout _ <- listed c "section-given.l4"
        lcode `shouldBe` ExitSuccess
        lout `shouldSatisfy` (why `isInfixOf`)
        lout `shouldSatisfy` ("Next deadline: not known here" `isInfixOf`)

    -- card S1 of Explore Deadline Rulings: nothing in the file names the GIVEN with
    -- a WITH, so nothing supplies it and a deadline that reads it is worked out
    -- only in a run: the tools leave it untried and say why, whether the WITHIN
    -- reads the GIVEN directly, through a rule (a known limit of this build that
    -- the ruling does not name: decided by Claude 2026-11-30, pending Meng's
    -- review) or as a GIVEN that nothing else reads
    it "section-default.l4: a WITHIN that reads a section GIVEN no WITH names, directly or through a rule (decided by Claude 2026-11-30, pending Meng's review), is untried, with a reason" $
      forM_ [ ("the plain deal", "the WITHIN reads `the period`, a section GIVEN, which a WITH can supply, so it is worked out only in a run and its deadline is not known here")
            , ("through a rule", "the WITHIN reads `the window`, which reads `rate`, a section GIVEN, which a WITH can supply, so it is worked out only in a run and its deadline is not known here")
            , ("unset", "the WITHIN reads `the open period`, a section GIVEN, which a WITH can supply, so it is worked out only in a run and its deadline is not known here") ] \ (c, why) -> do
        Output code out _ <- explored c "section-default.l4"
        code `shouldBe` ExitFailure 2
        out `shouldSatisfy` (("time runs out on pay, in 1 state: " <> why) `isInfixOf`)
        Output lcode lout _ <- listed c "section-default.l4"
        lcode `shouldBe` ExitSuccess
        lout `shouldSatisfy` (why `isInfixOf`)
        lout `shouldSatisfy` ("Next deadline: not known here" `isInfixOf`)

    -- an OF anchor that reads a section GIVEN no WITH names is not worked out either;
    -- the explorer's reason for it is the one it gives for an anchor that is not a
    -- number or a date
    it "section-default.l4: an OF anchor that reads a section GIVEN no WITH names is untried" $ do
      Output code out _ <- explored "anchored plain" "section-default.l4"
      code `shouldBe` ExitFailure 2
      out `shouldSatisfy` ("time runs out on pay, in 1 state: expected a NUMBER or a DATE as the anchor of a WITHIN but got: `the start`" `isInfixOf`)
      Output lcode lout _ <- listed "anchored plain" "section-default.l4"
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` ("Next deadline: not known here" `isInfixOf`)

    -- review of #1107: worked out in the module, a rule that reads a section
    -- GIVEN stopped with the evaluator's internal error
    it "section-reader.l4: a WITHIN naming a rule that reads a section GIVEN is untried with a reason, not an internal error" $
      forM_ ["supplied", "plain"] \ c -> do
        let why = "the WITHIN reads `the window`, which reads `rate`, a section GIVEN, which a WITH can supply, so it is worked out only in a run and its deadline is not known here"
        Output code out err <- explored c "section-reader.l4"
        code `shouldBe` ExitFailure 2
        out `shouldSatisfy` (("time runs out on pay, in 1 state: " <> why) `isInfixOf`)
        (out <> err) `shouldNotSatisfy` ("Internal error" `isInfixOf`)
        Output lcode lout lerr <- listed c "section-reader.l4"
        lcode `shouldBe` ExitSuccess
        lout `shouldSatisfy` (why `isInfixOf`)
        (lout <> lerr) `shouldNotSatisfy` ("Internal error" `isInfixOf`)

    -- review of #1107: worked out outside a run, a deadline that reads the
    -- clock comes out 8 under one --fixed-now and 5 under another
    it "clock.l4: a WITHIN that reads the clock or the environment, itself or through a rule, is not worked out, under any --fixed-now" $
      forM_ [ ("clock duty", "the WITHIN reads `clocky`, which reads the clock (TODAY)")
            , ("today duty", "the WITHIN reads the clock (TODAY)")
            , ("env duty", "the WITHIN reads `env period`, which reads the world outside the file (ENV)") ] \ (c, reads') ->
        forM_ ["2025-01-31T15:45:30Z", "2025-02-04T15:45:30Z"] \ now -> do
          let why = reads' <> ", so it is worked out only in a run and its deadline is not known here"
          Output code out _ <- runL4 bin ["explore", deadlines </> "clock.l4", "--contract", c, "--fixed-now", now]
          code `shouldBe` ExitFailure 2
          out `shouldSatisfy` (("time runs out on pay, in 1 state: " <> why) `isInfixOf`)
          out `shouldNotSatisfy` ("time passes the deadline" `isInfixOf`)
          Output lcode lout _ <- runL4 bin ["lts", deadlines </> "clock.l4", "--contract", c, "--fixed-now", now]
          lcode `shouldBe` ExitSuccess
          lout `shouldSatisfy` (why `isInfixOf`)
          lout `shouldSatisfy` ("Next deadline: not known here" `isInfixOf`)

    -- review of #1107: the reason called every such name "an input of the
    -- rule, or a name local to it"; it now says which it is
    it "locals.l4: a WITHIN that reads a WHERE name, or a value an event carried, is not worked out, and the reason names which" $ do
      let whereWhy = "the WITHIN reads `period`, a name the rule defines with WHERE or LET, which the contract has not worked out yet, so its deadline is not known here"
          eventWhy = "the WITHIN reads `n`, a value an event carried, which the contract has not worked out yet, so its deadline is not known here"
      Output code out _ <- explored "where local" "locals.l4"
      code `shouldBe` ExitFailure 2
      out `shouldSatisfy` (("time runs out on ship, in 1 state: " <> whereWhy) `isInfixOf`)
      Output lcode lout _ <- listed "where local" "locals.l4"
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` (whereWhy `isInfixOf`)
      Output tcode tout _ <- runL4 bin ["lts", deadlines </> "locals.l4"]
      tcode `shouldBe` ExitSuccess
      tout `shouldSatisfy` (("time runs out on Bob MUST ship \8212 " <> eventWhy) `isInfixOf`)
      tout `shouldSatisfy` ("Next deadline: not known here" `isInfixOf`)

    it "ledger.l4: a rule that reads a ledger through another rule is not worked out" $ do
      let why = "the WITHIN reads `via another`, which reads a ledger, so it is worked out only in a run and its deadline is not known here"
      Output code out _ <- explored "through another" "ledger.l4"
      code `shouldBe` ExitFailure 2
      out `shouldSatisfy` (("time runs out on pay, in 1 state: " <> why) `isInfixOf`)
      Output lcode lout _ <- listed "through another" "ledger.l4"
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` (why `isInfixOf`)

    it "slow.l4: working out a deadline stopped at a limit refuses the exploration (exit 1), and l4 lts lists it (exit 0)" $ do
      let stopped = "I stopped evaluating: it took more than 500 steps"
      Output code out err <- runL4 bin ["explore", deadlines </> "slow.l4", "--contract", "slow", "--max-steps", "500"]
      code `shouldBe` ExitFailure 1
      (out <> err) `shouldSatisfy` (("the evaluator stopped at a limit working out a deadline: " <> stopped) `isInfixOf`)
      Output lcode lout _ <- runL4 bin ["lts", deadlines </> "slow.l4", "--contract", "slow", "--max-steps", "500"]
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` (("time runs out on Alice MUST pay \8212 working out the WITHIN failed (" <> stopped) `isInfixOf`)
      lout `shouldSatisfy` ("Next deadline: not known here" `isInfixOf`)

    it "dated.l4: a WITHIN counted OF a named date is worked out as its literal twin is" $ do
      Output code out _ <- runL4 bin ["explore", deadlines </> "dated.l4"]
      code `shouldBe` ExitSuccess
      length (filter ("time passes the deadline 740176 (WAITUNTIL 740177)" `isInfixOf`) (lines out)) `shouldBe` 2
      Output lcode lout _ <- runL4 bin ["lts", deadlines </> "dated.l4"]
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` ("Alice MUST pay \8212 due by 740176 (WITHIN 14 OF `the kickoff`)" `isInfixOf`)
      lout `shouldSatisfy` ("Alice MUST pay \8212 due by 740176 (WITHIN 14 OF (YMD OF 2026, 7, 1))" `isInfixOf`)
      length (filter ("Next deadline: 740176 (Alice: pay)" `isInfixOf`) (lines lout)) `shouldBe` 2

  describe "--from-trace: from the position a #TRACE's events leave" $ do
    it "explores once per #TRACE, two of one contract included, each as at its history's last instant, and names a history event no obligation took" $ do
      Output code sout _ <- runL4 bin ["explore", fromTrace </> "sale.l4", "--from-trace"]
      code `shouldBe` ExitSuccess
      [ l | l <- lines sout, ", explored from the position" `isInfixOf` l ] `shouldBe`
        [ "saleContract, explored from the position at 0, after the 1 event of the #TRACE on line 27: 4 states, 6 transitions"
        , "saleContract, explored from the position at 0, after the 2 events of the #TRACE on line 30: 4 states, 6 transitions" ]
      let coverage = [ l | l <- lines sout, "Coverage: " `isPrefixOf` l ]
      length coverage `shouldBe` 2
      coverage `shouldSatisfy` all ("; as at " `isInfixOf`)
      take 1 coverage `shouldSatisfy` all ("as at 2, after the history; no history event passed over" `isInfixOf`)
      drop 1 coverage `shouldSatisfy` all ("as at 4, after the history; HISTORY EVENTS PASSED OVER 1: event 2, `PARTY Buyer DOES payment OF 50 AT 4` (no obligation took it)" `isInfixOf`)

    it "refuses, with exit 1, --contract beside it, --events or --now without it, --events past a trace's events, and --now before the history's last instant" $ do
      Output c1 _ e1 <- runL4 bin ["explore", fromTrace </> "sale.l4", "--from-trace", "--contract", "saleContract"]
      (c1, e1) `shouldSatisfy` (\ (c, e) -> c == ExitFailure 1 && "a --contract has no events" `isInfixOf` e)
      Output c2 _ e2 <- runL4 bin ["explore", fromTrace </> "sale.l4", "--events", "1"]
      (c2, e2) `shouldSatisfy` (\ (c, e) -> c == ExitFailure 1 && "need --from-trace" `isInfixOf` e)
      Output c3 _ e3 <- runL4 bin ["explore", fromTrace </> "sale.l4", "--now", "5"]
      (c3, e3) `shouldSatisfy` (\ (c, e) -> c == ExitFailure 1 && "need --from-trace" `isInfixOf` e)
      Output c4 _ e4 <- runL4 bin ["explore", fromTrace </> "sale.l4", "--from-trace", "--events", "2"]
      (c4, e4) `shouldSatisfy` (\ (c, e) -> c == ExitFailure 1 && "--events 2: the #TRACE on line 27 has 1 event" `isInfixOf` e)
      Output c5 _ e5 <- runL4 bin ["explore", fromTrace </> "sale.l4", "--from-trace", "--now", "1"]
      (c5, e5) `shouldSatisfy` (\ (c, e) -> c == ExitFailure 1 && "--now 1 is before the history's last instant, 2" `isInfixOf` e)

    it "--now at a deadline names it as due and not lapsed, and one instant later explores the lapse" $ do
      Output c9 s9 _ <- runL4 bin ["explore", fromTrace </> "sale.l4", "--from-trace", "--events", "1", "--now", "9"]
      c9 `shouldBe` ExitSuccess
      take 1 [ l | l <- lines s9, "Coverage: " `isPrefixOf` l ] `shouldSatisfy`
        all ("as at 9, after the history; deadlines at or before 9 not yet passed, because a deadline passes only at a later instant (--now past it): Buyer MUST payment (EXACTLY 100) (deadline 9)" `isInfixOf`)
      Output c10 s10 _ <- runL4 bin ["explore", fromTrace </> "sale.l4", "--from-trace", "--events", "1", "--now", "10"]
      c10 `shouldBe` ExitSuccess
      take 1 [ l | l <- lines s10, "Coverage: " `isPrefixOf` l ] `shouldSatisfy`
        all (\ l -> "Coverage: 3 states, 4 transitions" `isPrefixOf` l && not ("not yet passed" `isInfixOf` l))

    it "a history behind a breach keeps the part still waiting: the seller's lapse is explored after it" $ do
      Output code sout _ <- runL4 bin ["explore", fromTrace </> "carry.l4", "--from-trace"]
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("time passes the deadline 5" `isInfixOf`)
      lastLine sout `shouldSatisfy` ("Coverage: 3 states, 4 transitions; frontier exhausted; as at 3, after the history" `isPrefixOf`)

    it "a dated trace's history is read on the day numbers its start is" $ do
      Output code sout _ <- runL4 bin ["explore", fromTrace </> "dated.l4", "--from-trace"]
      code `shouldBe` ExitSuccess
      lastLine sout `shouldSatisfy` ("as at 740141, after the history" `isInfixOf`)

    it "with --json, the graph says what the history was and where it left the clock" $ do
      Output code sout _ <- runL4 bin ["explore", fromTrace </> "sale.l4", "--from-trace", "--json"]
      code `shouldBe` ExitSuccess
      let compact = filter (`notElem` (" \n" :: String)) sout
      compact `shouldSatisfy` ("\"events\":[\"PARTYSellerDOESdeliveryAT2\",\"PARTYBuyerDOESpaymentOF50AT4\"]" `isInfixOf`)
      compact `shouldSatisfy` ("\"asAt\":4," `isInfixOf`)
      compact `shouldSatisfy` ("\"passedOver\":[{\"event\":2,\"text\":\"PARTYBuyerDOESpaymentOF50AT4\",\"why\":\"noobligationtookit\"}]" `isInfixOf`)
      compact `shouldSatisfy` ("\"traceLine\":30" `isInfixOf`)

    it "a counterexample after a history prints the history first, and pasted into D1 it is reproduced by l4 run" $ do
      Output code sout _ <- runL4 bin (["explore", brief </> "d1-naive.l4", "--from-trace", "--events", "1"] <> safety)
      code `shouldBe` ExitFailure 4
      sout `shouldSatisfy` ("always `every dinner was accepted while open`: violated after the history and 2 events" `isInfixOf`)
      let printed = traceAfter "every dinner was accepted while open" sout
      drop 1 printed `shouldBe`
        [ "#TRACE `the arrangement` AT 64800 WITH"
        , "    PARTY World DOES `Alice checks whether dinner is bought` AT 65100"
        , "    -- l4 explore's own moves from here"
        , "    PARTY World DOES `ledger records Bob's purchase` AT 65100"
        , "    PARTY World DOES `Alice buys dinner` AT 65100"
        ]
      withSystemTempDirectory "l4-explore-history" \ dir -> do
        original <- readFile (brief </> "d1-naive.l4")
        copyFile (brief </> "properties.l4") (dir </> "properties.l4")
        let own = takeWhile (not . ("§ `D1: the traces`" `isPrefixOf`)) (lines original)
        writeFile (dir </> "d1-naive.l4") (unlines (own <> [""] <> printed))
        Output rcode out _ <- runL4 bin ["run", dir </> "d1-naive.l4"]
        rcode `shouldBe` ExitSuccess
        let official = takeWhile (not . null) (drop 1 (dropWhile (/= "Official record:") (lines out)))
        map (takeWhile (/= '[')) official `shouldBe`
          [ "  COMMIT `dinner status record` IS opened   "
          , "  COMMIT `dinner status record` IS taken   "
          , "  COMMIT `dinners bought` IS `dinner for two`   "
          , "  COMMIT `open at acceptance` IS FALSE   "
          ]

    it "refuses a history event written as an expression, naming it, though l4 run replays it" $ do
      Output code _ serr <- runL4 bin ["explore", fromTrace </> "expression.l4", "--from-trace"]
      code `shouldBe` ExitFailure 1
      serr `shouldSatisfy` ("the history's event `the delivery` is written as an expression" `isInfixOf`)
      serr `shouldSatisfy` ("the history's event `IF TRUE THEN (PARTY Seller DOES delivery AT 2)" `isInfixOf`)
      Output rcode _ _ <- runL4 bin ["run", fromTrace </> "expression.l4"]
      rcode `shouldBe` ExitSuccess

    it "names an act after the contract has ended, though the alternative an ROR decided against still logs a match" $ do
      Output code sout _ <- runL4 bin ["explore", fromTrace </> "ended.l4", "--from-trace"]
      code `shouldBe` ExitSuccess
      lastLine sout `shouldSatisfy` ("HISTORY EVENTS PASSED OVER 1: event 2, `PARTY Buyer DOES pay AT 3` (the contract was already fulfilled)" `isInfixOf`)

    it "an --until before the end of the history says so, and --now and --until take an instant below 0" $ do
      Output c1 _ e1 <- runL4 bin ["explore", fromTrace </> "sale.l4", "--from-trace", "--events", "1", "--until", "1"]
      (c1, e1) `shouldSatisfy` (\ (c, e) -> c == ExitFailure 1 && "--until 1 is before the end of the history at 2" `isInfixOf` e)
      Output c2 sout2 _ <- runL4 bin ["explore", startFixtures </> "negstart.l4", "--from-trace", "--now", "-3"]
      c2 `shouldBe` ExitSuccess
      lastLine sout2 `shouldSatisfy` ("as at -3, after the history" `isInfixOf`)
      Output c3 sout3 _ <- runL4 bin ["explore", startFixtures </> "negstart.l4", "--until", "-1"]
      c3 `shouldBe` ExitSuccess
      lastLine sout3 `shouldSatisfy` ("clock bounded at -1" `isInfixOf`)

    it "without the flag, a file of two traces of one contract is still explored once, from its outset" $ do
      Output code sout _ <- runL4 bin ["explore", fromTrace </> "sale.l4"]
      code `shouldBe` ExitSuccess
      [ l | l <- lines sout, ", explored from " `isInfixOf` l ] `shouldBe` ["saleContract, explored from its outset at 0: 6 states, 9 transitions"]

  -- Until legalese/l4-ide#1237 the evaluator kept such a constant's first
  -- answer, and l4 explore keyed a state on it, so the graphs below had 5
  -- states, the ones a run gives. The evaluator now reads the constant again
  -- once the ledger has changed, so Bob may buy after neither `go peek` nor
  -- `go skip`, and l4 explore no longer keys a state on the answer of a rule
  -- that only reads: 4 states, the same outcomes and the same `--by` verdicts
  -- as with the answer kept (measured 2026-12-23 on all seven fixtures). A
  -- constant that records as well is still worked out once, and still keyed.
  describe "a silent wrong graph that unstable has too (review of #1107)" $ do
    forM_ ["positional.l4", "named.l4", "genitive.l4", "wrapper.l4"] \ f ->
      it (f <> ": a constant that only reads a ledger is not keyed by its answer, however it calls the reader") $ do
        Output code out _ <- runL4 bin ["explore", keptAnswers </> f, "--contract", "start"]
        code `shouldBe` ExitSuccess
        out `shouldSatisfy` ("start, explored from its outset at 0: 4 states, 6 transitions" `isInfixOf`)
        out `shouldSatisfy` ("  s0 -> s1  PARTY Bob DOES go OF skip" `isInfixOf`)
        out `shouldSatisfy` ("1 act passed over" `isInfixOf`)

    -- the constant records as well as reads, so the evaluator works it out once
    -- and keeps its first answer, as it did for every such constant before
    -- legalese/l4-ide#1237: after `go peek` Bob may buy again, after `go skip`
    -- he may not (a run of each path alone says so), and the explorer must keep
    -- the two apart
    it "recording.l4: a constant that records as well as reads keeps its first answer, and l4 explore keys on it" $ do
      Output code out _ <- runL4 bin ["explore", keptAnswers </> "recording.l4", "--contract", "start"]
      code `shouldBe` ExitSuccess
      out `shouldSatisfy` ("start, explored from its outset at 0: 5 states, 8 transitions" `isInfixOf`)
      out `shouldSatisfy` ("  s0 -> s2  PARTY Bob DOES go OF skip" `isInfixOf`)
      out `shouldSatisfy` ("  s1 -> s1  PARTY Bob DOES buy" `isInfixOf`)
      Output rcode rout _ <- runL4 bin ["run", keptAnswers </> "recording.l4"]
      rcode `shouldBe` ExitSuccess
      rout `shouldSatisfy` ("PARTY Bob MAY buy PROVIDED (NOT `taken now`) WITHIN 10 HENCE" `isInfixOf`)
      rout `shouldSatisfy` ("PARTY Bob MAY buy PROVIDED (NOT `taken now`) WITHIN 9 HENCE" `isInfixOf`)

    -- a bare RECALL reads the ledger of the party who is acting: `mine` is
    -- TRUE where the obligation was armed under Carol's hand-off and FALSE where
    -- it is re-armed under Bob's, with one residual and one ledger, so the state
    -- says who that was (legalese/l4-ide#1288; a review of legalese/l4-ide#1237,
    -- part 2, found this by running both builds)
    it "bare.l4: where a rule reads the acting party's own ledger with a bare RECALL, the state says who is acting" $ do
      Output code out _ <- runL4 bin ["explore", keptAnswers </> "bare.l4", "--contract", "start"]
      code `shouldBe` ExitSuccess
      out `shouldSatisfy` ("start, explored from its outset at 0: 5 states" `isInfixOf`)
      out `shouldNotSatisfy` ("  s1 -> s1  PARTY Bob DOES go OF v" `isInfixOf`)
      Output rcode rout _ <- runL4 bin ["run", keptAnswers </> "bare.l4"]
      rcode `shouldBe` ExitSuccess
      rout `shouldSatisfy` ("PARTY Bob MAY go m PROVIDED mine WITHIN 9 HENCE" `isInfixOf`)

    -- by another door: the guard writes to that record, and nothing reads one
    -- with a bare RECALL (found by the review of this change)
    it "guard-records.l4: a PROVIDED that records, too" $ do
      Output code out _ <- runL4 bin ["explore", keptAnswers </> "guard-records.l4", "--contract", "c", "--always", "never closed"]
      code `shouldBe` ExitFailure 4
      out `shouldSatisfy` ("always `never closed`: violated" `isInfixOf`)

    -- and where the rule has not been asked in either position, the issue's own
    -- contract: Bob's confirm and Alice's lead to two states, and only Alice's
    -- offers Carol the read
    it "not-asked.l4: a rule that nobody has asked yet, too" $ do
      Output code out _ <- runL4 bin ["explore", keptAnswers </> "not-asked.l4", "--contract", "start"]
      code `shouldBe` ExitSuccess
      let into act = [ last (words arrow) | l <- lines out, act `isInfixOf` l, let arrow = takeWhile (/= 'P') l, "->" `isInfixOf` arrow ]
          from s = [ l | l <- lines out, ("  " <> s <> " -> ") `isPrefixOf` l, "Carol DOES read" `isInfixOf` l ]
      case (into "PARTY Alice DOES confirm", into "PARTY Bob DOES confirm") of
        ([alice], [bob]) -> do
          alice `shouldNotBe` bob
          (length (from alice), from bob) `shouldBe` (1, [])
        other -> expectationFailure ("expected one arrow for each confirm, got " <> show other)

    -- the same in the guard itself, where no rule's answer can tell the two
    -- positions apart (legalese/l4-ide#1288)
    it "who-acted-last.l4: two positions that differ only in who acted last are two states, and a property that a run breaks is not said to hold" $ do
      Output code out _ <- runL4 bin ["explore", keptAnswers </> "who-acted-last.l4", "--contract", "task", "--always", "never closed"]
      code `shouldBe` ExitFailure 4
      out `shouldSatisfy` ("always `never closed`: violated" `isInfixOf`)
      Output _ listed _ <- runL4 bin ["explore", keptAnswers </> "who-acted-last.l4", "--contract", "task"]
      listed `shouldSatisfy` ("[RECALL and RECORD with no owner mean the record of Q]" `isInfixOf`)
      listed `shouldSatisfy` ("[RECALL and RECORD with no owner mean the record of P]" `isInfixOf`)
      Output rcode rout _ <- runL4 bin ["run", keptAnswers </> "who-acted-last.l4"]
      rcode `shouldBe` ExitSuccess
      rout `shouldSatisfy` ("COMMIT `closed` IS TRUE" `isInfixOf`)

    let readsItself = "--always never taken: `never taken` reads a ledger itself (a RECALL in it, or in a rule it names); a property is evaluated outside any run"
    forM_ ([ (propertyReaders </> f, "explore-property-readers/" <> f) | f <- ["positional.l4", "with.l4", "genitive.l4"] ]
           <> [ (imported </> "property.l4", "explore-imported/property.l4") ]) \ (path, f) ->
      it (f <> ": a property that reads a ledger through a rule is refused however it calls the rule") $ do
        Output code out err <- runL4 bin ["explore", path, "--contract", "start", "--always", "never taken"]
        code `shouldBe` ExitFailure 1
        (out <> err) `shouldSatisfy` (readsItself `isInfixOf`)
        (out <> err) `shouldNotSatisfy` ("holds in every one" `isInfixOf`)

    it "explore-imported/kept.l4: a constant that calls an imported ledger reader is not keyed either" $ do
      Output code out _ <- runL4 bin ["explore", imported </> "kept.l4", "--contract", "start"]
      code `shouldBe` ExitSuccess
      out `shouldSatisfy` ("start, explored from its outset at 0: 4 states, 6 transitions" `isInfixOf`)
      out `shouldSatisfy` ("  s0 -> s1  PARTY Bob DOES go OF skip" `isInfixOf`)

    -- the expected graph is the one each path gives run alone: the file's one
    -- #TRACE is the skip path, whose buy l4 run passes over (WITHIN 9 left)
    forM_ [("hop1.l4", "one import away"), ("hop2.l4", "two imports away")] \ (f, away) ->
      it ("explore-imported/" <> f <> ": a constant that reads a ledger, " <> away <> ", is read again on each path, as a run of that path alone reads it") $
        forM_ [[], ["--fixed-now", "2025-01-31T15:45:30Z"]] \ now -> do
          Output code out _ <- runL4 bin (["explore", imported </> f, "--contract", "start"] <> now)
          code `shouldBe` ExitSuccess
          out `shouldSatisfy` ("start, explored from its outset at 0: 4 states, 6 transitions" `isInfixOf`)
          out `shouldSatisfy` ("  s0 -> s1  PARTY Bob DOES go OF skip" `isInfixOf`)
          out `shouldSatisfy` ("1 act passed over" `isInfixOf`)
          Output rcode rout _ <- runL4 bin (["run", imported </> f] <> now)
          rcode `shouldBe` ExitSuccess
          rout `shouldSatisfy` ("PARTY Bob MAY buy PROVIDED (NOT `taken now`) WITHIN 9 HENCE" `isInfixOf`)

    -- the counterexample replay ("L4.Lts.Explore.Check") has its own copy of
    -- the imported constant too: on one shared copy the second property's
    -- replay reads the first one's answer, whichever is checked first. Until
    -- legalese/l4-ide#1237 the evaluator kept `taken now`'s first answer, so
    -- both properties had a counterexample (`nothing seen` at s6, `never seen
    -- false` at s4); it now reads the constant again once the ledger has
    -- changed, so `never seen false` holds and only `nothing seen` is
    -- violated, and the replay still must not read another property's answer
    it "explore-imported/replay.l4: the counterexample replays with its own copy of an imported constant that reads a ledger" $
      forM_ [("nothing seen", "never seen false"), ("never seen false", "nothing seen")] \ (p1, p2) -> do
        Output code out _ <- runL4 bin ["explore", imported </> "replay.l4", "--contract", "start", "--always", p1, "--always", p2, "--fixed-now", "2025-01-31T15:45:30Z"]
        code `shouldBe` ExitFailure 4
        out `shouldSatisfy` ("Checks (2): 1 violated, 1 holds" `isInfixOf`)
        out `shouldSatisfy` ("always `nothing seen`: violated after 2 events (state s3)" `isInfixOf`)
        out `shouldSatisfy` ("always `never seen false`: holds in every one of the 5 states explored" `isInfixOf`)
        out `shouldNotSatisfy` ("did not replay" `isInfixOf`)

    forM_
      [ ("ledger duty","the WITHIN reads `recorded period`, which reads a ledger, so it is worked out only in a run and its deadline is not known here")
      , ("clock duty", "the WITHIN reads `clocky`, which reads the clock (TODAY), so it is worked out only in a run and its deadline is not known here")
      , ("library clock duty", "the WITHIN reads `Today serial`, which reads the clock (TODAY), so it is worked out only in a run and its deadline is not known here")
      , ("env duty", "the WITHIN reads `env period`, which reads the world outside the file (ENV), so it is worked out only in a run and its deadline is not known here")
      , ("window duty", "the WITHIN reads `the window`, which reads `rate`, a section GIVEN of readers.l4, which a WITH can supply only inside that file, so it is worked out only in a run and its deadline is not known here")
      ] \ (contract, why) ->
        it ("explore-imported/deadlines.l4: " <> contract <> ", a WITHIN naming an imported rule that reads the run, is not worked out") $
          forM_ ["2025-01-31T15:45:30Z", "2025-02-04T15:45:30Z"] \ now -> do
            Output code out _ <- runL4 bin ["explore", imported </> "deadlines.l4", "--contract", contract, "--fixed-now", now]
            code `shouldBe` ExitFailure 2
            out `shouldSatisfy` (("time runs out on pay, in 1 state: " <> why) `isInfixOf`)
            Output lcode lout _ <- runL4 bin ["lts", imported </> "deadlines.l4", "--contract", contract, "--fixed-now", now]
            lcode `shouldBe` ExitSuccess
            lout `shouldSatisfy` (("time runs out on Alice MUST pay \8212 " <> why) `isInfixOf`)

    let sectionWhy = "the action reads `the price`, a section GIVEN, which a WITH can supply, so the act is known only in a run and the what-if cannot try it"
        ruleWhy = "the action reads `the total`, which reads `the price`, a section GIVEN, which a WITH can supply, so the act is known only in a run and the what-if cannot try it"
    forM_
      [ ("the deal", "PARTY Alice MUST pay `the price`", "pay OF `the price`", sectionWhy)
      , ("the deal through a rule", "PARTY Alice MUST pay (`the total` OF `the price`)", "pay OF (`the total` OF `the price`)", ruleWhy)
      , ("the plain deal", "PARTY Alice MUST pay `the price`", "pay OF `the price`", sectionWhy)
      ] \ (contract, residual, act, why) ->
        it ("explore-actions/section-given.l4: " <> contract <> ", an act reading a section GIVEN that a WITH elsewhere in the module names, is untried and not replayed") $ do
          Output code out _ <- runL4 bin ["explore", actions </> "section-given.l4", "--contract", contract]
          code `shouldBe` ExitFailure 2
          out `shouldSatisfy` (("UNTRIED 1: " <> residual <> " (" <> why <> ")") `isInfixOf`)
          out `shouldSatisfy` ("0 acts passed over" `isInfixOf`)
          out `shouldNotSatisfy` ("Internal error" `isInfixOf`)
          Output lcode lout _ <- runL4 bin ["lts", actions </> "section-given.l4", "--contract", contract]
          lcode `shouldBe` ExitSuccess
          lout `shouldSatisfy` (("Alice does " <> act <> " \8212 " <> why) `isInfixOf`)
          lout `shouldNotSatisfy` ("it is not the act awaited" `isInfixOf`)
          lout `shouldNotSatisfy` ("Internal error" `isInfixOf`)

    -- card S1 of Explore Deadline Rulings: nothing in the file names the GIVEN
    -- with a WITH, so nothing supplies it and the act is known only in a run:
    -- untried, with its reason, and no pay edge is drawn; through a rule likewise
    it "explore-actions/section-default.l4: an act that reads a section GIVEN no WITH names is untried, with its reason" $ do
      let why = "the action reads `the price`, a section GIVEN, which a WITH can supply, so the act is known only in a run and the what-if cannot try it"
      Output code out _ <- runL4 bin ["explore", actions </> "section-default.l4", "--contract", "the plain deal"]
      code `shouldBe` ExitFailure 2
      out `shouldSatisfy` (("UNTRIED 1: PARTY Alice MUST pay `the price` (" <> why <> ")") `isInfixOf`)
      out `shouldSatisfy` ("0 acts passed over" `isInfixOf`)
      out `shouldNotSatisfy` ("DOES pay" `isInfixOf`)
      Output lcode lout _ <- runL4 bin ["lts", actions </> "section-default.l4", "--contract", "the plain deal"]
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` (("Alice does pay OF `the price` \8212 " <> why) `isInfixOf`)

    it "explore-actions/section-default.l4: an act that reaches a section GIVEN through a rule is still untried, with its reason" $ do
      let why = "the action reads `the total`, which reads `the price`, a section GIVEN, which a WITH can supply, so the act is known only in a run and the what-if cannot try it"
      Output code out _ <- runL4 bin ["explore", actions </> "section-default.l4", "--contract", "the plain deal through a rule"]
      code `shouldBe` ExitFailure 2
      out `shouldSatisfy` (("UNTRIED 1: PARTY Alice MUST pay (`the total` OF `the price`) (" <> why <> ")") `isInfixOf`)
      out `shouldNotSatisfy` ("Internal error" `isInfixOf`)
      Output lcode lout _ <- runL4 bin ["lts", actions </> "section-default.l4", "--contract", "the plain deal through a rule"]
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` (("Alice does pay OF (`the total` OF `the price`) \8212 " <> why) `isInfixOf`)

    -- decided by Claude 2026-11-30, pending Meng's review: two sections that
    -- declare a GIVEN of one spelling, and a WITH that names it, keep both
    -- reads untried; a match by suppliesBinder alone read one at its default
    it "explore-actions/section-siblings.l4: a WITH naming a spelling two sections declare keeps the act untried, where the run is fulfilled by the supplied amount" $ do
      let why = "the action reads `foo`, a section GIVEN, which a WITH can supply, so the act is known only in a run and the what-if cannot try it"
      Output code out _ <- runL4 bin ["explore", actions </> "section-siblings.l4", "--contract", "the deal"]
      code `shouldBe` ExitFailure 2
      out `shouldSatisfy` (("UNTRIED 1: PARTY Alice MUST pay foo (" <> why <> ")") `isInfixOf`)
      out `shouldSatisfy` ("0 acts passed over" `isInfixOf`)
      out `shouldNotSatisfy` ("DOES pay" `isInfixOf`)
      Output lcode lout _ <- runL4 bin ["lts", actions </> "section-siblings.l4", "--contract", "the deal"]
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` (("Alice does pay OF foo \8212 " <> why) `isInfixOf`)
      lout `shouldNotSatisfy` ("it is not the act awaited" `isInfixOf`)
      -- the run, with the second section's foo written as 40 at the call: pay 40 is FULFILLED; pay 30 is passed over
      Output rcode rout _ <- runL4 bin ["run", actions </> "section-siblings.l4"]
      rcode `shouldBe` ExitSuccess
      runResults rout `shouldBe` ["FULFILLED", "OPEN"]

    -- the importing file cannot supply an imported section GIVEN, so the
    -- reason says whose it is. Nothing in readers.l4 or in this file names
    -- `rate` with a WITH, so (card S1, Explore Deadline Rulings, option B, ruled by Meng
    -- 2026-11-29) nothing supplies it, a direct read is untried, as it is
    -- through a rule, and the reason names the file
    it "explore-imported/section-act.l4: an act reading an imported section GIVEN that no WITH names is untried, and the reason names its file" $ do
      let why = "the action reads `rate`, a section GIVEN of readers.l4, which a WITH can supply only inside that file, so the act is known only in a run and the what-if cannot try it"
      Output code out _ <- runL4 bin ["explore", imported </> "section-act.l4", "--contract", "direct"]
      code `shouldBe` ExitFailure 2
      out `shouldSatisfy` (("UNTRIED 1: PARTY Alice MUST pay rate (" <> why <> ")") `isInfixOf`)
      out `shouldSatisfy` ("0 acts passed over" `isInfixOf`)
      out `shouldNotSatisfy` ("DOES pay" `isInfixOf`)
      Output lcode lout _ <- runL4 bin ["lts", imported </> "section-act.l4", "--contract", "direct"]
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` (("Alice does pay OF rate \8212 " <> why) `isInfixOf`)

    it "explore-imported/section-act.l4: an act reaching an imported section GIVEN through a rule is untried, and the reason names its file" $ do
      let why = "the action reads `the window`, which reads `rate`, a section GIVEN of readers.l4, which a WITH can supply only inside that file, so the act is known only in a run and the what-if cannot try it"
      Output code out _ <- runL4 bin ["explore", imported </> "section-act.l4", "--contract", "via rule"]
      code `shouldBe` ExitFailure 2
      out `shouldSatisfy` (("UNTRIED 1: PARTY Alice MUST pay `the window` (" <> why <> ")") `isInfixOf`)
      out `shouldNotSatisfy` ("Internal error" `isInfixOf`)

    -- card S1 of Explore Deadline Rulings, option B: the scan for a WITH that names the GIVEN is of
    -- every module the file imports. The run of section-supplied.l4 is
    -- FULFILLED by pay 20, which supplier.l4 supplies; without the scan of
    -- the imports the act is tried as pay 30 and passed over, exit 0
    forM_
      [ ("section-supplied.l4", "imported deal", ["FULFILLED", "OPEN"], "pay `the price`")
      , ("hop-a.l4", "far deal", [], "pay `the price`") ] \ (f, contract, results, act) ->
        it ("explore-imported/" <> f <> ": a WITH in a module the file imports, " <> (if f == "hop-a.l4" then "two imports away and in a rule nothing reaches" else "in the rule the contract names") <> ", keeps the act untried") $ do
          let why = "the action reads `the price`, a section GIVEN of " <> (if f == "hop-a.l4" then "hop-c.l4" else "supplier.l4") <> ", which a WITH can supply only inside that file, so the act is known only in a run and the what-if cannot try it"
          Output code out _ <- runL4 bin ["explore", imported </> f, "--contract", contract]
          code `shouldBe` ExitFailure 2
          out `shouldSatisfy` (("UNTRIED 1: PARTY Alice MUST " <> act <> " (" <> why <> ")") `isInfixOf`)
          out `shouldNotSatisfy` ("Internal error" `isInfixOf`)
          out `shouldNotSatisfy` ("DOES pay" `isInfixOf`)
          Output lcode lout _ <- runL4 bin ["lts", imported </> f, "--contract", contract]
          lcode `shouldBe` ExitSuccess
          lout `shouldSatisfy` (("Alice does pay OF `the price` \8212 " <> why) `isInfixOf`)
          lout `shouldNotSatisfy` ("it is not the act awaited" `isInfixOf`)
          -- the run, where the file has a directive over it: FULFILLED by the one amount, not by the other
          unless (null results) $ do
            Output rcode rout _ <- runL4 bin ["run", imported </> f]
            rcode `shouldBe` ExitSuccess
            runResults rout `shouldBe` results

    -- review of legalese/l4-ide#881: the uri of a file whose name has a space
    -- or a letter outside ASCII is percent-encoded, and the name an IMPORT is
    -- written with is compared with the file decoded.
    -- A WITH inside such an import keeps the act untried,
    -- and the reason names the file as it is written, not encoded
    forM_ [ ("odd-space-supplied.l4", "my lib supplied.l4"), ("odd-accent-supplied.l4", "caf\233 supplied.l4") ] \ (f, file) ->
      it ("explore-imported/" <> f <> ": a WITH in an import whose name is not plain ASCII keeps the act untried, and the reason names the file as written") $ do
        let why = "the action reads `the price`, a section GIVEN of " <> file <> ", which a WITH can supply only inside that file, so the act is known only in a run and the what-if cannot try it"
        Output code out _ <- runL4 bin ["explore", imported </> f, "--contract", "imported deal"]
        code `shouldBe` ExitFailure 2
        out `shouldSatisfy` (("UNTRIED 1: PARTY Alice MUST pay `the price` (" <> why <> ")") `isInfixOf`)
        out `shouldNotSatisfy` ("DOES pay" `isInfixOf`)
        Output lcode lout _ <- runL4 bin ["lts", imported </> f, "--contract", "imported deal"]
        lcode `shouldBe` ExitSuccess
        lout `shouldSatisfy` (("Alice does pay OF `the price` \8212 " <> why) `isInfixOf`)
        -- the run: FULFILLED by the one amount, not by the other
        Output rcode rout _ <- runL4 bin ["run", imported </> f]
        rcode `shouldBe` ExitSuccess
        runResults rout `shouldBe` ["FULFILLED", "OPEN"]

    forM_
      [ ("applied", "PARTY Alice MUST pay (f OF 3)", "pay OF (f OF 3)", "the action applies `f`, a function local to the rule, which the what-if cannot supply")
      , ("where positional", "PARTY Alice MUST pay (twice OF 3)", "pay OF (twice OF 3)", "the action applies `twice`, a function local to the rule, which the what-if cannot supply")
      , ("where named", "PARTY Alice MUST pay (twice WITH y IS 3)", "pay OF (twice WITH y IS 3)", "the action applies `twice`, a function local to the rule, which the what-if cannot supply")
      ] \ (contract, residual, act, why) ->
        it ("explore-actions/local-function.l4: " <> contract <> ", an act naming a local, is untried with the what-if's own reason") $ do
          Output code out _ <- runL4 bin ["explore", actions </> "local-function.l4", "--contract", contract]
          code `shouldBe` ExitFailure 2
          out `shouldSatisfy` (("UNTRIED 1: " <> residual <> " (" <> why <> ")") `isInfixOf`)
          out `shouldNotSatisfy` ("Internal error" `isInfixOf`)
          Output lcode lout _ <- runL4 bin ["lts", actions </> "local-function.l4", "--contract", contract]
          lcode `shouldBe` ExitSuccess
          lout `shouldSatisfy` (("Alice does " <> act <> " \8212 " <> why) `isInfixOf`)
          lout `shouldNotSatisfy` ("Internal error" `isInfixOf`)

    -- legalese/l4-ide#1415: a name the rule was handed (`plain`) or defines (`where plain`) is read back,
    -- so the act is tried with its value, as the party of an obligation is
    forM_ ["plain", "where plain"] \ contract ->
      it ("explore-actions/local-function.l4: " <> contract <> ", an act naming a value the rule was handed or defines, is read back and tried with the value") $ do
        Output code out _ <- runL4 bin ["explore", actions </> "local-function.l4", "--contract", contract]
        code `shouldBe` ExitSuccess
        out `shouldSatisfy` ("  s0 -> s1  PARTY Alice DOES pay OF 6" `isInfixOf`)
        out `shouldSatisfy` ("nothing untried" `isInfixOf`)
        Output lcode lout _ <- runL4 bin ["lts", actions </> "local-function.l4", "--contract", contract]
        lcode `shouldBe` ExitSuccess
        lout `shouldSatisfy` ("Alice does pay OF 6 now (at 0)" `isInfixOf`)
        lout `shouldNotSatisfy` ("the what-if cannot choose" `isInfixOf`)

    it "explore-actions/bound-input.l4: an act that binds one operand and names an input in another is tried for each member of the set, with the input's value" $ do
      Output code out _ <- runL4 bin ["explore", actions </> "bound-input.l4"]
      code `shouldBe` ExitSuccess
      out `shouldSatisfy` ("  s0 -> s1  PARTY Alice DOES buy OF big, 1000" `isInfixOf`)
      out `shouldSatisfy` ("  s0 -> s1  PARTY Alice DOES buy OF small, 1000" `isInfixOf`)
      out `shouldSatisfy` ("nothing untried" `isInfixOf`)
      Output lcode lout _ <- runL4 bin ["lts", actions </> "bound-input.l4"]
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` ("Alice does buy OF kind, 1000, with any `kind` now (at 0)" `isInfixOf`)

    -- the file of main's #1410, carried over: the list and the explorer read an act that names an input
    -- of the rule alike, and leave the same acts untried (legalese/l4-ide#1415)
    it "lts/act-input.l4: an act that names an input of the rule is tried with its value, by the explorer and by the list alike" $ do
      let file = "examples" </> "lts" </> "act-input.l4"
      Output code out _ <- runL4 bin ["explore", file]
      code `shouldBe` ExitFailure 2
      forM_
        [ "sale OF 1000, explored from its outset at 0: 4 states, 6 transitions"
        , "  s0 -> s1  PARTY buyer DOES pay OF 1000"
        , "  s2 -> s1  PARTY buyer DOES pay OF 1050"
        , "sale OF (10 TIMES 100), explored from its outset at 0: 4 states, 6 transitions"
        , "`one act` OF (deliver OF \"one car\"), explored from its outset at 0: 3 states, 4 transitions"
        , "  s0 -> s1  PARTY seller DOES deliver OF \"one car\""
        , "`not below` OF 1000, explored from its outset at 0: 5 states, 8 transitions"
        , "  s0 -> s1  PARTY seller DOES pay OF 1000"
        ] \ l -> out `shouldSatisfy` (l `isInfixOf`)
      -- what neither can try: a function the rule defines, an input the #TRACE leaves unknown
      out `shouldSatisfy` ("UNTRIED 1: PARTY buyer MUST pay (`with the fee` OF price) (the action applies `with the fee`, a function local to the rule, which the what-if cannot supply)" `isInfixOf`)
      out `shouldSatisfy` ("UNTRIED 2: PARTY buyer MUST pay (price TIMES (105 %)) (the action binds `price`, which the what-if cannot choose); PARTY buyer MUST pay price (the action binds `price`, which the what-if cannot choose)" `isInfixOf`)
      Output lcode lout _ <- runL4 bin ["lts", file]
      lcode `shouldBe` ExitSuccess
      forM_
        [ "buyer does pay OF 1000 now (at 0)"
        , "buyer does pay OF 1050 now (at 31)"
        , "seller does deliver OF \"one car\" now (at 0)"
        , "    - buyer does pay OF (`with the fee` OF 1000) \8212 the action applies `with the fee`, a function local to the rule, which the what-if cannot supply"
        , "    - buyer does pay OF price \8212 the action binds `price`, which the what-if cannot choose"
        , "    - buyer does pay OF (1 DIVIDED BY 0) \8212 the value of price could not be worked out; the evaluator says: Division by zero in the operation: DIVIDED BY"
        ] \ l -> lout `shouldSatisfy` (l `isInfixOf`)

    -- the explorer keeps what it worked out under the expression's text and the numbers in it
    it "explore-actions/cached-values.l4: acts whose values print alike are not taken for one another (legalese/l4-ide#1415)" $ do
      Output code out _ <- runL4 bin ["explore", actions </> "cached-values.l4", "--max-depth", "45"]
      code `shouldBe` ExitFailure 3
      out `shouldSatisfy` ("approach OF 0, explored from its outset at 0: 47 states, 91 transitions" `isInfixOf`)
      out `shouldSatisfy` ("nothing untried; 0 acts passed over" `isInfixOf`)
      -- the edges say which act was tried, and no number is written that prints as another
      out `shouldSatisfy` ("PARTY buyer DOES pay OF (13 DIVIDED BY 27)" `isInfixOf`)
      out `shouldNotSatisfy` ("0.4444" `isInfixOf`)

    -- the review of legalese/l4-ide#1415: what is not known is not what failed, and a name of another rule's environment is not one the list can see
    it "explore-actions/assumed-value.l4: a price that holds an assumed term is tried with its expression, and the contract fulfils it (not refused as a failure is)" $ do
      Output lcode lout _ <- runL4 bin ["lts", actions </> "assumed-value.l4"]
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` ("buyer does pay OF (`agreed price` PLUS 1) now (at 0) \8594 fulfilled" `isInfixOf`)
      lout `shouldSatisfy` ("buyer does pay OF (`the fee for` OF 3) now (at 0) \8594 fulfilled" `isInfixOf`)
      lout `shouldNotSatisfy` ("could not be worked out" `isInfixOf`)

    forM_ ["nested-local.l4", "nested-date.l4"] \ file ->
      it ("explore-actions/" <> file <> ": a name of another rule's environment keeps the sentence it had, and is never tried into an internal error") $ do
        Output lcode lout _ <- runL4 bin ["lts", actions </> file]
        lcode `shouldBe` ExitSuccess
        lout `shouldNotSatisfy` ("Internal error" `isInfixOf`)
        lout `shouldSatisfy` ("the action binds `" `isInfixOf`)
        Output code sout _ <- runL4 bin ["explore", actions </> file]
        code `shouldBe` ExitFailure 2
        sout `shouldNotSatisfy` ("Internal error" `isInfixOf`)

    it "explore-actions/bound-failing.l4: an act that binds a variable and names an input that fails is refused once, on one line" $ do
      Output code sout _ <- runL4 bin ["explore", actions </> "bound-failing.l4"]
      code `shouldBe` ExitFailure 2
      -- one line: the Coverage line of the first graph has it whole
      [ l | l <- lines sout, "Coverage:" `isPrefixOf` l, "UNTRIED 1: PARTY buyer MUST settle price how (the value of price could not be worked out; the evaluator says: Division by zero in the operation: DIVIDED BY)" `isInfixOf` l ] `shouldSatisfy` ((== 1) . length)

    it "explore-actions/inexact-value.l4: a value with no terminating decimal is listed as the sum it came to, and one that terminates as the number" $ do
      Output code out _ <- runL4 bin ["explore", actions </> "inexact-value.l4"]
      code `shouldBe` ExitSuccess
      out `shouldSatisfy` ("  s0 -> s1  PARTY buyer DOES pay OF (2 DIVIDED BY 7)" `isInfixOf`)
      out `shouldSatisfy` ("  s0 -> s1  PARTY buyer DOES pay OF 0.3" `isInfixOf`)
      Output lcode lout _ <- runL4 bin ["lts", actions </> "inexact-value.l4"]
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` ("buyer does pay OF (2 DIVIDED BY 7) now (at 0)" `isInfixOf`)
      lout `shouldSatisfy` ("buyer does pay OF 0.3 now (at 0)" `isInfixOf`)

    -- the recheck of the third commit: the party is written as the act is, and a printed path replays
    it "explore-actions/party-inexact.l4: a party with a number that has no terminating decimal is written as the division, and the printed path is fulfilled" $ do
      Output code out _ <- runL4 bin ["explore", actions </> "party-inexact.l4"]
      code `shouldBe` ExitSuccess
      out `shouldSatisfy` ("  s0 -> s1  PARTY buyer OF (1 DIVIDED BY 3) DOES pay OF 5" `isInfixOf`)
      out `shouldNotSatisfy` ("PARTY buyer OF 0.3333333333333333 DOES" `isInfixOf`)
      Output lcode lout _ <- runL4 bin ["lts", actions </> "party-inexact.l4"]
      lcode `shouldBe` ExitSuccess
      lout `shouldSatisfy` ("buyer OF (1 DIVIDED BY 3) does pay OF 5 now (at 0)" `isInfixOf`)
      lout `shouldSatisfy` ("Standing: FULFILLED" `isInfixOf`)

    it "explore-actions/own-function-foreign-input.l4: an act that applies the rule's own function to an input handed another rule's function is refused for the function, not the input" $ do
      Output code out _ <- runL4 bin ["lts", actions </> "own-function-foreign-input.l4"]
      code `shouldBe` ExitSuccess
      out `shouldSatisfy` ("the action applies `plus tax`, a function local to the rule" `isInfixOf`)
      out `shouldNotSatisfy` ("the action binds `price`" `isInfixOf`)
      out `shouldNotSatisfy` ("Internal error" `isInfixOf`)

    it "lts-same-norm/sized.l4: two obligations of one rule that differ in an amount are each listed with their own amount, as owed and as the next deadline (legalese/l4-ide#1166)" $ do
      Output code out _ <- runL4 bin ["lts", sameNorm </> "sized.l4"]
      code `shouldBe` ExitSuccess
      out `shouldSatisfy` ("    - alice MUST pay OF 7 \8212 due by 10 (9 from now)" `isInfixOf`)
      out `shouldSatisfy` ("    - alice MUST pay OF 9 \8212 due by 10 (9 from now)" `isInfixOf`)
      out `shouldSatisfy` ("Next deadline: 10 (alice: pay OF 7; alice: pay OF 9)" `isInfixOf`)
      Output jcode jout _ <- runL4 bin ["lts", sameNorm </> "sized.l4", "--json"]
      jcode `shouldBe` ExitSuccess
      jout `shouldSatisfy` ("\"pay OF 7\"" `isInfixOf`)
      jout `shouldSatisfy` ("\"pay OF 9\"" `isInfixOf`)

    it "explore-actions/section-party.l4: a party a section GIVEN names, supplied by a WITH, still explores to the act the run takes" $ do
      Output code out _ <- runL4 bin ["explore", actions </> "section-party.l4", "--contract", "the deal"]
      code `shouldBe` ExitSuccess
      out `shouldSatisfy` ("the deal, explored from its outset at 0: 3 states, 4 transitions" `isInfixOf`)
      out `shouldSatisfy` ("  s0 -> s1  PARTY Bob DOES pay" `isInfixOf`)

    -- legalese/l4-ide#1255: a party written in place as a call on a section GIVEN that a WITH
    -- supplies was worked out in the module, outside the run, so the act it tried could be
    -- another party's, and the run's own was left out with "nothing untried" and exit 0
    let inPlaceWhy = "the party reads `the payer`, a section GIVEN, which a WITH can supply, so it is worked out only in a run and the act cannot be tried here"
        libWhy = "a section GIVEN of section-party-supplied-lib.l4, which a WITH can supply only inside that file, so it is worked out only in a run and the act cannot be tried here"
    forM_
      [ ("the deal", "a party written in place as a call on a section GIVEN that a WITH supplies", inPlaceWhy)
      , ("the deal through a rule", "a party that is a rule's call on a section GIVEN that a WITH supplies", inPlaceWhy)
      ] \ (contract, what, why) ->
      it ("explore-actions/section-party-in-place.l4: " <> contract <> ", " <> what <> ", is untried and not worked out in the module") $ do
        Output code out _ <- runL4 bin ["explore", actions </> "section-party-in-place.l4", "--contract", contract]
        code `shouldBe` ExitFailure 2
        out `shouldSatisfy` (("UNTRIED 1: pay (" <> why <> ")") `isInfixOf`)
        out `shouldSatisfy` ("0 acts passed over" `isInfixOf`)
        out `shouldNotSatisfy` ("nothing untried" `isInfixOf`)
        out `shouldNotSatisfy` ("DOES pay" `isInfixOf`)
        out `shouldNotSatisfy` ("Internal error" `isInfixOf`)
    it "explore-actions/section-party-in-place.l4: l4 lts at the position after the ask says the payment could not be tried, not that it is not the party's to do" $ do
      Output code out _ <- runL4 bin ["lts", actions </> "section-party-in-place.l4"]
      code `shouldBe` ExitSuccess
      out `shouldSatisfy` (("other OF `the payer` does pay \8212 " <> inPlaceWhy) `isInfixOf`)
      out `shouldNotSatisfy` ("it is not this party's to do" `isInfixOf`)
    forM_
      [ ("the forced deal", "where the contract has worked the GIVEN out", "PARTY other OF Bob DOES pay")
      , ("the unsupplied deal", "a party that is a GIVEN that no WITH names", "PARTY `the unnamed payer` DOES pay")
      ] \ (contract, what, edge) ->
      it ("explore-actions/section-party-in-place.l4: " <> contract <> ", " <> what <> ", is still tried") $ do
        Output code out _ <- runL4 bin ["explore", actions </> "section-party-in-place.l4", "--contract", contract]
        code `shouldBe` ExitSuccess
        out `shouldSatisfy` ("nothing untried" `isInfixOf`)
        out `shouldSatisfy` (edge `isInfixOf`)
    forM_
      [ ("main via lib deal", "the imported contract that the import supplies with a WITH", "1", "the party reads `the lib payer`, " <> libWhy)
      , ("main in place", "an in-place party that reads the imported GIVEN, which a WITH in the import names in a rule this file never reaches", "2", "the party reads `the lib payer`, " <> libWhy)
      , ("main through lib rule", "a party that names an imported rule that reads the imported GIVEN, which a WITH in the import names", "2", "the party reads `lib other payer`, which reads `the lib payer`, " <> libWhy)
      ] \ (contract, what, untried, why) ->
      -- the two that read the GIVEN outside the lib's own WITH also leave the deadline of
      -- their ask untried: nothing in this file supplies `the lib payer` for it
      it ("explore-imported/section-party-supplied-main.l4: " <> contract <> ", " <> what <> ", is untried") $ do
        Output code out _ <- runL4 bin ["explore", imported </> "section-party-supplied-main.l4", "--contract", contract]
        code `shouldBe` ExitFailure 2
        out `shouldSatisfy` (("UNTRIED " <> untried <> ": pay (" <> why <> ")") `isInfixOf`)
        out `shouldNotSatisfy` ("nothing untried" `isInfixOf`)
        out `shouldNotSatisfy` ("Internal error" `isInfixOf`)

  -- legalese/l4-ide#1433: `l4 lts` and `l4 explore` work an input out before any event has made the contract look at it,
  -- for an act that names it (legalese/l4-ide#1415) and for a deadline written as a name, and a loop in one held many
  -- gigabytes under the step limit alone. Each runs under `--max-memory-mb 300` here, which takes under a second;
  -- one test runs under the default, which takes a few seconds and about 2.3 GB.
  describe "--max-memory-mb: an input that never ends, worked out before any event (#1433)" $ do
    let stoppedAt mb = "I stopped evaluating: it used more than " <> mb <> " MB of memory."
        howToRaise = "l4 prove, l4 lts and l4 explore take --max-memory-mb N to change the limit, and --max-memory-mb none to remove it."
        oneLine = unwords . words
    it "explore-memory/price.l4: an act whose price never ends is not tried, with the evaluator's reason and how to raise the limit; the list exits 0, the graph is drawn and the explorer exits 2" $ do
      Output code out _ <- runL4 bin ["lts", memory </> "price.l4", "--max-memory-mb", "300"]
      code `shouldBe` ExitSuccess
      oneLine out `shouldSatisfy` (("buyer does pay OF (spin OF 0) \8212 the value of price could not be worked out; the evaluator says: " <> stoppedAt "300" <> " A function that calls itself with new inputs and never ends can do that. " <> howToRaise) `isInfixOf`)
      out `shouldSatisfy` ("buyer MUST pay OF (spin OF 0) \8212 due by 10 (10 from now)" `isInfixOf`)
      Output ecode eout _ <- runL4 bin ["explore", memory </> "price.l4", "--max-memory-mb", "300"]
      ecode `shouldBe` ExitFailure 2
      eout `shouldSatisfy` ("2 states, 2 transitions" `isInfixOf`)
      oneLine eout `shouldSatisfy` (("PARTY buyer MUST pay price, in 1 state: the value of price could not be worked out; the evaluator says: " <> stoppedAt "300") `isInfixOf`)
      oneLine eout `shouldSatisfy` (howToRaise `isInfixOf`)

    it "explore-memory/deadline.l4: the act that makes the contract work a deadline out is not tried, as an act whose price never ends is" $ do
      Output code out _ <- runL4 bin ["lts", memory </> "deadline.l4", "--max-memory-mb", "300"]
      code `shouldBe` ExitSuccess
      oneLine out `shouldSatisfy` (("buyer does pay OF 5 now (at 0) \8212 " <> stoppedAt "300") `isInfixOf`)
      oneLine out `shouldSatisfy` (howToRaise `isInfixOf`)
      Output ecode eout _ <- runL4 bin ["explore", memory </> "deadline.l4", "--max-memory-mb", "300"]
      ecode `shouldBe` ExitFailure 2
      oneLine eout `shouldSatisfy` (("PARTY buyer DOES pay OF 5, in 1 state: " <> stoppedAt "300") `isInfixOf`)

    it "explore-memory/closed.l4: a closed deadline that never ends is listed as one that could not be worked out (exit 0), and the explorer refuses the contract (exit 1)" $ do
      Output code out _ <- runL4 bin ["lts", memory </> "closed.l4", "--max-memory-mb", "300"]
      code `shouldBe` ExitSuccess
      oneLine out `shouldSatisfy` (("working out the WITHIN failed (" <> stoppedAt "300") `isInfixOf`)
      out `shouldSatisfy` ("Next deadline: not known here" `isInfixOf`)
      Output ecode eout eerr <- runL4 bin ["explore", memory </> "closed.l4", "--max-memory-mb", "300"]
      ecode `shouldBe` ExitFailure 1
      oneLine (eout <> eerr) `shouldSatisfy` (("the evaluator stopped at a limit working out a deadline: " <> stoppedAt "300") `isInfixOf`)

    it "explore-memory/after-another.l4: the limit is for each evaluation: a price that is stopped alone is stopped after another that ended" $ do
      Output code out _ <- runL4 bin ["lts", memory </> "after-another.l4", "--max-memory-mb", "400"]
      code `shouldBe` ExitSuccess
      oneLine out `shouldSatisfy` (("buyer does pay OF (build OF 300000, (LIST )) \8212 the value of price could not be worked out; the evaluator says: " <> stoppedAt "400") `isInfixOf`)
      oneLine out `shouldNotSatisfy` ("build OF 200000, (LIST )) \8212 the value of price could not be worked out" `isInfixOf`)

    it "explore-memory/price.l4: the limit is on without a flag, at 2048 MB" $ do
      Output code out _ <- runL4 bin ["lts", memory </> "price.l4"]
      code `shouldBe` ExitSuccess
      oneLine out `shouldSatisfy` (("the evaluator says: " <> stoppedAt "2048") `isInfixOf`)

    it "a limit that is no whole number above 0 or none is refused, and both commands say the default in --help" $ do
      forM_ ["lts", "explore"] \ cmd -> do
        Output code _ err <- runL4 bin [cmd, memory </> "price.l4", "--max-memory-mb", "0"]
        code `shouldNotBe` ExitSuccess
        err `shouldSatisfy` ("expected a whole number above 0, or none, got \"0\"" `isInfixOf`)
        Output hcode help _ <- runL4 bin [cmd, "--help"]
        hcode `shouldBe` ExitSuccess
        oneLine help `shouldSatisfy` ("--max-memory-mb MB|none" `isInfixOf`)
        oneLine help `shouldSatisfy` ("(default: 2048)" `isInfixOf`)

    it "explore-actions/bound-input.l4: an ordinary run is not stopped by a limit of 100 MB, and `none` removes the limit" $ do
      forM_ [["--max-memory-mb", "100"], ["--max-memory-mb", "none"]] \ flags -> do
        Output code out _ <- runL4 bin (["lts", actions </> "bound-input.l4"] <> flags)
        code `shouldBe` ExitSuccess
        out `shouldNotSatisfy` ("I stopped evaluating" `isInfixOf`)
        Output ecode eout _ <- runL4 bin (["explore", actions </> "bound-input.l4"] <> flags)
        ecode `shouldBe` ExitSuccess
        eout `shouldNotSatisfy` ("I stopped evaluating" `isInfixOf`)
  where
    liveness =
      [ "--eventually", "Alice has bought or stopped"
      , "--eventually", "one dinner is bought", "--if-always", "the ledger is open"
      , "--eventually", "Bob has bought" ]

-- | An exploration's text with what spells the deadline left out: the
-- contract's name on the first line, and the residuals, which print the
-- WITHIN as written.
exploreTwin :: String -> [String]
exploreTwin out = case lines out of
  (h : rest) -> dropWhile (/= ',') h : filter (not . residualLine) rest
  []         -> []
  where
    residualLine = \ case
      ' ' : ' ' : 'r' : d : _ -> isDigit d
      _                       -> False

-- | A list's text with what spells the deadline left out: the header, which
-- names the contract, and what follows the due date on an owed line.
ltsTwin :: String -> [String]
ltsTwin out = map dueLine (drop 1 (lines out))
  where
    dueLine l = case breakOn "\8212 due by " l of
      Just (pre, post) -> pre <> "\8212 due by " <> takeWhile (/= ' ') post
      Nothing -> case breakOn "\8212 due " l of
        Just (pre, _) -> pre <> "\8212 due"
        Nothing       -> l
    breakOn pat s = case [ (take i s, drop (i + length pat) s) | (i, t) <- zip [0 :: Int ..] (tails s), pat `isPrefixOf` t ] of
      (x : _) -> Just x
      []      -> Nothing
