{-# LANGUAGE OverloadedRecordDot #-}
-- | A case that a CONSIDER has no branch for, where evaluation stops, is a box of its
-- own in the ladder, which is no question ("L4.Viz.MissingCases", legalese/l4-ide#1641).
--
-- Both ladders, the language server's and the browser's, are drawn with the cases that
-- the checker found, and without them, which is how @l4 coverage@ draws.
--
-- @JL4_MISSING_CASE_ROOTS="../jl4/examples ../doc"@ holds the sweep at the end to the
-- rules of those directories, and prints what it counted.
module MissingCaseLadderSpec (spec) where

import Control.Monad (unless, when)
import qualified Data.Aeson as Aeson
import Data.Foldable (for_)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import qualified Data.Text as T
import qualified Data.Text.IO as T
import System.Environment (lookupEnv)
import System.IO (hPutStrLn, stderr)

import Language.LSP.Protocol.Types (VersionedTextDocumentIdentifier (..), toNormalizedUri)

import L4.Annotation (HasSrcRange (..))
import L4.Export (ExportedFunction (..), getExportedFunctions)
import L4.Parser.SrcSpan (SrcRange (..))
import L4.Syntax (AppForm (..), Decide (..), Resolved, foldTopLevelDecides, getActual, getUnique, rawName, rawNameToText)
import L4.TypeCheck (CheckError (..), CheckErrorWithContext (..), CheckWarning (..))
import qualified L4.Viz.Ladder as Core
import L4.Viz.MissingCases (missingCasesFrom, noMissingCases)
import qualified L4.Viz.VizExpr as V
import LSP.L4.Rules (TypeCheckResult (..))
import qualified LSP.L4.Viz.Ladder as Ladder

import CheckSource (checkSource)
import CorpusSweep (checkAll, corpus)
import Test.Hspec

spec :: Spec
spec = describe "a case that a CONSIDER has no branch for" $ do
  (ver, tc) <- runIO (checkSource "missing-cases" =<< T.readFile "test/fixtures/missing-cases.l4")
  let found = missingCasesFrom tc.infos
      decides = foldTopLevelDecides (: []) tc.module'
      named name = [ d | d <- decides, nameOf d == name ]
      shapesWith cases tweak name =
        [ either Ladder.prettyPrintVizError (shape . (.funDecl) . fst)
            (Ladder.doVisualize d (tweak (Ladder.withMissingCases cases (Ladder.mkVizConfig ver tc.module' tc.substitution False))))
        | d <- named name ]
      shapes = shapesWith found id

  describe "is a box behind the tests that failed" $
    for_ drawnKinds \ (name, without, with) ->
      it (T.unpack name) $ do
        shapesWith noMissingCases id name `shouldBe` [without]
        shapes name `shouldBe` [with]

  describe "is not drawn, and the rule is as it was" $
    for_ undrawnKinds \ name ->
      it (T.unpack name) $ do
        shapes name `shouldSatisfy` (not . null)
        shapes name `shouldBe` shapesWith noMissingCases id name

  it "is drawn in a called rule that is drawn open" $
    shapesWith found Ladder.withCallExpansions "a call" `shouldBe`
      [ "{an enumeration OF k, t: (k = house OR (k = flat AND t) OR (NOT k = house AND NOT k = flat AND <L4 has no answer for this case: boat>))}" ]

  it "is marked with its own label as the reason, which does not read as a REFUSE" $
    for_ (named "an enumeration") \ d ->
      case Ladder.doVisualize d (Ladder.withMissingCases found (Ladder.mkVizConfig ver tc.module' tc.substitution False)) of
        Left e -> expectationFailure (T.unpack (Ladder.prettyPrintVizError e))
        Right (info, _) ->
          [ (n.label, r.reason) | r <- info.funDecl.refusals, V.UBoolVar _ n _ _ _ _ _ _ <- leavesIn info.funDecl.body, n.unique == r.unique ]
            `shouldBe` [("L4 has no answer for this case: boat", "L4 has no answer for this case: boat")]

  it "is drawn alike by the browser's ladder" $
    for_ [ name | (name, _, _) <- drawnKinds ] \ name ->
      either Core.prettyPrintVizError (shape . (.funDecl))
        (Core.visualizeByNameWithCases found (toNormalizedUri ver._uri) "" 0 tc.module' tc.substitution False (quoted name))
        `shouldBe` T.concat (shapes name)

  it "is not drawn unless the caller asks, by either" $ do
    (Ladder.mkVizConfig ver tc.module' tc.substitution False).missingCases `shouldBe` noMissingCases
    for_ [ (name, without) | (name, without, _) <- drawnKinds ] \ (name, without) ->
      either Core.prettyPrintVizError (shape . (.funDecl))
        (Core.visualizeByName (toNormalizedUri ver._uri) "" 0 tc.module' tc.substitution False (quoted name))
        `shouldBe` without

  it "changes no drawing of a rule that the checker finds complete, over the corpus" $ do
    roots <- lookupEnv "JL4_MISSING_CASE_ROOTS"
    files <- corpus (maybe ["../jl4/examples/ok", "../jl4/examples/legal"] words roots)
    checked <- checkAll files
    let counts = foldl' (Map.unionWith (+)) Map.empty [ Map.singleton c (1 :: Int) | (_, v, t) <- checked, (cs, _, _) <- swept v t, c <- cs ]
        faults = [ f <> ": " <> T.unpack name | (f, v, t) <- checked, (_, name, False) <- swept v t ]
    when (isJust roots) $
      for_ [ (f, name, cs) | (f, v, t) <- checked, (cs, name, _) <- swept v t, length cs > 1 ] \ (f, name, cs) ->
        hPutStrLn stderr ("MISSING-CASE " <> f <> "\t" <> T.unpack name <> "\t" <> show cs)
    when (isJust roots) $ hPutStrLn stderr ("MISSING-CASE-COUNTS " <> show (length checked) <> " files " <> show (Map.toList counts))
    unless (null faults) $ expectationFailure (unlines (take 10 faults))
    Map.findWithDefault 0 "drawn" counts `shouldSatisfy` (> 50)

-- | Of each rule that is drawn: what it counts as, its name, and whether the sweep finds
-- nothing wrong with it, which is that a rule without a finding of a missing case is
-- drawn byte for byte as it is without the cases.
swept :: VersionedTextDocumentIdentifier -> TypeCheckResult -> [([String], T.Text, Bool)]
swept ver tc =
  [ (["drawn"] <> kind <> [ k <> ", exported" | k <- kind, isExported d ], nameOf d, holdsMissing d || same)
  | d <- foldTopLevelDecides (: []) tc.module'
  , Right (off, _) <- [Ladder.doVisualize d plain]
  , let on = fst <$> Ladder.doVisualize d (Ladder.withMissingCases found plain)
        same = either (const False) ((== Aeson.encode off) . Aeson.encode) on
        kind = case on of
          Left _ -> ["now too large"]
          Right a
            | any (("L4 has no answer" `T.isPrefixOf`) . (.reason)) a.funDecl.refusals -> ["with a box"]
            | not same -> ["now one box"]
            | holdsMissing d -> ["with a finding, and as before"]
            | otherwise -> []
  ]
  where
    found = missingCasesFrom tc.infos
    plain = Ladder.mkVizConfig ver tc.module' tc.substitution False
    exported = [ uniqueOf e.exportDecide | e <- getExportedFunctions tc.module' ]
    isExported d = uniqueOf d `elem` exported
    uniqueOf (MkDecide _ _ (MkAppForm _ n _ _) _) = getUnique n
    places =
      [ r
      | e@(MkCheckErrorWithContext (CheckWarning w) _) <- tc.infos
      , isMissing w
      , Just r <- [rangeOf e] ]
    isMissing = \ case
      PatternMatchesMissing {} -> True
      PatternClausesMissing {} -> True
      _ -> False
    holdsMissing d = case rangeOf d of
      Nothing -> True
      Just r -> or [ p.start <= r.end && r.start <= p.end | p <- places ]

-- | The kinds that are drawn: the rule, its drawing without the missing cases, and with.
drawnKinds :: [(T.Text, T.Text, T.Text)]
drawnKinds =
  [ ( "an enumeration"
    , "(k = house OR (k = flat AND t))"
    , "(k = house OR (k = flat AND t) OR (NOT k = house AND NOT k = flat AND <L4 has no answer for this case: boat>))" )
  , ( "two cases"
    , "(k = house AND t)"
    , "((k = house AND t) OR (NOT k = house AND <L4 has no answer for this case: flat or boat>))" )
  , ( "many cases"
    , "(c = Red AND t)"
    , "((c = Red AND t) OR (NOT c = Red AND <L4 has no answer for this case: Green, Blue, Brown, Black, White and others>))" )
  , ( "more than the check lists"
    , "(d = d1 AND t)"
    , "((d = d1 AND t) OR (NOT d = d1 AND <L4 has no answer for this case: d2, d3, d4, d5, d6 and others>))" )
  , ( "a yes or no"
    , "(b = TRUE AND t)"
    , "((b = TRUE AND t) OR (NOT b = TRUE AND <L4 has no answer for this case: FALSE>))" )
  , ( "an optional value"
    , "(m = NOTHING AND t)"
    , "((m = NOTHING AND t) OR (NOT m = NOTHING AND <L4 has no answer for this case: JUST anything>))" )
  -- No test can be drawn for the part with a name, so nothing can say "and not that".
  , ( "a part with a name and FALSE"
    , "FALSE"
    , "CONSIDER m WHEN JUST x THEN FALSE" )
  , ( "a number"
    , "((n = 1 AND t) OR n = 2)"
    , "((n = 1 AND t) OR n = 2 OR (NOT n = 1 AND NOT n = 2 AND <L4 has no answer for any other case>))" )
  , ( "a piece of text"
    , "(s = \"x\" AND t)"
    , "((s = \"x\" AND t) OR (NOT s = \"x\" AND <L4 has no answer for any other case>))" )
  , ( "inside an AND"
    , "(t AND k = house)"
    , "(t AND (k = house OR (NOT k = house AND NOT k = flat AND <L4 has no answer for this case: boat>)))" )
  , ( "inside an OR"
    , "(t OR k = house)"
    , "(t OR (k = house OR (NOT k = house AND NOT k = flat AND <L4 has no answer for this case: boat>)))" )
  , ( "inside a NOT"
    , "NOT k = house"
    , "NOT (k = house OR (NOT k = house AND NOT k = flat AND <L4 has no answer for this case: boat>))" )
  , ( "inside a CONSIDER"
    , "((b = TRUE AND (k = house AND t)) OR (b = FALSE AND t))"
    , "((b = TRUE AND ((k = house AND t) OR (NOT k = house AND <L4 has no answer for this case: flat or boat>))) OR (b = FALSE AND t))" )
  , ( "inside an IF"
    , "((k = house AND t) OR NOT k = house)"
    , "(((k = house OR (NOT k = house AND NOT k = flat AND <L4 has no answer for this case: boat>)) AND t) OR NOT (k = house OR (NOT k = house AND NOT k = flat AND <L4 has no answer for this case: boat>)))" )
  ]

-- | The kinds that are not, or need not be: one box that takes its value apart, a
-- definition under WHERE, a call, a number read from the CONSIDER, each of which is one
-- box; what the checker does not report; a condition in front of FALSE, which is left out
-- with its row; rules written as clauses, whether they miss a case or not; and a CONSIDER
-- that misses nothing.
undrawnKinds :: [T.Text]
undrawnKinds =
  [ "a part with a name", "in a WHERE", "a call", "a number from it"
  , "left open on purpose", "a value the check cannot read", "a condition before FALSE"
  , "one input", "two inputs", "one name", "one clause", "a part named last"
  , "a full table by text", "a table by number", "every case" ]

-- | A drawing on one line: a refusal in angle brackets, a call drawn open in braces.
shape :: V.FunDecl -> T.Text
shape f = go f.body
  where
    refusing = [ r.unique | r <- f.refusals ]
    go = \ case
      V.And _ xs -> group " AND " xs
      V.Or _ xs -> group " OR " xs
      V.Not _ x -> "NOT " <> go x
      V.Implies _ p q _ -> "(" <> go p <> " IMPLIES " <> go q <> ")"
      V.UBoolVar _ n _ _ _ _ x _ -> box n x
      V.App _ n _ _ x -> box n x
      V.TrueE {} -> "TRUE"
      V.FalseE {} -> "FALSE"
      V.InertE _ t _ -> t
    group op xs = "(" <> T.intercalate op (map go xs) <> ")"
    box n x
      | n.unique `elem` refusing = "<" <> n.label <> ">"
      | otherwise = maybe text (\ e -> "{" <> text <> ": " <> go e <> "}") x
      where text = T.replace " EQUALS " " = " (T.unwords (T.words (T.filter (/= '`') n.label)))

leavesIn :: V.IRExpr -> [V.IRExpr]
leavesIn = \ case
  V.And _ xs -> concatMap leavesIn xs
  V.Or _ xs -> concatMap leavesIn xs
  V.Not _ x -> leavesIn x
  V.Implies _ p q _ -> leavesIn p <> leavesIn q
  e -> [e]

-- | The name as the browser asks for it.
quoted :: T.Text -> T.Text
quoted name = "`" <> name <> "`"

nameOf :: Decide Resolved -> T.Text
nameOf (MkDecide _ _ (MkAppForm _ n _ _) _) = rawNameToText (rawName (getActual n))
