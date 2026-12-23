{-# LANGUAGE OverloadedStrings #-}
module BulletParserSpec (spec) where

import Base
import qualified Base.Text as Text
import L4.Parser (execProgramParser)
import L4.Syntax
  ( AppForm (..)
  , Decide (..)
  , Expr (..)
  , Lit (..)
  , Module (..)
  , Name
  , Section (..)
  , TopDecl (..)
  , rawName
  , rawNameToText
  )
import Test.Hspec

rawNameText :: Name -> Text
rawNameText = rawNameToText . rawName

-- | Parse a source snippet and return the body of the DECIDE (or bare
-- @name args MEANS ...@ definition) whose head is named @target@.
decideExprNamed :: Text -> Text -> IO (Expr Name)
decideExprNamed target src = do
  let uri = toNormalizedUri (Uri "file:///bullet-parser-spec")
  case execProgramParser uri src of
    Left errs -> do
      expectationFailure $ "Parser failed: " <> show errs
      error "unreachable"
    Right (MkModule _ _ (MkSection _ _ _ _ decls), _) ->
      case [ body | Decide _ (MkDecide _ _ (MkAppForm _ nm _ _) body) <- decls, rawNameText nm == target ] of
        (body : _) -> pure body
        [] -> do
          expectationFailure $ "No DECIDE named " <> Text.unpack target <> " found among: " <> show decls
          error "unreachable"

-- | Assert that a source snippet fails to parse.
shouldFailToParse :: Text -> Expectation
shouldFailToParse src = do
  let uri = toNormalizedUri (Uri "file:///bullet-parser-spec-bad")
  case execProgramParser uri src of
    Left _ -> pure ()
    Right (m, _) -> expectationFailure $ "Expected a parse error, got: " <> show m

spec :: Spec
spec = describe "'•' bullet-list syntax" $ do
  describe "singleton lists" $ do
    it "parses a single-item plain bullet list" $ do
      expr <- decideExprNamed "xs" "DECIDE xs IS\n  \x2022 1"
      case expr of
        List _ [Lit _ (NumericLit _ _)] -> pure ()
        _ -> expectationFailure $ "Expected a 1-element List, got: " <> show expr

    it "parses a single bullet child in argument position" $ do
      expr <- decideExprNamed "solo" $ Text.unlines
        [ "IMPORT hierarchy"
        , ""
        , "DECIDE solo IS"
        , "  item \"Parent\""
        , "    \x2022 item \"OnlyChild\""
        ]
      -- The parser reads the items in a row, and the type checker reads them
      -- as the call (L4.TypeCheck.Phrase): `item`, its text, and the block.
      case expr of
        Phrase _ [App _ fn [], Lit _ (StringLit _ _), List _ [Phrase _ [App _ innerFn [], Lit _ (StringLit _ _)]]] -> do
          rawNameText fn `shouldBe` "item"
          rawNameText innerFn `shouldBe` "item"
        _ -> expectationFailure $ "Expected item txt [item OnlyChild], got: " <> show expr

  describe "multiple bullet-block arguments" $ do
    it "parses a bullet block alongside a preceding scalar argument" $ do
      -- `item "Parent" • child` — the bullet block is the SECOND of two
      -- juxtaposed arguments, not the sole one.
      expr <- decideExprNamed "withPreceding" $ Text.unlines
        [ "IMPORT hierarchy"
        , ""
        , "DECIDE withPreceding IS"
        , "  item \"Parent\""
        , "    \x2022 item \"a\""
        , "    \x2022 item \"b\""
        ]
      case expr of
        Phrase _ [App _ fn [], Lit _ (StringLit _ _), List _ [_, _]] -> rawNameText fn `shouldBe` "item"
        _ -> expectationFailure $ "Expected item txt [a, b], got: " <> show expr

    it "parses two sibling bullet blocks at different columns as two separate list arguments" $ do
      expr <- decideExprNamed "combined" $ Text.unlines
        [ "both xs ys MEANS LIST xs, ys"
        , ""
        , "DECIDE combined IS"
        , "  both"
        , "    \x2022 1"
        , "    \x2022 2"
        , "      \x2022 3"
        , "      \x2022 4"
        ]
      case expr of
        Phrase _ [App _ fn [], List _ [_, _], List _ [_, _]] -> rawNameText fn `shouldBe` "both"
        _ -> expectationFailure $ "Expected both [1,2] [3,4], got: " <> show expr

  describe "misalignment is rejected" $ do
    it "rejects a bullet marker glued to its body (no space)" $
      -- '\&' forces the hex escape to stop at U+2022 rather than greedily
      -- consuming the following digit as part of a longer codepoint.
      shouldFailToParse "DECIDE xs IS\n  \x2022\&1"

    it "rejects a dangling bullet marker with no same-line body" $
      shouldFailToParse "DECIDE xs IS\n  \x2022\n#EVAL xs"

    it "rejects a bullet block whose items drift to a new column mid-block" $
      shouldFailToParse "DECIDE xs IS\n  \x2022 1\n    \x2022 2"

  describe "a bare name at a vertical LIST's item column" $ do
    -- A phrase takes a bullet block that starts a later line when it starts
    -- in line with the phrase's first item or right of it, and right of the
    -- margin ('L4.Parser.phrase'). The margin of a vertical LIST's item is the
    -- column the items share, so a bullet block in that column is the next
    -- item of the LIST, and not the argument of the name before it.
    --
    -- Before the type checker read phrases (an earlier reading, which let a
    -- child bullet line up under its parent's head word), such a block was
    -- absorbed as the name's argument. That reading differs from this one only
    -- where the name has a definition that takes the block and one that takes
    -- nothing: then `LIST foo • 1 • 2` was `LIST (foo [1, 2])`, and is now
    -- `LIST foo, [1, 2]`, with no error.
    it "takes an aligned bullet block as the next LIST item, and not as the name's argument" $ do
      expr <- decideExprNamed "xs" $ Text.unlines
        [ "DECIDE xs IS"
        , "  LIST"
        , "    reverse"
        , "    \x2022 1"
        , "    \x2022 2"
        ]
      case expr of
        List _ [App _ fn [], List _ [_, _]] -> rawNameText fn `shouldBe` "reverse"
        _ -> expectationFailure $ "Expected LIST [reverse, [1,2]], got: " <> show expr

    it "parens around the bare name keep it a separate sibling LIST item" $ do
      expr <- decideExprNamed "xs" $ Text.unlines
        [ "DECIDE xs IS"
        , "  LIST"
        , "    (reverse)"
        , "    \x2022 1"
        , "    \x2022 2"
        ]
      case expr of
        List _ [App _ fn [], List _ [_, _]] -> rawNameText fn `shouldBe` "reverse"
        _ -> expectationFailure $ "Expected LIST [reverse, [1,2]], got: " <> show expr
