{-# LANGUAGE OverloadedRecordDot #-}
-- | The editor's ladder draws a call of another rule of the file open: the call
-- carries the rule's body, with the call's arguments in place, drawn in the
-- caller's ladder ('V.App' and 'V.UBoolVar' @expansion@). The service's ladder
-- does not. Both editor ladders (the language server's and the browser's) draw
-- the same calls alike, name each as written, and say where the rule starts.
module OpenCallsLadderSpec (spec) where

import Control.Exception (evaluate)
import qualified Data.Aeson as Aeson
import Data.Foldable (for_)
import qualified Data.List as List
import qualified Data.Text as T
import qualified Data.Text.IO as T
import System.Timeout (timeout)

import Language.LSP.Protocol.Types (VersionedTextDocumentIdentifier (..), toNormalizedUri)

import L4.Syntax (AppForm (..), Decide (..), Module (..), Resolved, Section (..), TopDecl (..), getActual, rawName, rawNameToText)
import qualified L4.Viz.Ladder as Core
import L4.Viz.Lanes (missingCasesFrom)
import qualified L4.Viz.VizExpr as V
import LSP.L4.Actions (vizConfigOf)
import LSP.L4.Rules (TypeCheckResult (..))
import qualified LSP.L4.Viz.Ladder as Ladder

import CheckSource (checkSource)

import Test.Hspec

spec :: Spec
spec = describe "a call of another rule of the file" $ do
  source <- runIO (T.readFile fixture)

  it "is drawn open in the editor, the call's arguments in the rule's place" $ do
    (ver, tc) <- checkSource "open-calls" source
    for_ (editorLadders ver tc) \ ladder -> do
      f <- either (fail . T.unpack) pure (ladder readingRoom)
      drawn f.body `shouldBe`
        [ Opened "reader `is in good standing`"
            [ Asked "reader's `has paid the annual fee`"
            , Asked "reader's `owes a late fine`"
            ]
        , Opened "`may borrow rare books` OF reader"
            [ Opened "`is a long-standing member` reader"
                [ Asked "(reader's `years of membership`) AT LEAST 5" ]
            , Asked "reader's `holds a guest pass`"
            ]
        , Asked "`the reading room is open`"
        ]

  it "is one box in the service's ladder, as it always was" $ do
    (ver, tc) <- checkSource "open-calls" source
    d <- maybe (fail "no rule") pure (ruleNamed tc readingRoom)
    (info, _) <- either (fail . T.unpack . Ladder.prettyPrintVizError) pure
      (Ladder.doVisualize d (Ladder.mkVizConfig ver tc.module' tc.substitution False))
    core <- either (fail . T.unpack . Core.prettyPrintVizError) pure
      (Core.visualizeByNameWithCases (missingCasesFrom tc.infos) (toNormalizedUri ver._uri) "" 0 tc.module' tc.substitution False readingRoom)
    for_ [info.funDecl, core.funDecl] \ f ->
      [ d' | d'@(Opened {}) <- drawn f.body ] `shouldBe` []

  it "is not drawn open inside itself" $ do
    (ver, tc) <- checkSource "open-calls" source
    for_ (editorLadders ver tc) \ ladder -> do
      own <- either (fail . T.unpack) pure (ladder "`is even`")
      [ d' | d'@(Opened {}) <- everything (drawn own.body) ] `shouldBe` []
      caller <- either (fail . T.unpack) pure (ladder "`is an even day`")
      [ (n, everything inner) | Opened n inner <- drawn caller.body ]
        `shouldBe` [("`is even` n", [Asked "n EQUALS 0", Asked "`is even` (n MINUS 1)"])]

  it "gives each box inside an opened call an atom of its own, alike in both editor ladders" $ do
    (ver, tc) <- checkSource "open-calls" source
    [ide, core] <- traverse (\ l -> either (fail . T.unpack) pure (l readingRoom)) (editorLadders ver tc)
    let ids = atomIds ide.body
    length ids `shouldBe` 8
    List.nub ids `shouldBe` ids
    atomIds core.body `shouldBe` ids

  it "says the line the rule starts on, and its head as written" $ do
    (ver, tc) <- checkSource "open-calls" source
    let given = case [ i | (i, l) <- zip [1 ..] (T.lines source), "GIVEN reader" `T.isPrefixOf` l ] of
          [i] -> Just i
          _ -> Nothing
    given `shouldSatisfy` (/= Nothing)
    for_ (editorLadders ver tc) \ ladder -> do
      f <- either (fail . T.unpack) pure (ladder readingRoom)
      f.fnLine `shouldBe` given
      f.fnHead `shouldBe` Just "`may enter the reading room` OF reader, `the reading room is open`"

  it "stops drawing calls open at the budget, however they nest" $ do
    -- each rule draws its argument twice: drawn out, 2^16 boxes
    let rule i = T.unlines
          [ "GIVEN x IS A BOOLEAN", "GIVETH A BOOLEAN"
          , "`twice " <> tshow i <> "` x MEANS x AND x", "" ]
        chain = foldr (\ i inner -> "`twice " <> tshow i <> "` (" <> inner <> ")") "p" [1 .. 16 :: Int]
        src = T.concat (map rule [1 .. 16 :: Int])
          <> T.unlines ["GIVEN p IS A BOOLEAN", "GIVETH A BOOLEAN", "`the top rule` MEANS " <> chain]
    (ver, tc) <- checkSource "open-calls-budget" src
    for_ (editorLadders ver tc) \ ladder -> do
      drawnInTime <- timeout 10_000_000 (evaluate (either (const Nothing) (Just . inCalls . (.body)) (ladder "`the top rule`")))
      case drawnInTime of
        Nothing -> expectationFailure "took more than 10 seconds"
        Just Nothing -> expectationFailure "not drawn"
        Just (Just n) -> n `shouldSatisfy` (\ k -> k > 0 && k <= Core.callExpansionBudget)

  it "writes and reads an opened call as JSON" $ do
    (ver, tc) <- checkSource "open-calls" source
    for_ (editorLadders ver tc) \ ladder -> do
      f <- either (fail . T.unpack) pure (ladder readingRoom)
      Aeson.decode (Aeson.encode f) `shouldBe` Just f

fixture :: FilePath
fixture = "../jl4/examples/ok/ladder-helper-calls.l4"

readingRoom :: T.Text
readingRoom = "`may enter the reading room`"

-- | What a ladder asks about, without its ids: a box, or a call drawn open and
-- what it opens to.
data Drawn = Asked T.Text | Opened T.Text [Drawn]
  deriving stock (Eq, Show)

drawn :: V.IRExpr -> [Drawn]
drawn = \ case
  V.And _ xs -> concatMap drawn xs
  V.Or _ xs -> concatMap drawn xs
  V.Not _ x -> drawn x
  V.UBoolVar _ n _ _ _ x -> [call n x]
  V.App _ n xs _ x -> call n x : concatMap drawn xs
  V.Consider _ _ arms _ -> concat [ (case a.guard of V.ConditionGuard c -> drawn c; _ -> []) <> drawn a.body | a <- arms ]
  _ -> []
  where
    call n = maybe (Asked n.label) (Opened n.label . drawn)

-- | How many nodes the calls drawn open add, the calls inside them included.
inCalls :: V.IRExpr -> Int
inCalls = go False
  where
    go inside e = fromEnum inside + sum (map (go inside) (kids e)) + maybe 0 (go True) (expansion e)
    expansion = \ case
      V.UBoolVar _ _ _ _ _ x -> x
      V.App _ _ _ _ x -> x
      _ -> Nothing
    kids = \ case
      V.And _ xs -> xs
      V.Or _ xs -> xs
      V.Not _ x -> [x]
      V.App _ _ xs _ _ -> xs
      V.Consider _ _ arms _ -> concat [ [c | V.ConditionGuard c <- [a.guard]] <> [a.body] | a <- arms ]
      _ -> []

tshow :: Show a => a -> T.Text
tshow = T.pack . show

-- | Every box and opened call, the ones inside opened calls included.
everything :: [Drawn] -> [Drawn]
everything = concatMap \ case
  d@(Opened _ inner) -> d : everything inner
  d -> [d]

-- | The atomId of every box a ladder asks about, inside opened calls too.
atomIds :: V.IRExpr -> [T.Text]
atomIds = \ case
  V.And _ xs -> concatMap atomIds xs
  V.Or _ xs -> concatMap atomIds xs
  V.Not _ x -> atomIds x
  V.UBoolVar _ _ _ _ aid x -> aid : maybe [] atomIds x
  V.App _ _ xs aid x -> aid : maybe [] atomIds x <> concatMap atomIds xs
  V.Consider _ _ arms _ -> concat [ (case a.guard of V.ConditionGuard c -> atomIds c; _ -> []) <> atomIds a.body | a <- arms ]
  _ -> []

-- | The language server's editor ladder (as the code lens draws it) and the
-- browser's ('Core.editorLadderByName').
editorLadders :: VersionedTextDocumentIdentifier -> TypeCheckResult -> [T.Text -> Either T.Text V.FunDecl]
editorLadders ver tc =
  [ \ name -> case ruleNamed tc name of
      Nothing -> Left ("no rule " <> name)
      Just d -> either (Left . Ladder.prettyPrintVizError) (Right . (.funDecl) . fst)
        (Ladder.doVisualize d (vizConfigOf ver tc False))
  , \ name -> either (Left . Core.prettyPrintVizError) (Right . (.funDecl) . fst)
      (Core.editorLadderByName (missingCasesFrom tc.infos) (toNormalizedUri ver._uri) "" 0 tc.module' tc.substitution False name)
  ]

ruleNamed :: TypeCheckResult -> T.Text -> Maybe (Decide Resolved)
ruleNamed tc name = case [ d | d <- topDecides, nameOf d == name ] of
  [d] -> Just d
  _ -> Nothing
  where
    MkModule _ _ section = tc.module'
    topDecides = go section
    go (MkSection _ _ _ decls) = concatMap top decls
    top = \ case
      Decide _ d -> [d]
      Section _ s -> go s
      _ -> []

nameOf :: Decide Resolved -> T.Text
nameOf (MkDecide _ _ (MkAppForm _ n _ _) _) =
  let t = rawNameToText (rawName (getActual n))
  in if T.any (== ' ') t then "`" <> t <> "`" else t
