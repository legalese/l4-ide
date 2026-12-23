{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE PatternSynonyms #-}
module MixfixParserSpec (spec) where

import Base hiding (listToMaybe)
import Data.Maybe (listToMaybe)
import qualified Data.Text as T
import L4.ExactPrint (exactprint)
import L4.Lexer (PError (..))
import L4.Parser (execProgramParser)
import L4.Syntax (AppForm (..), Decide (..), Expr (..), Module (..), Name, Section (..), TopDecl (..), rawName, rawNameToText)
import Test.Hspec

-- | The parser reads a call of a mixfix rule as a phrase: the items written
-- one after another, decided by layout alone. Which of them are the rule's
-- words is the type checker's to say ('L4.TypeCheck.Phrase'), so the parser
-- needs no rules, and parses a module the same whatever it imports.
spec :: Spec
spec =
  describe "Mixfix calls as phrases" $ do
    it "parses a module of mixfix rules and their calls" $
      parsesOk mixfixFixture

    it "takes the items of a phrase on later lines, right of where it starts, or in brackets" $ do
      moduleAst <- parsed multilineFixture
      postfixBody <- expectBody "demo_multiline_postfix" moduleAst
      mixfixBody <- expectBody "demo_multiline_mixfix" moduleAst
      chainBody <- expectBody "demo_multiline_chain" moduleAst
      phraseItems postfixBody `shouldBe` Just ["radius", "squared"]
      phraseItems mixfixBody `shouldBe` Just ["base", "raised to", "exponent"]
      phraseItems chainBody `shouldBe` Just ["payer", "remits", "payee", "to settle", "ledger"]

    -- The parser does not know how many inputs a word takes, so it does not
    -- need to: a call that gives `within` two inputs, beside a rule that
    -- takes one after it, is one phrase like any other.
    it "parses a call whatever the rules with its words take" $ do
      moduleAst <- parsed inputCountsFixture
      body <- expectBody "two inputs after within" moduleAst
      fmap length (phraseItems body) `shouldBe` Just 4

    -- A bracket that holds a record update is one item like any other. Only a
    -- @BUT@ straight after a first item's bracket makes it the base of an
    -- update, and that update takes what follows it.
    it "goes on after a bracket that holds a record update" $ do
      moduleAst <- parsed $ T.unlines
        [ "DECLARE Person HAS age IS A NUMBER"
        , ""
        , "GIVEN a IS A Person"
        , "      b IS A Person"
        , "GIVETH A NUMBER"
        , "`combined age` a b MEANS a's age PLUS b's age"
        , ""
        , "GIVEN applicant IS A Person"
        , "GIVETH A NUMBER"
        , "`passed on` MEANS `combined age` (applicant BUT WITH age IS 44) applicant"
        ]
      body <- expectBody "passed on" moduleAst
      case body of
        Phrase _ [App _ f [], Update {}, App _ b []] ->
          (rawNameText f, rawNameText b) `shouldBe` ("combined age", "applicant")
        _ -> expectationFailure $ "Expected a phrase of three items, got: " <> show body

    describe "exact-print round-trip (issue #918)" $ do
      -- `l4 format` is exactprint of the parsed AST, so exactprint must be
      -- the identity on source text. Before the fix, infix mixfix call
      -- sites were rewritten to prefix form (`1 UNION 2` -> `UNION 1 2`)
      -- and chained keywords were printed twice.
      it "round-trips the mixfix fixture (bare + backticked, binary + ternary)" $
        roundTrips mixfixFixture

      it "round-trips the multiline fixture (aligned mixfix + postfix)" $
        roundTrips multilineFixture

      it "round-trips the issue-918 repro (UNION call sites stay infix)" $
        roundTrips issue918Fixture

      it "round-trips an unparenthesized chain without reordering tokens" $
        -- `1 UNION 2 UNION 3` does not typecheck (it reads two ways), but
        -- formatting happens before typechecking and must not reorder tokens.
        roundTrips (unionPrologue <> "chain MEANS 1 UNION 2 UNION 3\n")

      it "round-trips infix call sites with trailing comments" $
        roundTrips (unionPrologue <> "commented MEANS 1 UNION 2 -- trailing note\n")

roundTrips :: T.Text -> Expectation
roundTrips src = do
  moduleAst <- parsed src
  case exactprint moduleAst of
    Left err -> expectationFailure $ "exactprint failed: " <> show err
    Right printed -> printed `shouldBe` src

parsesOk :: T.Text -> Expectation
parsesOk src = void (parsed src)

parsed :: T.Text -> IO (Module Name)
parsed src =
  case execProgramParser uri src of
    Left errs -> do
      expectationFailure $ "Parser failed with: " <> show (fmap (.message) errs)
      fail "unreachable"
    Right (moduleAst, _warnings) -> pure moduleAst
  where
    uri = toNormalizedUri (Uri "file:///mixfix-parser-spec")

-- | The spellings of a phrase's items, when each is a name or a number.
phraseItems :: Expr Name -> Maybe [T.Text]
phraseItems = \ case
  Phrase _ es -> traverse item es
  _ -> Nothing
  where
    item = \ case
      App _ n [] -> Just (rawNameText n)
      Lit _ l -> Just (T.pack (show l))
      _ -> Nothing

unionPrologue :: T.Text
unionPrologue =
  T.unlines
    [ "IMPORT prelude"
    , ""
    , "GIVEN p IS A NUMBER"
    , "      q IS A NUMBER"
    , "GIVETH A NUMBER"
    , "p UNION q MEANS p + q"
    , ""
    ]

issue918Fixture :: T.Text
issue918Fixture =
  unionPrologue
    <> T.unlines
      [ "single MEANS 1 UNION 2"
      , ""
      , "nested MEANS (1 UNION 2) UNION 3"
      , ""
      , "backtick MEANS 1 `UNION` 2"
      ]

expectBody :: T.Text -> Module Name -> IO (Expr Name)
expectBody target modu =
  case lookupDecideBody target modu of
    Nothing -> do
      let names = decideNames modu
      expectationFailure ("Unable to find Decide named " <> T.unpack target <> ". Available: " <> show (map T.unpack names))
      fail "unreachable"
    Just body -> pure body

decideNames :: Module Name -> [T.Text]
decideNames (MkModule _ _ (MkSection _ _ _ _ decls)) =
  [ rawNameText fn
  | Decide _ (MkDecide _ _ (MkAppForm _ fn _ _) _) <- decls
  ]

lookupDecideBody :: T.Text -> Module Name -> Maybe (Expr Name)
lookupDecideBody target (MkModule _ _ (MkSection _ _ _ _ decls)) =
  listToMaybe
    [ body
    | Decide _ (MkDecide _ _ (MkAppForm _ fn _ _) body) <- decls
    , rawNameText fn == target
    ]

rawNameText :: Name -> T.Text
rawNameText = rawNameToText . rawName

mixfixFixture :: T.Text
mixfixFixture =
  T.unlines
    [ "§ `Mixfix Operators With Variables`"
    , ""
    , "-- Regression tests ensuring mixfix operators (beyond pure postfix) accept bare"
    , "-- variables as operands, both at top level and within LET...IN blocks."
    , "--"
    , "-- These tests complement postfix coverage in postfix-with-variables.l4."
    , ""
    , "IMPORT prelude"
    , ""
    , "-- Simple binary mixfix operator."
    , "GIVEN left IS A NUMBER, right IS A NUMBER"
    , "left `mixadd` right MEANS left + right"
    , ""
    , "-- Ternary mixfix operator with two keywords."
    , "GIVEN base IS A NUMBER, delta IS A NUMBER, cap IS A NUMBER"
    , "base `climb` delta `toward` cap MEANS base + delta + cap"
    , ""
    , "-- Another ternary operator whose keywords can be written without backticks."
    , "GIVEN start IS A NUMBER, pivot IS A NUMBER, finish IS A NUMBER"
    , "start `via` pivot `onto` finish MEANS start + pivot + finish"
    , ""
    , "-- ====================================================================="
    , "-- Tests: binary mixfix with bare variables"
    , "-- ====================================================================="
    , ""
    , "GIVEN x IS A NUMBER"
    , "mixfixVarInfixBacktick MEANS x `mixadd` 5"
    , ""
    , "#EVAL mixfixVarInfixBacktick OF 7"
    , "-- Expected: 12"
    , ""
    , "-- Mixfix analogue of the original postfix bug:"
    , "-- Previously, bare variables like `x mixadd 5` could be mis-parsed similarly to `x squared`."
    , "GIVEN x_bug IS A NUMBER"
    , "mixfixOriginalShape MEANS x_bug mixadd 5"
    , ""
    , "#EVAL mixfixOriginalShape OF 3"
    , "-- Expected: 8"
    , ""
    , "-- LET...IN scope still sees bare variables."
    , "GIVEN z IS A NUMBER"
    , "mixfixVarInfixLet MEANS"
    , "  LET tmp BE z + 1"
    , "  IN tmp mixadd 2"
    , ""
    , "#EVAL mixfixVarInfixLet OF 4"
    , "-- Expected: 7"
    , ""
    , "-- ====================================================================="
    , "-- Tests: ternary mixfix with bare variables"
    , "-- ====================================================================="
    , ""
    , "GIVEN a IS A NUMBER, b IS A NUMBER"
    , "mixfixVarMultiBacktick MEANS a `climb` b `toward` 10"
    , ""
    , "#EVAL mixfixVarMultiBacktick OF 2, 3"
    , "-- Expected: 15"
    , ""
    , "GIVEN c IS A NUMBER, d IS A NUMBER"
    , "mixfixVarMultiBare MEANS c via d onto 1"
    , ""
    , "#EVAL mixfixVarMultiBare OF 5, 6"
    , "-- Expected: 12"
    ]

multilineFixture :: T.Text
multilineFixture =
  T.unlines
    [ "IMPORT prelude"
    , ""
    , "GIVEN n IS A NUMBER"
    , "n squared MEANS n * n"
    , ""
    , "GIVEN radius IS A NUMBER"
    , "demo_multiline_postfix radius MEANS"
    , "  radius"
    , "    `squared`"
    , ""
    , "GIVEN base IS A NUMBER"
    , "      exponent IS A NUMBER"
    , "base `raised to` exponent MEANS base * exponent"
    , ""
    , "demo_multiline_mixfix base exponent MEANS"
    , "  ("
    , "    base"
    , "    `raised to`"
    , "    exponent"
    , "  )"
    , ""
    , "GIVEN payer IS A NUMBER"
    , "      payee IS A NUMBER"
    , "      ledger IS A NUMBER"
    , "payer `remits` payee `to settle` ledger MEANS payer + payee + ledger"
    , ""
    , "demo_multiline_chain payer payee ledger MEANS"
    , "  payer"
    , "    `remits`"
    , "    payee"
    , "    `to settle`"
    , "    ledger"
    ]

-- | Two rules with `within`, which take one input after it and two, and a call
-- that gives it two.
inputCountsFixture :: T.Text
inputCountsFixture =
  T.unlines
    [ "GIVEN x IS A NUMBER, low IS A NUMBER"
    , "GIVETH A BOOLEAN"
    , "x `within` low MEANS x >= low"
    , ""
    , "GIVEN x IS A NUMBER, low IS A NUMBER, high IS A NUMBER"
    , "GIVETH A BOOLEAN"
    , "x `within` low high MEANS x >= low AND x <= high"
    , ""
    , "`two inputs after within` MEANS 5 `within` 1 10"
    ]
