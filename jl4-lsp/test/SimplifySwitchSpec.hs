{-# LANGUAGE LambdaCase, OverloadedRecordDot #-}
-- | The editor offers the "Simplified" switch only when it would change the
-- drawing: the server draws the rule both ways and says whether they differ.
module SimplifySwitchSpec (spec) where

import qualified Data.Text as T

import L4.Syntax (AppForm (..), Decide (..), Module (..), Section (..), TopDecl (..), getActual, rawName, rawNameToText)
import L4.Viz.VizExpr (RenderAsLadderInfo (..))
import LSP.L4.Actions (vizConfigOf)
import LSP.L4.Rules (TypeCheckResult (..))
import qualified LSP.L4.Viz.Ladder as Ladder

import CheckSource (checkSource)

import Test.Hspec

spec :: Spec
spec = describe "the Simplified switch" $ do
  let source = T.unlines
        [ "GIVEN p IS A BOOLEAN, q IS A BOOLEAN, r IS A BOOLEAN"
        , "DECIDE `implies under and` IF (p IMPLIES q) AND r"
        , ""
        , "GIVEN p IS A BOOLEAN, q IS A BOOLEAN"
        , "DECIDE `not over and` IF NOT (p AND q)"
        , ""
        , "GIVEN p IS A BOOLEAN, q IS A BOOLEAN, r IS A BOOLEAN"
        , "DECIDE `and over or` IF p AND (q OR r)"
        , ""
        , "GIVEN a1 IS A BOOLEAN, b1 IS A BOOLEAN, a2 IS A BOOLEAN, b2 IS A BOOLEAN"
        , "      a3 IS A BOOLEAN, b3 IS A BOOLEAN, a4 IS A BOOLEAN, b4 IS A BOOLEAN"
        , "      a5 IS A BOOLEAN, b5 IS A BOOLEAN, a6 IS A BOOLEAN, b6 IS A BOOLEAN"
        , "      a7 IS A BOOLEAN, b7 IS A BOOLEAN, a8 IS A BOOLEAN, b8 IS A BOOLEAN"
        , "DECIDE `wide` IF    (a1 AND b1) OR (a2 AND b2) OR (a3 AND b3) OR (a4 AND b4)"
        , "                 OR (a5 AND b5) OR (a6 AND b6) OR (a7 AND b7) OR (a8 AND b8)"
        ]
      simplifies simplified name = do
        (ver, tc) <- checkSource "simplify-switch" source
        let MkModule _ _ section = tc.module'
            decides (MkSection _ _ _ ds) = concatMap top ds
            top = \case
              Decide _ d -> [d]
              Section _ s -> decides s
              _ -> []
            nameOf (MkDecide _ _ (MkAppForm _ n _ _) _) = rawNameToText (rawName (getActual n))
        case [d | d <- decides section, nameOf d == name] of
          [d] -> pure $ either (Left . Ladder.prettyPrintVizError) (Right . (.simplifies) . fst)
            (Ladder.doVisualizeTellingSimplifies d (vizConfigOf ver tc simplified))
          _ -> fail ("no rule " <> T.unpack name)

  it "is offered where simplifying changes the drawing" $ do
    -- an IMPLIES is one box until it is simplified
    simplifies False "implies under and" `shouldReturn` Right (Just True)
    simplifies False "not over and" `shouldReturn` Right (Just True)

  it "is not offered where the drawing stays the same" $ do
    simplifies False "and over or" `shouldReturn` Right (Just False)
    simplifies True "and over or" `shouldReturn` Right (Just False)

  it "is offered from the simplified side too" $
    simplifies True "not over and" `shouldReturn` Right (Just True)

  -- simplified, an OR of eight ANDs is 256 clauses of eight boxes each
  it "is not offered where the simplified drawing would be too large to show" $ do
    simplifies False "wide" `shouldReturn` Right (Just False)
    simplifies True "wide" `shouldReturn` Left (Ladder.prettyPrintVizError (Ladder.SimplifiedTooLarge 300))
