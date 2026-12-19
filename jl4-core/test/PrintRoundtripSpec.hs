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
-- it too.
module PrintRoundtripSpec (spec) where

import Base

import qualified Data.Text as T
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.Annotation (emptyAnno)
import L4.DirectiveFilter (filterIdeDirectives)
import L4.EvaluateLazy (AssertionOutcome (..), EvalDirectiveResult (..), EvalDirectiveValue (..), execEvalModuleWithEnv, prettyEvalDirectiveResult, resolveEvalConfig)
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Parser (execProgramParserWithHintPass)
import L4.Print (prettyLayout, restoreMixfixPatterns)
import L4.Syntax (Expr (..), Lit (..), Name (..), NamedExpr (..), RawName (NormalName), Resolved (..), Type' (..), Unique (..))
import L4.TracePolicy (apiDefaultPolicy)
import L4.TypeCheck (prettyCheckErrorWithContext)
import L4.TypeCheck.Environment.TH (builtinUri)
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
  -- Layouts that break lines, standing where something else is on the line
  -- before them or where a group would flatten their line breaks. These cases
  -- pin no text: they hold the printer to printing rules that re-parse and give
  -- the same answers.
  describe "prettyLayout output re-parses into rules that answer the same" $ do
    keepsMeaning "a § with no name between two sections" bareSectionSrc
    keepsMeaning "a rule under a § with no name that has a GIVEN, called from a section beside it" bareSectionGivenMeaningSrc
  -- A tree that checks is no proof that it is the same one. The printed text is
  -- read back and printed again, and the two prints have to be the same text.
  describe "prettyLayout output reads back as the tree it was printed from" $ do
    readsBackAsItself "a § with no name whose only content the filter takes out" [] emptiedBareSectionSrc
    readsBackAsItself "the same, with a name that Alpha and Beta both define" [] emptiedBareSectionNamedSrc
    readsBackAsItself "a § with no name whose first content is a subsection" [] bareThenSubsectionsSrc
    readsBackAsItself "a section with a name and nothing of its own, then a § with no name" [] namedThenBareSectionSrc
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
  -- LIST is a keyword, and the parser takes it as a name only at the head of a
  -- type. Anywhere else a name that spells it needs its backticks.
  describe "prettyLayout output re-parses into rules that answer the same, with LIST in a name" $ do
    keepsMeaning "a function named LIST" listFunctionSrc
    keepsMeaning "a section named LIST" listSectionSrc
    keepsMeaning "a field named LIST" listFieldSrc
    -- The one place where it stays bare, as every corpus type spells it.
    roundtrips "a type headed by LIST, bare" ["LIST OF NUMBER"] listTypeSrc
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
