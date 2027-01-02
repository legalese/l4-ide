-- | Black-box tests of @l4 verify@: the findings of each decision, read from
-- the JSON report where it carries them and from targeted lines of the text
-- report where it does not.
module CliTest.Verify (spec, fixtures) where

import Control.Monad (forM_, guard, unless)
import Data.Aeson (Value (..))
import qualified Data.Aeson.KeyMap as KeyMap
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, nub, sort)
import Data.Maybe (isJust)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common
import CliTest.Report hiding (fixtures)

verifyFixture :: String -> FilePath
verifyFixture n = fixtureDir </> "verify" </> (n <> ".l4")

fixtures :: [FilePath]
fixtures = map (verifyFixture . fst) (verifyFindingsTable <> comparedFindingsTable)

spec :: FilePath -> Spec
spec bin = describe "l4 verify" $ do
  let run = runner bin
      l4 = run Nothing
      verifyJson args = jsonRun run ("verify" : "--json" : args)
      withoutSolver check = withSystemTempDirectory "l4-verify-no-solver" \dir -> do
        env <- filter ((/= "Z3_EXE") . fst) <$> envWithPath dir
        check (runL4WithEnv (Just env) bin)

  it "reports no findings on a clean module and exits 0" $ do
    (code, sout, serr) <- l4 ["verify", verifyFixture "clean"]
    code `shouldBe` ExitSuccess
    unless ("2 decisions checked: no findings" `isInfixOf` sout) $
      expectationFailure ("expected a summary with no findings\n" ++ sout ++ serr)

  it "--format json is --json, and --format text is the default" $ do
    (_, byFlag, _) <- l4 ["verify", "--json", verifyFixture "clean"]
    (_, byFormat, _) <- l4 ["verify", "--format", "json", verifyFixture "clean"]
    byFormat `shouldBe` byFlag
    (_, plain, _) <- l4 ["verify", verifyFixture "clean"]
    (_, asText, _) <- l4 ["verify", "--format", "text", verifyFixture "clean"]
    asText `shouldBe` plain

  it "--format refuses a format it does not have, and --json beside --format text" $ do
    (code, _, serr) <- l4 ["verify", "--format", "xml", verifyFixture "clean"]
    code `shouldNotBe` ExitSuccess
    serr `shouldSatisfy` ("Invalid format: xml (expected text|json)" `isInfixOf`)
    (both, _, berr) <- l4 ["verify", "--json", "--format", "text", verifyFixture "clean"]
    both `shouldBe` ExitFailure 1
    berr `shouldSatisfy` ("different formats" `isInfixOf`)

  it "-o and --output write the report to the file, and nothing to standard output" $
    withSystemTempDirectory "l4-verify-out" \dir -> do
      (_, json, _) <- l4 ["verify", "--json", verifyFixture "clean"]
      (code, sout, _) <- l4 ["verify", "--format", "json", "--output", dir </> "v.json", verifyFixture "clean"]
      code `shouldBe` ExitSuccess
      sout `shouldBe` ""
      readFile (dir </> "v.json") `shouldReturn` json
      (_, text, _) <- l4 ["verify", "--color", "never", verifyFixture "clean"]
      (_, quiet, _) <- l4 ["verify", "--color", "always", "-o", dir </> "v.txt", verifyFixture "clean"]
      quiet `shouldBe` ""
      readFile (dir </> "v.txt") `shouldReturn` text

  it "--fixed-now is accepted, and refuses what is no time" $ do
    (code, _, _) <- l4 ["verify", "--fixed-now", "2026-01-31T00:00:00Z", verifyFixture "clean"]
    code `shouldBe` ExitSuccess
    (bad, _, _) <- l4 ["verify", "--fixed-now", "tomorrow", verifyFixture "clean"]
    bad `shouldNotBe` ExitSuccess

  -- A rule that may REFUSE is marked in the report and leaves the exit status alone, unless the switch is given.
  it "--fail-on-may-refuse fails on a rule that may refuse, analysed or not, and only then" $ do
    -- the third is analysed only without the bound, and the fourth has a finding,
    -- which is exit 2 without the switch and 1 with it
    forM_ [ (ExitSuccess, "verify-refuse-number.l4", []), (ExitSuccess, "verify-refuse-clauses.l4", [])
          , (ExitSuccess, "verify-refuse.l4", ["--max-nodes", "2"]), (ExitFailure 2, "verify-refuse-mixed.l4", []) ] \(without, file, opts) -> do
      let args = (fixtureDir </> file) : opts
      (plain, _, _) <- l4 ("verify" : args)
      (args, plain) `shouldBe` (args, without)
      (strict, sout, _) <- l4 ("verify" : "--fail-on-may-refuse" : args)
      (args, strict) `shouldBe` (args, ExitFailure 1)
      sout `shouldSatisfy` ("--fail-on-may-refuse is set, so the run fails." `isInfixOf`)
      (_, json, _) <- l4 ("verify" : "--fail-on-may-refuse" : "--json" : args)
      report <- decodeOrFail json
      field "ok" report `shouldBe` Just (Bool False)
      field "failOnMayRefuse" report `shouldBe` Just (Bool True)
    (clean, sout, _) <- l4 ["verify", "--fail-on-may-refuse", verifyFixture "clean"]
    clean `shouldBe` ExitSuccess
    sout `shouldNotSatisfy` ("is set, so the run fails" `isInfixOf`)

  -- the prelude's TBD stands for a rule not yet written, and does not fail the run
  it "--fail-on-may-refuse does not fail on a rule whose only refusal is TBD" $ do
    (strict, sout, _) <- l4 ["verify", "--fail-on-may-refuse", fixtureDir </> "verify-refuse-tbd-only.l4"]
    sout `shouldNotSatisfy` ("is set, so the run fails" `isInfixOf`)
    (plain, _, _) <- l4 ["verify", fixtureDir </> "verify-refuse-tbd-only.l4"]
    strict `shouldBe` plain

  it "states its bound in the report, not only in --help" $ withZ3 $ do
    (_, sout, _) <- l4 ["verify", verifyFixture "clean"]
    sout `shouldSatisfy` ("no findings is not a proof" `isInfixOf`)
    sout `shouldNotSatisfy` ("each condition stands alone here" `isInfixOf`)

  -- What the AND / OR / NOT of a rule shows is found without a solver, and the
  -- report says what is not.
  it "without a solver, finds what needs none, and says what it did not look at" $
    withoutSolver \alone -> do
      Output code sout _ <- alone ["verify", verifyFixture "cases"]
      code `shouldBe` ExitFailure 2
      sout `shouldSatisfy` ("2 findings in 2 decisions" `isInfixOf`)
      -- a WHEN is placed where what it matches is
      sout `shouldSatisfy` ("never reached  112:8  colour EQUALS red" `isInfixOf`)
      sout `shouldSatisfy` ("each condition stands alone here" `isInfixOf`)
      sout `shouldSatisfy` ("install z3, or set Z3_EXE" `isInfixOf`)
      Output _ json _ <- alone ["verify", "--json", verifyFixture "cases"]
      field "conditionsCompared" <$> decodeOrFail json `shouldReturn` Just (Bool False)

  it "names a rule that may REFUSE, with the reason, and counts it as no finding" $ withZ3 $ do
    (code, sout, _) <- l4 ["verify", "--decision", "may vote", verifyFixture "refuses"]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("`may vote` may REFUSE: minors are not covered" `isInfixOf`)
    (_, json) <- jsonRun run ["verify", "--json", verifyFixture "refuses"]
    (field "mayRefuse" =<< field "summary" json) `shouldBe` Just (Number 4)
    (_, none, _) <- l4 ["verify", verifyFixture "numbers"]
    none `shouldNotSatisfy` ("REFUSE" `isInfixOf`)

  -- TBD is a rule not yet written and no refusal (ruling R7): the rule that
  -- reads it is warned of, and analysed with it as one more condition
  it "warns of a rule that reads what is not written yet, apart from a refusal" $ withZ3 $ do
    (code, sout, _) <- l4 ["verify", verifyFixture "never-answers"]
    code `shouldBe` ExitSuccess
    sout `shouldSatisfy` ("`the levy is low` reaches a rule not yet written (TBD): TBD: this rule has not been written yet" `isInfixOf`)
    sout `shouldNotSatisfy` ("never answers" `isInfixOf`)
    sout `shouldSatisfy` ("`is in scope` may REFUSE: no size is below zero" `isInfixOf`)

  it "says where z3 gave up, and tries harder when it is told to" $ withZ3 $ do
    (_, sout, _) <- l4 ["verify", verifyFixture "together"]
    sout `shouldSatisfy` ("z3 could not say of 1 combination of conditions in `is a sum of cubes`" `isInfixOf`)
    sout `shouldSatisfy` ("(try --effort 10)" `isInfixOf`)
    (_, more, _) <- l4 ["verify", "--effort", "2", verifyFixture "together"]
    more `shouldSatisfy` ("(try --effort 20)" `isInfixOf`)
    (code, _, serr) <- l4 ["verify", "--effort", "0", verifyFixture "together"]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("--effort must be a positive whole number, not 0" `isInfixOf`)

  it "skips a rule that is too large once its definitions are put in place, in moments, and says so" $
    within 30 (run Nothing ["verify", verifyFixture "definitions-in-a-chain"]) \(code, sout, _) -> do
      code `shouldBe` ExitSuccess
      forM_ ["`the amount left`", "`has something left`"] \rule ->
        sout `shouldSatisfy` (("skipped " ++ rule ++ ": with its definitions put in place it has more than") `isInfixOf`)

  it "states the same bound in --help, where a caller reads it first" $ do
    (_, sout, _) <- l4 ["verify", "--help"]
    sout `shouldSatisfy` ("which of them can hold together" `isInfixOf`)
    sout `shouldSatisfy` ("--no-coalesce-atoms" `isInfixOf`)

  it "renders that bound as paragraphs, not as one reflowed wall" $ do
    (_, sout, _) <- l4 ["verify", "--help"]
    let heading = "WHAT A CLEAN RUN PROVES, AND WHAT IT DOES NOT"
    unless (any ((== heading) . dropWhile (== ' ')) (lines sout)) $
      expectationFailure ("the bound's heading should stand on its own line. Got:\n" ++ sout)

  it "emits a well-shaped JSON report with ok true on a clean module" $ do
    (code, env) <- verifyJson [verifyFixture "clean"]
    code `shouldBe` ExitSuccess
    field "ok" env `shouldBe` Just (Bool True)
    field "decisions" env `shouldSatisfy` isJust
    summaryInt "findings" env `shouldBe` Just 0

  it "exits 2 on a decision no assignment can satisfy, as unsat" $
    expectFinding run [verifyFixture "unsat"] "unsat"

  it "exits 2 on an OR limb that cannot hold where it sits, reported once" $ do
    expectFinding run [verifyFixture "dead-branch"] "dead-branch"
    -- the rule as written is walked too, for a redundant condition; reported
    -- from both walks, the dead branch would be here twice
    (_, env) <- verifyJson [verifyFixture "dead-branch"]
    lookup "`one limb is inoperative`" (findingSites env)
      `shouldBe` Just [("dead-branch", "body.and[1].or[0]")]

  it "exits 2 on a conjunct its own siblings already entail" $
    expectFinding run [verifyFixture "vacuous-guard"] "vacuous-guard"

  it "exits 2 on a rule scope nobody can be in" $
    expectFinding run [verifyFixture "seam", "--decision", "`a rule that reaches nobody`"] "vacuous-guard"

  it "exits 2 when everyone in a rule's scope is in breach" $
    expectFinding run [verifyFixture "seam", "--decision", "`everyone in scope is in breach`"] "unreachable-outcome"

  it "exits 2 when a rule's scope already implies its requirement" $
    expectFinding run [verifyFixture "seam", "--decision", "`a requirement that adds nothing`"] "unreachable-outcome"

  -- The seam's findings are the normal form's, and each is reported once.
  it "reports each finding at a rule's seam once, at its place in the normal form" $ do
    (_, env) <- verifyJson [verifyFixture "seam"]
    let found = findingSites env
    lookup "`a rule that reaches nobody`" found `shouldBe` Just [("vacuous-guard", "body.scope")]
    lookup "`everyone in scope is in breach`" found `shouldBe` Just [("unreachable-outcome", "body")]
    lookup "`a requirement that adds nothing`" found `shouldBe` Just [("unreachable-outcome", "body")]
    -- none of them is placed in the source: the normal form is not in it
    [ nm | (nm, f) <- findingObjects env, isJust (field "writtenAt" f) ] `shouldBe` []
    -- an unsatisfiable requirement: the walk over the rule as written reaches
    -- it too, and would say `unsat` a second time if it reported one
    (_, nested) <- verifyJson [verifyFixture "unsat-requirement"]
    lookup "`a requirement nobody can meet`" (findingSites nested)
      `shouldBe` Just [("unreachable-outcome", "body"), ("unsat", "body.requirement")]
    [ nm | (nm, f) <- findingObjects nested, isJust (field "writtenAt" f) ] `shouldBe` []

  -- `x XOR y` normalises into a CNF containing `x OR NOT x`; clean.l4's first
  -- decision is an xor.
  it "does not report the tautological clauses CNF distribution manufactures" $ do
    (code, sout, _) <- l4 ["verify", "--json", verifyFixture "clean"]
    code `shouldBe` ExitSuccess
    sout `shouldNotSatisfy` ("vacuous-guard" `isInfixOf`)

  -- `(a AND b) OR ((NOT a) AND e)` distributes into four clauses, and the
  -- last, `b OR e`, follows from the two before it. Nothing the drafter wrote
  -- is redundant in any rule of this file.
  it "does not report a clause the normal form manufactured, however it is entailed" $ do
    (code, env) <- verifyJson [verifyFixture "manufactured-clauses"]
    code `shouldBe` ExitSuccess
    let found = findingSites env
    forM_ ["eligible", "`eligible, as a choice`", "`three ways in`", "`exclusive rows`"] \nm ->
      lookup nm found `shouldBe` Just []
    -- clean because all four were analysed, not because some were skipped
    summaryInt "analysed" env `shouldBe` Just 4
    summaryInt "skipped" env `shouldBe` Just 0

  -- A condition the drafter did write that excludes nothing is reported, once,
  -- at the place it sits in the rule as written, and the report says where
  -- that is in the source.
  it "reports a redundant condition the drafter wrote, once, where it is written" $ do
    let fixture = verifyFixture "written-guards"
    (_, env) <- verifyJson [fixture]
    let found = findingSites env
        redundantAt site = Just [("vacuous-guard", site)]
    lookup "`a hurdle in two parts`" found `shouldBe` redundantAt "body.and[1]"
    lookup "`a hurdle inside a limb`" found `shouldBe` redundantAt "body.or[0].and[1]"
    lookup "`a hurdle in the requirement`" found `shouldBe` redundantAt "body.requirement.and[1]"
    lookup "`a hurdle in a row`" found `shouldBe` redundantAt "body.and[1].and[1]"
    (_, plain) <- verifyJson [verifyFixture "vacuous-guard"]
    lookup "`the second hurdle is not one`" (findingSites plain) `shouldBe` redundantAt "body.and[1]"
    lookup "`a hurdle in two brackets`" found `shouldBe` redundantAt "body.and[1].or[0].and[0]"
    lookup "`a hurdle in an ELSE`" found `shouldBe` redundantAt "body.and[1].and[1]"
    lookup "`a hurdle in an OTHERWISE`" found `shouldBe` redundantAt "body.or[1].and[1].and[1]"
    lookup "`a hurdle through a call`" found `shouldBe` redundantAt "body.and[1]"
    lookup "either" found `shouldBe` Just []
    lookup "`a hurdle in a test`" found `shouldBe` Just []
    -- under a NOT, a conjunct the context entails is the normal form's dead
    -- branch, and is reported as that alone
    lookup "`a hurdle under a NOT`" found `shouldBe` Just [("dead-branch", "body.and[1].or[0]")]
    lookup "`a hurdle in an alternative under a NOT`" found `shouldBe` Just [("dead-branch", "body.and[2].or[0]")]
    -- a conjunct under a NOT that the normal form reports no dead branch for
    -- is reported as a redundant condition
    lookup "`a hurdle inside a NOT`" found `shouldBe` redundantAt "body.and[1].not.and[1]"
    lookup "`a hurdle under a NOT in an alternative`" found `shouldBe` redundantAt "body.or[0].and[1].not.and[0]"
    source <- lines <$> readUtf8 fixture
    let lineAt n = case drop (n - 1) source of
          l : _ -> l
          [] -> ""
        startsWith nm want = case writtenAtOf env nm of
          [(line, col)] -> take (length want) (drop (col - 1) (lineAt line)) `shouldBe` want
          other -> expectationFailure ("expected one writtenAt for " ++ nm ++ ", got " ++ show other)
    -- where each is written: the condition's first word, not a bracket before it
    startsWith "`a hurdle in two parts`" "x OR (q AND r))"
    startsWith "`a hurdle inside a limb`" "p OR q))"
    startsWith "`a hurdle in the requirement`" "x OR y))"
    startsWith "`a hurdle in a row`" "x OR y)"
    startsWith "`a hurdle in two brackets`" "a AND b) OR c)"
    startsWith "`a hurdle in an ELSE`" "x OR y)"
    startsWith "`a hurdle in an OTHERWISE`" "x OR y)"
    startsWith "`a hurdle through a call`" "`either` a b"
    lookup "`a hurdle through an infix call`" found `shouldBe` redundantAt "body.and[2]"
    startsWith "`a hurdle through an infix call`" "a AND b) `or else` c)"
    startsWith "`a hurdle inside a NOT`" "a OR b))"
    -- a condition whose first word is a parameter is placed in the local
    -- definition, where it is written, not at the argument of the call
    map fst (writtenAtOf env "`a hurdle in a definition`") `shouldBe` [60]
    -- the text report gives the kind, where the condition is written, and it
    (_, text, _) <- l4 ["verify", fixture]
    any ((== ["redundant", "23:16", "p", "OR", "q"]) . words) (lines text) `shouldBe` True

  -- Under a NOT, a conjunct the context entails is left out where the normal
  -- form reports its negation as a dead branch in the same part of the rule
  -- (scope or requirement) with no atom the NOT does not have.
  it "reports a condition under a NOT that a dead branch elsewhere in the rule means" $ do
    (_, env) <- verifyJson [verifyFixture "dead-branch-elsewhere"]
    let found = findingSites env
        dead site = ("dead-branch", site)
        redundant site = ("vacuous-guard", site)
    lookup "`the dead branch is in the scope`" found
      `shouldBe` Just [dead "body.scope.and[1].or[1]", dead "body.requirement.and[1].or[1]", redundant "body.requirement.and[1].not.and[1]"]
    lookup "`no dead branch in the scope`" found
      `shouldBe` Just [dead "body.requirement.and[1].or[1]", redundant "body.requirement.and[1].not.and[1]"]
    lookup "`the dead branch is a call`" found
      `shouldBe` Just [dead "body.and[1].or[1]", dead "body.and[4].or[2]", redundant "body.and[1].not.and[1]"]
    lookup "`the dead branch is in the requirement`" found
      `shouldBe` Just [dead "body.requirement.and[1].or[0]", redundant "body.scope.or[0].and[1].not.and[0]"]
    lookup "`the dead branch is the call under the NOT`" found
      `shouldBe` Just [dead "body.and[1].or[0]"]
    lookup "`a condition under two NOTs`" found
      `shouldBe` Just [dead "body.and[1].or[0]", redundant "body.and[0]", redundant "body.and[2].not.not.and[0]"]
    lookup "either" found `shouldBe` Just []
    concat [ writtenAtOf env nm | nm <- nub (map fst (findingObjects env)) ]
      `shouldBe` [(20, 66), (26, 42), (33, 24), (43, 18), (60, 5), (60, 42)]

  -- A local definition used more than once: a condition in it is reported
  -- once, and only if it changes nothing in any of the uses, placed where the
  -- definition writes it (or, for a bare parameter, at the argument the use
  -- passes in). Where the rule needs it once, its message says that.
  it "reports a condition in a local definition used twice once, and only if no use needs it" $ do
    (_, env) <- verifyJson [verifyFixture "definition-used-twice"]
    let found = findingSites env
        redundantAt sites = Just [ ("vacuous-guard", site) | site <- sites ]
        conjunct i = "body.and[" ++ show (i :: Int) ++ "]"
        alternative i = "body.and[1].or[" ++ show (i :: Int) ++ "]"
    lookup "`both qualify`" found `shouldBe` redundantAt [conjunct 1]
    lookup "`either qualifies`" found `shouldBe` redundantAt ["body.or[1]"]
    lookup "`a parameter twice`" found `shouldBe` redundantAt [conjunct 0]
    lookup "`the same call twice`" found `shouldBe` redundantAt (map conjunct [0, 1])
    lookup "`a name twice`" found `shouldBe` redundantAt (map conjunct [1, 2])
    lookup "`a LET name twice`" found `shouldBe` redundantAt (map conjunct [1, 2])
    lookup "`a name twice in an OR`" found `shouldBe` redundantAt (map alternative [0, 1])
    lookup "`a definition with no parameters twice`" found
      `shouldBe` redundantAt ["body.and[2]"]
    map (map fst . writtenAtOf env)
        [ "`both qualify`", "`either qualifies`", "`a parameter twice`", "`the same call twice`"
        , "`a name twice`", "`a LET name twice`", "`a name twice in an OR`"
        , "`a definition with no parameters twice`" ]
      `shouldBe` [[19], [30], [38], [52, 52], [60, 60], [65, 65], [76, 76], [85]]

  -- legalese/l4-ide#1642: a condition written more than once, one of them dead.
  -- The place is that of the dead one, in the JSON and in the text.
  it "places a dead branch where it is written, not where the same condition is written first" $ do
    (_, env) <- verifyJson [verifyFixture "written-more-than-once"]
    let placesOf nm =
          [ (kind, round line, round col) :: (String, Int, Int)
          | (nm', f) <- findingObjects env, nm' == nm, Just kind <- [stringAt "kind" f]
          , Just at <- [field "at" f], Just (Number line) <- [field "line" at], Just (Number col) <- [field "column" at] ]
    placesOf "`may drive`" `shouldBe` [("dead-branch", 11, 12)]
    placesOf "`may drive too`" `shouldBe` [("dead-branch", 17, 12)]
    placesOf "`is open`" `shouldBe` [("dead-branch", 28, 13)]
    -- a row is placed at its own test, not at the one that it comes after
    placesOf "`is let in`" `shouldBe` [("dead-branch", 37, 5)]
    take 1 (placesOf "`is ready`") `shouldBe` [("dead-branch", 66, 10)]
    -- a solver finds the ones below
    whereZ3 $ do
      take 1 (placesOf "`may enter`") `shouldBe` [("dead-branch", 56, 6)]
      placesOf "`is over the limit`" `shouldBe` [("dead-branch", 47, 10)]
      -- and the last row of a BRANCH at its OTHERWISE
      placesOf "`is in the band`" `shouldBe` [("dead-branch", 75, 5)]
      placesOf "`is in the inner band`" `shouldBe` [("dead-branch", 86, 9)]
    (_, text, _) <- l4 ["verify", verifyFixture "written-more-than-once", "--decision", "`may drive`"]
    any ((== ["dead", "branch", "11:12", "age", "LESS", "THAN", "18"]) . words) (lines text) `shouldBe` True

  -- legalese/l4-ide#1638, its second part: a condition that the source has once
  -- and the rule uses in several places. Where a use needs it, in a test or
  -- inside what is read as one condition too, there is no finding; where each
  -- repeats it for another, the finding says that the rule may need it once.
  it "calls a condition that several places use redundant only if the rule is the same without it in all of them" $ do
    (_, env) <- verifyJson [verifyFixture "needed-once"]
    let needed = "any one of the places that use it can do without it, but the rule may still need it once"
    messagesOf env "`both qualify`" `shouldBe` [needed]
    messagesOf env "`needed nowhere, unknown`" `shouldBe` [needed]
    -- a solver finds this one
    whereZ3 $ messagesOf env "`needed nowhere`" `shouldBe` ["already implied by the conditions beside it, so it excludes nothing"]
    forM_ ["`tested and answered`", "`used for each item`", "`passed by name`", "`dead in one place`"] \nm ->
      messagesOf env nm `shouldBe` []
    (_, text, _) <- l4 ["verify", verifyFixture "needed-once"]
    let rows = [ take 3 (words l) | l <- lines text, take 1 (words l) `elem` [["repeated"], ["redundant"]] ]
    filter ((== ["repeated"]) . take 1) rows
      `shouldBe` [["repeated", "12:31", "c"], ["repeated", "70:22", "NOT"]]
    -- the redundant row is the one a solver finds
    whereZ3 $ rows
      `shouldBe` [["repeated", "12:31", "c"], ["redundant", "51:15", "x"], ["repeated", "70:22", "NOT"]]
    -- and in every decision of the older file where a definition is used twice
    (_, twice) <- verifyJson [verifyFixture "definition-used-twice"]
    messagesOf twice "`the same call twice`" `shouldBe` [needed, needed]
    messagesOf twice "`a name twice in an OR`" `shouldBe` [needed, needed]
    messagesOf twice "`a definition with no parameters twice`"
      `shouldBe` ["already implied by the conditions beside it, so it excludes nothing"]

  -- An alternative the others already cover adds nothing, and is reported
  -- where it is written, under a NOT too. Alternatives that each let a case
  -- through, one covered only because the condition it sits in is itself
  -- redundant, and a condition true on its own are the controls; two
  -- alternatives that cover each other are reported at both.
  it "reports an alternative the others already cover, once, where it is written" $ do
    (_, env) <- verifyJson [verifyFixture "covered-alternatives"]
    let found = findingSites env
    lookup "absorbed" found `shouldBe` Just [("vacuous-guard", "body.or[0]")]
    lookup "`absorbed under a NOT`" found `shouldBe` Just [("vacuous-guard", "body.not.or[0]")]
    lookup "`absorbed inside a condition`" found `shouldBe` Just [("vacuous-guard", "body.and[1].or[2]")]
    lookup "`two ways in`" found `shouldBe` Just []
    lookup "`covered by the context`" found `shouldBe` Just [("vacuous-guard", "body.and[1]")]
    lookup "`a condition true on its own`" found `shouldBe` Just []
    lookup "`covering each other`" found `shouldBe` Just [("vacuous-guard", "body.or[0]"), ("vacuous-guard", "body.or[1]")]
    map fst (writtenAtOf env "absorbed") `shouldBe` [15]
    map fst (writtenAtOf env "`absorbed under a NOT`") `shouldBe` [22]
    map fst (writtenAtOf env "`absorbed inside a condition`") `shouldBe` [28]
    messagesOf env "absorbed"
      `shouldSatisfy` all ("already covered by the alternatives beside it" `isPrefixOf`)

  -- --no-coalesce-atoms makes every occurrence of a condition its own atom,
  -- and reads no call through: weaker, and documented as weaker. It can only
  -- hide findings, never invent one, and the JSON report says it was used.
  it "reports with --no-coalesce-atoms only findings the default reports, reading no call through" $
    forM_ ["unsat", "written-guards", "unfold-calls", "constants-read-through", "definition-used-twice"] \name -> do
      (_, coalesced) <- verifyJson [verifyFixture name]
      (_, separate) <- verifyJson [verifyFixture name, "--no-coalesce-atoms"]
      field "coalesceAtoms" separate `shouldBe` Just (Bool False)
      let sites e = [ (nm, s) | (nm, fs) <- findingSites e, s <- fs ]
      sites separate `shouldSatisfy` all (`elem` sites coalesced)
      summaryInt "callsReadThrough" separate `shouldBe` Just 0

  -- A decision whose body IS the literal FALSE is a constant the drafter
  -- chose, not "a requirement nobody can meet". Both spellings, `DECIDE ...
  -- IF` and `... MEANS`, are listed as constants, and the run exits 0.
  it "lists a decision whose body is the literal FALSE or TRUE as a constant, not a finding" $ do
    (code, text, serr) <- l4 ["verify", verifyFixture "constants"]
    unless (code == ExitSuccess) $
      expectationFailure ("expected exit 0, got " ++ show code ++ "\n" ++ text ++ serr)
    text `shouldSatisfy` ("3 decisions checked: no findings" `isInfixOf`)
    text `shouldSatisfy` ("constant, not checked: `the schedule applies` (FALSE), `the waiver was signed` (FALSE), `the rule is in force` (TRUE)" `isInfixOf`)
    (_, env) <- verifyJson [verifyFixture "constants"]
    [ (nm, c) | d <- decisionsIn env, Just nm <- [stringAt "name" d], Just c <- [stringAt "constant" d] ]
      `shouldBe` [ ("`the schedule applies`", "FALSE"), ("`the waiver was signed`", "FALSE"), ("`the rule is in force`", "TRUE") ]
    summaryInt "constants" env `shouldBe` Just 3
    summaryInt "analysed" env `shouldBe` Just 3
    summaryInt "skipped" env `shouldBe` Just 0
    summaryInt "findings" env `shouldBe` Just 0

  -- Only a body that IS the literal is a constant: a contradiction written
  -- out is still unsat, and a rule that reads through a constant keeps the
  -- finding the constant gives it.
  it "keeps the findings of a rule that reads through a constant, or contradicts itself" $ do
    (_, env) <- verifyJson [verifyFixture "constants-read-through"]
    let found = findingKinds env
    lookup "`false either way`" found `shouldBe` Just ["unsat"]
    lookup "`nobody can satisfy this`" found `shouldBe` Just ["unsat"]
    lookup "`needs the waiver`" found `shouldBe` Just ["unsat"]
    lookup "`x cannot matter`" found `shouldBe` Just ["unreachable-outcome"]
    lookup "`the waiver was signed`" found `shouldBe` Just []
    lookup "`the rule is in force`" found `shouldBe` Just []
    -- only a constant carries the key: a decision that reads through one is not one
    [ nm | d <- decisionsIn env, Just nm <- [stringAt "name" d], isJust (field "constant" d) ]
      `shouldBe` ["`the waiver was signed`", "`the rule is in force`"]

  -- A finding on a rule that reads through a constant names the constant,
  -- because the cause is usually intended; one is named only where it can be
  -- why: a constant of the finding's sign, read the other way round under a
  -- NOT or in the scope of an IMPLIES.
  it "names the constant a finding reads through" $ do
    (_, env) <- verifyJson [verifyFixture "constants-read-through"]
    let names nm want = case messagesOf env nm of
          [m] | want `isInfixOf` m -> pure ()
          other -> expectationFailure ("expected one finding on " ++ nm ++ " saying " ++ show want ++ ", got " ++ show other)
        namesNone nm = case messagesOf env nm of
          [m] | not ("constant" `isInfixOf` m) -> pure ()
          other -> expectationFailure ("expected one finding on " ++ nm ++ " naming no constant, got " ++ show other)
        messagesAt nm site =
          [ m | (nm', f) <- findingObjects env, nm' == nm
              , stringAt "site" f == Just site, Just m <- [stringAt "message" f] ]
    names "`needs the waiver`" "it reads through `the waiver was signed`, which is the constant FALSE"
    names "`x cannot matter`" "it reads through `the rule is in force`, which is the constant TRUE"
    namesNone "`nobody can satisfy this`"
    namesNone "`false either way`"
    -- a rule whose meaning is FALSE only once read through is not called a constant
    names "`needs the recorded waiver`" "it reads through `the waiver, as recorded`, whose meaning is FALSE"
    -- only a constant of the finding's sign is named
    names "`needs the waiver while in force`" "the constant FALSE"
    messagesOf env "`needs the waiver while in force`" `shouldSatisfy` all (not . ("constant TRUE" `isInfixOf`))
    [ m | (nm, f) <- findingObjects env, nm == "`x cannot matter, whatever the waiver`"
        , stringAt "kind" f == Just "unreachable-outcome", Just m <- [stringAt "message" f] ]
      `shouldSatisfy` \ms -> length ms == 1 && all (\m -> "the constant TRUE)" `isSuffixOf` m && not ("FALSE)" `isInfixOf` m)) ms
    -- under a NOT a constant stands for the other literal
    names "`needs the rule not in force`" "it reads through `the rule is in force`, which is the constant TRUE"
    messagesAt "`a NOT over the constant TRUE`" "body.and[1]"
      `shouldSatisfy` \ms -> length ms == 1 && not (any ("reads through" `isInfixOf`) ms)
    messagesAt "`a NOT over the constant TRUE`" "body.and[1].or[1]"
      `shouldSatisfy` \ms -> length ms == 1 && all ("which is the constant TRUE)" `isSuffixOf`) ms
    -- so does a constant in the scope of an IMPLIES
    messagesAt "`in force, and x, means x`" "body"
      `shouldSatisfy` \ms -> length ms == 1 && not (any ("reads through" `isInfixOf`) ms)
    messagesAt "`signed, or x, means x`" "body"
      `shouldSatisfy` \ms -> length ms == 1 && all ("`the waiver was signed`, which is the constant FALSE)" `isSuffixOf`) ms

  -- A rule written as DECIDE clauses is analysed as the CONSIDER it stands for.
  it "analyses a clause group, and finds in it what it finds in the CONSIDER written by hand" $ do
    (code, env) <- verifyJson [verifyFixture "clause-group"]
    code `shouldBe` ExitSuccess
    summaryInt "analysed" env `shouldBe` Just 2
    summaryInt "skipped" env `shouldBe` Just 0
    summaryInt "findings" env `shouldBe` Just 0

  -- The two forms are one rule, so they are counted alike: the same atoms,
  -- the same normal form, and a call in a clause read through as it is in
  -- the CONSIDER.
  it "counts a clause group's atoms, and reads its calls, as it does the CONSIDER written by hand" $
    forM_ [ ("clause-group", "covered", "`covered by hand`", 0)
          , ("clause-group-call", "paid", "`paid by hand`", 1)
          , ("clause-table", "`colour rule`", "`colour rule by hand`", 0)
          , ("clause-table", "`either rule`", "`either rule by hand`", 0) ] \(fixture, clauses, hand, calls) -> do
      (_, env) <- verifyJson [verifyFixture fixture]
      let stats nm =
            [ (k, v)
            | d <- decisionsIn env, stringAt "name" d == Just nm
            , k <- ["analysed", "atoms", "atomClasses", "nodes", "callsReadThrough", "callsLeftOpaque", "findings"]
            , Just v <- [field k d] ]
      length (stats clauses) `shouldBe` 7
      lookup "analysed" (stats clauses) `shouldBe` Just (Bool True)
      lookup "callsReadThrough" (stats clauses) `shouldBe` Just (Number calls)
      map (fmap unplaced) (stats clauses) `shouldBe` map (fmap unplaced) (stats hand)

  -- Reading a table's clauses as their CONSIDER comes before putting any other
  -- binding in; in the other order the shared fall-through was walked once
  -- for every branch that reached it. The bound is generous: the failure it
  -- guards against is not slow but unbounded.
  it "analyses a 25-row table of two enums in moments, as the CONSIDER written by hand" $ do
    within 60 (run Nothing ["verify", "--json", verifyFixture "clause-table-large"]) \(code, sout, _) -> do
      code `shouldBe` ExitSuccess
      env <- decodeOrFail sout
      let stats nm =
            [ (k, v)
            | d <- decisionsIn env, stringAt "name" d == Just nm
            , k <- ["analysed", "atoms", "atomClasses", "nodes", "findings"]
            , Just v <- [field k d] ]
      lookup "analysed" (stats "`table rule`") `shouldBe` Just (Bool True)
      stats "`table rule`" `shouldBe` stats "`table rule by hand`"

  -- A rule that calls a rule written as clauses too long to read through: the
  -- callee is refused on its own line, and the call is left as an atom with
  -- the reason.
  it "leaves a call to clauses too long to read through as an atom, and says why" $
    withSystemTempDirectory "l4-verify-too-long-callee" \dir -> do
      let file = dir </> "too-long-callee.l4"
      writeFile file tooLongCalleeSource
      within 60 (run Nothing ["verify", "--json", file]) \(_, sout, _) -> do
        env <- decodeOrFail sout
        let decisionNamed nm = [ d | d <- decisionsIn env, stringAt "name" d == Just nm ]
        map (field "analysed") (decisionNamed "bigrule") `shouldBe` [Just (Bool False)]
        case decisionNamed "caller" of
          [d] -> [ why | Just why <- map stringValue (arrayAt "callsLeftOpaque" d) ]
                   `shouldSatisfy` any ("too long to read through" `isInfixOf`)
          other -> expectationFailure ("expected one decision named caller, got " ++ show other)

  -- A clause group whose clauses match JUST x, a list and the like is one
  -- condition: it is not reported as clean, as there was nothing to check.
  it "says it did not analyse a clause group it could not break down" $ do
    (_, env) <- verifyJson [verifyFixture "clause-group-maybe"]
    case decisionsIn env of
      [d] -> do
        stringAt "name" d `shouldBe` Just "`flag is set`"
        field "analysed" d `shouldBe` Just (Bool False)
        stringAt "reason" d `shouldSatisfy` maybe False ("nothing in it to check" `isInfixOf`)
      other -> expectationFailure ("expected one decision, got " ++ show other)

  it "records a non-boolean DECIDE as skipped, never as clean" $
    withSystemTempDirectory "l4-verify-non-boolean" \dir -> do
      let file = dir </> "non-boolean.l4"
      writeFile file (unlines ["GIVEN x IS A NUMBER", "GIVETH A NUMBER", "DECIDE `twice` x IS x TIMES 2"])
      (_, env) <- verifyJson [file]
      summaryInt "skipped" env `shouldBe` Just 1
      summaryInt "analysed" env `shouldBe` Just 0
      (_, text, _) <- l4 ["verify", file]
      text `shouldSatisfy` ("skipped 1 decision that does not return BOOLEAN and has no cases" `isInfixOf`)

  -- A contract is skipped with the rest, and it is also what `l4 lts` reads.
  it "counts the contracts among what it skipped, and says what lists them" $
    withSystemTempDirectory "l4-verify-contract" \dir -> do
      let file = dir </> "contract.l4"
      writeFile file $ unlines
        [ "DECLARE Person IS ONE OF Buyer, Seller"
        , "DECLARE Action IS ONE OF pay, deliver"
        , ""
        , "GIVEN x IS A NUMBER"
        , "GIVETH A NUMBER"
        , "DECIDE `twice` x IS x TIMES 2"
        , ""
        , "GIVETH A DEONTIC Person Action"
        , "`the sale` MEANS"
        , "  PARTY Buyer"
        , "  MUST pay"
        , "  WITHIN 7"
        ]
      (_, text, _) <- l4 ["verify", file]
      text `shouldSatisfy` ("skipped 2 decisions that do not return BOOLEAN and have no cases" `isInfixOf`)
      text `shouldSatisfy` ("1 contract among them: l4 lts lists" `isInfixOf`)

  -- analysed + skipped does not total the file: a definition nested in a
  -- WHERE is a DECIDE that is not checked as a rule of its own.
  it "counts the WHERE-nested decisions it did not visit" $ do
    (_, env) <- verifyJson [verifyFixture "nested"]
    summaryInt "nestedNotVisited" env `shouldBe` Just 1

  -- A rule written as DECIDE clauses is compiled to a CONSIDER and a LET for
  -- the clauses after the first; no drafter wrote that LET. A WHERE the
  -- drafter wrote inside a clause is a nested decision.
  it "does not count what a clause group is compiled to as WHERE-nested decisions" $ do
    let nestedLine = "nested in a WHERE"
    (_, groupText, _) <- l4 ["verify", verifyFixture "clause-group"]
    groupText `shouldNotSatisfy` (nestedLine `isInfixOf`)
    (_, groupEnv) <- verifyJson [verifyFixture "clause-group"]
    summaryInt "nestedNotVisited" groupEnv `shouldBe` Just 0
    (_, whereText, _) <- l4 ["verify", verifyFixture "clause-group-where"]
    whereText `shouldSatisfy` ("1 decision nested in a WHERE was not checked on its own" `isInfixOf`)
    (_, whereEnv) <- verifyJson [verifyFixture "clause-group-where"]
    summaryInt "nestedNotVisited" whereEnv `shouldBe` Just 1
    (_, handText, _) <- l4 ["verify", verifyFixture "nested"]
    handText `shouldSatisfy` ("1 decision nested in a WHERE was not checked on its own" `isInfixOf`)

  -- The nested body is `y AND NOT y`, and `the outer one` is `x AND` it: the
  -- binding is put in place before the analysis, so the whole decision is
  -- unsatisfiable, though the inner definition is not checked on its own.
  it "reports a contradiction that a WHERE clause would hide" $ do
    (code, sout, _) <- l4 ["verify", "--json", verifyFixture "nested"]
    code `shouldBe` ExitFailure 2
    sout `shouldSatisfy` ("unsat" `isInfixOf`)

  -- Four spellings of `m AND NOT m`, three of which put a limb behind a local
  -- name, and a binding that takes arguments: all are the same rule. The
  -- control, `parameterised, consistent`, is what a substitution that
  -- dropped its arguments would falsely report.
  it "analyses a rule the same however its limbs are named" $ do
    (_, env) <- verifyJson [verifyFixture "where-transparency"]
    sort [ nm | (nm, kinds) <- findingKinds env, "unsat" `elem` kinds ]
      `shouldBe` sort ["flat", "`behind a where`", "`behind a let`", "`behind two hops`", "parameterised"]

  -- Termination: a cycle among local bindings must be detected rather than
  -- substituted. A regression here hangs, so it is bounded.
  it "terminates on recursive and mutually recursive local bindings" $
    within 60 (run Nothing ["verify", "--json", verifyFixture "where-recursive"]) \(code, _, _) ->
      code `shouldBe` ExitSuccess

  -- Two atoms are one proposition only when they are the same term. Unfolding
  -- `f a` and `f b` makes two copies of a recursive WHERE local that keep its
  -- one name; `same` is the control, whose two copies are one proposition.
  it "keeps two read-through copies of a recursive local apart, and joins two that are one" $ do
    (_, env) <- verifyJson [verifyFixture "recursive-local-copies"]
    let found = findingKinds env
    lookup "top" found `shouldBe` Just []
    lookup "same" found `shouldBe` Just ["unsat"]

  -- `the arrow is broken` asks for an exception and the offence it defeats at
  -- once, which only reading the calls through shows. Its twin over an
  -- offence that forgets the exception is the control.
  it "finds a contradiction that only appears once calls are read through" $ do
    (_, env) <- verifyJson [verifyFixture "unfold-calls"]
    let found = findingKinds env
    lookup "`the arrow is broken`" found `shouldBe` Just ["unsat"]
    lookup "`the arrow is broken in the bad encoding`" found `shouldBe` Just []
    summaryInt "callsReadThrough" env `shouldSatisfy` maybe False (> 0)

  it "reads through a call written with named arguments" $ do
    (_, env) <- verifyJson [verifyFixture "unfold-named-calls"]
    let found = findingKinds env
    lookup "`named and negated`" found `shouldBe` Just ["unsat"]
    lookup "`named and narrower`" found `shouldBe` Just []

  -- Across an import, where the rules' return types are inferred: the
  -- imported bodies are read with their own module's types.
  it "reads through calls to rules in an imported module" $ do
    (_, env) <- verifyJson [verifyFixture "unfold-imports"]
    lookup "`the arrow is broken across an import`" (findingKinds env) `shouldBe` Just ["unsat"]

  -- A call whose meaning is too large stays an opaque atom. The rule is still
  -- analysed, every other call is still read through, and the one left
  -- opaque is named, on its rule and in the summary. A solver still reads it.
  it "leaves a call opaque, and names it, when its meaning is too large" $ do
    env <- withoutSolver \alone -> do
      Output _ json _ <- alone ["verify", "--json", verifyFixture "unfold-calls", "--max-nodes", "5"]
      decodeOrFail json
    summaryInt "analysed" env `shouldBe` Just 5
    summaryInt "callsLeftOpaque" env `shouldBe` Just 1
    lookup "`the arrow is broken`" (findingKinds env) `shouldBe` Just []
    (_, sout, _) <- l4 ["verify", verifyFixture "unfold-calls", "--max-nodes", "5"]
    sout `shouldSatisfy` ("not read through in `the arrow is broken`: `the offence is made out`" `isInfixOf`)

  it "has a solver read a call whose meaning is too large" $ withZ3 $ do
    (_, env) <- verifyJson [verifyFixture "unfold-calls", "--max-nodes", "5"]
    lookup "`the arrow is broken`" (findingKinds env) `shouldBe` Just ["unsat"]
    lookup "`the arrow is broken in the bad encoding`" (findingKinds env) `shouldBe` Just []

  -- Termination: a recursive rule is never unfolded; and `all hold xs AND b`
  -- is two atoms, so neither conjunct is reported.
  it "terminates on a recursive rule, and invents no finding around it" $
    within 60 (run Nothing ["verify", "--json", verifyFixture "unfold-recursive"]) \(code, sout, _) -> do
      code `shouldBe` ExitSuccess
      env <- decodeOrFail sout
      summaryInt "findings" env `shouldBe` Just 0

  it "refuses a --decision that names nothing, exit 1" $ do
    (code, _, serr) <- l4 ["verify", "--decision", "no such rule", verifyFixture "clean"]
    code `shouldBe` ExitFailure 1
    serr `shouldSatisfy` ("no such rule" `isInfixOf`)

  it "says of a rule that may stop with an error what holds where it answers" $ withZ3 $ do
    let counts opts = do
          (_, sout, _) <- l4 (["verify", "--color", "never", verifyFixture "true-where-it-answers"] <> opts)
          pure [ length (filter (said `isInfixOf`) (lines sout)) | said <- ["where the rule answers, it is TRUE, never FALSE", "TRUE for every input"] ]
    counts [] `shouldReturn` [3, 1]
    counts ["--no-coalesce-atoms"] `shouldReturn` [1, 0]

  it "shows a finding in the words that stand at its place, and says what is so of a case" $ withZ3 $
    forM_ saidTable \(name, expected) -> do
      (_, env) <- verifyJson ["--fixed-now", "2026-01-01T12:00:00Z", verifyFixture name]
      let said = [ (line', column, condition, message)
                 | d <- arrayAt "decisions" env, f <- arrayAt "findings" d
                 , Just at <- [field "at" f], Just line' <- [intAt "line" at], Just column <- [intAt "column" at]
                 , Just condition <- [stringAt "condition" f], Just message <- [stringAt "message" f] ]
      (name, said) `shouldBe` (name, expected)

  it "quotes a condition up to a comment, and not up to a -- inside a string" $ do
    (_, sout, _) <- l4 ["verify", "--color", "never", verifyFixture "comment-in-string"]
    sout `shouldSatisfy` ("s EQUALS \"x--y\" AND b AND NOT s EQUALS \"x--y\"" `isInfixOf`)

  -- Drawn, the normal form of this rule takes 12 GB; it is counted, as far as
  -- the budget, before it is drawn.
  it "skips a rule whose normal form is past --max-nodes without building it" $
    within 4 (l4 ["verify", "--color", "never", verifyFixture "wide-alternatives"]) \(code, sout, _) -> do
      code `shouldBe` ExitSuccess
      sout `shouldSatisfy` ("skipped `any of the exemptions`: its normal form has more than 4096 nodes" `isInfixOf`)

  -- The findings of every fixture, as (decision, kind). A finding that
  -- appears, or goes, in any of them shows here first.
  describe "finds exactly the recorded findings" $
    forM_ (map (id,) verifyFindingsTable <> map (withZ3,) comparedFindingsTable) \(needs, (name, expected)) ->
      it (name <> ".l4") $ needs $ do
        (code, env) <- verifyJson [verifyFixture name]
        sort (nub [ (nm, k) | (nm, kinds) <- findingKinds env, k <- kinds ]) `shouldBe` sort expected
        code `shouldBe` (if null expected then ExitSuccess else ExitFailure 2)

  -- Each rule of these files gives, for the inputs at the end of its file, what it
  -- could not give if two conditions of it that are written alike were one. So a
  -- finding on it that the table above does not have would be false.
  describe "the rules whose like conditions have two values give what they say" $
    forM_ evaluatedTable \(name, expected) ->
      it (name <> ".l4") do
        (_, env) <- jsonRun run ["run", "--json", verifyFixture name]
        [ line | r <- arrayAt "results" env, Just value <- [stringAt "value" r], line <- take 1 (lines value) ]
          `shouldBe` expected

  -- What a rule answers with a part of it, and without: a finding that the part
  -- does nothing, which the tables do not have, would be false.
  describe "the rules that need a part give what they say, with it and without" $
    forM_ neededTable \(name, expected) ->
      it (name <> ".l4") do
        (_, env) <- jsonRun run ["run", "--json", verifyFixture name]
        [ maybe "no answer" (concat . take 1 . lines) (guard (stringAt "kind" r == Just "value") *> stringAt "value" r) | r <- arrayAt "results" env ]
          `shouldBe` expected

  reportSpec bin "verify" (verifyFixture "dead-branch") "l4 verify"

-- | A finding without where it is, for two rules that say the same.
unplaced :: Value -> Value
unplaced = \case
  Object o -> Object (KeyMap.filterWithKey (\k _ -> k `notElem` ["at", "writtenAt"]) (unplaced <$> o))
  Array xs -> Array (unplaced <$> xs)
  other -> other

-- | Those that a solver has a part in, in the same form.
comparedFindingsTable :: [(String, [(String, String)])]
comparedFindingsTable =
  [ ("cases",
      [ ("`the band of`", "never-reached"), ("`the desk for`", "never-reached"), ("`the discount`", "never-reached")
      , ("`the most a lawyer is paid of`", "never-reached"), ("`the nested fee`", "never-reached")
      , ("`the sign for`", "never-reached") ])
  , ("clauses-read-twice", [("`a case that is never met`", "never-reached"), ("`an alternative that is never met`", "dead-branch")])
  , ("calls-an-input",
      [ (rule, "unreachable-outcome")
      | rule <- [ "`calls it or not`", "`calls one that answers`", "`calls the one in a record`", "`compares a list`", "`compares by a pattern`"
                , "`compares numbers`", "`compares one or none`", "`compares the marks`", "`compares two that it makes`" ] ])
  , ("case-after-an-error", [ (rule, "never-reached") | rule <- ["`the desk for`", "`the door for`", "`the hall for`", "`the queue for`"] ])
  , ("case-never-true",
      [ ("`is old`", "dead-branch"), ("`is small`", "dead-branch"), ("`is warm`", "dead-branch")
      , ("`is warm, one case less`", "unreachable-outcome"), ("`may pass`", "dead-branch") ])
  , ("clause-names",
      [ ("`is in range`", "dead-branch"), ("`is in range`", "vacuous-guard"), ("`is let in`", "dead-branch")
      , ("`may go`", "dead-branch"), ("`may go`", "vacuous-guard"), ("`the band of`", "never-reached") ])
  , ("clause-table", [("`either rule by hand`", "dead-branch"), ("`either rule`", "dead-branch")])
  , ("definitions-in-a-chain", [])
  , ("numbers",
      [ ("`is a senior member`", "vacuous-guard"), ("`is below, at or above nought`", "unreachable-outcome")
      , ("`is in the window`", "unsat"), ("`is red and blue`", "unsat"), ("`is young and old`", "unsat") ])
  , ("keeps-from-an-error",
      [ ("`has a share of at most two`", "vacuous-guard"), ("`is four times and a remainder`", "vacuous-guard")
      , ("`need not pay, the company last`", "vacuous-guard") ])
  , ("keeps-from-no-end", [("`counts down by threes`", "vacuous-guard")])
  , ("needed-once", [("`both qualify`", "vacuous-guard"), ("`needed nowhere, unknown`", "vacuous-guard"), ("`needed nowhere`", "vacuous-guard")])
  , ("never-answers", [])
  , ("one-of-two-uses", [])
  , ("refuses", [])
  , ("time-outside-the-day", [("`is a leap second at noon`", "unsat"), ("`is a leap second`", "unsat"), ("`is another with the same serial`", "unsat"), ("`is at hour 24`", "unsat"), ("`is at minute 60`", "unsat"), ("`is perhaps a leap second`", "unsat"), ("`the kind of second`", "never-reached")])
  , ("together",
      [ ("`in a circle`", "unsat"), ("`is a sum of cubes`", "vacuous-guard"), ("`is paid too little`", "unsat")
      , ("`the order`", "never-reached") ])
  , ("true-where-it-answers", [ (rule, "unreachable-outcome") | rule <- ["`is above nought or not`", "`is dear`", "`is so at last`", "`is so or not`"] ])
  , ("written-more-than-once",
      [ ("`is in the band`", "dead-branch"), ("`is in the inner band`", "dead-branch")
      , ("`is let in`", "dead-branch"), ("`is open`", "dead-branch"), ("`is over the limit`", "dead-branch")
      , ("`is ready`", "dead-branch"), ("`is ready`", "vacuous-guard")
      , ("`may drive too`", "dead-branch"), ("`may drive`", "dead-branch")
      , ("`may enter`", "dead-branch"), ("`may enter`", "vacuous-guard") ])
  ]

-- | The results of the files whose rules have conditions written alike that have
-- two values.
evaluatedTable :: [(String, [String])]
evaluatedTable =
  [ ("clock-set-back", ["1", "1", "TRUE"])
  , ("definition-that-calls-itself", ["5", "5", "5", "3", "14"])
  , ("one-condition-in-two-calls", ["TRUE"])
  , ("one-text-at-two-types", ["TRUE"])
  , ("record-read-again", ["TRUE", "TRUE", "TRUE", "TRUE", "TRUE"])
  , ("record-read-twice", ["33", "33", "2", "2", "FALSE", "1", "2", "1"])
  , ("function-in-an-input", ["TRUE", "TRUE", "TRUE", "2", "FALSE"])
  , ("rule-that-calls-itself", ["TRUE", "TRUE", "0", "TRUE"])
  , ("section-input-twice", ["FALSE", "FALSE", "TRUE", "TRUE"])
  , ("two-values-of-one-name", ["33", "33", "33", "1", "1", "TRUE", "TRUE"])
  ]

-- | Where each finding of a fixture is, its condition, which is the text at that
-- place wherever there is one, and what it says.
saidTable :: [(String, [(Int, Int, String, String)])]
saidTable =
  [ ("clause-names",
      [ (14, 40, "y", dead)
      , (22, 68, "y AT LEAST 5", dead)
      , (22, 31, "x LESS THAN 5", "already implied by the conditions beside it, so it excludes nothing")
      , (29, 85, "(m PLUS 1) TIMES 2 EQUALS (4) AND m EQUALS 3", dead)
      , (29, 26, "k EQUALS green", covered)
      , (29, 44, "NOT (k EQUALS red OR k EQUALS blue)", covered)
      , (44, 29, "age AT LEAST limit", "the cases before it take every input that meets this test, so this case is never reached") ])
  , ("case-never-true",
      [ (12, 5, "c EQUALS blue AND c EQUALS red", neverTrue)
      , (19, 3, "c EQUALS red OR NOT c EQUALS red", everyInput)
      , (27, 5, "n AT LEAST 10 AND n LESS THAN 5", neverTrue)
      , (29, 5, "NOT n AT LEAST 10 AND NOT n AT LEAST 5 AND n EQUALS 7", neverTrue)
      , (36, 30, "n EQUALS 0 AND NOT (0 LESS THAN 1 OR c EQUALS red)", neverTrue)
      , (46, 5, "NOT n AT LEAST 18 AND n AT LEAST 65", notReached)
      , (47, 5, "NOT n AT LEAST 18 AND NOT n AT LEAST 65 AND n AT LEAST 70 AND n LESS THAN 80", notReached) ])
  , ("case-after-an-error",
      [ (20, 8, "l EQUALS charity", "every input that meets this test stops the rule first, with an error or a refusal, so this case is never reached")
      , (29, 8, "NOT l EQUALS trader", "every input that meets this test is taken by a case before it, or stops the rule first, with an error or a refusal, so this case is never reached")
      , (39, 8, "l EQUALS charity", "the cases before it take every input that meets this test, so this case is never reached")
      , (49, 8, "l EQUALS charity", "every input that comes to these cases and meets this test stops the rule first, with an error or a refusal, so this case is never reached") ])
  , ("calls-an-input",
      [ (40, 33, "b OR f 1 OR NOT b", whereItAnswers)
      , (46, 43, "b OR `put to` (t's `the rule`) (t's `the mark`) OR NOT b", whereItAnswers)
      , (57, 38, "b OR t EQUALS t OR NOT b", whereItAnswers)
      , (62, 34, "b OR `is the same as` ts ts OR NOT b", whereItAnswers)
      , (67, 39, "b OR t EQUALS t OR NOT b", whereItAnswers)
      , (79, 40, "b OR `put to` (GIVEN x YIELD x GREATER THAN 2) n OR NOT b", everyInput)
      , (84, 34, "b OR `is the same as` n 3 OR NOT b", everyInput)
      , (89, 36, "b OR t's `the mark` EQUALS 3 OR NOT b", everyInput)
      , (96, 3, "b OR `is the same as` (Test `has a share over nought` n) (Test `has a share over nought` 1) OR NOT b", whereItAnswers) ])
  ]
 where
  dead = "can never hold here; the rule reads the same without it"
  covered = "already covered by the alternatives beside it, so it admits nothing new"
  neverTrue = "this case never makes the rule TRUE; the rule reads the same with FALSE as its answer"
  everyInput = "TRUE for every input: its conditions do not affect the answer"
  whereItAnswers = "where the rule answers, it is TRUE, never FALSE: its conditions do not affect the answer"
  notReached = "no input gets to this case; the rule reads the same without it"

-- | The results of the files whose rules have a part that seems to do nothing.
neededTable :: [(String, [String])]
neededTable =
  [ ("calls-an-input", ["FALSE"] <> replicate 3 "no answer" <> ["FALSE"] <> replicate 4 "no answer" <> ["TRUE", "TRUE", "TRUE", "no answer"])
  , ("case-after-an-error", ["no answer", "\"first\"", "no answer", "\"first\"", "\"first\"", "no answer", "\"any\""])
  , ("case-never-true", ["FALSE", "TRUE", "FALSE", "FALSE", "FALSE"])
  , ("clause-names", ["FALSE", "TRUE", "TRUE", "TRUE", "\"old\""])
  , ("clauses-read-twice", ["TRUE", "FALSE", "TRUE", "TRUE", "1", "3"])
  , ("keeps-from-an-error", concat [ [answer, "no answer"] | answer <- ["TRUE", "TRUE", "TRUE", "FALSE", "FALSE"] ])
  , ("time-outside-the-day", ["FALSE", "FALSE", "FALSE", "FALSE", "FALSE", "FALSE", "\"ordinary second\"", "12", "0", "FALSE"])
  , ("true-where-it-answers", ["no answer", "no answer", "no answer", "TRUE"])
  ]

-- | Each verify fixture, with the (decision, finding kind) pairs
-- @l4 verify --json@ reports on it.
verifyFindingsTable :: [(String, [(String, String)])]
verifyFindingsTable =
  [ ("clause-group-call", [])
  , ("clause-group-maybe", [])
  , ("clause-group-where", [])
  , ("clause-group", [])
  , ("clause-table-large", [])
  , ("clean", [])
  , ("clock-set-back", [])
  , ("comment-in-string", [("`odd rule`", "unsat")])
  , ("constants-read-through",
      [ ("`a NOT over the constant TRUE`", "dead-branch"), ("`a NOT over the constant TRUE`", "vacuous-guard")
      , ("`false either way`", "unsat"), ("`in force, and x, means x`", "unreachable-outcome")
      , ("`needs the recorded waiver`", "unsat"), ("`needs the rule not in force`", "unsat")
      , ("`needs the waiver while in force`", "unsat"), ("`needs the waiver`", "unsat")
      , ("`nobody can satisfy this`", "unsat"), ("`signed, or x, means x`", "dead-branch")
      , ("`signed, or x, means x`", "unreachable-outcome"), ("`the waiver, as recorded`", "unsat")
      , ("`x cannot matter, whatever the waiver`", "dead-branch")
      , ("`x cannot matter, whatever the waiver`", "unreachable-outcome")
      , ("`x cannot matter`", "unreachable-outcome") ])
  , ("constants", [])
  , ("covered-alternatives",
      [ ("`absorbed inside a condition`", "vacuous-guard"), ("`absorbed under a NOT`", "vacuous-guard")
      , ("`covered by the context`", "vacuous-guard"), ("`covering each other`", "vacuous-guard")
      , ("absorbed", "vacuous-guard") ])
  , ("dead-branch-elsewhere",
      [ ("`a condition under two NOTs`", "dead-branch"), ("`a condition under two NOTs`", "vacuous-guard")
      , ("`no dead branch in the scope`", "dead-branch"), ("`no dead branch in the scope`", "vacuous-guard")
      , ("`the dead branch is a call`", "dead-branch"), ("`the dead branch is a call`", "vacuous-guard")
      , ("`the dead branch is in the requirement`", "dead-branch")
      , ("`the dead branch is in the requirement`", "vacuous-guard")
      , ("`the dead branch is in the scope`", "dead-branch"), ("`the dead branch is in the scope`", "vacuous-guard")
      , ("`the dead branch is the call under the NOT`", "dead-branch") ])
  , ("dead-branch", [("`one limb is inoperative`", "dead-branch")])
  , ("definition-used-twice",
      [ ("`a LET name twice`", "vacuous-guard"), ("`a definition with no parameters twice`", "vacuous-guard")
      , ("`a name twice in an OR`", "vacuous-guard"), ("`a name twice`", "vacuous-guard")
      , ("`a parameter twice`", "vacuous-guard"), ("`both qualify`", "vacuous-guard")
      , ("`either qualifies`", "vacuous-guard"), ("`the same call twice`", "vacuous-guard") ])
  , ("definition-that-calls-itself", [("`in one that does not`", "never-reached")])
  , ("manufactured-clauses", [])
  , ("nested", [("`the outer one`", "unsat")])
  , ("one-condition-in-two-calls", [("`class B only`", "unsat"), ("`class D`", "vacuous-guard")])
  , ("one-text-at-two-types", [])
  , ("record-read-again", [])
  , ("record-read-twice", [("`in a part of a condition, with no record`", "vacuous-guard")])
  , ("function-in-an-input", [("`with a number in its place`", "unsat")])
  , ("rule-that-calls-itself", [("`counts down`", "never-reached"), ("`in the left and not in it`", "unsat")])
  , ("recursive-local-copies", [("same", "unsat")])
  , ("seam",
      [ ("`a requirement that adds nothing`", "unreachable-outcome")
      , ("`a rule that reaches nobody`", "vacuous-guard")
      , ("`everyone in scope is in breach`", "unreachable-outcome") ])
  , ("section-input-twice", [("`asked twice, by a rule`", "unsat"), ("`asked twice, in place`", "unsat")])
  , ("two-values-of-one-name", [])
  , ("unfold-calls", [("`the arrow is broken`", "unsat")])
  , ("unfold-imports", [("`the arrow is broken across an import`", "unsat")])
  , ("unfold-named-calls", [("`named and negated`", "unsat")])
  , ("unfold-recursive", [])
  , ("unfold-rules", [])
  , ("unsat-requirement",
      [ ("`a requirement nobody can meet`", "unreachable-outcome"), ("`a requirement nobody can meet`", "unsat") ])
  , ("unsat", [("`nobody can satisfy this`", "unsat")])
  , ("vacuous-guard", [("`the second hurdle is not one`", "vacuous-guard")])
  -- Two rules of it can never be TRUE, those with one argument twice. That is
  -- not said: a condition that holds a local definition is never one with
  -- another ('L4.Analysis.Identity.steady').
  , ("where-local-copies", [])
  , ("where-recursive", [])
  , ("wide-alternatives", [])
  , ("where-transparency",
      [ ("`behind a let`", "unsat"), ("`behind a where`", "unsat"), ("`behind two hops`", "unsat")
      , ("flat", "unsat"), ("parameterised", "unsat") ])
  , ("written-guards",
      [ ("`a hurdle in a definition`", "vacuous-guard"), ("`a hurdle in a row`", "vacuous-guard")
      , ("`a hurdle in an ELSE`", "vacuous-guard"), ("`a hurdle in an OTHERWISE`", "vacuous-guard")
      , ("`a hurdle in an alternative under a NOT`", "dead-branch"), ("`a hurdle in the requirement`", "vacuous-guard")
      , ("`a hurdle in two brackets`", "vacuous-guard"), ("`a hurdle in two parts`", "vacuous-guard")
      , ("`a hurdle inside a NOT`", "vacuous-guard"), ("`a hurdle inside a limb`", "vacuous-guard")
      , ("`a hurdle through a call`", "vacuous-guard"), ("`a hurdle through an infix call`", "vacuous-guard")
      , ("`a hurdle under a NOT in an alternative`", "vacuous-guard"), ("`a hurdle under a NOT`", "dead-branch") ])
  ]

-- | A rule written as clauses that, read through, passes the bound on what is
-- read through, and a rule that calls it. Each clause tests two MAYBE inputs
-- with patterns that bind a name, so every clause draws the ones after it
-- twice.
tooLongCalleeSource :: String
tooLongCalleeSource = unlines $
  ["GIVEN m IS A MAYBE NUMBER", "      k IS A MAYBE NUMBER", "GIVETH A BOOLEAN"]
    <> [ "DECIDE bigrule (JUST x) (JUST y) IS x GREATER THAN " <> show i <> " AND y GREATER THAN " <> show i | i <- [0 .. 10 :: Int] ]
    <> [ "DECIDE bigrule m k IS FALSE", ""
       , "GIVEN p IS A MAYBE NUMBER", "      q IS A MAYBE NUMBER", "      f IS A BOOLEAN", "GIVETH A BOOLEAN"
       , "DECIDE caller p q f IS bigrule p q OR f" ]

-- | Run @l4 verify --json@ and assert it exits 2 with a finding of this kind.
-- Both halves: exit 2 alone would be satisfied by a fixture that reports
-- something else.
expectFinding :: Runner -> [String] -> String -> IO ()
expectFinding run args kind = do
  (code, env) <- jsonRun run ("verify" : "--json" : args)
  code `shouldBe` ExitFailure 2
  unless (any ((kind `elem`) . snd) (findingKinds env)) $
    expectationFailure ("expected a " ++ show kind ++ " finding, got " ++ show (findingKinds env))

----------------------------------------------------------------------------
-- l4 coverage
----------------------------------------------------------------------------

-- | Each decision in an @l4 verify@ JSON report, with the kinds of its
-- findings, in report order. A decision that was not analysed has none.
findingKinds :: Value -> [(String, [String])]
findingKinds env = [ (nm, map fst sites) | (nm, sites) <- findingSites env ]

-- | Each decision in an @l4 verify@ JSON report, with the kind and site of
-- each of its findings, in report order.
findingSites :: Value -> [(String, [(String, String)])]
findingSites env =
  [ (nm, [ (k, s) | f <- arrayAt "findings" d, Just k <- [stringAt "kind" f], Just s <- [stringAt "site" f] ])
  | d <- decisionsIn env, Just nm <- [stringAt "name" d] ]

-- | Every finding object in an @l4 verify@ JSON report, with the name of its
-- decision.
findingObjects :: Value -> [(String, Value)]
findingObjects env =
  [ (nm, f) | d <- decisionsIn env, Just nm <- [stringAt "name" d], f <- arrayAt "findings" d ]

-- | Where each finding of a decision is written in the source, as
-- (line, column), for the findings that say.
writtenAtOf :: Value -> String -> [(Int, Int)]
writtenAtOf env nm =
  [ (line, col)
  | (nm', f) <- findingObjects env, nm' == nm
  , Just w <- [field "writtenAt" f], Just line <- [intAt "line" w], Just col <- [intAt "column" w] ]

messagesOf :: Value -> String -> [String]
messagesOf env nm = [ m | (nm', f) <- findingObjects env, nm' == nm, Just m <- [stringAt "message" f] ]
