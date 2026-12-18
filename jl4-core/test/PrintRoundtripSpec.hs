{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | Round-trip coverage for the 'L4.Print.prettyLayout' whole-module printer
-- (compiler review target T10): parse source, print it, and re-parse the
-- printed output. 'prettyLayout' is the printer the REPL and jl4-service use to
-- reconstruct a module; unlike ExactPrint (which feeds the @.ep.golden@ files)
-- it is exercised by no golden, so these unparseable-output regressions
-- (@DIVIDED@ without @BY@, a dropped @TIMEZONE IS@, and a GIVEN signature
-- jammed onto @DECLARE@/@ASSUME@) had no test guarding them.
--
-- The cases in 'keepsMeaning' go further: they check and run the printed
-- module, as @l4 batch@ does, and require the source's assertions to hold for
-- it too. The cases in 'keepsEveryTrace' do the same for files whose directives
-- are @#TRACE@s, with the @#TRACE@s kept in the printed module: @l4 batch@
-- leaves them out, so it does not run them.
module PrintRoundtripSpec (spec) where

import Base

import qualified Data.ByteString as BS
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8)
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.DirectiveFilter (filterIdeDirectives)
import L4.EvaluateLazy (AssertionOutcome (..), EvalDirectiveResult (..), EvalDirectiveValue (..), execEvalModuleWithEnv, prettyEvalDirectiveResult, resolveEvalConfig)
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Parser (execProgramParserWithHintPass)
import L4.Print (prettyLayout)
import L4.Syntax (Module, Resolved)
import L4.TracePolicy (apiDefaultPolicy)
import L4.TypeCheck (prettyCheckErrorWithContext)
import System.Directory (doesFileExist)
import System.FilePath ((</>))
import Test.Hspec

spec :: Spec
spec = do
  describe "prettyLayout output re-parses (review T10)" $ do
    roundtrips "DIVIDED BY" ["DIVIDED BY"] dividedSrc
    roundtrips "prefix EXPONENT power" [] exponentSrc
    roundtrips "TIMEZONE IS declaration" ["TIMEZONE IS"] timezoneSrc
    roundtrips "GIVEN-parametrised DECLARE" [] declareSrc
    roundtrips "GIVEN-parametrised ASSUME" [] assumeSrc
    roundtrips "a string literal with a line break and a tab" ["\"line\\nnext\\tend\""] lineBreakSrc
    roundtrips "a REFUSE body" ["REFUSE \"not modelled\""] refuseBodySrc
    roundtrips "a REFUSE in IF branches" ["THEN REFUSE \"young\"", "ELSE REFUSE \"old\""] refuseBranchSrc
    -- Whole operands, so a bracket around either REFUSE fails the case: the
    -- brackets here are the AND nested in an OR, and nothing else.
    roundtrips "a REFUSE inside AND, OR and PLUS, unbracketed" ["(REFUSE \"left\" AND b) OR REFUSE \"right\"", "1 PLUS REFUSE \"sum\""] refuseOperandSrc
    roundtrips "a REFUSE as a function's argument, unbracketed" ["double OF REFUSE \"argument\""] refuseArgumentSrc
    roundtrips "a REFUSE projected with 's" ["(REFUSE \"no record\")'s amount"] refuseProjectionSrc
    roundtrips "an #ASSERT REFUSED, with and without a reason" ["#ASSERT REFUSED r BECAUSE \"not modelled\"", "#ASSERT REFUSED r\n"] assertRefusedSrc
    roundtrips "an #ASSERT REFUSED of a BREACH with a BECAUSE of its own" ["#ASSERT REFUSED (BREACH BECAUSE \"b\") BECAUSE \"a\"", "#ASSERT REFUSED (BREACH BECAUSE \"b\")\n"] assertRefusedBreachSrc
    -- The grammar needs AT and WITH, and reads the events by layout, each at
    -- the indentation of the first. A module that is run again leaves its
    -- #TRACE out, so these are held only here.
    roundtrips "a #TRACE, with AT and WITH and its events indented below it" ["#TRACE `the duty` AT 0 WITH\n  PARTY Alice\n  DOES pay\n  AT 2\n  PARTY Bob\n"] traceSrc
    -- Bare, `AT start WHERE start MEANS 0 WITH` does not parse: the WHERE ends
    -- the start where the parser wants a WITH.
    roundtrips "a #TRACE whose start is a WHERE, in brackets" ["#TRACE `the duty` AT (", ") WITH\n  PARTY Alice"] traceWhereSrc
  -- Layouts that break lines, standing where something else is on the line
  -- before them or where a group (an AND, OR, RAND or ROR opens one) would
  -- flatten their line breaks. These cases pin no text: they hold the printer
  -- to printing rules that re-parse and give the same answers.
  describe "prettyLayout output re-parses into rules that answer the same" $ do
    keepsMeaning "a BRANCH wherever it stands" branchContextsSrc
    keepsMeaning "a named call with several arguments inside an AND or an OR" namedCallSrc
    keepsMeaning "a LET wherever it stands" letContextsSrc
    keepsMeaning "a chain of obligations joined by RAND or ROR" obligationChainSrc
    keepsMeaning "an obligation nested in another or in a BRANCH" obligationNestedSrc
    keepsMeaning "a decimal literal longer than a Double holds" longDecimalSrc
    keepsMeaning "a lambda whose input has no written type" untypedLambdaSrc
  -- Files of @#TRACE@s, in which each rule is run against events, so that a
  -- rule that prints as another one answers another verdict. The printed
  -- module keeps its @#TRACE@s, and each of them has to answer as it does in the
  -- source.
  describe "prettyLayout output re-parses into rules that give every #TRACE the answer it had" $ do
    -- A rule prints on one line, where an argument of its action that has parts
    -- of its own reads as one with the arguments after it: `transfer (EXACTLY
    -- 100) recipient` as `transfer EXACTLY 100 recipient`, in which `EXACTLY`
    -- takes `100 recipient`. One payment of 99, where 100 is due, leaves its
    -- rule open, and the other eleven #TRACEs are fulfilled.
    keepsEveryTrace "a rule whose action has an EXACTLY or a constructor on an argument before the last"
      ("jl4" </> "tests-cli" </> "fixtures" </> "batch-action-args.l4")
      \ answers -> map (== "FULFILLED") answers `shouldBe` True : False : replicate 10 True
    -- Rules under HENCE and LEST, in brackets, and several events.
    keepsEveryTrace "the deontic breach fixture"
      ("jl4" </> "examples" </> "ok" </> "deontic-breach-semantics.l4")
      \ answers -> length answers `shouldSatisfy` (> 30)
    -- A rule in an expression prints on one line, so each break its operands
    -- need has to be a hard one: a soft one collapses and jams their tokens.
    -- All five rules are fulfilled by their events.
    keepsEveryTrace "a rule whose clauses hold WITH, WHERE, BRANCH and LET"
      ("jl4" </> "tests-cli" </> "fixtures" </> "batch-rule-operands.l4")
      \ answers -> answers `shouldBe` replicate 5 "FULFILLED"

