{-# LANGUAGE OverloadedStrings #-}

-- | How a residual obligation's action is spelled in a JSON payload.
--
-- An obligation that has not been answered carries its action as rule source.
-- A pinned name or literal is written bare, a pinned expression in brackets,
-- and @EXACTLY@ only where the source wrote it, as @l4 run@ prints it
-- ('L4.Print.printActionPattern'). Contract rules cannot be deployed, so no
-- request reaches this path today; the test goes through the checker and
-- 'actionText' itself.
module ActionTextSpec (spec) where

import Test.Hspec

import Backend.Jl4 (actionText, typecheckModule)

import qualified Data.Map.Strict as Map
import Data.Text (Text)
import qualified Data.Text as Text
import L4.Syntax
import qualified LSP.L4.Rules as Rules

-- | The action of each top-level rule that is a single @MUST@ / @MAY@ / @SHANT@,
-- in the order written.
actionTexts :: Rules.TypeCheckResult -> [Text]
actionTexts tc =
  [ actionText pat
  | Decide _ (MkDecide _ _ _ (Regulative _ deonton)) <- decls
  , let MkAction _ _ pat _ = deonton.action
  ]
  where
    MkModule _ _ (MkSection _ _ _ _ decls) = tc.module'

source :: Text
source = Text.unlines
  [ "DECLARE Party IS ONE OF Buyer"
  , "DECLARE Action IS ONE OF"
  , "  payment HAS amount IS A NUMBER"
  , "  deliver HAS what IS A STRING"
  , "  `pay in full`"
  , ""
  , "GIVEN price IS A NUMBER"
  , "GIVETH A DEONTIC Party Action"
  , "`names an input` price MEANS"
  , "  PARTY Buyer MUST payment price WITHIN 10"
  , ""
  , "GIVEN price IS A NUMBER"
  , "GIVETH A DEONTIC Party Action"
  , "`brackets an expression` price MEANS"
  , "  PARTY Buyer MUST payment (price PLUS 50) WITHIN 10"
  , ""
  , "GIVEN price IS A NUMBER"
  , "GIVETH A DEONTIC Party Action"
  , "`writes EXACTLY` price MEANS"
  , "  PARTY Buyer MUST payment (EXACTLY price) WITHIN 10"
  , ""
  , "GIVETH A DEONTIC Party Action"
  , "`gives a value` MEANS"
  , "  PARTY Buyer MUST payment 5 WITHIN 10"
  , ""
  , "GIVETH A DEONTIC Party Action"
  , "`gives a string` MEANS"
  , "  PARTY Buyer MUST deliver \"goods\" WITHIN 10"
  , ""
  , "GIVETH A DEONTIC Party Action"
  , "`names an action` MEANS"
  , "  PARTY Buyer MUST `pay in full` WITHIN 10"
  , ""
  , "GIVEN `the chosen action` IS AN Action"
  , "GIVETH A DEONTIC Party Action"
  , "`names an input as the action` `the chosen action` MEANS"
  , "  PARTY Buyer MUST `the chosen action` WITHIN 10"
  ]

spec :: Spec
spec = describe "actionText" $ do
  it "spells a residual action as the command line does" $ do
    -- The module has an @EXACTLY@ in it, so the checker also gives its
    -- deprecation warning; what matters here is that it checks.
    (_diagnostics, mtc) <- typecheckModule "action-text.l4" source Map.empty
    case mtc of
      Nothing -> expectationFailure "the module did not type-check"
      Just tc -> do
        tc.success `shouldBe` True
        actionTexts tc `shouldBe`
          [ "payment price"
          , "payment (price PLUS 50)"
          , "payment (EXACTLY price)"
          , "payment 5"
          , "deliver \"goods\""
          , "pay in full"
          , "`the chosen action`"
          ]
