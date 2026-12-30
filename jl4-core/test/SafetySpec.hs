{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE OverloadedRecordDot #-}

-- | The safety analysis ('L4.Safety') that comes before a proof: which
-- definitions it certifies, and the clause that refuses each of the others.
--
-- One module holds a definition for each clause, with the neighbour that must
-- not be refused beside it (a division by a literal beside a division by an
-- input), so that a clause that stops firing, and a clause that fires too
-- often, both fail here.
-- The clause tags are the interface, because "L4.Prove.Engine" decides by tag
-- what the lowering's own definedness terms may stand in for.
module SafetySpec (spec) where

import Data.List (sort)
import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import Test.Hspec

import L4.API.VirtualFS (TypeCheckWithDepsResult (..), checkWithImports, emptyVFS)
import L4.Annotation (rangeOf)
import L4.Safety
import L4.Syntax
import qualified L4.TypeCheck as TC

spec :: Spec
spec = describe "L4.Safety" $ do
  it "certifies a total, pure, deterministic definition, one that reads an ASSUME, and a division that is guarded or by a literal" $ do
    issues <- safetyOf source
    mapM_ (\n -> (n, fmap (map (.safClause)) (Map.lookup n issues)) `shouldBe` (n, Nothing))
      ["double", "reads x", "by two", "guarded", "total", "complete", "shows a number"]

  it "refuses an operation that can raise, by the clause that names it" $ do
    issues <- safetyOf source
    clausesOf issues ["by n", "rest"] `shouldBe` [("by n", ["L3"]), ("rest", ["L4"])]

  it "refuses a CONSIDER that can miss, whether the checker said so or its analysis was suppressed" $ do
    issues <- safetyOf source
    clausesOf issues ["partial", "by literal pattern"]
      `shouldBe` [("by literal pattern", ["L1"]), ("partial", ["L1"])]

  it "refuses FETCH, POST and ENV, which reach outside the program" $ do
    issues <- safetyOf source
    clausesOf issues ["uuid", "posts", "reads env"]
      `shouldBe` [("posts", ["PURE"]), ("reads env", ["PURE"]), ("uuid", ["PURE"])]
    [ i.safDetail | i <- Map.findWithDefault [] "reads env" issues ] `shouldBe` ["ENV reads the environment"]

  it "refuses a read of the clock, whose answer differs from one day to the next" $ do
    issues <- safetyOf source
    clausesOf issues ["the moment"] `shouldBe` [("the moment", ["DETERMINISTIC"])]

  it "refuses SQRT, which is not a number outside its domain, and locals that depend on each other in a circle" $ do
    issues <- safetyOf source
    clausesOf issues ["root", "cycle"] `shouldBe` [("cycle", ["L12"]), ("root", ["L5"])]

  it "refuses EQUALS between functions, which raises, and not between numbers" $ do
    issues <- safetyOf source
    clausesOf issues ["same function", "same number"] `shouldBe` [("same function", ["L7"])]

  it "refuses a date built from inputs, which can raise, and not one built from literals" $ do
    issues <- safetyOf source
    clausesOf issues ["a date of inputs", "a date of literals"] `shouldBe` [("a date of inputs", ["L6"])]
    clausesOf issues ["a moment in a zone given", "a moment in Paris"] `shouldBe` [("a moment in a zone given", ["L6"])]

  it "refuses a REFUSE wherever it sits, and names it in each caller's reason" $ do
    issues <- safetyOf source
    clausesOf issues ["may refuse", "calls it"]
      `shouldBe` [("calls it", ["REFUSE"]), ("may refuse", ["REFUSE"])]
    [ i.safDetail | i <- Map.findWithDefault [] "calls it" issues ]
      `shouldBe` ["calls `may refuse`, which can refuse \8212 not modelled"]

  it "certifies a recursion down a list, and refuses one it cannot show terminates, and a mutual one" $ do
    issues <- safetyOf source
    fmap (map (.safClause)) (Map.lookup "total" issues) `shouldBe` Nothing
    clausesOf issues ["count down", "is even", "is odd"]
      `shouldBe` [("count down", ["TERMINATES"]), ("is even", ["TERMINATES"]), ("is odd", ["TERMINATES"])]

  -- Forward references are legal L4, and a fold in source order would certify
  -- a caller defined before its uncertified callee.
  it "refuses a caller defined before its refused callee, which it inherits from" $ do
    issues <- safetyOf source
    clausesOf issues ["caller", "callee"] `shouldBe` [("callee", ["L3"]), ("caller", ["TOTAL"])]

-- | The module under test.
source :: Text
source = Text.unlines
  [ "ASSUME x IS A NUMBER"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "double n MEANS n PLUS n"
  , ""
  , "GIVETH A NUMBER"
  , "`reads x` MEANS x PLUS 1"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`by n` n MEANS 10 DIVIDED BY n"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`by two` n MEANS n DIVIDED BY 2"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`rest` n MEANS n MODULO 2"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`guarded` n MEANS IF n EQUALS 0 THEN 0 ELSE 10 DIVIDED BY n"
  , ""
  , "GIVEN b IS A BOOLEAN"
  , "GIVETH A NUMBER"
  , "`may refuse` b MEANS IF b THEN 1 ELSE REFUSE \"not modelled\""
  , ""
  , "GIVEN b IS A BOOLEAN"
  , "GIVETH A NUMBER"
  , "`calls it` b MEANS `may refuse` b"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`count down` n MEANS IF n EQUALS 0 THEN 0 ELSE `count down` (n MINUS 1)"
  , ""
  , "GIVEN xs IS A LIST OF NUMBER"
  , "GIVETH A NUMBER"
  , "total xs MEANS"
  , "  CONSIDER xs"
  , "  WHEN EMPTY THEN 0"
  , "  WHEN y FOLLOWED BY ys THEN y PLUS total ys"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A BOOLEAN"
  , "`is even` n MEANS IF n EQUALS 0 THEN TRUE ELSE `is odd` (n MINUS 1)"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A BOOLEAN"
  , "`is odd` n MEANS IF n EQUALS 0 THEN FALSE ELSE `is even` (n MINUS 1)"
  , ""
  , "DECIDE uuid IS FETCH \"https://www.uuidtools.com/api/generate/v4\""
  , ""
  , "GIVETH A MAYBE STRING"
  , "`reads env` MEANS ENV \"API_KEY\""
  , ""
  , "GIVETH A STRING"
  , "`posts` MEANS POST \"https://example.com\" \"{}\" \"{}\""
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`root` n MEANS SQRT n"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A STRING"
  , "`shows a number` n MEANS n AS STRING"
  , ""
  , "ASSUME f IS A FUNCTION FROM NUMBER TO NUMBER"
  , ""
  , "GIVETH A BOOLEAN"
  , "`same function` MEANS f EQUALS f"
  , ""
  , "GIVETH A BOOLEAN"
  , "`same number` MEANS x EQUALS x"
  , ""
  , "GIVEN d IS A NUMBER"
  , "GIVETH A DATE"
  , "`a date of inputs` d MEANS DATE_FROM_DMY d 1 2025"
  , ""
  , "GIVETH A DATE"
  , "`a date of literals` MEANS DATE_FROM_DMY 1 1 2025"
  , ""
  , "GIVEN `the text` IS A STRING"
  , "      `the zone` IS A STRING"
  , "GIVETH A MAYBE DATETIME"
  , "`a moment in a zone given` MEANS DATETIME_FROM_TEXT `the text` `the zone`"
  , ""
  , "GIVEN `the text` IS A STRING"
  , "GIVETH A MAYBE DATETIME"
  , "`a moment in Paris` MEANS DATETIME_FROM_TEXT `the text` \"Europe/Paris\""
  , ""
  , "GIVETH A NUMBER"
  , "`cycle` MEANS a"
  , "  WHERE"
  , "    a MEANS b"
  , "    b MEANS a"
  , ""
  , "GIVETH A DATETIME"
  , "`the moment` MEANS NOW"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`caller` n MEANS `callee` n"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`callee` n MEANS 10 DIVIDED BY n"
  , ""
  , "DECLARE Colour IS ONE OF red, green, blue"
  , ""
  , "GIVEN c IS A Colour"
  , "GIVETH A NUMBER"
  , "`partial` c MEANS"
  , "  CONSIDER c"
  , "  WHEN red THEN 1"
  , "  WHEN green THEN 2"
  , ""
  , "GIVEN c IS A Colour"
  , "GIVETH A NUMBER"
  , "`complete` c MEANS"
  , "  CONSIDER c"
  , "  WHEN red THEN 1"
  , "  OTHERWISE 2"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "`by literal pattern` n MEANS"
  , "  CONSIDER n"
  , "  WHEN 1 THEN 10"
  , "  WHEN 2 THEN 20"
  ]

-- | What 'analyzeSafety' says about each definition of a module, by name, as
-- "L4.Prove.Engine" asks it: with the checker's own missing-pattern warnings.
safetyOf :: Text -> IO (Map.Map Text [SafetyIssue])
safetyOf src = case checkWithImports emptyVFS src of
  Left errs -> expectationFailure (Text.unpack (Text.unlines errs)) >> pure Map.empty
  Right r -> do
    let modul = r.tcdModule
        decides = foldTopLevelDecides (: []) modul
        input = MkSafetyInput
          { siMissingRanges =
              [ rg | e@(TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternMatchesMissing _ _)) _) <- r.tcdErrors
                   , Just rg <- [rangeOf e] ]
          , siClauseMatrixRanges =
              [ rg | e@(TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternClausesMissing {})) _) <- r.tcdErrors
                   , Just rg <- [rangeOf e] ]
          , siNonexhaustive = nonexhaustiveDecides decides
          , siEnumFields = Map.empty
          , siComponentTypes = Map.empty
          , siSubst = r.tcdSubstitution
          , siUri = r.tcdUri
          }
        names = Map.fromList
          [ (getUnique n, nameToText (getOriginal n)) | MkDecide _ _ (MkAppForm _ n _ _) _ <- decides ]
        byUnique = analyzeSafety input (buildCallGraph decides (_foldNodeType (: []) modul) []) decides
    pure (Map.fromList [ (nm, is) | (u, is) <- Map.toList byUnique, Just nm <- [Map.lookup u names] ])

-- | The distinct clauses refusing each of these definitions, sorted by name.
clausesOf :: Map.Map Text [SafetyIssue] -> [Text] -> [(Text, [Text])]
clausesOf issues ns =
  sort [ (n, sort (distinct [ i.safClause | i <- is ])) | n <- ns, Just is <- [Map.lookup n issues] ]
 where
  distinct = Map.keys . Map.fromList . map (\c -> (c, ()))
