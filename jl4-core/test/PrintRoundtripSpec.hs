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
-- are @#TRACE@s, with the @#TRACE@s kept in the printed module.
module PrintRoundtripSpec (spec) where

import Base

import qualified Data.ByteString as BS
import qualified Data.Text as T
import Data.Text.Encoding (decodeUtf8)
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.Annotation (emptyAnno)
import L4.DirectiveFilter (filterIdeDirectives)
import L4.EvaluateLazy (AssertionOutcome (..), EvalDirectiveResult (..), EvalDirectiveValue (..), execEvalModuleWithEnv, prettyEvalDirectiveResult, resolveEvalConfig)
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Parser (execProgramParser)
import L4.Print (prettyLayout, prettyTypeForDisplay, restoreMixfixPatterns)
import L4.Syntax (Expr (..), Lit (..), Name (..), NamedExpr (..), OptionallyNamedType (..), RawName (NormalName), Resolved (..), Type' (..), Unique (..))
import qualified L4.TypeCheck.Environment as TCEnv
import L4.TracePolicy (apiDefaultPolicy)
import L4.TypeCheck (prettyCheckErrorWithContext)
import L4.TypeCheck.Environment.TH (builtinUri)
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
    -- Several WITH arguments print on ONE line, comma-separated. They used to
    -- print one to a line, aligned under the first, and a directive that had
    -- that bracketed multi-line text followed by a top-level operator did not
    -- re-parse ("unexpected EQUALS"; smucclaw/l4-ide#1091). These examples pin
    -- the flat spelling: the old text fails them by being laid out on several
    -- lines. That the old text did not re-parse was measured by hand, on text
    -- aligned by construction, and is what #1091 reports.
    roundtrips "several WITH arguments in a directive" ["scaled WITH base IS 10, rate IS 2"] multiArgDirectiveSrc
    roundtrips "several WITH arguments in a rule body, one nested in another"
      ["pair WITH x IS (combine WITH a IS 2, b IS 3), y IS n"] multiArgBodySrc
    -- A § can carry a GIVEN on the line below its heading, and the heading
    -- may have no name.
    roundtrips "a § with no name that has a GIVEN" ["§\n    GIVEN a IS NUMBER"] bareSectionGivenSrc
    -- The grammar needs AT and WITH, and reads the events by layout, each at
    -- the indentation of the first. On main a module that is run again leaves
    -- its #TRACE out; here `l4 batch` and the REPL keep it (D3 of the sync of
    -- 2026-12-19), and these examples pin its printed form.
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
    keepsMeaning "a type application that is an argument of another" nestedTypeSrc
    keepsMeaning "a constructor pattern that is an argument of another" nestedPatternSrc
    keepsMeaning "a cons whose head is an EXACTLY" consExactlyHeadSrc
    keepsMeaning "a constructor with more than one field" constructorFieldsSrc
    keepsMeaning "a name qualified with the section it is in" sectionQualifiedSrc
    keepsMeaning "a name qualified with a section that encloses the section it is used in" nestedSectionQualifiedSrc
    keepsMeaning "a function named like a keyword" keywordNameSrc
    keepsMeaning "a function of the user's named ENV or FETCH" userEnvFetchSrc
    keepsMeaning "a § with no name between two sections" bareSectionSrc
    keepsMeaning "a rule under a § with no name that has a GIVEN, called from a section beside it" bareSectionGivenMeaningSrc
  -- A tree that checks is no proof that it is the same one. The printed text is
  -- read back and printed again, and the two prints have to be the same text.
  describe "prettyLayout output reads back as the tree it was printed from" $ do
    readsBackAsItself "a § with no name whose only content the filter takes out" [] emptiedBareSectionSrc
    readsBackAsItself "the same, with a name that Alpha and Beta both define" [] emptiedBareSectionNamedSrc
    readsBackAsItself "a § with no name whose first content is a subsection" [] bareThenSubsectionsSrc
    readsBackAsItself "a section with a name and nothing of its own, then a § with no name" [] namedThenBareSectionSrc
    readsBackAsItself "a WHERE on the HENCE operand of an obligation, in an IF branch" [] whereOnHenceSrc
    -- Its GIVEN is its own and is printed, though the filter takes out every
    -- declaration of it: without the GIVEN its input would be lost, or the
    -- next heading would be read into this one.
    readsBackAsItself "a § with no name whose GIVEN is all the filter leaves" ["§\n    GIVEN a IS NUMBER\n§ Beta"] bareSectionGivenEmptiedSrc
  -- ENV and FETCH are keywords with a prefix grammar, and built-ins. Unapplied
  -- they are names, and bare they would read as the start of `ENV <expression>`
  -- and swallow the line after them.
  describe "prettyLayout output reads back, with a built-in that spells a keyword in an expression" $ do
    readsBackAsItself "an unapplied ENV" ["reader IS\n  `ENV`"] unappliedEnvSrc
    readsBackAsItself "an unapplied FETCH, passed as an argument" ["OF `FETCH`,"] fetchArgumentSrc
    readsBackAsItself "an ENV as the field of a projection" ["key's `ENV`"] projectedEnvSrc
    -- Where a built-in keyword is source, in each arm that prints a name. A
    -- name given several arguments, or inputs with WITH, does not check against
    -- ENV, so these two are built by hand.
    let environment = MkName emptyAnno (NormalName "ENV")
        builtinEnv = Ref environment (MkUnique 'b' 1 builtinUri) environment
        input = MkName emptyAnno (NormalName "key")
        inputName = Def (MkUnique 'c' 2 (toNormalizedUri (Uri "file:///print-roundtrip-spec"))) input
    it "prints a built-in ENV given several arguments, with backticks" $
      prettyLayout (App emptyAnno builtinEnv [Lit emptyAnno (StringLit emptyAnno "a"), Lit emptyAnno (StringLit emptyAnno "b")] :: Expr Resolved)
        `shouldBe` "`ENV` OF \"a\", \"b\""
    it "prints a built-in ENV given an input with WITH, with backticks" $
      prettyLayout (AppNamed emptyAnno builtinEnv [MkNamedExpr emptyAnno inputName (Lit emptyAnno (StringLit emptyAnno "x"))] Nothing :: Expr Resolved)
        `shouldBe` "`ENV` WITH key IS \"x\""
  -- A function of the user's that spells one of those keywords is not the
  -- built-in. It reads back as the user's function only because the checker
  -- picks it by its argument's type, so the printer has to keep its backticks and
  -- not write it as the keyword: it is the unique that tells the built-in from
  -- the user's function, and not the spelling.
  describe "prettyLayout output keeps a function of the user's named ENV or FETCH" $ do
    it "prints a call of it with its backticks, and a call of the built-in as the keyword" $
      checkedWithoutError "source" userAndBuiltinEnvFetchSrc >>= \ case
        Nothing -> pure ()
        Just r -> do
          let printed = printedAsBatch r
          [ fragment | fragment <- ["`ENV` OF 1", "`FETCH` OF 2", "ENV \"HOME\"", "FETCH \"https://example.com/api\""], not (fragment `T.isInfixOf` printed) ]
            `shouldBe` []
          -- the user's function as the keyword, which is what it printed as
          [ fragment | fragment <- ["ENV 1", "FETCH 2"], fragment `T.isInfixOf` printed ]
            `shouldBe` []
  -- The checker names a call of a mixfix rule by the rule's canonical name,
  -- @_ plus _@, which nothing in a source defines, so the call has to print with
  -- its words among its inputs, as it is written.
  describe "prettyLayout output writes a call of a mixfix rule as it is written" $ do
    rereadsChecked "a call of each shape of rule"
      [ "IS\n  price added 50\n"
      , "IS\n  amount `per cent`\n"
      , "IS\n  `the day` 3 `days before` 10\n"
      , "IS\n  age `lies within` 18 65\n"
      , "IS\n  (1 added 2) added (4 `per cent`)\n"
      , "IS\n  (1 added 2) TIMES 3\n"
      , "IS\n  1 added -5"
      ] mixfixCallsSrc
    keepsMeaning "calls of each shape of rule" mixfixCallsSrc
    -- Named by their first word alone, these two are one function.
    keepsMeaning "two rules with the same first word" mixfixSameFirstWordSrc
    -- The brackets say that it is the name and not the rule's word.
    rereadsChecked "an input in brackets that is spelled like a rule's word" ["IS\n  (even) added 1"] mixfixBracketedNameSrc
    keepsMeaning "an input in brackets that is spelled like a rule's word" mixfixBracketedNameSrc
    -- One word that has a _ in it, and no call of a mixfix rule.
    rereadsChecked "a function of the user's with a _ in its name" ["IS\n  `a _ b` OF 1\n", "IS\n  `_ added _` OF 1, 2"] underscoreNameSrc
    keepsMeaning "a function of the user's with a _ in its name" underscoreNameSrc
  -- The display of a type, in hover, #CHECK and a function's return type, is
  -- written as the printer of the checker's messages writes it: the arguments of
  -- a type are comma-separated, so one that has arguments of its own is
  -- bracketed, or `LIST OF LIST OF NUMBER` is a list of an unfinished list.
  describe "prettyTypeForDisplay brackets a type argument that has arguments of its own" $ do
    let functionFrom argument result = Fun emptyAnno [MkOptionallyNamedType emptyAnno Nothing argument] result
        list = TCEnv.list
        maybeType = TCEnv.maybeType
        eitherType = TCEnv.eitherType
        number = TCEnv.number
        string = TCEnv.string
        types =
          [ ("a list of lists", list (list number), "LIST OF (LIST OF NUMBER)")
          , ("a MAYBE list", maybeType (list number), "MAYBE OF (LIST OF NUMBER)")
          , ("a MAYBE MAYBE list", maybeType (maybeType (list number)), "MAYBE OF (MAYBE OF (LIST OF NUMBER))")
          , ("an EITHER of two applications", eitherType (list string) (maybeType number), "EITHER OF (LIST OF STRING), (MAYBE OF NUMBER)")
          , ("a list of functions", list (functionFrom number number), "LIST OF (FUNCTION FROM NUMBER TO NUMBER)")
          , ("a function from a list of lists", functionFrom (list (list number)) number, "FUNCTION FROM LIST OF (LIST OF NUMBER) TO NUMBER")
          , ("a type argument that has none", list number, "LIST OF NUMBER")
          , ("a MAYBE number", maybeType number, "MAYBE OF NUMBER")
          ]
    forM_ types \(what, ty, shown) ->
      it ("writes " <> what <> " as it writes it in a checker message") $ do
        prettyTypeForDisplay ty `shouldBe` shown
        prettyLayout ty `shouldBe` shown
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
  -- LIST is a keyword, and the parser takes it as a name only at the head of a
  -- type. Anywhere else a name that spells it needs its backticks.
  describe "prettyLayout output re-parses into rules that answer the same, with LIST in a name" $ do
    keepsMeaning "a function named LIST" listFunctionSrc
    keepsMeaning "a section named LIST" listSectionSrc
    keepsMeaning "a field named LIST" listFieldSrc
    -- The one place where it stays bare, as every corpus type spells it.
    roundtrips "a type headed by LIST, bare" ["LIST OF NUMBER"] listTypeSrc
  -- A chain of RAND or ROR is grouped to the right, so a left operand that is a
  -- chain of the same connective is one operand and has to keep its brackets:
  -- `(a ROR b) ROR c` and `a ROR b ROR c` parse as two different trees, and
  -- printed text has to parse back to the tree it was printed from.
  describe "prettyLayout output keeps the brackets of a left operand that is an RAND or an ROR" $
    for_ ["ROR", "RAND"] \ op -> do
      it ("(a " <> T.unpack op <> " b) " <> T.unpack op <> " c") $ do
        let operand who n = "(PARTY " <> who <> " MUST deliver WITHIN " <> n <> ")"
            bracketed = ruleSource ("(" <> operand "Alice" "1" <> " " <> op <> " " <> operand "Bob" "2" <> ") " <> op <> " " <> operand "Alice" "3")
            plain = ruleSource (operand "Alice" "1" <> " " <> op <> " " <> operand "Bob" "2" <> " " <> op <> " " <> operand "Alice" "3")
        printedBracketed <- printedRule bracketed
        printedPlain <- printedRule plain
        printedBracketed `shouldNotBe` printedPlain
        printedRule printedBracketed `shouldReturn` printedBracketed
      -- The text itself: a left nest is printed with its brackets, a right nest
      -- without, which is how the parser groups a chain. The operands are the
      -- names a, b and d, which keep the line short, so that the printer does not
      -- break it.
      it ("prints (a " <> T.unpack op <> " b) " <> T.unpack op <> " d with brackets, and a " <> T.unpack op <> " (b " <> T.unpack op <> " d) without") $ do
        let leftNest = "(a " <> op <> " b) " <> op <> " d"
            rightNest = "a " <> op <> " b " <> op <> " d"
        printedLeft <- printedRule (ruleSource leftNest)
        printedRight <- printedRule (ruleSource ("a " <> op <> " (b " <> op <> " d)"))
        printedLeft `shouldSatisfy` T.isInfixOf leftNest
        printedRight `shouldSatisfy` T.isInfixOf rightNest
        printedRight `shouldNotSatisfy` T.isInfixOf "(b "
        -- Read back, each prints as it did: the brackets are the grouping.
        printedRule printedLeft `shouldReturn` printedLeft
        printedRule printedRight `shouldReturn` printedRight
  describe "prettyLayout names" $ do
    -- An inference variable is a generated name, so its seed is quoted for every
    -- reason but being a keyword.
    let inferenceVariable seed = prettyLayout (InfVar emptyAnno (NormalName seed) 74 :: Type' Name)
    it "prints an inference variable as its seed and its number, even when the seed is a keyword" $
      inferenceVariable "A" `shouldBe` "A74"
    it "puts backticks round a seed with a space in it, or that does not start with a letter" $ do
      inferenceVariable "the thing" `shouldBe` "`the thing`74"
      inferenceVariable "1st" `shouldBe` "`1st`74"
    -- The built-in type variable is called A, which is a keyword. A built-in's
    -- name is not text a user wrote, so it has no backticks; a name that a user
    -- wrote and that spells a keyword does.
    let polymorphic unique =
          let name = MkName emptyAnno (NormalName "A")
              list = MkName emptyAnno (NormalName "LIST")
           in Forall emptyAnno [Def unique name] (TyApp emptyAnno (Ref list unique list) [TyApp emptyAnno (Ref name unique name) []]) :: Type' Resolved
        builtin = MkUnique 'b' 1 builtinUri
        written = MkUnique 'c' 2 (toNormalizedUri (Uri "file:///print-roundtrip-spec"))
    it "prints the type variable of a built-in polymorphic type as it is, without backticks" $
      prettyLayout (polymorphic builtin) `shouldBe` "FOR ALL A LIST OF A"
    it "keeps the backticks of a type variable that a user wrote and that spells a keyword" $
      prettyLayout (polymorphic written) `shouldBe` "FOR ALL `A` LIST OF `A`"
    it "names the type of a built-in function in a checker message with its type variable bare" $
      -- A function of the module called JUST makes the name ambiguous with the
      -- built-in, and the message gives both types.
      case checkWithImports (vfsFromList []) builtinTypeInMessageSrc of
        Left errs -> expectationFailure ("did not check at all: " <> show errs)
        Right r ->
          T.unlines (concatMap prettyCheckErrorWithContext r.tcdErrors)
            `shouldSatisfy` T.isInfixOf "JUST (predefined) of type FOR ALL A FUNCTION FROM A TO MAYBE OF A"
  -- These reach the network, so they are checked and printed, and the printed
  -- module is checked again, but not run.
  describe "prettyLayout output re-checks (it is not run: it reaches the network)" $ do
    rereadsChecked "ENV and FETCH" ["ENV \"HOME\"", "FETCH \"https://example.com/api\""] envFetchSrc
    rereadsChecked "POST with three arguments" [] postSrc

-- | A module of one rule, @c@, whose body is @expr@.
ruleSource :: T.Text -> T.Text
ruleSource expr = T.unlines ["GIVETH DEONTIC Person Action", "c MEANS", "  " <> expr]

-- | Parse a module and print it, as 'prettyLayout' prints a module that is not
-- checked.
printedRule :: T.Text -> IO T.Text
printedRule src = case execProgramParser (toNormalizedUri (Uri "file:///print-roundtrip-spec")) src of
  Left errs -> expectationFailure ("fixture source failed to parse: " <> show errs) >> pure ""
  Right (modul, _warnings) -> pure (prettyLayout modul)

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
  cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2025 1 1) (secondsToDiffTime 0))) apiDefaultPolicy
  checkedWithoutError what src >>= \ case
    Nothing -> pure ""
    Just r -> do
      (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      let failing = [ prettyEvalDirectiveResult res | res <- results, not (holds res) ]
      unless (length results == n && null failing) $
        expectationFailure $
          "in the " <> what <> ", " <> show (length results) <> " of " <> show n
            <> " assertions ran, and these did not hold:\n"
            <> T.unpack (T.unlines failing)
            <> "--- " <> what <> " ---\n" <> T.unpack src
      pure (printedAsBatch r)
  where
    holds res = case res.result of
      Assertion Holds -> True
      _ -> False

-- | A checked module, printed as @l4 batch@ prints it: the mixfix patterns
-- restored, the directives an editor shows dropped.
printedAsBatch :: TypeCheckWithDepsResult -> T.Text
printedAsBatch r = prettyLayout (filterIdeDirectives (restoreMixfixPatterns r.tcdMixfixRegistry r.tcdModule))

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
    (r, results) <- checkedAndRun "source" src
    let printed = prettyLayout r.tcdModule
        answers = map prettyEvalDirectiveResult results
    pinned answers
    (_, printedResults) <- checkedAndRun "printed module" printed
    map prettyEvalDirectiveResult printedResults `shouldBe` answers

-- | Check a module, which has to check without an error, and run it.
checkedAndRun :: String -> T.Text -> IO (TypeCheckWithDepsResult, [EvalDirectiveResult])
checkedAndRun what src = do
  cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2025 1 1) (secondsToDiffTime 0))) apiDefaultPolicy
  checkedWithoutError what src >>= \ case
    Nothing -> fail ("the " <> what <> " did not check")
    Just r -> do
      (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      pure (r, results)

-- | Check a module, which has to check without an error.
checkedWithoutError :: String -> T.Text -> IO (Maybe TypeCheckWithDepsResult)
checkedWithoutError what src = case checkWithImports (vfsFromList []) src of
  Left errs -> do
    expectationFailure ("the " <> what <> " did not check: " <> show errs <> "\n--- " <> what <> " ---\n" <> T.unpack src)
    pure Nothing
  -- A module that does not check still runs, and its assertions can hold:
  -- a printed input `GIVEN x IS x5` names a type that does not exist, and
  -- `l4 batch` refuses the module, but the evaluator never reads the type.
  Right r | not r.tcdSuccess -> do
    expectationFailure ("the " <> what <> " did not check:\n" <> T.unpack (T.unlines (concatMap prettyCheckErrorWithContext r.tcdErrors)) <> "--- " <> what <> " ---\n" <> T.unpack src)
    pure Nothing
  Right r -> pure (Just r)

-- | Check @src@, print it as @l4 batch@ does, check the printed module and
-- print that too: the two prints have to be the same text, and the first has to
-- hold every @mustContain@ fragment.
readsBackAsItself :: String -> [T.Text] -> T.Text -> Spec
readsBackAsItself name mustContain src =
  it ("reads back as itself: " <> name) $
    checkedWithoutError "source" src >>= \ case
      Nothing -> pure ()
      Just r -> do
        let printed = printedAsBatch r
        for_ mustContain $ \needle ->
          unless (needle `T.isInfixOf` printed) $
            expectationFailure $
              "printed output is missing " <> show needle <> ":\n" <> T.unpack printed
        checkedWithoutError "printed module" printed >>= \ case
          Nothing -> pure ()
          Just r' -> do
            let printedAgain = printedAsBatch r'
            unless (printed == printedAgain) $
              expectationFailure $
                "the printed module reads back as another tree:\n--- printed ---\n" <> T.unpack printed
                  <> "\n--- printed again ---\n" <> T.unpack printedAgain

-- | Check @src@, which has to check without an error, print it as @l4 batch@
-- does, and check the printed module, which has to check without an error
-- either. The printed text has to hold every @mustContain@ fragment.
rereadsChecked :: String -> [T.Text] -> T.Text -> Spec
rereadsChecked name mustContain src =
  it ("rereads " <> name) $
    checkedWithoutError "source" src >>= \ case
      Nothing -> pure ()
      Just r -> do
        let printed = printedAsBatch r
        void $ checkedWithoutError "printed module" printed
        for_ mustContain $ \needle ->
          unless (needle `T.isInfixOf` printed) $
            expectationFailure $
              "printed output is missing " <> show needle <> ":\n" <> T.unpack printed

-- | Assert that @src@ parses, its 'prettyLayout' contains every @mustContain@
-- fragment, and that printed output parses again. A pure re-parse check catches
-- the DIVIDED/DECLARE/ASSUME breaks; TIMEZONE loss is silent (the rest still
-- parses), so it is pinned with a containment assertion.
roundtrips :: String -> [T.Text] -> T.Text -> Spec
roundtrips name mustContain src =
  it ("round-trips " <> name) $ do
    let uri = toNormalizedUri (Uri "file:///print-roundtrip-spec")
    case execProgramParser uri src of
      Left errs -> expectationFailure ("fixture source failed to parse: " <> show errs)
      Right (modul, _warnings) -> do
        let printed = prettyLayout modul
        for_ mustContain $ \needle ->
          unless (needle `T.isInfixOf` printed) $
            expectationFailure $
              "printed output is missing " <> show needle <> ":\n" <> T.unpack printed
        case execProgramParser uri printed of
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

multiArgDirectiveSrc :: T.Text
multiArgDirectiveSrc = T.unlines
  [ "GIVEN rate IS A NUMBER TYPICALLY 3"
  , "      base IS A NUMBER"
  , "GIVETH A NUMBER"
  , "scaled MEANS rate TIMES base"
  , ""
  , "#ASSERT (scaled WITH base IS 10, rate IS 2) EQUALS 20"
  ]

multiArgBodySrc :: T.Text
multiArgBodySrc = T.unlines
  [ "GIVEN a IS A NUMBER"
  , "      b IS A NUMBER"
  , "GIVETH A NUMBER"
  , "combine MEANS a PLUS b"
  , ""
  , "GIVEN x IS A NUMBER"
  , "      y IS A NUMBER"
  , "GIVETH A NUMBER"
  , "pair MEANS x TIMES y"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "total MEANS (combine WITH a IS n, b IS 1) PLUS (pair WITH x IS (combine WITH a IS 2, b IS 3), y IS n)"
  ]

-- | A § with no name is a section, and the declarations under it are not in
-- the section before it. Printed without its heading, the second @x@ lands in
-- Alpha, which then defines it twice.
bareSectionSrc :: T.Text
bareSectionSrc = T.unlines
  [ "§ Alpha"
  , "x MEANS 1"
  , ""
  , "§"
  , "DECIDE x IS 2"
  , ""
  , "§ Beta"
  , "y MEANS `Alpha`.x"
  , ""
  , "#ASSERT y EQUALS 1"
  ]

-- | The directive filter leaves the section with no name empty. Its bare § line,
-- next to the heading after it, reads as one heading, and Beta moves under Alpha:
-- the module still checks, and the second print differs from the first.
emptiedBareSectionSrc :: T.Text
emptiedBareSectionSrc = T.unlines
  [ "§ Alpha"
  , "a MEANS 1"
  , ""
  , "§§"
  , "#EVAL a"
  , ""
  , "§ Beta"
  , "b MEANS 2"
  , ""
  , "§ Gamma"
  , "y MEANS a PLUS b"
  , ""
  , "#ASSERT y EQUALS 3"
  ]

-- | The same shape, in which Beta's moving shows as a name that is not found.
emptiedBareSectionNamedSrc :: T.Text
emptiedBareSectionNamedSrc = T.unlines
  [ "§ Alpha"
  , "x MEANS 1"
  , ""
  , "§§"
  , "#EVAL 0"
  , ""
  , "§ Beta"
  , "x MEANS 2"
  , ""
  , "§ Gamma"
  , "y MEANS `Alpha`.x PLUS `Beta`.x"
  , ""
  , "#ASSERT y EQUALS 3"
  ]

-- | A § with no name that starts with a directive, which the filter takes out,
-- and goes on with subsections: its heading and theirs would be one.
bareThenSubsectionsSrc :: T.Text
bareThenSubsectionsSrc = T.unlines
  [ "§ Alpha"
  , "w MEANS 1"
  , ""
  , "§"
  , "#EVAL 0"
  , ""
  , "§§ Inner"
  , "w MEANS 10"
  , ""
  , "§§ Inner2"
  , "w MEANS 100"
  , ""
  , "§ Beta"
  , "y MEANS `Alpha`.w PLUS `Inner`.w PLUS `Inner2`.w"
  , ""
  , "#ASSERT y EQUALS 111"
  ]

-- | A section with a name and no declaration of its own, then a § with no name
-- that starts with one: the second heading is not read into the first.
namedThenBareSectionSrc :: T.Text
namedThenBareSectionSrc = T.unlines
  [ "§ Alpha"
  , "§§"
  , "DECIDE x IS 1"
  , ""
  , "§ Beta"
  , "y MEANS `Alpha`.x"
  , ""
  , "#ASSERT y EQUALS 1"
  ]

-- | A § with no name can carry a GIVEN, on the line below its heading.
bareSectionGivenSrc :: T.Text
bareSectionGivenSrc = T.unlines
  [ "§ Alpha"
  , "x MEANS 1"
  , ""
  , "§"
  , "    GIVEN a IS A NUMBER"
  , ""
  , "GIVETH A NUMBER"
  , "`a plus one` MEANS a PLUS 1"
  , ""
  , "§ Beta"
  , "y MEANS 2"
  ]

-- | The GIVEN of a § with no name is read by the rule under it, and a section
-- beside it supplies that input with WITH: the printed module has to answer the same.
bareSectionGivenMeaningSrc :: T.Text
bareSectionGivenMeaningSrc = T.unlines
  [ "§ Alpha"
  , "x MEANS 1"
  , ""
  , "§"
  , "    GIVEN a IS A NUMBER"
  , ""
  , "GIVETH A NUMBER"
  , "`a plus one` MEANS a PLUS 1"
  , ""
  , "§ Beta"
  , "y MEANS `a plus one` WITH a IS 4"
  , ""
  , "#ASSERT y EQUALS 5"
  ]

-- | The same GIVEN, in a § with no name whose declarations the directive filter
-- takes out, and followed by another heading.
bareSectionGivenEmptiedSrc :: T.Text
bareSectionGivenEmptiedSrc = T.unlines
  [ "§ Alpha"
  , "x MEANS 1"
  , ""
  , "§"
  , "    GIVEN a IS A NUMBER"
  , ""
  , "#EVAL 0"
  , ""
  , "§ Beta"
  , "y MEANS 2"
  ]

-- | A function of the module called JUST: the name is ambiguous with the
-- built-in JUST, and the checker's message names the built-in's type.
builtinTypeInMessageSrc :: T.Text
builtinTypeInMessageSrc = T.unlines
  [ "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE JUST x IS x"
  , ""
  , "#EVAL JUST 1"
  ]

-- | The built-in ENV, not applied, with a rule after it that the text of a bare
-- ENV would take for its argument.
unappliedEnvSrc :: T.Text
unappliedEnvSrc = T.unlines
  [ "GIVETH A FUNCTION FROM STRING TO MAYBE OF STRING"
  , "reader MEANS `ENV`"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "answer x MEANS x PLUS 1"
  ]

-- | The built-in FETCH, not applied, passed to a rule that applies it.
fetchArgumentSrc :: T.Text
fetchArgumentSrc = T.unlines
  [ "GIVEN g IS A FUNCTION FROM STRING TO STRING"
  , "      s IS A STRING"
  , "GIVETH A STRING"
  , "`call it` g s MEANS g s"
  , ""
  , "GIVETH A STRING"
  , "`call fetch` MEANS `call it` `FETCH` \"https://example.com\""
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "answer x MEANS x PLUS 1"
  ]

-- | The built-in ENV, as the field of a projection: the checker resolves the field
-- as any term and applies it to the base, so this checks and runs.
projectedEnvSrc :: T.Text
projectedEnvSrc = T.unlines
  [ "GIVEN key IS A STRING"
  , "GIVETH A MAYBE OF STRING"
  , "`the setting` key MEANS key's `ENV`"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "answer x MEANS x PLUS 1"
  ]

-- | LIST is a keyword, and the parser takes it as a name only at the head of a
-- type. A function written `LIST` printed as @DECIDE LIST n IS@, which does not
-- parse.
listFunctionSrc :: T.Text
listFunctionSrc = T.unlines
  [ "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE `LIST` n IS n PLUS 1"
  , ""
  , "#ASSERT `LIST` 2 EQUALS 3"
  ]

listSectionSrc :: T.Text
listSectionSrc = T.unlines
  [ "§ `LIST`"
  , "x MEANS 1"
  , ""
  , "§ Other"
  , "y MEANS `LIST`.x PLUS 1"
  , ""
  , "#ASSERT y EQUALS 2"
  ]

listFieldSrc :: T.Text
listFieldSrc = T.unlines
  [ "DECLARE Holder HAS"
  , "  `LIST` IS A NUMBER"
  , ""
  , "GIVEN h IS A Holder"
  , "GIVETH A NUMBER"
  , "DECIDE `get` h IS h's `LIST`"
  , ""
  , "#ASSERT `get` (Holder 4) EQUALS 4"
  ]

listTypeSrc :: T.Text
listTypeSrc = T.unlines
  [ "GIVEN xs IS A LIST OF NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE `len` xs IS 1"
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

-- | The arguments of a type application are separated by commas, so a printer
-- that leaves out the brackets of a nested one writes @Pair OF Pair OF NUMBER,
-- NUMBER, Pair OF NUMBER, NUMBER@, which is a Pair of three arguments.
nestedTypeSrc :: T.Text
nestedTypeSrc = T.unlines
  [ "DECLARE Pair OF a, b HAS"
  , "  first IS AN a"
  , "  second IS A b"
  , ""
  , "GIVEN p IS A Pair OF (Pair OF NUMBER, NUMBER), (Pair OF NUMBER, NUMBER)"
  , "GIVETH A NUMBER"
  , "`total` p MEANS"
  , "  (p's first)'s first PLUS (p's first)'s second PLUS (p's second)'s first PLUS (p's second)'s second"
  , ""
  , "#ASSERT `total` (Pair OF (Pair OF 1, 2), (Pair OF 3, 4)) EQUALS 10"
  ]

-- | A constructor pattern's arguments are juxtaposed, so a printer that leaves
-- out the brackets of a nested one writes @Segment Point a b Point c d@, which
-- applies Segment to six arguments.
nestedPatternSrc :: T.Text
nestedPatternSrc = T.unlines
  [ "DECLARE Point HAS"
  , "  px IS A NUMBER"
  , "  py IS A NUMBER"
  , ""
  , "DECLARE Segment HAS"
  , "  from IS A Point"
  , "  to IS A Point"
  , ""
  , "GIVEN s IS A Segment"
  , "GIVETH A NUMBER"
  , "`reach` s MEANS"
  , "  CONSIDER s"
  , "  WHEN Segment (Point a b) (Point c d) THEN (c MINUS a) PLUS (d MINUS b)"
  , ""
  , "#ASSERT `reach` (Segment (Point 1 2) (Point 4 6)) EQUALS 7"
  ]

-- | EXACTLY takes a whole expression, so a cons whose head is an EXACTLY needs
-- its brackets: printed bare, `(EXACTLY 1) FOLLOWED BY rest` is `EXACTLY 1
-- FOLLOWED BY rest`, an EXACTLY of the list `1 FOLLOWED BY rest`. That checks
-- (the input is also called @rest@), and the first assertion then fails.
consExactlyHeadSrc :: T.Text
consExactlyHeadSrc = T.unlines
  [ "GIVEN rest IS A LIST OF NUMBER"
  , "      xs IS A LIST OF NUMBER"
  , "GIVETH A NUMBER"
  , "`head is one` rest xs MEANS"
  , "  CONSIDER xs"
  , "    WHEN (EXACTLY 1) FOLLOWED BY rest THEN 1"
  , "    OTHERWISE 0"
  , ""
  , "#ASSERT `head is one` (LIST 9) (LIST 1, 2) EQUALS 1"
  , "#ASSERT `head is one` (LIST 2) (LIST 3, 2) EQUALS 0"
  ]

-- | The fields of a constructor are one to a line, aligned. Printed with a
-- comma after each, the comma after @left IS A Tree OF a@ is read as the next
-- argument of @Tree OF@, and the next field is then indented too little.
constructorFieldsSrc :: T.Text
constructorFieldsSrc = T.unlines
  [ "DECLARE Tree OF a"
  , "  IS ONE OF"
  , "    Leaf HAS value IS AN a"
  , "    Node HAS left IS A Tree OF a"
  , "             right IS A Tree OF a"
  , ""
  , "GIVEN t IS A Tree OF NUMBER"
  , "GIVETH A NUMBER"
  , "`total` t MEANS"
  , "  CONSIDER t"
  , "    WHEN Leaf n THEN n"
  , "    WHEN Node l r THEN `total` l PLUS `total` r"
  , ""
  , "#ASSERT `total` (Node (Leaf 1) (Leaf 2)) EQUALS 3"
  ]

-- | A name from another section prints as @`Section A`.sharedValue@, which is
-- how it is written; the checker's own rendering of it, @sharedValue (qualified
-- at section Section A)@, is not source.
sectionQualifiedSrc :: T.Text
sectionQualifiedSrc = T.unlines
  [ "§ `Section A`"
  , "sharedValue MEANS 42"
  , ""
  , "§ `Section B`"
  , "`one more` MEANS `Section A`.sharedValue PLUS 1"
  , ""
  , "#ASSERT `one more` EQUALS 43"
  ]

-- | The module's own section has no heading and adds no level, so a heading is
-- printed with as many § as it was written with. With one § more on each, a
-- name qualified with Beta, written in a section under Beta, is not found.
nestedSectionQualifiedSrc :: T.Text
nestedSectionQualifiedSrc = T.unlines
  [ "§ Alpha"
  , "yes MEANS TRUE"
  , ""
  , "§ Beta"
  , "no MEANS NOT `Alpha`.yes"
  , ""
  , "§§ Gamma"
  , "inner MEANS `Beta`.no"
  , ""
  , "#ASSERT `Alpha`.yes"
  , "#ASSERT NOT `Beta`.no"
  , "#ASSERT NOT inner"
  ]

-- | FETCH and ENV are keywords with a prefix grammar. The checker turns each
-- into an application of a builtin, which printed as @ENV OF "HOME"@.
envFetchSrc :: T.Text
envFetchSrc = T.unlines
  [ "DECIDE `home directory` IS"
  , "  ENV \"HOME\""
  , ""
  , "DECIDE `the page` IS"
  , "  FETCH \"https://example.com/api\""
  ]

-- | POST takes three arguments, each read as a whole expression. Printed on one
-- line, an argument that is an application stops the parser at its OF, and three
-- names are read as one chain that runs on into the next definition.
postSrc :: T.Text
postSrc = T.unlines
  [ "DECIDE url IS \"https://httpbin.org/post\""
  , "DECIDE headers IS \"Content-Type: application/json\""
  , "DECIDE body IS \"{}\""
  , ""
  , "DECIDE `post three names` IS"
  , "  POST"
  , "    url"
  , "    headers"
  , "    body"
  , ""
  , "DECIDE `post a string` IS"
  , "  POST"
  , "    \"https://httpbin.org/post\""
  , "    \"\""
  , "    \"{\\\"test\\\": \\\"data\\\"}\""
  , ""
  , "DECIDE `post a list` IS"
  , "  POST"
  , "    \"https://httpbin.org/post\""
  , "    \"Content-Type: application/json\""
  , "    (JSONENCODE (LIST \"item1\", \"item2\", \"item3\"))"
  ]

-- | A name that spells a keyword has to keep its backticks.
keywordNameSrc :: T.Text
keywordNameSrc = T.unlines
  [ "GIVEN a IS A NUMBER"
  , "      b IS A NUMBER"
  , "GIVETH A NUMBER"
  , "DECIDE `LESS` a b IS a MINUS b"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`use it` n MEANS `LESS` n 1"
  , ""
  , "#ASSERT `use it` 5 EQUALS 4"
  ]

-- | Functions of the user's that are named ENV and FETCH, which are keywords
-- with a prefix grammar and the names of built-ins. Each takes a number, and
-- the built-ins take a string, so a call is the user's by the type of its
-- argument. None is called here, so the module can be run.
userEnvFetchSrc :: T.Text
userEnvFetchSrc = T.unlines
  [ "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`ENV` x MEANS x PLUS 1"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`FETCH` x MEANS x TIMES 2"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`use them` n MEANS `FETCH` (`ENV` n)"
  , ""
  , "#ASSERT `use them` 5 EQUALS 12"
  ]

-- | The same functions, called, and the built-ins ENV and FETCH, called too. It
-- is checked and printed, and never run: the built-ins reach the environment
-- and the network.
userAndBuiltinEnvFetchSrc :: T.Text
userAndBuiltinEnvFetchSrc = T.unlines
  [ "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`ENV` x MEANS x PLUS 1"
  , ""
  , "GIVEN x IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`FETCH` x MEANS x TIMES 2"
  , ""
  , "GIVETH A NUMBER"
  , "`the user's functions` MEANS `ENV` 1 PLUS `FETCH` 2"
  , ""
  , "GIVETH A MAYBE STRING"
  , "`the home directory` MEANS ENV \"HOME\""
  , ""
  , "GIVETH A STRING"
  , "`the page` MEANS FETCH \"https://example.com/api\""
  ]

-- | The WHERE belongs to the inner obligation, the HENCE operand. Printed to the
-- left of that obligation's PARTY, it reads back on the outer one: the module
-- checks either way, and the second print differs from the first.
whereOnHenceSrc :: T.Text
whereOnHenceSrc = T.unlines
  [ "DECLARE Who IS ONE OF Seller, Buyer"
  , "DECLARE Act IS ONE OF deliver, pay"
  , ""
  , "GIVEN lim IS A NUMBER"
  , "GIVETH DEONTIC Who Act"
  , "`with a where` lim MEANS"
  , "  IF lim GREATER THAN 0"
  , "  THEN PARTY Seller"
  , "       MUST deliver"
  , "       WITHIN 3"
  , "       HENCE PARTY Buyer"
  , "             MUST pay"
  , "             WITHIN deadline"
  , "             WHERE deadline MEANS lim TIMES 2"
  , "  ELSE FULFILLED"
  ]

-- | A call of each shape of mixfix rule: a word between the inputs, after the
-- input, before and between them, before two in a row; a call in a call, under
-- an operator, and with a negative number.
mixfixCallsSrc :: T.Text
mixfixCallsSrc =
  T.unlines
    [ "GIVEN a IS A NUMBER, b IS A NUMBER"
    , "GIVETH A NUMBER"
    , "a `added` b MEANS a PLUS b"
    , ""
    , "GIVEN a IS A NUMBER"
    , "GIVETH A NUMBER"
    , "a `per cent` MEANS a DIVIDED BY 100"
    , ""
    , "GIVEN n IS A NUMBER, d IS A NUMBER"
    , "GIVETH A NUMBER"
    , "`the day` n `days before` d MEANS d MINUS n"
    , ""
    , "GIVEN x IS A NUMBER, low IS A NUMBER, high IS A NUMBER"
    , "GIVETH A BOOLEAN"
    , "x `lies within` low high MEANS x AT LEAST low AND x AT MOST high"
    , ""
    , "GIVEN price IS A NUMBER"
    , "GIVETH A NUMBER"
    , "`with fee` price MEANS price `added` 50"
    , ""
    , "GIVEN amount IS A NUMBER"
    , "GIVETH A NUMBER"
    , "`as share` amount MEANS amount `per cent`"
    , ""
    , "GIVETH A NUMBER"
    , "deadline MEANS `the day` 3 `days before` 10"
    , ""
    , "GIVEN age IS A NUMBER"
    , "GIVETH A BOOLEAN"
    , "`of working age` age MEANS age `lies within` 18 65"
    , ""
    , "GIVETH A NUMBER"
    , "nested MEANS (1 `added` 2) `added` (4 `per cent`)"
    , ""
    , "GIVETH A NUMBER"
    , "scaled MEANS (1 `added` 2) TIMES 3"
    , ""
    , "GIVETH A NUMBER"
    , "lowered MEANS 1 `added` -5"
    , ""
    , "#ASSERT (`with fee` OF 100) EQUALS 150"
    , "#ASSERT (`as share` OF 50) EQUALS 0.5"
    , "#ASSERT deadline EQUALS 7"
    , "#ASSERT `of working age` OF 18"
    , "#ASSERT NOT `of working age` OF 70"
    , "#ASSERT nested EQUALS 3.04"
    , "#ASSERT scaled EQUALS 9"
    , "#ASSERT lowered EQUALS -4"
    ]

-- | Two mixfix rules that start with the same word and take the same inputs.
mixfixSameFirstWordSrc :: T.Text
mixfixSameFirstWordSrc =
  T.unlines
    [ "GIVEN a IS A NUMBER, b IS A NUMBER, c IS A NUMBER"
    , "GIVETH A NUMBER"
    , "`tax on` a `with relief` b `at` c MEANS (a MINUS b) TIMES c"
    , ""
    , "GIVEN a IS A NUMBER, b IS A NUMBER, c IS A NUMBER"
    , "GIVETH A NUMBER"
    , "`tax on` a `with surcharge` b `at` c MEANS (a PLUS b) TIMES c"
    , ""
    , "GIVETH A NUMBER"
    , "relieved MEANS `tax on` 10 `with relief` 2 `at` 3"
    , ""
    , "GIVETH A NUMBER"
    , "surcharged MEANS `tax on` 10 `with surcharge` 2 `at` 3"
    , ""
    , "#ASSERT relieved EQUALS 24"
    , "#ASSERT surcharged EQUALS 36"
    ]

-- | A name that is also the word of a rule, @even@, given to another rule in
-- brackets.
mixfixBracketedNameSrc :: T.Text
mixfixBracketedNameSrc =
  T.unlines
    [ "GIVEN a IS A NUMBER, b IS A NUMBER"
    , "GIVETH A NUMBER"
    , "a `added` b MEANS a PLUS b"
    , ""
    , "GIVEN a IS A NUMBER, b IS A NUMBER"
    , "GIVETH A NUMBER"
    , "`even` a `added` b MEANS a TIMES b"
    , ""
    , "GIVEN even IS A NUMBER"
    , "GIVETH A NUMBER"
    , "`one more` even MEANS (even) `added` 1"
    , ""
    , "#ASSERT (`one more` OF 6) EQUALS 7"
    ]

-- | Functions whose own names have a @_@ in them: one that is no mixfix rule,
-- and one spelled as the canonical name of a mixfix rule would be.
underscoreNameSrc :: T.Text
underscoreNameSrc =
  T.unlines
    [ "GIVEN n IS A NUMBER"
    , "GIVETH A NUMBER"
    , "`a _ b` n MEANS n PLUS 10"
    , ""
    , "GIVEN m IS A NUMBER, n IS A NUMBER"
    , "GIVETH A NUMBER"
    , "`_ added _` m n MEANS m PLUS n"
    , ""
    , "GIVETH A NUMBER"
    , "eleven MEANS `a _ b` 1"
    , ""
    , "GIVETH A NUMBER"
    , "three MEANS `_ added _` 1 2"
    , ""
    , "#ASSERT eleven EQUALS 11"
    , "#ASSERT three EQUALS 3"
    ]