-- | Check and run @src@, whose directives are @#ASSERT@ lines that must all
-- hold; print the module as @l4 batch@ does (its directives dropped, then
-- 'prettyLayout'); and check and run the printed text with the same
-- @#ASSERT@ lines, which must all hold again.
keepsMeaning :: String -> T.Text -> Spec
keepsMeaning name src =
  it ("keeps the meaning of " <> name) $ do
    let asserts = filter ("#ASSERT" `T.isPrefixOf`) (T.lines src)
    printed <- holdsEvery (length asserts) "source" src
    void $ holdsEvery (length asserts) "printed module" (printed <> "\n" <> T.unlines asserts)

-- | Check and run a module, which has to check without an error, and require
-- @n@ directive results, each an assertion that holds. Gives the module as
-- @l4 batch@ prints it.
holdsEvery :: Int -> String -> T.Text -> IO T.Text
holdsEvery n what src = do
  (modul, results) <- checkedAndRun what src
  let failing = [ prettyEvalDirectiveResult res | res <- results, not (holds res) ]
  unless (length results == n && null failing) $
    expectationFailure $
      "in the " <> what <> ", " <> show (length results) <> " of " <> show n
        <> " assertions ran, and these did not hold:\n"
        <> T.unpack (T.unlines failing)
        <> "--- " <> what <> " ---\n" <> T.unpack src
  pure (prettyLayout (filterIdeDirectives modul))
  where
    holds (MkEvalDirectiveResult _ (Assertion Holds) _) = True
    holds _ = False

