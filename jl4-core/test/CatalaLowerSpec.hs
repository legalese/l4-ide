{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}

-- | Unit coverage for 'L4.Catala.Lower'.
--
-- The centrepiece is Appendix A of @specs\/todo\/CATALA-EXPORT-SPEC.md@: the
-- worked example whose emitted Catala the spec executed against the real
-- toolchain. Lowering it here pins the IR shape that emission depends on —
-- the scope split (R1), the @condition@\/@content@ choice for the output, the
-- cross-decision scope call, and the Mode A\/Mode B pair (R4).
--
-- The rest of the file pins the fragment boundary: which §6 constructs lower,
-- which are rejected, and that rejections are batched rather than
-- first-error-wins.
module CatalaLowerSpec (spec) where

import Test.Hspec

import Data.Maybe (fromMaybe, isJust)
import Data.Text (Text)
import qualified Data.Text as Text

import L4.API.VirtualFS (checkWithImports, emptyVFS)
import L4.Catala.IR
import L4.Catala.Emit (renderModule)
import L4.Catala.Lower (lowerModule, renderLowerError)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))

-- ---------------------------------------------------------------------------
-- Harness
-- ---------------------------------------------------------------------------

-- | Typecheck a snippet and lower it. A typecheck failure is distinguished
-- from a lowering rejection, so a broken fixture can never masquerade as the
-- rejection a test is asserting.
lower :: Text -> Either [Text] CatModule
lower src = case checkWithImports emptyVFS src of
  Left errs -> Left [ "TYPECHECK FAILED: " <> e | e <- errs ]
  Right r   -> case lowerModule r.tcdModule of
    Left es -> Left (map renderLowerError es)
    Right m -> Right m

lowerOk :: HasCallStack => Text -> IO CatModule
lowerOk src = case lower src of
  Left es -> do
    expectationFailure (Text.unpack ("expected a successful lowering, got:\n  "
                                     <> Text.intercalate "\n  " es))
    fail "unreachable"
  Right m -> pure m

lowerErrs :: HasCallStack => Text -> IO [Text]
lowerErrs src = case lower src of
  Left es -> do
    -- A typecheck failure is never the rejection under test.
    mapM_ (\e -> if "TYPECHECK FAILED:" `Text.isPrefixOf` e
                   then expectationFailure (Text.unpack e)
                   else pure ()) es
    pure es
  Right _ -> do
    expectationFailure "expected the lowering to reject this module, but it succeeded"
    pure []

-- ---------------------------------------------------------------------------
-- IR accessors
-- ---------------------------------------------------------------------------

decls :: CatModule -> [CatDecl]
decls m = concat [ ds | SegMetadata ds <- m.modSegments ]

items :: CatModule -> [CatItem]
items m = concat [ is | SegCode is <- m.modSegments ]

structs :: CatModule -> [CatStruct]
structs m = [ s | DStruct s <- decls m ]

enums :: CatModule -> [CatEnum]
enums m = [ e | DEnum e <- decls m ]

scopeDecls :: CatModule -> [CatScopeDecl]
scopeDecls m = [ s | DScope s <- decls m ]

-- | Declarations that came from the L4 source, as opposed to the ones the
-- harness generates for itself: the R4 equivalence apparatus and the R7 test
-- scopes. The fragment tests below are about the source, so they filter.
generatedName :: Text -> Bool
generatedName n = "Eqv" `Text.isInfixOf` n || "Test" `Text.isPrefixOf` n

sourceStructs :: CatModule -> [CatStruct]
sourceStructs m = [ s | s <- structs m, not (generatedName s.stName) ]

sourceScopeDecls :: CatModule -> [CatScopeDecl]
sourceScopeDecls m = [ s | s <- scopeDecls m, not (generatedName s.sdName) ]

scopeBodies :: CatModule -> [CatScopeBody]
scopeBodies m = [ b | ItemScope b <- items m ]

topdefs :: CatModule -> [CatTopdef]
topdefs m = [ t | ItemDecl (DTopdef t) <- items m ]

scopeDecl :: HasCallStack => Text -> CatModule -> CatScopeDecl
scopeDecl n m = case [ s | s <- scopeDecls m, s.sdName == n ] of
  (s : _) -> s
  []      -> error ("no scope declaration named " <> Text.unpack n)

scopeBody :: HasCallStack => Text -> CatModule -> CatScopeBody
scopeBody n m = case [ b | b <- scopeBodies m, b.sbName == n ] of
  (b : _) -> b
  []      -> error ("no scope body named " <> Text.unpack n)

ruleOf :: HasCallStack => Text -> CatScopeBody -> CatRuleDef
ruleOf v b = case [ r | r <- b.sbRules, r.rdVar == v ] of
  (r : _) -> r
  []      -> error ("no rule for " <> Text.unpack v)

mentions :: Text -> [Text] -> Bool
mentions needle = any (needle `Text.isInfixOf`)

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------

