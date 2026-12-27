-- | Black-box tests of @l4 verify@: the findings of each decision, read from
-- the JSON report where it carries them and from targeted lines of the text
-- report where it does not.
module CliTest.Verify (spec, fixtures) where

import Control.Monad (forM_, unless)
import Data.Aeson (Value (..))
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, nub, sort)
import Data.Maybe (isJust)
import System.Directory (copyFile, createDirectoryIfMissing, makeAbsolute)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import CliTest.Common
import CliTest.Report hiding (fixtures)

verifyFixture :: String -> FilePath
verifyFixture n = fixtureDir </> "verify" </> (n <> ".l4")

fixtures :: [FilePath]
fixtures = map (verifyFixture . fst) verifyFindingsTable <> map refuseFixture refuseFixtureNames

-- | A fixture of the rules that may refuse, which sit among the command-line
-- fixtures with the other @verify-*@ files.
refuseFixture :: String -> FilePath
refuseFixture n = fixtureDir </> ("verify-refuse" <> (if null n then "" else "-" <> n) <> ".l4")

refuseFixtureNames :: [String]
refuseFixtureNames =
  [ "", "answers", "calls", "clauses", "contradiction", "imports", "lib", "mid", "mixed", "none", "number"
  , "one-path", "own-tbd", "quoted", "tbd-lib", "tbd-only", "tbd", "twohop", "ymd" ]

spec :: FilePath -> Spec
spec bin = describe "l4 verify" $ do
  let run = runner bin
      l4 = run Nothing
      verifyJson args = jsonRun run ("verify" : "--json" : args)

  it "reports no findings on a clean module and exits 0" $ do
    (code, sout, serr) <- l4 ["verify", verifyFixture "clean"]
    code `shouldBe` ExitSuccess
    unless ("2 decisions checked: no findings" `isInfixOf` sout) $
      expectationFailure ("expected a summary with no findings\n" ++ sout ++ serr)

  it "states its propositional bound in the report, not only in --help" $ do
    (_, sout, _) <- l4 ["verify", verifyFixture "clean"]
    sout `shouldSatisfy` ("a propositional check" `isInfixOf`)
    sout `shouldSatisfy` ("silence is not a proof" `isInfixOf`)

  it "states the same bound in --help, where a caller reads it first" $ do
    (_, sout, _) <- l4 ["verify", "--help"]
    sout `shouldSatisfy` ("PROPOSITIONAL" `isInfixOf`)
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
    map fst (writtenAtOf env "`a hurdle in a definition`") `shouldBe` [60, 60]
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
  -- once for each use, placed where the definition writes it (or, for a bare
  -- parameter, at the argument the use passes in). The first two decisions
  -- get a finding nothing in them deserves, at the `c` each use repeats: the
  -- limit --help states.
  it "reports a condition in a local definition used twice, once for each use" $ do
    (_, env) <- verifyJson [verifyFixture "definition-used-twice"]
    let found = findingSites env
        redundantAt sites = Just [ ("vacuous-guard", site) | site <- sites ]
        conjunct i = "body.and[" ++ show (i :: Int) ++ "]"
        alternative i = "body.and[1].or[" ++ show (i :: Int) ++ "]"
    lookup "`both qualify`" found `shouldBe` redundantAt (map conjunct [1, 3])
    lookup "`either qualifies`" found `shouldBe` redundantAt ["body.or[1]", "body.or[3]"]
    lookup "`a parameter twice`" found `shouldBe` redundantAt (map conjunct [0, 1])
    lookup "`the same call twice`" found `shouldBe` redundantAt (map conjunct [0 .. 3])
    lookup "`a name twice`" found `shouldBe` redundantAt (map conjunct [1 .. 4])
    lookup "`a LET name twice`" found `shouldBe` redundantAt (map conjunct [1 .. 4])
    lookup "`a name twice in an OR`" found `shouldBe` redundantAt (map alternative [0 .. 3])
    lookup "`a definition with no parameters twice`" found
      `shouldBe` redundantAt ["body.and[2]", "body.and[2].or[0].and[0]", "body.and[2].or[0].and[1]"]
    map (map fst . writtenAtOf env)
        [ "`both qualify`", "`either qualifies`", "`a parameter twice`", "`the same call twice`"
        , "`a name twice`", "`a LET name twice`", "`a name twice in an OR`"
        , "`a definition with no parameters twice`" ]
      `shouldBe` [[18, 18], [30, 30], [38, 38], [52, 52, 52, 52], [60, 60, 60, 60], [65, 65, 65, 65], [76, 76, 76, 76], [87, 89, 89]]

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
      stats clauses `shouldBe` stats hand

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
      text `shouldSatisfy` ("skipped 1 decision that does not return BOOLEAN" `isInfixOf`)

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
      text `shouldSatisfy` ("skipped 2 decisions that do not return BOOLEAN" `isInfixOf`)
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
  -- opaque is named, on its rule and in the summary.
  it "leaves a call opaque, and names it, when its meaning is too large" $ do
    (_, env) <- verifyJson [verifyFixture "unfold-calls", "--max-nodes", "5"]
    summaryInt "analysed" env `shouldBe` Just 5
    summaryInt "callsLeftOpaque" env `shouldBe` Just 1
    lookup "`the arrow is broken`" (findingKinds env) `shouldBe` Just []
    (_, sout, _) <- l4 ["verify", verifyFixture "unfold-calls", "--max-nodes", "5"]
    sout `shouldSatisfy` ("not read through in `the arrow is broken`: `the offence is made out`" `isInfixOf`)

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
    forM_ verifyFindingsTable \(name, expected) ->
      it (name <> ".l4") $ do
        (code, env) <- verifyJson [verifyFixture name]
        sort (nub [ (nm, k) | (nm, kinds) <- findingKinds env, k <- kinds ]) `shouldBe` sort expected
        code `shouldBe` (if null expected then ExitSuccess else ExitFailure 2)

  mayRefuseSpec bin

  reportSpec bin "verify" (verifyFixture "dead-branch") "l4 verify"

