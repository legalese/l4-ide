{-# LANGUAGE OverloadedRecordDot, OverloadedStrings, PatternSynonyms, TupleSections #-}
-- | How the ladder diagram reads a call of an operator back (legalese/l4-ide#1133), by the spelling of its callee as the editor's
-- diagram always has, and by the definition the checker resolved where the config asks for it ('Ladder.withReadBackByIdentity', which
-- @l4 coverage@ asks for). Each case is a decision that defines a local of an operator's name in a @WHERE@ and uses it.
-- (Decided by Claude 2026-12-20, pending Meng's review.)
module LadderReadBackSpec (spec) where

import Data.List (nub)
import qualified Data.Text as T
import qualified Data.Text.IO as T
import System.Directory (createDirectoryIfMissing, getTemporaryDirectory)
import System.FilePath (takeDirectory, (</>))

import Language.LSP.Protocol.Types (VersionedTextDocumentIdentifier (..), fromNormalizedUri, normalizedFilePathToUri)

import L4.EvaluateLazy (resolveEvalConfig)
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.Syntax (foldTopLevelDecides)
import L4.TracePolicy (lspDefaultPolicy)
import qualified L4.Viz.VizExpr as V
import qualified LSP.Core.Shake as Shake
import LSP.L4.Oneshot (oneshotL4ActionAndErrors)
import LSP.L4.Rules (TypeCheckResult (..), pattern TypeCheck)
import qualified LSP.L4.Viz.Ladder as Ladder

import Test.Hspec

checkSource :: FilePath -> T.Text -> IO (Maybe (VersionedTextDocumentIdentifier, TypeCheckResult))
checkSource path source = do
  createDirectoryIfMissing True (takeDirectory path)
  T.writeFile path source
  evalConfig <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
  (_, mRes) <- oneshotL4ActionAndErrors evalConfig path \nfp -> do
    let uri = normalizedFilePathToUri nfp
    _   <- Shake.addVirtualFileFromFS nfp
    mTc <- Shake.use TypeCheck uri
    pure $ fmap (VersionedTextDocumentIdentifier (fromNormalizedUri uri) 0,) mTc
  pure mRes

-- | The tree of connectives of the diagram of the decision named @ordered@, one word for each node: AND, OR, NOT and IMPLIES where
-- the diagram draws the connective as its structure, and "call" or "leaf" for a node that is not structure.
shape :: V.IRExpr -> T.Text
shape = \case
  V.And _ xs -> "AND(" <> T.intercalate "," (map shape xs) <> ")"
  V.Or _ xs -> "OR(" <> T.intercalate "," (map shape xs) <> ")"
  V.Not _ x -> "NOT(" <> shape x <> ")"
  V.Implies _ p q _ -> "IMPLIES(" <> shape p <> "," <> shape q <> ")"
  V.UBoolVar {} -> "leaf"
  V.App {} -> "call"
  V.TrueE {} -> "leaf"
  V.FalseE {} -> "leaf"
  V.InertE {} -> "leaf"

-- | The labels of the leaves of a diagram, in the order drawn.
labelsOf :: V.IRExpr -> [T.Text]
labelsOf = \case
  V.And _ xs -> concatMap labelsOf xs
  V.Or _ xs -> concatMap labelsOf xs
  V.Not _ x -> labelsOf x
  V.Implies _ p q _ -> labelsOf p <> labelsOf q
  V.UBoolVar _ name _ _ _ _ _ _ -> [name.label]
  V.App _ name _ _ _ -> [name.label]
  V.TrueE {} -> []
  V.FalseE {} -> []
  V.InertE {} -> []

-- | The diagram of @ordered@, drawn with the config as it is made and changed by @tweak@.
diagramOf :: String -> (Ladder.VizConfig -> Ladder.VizConfig) -> T.Text -> IO V.IRExpr
diagramOf stem tweak source = do
  tmp <- getTemporaryDirectory
  mRes <- checkSource (tmp </> "jl4-ladder-readback-spec" </> (stem <> ".l4")) source
  case mRes of
    Nothing -> fail "fixture did not type-check"
    Just (verId, tc) -> do
      let cfg = tweak (Ladder.mkVizConfig verId tc.module' tc.substitution False)
      case [ info.funDecl.body | d <- foldTopLevelDecides (\d -> [d]) tc.module', Right (info, _) <- [Ladder.doVisualize d cfg], info.funDecl.fnName.label == "ordered" ] of
        [body] -> pure body
        other -> fail ("expected one diagram of ordered, found " <> show (length other))

-- | The shape of the diagram of @ordered@.
shapeOf :: String -> (Ladder.VizConfig -> Ladder.VizConfig) -> T.Text -> IO T.Text
shapeOf stem tweak source = shape <$> diagramOf stem tweak source

-- | A decision over two numbers or two truth values, with a local of @name@ in its @WHERE@.
withLocal :: T.Text -> T.Text -> T.Text -> T.Text -> T.Text
withLocal name operand condition body = T.unlines
  [ "GIVEN x IS A " <> operand
  , "      y IS A " <> operand
  , "GIVETH A BOOLEAN"
  , "`ordered` x y MEANS"
  , "  " <> condition
  , "  WHERE"
  , "    GIVEN a IS A " <> operand
  , "          b IS A " <> operand
  , "    GIVETH A BOOLEAN"
  , "    `" <> name <> "` a b MEANS " <> body
  ]

-- | The same decision where nothing is defined locally.
withoutLocal :: T.Text -> T.Text -> T.Text
withoutLocal operand condition = T.unlines
  [ "GIVEN x IS A " <> operand
  , "      y IS A " <> operand
  , "GIVETH A BOOLEAN"
  , "`ordered` x y MEANS"
  , "  " <> condition
  ]

spec :: Spec
spec = describe "the ladder's read-back of an operator's call" $ do
  describe "a call of a local __AND__" $ do
    let source = withLocal "__AND__" "BOOLEAN" "x AND y" "a OR b"
    it "is drawn as the AND it is spelled as, by the config as it is made (the editor's diagram)" $
      shapeOf "and-default" id source `shouldReturn` "AND(leaf,leaf)"
    it "is drawn as a call where the config reads operators back by identity" $
      shapeOf "and-identity" Ladder.withReadBackByIdentity source `shouldReturn` "call"
  describe "a call of a local __NOT__" $ do
    let source = T.unlines
          [ "GIVEN x IS A BOOLEAN"
          , "GIVETH A BOOLEAN"
          , "`ordered` x MEANS"
          , "  NOT x"
          , "  WHERE"
          , "    GIVEN a IS A BOOLEAN"
          , "    GIVETH A BOOLEAN"
          , "    `__NOT__` a MEANS a"
          ]
    it "is drawn as the NOT it is spelled as, by the config as it is made" $
      shapeOf "not-default" id source `shouldReturn` "NOT(leaf)"
    it "is drawn as a call where the config reads operators back by identity" $
      shapeOf "not-identity" Ladder.withReadBackByIdentity source `shouldReturn` "call"
  describe "a call of a local __GEQ__ over numbers, in one conjunct of an AND" $ do
    let source = withLocal "__GEQ__" "NUMBER" "x AT LEAST y AND x LESS THAN 5" "a LESS THAN b"
    it "is drawn as a leaf either way, and the AND of the two conjuncts is structure either way" $ do
      shapeOf "geq-default" id source `shouldReturn` "AND(leaf,leaf)"
      shapeOf "geq-identity" Ladder.withReadBackByIdentity source `shouldReturn` "AND(leaf,leaf)"
  describe "a decision whose operators are all the built-ins" $ do
    let source = withoutLocal "BOOLEAN" "(x AND y) OR (NOT x) OR (x IMPLIES y)"
    it "is drawn the same whether the config reads operators back by identity or not" $ do
      byName <- shapeOf "built-in-default" id source
      byIdentity <- shapeOf "built-in-identity" Ladder.withReadBackByIdentity source
      byIdentity `shouldBe` byName
      byName `shouldBe` "OR(AND(leaf,leaf),NOT(leaf),OR(NOT(leaf),leaf))"
  describe "a BRANCH whose first two guards are the file's own order and its complement over two dates" $ do
    -- `GuardedRows.exclusive` recognises `LESS THAN` and `AT LEAST` of the same operands as complements by the built-in's nodes (`Lt`, `Geq`), so a pair
    -- that is a pair of calls of the file's overloads is recognised where the diagram reads by spelling and is not where it reads by identity: the
    -- second row then keeps the negation of the first guard. The leaves are the same either way (decided by Claude 2026-12-20, pending Meng's review).
    let source = T.unlines
          [ "GIVEN a IS A DATE", "      b IS A DATE", "GIVETH A BOOLEAN", "`__LT__` MEANS DATE_YEAR a LESS THAN DATE_YEAR b", ""
          , "GIVEN a IS A DATE", "      b IS A DATE", "GIVETH A BOOLEAN", "`__GEQ__` MEANS DATE_YEAR a AT LEAST DATE_YEAR b", ""
          , "GIVEN x IS A DATE", "      y IS A DATE", "GIVETH A BOOLEAN", "`ordered` x y MEANS"
          , "  BRANCH", "    IF x LESS THAN y THEN DATE_MONTH x EQUALS 1", "    IF x AT LEAST y THEN DATE_MONTH y EQUALS 6", "    OTHERWISE FALSE" ]
    it "is drawn with the same distinct leaves, in the order they first occur, whether the config reads operators back by identity or not" $ do
      byName <- nub . labelsOf <$> diagramOf "branch-by-name" id source
      byIdentity <- nub . labelsOf <$> diagramOf "branch-by-identity" Ladder.withReadBackByIdentity source
      byIdentity `shouldBe` byName
      byName `shouldBe` ["x LESS THAN y", "(DATE_MONTH OF x) EQUALS 1", "x AT LEAST y", "(DATE_MONTH OF y) EQUALS 6"]
    it "is drawn without the negated first guard where it is read by spelling, and with it where it is read by identity" $ do
      byName <- shapeOf "branch-shape-by-name" id source
      byIdentity <- shapeOf "branch-shape-by-identity" Ladder.withReadBackByIdentity source
      (byName, byIdentity) `shouldBe` ("OR(AND(leaf,leaf),AND(leaf,leaf))", "OR(AND(leaf,leaf),AND(NOT(leaf),leaf,leaf))")
  describe "retargetVizConfig" $
    it "keeps the choice of how operators are read back" $ do
      tmp <- getTemporaryDirectory
      mRes <- checkSource (tmp </> "jl4-ladder-readback-spec" </> "retarget.l4") (withoutLocal "BOOLEAN" "x AND y")
      case mRes of
        Nothing -> fail "fixture did not type-check"
        Just (verId, tc) -> do
          let cfg = Ladder.withReadBackByIdentity (Ladder.mkVizConfig verId tc.module' tc.substitution False)
              again = Ladder.retargetVizConfig verId tc.module' tc.substitution cfg
          again.readBackByIdentity `shouldBe` True
          (Ladder.mkVizConfig verId tc.module' tc.substitution False).readBackByIdentity `shouldBe` False