-- | Appendix A, with one deviation the spec's own listing needs: @\@export@
-- must sit /above/ @GIVEN@, not between @GIVETH@ and @DECIDE@, or the
-- annotation does not attach and the export is not registered.
appendixA :: Text
appendixA = Text.unlines
  [ "DECLARE Applicant HAS"
  , "    age       IS A NUMBER"
  , "    income    IS A NUMBER"
  , "    isVeteran IS A BOOLEAN"
  , ""
  , "@export"
  , "GIVEN a IS AN Applicant"
  , "GIVETH A BOOLEAN"
  , "DECIDE `eligible for benefit` IF"
  , "       a's age AT LEAST 65"
  , "    OR a's isVeteran"
  , "  UNLESS a's income GREATER THAN 100000"
  , ""
  , "@export"
  , "GIVEN a IS AN Applicant"
  , "GIVETH A NUMBER"
  , "`benefit amount` a MEANS"
  , "    IF `eligible for benefit` a THEN 1000 PLUS bonus ELSE 0"
  , "    WHERE bonus MEANS IF a's isVeteran THEN 250 ELSE 0"
  , ""
  , "#EVAL `benefit amount` (Applicant WITH age IS 70, income IS 50000, isVeteran IS FALSE)"
  ]

-- ---------------------------------------------------------------------------
-- Specs
-- ---------------------------------------------------------------------------

