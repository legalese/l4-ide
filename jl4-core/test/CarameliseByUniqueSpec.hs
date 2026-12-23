{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}
-- | The read-back of an operator by the definition the checker resolved ('carameliseExprByUnique'), against the
-- read-back by the spelling of the callee ('carameliseExpr'), for each of the 15 names that the latter knows
-- (legalese/l4-ide#1133). Decided by Claude 2026-12-20, pending Meng's review.
--
-- Each case is a decision that uses the operator, once with no definition of that name beside it, where the call
-- is of the built-in and reads back as the built-in's node by either function, and once with a local definition of
-- that name in a @WHERE@, where the call is of that definition: read back by spelling it is the built-in's node
-- (the defect), and read back by identity it stays a call.
module CarameliseByUniqueSpec (spec) where

import Data.Maybe (mapMaybe)
import Data.Text (Text)
import qualified Data.Text as Text
import Optics (gplate, toListOf)
import Test.Hspec

import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.Desugar (carameliseExpr, carameliseExprByUnique)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Syntax
  ( AppForm (..), Decide (..), Expr (..), InertContext (..), Module, RawName (..), Resolved, foldTopLevelDecides, getOriginal, rawName )

-- | The operator whose built-in node this is: the 15 constructors that 'carameliseExpr' can produce from a call.
operatorOf :: Expr Resolved -> Maybe Text
operatorOf = \case
  Plus {} -> Just "__PLUS__"
  Minus {} -> Just "__MINUS__"
  Times {} -> Just "__TIMES__"
  DividedBy {} -> Just "__DIVIDE__"
  Modulo {} -> Just "__MODULO__"
  Lt {} -> Just "__LT__"
  Leq {} -> Just "__LEQ__"
  Gt {} -> Just "__GT__"
  Geq {} -> Just "__GEQ__"
  And {} -> Just "__AND__"
  Or {} -> Just "__OR__"
  Implies {} -> Just "__IMPLIES__"
  Cons {} -> Just "__CONS__"
  Equals {} -> Just "__EQUALS__"
  Not {} -> Just "__NOT__"
  _ -> Nothing

-- | The operators of every node of an expression and of every expression in it, in the order met.
nodesOf :: Expr Resolved -> [Text]
nodesOf e = mapMaybe operatorOf (universe e)
 where
  universe x = x : concatMap universe (toListOf (gplate @(Expr Resolved)) x)

-- | The context of every inert text in an expression, in the order met.
inertContexts :: Expr Resolved -> [InertContext]
inertContexts e = [ ctx | Inert _ _ ctx <- universe e ]
 where
  universe x = x : concatMap universe (toListOf (gplate @(Expr Resolved)) x)

-- | The body of the decision named @ordered@.
bodyOf :: Text -> IO (Expr Resolved)
bodyOf src = case checkWithImports (vfsFromList []) src of
  Left errs -> expectationFailure (show errs) >> fail "did not check"
  Right r -> do
    r.tcdSuccess `shouldBe` True
    case [ b | MkDecide _ _ (MkAppForm _ n _ _) b <- foldTopLevelDecides (: []) (r.tcdModule :: Module Resolved)
             , rawName (getOriginal n) == NormalName "ordered" ] of
      [b] -> pure b
      bs -> expectationFailure ("expected one decision named ordered, found " <> show (length bs)) >> fail "no decision"

-- | A decision on two numbers (or two truth values, or a list) and what its body is.
program :: [Text] -> [Text] -> Text
program inputs body = Text.unlines (inputs <> ["GIVETH A BOOLEAN", "`ordered` x y MEANS"] <> map ("  " <>) body)

numbers, booleans, withList :: [Text]
numbers = ["GIVEN x IS A NUMBER", "      y IS A NUMBER"]
booleans = ["GIVEN x IS A BOOLEAN", "      y IS A BOOLEAN"]
withList = ["GIVEN x IS A NUMBER", "      y IS A LIST OF NUMBER"]

-- | A local definition of a name in a @WHERE@, over two parameters of one type and a result of another.
local :: Text -> Text -> Text -> Text -> [Text]
local operand result name body =
  [ "WHERE", "  GIVEN a IS A " <> operand, "        b IS A " <> operand, "  GIVETH A " <> result, "  `" <> name <> "` a b MEANS " <> body ]

-- | (the name, the inputs, the body that uses it, the local definition of it)
cases :: [(Text, [Text], [Text], [Text])]
cases =
  [ ("__PLUS__", numbers, ["x PLUS 1 GREATER THAN y"], local "NUMBER" "NUMBER" "__PLUS__" "a TIMES 10")
  , ("__MINUS__", numbers, ["x MINUS 1 GREATER THAN y"], local "NUMBER" "NUMBER" "__MINUS__" "a TIMES 10")
  , ("__TIMES__", numbers, ["x TIMES 2 GREATER THAN y"], local "NUMBER" "NUMBER" "__TIMES__" "a PLUS b")
  , ("__DIVIDE__", numbers, ["x DIVIDED BY 2 GREATER THAN y"], local "NUMBER" "NUMBER" "__DIVIDE__" "a TIMES b")
  , ("__MODULO__", numbers, ["x MODULO 4 EQUALS y"], local "NUMBER" "NUMBER" "__MODULO__" "a TIMES b")
  , ("__LT__", numbers, ["x LESS THAN y"], local "NUMBER" "BOOLEAN" "__LT__" "a GREATER THAN b")
  , ("__LEQ__", numbers, ["x AT MOST y"], local "NUMBER" "BOOLEAN" "__LEQ__" "a GREATER THAN b")
  , ("__GT__", numbers, ["x GREATER THAN y"], local "NUMBER" "BOOLEAN" "__GT__" "a LESS THAN b")
  , ("__GEQ__", numbers, ["x AT LEAST y"], local "NUMBER" "BOOLEAN" "__GEQ__" "a LESS THAN b")
  , ("__EQUALS__", numbers, ["x EQUALS y"], local "NUMBER" "BOOLEAN" "__EQUALS__" "a AT MOST b")
  , ("__AND__", booleans, ["x AND y"], local "BOOLEAN" "BOOLEAN" "__AND__" "a OR b")
  , ("__OR__", booleans, ["x OR y"], local "BOOLEAN" "BOOLEAN" "__OR__" "a AND b")
  , ("__IMPLIES__", booleans, ["x IMPLIES y"], local "BOOLEAN" "BOOLEAN" "__IMPLIES__" "a OR b")
  , ("__NOT__", booleans, ["NOT x"], [ "WHERE", "  GIVEN a IS A BOOLEAN", "  GIVETH A BOOLEAN", "  `__NOT__` a MEANS a" ])
  , ("__CONS__", withList, ["(x FOLLOWED BY y) EQUALS y"], [])
  ]

-- | The same names, where the use is of a local definition: for @__CONS__@, whose built-in is over a list, a local
-- over two numbers, so that the use is at numbers.
localCases :: [(Text, [Text], [Text], [Text])]
localCases = [ if name == "__CONS__" then (name, numbers, ["(x FOLLOWED BY y) GREATER THAN 5"], local "NUMBER" "NUMBER" "__CONS__" "a PLUS b") else c | c@(name, _, _, _) <- cases ]

spec :: Spec
spec = describe "L4.Desugar.carameliseExprByUnique" $ do
  inertSpec
  describe "a call of the built-in, with no definition of the name beside it" $
    mapM_ builtinCase cases
  describe "a call of a definition of the name in a WHERE" $
    mapM_ localCase localCases
 where
  builtinCase (name, inputs, body, _) =
    it ("reads " <> Text.unpack name <> " back as the built-in's node, as the spelling does") $ do
      e <- bodyOf (program inputs body)
      name `elem` nodesOf (carameliseExprByUnique e) `shouldBe` True
      carameliseExprByUnique e `shouldBe` carameliseExpr e
  localCase (name, inputs, body, definition) =
    it ("keeps a call of a local " <> Text.unpack name <> " a call, where the spelling reads it as the built-in's node") $ do
      e <- bodyOf (program inputs (body <> definition))
      name `elem` nodesOf (carameliseExpr e) `shouldBe` True
      name `elem` nodesOf (carameliseExprByUnique e) `shouldBe` False

-- | A text that is a direct operand of an AND or an OR is an inert element, and the checker gives it the context of that operator ('setInertContext' in
-- "L4.TypeCheck": an OR's text is FALSE, an AND's TRUE, and a NOT, an IMPLIES and an IF condition inherit it), which the evaluator reads. The read-back by
-- spelling gives it the context that it works out from the tree it builds (an operand of an AND or an OR, and nothing else: none under a NOT, an IMPLIES or an IF condition, also inside a call's argument);
-- the read-back by identity keeps the checker's. Decided by Claude 2026-12-20, pending Meng's review.
inertSpec :: Spec
inertSpec = describe "the context of an inert text, read back" $ do
  let contexts source = do
        e <- bodyOf source
        pure (inertContexts (carameliseExpr e), inertContexts (carameliseExprByUnique e), inertContexts e)
      withHolds body = Text.unlines
        [ "GIVEN b IS A BOOLEAN", "GIVETH A BOOLEAN", "`holds` b MEANS b", ""
        , "GIVEN n IS A NUMBER", "      c IS A BOOLEAN", "GIVETH A BOOLEAN", "`ordered` n c MEANS" ] <> Text.unlines (map ("  " <>) body)
  it "is the same by spelling and by identity for a text that is a direct operand of an OR" $ do
    (byName, byIdentity, written) <- contexts (withHolds [ "c OR \"the default applies\"" ])
    (byName, byIdentity) `shouldBe` ([InertCtxOr], [InertCtxOr])
    written `shouldBe` [InertCtxOr]
  it "is kept by identity and recomputed by spelling for the NOT of a text under an OR" $ do
    (byName, byIdentity, written) <- contexts (withHolds [ "c OR NOT \"the default applies\"" ])
    written `shouldBe` [InertCtxOr]
    byIdentity `shouldBe` [InertCtxOr]
    byName `shouldBe` [InertCtxNone]
  it "is kept by identity and recomputed by spelling for the condition of an IF inside a comparison under an OR" $ do
    (byName, byIdentity, written) <- contexts (withHolds [ "n EQUALS (IF \"the default applies\" THEN 1 ELSE 2) OR c" ])
    written `shouldBe` [InertCtxOr]
    byIdentity `shouldBe` [InertCtxOr]
    byName `shouldBe` [InertCtxNone]
  it "is kept by identity and recomputed by spelling for the NOT of a text that is the argument of a call under an OR" $ do
    (byName, byIdentity, written) <- contexts (withHolds [ "c OR `holds` (NOT \"the default applies\")" ])
    written `shouldBe` [InertCtxOr]
    byIdentity `shouldBe` [InertCtxOr]
    byName `shouldBe` [InertCtxNone]
  it "is kept by identity under an AND and an IMPLIES as the checker gave it" $ do
    -- The NOT of the text is bracketed on its own: unbracketed, before IMPLIES it is the
    -- spelling check/not-label-needs-bracket refuses (SET-OPERATORS-SPEC §18.4.2); the tree is the same.
    (byNameAnd, byIdentityAnd, writtenAnd) <- contexts (withHolds [ "c AND `holds` (NOT \"the default applies\")" ])
    (writtenAnd, byIdentityAnd, byNameAnd) `shouldBe` ([InertCtxAnd], [InertCtxAnd], [InertCtxNone])
    (byNameImp, byIdentityImp, writtenImp) <- contexts (withHolds [ "c AND ((NOT \"the default applies\") IMPLIES c)" ])
    (writtenImp, byIdentityImp) `shouldBe` ([InertCtxAnd], [InertCtxAnd])
    byNameImp `shouldBe` [InertCtxNone]