-- | Check a module, which has to check without an error, and run it. A module
-- that does not check can still run, and its assertions can hold: a printed
-- input `GIVEN x IS x5` names a type that does not exist, and `l4 batch`
-- refuses the module, but the evaluator never reads the type.
checkedAndRun :: String -> T.Text -> IO (Module Resolved, [EvalDirectiveResult])
checkedAndRun what src = do
  cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2025 1 1) (secondsToDiffTime 0))) apiDefaultPolicy
  case checkWithImports (vfsFromList []) src of
    Left errs ->
      fail ("the " <> what <> " did not check: " <> show errs <> "\n--- " <> what <> " ---\n" <> T.unpack src)
    Right r | not r.tcdSuccess ->
      fail ("the " <> what <> " did not check:\n" <> T.unpack (T.unlines (concatMap prettyCheckErrorWithContext r.tcdErrors)) <> "--- " <> what <> " ---\n" <> T.unpack src)
    Right r -> do
      (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      pure (r.tcdModule, results)

-- | Check and run a file of @#TRACE@s, print its module with 'prettyLayout',
-- its directives kept, and check and run the printed text. Each directive of
-- the printed text has to answer the very text that it answers in the file,
-- and @pinned@ is given the answers of the file, to hold that the file is the
-- one the case is about. A file in the repository, named from its root and read
-- from there or from a package directory (@cabal test@).
keepsEveryTrace :: String -> FilePath -> ([T.Text] -> Expectation) -> Spec
keepsEveryTrace name file pinned =
  it ("keeps the answers of " <> name) $ do
    inPackage <- doesFileExist "jl4-core.cabal"
    src <- decodeUtf8 <$> BS.readFile (if inPackage then ".." </> file else file)
    (modul, results) <- checkedAndRun "source" src
    let printed = prettyLayout modul
        answers = map prettyEvalDirectiveResult results
    pinned answers
    (_, printedResults) <- checkedAndRun "printed module" printed
    map prettyEvalDirectiveResult printedResults `shouldBe` answers

-- | Assert that @src@ parses, its 'prettyLayout' contains every @mustContain@
-- fragment, and that printed output parses again. A pure re-parse check catches
-- the DIVIDED/DECLARE/ASSUME breaks; TIMEZONE loss is silent (the rest still
-- parses), so it is pinned with a containment assertion.
roundtrips :: String -> [T.Text] -> T.Text -> Spec
roundtrips name mustContain src =
  it ("round-trips " <> name) $ do
    let uri = toNormalizedUri (Uri "file:///print-roundtrip-spec")
    case execProgramParserWithHintPass uri src of
      Left errs -> expectationFailure ("fixture source failed to parse: " <> show errs)
      Right (modul, _hints, _warnings) -> do
        let printed = prettyLayout modul
        for_ mustContain $ \needle ->
          unless (needle `T.isInfixOf` printed) $
            expectationFailure $
              "printed output is missing " <> show needle <> ":\n" <> T.unpack printed
        case execProgramParserWithHintPass uri printed of
          Left errs ->
            expectationFailure $
              "prettyLayout output did NOT re-parse:\n--- printed ---\n"
                <> T.unpack printed
                <> "\n--- errors ---\n"
                <> show errs
          Right _ -> pure ()

dividedSrc :: T.Text
dividedSrc = T.unlines
  [ "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE half x IS x DIVIDED BY 2"
  ]

exponentSrc :: T.Text
exponentSrc = T.unlines
  [ "GIVETH A NUMBER"
  , "DECIDE e IS EXPONENT 2 10"
  ]

timezoneSrc :: T.Text
timezoneSrc = T.unlines
  [ "TIMEZONE IS \"Asia/Singapore\""
  , "GIVETH A NUMBER"
  , "DECIDE answer IS 42"
  ]

declareSrc :: T.Text
declareSrc = T.unlines
  [ "GIVEN a IS A TYPE"
  , "DECLARE Pair a HAS"
  , "    fst IS AN a"
  , "    snd IS AN a"
  ]

assumeSrc :: T.Text
assumeSrc = T.unlines
  [ "GIVEN a IS A TYPE"
  , "ASSUME emptyThing IS LIST OF a"
  ]

-- | A raw newline inside a printed string became a layout line break and took
-- the body's indentation, so the re-printed module held a different string
-- (smucclaw/l4-ide#1028). The escape must survive into the printed text.
lineBreakSrc :: T.Text
lineBreakSrc = T.unlines
  [ "GIVEN x IS A NUMBER"
  , "GIVETH A STRING"
  , "DECIDE s x IS"
  , "    IF x > 0"
  , "    THEN \"line\\nnext\\tend\""
  , "    ELSE \"no\""
  ]

-- | A REFUSE prints as the keyword and its literal, and stays one expression
-- wherever it sits: a body, a branch, an operand, an argument.
refuseBodySrc :: T.Text
refuseBodySrc = T.unlines
  [ "GIVETH A NUMBER"
  , "DECIDE r IS REFUSE \"not modelled\""
  ]

refuseBranchSrc :: T.Text
refuseBranchSrc = T.unlines
  [ "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE r x IS"
  , "    IF x > 18"
  , "    THEN REFUSE \"young\""
  , "    ELSE REFUSE \"old\""
  ]

refuseOperandSrc :: T.Text
refuseOperandSrc = T.unlines
  [ "GIVEN b IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "DECIDE p b IS REFUSE \"left\" AND b OR REFUSE \"right\""
  , ""
  , "GIVETH A NUMBER"
  , "DECIDE n IS 1 PLUS REFUSE \"sum\""
  ]

refuseArgumentSrc :: T.Text
refuseArgumentSrc = T.unlines
  [ "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE double x IS x TIMES 2"
  , ""
  , "GIVETH A NUMBER"
  , "DECIDE r IS double OF (REFUSE \"argument\")"
  ]

-- | The left of @'s@ is parsed as an atom (a literal, a name or a bracketed
-- expression), so a projected REFUSE must print in brackets.
refuseProjectionSrc :: T.Text
refuseProjectionSrc = T.unlines
  [ "DECLARE Rec HAS amount IS A NUMBER"
  , ""
  , "GIVETH A NUMBER"
  , "DECIDE a IS (REFUSE \"no record\")'s amount"
  ]

-- | The directive that asserts a refusal prints as written, its reason
-- included: a printer that dropped the BECAUSE would leave an assertion that
-- holds for any reason.
assertRefusedSrc :: T.Text
assertRefusedSrc = T.unlines
  [ "GIVETH A NUMBER"
  , "DECIDE r IS REFUSE \"not modelled\""
  , ""
  , "#ASSERT REFUSED r"
  , "#ASSERT REFUSED r BECAUSE \"not modelled\""
  ]

-- | A BECAUSE that a BREACH in the expression takes is outside every bracket
-- only when the printer leaves it there, and the parser rejects one there.
-- So the printer brackets an expression with an open tail, and the printed
-- directive parses as written.
assertRefusedBreachSrc :: T.Text
assertRefusedBreachSrc = T.unlines
  [ "#ASSERT REFUSED (BREACH BECAUSE \"b\")"
  , "#ASSERT REFUSED (IF TRUE THEN REFUSE \"a\" ELSE BREACH) BECAUSE \"a\""
  , "#ASSERT REFUSED (BREACH BECAUSE \"b\") BECAUSE \"a\""
  ]

-- | A BRANCH lays out one arm to a line, and the parser reads the arms from
-- the BRANCH keyword's own column, so a BRANCH has to indent from where it
-- stands: the whole body, an OTHERWISE, an operand of AND or PLUS, an
-- argument, the condition of an IF. Inside an AND its line breaks must also
-- survive the group the AND opens.
branchContextsSrc :: T.Text
branchContextsSrc = T.unlines
  [ "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`branch as body` x MEANS"
  , "  BRANCH"
  , "    IF x GREATER THAN 10 THEN 30"
  , "    IF x GREATER THAN 5 THEN 20"
  , "    IF x GREATER THAN 1 THEN 10"
  , "    OTHERWISE 0"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`branch in otherwise` x MEANS"
  , "  BRANCH"
  , "    IF x GREATER THAN 10 THEN 30"
  , "    OTHERWISE"
  , "      (BRANCH"
  , "         IF x GREATER THAN 5 THEN 20"
  , "         OTHERWISE 0)"
  , ""
  , "GIVEN x IS A NUMBER"
  , "      b IS A BOOLEAN"
  , "GIVETH A NUMBER"
  , "`branch arm conditions` x b MEANS"
  , "  BRANCH"
  , "    IF x GREATER THAN 10 AND b THEN 30"
  , "    IF x GREATER THAN 5 OR b THEN 20"
  , "    OTHERWISE 0"
  , ""
  , "GIVEN x IS A NUMBER"
  , "      b IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`branch under and` x b MEANS"
  , "  b AND (BRANCH IF x GREATER THAN 1 THEN TRUE"
  , "                OTHERWISE FALSE)"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`branch in sum` x MEANS"
  , "  1 PLUS"
  , "    (BRANCH"
  , "       IF x GREATER THAN 5 THEN 20"
  , "       OTHERWISE 0)"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`plus one` n MEANS n PLUS 1"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`branch in call` x MEANS"
  , "  `plus one` OF"
  , "    (BRANCH"
  , "       IF x GREATER THAN 5 THEN 20"
  , "       OTHERWISE 0)"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`branch in if` x MEANS"
  , "  IF"
  , "    (BRANCH"
  , "       IF x GREATER THAN 5 THEN TRUE"
  , "       OTHERWISE FALSE)"
  , "  THEN 1"
  , "  ELSE 2"
  , ""
  , "#ASSERT (LIST (`branch as body` 12), (`branch as body` 7), (`branch as body` 3), (`branch as body` 0)) EQUALS (LIST 30, 20, 10, 0)"
  , "#ASSERT (LIST (`branch in otherwise` 12), (`branch in otherwise` 7), (`branch in otherwise` 3)) EQUALS (LIST 30, 20, 0)"
  , "#ASSERT (LIST (`branch arm conditions` 12 TRUE), (`branch arm conditions` 12 FALSE), (`branch arm conditions` 3 TRUE), (`branch arm conditions` 3 FALSE)) EQUALS (LIST 30, 20, 20, 0)"
  , "#ASSERT (LIST (`branch under and` 2 TRUE), (`branch under and` 0 TRUE), (`branch under and` 2 FALSE)) EQUALS (LIST TRUE, FALSE, FALSE)"
  , "#ASSERT (LIST (`branch in sum` 7), (`branch in sum` 3)) EQUALS (LIST 21, 1)"
  , "#ASSERT (LIST (`branch in call` 7), (`branch in call` 3)) EQUALS (LIST 21, 1)"
  , "#ASSERT (LIST (`branch in if` 7), (`branch in if` 3)) EQUALS (LIST 1, 2)"
  ]

-- | A named call with several arguments prints them one to a line, and inside
-- an AND or an OR the line breaks must survive the group the connective opens.
-- `first only` is not symmetric in its arguments, so one that lost its name,
-- or swapped with its neighbour, changes an answer.
namedCallSrc :: T.Text
namedCallSrc = T.unlines
  [ "GIVEN p IS A BOOLEAN"
  , "      q IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`first only` p q MEANS p AND (NOT q)"
  , ""
  , "GIVEN p IS A BOOLEAN"
  , "      q IS A BOOLEAN"
  , "      r IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`first and last` p q r MEANS p AND (NOT q) AND r"
  , ""
  , "GIVEN x IS A NUMBER"
  , "      b IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`with under and` x b MEANS"
  , "  b AND (`first only` WITH p IS b, q IS (x GREATER THAN 5))"
  , ""
  , "GIVEN x IS A NUMBER"
  , "      b IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`with under or` x b MEANS"
  , "  (`first only` WITH q IS (x GREATER THAN 5), p IS b) OR (NOT b)"
  , ""
  , "GIVEN x IS A NUMBER"
  , "      b IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`three with under and` x b MEANS"
  , "  b AND (`first and last` WITH p IS b, q IS (x GREATER THAN 5), r IS TRUE)"
  , ""
  , "#ASSERT (LIST (`with under and` 2 TRUE), (`with under and` 7 TRUE), (`with under and` 2 FALSE)) EQUALS (LIST TRUE, FALSE, FALSE)"
  , "#ASSERT (LIST (`with under or` 2 TRUE), (`with under or` 7 TRUE), (`with under or` 7 FALSE)) EQUALS (LIST TRUE, FALSE, TRUE)"
  , "#ASSERT (LIST (`three with under and` 2 TRUE), (`three with under and` 7 TRUE), (`three with under and` 2 FALSE)) EQUALS (LIST TRUE, FALSE, FALSE)"
  ]

-- | A LET lays out its bindings and its body one to a line, and the parser
-- reads them from the LET keyword's own column, so a LET has to indent from
-- where it stands, and its line breaks must survive the group an AND opens.
letContextsSrc :: T.Text
letContextsSrc = T.unlines
  [ "GIVEN x IS A NUMBER"
  , "      b IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`let under and` x b MEANS"
  , "  b AND (LET y IS x"
  , "         IN y GREATER THAN 3)"
  , ""
  , "GIVEN x IS A NUMBER"
  , "      b IS A BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`let two bindings under and` x b MEANS"
  , "  b AND (LET"
  , "           y IS x PLUS 1"
  , "           z IS y TIMES 2"
  , "         IN z GREATER THAN 5)"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`let in sum` x MEANS"
  , "  1 PLUS (LET y IS x"
  , "          IN y TIMES 2)"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`let in otherwise` x MEANS"
  , "  BRANCH"
  , "    IF x GREATER THAN 10 THEN 30"
  , "    OTHERWISE LET y IS x PLUS 1"
  , "              IN y TIMES 2"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`plus one` n MEANS n PLUS 1"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`let in call` x MEANS"
  , "  `plus one` OF (LET y IS x"
  , "                 IN y TIMES 2)"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`let in if` x MEANS"
  , "  IF (LET y IS x"
  , "      IN y GREATER THAN 3) THEN 1 ELSE 2"
  , ""
  , "#ASSERT (LIST (`let under and` 7 TRUE), (`let under and` 2 TRUE), (`let under and` 7 FALSE)) EQUALS (LIST TRUE, FALSE, FALSE)"
  , "#ASSERT (LIST (`let two bindings under and` 7 TRUE), (`let two bindings under and` 1 TRUE), (`let two bindings under and` 7 FALSE)) EQUALS (LIST TRUE, FALSE, FALSE)"
  , "#ASSERT (LIST (`let in sum` 7), (`let in sum` 2)) EQUALS (LIST 15, 5)"
  , "#ASSERT (LIST (`let in otherwise` 12), (`let in otherwise` 7)) EQUALS (LIST 30, 16)"
  , "#ASSERT (LIST (`let in call` 7), (`let in call` 2)) EQUALS (LIST 15, 5)"
  , "#ASSERT (LIST (`let in if` 7), (`let in if` 2)) EQUALS (LIST 1, 2)"
  ]

-- | A chain of obligations joined by RAND or ROR, each operand on several
-- lines. `outcomes` runs a contract against ten lists of events: the first has
-- both parties act in time, and each of the others gets one party, one amount
-- or one deadline wrong, so an operand that changed in the print, or a RAND
-- printed as a ROR, changes an answer.
obligationChainSrc :: T.Text
obligationChainSrc = T.unlines
  [ "DECLARE Who IS ONE OF Seller, Buyer"
  , "DECLARE Act IS ONE OF"
  , "  deliver"
  , "  pay HAS amount IS A NUMBER"
  , ""
  , "GIVEN lim IS A NUMBER"
  , "GIVETH DEONTIC Who Act"
  , "`both obligations` lim MEANS"
  , "  (PARTY Buyer"
  , "   MUST pay n PROVIDED n AT LEAST lim"
  , "   WITHIN 5)"
  , "  RAND"
  , "  (PARTY Seller"
  , "   MUST deliver"
  , "   WITHIN 3)"
  , ""
  , "GIVEN lim IS A NUMBER"
  , "GIVETH DEONTIC Who Act"
  , "`either obligation` lim MEANS"
  , "  (PARTY Buyer"
  , "   MUST pay n PROVIDED n AT LEAST lim"
  , "   WITHIN 5)"
  , "  ROR"
  , "  (PARTY Seller"
  , "   MUST deliver"
  , "   WITHIN 3)"
  , ""
  , "GIVEN lim IS A NUMBER"
  , "GIVETH DEONTIC Who Act"
  , "`both obligations and a third` lim MEANS"
  , "  (PARTY Buyer"
  , "   MUST pay n PROVIDED n AT LEAST lim"
  , "   WITHIN 5)"
  , "  RAND"
  , "  (PARTY Seller"
  , "   MUST deliver"
  , "   WITHIN 3)"
  , "  RAND"
  , "  FULFILLED"
  , ""
  , "-- TRUE when the events fulfil the contract, run from time 0."
  , "GIVEN contract IS A DEONTIC Who Act"
  , "      events IS A LIST OF EVENT Who Act"
  , "GIVETH A BOOLEAN"
  , "`is fulfilled by` contract events MEANS"
  , "  CONSIDER EVALTRACE contract 0 events"
  , "  WHEN FULFILLED THEN TRUE"
  , "  OTHERWISE FALSE"
  , ""
  , "-- One answer for each list of events below, in order. Each list after the"
  , "-- first gets one part of an obligation wrong, or leaves one obligation out."
  , "GIVEN contract IS A DEONTIC Who Act"
  , "      lim IS A NUMBER"
  , "GIVETH A LIST OF BOOLEAN"
  , "`outcomes` contract lim MEANS"
  , "  LIST -- both act in time"
  , "       `is fulfilled by` contract (LIST EVENT Buyer (pay lim) 1, EVENT Seller deliver 2, WAITUNTIL 10)"
  , "     , -- only the seller acts"
  , "       `is fulfilled by` contract (LIST EVENT Seller deliver 2, WAITUNTIL 10)"
  , "     , -- only the buyer acts"
  , "       `is fulfilled by` contract (LIST EVENT Buyer (pay lim) 1, WAITUNTIL 10)"
  , "     , -- both act in time, but the buyer pays too little"
  , "       `is fulfilled by` contract (LIST EVENT Buyer (pay (lim MINUS 1)) 1, EVENT Seller deliver 2, WAITUNTIL 10)"
  , "     , -- both act, but the buyer pays after its deadline"
  , "       `is fulfilled by` contract (LIST EVENT Seller deliver 2, EVENT Buyer (pay lim) 6, WAITUNTIL 10)"
  , "     , -- both act, but the seller delivers after its deadline"
  , "       `is fulfilled by` contract (LIST EVENT Buyer (pay lim) 1, EVENT Seller deliver 4, WAITUNTIL 10)"
  , "     , -- only the buyer acts, and pays too little"
  , "       `is fulfilled by` contract (LIST EVENT Buyer (pay (lim MINUS 1)) 1, WAITUNTIL 10)"
  , "     , -- only the buyer acts, after its deadline"
  , "       `is fulfilled by` contract (LIST EVENT Buyer (pay lim) 6, WAITUNTIL 10)"
  , "     , -- only the seller acts, after its deadline"
  , "       `is fulfilled by` contract (LIST EVENT Seller deliver 4, WAITUNTIL 10)"
  , "     , -- nobody acts"
  , "       `is fulfilled by` contract (LIST WAITUNTIL 10)"
  , ""
  , "#ASSERT `outcomes` (`both obligations` 10) 10 EQUALS (LIST TRUE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE)"
  , "#ASSERT `outcomes` (`either obligation` 10) 10 EQUALS (LIST TRUE, TRUE, TRUE, TRUE, TRUE, TRUE, FALSE, FALSE, FALSE, FALSE)"
  , "#ASSERT `outcomes` (`both obligations and a third` 10) 10 EQUALS (LIST TRUE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE)"
  ]

-- | An obligation nested in another's HENCE or LEST, or in the arm of a
-- BRANCH, is not the first thing on its line, and the parser reads each part
-- of an obligation from the column of its own PARTY. `outcomes` runs a
-- contract against ten lists of events, so a nested obligation that moved to
-- another HENCE or LEST, or lost its amount or its deadline, changes an
-- answer. At a limit of 2 both BRANCHes take their OTHERWISE.
obligationNestedSrc :: T.Text
obligationNestedSrc = T.unlines
  [ "DECLARE Who IS ONE OF Seller, Buyer"
  , "DECLARE Act IS ONE OF"
  , "  deliver"
  , "  pay HAS amount IS A NUMBER"
  , ""
  , "GIVEN lim IS A NUMBER"
  , "GIVETH DEONTIC Who Act"
  , "`in a hence` lim MEANS"
  , "  PARTY Seller"
  , "  MUST deliver"
  , "  WITHIN 3"
  , "  HENCE"
  , "    PARTY Buyer"
  , "    MUST pay n PROVIDED n AT LEAST lim"
  , "    WITHIN 5"
  , ""
  , "GIVEN lim IS A NUMBER"
  , "GIVETH DEONTIC Who Act"
  , "`in a lest` lim MEANS"
  , "  PARTY Seller"
  , "  MUST deliver"
  , "  WITHIN 3"
  , "  HENCE FULFILLED"
  , "  LEST"
  , "    PARTY Buyer"
  , "    MUST pay n PROVIDED n AT LEAST lim"
  , "    WITHIN 5"
  , ""
  , "GIVEN lim IS A NUMBER"
  , "GIVETH DEONTIC Who Act"
  , "`two deep` lim MEANS"
  , "  PARTY Seller"
  , "  MUST deliver"
  , "  WITHIN 3"
  , "  HENCE"
  , "    (PARTY Buyer"
  , "     MUST pay n PROVIDED n AT LEAST lim"
  , "     WITHIN 5"
  , "     HENCE"
  , "       (PARTY Seller"
  , "        MUST deliver"
  , "        WITHIN 7))"
  , ""
  , "GIVEN lim IS A NUMBER"
  , "GIVETH DEONTIC Who Act"
  , "`in a branch` lim MEANS"
  , "  BRANCH"
  , "    IF lim GREATER THAN 5 THEN"
  , "      (PARTY Seller"
  , "       MUST deliver"
  , "       WITHIN 3)"
  , "    OTHERWISE FULFILLED"
  , ""
  , "GIVEN lim IS A NUMBER"
  , "GIVETH DEONTIC Who Act"
  , "`in a hence with a branch` lim MEANS"
  , "  PARTY Seller"
  , "  MUST deliver"
  , "  WITHIN 3"
  , "  HENCE"
  , "    PARTY Buyer"
  , "    MUST pay n PROVIDED BRANCH"
  , "                          IF lim GREATER THAN 3 THEN n AT LEAST lim"
  , "                          OTHERWISE n EQUALS 0"
  , "    WITHIN 5"
  , ""
  , "-- TRUE when the events fulfil the contract, run from time 0."
  , "GIVEN contract IS A DEONTIC Who Act"
  , "      events IS A LIST OF EVENT Who Act"
  , "GIVETH A BOOLEAN"
  , "`is fulfilled by` contract events MEANS"
  , "  CONSIDER EVALTRACE contract 0 events"
  , "  WHEN FULFILLED THEN TRUE"
  , "  OTHERWISE FALSE"
  , ""
  , "-- One answer for each list of events below, in order."
  , "GIVEN contract IS A DEONTIC Who Act"
  , "      lim IS A NUMBER"
  , "GIVETH A LIST OF BOOLEAN"
  , "`outcomes` contract lim MEANS"
  , "  LIST -- the seller delivers, then the buyer pays in time"
  , "       `is fulfilled by` contract (LIST EVENT Seller deliver 1, EVENT Buyer (pay lim) 3, WAITUNTIL 20)"
  , "     , -- the seller delivers, then the buyer pays too little"
  , "       `is fulfilled by` contract (LIST EVENT Seller deliver 1, EVENT Buyer (pay (lim MINUS 1)) 3, WAITUNTIL 20)"
  , "     , -- the seller delivers, then the buyer pays nothing"
  , "       `is fulfilled by` contract (LIST EVENT Seller deliver 1, EVENT Buyer (pay 0) 3, WAITUNTIL 20)"
  , "     , -- the seller delivers, then the buyer pays after its deadline, which runs from the delivery"
  , "       `is fulfilled by` contract (LIST EVENT Seller deliver 1, EVENT Buyer (pay lim) 7, WAITUNTIL 20)"
  , "     , -- the seller delivers, the buyer pays, and the seller delivers again in time"
  , "       `is fulfilled by` contract (LIST EVENT Seller deliver 1, EVENT Buyer (pay lim) 3, EVENT Seller deliver 5, WAITUNTIL 20)"
  , "     , -- the seller delivers, the buyer pays, and the seller delivers again too late"
  , "       `is fulfilled by` contract (LIST EVENT Seller deliver 1, EVENT Buyer (pay lim) 3, EVENT Seller deliver 12, WAITUNTIL 20)"
  , "     , -- the seller misses its deadline, then the buyer pays in time"
  , "       `is fulfilled by` contract (LIST WAITUNTIL 4, EVENT Buyer (pay lim) 6, WAITUNTIL 20)"
  , "     , -- the seller misses its deadline, then the buyer pays too little"
  , "       `is fulfilled by` contract (LIST WAITUNTIL 4, EVENT Buyer (pay (lim MINUS 1)) 6, WAITUNTIL 20)"
  , "     , -- the seller misses its deadline, then the buyer pays too late"
  , "       `is fulfilled by` contract (LIST WAITUNTIL 4, EVENT Buyer (pay lim) 12, WAITUNTIL 20)"
  , "     , -- nobody acts"
  , "       `is fulfilled by` contract (LIST WAITUNTIL 20)"
  , ""
  , "#ASSERT `outcomes` (`in a hence` 10) 10 EQUALS (LIST TRUE, FALSE, FALSE, FALSE, TRUE, TRUE, FALSE, FALSE, FALSE, FALSE)"
  , "#ASSERT `outcomes` (`in a lest` 10) 10 EQUALS (LIST TRUE, TRUE, TRUE, TRUE, TRUE, TRUE, TRUE, FALSE, FALSE, FALSE)"
  , "#ASSERT `outcomes` (`two deep` 10) 10 EQUALS (LIST FALSE, FALSE, FALSE, FALSE, TRUE, FALSE, FALSE, FALSE, FALSE, FALSE)"
  , "#ASSERT `outcomes` (`in a branch` 10) 10 EQUALS (LIST TRUE, TRUE, TRUE, TRUE, TRUE, TRUE, FALSE, FALSE, FALSE, FALSE)"
  , "#ASSERT `outcomes` (`in a branch` 2) 2 EQUALS (LIST TRUE, TRUE, TRUE, TRUE, TRUE, TRUE, TRUE, TRUE, TRUE, TRUE)"
  , "#ASSERT `outcomes` (`in a hence with a branch` 10) 10 EQUALS (LIST TRUE, FALSE, FALSE, FALSE, TRUE, TRUE, FALSE, FALSE, FALSE, FALSE)"
  , "#ASSERT `outcomes` (`in a hence with a branch` 2) 2 EQUALS (LIST FALSE, FALSE, TRUE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE, FALSE)"
  ]

traceSrc :: T.Text
traceSrc = T.unlines
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF pay, deliver"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "`the duty` MEANS"
  , "  PARTY Alice"
  , "  MUST pay"
  , "  WITHIN 5"
  , ""
  , "#TRACE `the duty` AT 0 WITH"
  , "  PARTY Alice DOES pay AT 2"
  , "  PARTY Bob DOES deliver AT 3"
  ]