----------------------------------------------------------------------------
-- A rule that may refuse
----------------------------------------------------------------------------

-- | A rule that may refuse is analysed as any other and MARKED, never listed
-- clean. @l4 verify@ reads a REFUSE as one opaque leaf, so @combo@, which can
-- only refuse or be FALSE, has no finding, and a report that said no more
-- would list it as a rule with nothing wrong with it. One file per way a
-- refusal can be in reach of a rule, and the controls: the rule itself, a
-- refusal on one path or in a local definition, a rule that only reads a rule
-- that refuses, a refusal reached through an import, the prelude's TBD, which
-- is set apart (not marked, and warned of, unless another refusal is in
-- reach), a TBD of a file's own, which it does not set apart, a date written
-- with YMD, no refusal at all, and a marked rule beside a real finding.
mayRefuseSpec :: FilePath -> Spec
mayRefuseSpec bin = describe "a rule that may refuse" $ do
  let run = runner bin
      l4 = run Nothing
      verifyJson args = jsonRun run ("verify" : "--json" : args)
      textOf args = (\(code, sout, _) -> (code, lines sout)) <$> l4 ("verify" : args)

  -- `eligible`, which `combo` calls and which has no refusal in reach, is the
  -- control. The marked rule leaves the exit status alone unless
  -- --fail-on-may-refuse is given.
  it "marks a rule that can only refuse or be FALSE, and does not list it as clean" $ do
    (code, out) <- textOf [refuseFixture ""]
    code `shouldBe` ExitSuccess
    out `shouldSatisfy`
      ([ "  combo  MAY REFUSE; no findings where it answers"
       , "    may refuse with: \"minors are not modelled\"" ] `isInfixOf`)
    out `shouldSatisfy` ("  2 decisions checked: no findings where it answers" `elem`)
    out `shouldSatisfy`
      ("  1 decision may refuse: it is marked above with its reasons, and is not reported as clean." `elem`)
    out `shouldSatisfy` (not . elem "  2 decisions checked: no findings")
    -- the control is not listed at all: it has nothing to say
    out `shouldSatisfy` (not . any ("eligible" `isInfixOf`))
    (_, env) <- verifyJson [refuseFixture ""]
    mayRefuseByDecision env `shouldBe` [("combo", ["minors are not modelled"])]
    case [ d | d <- decisionsIn env, stringAt "name" d == Just "combo" ] of
      [d] -> do
        field "analysed" d `shouldBe` Just (Bool True)
        field "mayRefuse" d `shouldBe` Just (Bool True)
        arrayAt "findings" d `shouldBe` []
      other -> expectationFailure ("expected one entry for combo, got " ++ show (length other))
    [ isJust (field "mayRefuse" d) | d <- decisionsIn env, stringAt "name" d == Just "eligible" ] `shouldBe` [False]
    field "ok" env `shouldBe` Just (Bool True)
    field "failOnMayRefuse" env `shouldBe` Just (Bool False)
    forM_ [("decisions", 2), ("analysed", 2), ("skipped", 0), ("findings", 0), ("mayRefuse", 1), ("placeholders", 0)] \(k, n) ->
      (k, summaryInt k env) `shouldBe` (k, Just n)
    -- `--decision` picks which rules are looked at, marked ones included
    (_, only) <- verifyJson [refuseFixture "", "--decision", "eligible"]
    mayRefuseByDecision only `shouldBe` []
    summaryInt "mayRefuse" only `shouldBe` Just 0

  -- The switch makes a rule that may refuse fail the run, as a finding does:
  -- exit 2, and ok false. Where nothing may refuse it changes nothing.
  it "fails on a rule that may refuse, with --fail-on-may-refuse, and only then" $ do
    (code, out) <- textOf ["--fail-on-may-refuse", refuseFixture ""]
    code `shouldBe` ExitFailure 2
    out `shouldSatisfy`
      ("  1 decision may refuse: it is marked above with its reasons, and is not reported as clean. --fail-on-may-refuse is set, so the run fails." `elem`)
    (jsonCode, env) <- verifyJson ["--fail-on-may-refuse", refuseFixture ""]
    jsonCode `shouldBe` ExitFailure 2
    field "ok" env `shouldBe` Just (Bool False)
    field "failOnMayRefuse" env `shouldBe` Just (Bool True)
    -- the findings are what they were: a rule that may refuse is a mark, not a finding
    summaryInt "findings" env `shouldBe` Just 0
    (cleanCode, cleanOut) <- textOf ["--fail-on-may-refuse", verifyFixture "clean"]
    cleanCode `shouldBe` ExitSuccess
    cleanOut `shouldSatisfy` (not . any ("is set, so the run fails" `isInfixOf`))
    -- a rule whose only refusal in reach is TBD is no rule that may refuse
    (tbdCode, _) <- textOf ["--fail-on-may-refuse", refuseFixture "tbd-only"]
    tbdCode `shouldBe` ExitSuccess

  it "describes the mark and the switch in --help" $ do
    (_, sout, _) <- l4 ["verify", "--help"]
    sout `shouldSatisfy` ("--fail-on-may-refuse" `isInfixOf`)
    sout `shouldSatisfy` ("A RULE THAT MAY REFUSE" `isInfixOf`)
    sout `shouldSatisfy` ("no findings where it answers" `isInfixOf`)

  -- The reasons are those of every REFUSE that evaluating the rule may reach:
  -- one on one path only, one in a local definition, in a BRANCH or a LET, and
  -- two of them, each listed. The rule is analysed, so a finding in it, were
  -- there one, would be reported.
  it "marks a rule that refuses on one path only, in a BRANCH, in a WHERE or a LET, or twice" $ do
    (_, env) <- verifyJson [refuseFixture "one-path"]
    mayRefuseByDecision env `shouldBe`
      [ ("`refuses on one path`", ["the rule does not say what happens when y is false"])
      , ("`refuses in a local definition`", ["the rest is not modelled"])
      , ("`refuses twice`", ["the first reason", "the second reason"])
      , ("`refuses in a BRANCH`", ["no row of the branch applies"])
      , ("`refuses in a LET`", ["the rest is not modelled, in a LET"])
      ]
    (_, out) <- textOf [refuseFixture "one-path"]
    out `shouldSatisfy`
      ([ "    may refuse with: \"the first reason\""
       , "    may refuse with: \"the second reason\"" ] `isInfixOf`)
    forM_ [("analysed", 5), ("skipped", 0), ("mayRefuse", 5)] \(k, n) ->
      (k, summaryInt k env) `shouldBe` (k, Just n)

  -- A rule that only READS a rule that refuses has no REFUSE written in it,
  -- but evaluating it forces the one that does, so it may refuse too, with
  -- that reason; and so does a rule that reads that one.
  it "marks a rule that only reads a rule that refuses, however many steps away" $ do
    (_, env) <- verifyJson [refuseFixture "calls"]
    mayRefuseByDecision env `shouldBe`
      [ ("`the exception is modelled`", ["the exception is not modelled yet"])
      , ("`reads the refusal`", ["the exception is not modelled yet"])
      , ("`reads the rule that reads the refusal`", ["the exception is not modelled yet"])
      ]
    summaryInt "analysed" env `shouldBe` Just 3

  -- The refusal may be in another file. A call to an imported rule with no
  -- refusal in reach is not marked. The prelude's TBD, which refuses, is set
  -- apart: a rule whose only refusal in reach is TBD is not marked, and is
  -- warned of; one with another refusal in reach is marked, and its reasons
  -- do not list TBD.
  it "marks a rule whose refusal is reached through an import, and sets the prelude's TBD apart" $ do
    (_, env) <- verifyJson [refuseFixture "imports"]
    mayRefuseByDecision env `shouldBe`
      [ ("`reads an imported refusal`", ["the age limit is not modelled"])
      , ("`reads TBD and a refusal`", ["the age limit is not modelled"])
      ]
    lookup "`reads a plain import`" (findingKinds env) `shouldBe` Just []
    lookup "`reads TBD`" (findingKinds env) `shouldBe` Just []
    -- both rules that reach TBD are warned of, the marked one too
    placeholdersByDecision env `shouldBe`
      [ ("`reads TBD`", [tbdReason]), ("`reads TBD and a refusal`", [tbdReason]) ]
    forM_ [("analysed", 4), ("mayRefuse", 2), ("placeholders", 2)] \(k, n) ->
      (k, summaryInt k env) `shouldBe` (k, Just n)
    -- the text warns separately, and counts the warnings in its notes
    (_, out) <- textOf [refuseFixture "imports"]
    length (filter (== tbdWarning) out) `shouldBe` 2
    out `shouldSatisfy`
      ("  TBD, the placeholder for a rule not yet written, is reached by 2 decisions above; each is named there." `elem`)
    out `shouldSatisfy` ([ "  `reads TBD`  no findings", tbdWarning ] `isInfixOf`)

  -- `l4 verify` sets apart the prelude's TBD, found by where it is defined: a
  -- TBD of the file's own, and a REFUSE that says what the prelude's TBD says,
  -- are refusals like any other, and the rules that reach them are marked.
  it "marks a rule that reaches a TBD of the file's own, or a REFUSE worded like the prelude's" $ do
    (_, env) <- verifyJson [refuseFixture "own-tbd"]
    mayRefuseByDecision env `shouldBe`
      [ ("TBD", ["this TBD is the file's own"])
      , ("`reads its own TBD`", ["this TBD is the file's own"])
      , ("`says what the prelude's TBD says`", [tbdReason])
      ]
    placeholdersByDecision env `shouldBe` []
    summaryInt "placeholders" env `shouldBe` Just 0

  -- The warning for TBD goes on every decision that reaches it, whatever
  -- becomes of the decision: analysed (through an import, or through a helper
  -- in the file), skipped (here a rule that does not return a boolean), or
  -- marked for another refusal, whose reason is then the only one listed.
  it "warns of TBD on every decision that reaches it: analysed, skipped or marked" $ do
    (_, env) <- verifyJson [refuseFixture "tbd"]
    placeholdersByDecision env `shouldBe`
      [ ("`reads TBD through an import`", [tbdReason])
      , ("`the helper`", [tbdReason])
      , ("`reads TBD through a helper`", [tbdReason])
      , ("`a number that reads TBD`", [tbdReason])
      , ("`reads TBD and a refusal in numbers`", [tbdReason])
      ]
    mayRefuseByDecision env `shouldBe` [("`reads TBD and a refusal in numbers`", ["the lib number is not modelled"])]
    case [ d | d <- decisionsIn env, stringAt "name" d == Just "`a number that reads TBD`" ] of
      [d] -> do
        field "analysed" d `shouldBe` Just (Bool False)
        field "mayRefuse" d `shouldBe` Nothing
      other -> expectationFailure ("expected one entry for the number rule, got " ++ show (length other))
    forM_ [("decisions", 5), ("analysed", 4), ("skipped", 1), ("mayRefuse", 1), ("placeholders", 5)] \(k, n) ->
      (k, summaryInt k env) `shouldBe` (k, Just n)
    (_, out) <- textOf [refuseFixture "tbd"]
    length (filter (== tbdWarning) out) `shouldBe` 5

  -- TBD is the prelude's when `l4` reads the prelude built into it, or one in a
  -- checkout's jl4-core/libraries; a prelude it loads from another directory is
  -- not recognised, so its TBD is an ordinary refusal and the rule is marked,
  -- with TBD's reason, and not warned of as a placeholder. The same file under
  -- the built-in prelude is the control.
  it "does not recognise a prelude loaded from another directory: its TBD is an ordinary refusal" $
    withSystemTempDirectory "l4-verify-libcopy" \dir -> do
      absDir <- makeAbsolute dir
      let libcopy = absDir </> "libcopy"
      createDirectoryIfMissing True libcopy
      copyFile (".." </> "jl4-core" </> "libraries" </> "prelude.l4") (libcopy </> "prelude.l4")
      copyFile (refuseFixture "tbd-only") (absDir </> "tbd-only.l4")
      parentEnv <- getEnvironment
      let notLibrary (k, _) = k /= "JL4_LIBRARY_PATH"
          copyEnv = ("JL4_LIBRARY_PATH", libcopy) : filter notLibrary parentEnv
          builtInEnv = filter notLibrary parentEnv
      (_, copied) <- jsonRunWith run (Just copyEnv) ["verify", "--json", absDir </> "tbd-only.l4"]
      mayRefuseByDecision copied `shouldBe` [("`reads TBD`", [tbdReason])]
      placeholdersByDecision copied `shouldBe` []
      (_, builtIn) <- jsonRunWith run (Just builtInEnv) ["verify", "--json", absDir </> "tbd-only.l4"]
      mayRefuseByDecision builtIn `shouldBe` []
      placeholdersByDecision builtIn `shouldBe` [("`reads TBD`", [tbdReason])]
      lookup "`reads TBD`" (findingKinds builtIn) `shouldBe` Just []

  -- A rule that is not analysed keeps the reason it was not, and is marked all
  -- the same if it may refuse, with its reasons: the switch is about a rule that
  -- may refuse, which is read off what is written, and not about whether
  -- `l4 verify` could analyse it, so a rule that grows past --max-nodes, or is
  -- written as clauses it cannot break down, must not turn the switch off.
  it "marks a rule that may refuse and is not analysed, and keeps the reason it was not" $ do
    let entryOf nm env = case [ d | d <- decisionsIn env, stringAt "name" d == Just nm ] of
          [d] -> d
          other -> error ("expected one entry for " ++ nm ++ ", got " ++ show (length other))
        reasonOf d = maybe "" id (stringAt "reason" d)
    (_, big) <- verifyJson ["--max-nodes", "2", refuseFixture ""]
    mayRefuseByDecision big `shouldBe` [("combo", ["minors are not modelled"])]
    field "analysed" (entryOf "combo" big) `shouldBe` Just (Bool False)
    reasonOf (entryOf "combo" big) `shouldSatisfy` ("more than 2 nodes" `isInfixOf`)
    field "analysed" (entryOf "eligible" big) `shouldBe` Just (Bool True)
    forM_ [("analysed", 1), ("skipped", 1), ("mayRefuse", 1)] \(k, n) ->
      (k, summaryInt k big) `shouldBe` (k, Just n)
    (_, bigOut) <- textOf ["--max-nodes", "2", refuseFixture ""]
    bigOut `shouldSatisfy`
      ([ "  combo  MAY REFUSE; not analysed"
       , "    may refuse with: \"minors are not modelled\"" ] `isInfixOf`)
    bigOut `shouldSatisfy`
      ("  1 decision may refuse: it is marked above with its reasons, and is not reported as clean." `elem`)
    bigOut `shouldSatisfy` any ("  skipped combo: its normal form has more than 2 nodes" `isPrefixOf`)
    (_, clauses) <- verifyJson [refuseFixture "clauses"]
    mayRefuseByDecision clauses `shouldBe` [("`flag is set`", ["an unset flag is not modelled"])]
    field "analysed" (entryOf "`flag is set`" clauses) `shouldBe` Just (Bool False)
    reasonOf (entryOf "`flag is set`" clauses) `shouldSatisfy` ("there is nothing in it to check" `isInfixOf`)
    -- one that does not return a boolean, and the control that refuses nowhere
    (_, nums) <- verifyJson [refuseFixture "number"]
    mayRefuseByDecision nums `shouldBe` [("`a number that may refuse`", ["there is no number then"])]
    reasonOf (entryOf "`a number that may refuse`" nums) `shouldSatisfy` ("does not return a BOOLEAN" `isInfixOf`)
    field "mayRefuse" (entryOf "`a number`" nums) `shouldBe` Nothing

  -- ... and the switch fails on each of them, which it would not if the mark
  -- waited for the analysis. None has a finding, so each exits 0 without it.
  it "fails on a rule that may refuse and is not analysed, with --fail-on-may-refuse" $
    forM_ [ ["--max-nodes", "2", refuseFixture ""], [refuseFixture "clauses"], [refuseFixture "number"] ] \args -> do
      (plain, _) <- textOf ("--color" : "never" : args)
      (args, plain) `shouldBe` (args, ExitSuccess)
      (strict, strictOut) <- textOf ("--fail-on-may-refuse" : args)
      (args, strict) `shouldBe` (args, ExitFailure 2)
      strictOut `shouldSatisfy` any ("--fail-on-may-refuse is set, so the run fails." `isSuffixOf`)
      (_, env) <- verifyJson ("--fail-on-may-refuse" : args)
      field "ok" env `shouldBe` Just (Bool False)

  -- A refusal two imports away. The file imports `verify-refuse-mid`, which
  -- imports `verify-refuse-lib`, where the REFUSE is: no module the file imports
  -- writes one, so a rule is marked only if the modules read are every module
  -- reached, and not only the ones imported directly.
  it "marks a rule whose refusal is two imports away" $ do
    (_, env) <- verifyJson [refuseFixture "twohop"]
    mayRefuseByDecision env `shouldBe`
      [ ("`reads the age limit, two imports away`", ["the age limit is not modelled"]) ]
    lookup "`reads the plain rule, two imports away`" (findingKinds env) `shouldBe` Just []
    forM_ [("analysed", 2), ("mayRefuse", 1)] \(k, n) ->
      (k, summaryInt k env) `shouldBe` (k, Just n)

  -- A message with a double quote, a backslash and a line break is shown in the
  -- text the way a string literal is written, so the line stays one line; the
  -- JSON `refusals` hold it as it is.
  it "shows a refusal message that holds a quote or a line break as a string literal" $ do
    (_, out) <- textOf [refuseFixture "quoted"]
    out `shouldSatisfy` ("    may refuse with: \"say \\\"no\\\" to 5\\\\6\\nthen stop\"" `elem`)
    (_, env) <- verifyJson [refuseFixture "quoted"]
    mayRefuseByDecision env `shouldBe` [("`a message with a quote`", ["say \"no\" to 5\\6\nthen stop"])]

  -- The control: no refusal in the file, so nothing is marked, the report says
  -- nothing of refusing, and the finding on the contradiction is still
  -- reported, with its exit status.
  it "marks nothing, and reports as before, where no refusal is in reach" $ do
    (code, out) <- textOf [refuseFixture "none"]
    code `shouldBe` ExitFailure 2
    out `shouldSatisfy` (not . any (\l -> "may refuse" `isInfixOf` l || "MAY REFUSE" `isInfixOf` l))
    (_, env) <- verifyJson [refuseFixture "none"]
    mayRefuseByDecision env `shouldBe` []
    lookup "`a requirement nobody can meet`" (findingKinds env) `shouldBe` Just ["unsat"]
    lookup "`a rule with nothing wrong`" (findingKinds env) `shouldBe` Just []
    forM_ [("analysed", 2), ("skipped", 0), ("mayRefuse", 0)] \(k, n) ->
      (k, summaryInt k env) `shouldBe` (k, Just n)

  -- A marked rule does not hide the findings of the rules beside it, and the
  -- exit status is theirs alone. A rule that is not analysed for another
  -- reason, here one that does not return a boolean, keeps that reason, and is
  -- marked.
  it "keeps the findings of the rules beside a marked one, and exits on those alone" $ do
    (code, _) <- textOf [refuseFixture "mixed"]
    code `shouldBe` ExitFailure 2
    (_, env) <- verifyJson [refuseFixture "mixed"]
    mayRefuseByDecision env `shouldBe`
      [ ("`may refuse`", ["this is not modelled"])
      , ("`a number that may refuse`", ["there is no number then"])
      ]
    lookup "`nobody can meet this`" (findingKinds env) `shouldBe` Just ["unsat"]
    lookup "`may refuse`" (findingKinds env) `shouldBe` Just []
    case [ d | d <- decisionsIn env, stringAt "name" d == Just "`a number that may refuse`" ] of
      [d] -> do
        field "analysed" d `shouldBe` Just (Bool False)
        field "mayRefuse" d `shouldBe` Just (Bool True)
        stringAt "reason" d `shouldSatisfy` maybe False ("does not return a BOOLEAN" `isInfixOf`)
      other -> expectationFailure ("expected one entry for the number rule, got " ++ show (length other))
    forM_ [("decisions", 3), ("analysed", 2), ("skipped", 1), ("mayRefuse", 2), ("findings", 1)] \(k, n) ->
      (k, summaryInt k env) `shouldBe` (k, Just n)

  -- A finding in a rule that may refuse is reported exactly as it would be
  -- anywhere, and the rule is marked as well. The same contradiction in a rule
  -- with nothing to refuse is reported and not marked.
  it "reports a finding in a rule that may refuse, and marks the rule" $ do
    (code, out) <- textOf [refuseFixture "contradiction"]
    code `shouldBe` ExitFailure 2
    out `shouldSatisfy`
      ([ "  `needs y and not y`  MAY REFUSE; 1 finding"
       , "    may refuse with: \"z is not modelled\"" ] `isInfixOf`)
    out `shouldSatisfy` ("  `needs y and not y, no refusal`  1 finding" `elem`)
    (_, env) <- verifyJson [refuseFixture "contradiction"]
    lookup "`needs y and not y`" (findingKinds env) `shouldBe` Just ["unsat"]
    lookup "`needs y and not y, no refusal`" (findingKinds env) `shouldBe` Just ["unsat"]
    mayRefuseByDecision env `shouldBe` [("`needs y and not y`", ["z is not modelled"])]
    field "ok" env `shouldBe` Just (Bool False)

  -- A rule that writes a date with YMD may refuse, even where the date is
  -- valid, because daydate's YMD refuses an out-of-range month or day and this
  -- reads what is written. It is still analysed (the contradiction in the
  -- second rule is found) and marked; a rule with no date is not.
  it "analyses and marks a rule that writes a date with YMD, valid or not" $ do
    (_, env) <- verifyJson [refuseFixture "ymd"]
    let ymdReasons =
          [ "YMD: that month has no such day in that year"
          , "YMD: the month is not a whole number from 1 to 12"
          , "YMD: the year is not a whole number" ]
    mayRefuseByDecision env `shouldBe` [("dated", ymdReasons), ("`dated and contradictory`", ymdReasons)]
    lookup "dated" (findingKinds env) `shouldBe` Just []
    lookup "`dated and contradictory`" (findingKinds env) `shouldBe` Just ["unsat"]
    lookup "`without a date`" (findingKinds env) `shouldBe` Just []
    forM_ [("analysed", 3), ("skipped", 0), ("mayRefuse", 2)] \(k, n) ->
      (k, summaryInt k env) `shouldBe` (k, Just n)

  -- A finding says what a rule does, and for a rule that may refuse it holds
  -- where the rule answers: deleting a condition can change when the rule
  -- refuses, and a refusal can come where the rule is thought to evaluate to
  -- TRUE, or to leave everyone in breach. So the seven findings that say so are
  -- worded "where the rule answers, ", each pinned here by its exact message.
  -- The control, the same entailed condition in a rule that cannot refuse,
  -- keeps the wording it had.
  it "says where the rule answers in the seven findings that say what a rule that may refuse does" $ do
    (_, env) <- verifyJson [refuseFixture "answers"]
    let messages nm = [ (k, m) | (nm', f) <- findingObjects env, nm' == nm, Just k <- [stringAt "kind" f], Just m <- [stringAt "message" f] ]
        answers = ("where the rule answers, " ++)
    messages "redundant"
      `shouldBe` [("vacuous-guard", "already implied by the conditions beside it, so it excludes nothing")]
    messages "`redundant, may refuse`"
      `shouldBe` [("vacuous-guard", answers "already implied by the conditions beside it, so it excludes nothing")]
    messages "`covered alternative`"
      `shouldBe` [("vacuous-guard", answers "already covered by the alternatives beside it, so it admits nothing new")]
    messages "`dead limb`"
      `shouldBe` [("dead-branch", answers "can never hold here; the rule reads the same without it")]
    messages "`scope entails requirement`"
      `shouldBe` [("unreachable-outcome", answers "the scope already implies the requirement, so the requirement adds nothing")]
    messages "`true for every assignment`"
      `shouldBe` [("unreachable-outcome", answers "TRUE for every input: its conditions do not affect the answer")]
    messages "`scope nobody is in`"
      `shouldBe` [("vacuous-guard", answers "the scope can never hold, so the rule reaches nobody (TRUE only vacuously)")]
    -- the double bind in `always in breach` says what its conditions do, not
    -- what the rule does, and keeps its wording
    messages "`always in breach`"
      `shouldBe` [ ("unreachable-outcome", answers "nobody in scope can meet the requirement: everyone it reaches is in breach")
                 , ("unsat", "these can never all hold at once here: a double bind") ]
    -- and only a rule that may refuse is worded so
    length (mayRefuseByDecision env) `shouldBe` 7
    lookup "redundant" (mayRefuseByDecision env) `shouldBe` Nothing

-- | Each decision of an @l4 verify --json@ report that is marked as one that
-- may refuse, with its reasons, in report order.
mayRefuseByDecision :: Value -> [(String, [String])]
mayRefuseByDecision env =
  [ (nm, [ r | v <- arrayAt "refusals" d, Just r <- [stringValue v] ])
  | d <- decisionsIn env, Just nm <- [stringAt "name" d], field "mayRefuse" d == Just (Bool True) ]

-- | Each decision of an @l4 verify --json@ report that reaches a placeholder
-- (the prelude's TBD), with the reasons of the placeholders, in report order.
placeholdersByDecision :: Value -> [(String, [String])]
placeholdersByDecision env =
  [ (nm, [ r | v <- arrayAt "placeholders" d, Just r <- [stringValue v] ])
  | d <- decisionsIn env, Just nm <- [stringAt "name" d], isJust (field "placeholders" d) ]

-- | The reason of the prelude's TBD.
tbdReason :: String
tbdReason = "TBD: this rule has not been written yet"

-- | The line of text under a decision that reaches the prelude's TBD.
tbdWarning :: String
tbdWarning = "    warning: reaches a placeholder (TBD), which refuses with \"" <> tbdReason <> "\""

-- | Each verify fixture, with the (decision, finding kind) pairs
-- @l4 verify --json@ reports on it.
verifyFindingsTable :: [(String, [(String, String)])]
verifyFindingsTable =
  [ ("clause-group-call", [])
  , ("clause-group-maybe", [])
  , ("clause-group-where", [])
  , ("clause-group", [])
  , ("clause-table-large", [])
  , ("clause-table", [])
  , ("clean", [])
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
  , ("manufactured-clauses", [])
  , ("nested", [("`the outer one`", "unsat")])
  , ("recursive-local-copies", [("same", "unsat")])
  , ("seam",
      [ ("`a requirement that adds nothing`", "unreachable-outcome")
      , ("`a rule that reaches nobody`", "vacuous-guard")
      , ("`everyone in scope is in breach`", "unreachable-outcome") ])
  , ("unfold-calls", [("`the arrow is broken`", "unsat")])
  , ("unfold-imports", [("`the arrow is broken across an import`", "unsat")])
  , ("unfold-named-calls", [("`named and negated`", "unsat")])
  , ("unfold-recursive", [])
  , ("unfold-rules", [])
  , ("unsat-requirement",
      [ ("`a requirement nobody can meet`", "unreachable-outcome"), ("`a requirement nobody can meet`", "unsat") ])
  , ("unsat", [("`nobody can satisfy this`", "unsat")])
  , ("vacuous-guard", [("`the second hurdle is not one`", "vacuous-guard")])
  , ("where-local-copies",
      [ ("`the same argument, through a local passed by name`", "unsat")
      , ("`the same argument, through a recursive local`", "unsat") ])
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