spec :: Spec
spec = do
  describe "Appendix A (the spec's worked example)" $ do
    it "emits one structure whose NUMBER fields become decimals (R2)" $ do
      m <- lowerOk appendixA
      map (.stName) (sourceStructs m) `shouldBe` ["Applicant"]
      map (\s -> map (\f -> (f.fdName, f.fdType)) s.stFields) (sourceStructs m)
        `shouldBe` [[("age", TDecimal), ("income", TDecimal), ("is_veteran", TBool)]]

    it "emits one scope per @export decision, with the record passed whole (R1a)" $ do
      m <- lowerOk appendixA
      map (.sdName) (sourceScopeDecls m) `shouldBe` ["EligibleForBenefit", "BenefitAmount"]
      let d = scopeDecl "EligibleForBenefit" m
      map (\v -> (v.svName, v.svKind, v.svShape)) d.sdVars
        `shouldBe` [ ("a", VarInput, ShContent (TNamed "Applicant"))
                   , ("eligible_for_benefit", VarOutput, ShCondition)
                   ]

    it "gives a non-BOOLEAN decision a `content` output, not a `condition`" $ do
      m <- lowerOk appendixA
      let d = scopeDecl "BenefitAmount" m
      [ v.svShape | v <- d.sdVars, v.svKind == VarOutput ] `shouldBe` [ShContent TDecimal]

    it "renders the boolean decision as a rule with `consequence fulfilled` (Mode A)" $ do
      m <- lowerOk appendixA
      let r = ruleOf "eligible_for_benefit" (scopeBody "EligibleForBenefit" m)
      map (.clConseq) r.rdModeA `shouldBe` [ConsFulfilled]
      map (.clKind) r.rdModeA `shouldBe` [ClPlain]

    it "emits the UNLESS proviso as a Mode B ladder (R4, §4.4)" $ do
      m <- lowerOk appendixA
      let r = ruleOf "eligible_for_benefit" (scopeBody "EligibleForBenefit" m)
      case r.rdModeB of
        Nothing -> expectationFailure "no Mode B ladder was derived for the UNLESS proviso"
        Just cs -> do
          map (.clKind) cs
            `shouldBe` [ ClLabel "eligible_for_benefit_p0"
                       , ClException (Just "eligible_for_benefit_p0")
                       ]
          map (.clConseq) cs `shouldBe` [ConsFulfilled, ConsNotFulfilled]
          -- The base keeps the disjunction and the exception carries the
          -- proviso. The disjunction is a conditional, not Catala's `or`:
          -- L4's OR short-circuits and Catala's does not, so `x IS 0 OR
          -- total / x > k` would abort under `or` where the source returns a
          -- value ('catAnd'/'catOr').
          map (.clCondition) cs
            `shouldBe` [ Just (EIf (EBin BGeq (EProj (EVar "a") "age") (ELit (LDec 65)))
                                   (ELit (LBool True))
                                   (EProj (EVar "a") "is_veteran"))
                       , Just (EBin BGt (EProj (EVar "a") "income") (ELit (LDec 100000)))
                       ]

    it "makes the ladder the emitted rendering, with no fallback note (R4)" $ do
      m <- lowerOk appendixA
      let r = ruleOf "eligible_for_benefit" (scopeBody "EligibleForBenefit" m)
      r.rdEmitted `shouldBe` ModeB
      emittedClauses r `shouldBe` fromMaybe [] r.rdModeB
      r.rdFallback `shouldBe` Nothing
      -- and it carries the descriptor the equivalence harness needs
      fmap (.eqKind) r.rdEqv `shouldBe` Just (EqvProviso 1)
      fmap (length . (.eqAtoms)) r.rdEqv `shouldBe` Just 2

    it "carries the equivalence apparatus that re-checks the ladder (§8.4)" $ do
      m <- lowerOk appendixA
      map (.sdName) (scopeDecls m) `shouldSatisfy`
        \ns -> all (`elem` ns) [ "EligibleForBenefitEqvModeA", "EligibleForBenefitEqvModeB"
                               , "EligibleForBenefitEqvAgree", "EligibleForBenefitEqvGrid" ]
      -- the grid is a #[test] scope, so `clerk test` runs it on every validation
      [ s.sdIsTest | s <- scopeDecls m, s.sdName == "EligibleForBenefitEqvGrid" ]
        `shouldBe` [True]
      -- 2 atoms ⇒ 4 rows, enumerated exhaustively rather than sampled
      let grid = ruleOf "all_agree" (scopeBody "EligibleForBenefitEqvGrid" m)
      case map (.clConseq) grid.rdModeA of
        [ConsEquals (EForAll _ (EList rows) _)] -> length rows `shouldBe` 4
        other -> expectationFailure ("unexpected grid shape: " <> show other)

    it "wraps the #EVAL directive in a #[test] scope with an unfilled block (R7)" $ do
      m <- lowerOk appendixA
      [ s.sdIsTest | s <- scopeDecls m, s.sdName == "Test1" ] `shouldBe` [True]
      -- the expected value is the CLI's job: only it has the evaluator, and the
      -- oracle must be L4 rather than `clerk test --reset`
      [ (t.tcCommand, t.tcOutput, isJust t.tcBinding)
        | SegTestCli t <- m.modSegments, "Test1" `Text.isInfixOf` t.tcCommand ]
        `shouldBe` [("catala test-scope Test1 --disable-warnings -F json", [], True)]

    it "compiles a WHERE helper to `let … in` and a cross-decision call to a scope call" $ do
      m <- lowerOk appendixA
      let r = ruleOf "benefit_amount" (scopeBody "BenefitAmount" m)
      case map (.clConseq) r.rdModeA of
        [ConsEquals (ELet "bonus" _ body)] ->
          body `shouldBe`
            EIf (EScopeOut "EligibleForBenefit" [("a", EVar "a")] "eligible_for_benefit")
                (EBin BAdd (ELit (LDec 1000)) (EVar "bonus"))
                (ELit (LDec 0))
        other -> expectationFailure ("unexpected body shape: " <> show other)

    it "emits no helper toplevels: nothing is reachable but the two exports" $ do
      m <- lowerOk appendixA
      topdefs m `shouldBe` []

  describe "the §6 fragment" $ do
    it "lowers a reachable non-exported helper to a private toplevel (R1)" $ do
      m <- lowerOk $ Text.unlines
        [ "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`doubled` n MEANS n TIMES 2"
        , ""
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`unused helper` n MEANS n PLUS 1"
        , ""
        , "@export"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`answer` n MEANS `doubled` n"
        ]
      map (.tdName) (topdefs m) `shouldBe` ["doubled"]
      map (\t -> (t.tdParams, t.tdReturn)) (topdefs m)
        `shouldBe` [([("n", TDecimal)], TDecimal)]
      -- `unused helper` is unreachable, so R1 does not emit it at all
      map (.tdL4) (topdefs m) `shouldNotContain` ["unused helper"]

    it "lowers CONSIDER over an enum to a match with payload binders (§4.3)" $ do
      m <- lowerOk $ Text.unlines
        [ "DECLARE Status IS ONE OF"
        , "    Employed HAS salary IS A NUMBER"
        , "    Retired"
        , ""
        , "@export"
        , "GIVEN s IS A Status"
        , "GIVETH A NUMBER"
        , "`income of` s MEANS"
        , "  CONSIDER s"
        , "  WHEN Employed sal THEN sal"
        , "  WHEN Retired      THEN 20000"
        ]
      map (\e -> (e.enName, map (.caName) e.enCases)) (enums m)
        `shouldBe` [("Status", ["Employed", "Retired"])]
      let r = ruleOf "income_of" (scopeBody "IncomeOf" m)
      map (.clConseq) r.rdModeA `shouldBe`
        [ ConsEquals (EMatch (EVar "s")
            [ CatArm (PCon "Employed" (Just "sal")) (EVar "sal")
            , CatArm (PCon "Retired" Nothing) (ELit (LDec 20000))
            ]) ]

    it "fills a @nonexhaustive CONSIDER's missing arms with `impossible` (§4.3)" $ do
      m <- lowerOk $ Text.unlines
        [ "DECLARE Colour IS ONE OF Red, Green, Blue"
        , ""
        , "@export nonexhaustive"
        , "GIVEN c IS A Colour"
        , "GIVETH A NUMBER"
        , "`partial` c MEANS"
        , "  CONSIDER c"
        , "  WHEN Red   THEN 1"
        , "  WHEN Green THEN 2"
        ]
      let r = ruleOf "partial" (scopeBody "Partial" m)
      case map (.clConseq) r.rdModeA of
        [ConsEquals (EMatch _ arms)] -> do
          map (.armPat) arms `shouldBe`
            [PCon "Red" Nothing, PCon "Green" Nothing, PCon "Blue" Nothing]
          case map (.armBody) arms of
            [_, _, EImpossible (Just msg)] -> msg `shouldSatisfy` Text.isInfixOf "Blue"
            other -> expectationFailure ("expected an impossible arm, got " <> show other)
        other -> expectationFailure ("unexpected shape: " <> show other)

    it "lowers MAYBE to `optional of` with Present/Absent (§4.1)" $ do
      m <- lowerOk $ Text.unlines
        [ "@export"
        , "GIVEN m IS A MAYBE NUMBER"
        , "GIVETH A NUMBER"
        , "`or zero` m MEANS"
        , "  CONSIDER m"
        , "  WHEN NOTHING THEN 0"
        , "  WHEN JUST x  THEN x"
        ]
      let d = scopeDecl "OrZero" m
      [ v.svShape | v <- d.sdVars, v.svKind == VarInput ]
        `shouldBe` [ShContent (TOption TDecimal)]
      let r = ruleOf "or_zero" (scopeBody "OrZero" m)
      map (.clConseq) r.rdModeA `shouldBe`
        [ ConsEquals (EMatch (EVar "m")
            [ CatArm (PCon "Absent" Nothing) (ELit (LDec 0))
            , CatArm (PCon "Present" (Just "x")) (EVar "x")
            ]) ]

    it "absorbs prelude combinators into Catala's binder forms (R5, §4.7)" $ do
      m <- lowerOk $ Text.unlines
        [ "IMPORT prelude"
        , ""
        , "DECLARE Household HAS members IS A LIST OF NUMBER"
        , ""
        , "@export"
        , "GIVEN h IS A Household"
        , "GIVETH A BOOLEAN"
        , "`ok` h MEANS"
        , "  sum (h's members) GREATER THAN 0"
        , "  AND all (GIVEN m YIELD m AT LEAST 0) (h's members)"
        ]
      let r = ruleOf "ok" (scopeBody "Ok" m)
          ms = EProj (EVar "h") "members"
      -- `AND` is the short-circuiting conditional, not Catala's strict `and`.
      map (.clCondition) r.rdModeA `shouldBe`
        [ Just (EIf (EBin BGt (EStdCall "Decimal.sum" [ms]) (ELit (LDec 0)))
                    (EForAll "m" ms (EBin BGeq (EVar "m") (ELit (LDec 0))))
                    (ELit (LBool False))) ]

    it "turns TYPICALLY into a context variable with an in-scope default (R10)" $ do
      m <- lowerOk $ Text.unlines
        [ "@export"
        , "GIVEN n IS A NUMBER TYPICALLY 1000"
        , "GIVETH A BOOLEAN"
        , "`big` n MEANS n GREATER THAN 500"
        ]
      let d = scopeDecl "Big" m
      [ v.svKind | v <- d.sdVars, v.svName == "n" ] `shouldBe` [VarContext]
      let b = scopeBody "Big" m
      map (.rdVar) b.sbRules `shouldBe` ["n", "big"]
      map (.clConseq) (ruleOf "n" b).rdModeA `shouldBe` [ConsEquals (ELit (LDec 1000))]

    it "builds a first-match priority ladder for BRANCH (R4, §4.4)" $ do
      m <- lowerOk $ Text.unlines
        [ "@export"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`band` n MEANS"
        , "  BRANCH"
        , "    IF n GREATER THAN 100 THEN 3"
        , "    IF n GREATER THAN  50 THEN 2"
        , "    OTHERWISE 1"
        ]
      let r = ruleOf "band" (scopeBody "Band" m)
      -- Mode A is the nested if/else; Mode B is base + two chained exceptions,
      -- highest priority last, so Catala's "the exception wins" reproduces
      -- L4's first-match.
      map (.clConseq) r.rdModeA `shouldBe`
        [ ConsEquals (EIf (EBin BGt (EVar "n") (ELit (LDec 100))) (ELit (LDec 3))
                       (EIf (EBin BGt (EVar "n") (ELit (LDec 50))) (ELit (LDec 2))
                          (ELit (LDec 1)))) ]
      case r.rdModeB of
        Nothing -> expectationFailure "no Mode B ladder was derived for the BRANCH"
        Just cs -> do
          map (.clKind) cs `shouldBe`
            [ ClLabel "band_r0"
            , ClLabelExc "band_r1" "band_r2"
            , ClLabelExc "band_r2" "band_r0"
            ]
          map (.clConseq) cs `shouldBe`
            [ ConsEquals (ELit (LDec 1))    -- the OTHERWISE is the base
            , ConsEquals (ELit (LDec 3))    -- arm 1: outranks arm 2
            , ConsEquals (ELit (LDec 2))    -- arm 2: outranks the base
            ]

    it "maps a literal YMD to a date literal and an out-of-range one to `impossible` (R3)" $ do
      m <- lowerOk $ Text.unlines
        [ "IMPORT daydate"
        , ""
        , "@export"
        , "GIVETH A DATE"
        , "`millennium` MEANS YMD 2000 1 1"
        , ""
        , "@export"
        , "GIVETH A DATE"
        , "`no such day` MEANS YMD 2023 2 29"
        ]
      map (.clConseq) (ruleOf "millennium" (scopeBody "Millennium" m)).rdModeA
        `shouldBe` [ConsEquals (ELit (LDate 2000 1 1))]
      case map (.clConseq) (ruleOf "no_such_day" (scopeBody "NoSuchDay" m)).rdModeA of
        [ConsEquals (EImpossible (Just msg))] -> msg `shouldSatisfy` Text.isInfixOf "2023-2-29"
        other -> expectationFailure ("expected an `impossible` refusal, got " <> show other)

    -- 'LDate' holds Ints, and 'fromInteger' to an Int wraps modulo 2^64: the month
    -- 2^64 + 3 is 3, and -2^64 + 3 is 3 too. A month or a day outside 1 to 12 and 1
    -- to 31 is no month and no day, whatever Int it would wrap to.
    it "refuses a literal month or day that only wraps to a real one, and still reads a real date" $ do
      m <- lowerOk $ Text.unlines
        [ "IMPORT daydate"
        , ""
        , "@export"
        , "GIVETH A DATE"
        , "`wide month` MEANS YMD 2020 18446744073709551619 1"
        , ""
        , "@export"
        , "GIVETH A DATE"
        , "`wide day` MEANS YMD 2020 3 18446744073709551619"
        , ""
        , "@export"
        , "GIVETH A DATE"
        , "`negative wide month` MEANS YMD 2020 -18446744073709551613 1"
        , ""
        , "@export"
        , "GIVETH A DATE"
        , "`negative wide day` MEANS YMD 2020 3 -18446744073709551613"
        , ""
        , "@export"
        , "GIVETH A DATE"
        , "`real date` MEANS YMD 2020 3 1"
        ]
      let conseqs rule scope = map (.clConseq) (ruleOf rule (scopeBody scope m)).rdModeA
          refusal rule scope expected = case conseqs rule scope of
            [ConsEquals (EImpossible (Just msg))] -> msg `shouldSatisfy` Text.isInfixOf expected
            other -> expectationFailure ("expected an `impossible` refusal, got " <> show other)
      refusal "wide_month" "WideMonth" "2020-18446744073709551619-1"
      refusal "wide_day" "WideDay" "2020-3-18446744073709551619"
      refusal "negative_wide_month" "NegativeWideMonth" "2020--18446744073709551613-1"
      refusal "negative_wide_day" "NegativeWideDay" "2020-3--18446744073709551613"
      conseqs "real_date" "RealDate" `shouldBe` [ConsEquals (ELit (LDate 2020 3 1))]

    it "gives a literal YMD the evaluator's reason, and calls a helper that keeps all three otherwise" $ do
      m <- lowerOk $ Text.unlines
        [ "IMPORT daydate"
        , ""
        , "@export"
        , "GIVETH A DATE"
        , "`half year` MEANS YMD 2026.5 7 1"
        , ""
        , "@export"
        , "GIVETH A DATE"
        , "`month before day` MEANS YMD 2026 13 32"
        , ""
        , "@export"
        , "GIVEN m IS A NUMBER"
        , "GIVETH A DATE"
        , "`computed month` MEANS YMD 2026 m 1"
        ]
      let refusal rule scope expected =
            case map (.clConseq) (ruleOf rule (scopeBody scope m)).rdModeA of
              [ConsEquals (EImpossible (Just msg))] -> msg `shouldSatisfy` Text.isInfixOf expected
              other -> expectationFailure ("expected an `impossible` refusal, got " <> show other)
      refusal "half_year" "HalfYear" "YMD: the year is not a whole number"
      refusal "month_before_day" "MonthBeforeDay" "YMD: the month is not a whole number from 1 to 12"
      case map (.clConseq) (ruleOf "computed_month" (scopeBody "ComputedMonth" m)).rdModeA of
        [ConsEquals (ECall "l4_ymd" [_, _, _])] -> pure ()
        other -> expectationFailure ("expected a call of l4_ymd, got " <> show other)
      let out = renderModule m
      mapM_ (\needle -> out `shouldSatisfy` Text.isInfixOf needle)
        [ "declaration l4_ymd content date"
        , "#[error.message = \"YMD: the month is not a whole number from 1 to 12\"] impossible"
        , "#[error.message = \"YMD: the year is not a whole number\"] impossible"
        , "#[error.message = \"YMD: that month has no such day in that year\"] impossible"
        ]

    it "reads `Year month day` as `YMD`" $ do
      m <- lowerOk $ Text.unlines
        [ "IMPORT daydate"
        , ""
        , "@export"
        , "GIVETH A DATE"
        , "`millennium` MEANS `Year month day` 2000 1 1"
        , ""
        , "@export"
        , "GIVEN m IS A NUMBER"
        , "GIVETH A DATE"
        , "`computed month` MEANS `Year month day` 2026 m 1"
        ]
      map (.clConseq) (ruleOf "millennium" (scopeBody "Millennium" m)).rdModeA
        `shouldBe` [ConsEquals (ELit (LDate 2000 1 1))]
      renderModule m `shouldSatisfy` Text.isInfixOf "declaration l4_ymd content date"

    it "writes a year a date literal cannot hold through the standard library" $ do
      m <- lowerOk $ Text.unlines
        [ "IMPORT daydate"
        , ""
        , "@export"
        , "GIVETH A DATE"
        , "`before year zero` MEANS YMD -4 2 29"
        , ""
        , "@export"
        , "GIVETH A DATE"
        , "`five digits` MEANS YMD 10000 1 1"
        , ""
        , "@export"
        , "GIVETH A DATE"
        , "`short year` MEANS YMD 4 2 29"
        ]
      let out = renderModule m
      mapM_ (\needle -> out `shouldSatisfy` Text.isInfixOf needle)
        [ "Date.of_year_month_day of -4, 2, 29"
        , "Date.of_year_month_day of 10000, 1, 1"
        , "|0004-02-29|"
        ]

    it "keeps a ladder over literal YMDs, and drops it for a later condition whose YMD can refuse" $ do
      let ladder second = Text.unlines
            [ "IMPORT daydate"
            , ""
            , "@export"
            , "GIVEN d IS A DATE"
            , "      y IS A NUMBER"
            , "GIVETH A NUMBER"
            , "`rate` d y MEANS"
            , "  BRANCH"
            , "    IF d AT LEAST YMD 2021 1 1 THEN 4"
            , "    IF d AT LEAST " <> second <> " THEN 2"
            , "    OTHERWISE 1"
            ]
          fellBack second = do
            m <- lowerOk (ladder second)
            pure (Text.isInfixOf "Mode A fallback" (renderModule m))
      fellBack "YMD 2001 1 1" `shouldReturn` False
      fellBack "YMD y 1 1" `shouldReturn` True
      fellBack "YMD 2001 2 29" `shouldReturn` True

  describe "R11: uninspected strings are elided, inspected ones are errors" $ do
    it "drops a STRING field from the structure and says so" $ do
      m <- lowerOk $ Text.unlines
        [ "DECLARE Person HAS"
        , "    name IS A STRING"
        , "    age  IS A NUMBER"
        , ""
        , "@export"
        , "GIVEN p IS A Person"
        , "GIVETH A BOOLEAN"
        , "`adult` p MEANS p's age AT LEAST 18"
        ]
      map (.fdName) (concatMap (.stFields) (structs m)) `shouldBe` ["age"]
      m.modWarnings `shouldSatisfy` mentions "field `name`"
      m.modWarnings `shouldSatisfy` mentions "R11"

    it "keeps a record built with an elided field constructible" $ do
      m <- lowerOk $ Text.unlines
        [ "DECLARE Person HAS"
        , "    name IS A STRING"
        , "    age  IS A NUMBER"
        , ""
        , "@export"
        , "GIVETH A BOOLEAN"
        , "`sample` MEANS (Person WITH name IS \"bob\", age IS 30)'s age AT LEAST 18"
        ]
      let r = ruleOf "sample" (scopeBody "Sample" m)
      map (.clCondition) r.rdModeA `shouldBe`
        [ Just (EBin BGeq (EProj (EStruct "Person" [("age", ELit (LDec 30))]) "age")
                          (ELit (LDec 18))) ]

    it "rejects reading a string, naming the field and the range" $ do
      es <- lowerErrs $ Text.unlines
        [ "DECLARE Person HAS name IS A STRING"
        , ""
        , "@export"
        , "GIVEN p IS A Person"
        , "GIVETH A BOOLEAN"
        , "`named bob` p MEANS p's name EQUALS \"bob\""
        ]
      es `shouldSatisfy` mentions "field `name` is a STRING"
      es `shouldSatisfy` mentions "string literals have no Catala counterpart"

  describe "the fragment boundary is a diagnostic, not a silent narrowing (§6)" $ do
    it "rejects recursion and names the cycle (R6)" $ do
      es <- lowerErrs $ Text.unlines
        [ "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`fact` n MEANS IF n AT MOST 1 THEN 1 ELSE n TIMES `fact` (n MINUS 1)"
        , ""
        , "@export"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`f` n MEANS `fact` n"
        ]
      es `shouldSatisfy` mentions "recursion has no Catala counterpart"
      es `shouldSatisfy` mentions "fact → fact"

    it "rejects a partial CONSIDER that is not marked @nonexhaustive (§4.3)" $ do
      es <- lowerErrs $ Text.unlines
        [ "DECLARE Colour IS ONE OF Red, Green, Blue"
        , ""
        , "@export"
        , "GIVEN c IS A Colour"
        , "GIVETH A NUMBER"
        , "`partial` c MEANS"
        , "  CONSIDER c"
        , "  WHEN Red   THEN 1"
        , "  WHEN Green THEN 2"
        ]
      es `shouldSatisfy` mentions "does not cover `Blue`"

    it "rejects a list pattern as the structural recursion it is (R6, §4.7)" $ do
      es <- lowerErrs $ Text.unlines
        [ "@export"
        , "GIVEN xs IS A LIST OF NUMBER"
        , "GIVETH A NUMBER"
        , "`head or zero` xs MEANS"
        , "  CONSIDER xs"
        , "  WHEN EMPTY            THEN 0"
        , "  WHEN x FOLLOWED BY ys THEN x"
        ]
      es `shouldSatisfy` mentions "list pattern"

    -- smucclaw/l4-ide#958, both emission sites. R1 puts an @export'd decision in
    -- a Catala SCOPE and every other reachable decision in a TOPLEVEL, and
    -- Catala allows `output of S with { … }` only inside a scope. Until these
    -- refusals, both shapes below lowered clean, `l4 export catala` exited 0 in
    -- silence, and `catala typecheck` rejected the file it had just written with
    -- "Scope calls are not allowed outside of a scope" (measured on the pristine
    -- tree at 6e9b57bb against catala 1.2.1, exit 123).
    it "rejects an @export'd callee called from a non-exported caller (R1, §8.1)" $ do
      es <- lowerErrs $ Text.unlines
        [ "@export"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`the base` n MEANS n TIMES 2"
        , ""
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`the middle` n MEANS `the base` n PLUS 1"
        , ""
        , "@export"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`the top` n MEANS `the middle` n PLUS 10"
        ]
      es `shouldSatisfy` mentions "is @export'd, so it compiles to a Catala scope"
      es `shouldSatisfy` mentions "Mark this caller @export too"

    -- The combinator arm is a separate site: it had no context check whatsoever,
    -- so a fix to the direct-call path alone would have left this reachable.
    it "rejects the same composition reached through a combinator (R5, §8.5)" $ do
      es <- lowerErrs $ Text.unlines
        [ "IMPORT prelude"
        , ""
        , "@export"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`double` n MEANS n TIMES 2"
        , ""
        , "GIVEN xs IS A LIST OF NUMBER"
        , "GIVETH A NUMBER"
        , "`all doubled` xs MEANS sum (map `double` xs)"
        , ""
        , "@export"
        , "GIVEN xs IS A LIST OF NUMBER"
        , "GIVETH A NUMBER"
        , "`total` xs MEANS `all doubled` xs PLUS 1"
        ]
      es `shouldSatisfy` mentions "is @export'd, so it compiles to a Catala scope"
      -- not the generic "must be a literal lambda or a one-argument definition"
      -- fallthrough, which would tell the author their argument is the wrong
      -- shape when it is exactly the right shape in the wrong place
      es `shouldSatisfy` mentions "Mark this caller @export too"

    -- The guard is 'cxInScope', NOT 'cxAssumeOK', and this is why: an R7
    -- `#[test]` scope IS a Catala scope, so calling an exported decision from
    -- one is legal and is the entire point of R7. Keying the refusal on
    -- 'cxAssumeOK' — which is False in a test body — would refuse every test
    -- scope the emitter produces.
    it "still emits a test scope's call to an exported decision (R7, §8.7)" $ do
      m <- lowerOk $ Text.unlines
        [ "@export"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`the base` n MEANS n TIMES 2"
        , ""
        , "#EVAL `the base` 21"
        ]
      map (.sdName) (scopeDecls m) `shouldSatisfy` elem "Test1"

    it "rejects a WHERE binding that takes parameters (§4.2)" $ do
      es <- lowerErrs $ Text.unlines
        [ "@export"
        , "GIVEN n IS A NUMBER"
        , "GIVETH A NUMBER"
        , "`twice` n MEANS dbl n"
        , "  WHERE dbl x MEANS x TIMES 2"
        ]
      es `shouldSatisfy` mentions "local function"

    it "reports every broken decision in one batch, not just the first (§6)" $ do
      es <- lowerErrs $ Text.unlines
        [ "DECLARE Person HAS"
        , "    name IS A STRING"
        , "    age  IS A NUMBER"
        , ""
        , "@export"
        , "GIVEN p IS A Person"
        , "GIVETH A BOOLEAN"
        , "`one` p MEANS p's name EQUALS \"a\""
        , ""
        , "@export"
        , "GIVEN p IS A Person"
        , "GIVETH A NUMBER"
        , "`two` p MEANS p's age MODULO 2"
        ]
      es `shouldSatisfy` mentions "one"
      es `shouldSatisfy` mentions "two"
      es `shouldSatisfy` mentions "modulo"
      length es `shouldSatisfy` (>= 3)

    it "says so when there is nothing to export" $ do
      lower "GIVETH A NUMBER\n`x` MEANS 1\n"
        `shouldBe` Left ["no @export-annotated DECIDE found to compile to Catala"]

  -- The bug this pins was found by the emitted equivalence grid itself, not by
  -- reading the code: on a rate table whose guards nest, the first version made
  -- arm i an exception to arm i-1, which reverses the cascade and silently
  -- returns the WIDEST matching band. `clerk test` reported all_agree = false.
  describe "R4: the arm ladder reproduces L4's first-match order" $ do
    let bands = Text.unlines
          [ "@export"
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "`band` n MEANS"
          , "  BRANCH"
          , "    IF n GREATER THAN 100 THEN 40"
          , "    IF n GREATER THAN  50 THEN 25"
          , "    OTHERWISE                  10"
          ]

    it "makes arm 1 an exception to arm 2, and the last arm one to the base" $ do
      m <- lowerOk bands
      let r = ruleOf "band" (scopeBody "Band" m)
      r.rdEmitted `shouldBe` ModeB
      map (.clKind) (emittedClauses r)
        `shouldBe` [ ClLabel "band_r0"                     -- the OTHERWISE, lowest priority
                   , ClLabelExc "band_r1" "band_r2"        -- arm 1 outranks arm 2
                   , ClLabelExc "band_r2" "band_r0"        -- arm 2 outranks the base
                   ]

    it "records the rewrite as a value cascade the grid can enumerate" $ do
      m <- lowerOk bands
      let r = ruleOf "band" (scopeBody "Band" m)
      fmap (.eqKind) r.rdEqv `shouldBe` Just (EqvArmsValue 2)

  describe "R8: the literate weave" $ do
    let statute = Text.unlines
          [ "§ `Winter allowance`"
          , ""
          , "§§ `Section 1`"
          , ""
          , "@ref s1(1)"
          , "@export Whether the household qualifies."
          , "GIVEN h IS A BOOLEAN"
          , "GIVETH A BOOLEAN"
          , "DECIDE `qualifies` IF"
          , "        \"A household qualifies for the allowance if\""
          , "    AND h"
          ]

    it "turns § headers into Markdown headings, nested by depth" $ do
      m <- lowerOk statute
      let prose = concat [ ls | SegProse ls <- m.modSegments ]
      prose `shouldSatisfy` elem "## Winter allowance"
      prose `shouldSatisfy` elem "### Section 1"
      prose `shouldSatisfy` elem "#### `qualifies`"

    it "carries inert scaffolding across as the law text above the fence" $ do
      m <- lowerOk statute
      concat [ ls | SegProse ls <- m.modSegments ]
        `shouldSatisfy` elem "A household qualifies for the allowance if"

    it "renders a @ref citation, with the annotation keyword stripped" $ do
      m <- lowerOk statute
      concat [ ls | SegProse ls <- m.modSegments ] `shouldSatisfy` elem "*Source: s1(1).*"

    -- A stack of @refs shows its nearest, the one written closest above the
    -- rule (ruled 2026-10-12, bench "Main Wave Rulings" card R1).
    it "cites the nearest of several @refs written above a rule" $ do
      m <- lowerOk $ Text.unlines
        [ "§ `Winter allowance`"
        , ""
        , "@ref s1(1)"
        , "@ref s1(2)"
        , "@export Whether the household qualifies."
        , "GIVEN h IS A BOOLEAN"
        , "GIVETH A BOOLEAN"
        , "DECIDE `qualifies` IF"
        , "    h"
        ]
      let prose = concat [ ls | SegProse ls <- m.modSegments ]
      prose `shouldSatisfy` elem "*Source: s1(2).*"
      prose `shouldNotSatisfy` elem "*Source: s1(1).*"

    -- A @ref refers to what FOLLOWS it. One written after code on its line is
    -- attached to nothing, not to the next rule, whose citation it would
    -- otherwise become with no one the wiser (card R1, option A).
    it "cites nothing for a @ref written after code on its line" $ do
      m <- lowerOk $ Text.unlines
        [ "§ `Winter allowance`"
        , ""
        , "@export Whether the household qualifies."
        , "GIVEN h IS A BOOLEAN"
        , "GIVETH A BOOLEAN"
        , "DECIDE `qualifies` IF"
        , "    h @ref s1(1)"
        , ""
        , "@export Whether the household is large."
        , "GIVEN h IS A BOOLEAN"
        , "GIVETH A BOOLEAN"
        , "DECIDE `is large` IF"
        , "    h"
        ]
      let prose = concat [ ls | SegProse ls <- m.modSegments ]
      filter ("*Source:" `Text.isPrefixOf`) prose `shouldBe` []

    it "puts an @export description on the scope as #[description]" $ do
      m <- lowerOk statute
      (scopeDecl "Qualifies" m).sdDesc `shouldBe` Just "Whether the household qualifies."

    it "defuses prose that would otherwise be read as Catala syntax" $ do
      -- A line starting with `>` is a Catala DIRECTIVE, not a blockquote:
      -- catala 1.2.1 rejects the file with "Unclosed block or missing newline".
      let m = CatModule
            { modName = "T", modSource = "t.l4", modWarnings = []
            , modSegments = [ SegProse ["> quoted statute text", "a ``` fence"] ]
            }
      renderModule m `shouldSatisfy` Text.isInfixOf "\\> quoted statute text"
      renderModule m `shouldNotSatisfy` Text.isInfixOf "```"

  describe "provenance" $ do
    it "names the module after the source file's basename" $ do
      m <- lowerOk appendixA
      -- checkWithImports synthesises an in-memory URI; the module name is
      -- derived from its basename, so it is at least non-empty and capitalised.
      m.modName `shouldSatisfy` (not . Text.null)
      Text.take 1 m.modName `shouldBe` Text.toUpper (Text.take 1 m.modName)
      m.modSource `shouldSatisfy` (not . Text.null)

  describe "name mangling" $ do
    it "splits camel humps and keeps Catala keywords safe" $ do
      map catIdent ["isVeteran", "benefit amount", "date", "2ndTry"]
        `shouldBe` ["is_veteran", "benefit_amount", "date_", "v_2nd_try"]
      map catUpper ["eligible for benefit", "applicant"]
        `shouldBe` ["EligibleForBenefit", "Applicant"]

    it "reports mangling collisions rather than conflating definitions" $ do
      es <- lowerErrs $ Text.unlines
        [ "@export"
        , "GIVETH A NUMBER"
        , "`net pay` MEANS 1"
        , ""
        , "@export"
        , "GIVETH A NUMBER"
        , "`net-pay` MEANS 2"
        ]
      es `shouldSatisfy` mentions "name collision"

  -- The emitter is a later phase's subject, but one of its rules was found by
  -- running the real toolchain over a ladder base and is easy to regress:
  -- Catala's `consequence` keyword belongs to the *condition* clause
  -- (`condition_consequence := UNDER_CONDITION expr CONSEQUENCE`), so an
  -- unconditional rule is `rule v fulfilled`, never
  -- `rule v consequence fulfilled` — which catala 1.2.1 rejects outright.
  describe "emission of an unconditional rule (the Mode B ladder base)" $ do
    it "omits `consequence` when there is no `under condition`" $ do
      let m = CatModule
            { modName = "T", modSource = "t.l4", modWarnings = []
            , modSegments =
                [ SegCode [ ItemScope (CatScopeBody "S"
                    [ CatRuleDef
                        { rdVar = "v"
                        , rdModeA =
                            [ CatClause (ClLabel "v_r0") Nothing ConsNotFulfilled
                            , CatClause (ClException (Just "v_r0"))
                                (Just (ELit (LBool True))) ConsFulfilled
                            ]
                        , rdModeB = Nothing, rdEmitted = ModeA, rdFallback = Nothing
                        , rdEqv = Nothing, rdNotes = []
                        } ]) ]
                ]
            }
          out = renderModule m
      out `shouldSatisfy` Text.isInfixOf "label v_r0 rule v\n    not fulfilled"
      out `shouldSatisfy` Text.isInfixOf "consequence fulfilled"
      out `shouldNotSatisfy` Text.isInfixOf "consequence not fulfilled"