traceWhereSrc :: T.Text
traceWhereSrc = T.unlines
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF pay, deliver"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "`the duty` MEANS"
  , "  PARTY Alice"
  , "  MUST pay"
  , "  WITHIN 5"
  , ""
  , "#TRACE `the duty` AT (start WHERE start MEANS 0) WITH"
  , "  PARTY Alice DOES pay AT 2"
  ]

-- | A literal with more digits than a Double holds. Printed through a Double,
-- 0.1234567890123456789 becomes 0.12345678901234568, and each of the two
-- assertions takes the other equation.
longDecimalSrc :: T.Text
longDecimalSrc = T.unlines
  [ "GIVEN n IS A NUMBER"
  , "GIVETH A STRING"
  , "DECIDE `long decimal` 0.1234567890123456789 IS \"long\""
  , "DECIDE `long decimal` n IS \"other\""
  , ""
  , "#ASSERT `long decimal` 0.1234567890123456789 EQUALS \"long\""
  , "#ASSERT `long decimal` 0.12345678901234568 EQUALS \"other\""
  ]

-- | The checker gives the lambda's input a type variable of its own making; a
-- printer that writes it out, as `GIVEN x IS x5`, names a type that does not
-- exist, and the printed module does not check.
untypedLambdaSrc :: T.Text
untypedLambdaSrc = T.unlines
  [ "`the same thing` MEANS GIVEN x YIELD x"
  , ""
  , "GIVEN amount IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`passed through` amount MEANS `the same thing` amount + 1"
  , ""
  , "#ASSERT `passed through` 41 EQUALS 42"
  ]
