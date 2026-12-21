{-# LANGUAGE LambdaCase, OverloadedRecordDot, PatternSynonyms, TupleSections #-}
-- | A BOOLEAN CONSIDER, IF … ELSE and BRANCH drawn as lanes, the first that
-- matches taken: the same in the editor's ladder and the core one, planned as
-- one question per CONSIDER, with a route to the answer; the Interview, which
-- follows the route, alike in the editor and the browser; and the lenses that
-- open them.
module ConsiderLadderSpec (spec) where

import Control.Monad (forM, unless)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Foldable (for_)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, isJust, isNothing)
import qualified Data.Text as T
import qualified Data.Text.Encoding as T
import qualified Data.Text.IO as T
import qualified Data.Vector as Vector
import System.Directory (createDirectoryIfMissing, getTemporaryDirectory)
import System.FilePath (takeDirectory, (</>))

import Language.LSP.Protocol.Types
  ( CodeLens (..)
  , Command (..)
  , VersionedTextDocumentIdentifier (..)
  , fromNormalizedUri
  , normalizedFilePathToUri
  , toNormalizedUri
  )

import L4.API (l4CodeLenses, l4VisualizeByName)
import L4.Decision.EditorQueryPlan (l4Ask, l4QueryPlan)
import qualified L4.Decision.QueryPlan as QP
import L4.EvaluateLazy (resolveEvalConfig)
import L4.EvaluateLazy.GraphVizOptions (defaultGraphVizOptions)
import L4.Parser.SrcSpan (SrcPos (..))
import L4.Syntax (AppForm (..), Decide (..), Module (..), Resolved, Section (..), TopDecl (..), getActual, rawName, rawNameToText)
import L4.TracePolicy (lspDefaultPolicy)
import qualified L4.Viz.Ladder as Core
import L4.Viz.Lanes (missingCasesFrom)
import qualified L4.Viz.VizExpr as V
import qualified LSP.Core.Shake as Shake
import LSP.L4.Actions (askedInputs, decideCodeLenses, deployableExports, vizConfigOf)
import LSP.L4.BlockingErrors (blockingErrorsIn, importClosure)
import LSP.L4.Oneshot (oneshotL4ActionAndDiagnostics)
import LSP.L4.Rules (ExportCheck (..), TypeCheckResult (..), pattern TypeCheck)
import qualified LSP.L4.Viz.Ladder as Ladder
import qualified LSP.L4.Viz.QueryPlan as VizQueryPlan

import CheckSource (checkSource, checkSourceEvaluated)

import Test.Hspec

spec :: Spec
spec = describe "a BOOLEAN CONSIDER, IF or BRANCH drawn as lanes" $ do
  sample <- runIO (T.readFile sampleFile)

  describe "the ladder" $ do
    it "draws each WHEN and the OTHERWISE of a CONSIDER as a lane, alike in both ladders" $ do
      (ver, tc) <- checkSource "consider-sample" sample
      ide <- either (fail . T.unpack) pure (ideLadder ver tc sickLeave)
      core <- either (fail . T.unpack) pure (coreLadder ver tc sickLeave)
      considers ide.body `shouldBe` considers core.body
      considers ide.body `shouldBe`
        [ Shape "worker's `employment type`"
            [ Lane (Just "worker's `employment type` is `full-time employee`") (Guard "Pattern" "`full-time employee`") [] []
            , Lane (Just "worker's `employment type` is `part-time employee`") (Guard "Pattern" "`part-time employee`") [] []
            , Lane (Just "worker's `employment type` is contractor") (Guard "Pattern" "contractor") [] []
            , Lane (Just "worker's `employment type` is intern") (Guard "Otherwise" "OTHERWISE") [] ["intern"]
            ]
            []
        , Shape "worker's certificate"
            [ Lane (Just "worker's certificate is NOTHING") (Guard "Pattern" "NOTHING") [] []
            , Lane (Just "worker's certificate is JUST c") (Guard "Pattern" "JUST c") ["c"] []
            ]
            []
        ]

    it "names a lane's atom alike in both ladders, and alike in another document" $ do
      (ver, tc) <- checkSource "consider-sample" sample
      (ver', tc') <- checkSource "consider-sample-again" sample
      let ids l = either (const []) (laneAtomIds . (.body)) (l ver tc sickLeave)
      ids ideLadder `shouldSatisfy` (\ xs -> length xs == 6 && length (List.nub xs) == 6)
      ids coreLadder `shouldBe` ids ideLadder
      either (const []) (laneAtomIds . (.body)) (ideLadder ver' tc' sickLeave) `shouldBe` ids ideLadder

    it "gives each lane a unique of its own, which no input or other atom has" $ do
      (ver, tc) <- checkSource "consider-sample" sample
      for_ [sickLeave, "`is an employee`"] \ rule ->
        for_ [ideLadder ver tc rule, coreLadder ver tc rule] \ ladder -> do
          f <- either (fail . T.unpack) pure ladder
          let lanes = laneUniques f.body
              others = map (.unique) (atomsOf f.body <> f.params)
          lanes `shouldSatisfy` (not . null)
          List.nub lanes `shouldBe` lanes
          filter (`elem` others) lanes `shouldBe` []

    it "points a name a pattern binds at the scrutinee's input" $ do
      (ver, tc) <- checkSource "consider-sample" sample
      ide <- either (fail . T.unpack) pure (ideLadder ver tc sickLeave)
      -- `c's ...` is asked about as part of the worker's certificate
      [ a.label | a <- atomsOf ide.body, "c's" `T.isPrefixOf` a.label ]
        `shouldBe` ["c's `is signed by a registered doctor`", "c's `covers every day of the absence`"]

    it "draws IF … ELSE as a lane per condition and an ELSE lane" $ do
      (ver, tc) <- checkSource "consider-sample" sample
      for_ [ideLadder ver tc, coreLadder ver tc] \ ladder -> do
        f <- either (fail . T.unpack) pure (ladder "`the worker may be employed`")
        considers f.body `shouldBe`
          [ Shape "" [ Lane Nothing (Guard "Condition" "") [] [], Lane Nothing (Guard "Otherwise" "ELSE") [] [] ] [] ]

    it "draws BRANCH as a lane per IF and an OTHERWISE lane" $ do
      (ver, tc) <- checkSource "consider-sample" sample
      for_ [ideLadder ver tc, coreLadder ver tc] \ ladder -> do
        f <- either (fail . T.unpack) pure (ladder "`the claim is accepted`")
        considers f.body `shouldBe`
          [ Shape ""
              [ Lane Nothing (Guard "Condition" "") [] []
              , Lane Nothing (Guard "Condition" "") [] []
              , Lane Nothing (Guard "Otherwise" "OTHERWISE") [] []
              ]
              []
          ]

    it "lists the cases a CONSIDER leaves out, as the checker finds them" $ do
      (ver, tc) <- checkSource "consider-sample" sample
      for_ [ideLadder ver tc, coreLadder ver tc] \ ladder -> do
        f <- either (fail . T.unpack) pure (ladder "`is an employee`")
        [ s.missing | s <- considers f.body ] `shouldBe` [["intern"]]

    it "draws a CONSIDER whose result is not a BOOLEAN as one box" $ do
      (ver, tc) <- checkSource "consider-sample" sample
      for_ [ideLadder ver tc, coreLadder ver tc] \ ladder -> do
        f <- either (fail . T.unpack) pure (ladder "`is covered by the scheme`")
        considers f.body `shouldBe` []

    it "evaluates a call, and inlines a definition, inside a lane" $ do
      (ver, tc) <- checkSource "consider-call" callInLane
      d <- maybe (fail "no rule") pure (ruleNamed tc "rule")
      (info, st) <- either (fail . T.unpack . Ladder.prettyPrintVizError) pure (Ladder.doVisualize d (vizConfigOf ver tc False))
      let bodies = laneBodies info.funDecl.body
      -- l4/evalApp evaluates the call it is given by its node
      [ (n.label, maybe False (const True) (Ladder.lookupAppExprMaker st vid)) | V.App vid n _ _ _ <- bodies ]
        `shouldBe` [("`either holds` x y", True)]
      -- l4/inlineExprs draws the rule again with the definition's body in its place
      inlinable <- case [ n.unique | V.UBoolVar _ n _ True _ _ <- bodies ] of
        [u] -> pure u
        other -> fail ("inlinable: " <> show other)
      let inlined = Ladder.inlineExprs st d [inlinable]
      (info', _) <- either (fail . T.unpack . Ladder.prettyPrintVizError) pure (Ladder.doVisualize inlined (vizConfigOf ver tc False))
      [ n.label | V.UBoolVar _ n _ True _ _ <- laneBodies info'.funDecl.body ] `shouldBe` []
      [ map (.label) (atomsOf b) | b@(V.And {}) <- laneBodies info'.funDecl.body ] `shouldBe` [["x", "y"]]
      map (.scrutinee) (considers info'.funDecl.body) `shouldBe` ["c"]

    it "writes and reads a CONSIDER as JSON" $ do
      (ver, tc) <- checkSource "consider-sample" sample
      ide <- either (fail . T.unpack) pure (ideLadder ver tc sickLeave)
      Aeson.decode (Aeson.encode ide) `shouldBe` Just ide

    it "draws the clauses example and the environmental rules without error" $
      for_ ["../doc/reference/functions/decide-clauses-example.l4", "../jl4/examples/legal/ny-environmental-7.3.l4"] \ file -> do
        src <- T.readFile file
        (ver, tc) <- checkSource ("consider-" <> takeStem file) src
        let names = booleanRules tc
        names `shouldSatisfy` (not . null)
        for_ names \ n -> do
          (file, n, either id (const "drawn") (ideLadder ver tc n)) `shouldBe` (file, n, "drawn")
          (file, n, either id (const "drawn") (coreLadder ver tc n)) `shouldBe` (file, n, "drawn")

  describe "the query plan" $ do
    it "asks about the lanes of one CONSIDER together, and lists it as a choice" $ do
      (ver, tc) <- checkSource "consider-sample" sample
      plan <- askPlan ver tc sickLeave False Map.empty
      ide <- either (fail . T.unpack) pure (ideLadder ver tc sickLeave)
      let firstLanes = take 3 (laneAtomIds ide.body)
          asksWith = [ a | a <- plan.asks, any ((`elem` firstLanes) . (.atomId)) a.atoms ]
      [ (a.label, List.sort (map (.atomId) a.atoms)) | a <- asksWith ] `shouldBe` [("worker.employment type", List.sort firstLanes)]
      -- what a name a pattern binds reads is asked about with its scrutinee
      [ List.sort (map (.label) a.atoms) | a <- plan.asks, a.label == "worker.certificate" ] `shouldBe`
        [["c's `covers every day of the absence`", "c's `is signed by a registered doctor`", "worker's certificate is NOTHING"]]
      [ (c.label, [ l.label | l <- c.lanes ]) | c <- plan.choices ] `shouldBe`
        [ ("worker's employment type", ["full-time employee", "part-time employee", "contractor", "intern"])
        , ("worker's certificate", ["NOTHING", "JUST c"])
        ]
      [ [ l.atomId | l <- c.lanes ] | c <- plan.choices ] `shouldBe` [take 4 (laneAtomIds ide.body), drop 4 (laneAtomIds ide.body)]
      plan.route `shouldBe` Nothing

    it "answers a CONSIDER by its lane, the OTHERWISE included" $ do
      (ver, tc) <- checkSource "consider-sample" sample
      ide <- either (fail . T.unpack) pure (ideLadder ver tc sickLeave)
      let intern = laneAtomIds ide.body !! 3
          contractor = laneAtomIds ide.body !! 2
      plan <- askPlan ver tc sickLeave False (Map.fromList [(intern, True)])
      [ c.label | c <- plan.choices ] `shouldBe` ["worker's certificate"]
      planC <- askPlan ver tc sickLeave False (Map.fromList [(contractor, True)])
      planC.determined `shouldBe` Just False

    it "binds every occurrence of an atom drawn in more than one lane by its atomId" $ do
      (ver, tc) <- checkSource "consider-repeated" repeatedAtom
      ide <- either (fail . T.unpack) pure (ideLadder ver tc "ok")
      first <- askPlan ver tc "ok" True Map.empty
      helper <- case List.nub [ a.atomId | a <- first.stillNeeded, "helper" `T.isInfixOf` a.label ] of
        [h] -> pure h
        other -> fail ("helper atoms: " <> show other)
      -- the call is drawn in both lanes
      length [ () | a <- atomsOf ide.body, "helper" `T.isInfixOf` a.label ] `shouldBe` 2
      laneA <- case laneAtomIds ide.body of
        l : _ -> pure l
        [] -> fail "no lanes"
      plan <- askPlan ver tc "ok" True (Map.fromList [(laneA, True), (helper, True)])
      [ a.label | a <- plan.stillNeeded, a.atomId == helper ] `shouldBe` []
      fmap (\ r -> case r.next of QP.NextAtom a -> a.atomId /= helper; QP.NextChoice _ -> True) plan.route `shouldBe` Just True
      fmap (.atMost) plan.route `shouldBe` Just 1

    it "stops at a CONSIDER for a case it leaves out, as evaluation does" $ do
      (ver, tc) <- checkSource "consider-sample" sample
      ide <- either (fail . T.unpack) pure (ideLadder ver tc "`is an employee`")
      plan <- askPlan ver tc "`is an employee`" True (Map.fromList [ (i, False) | i <- laneAtomIds ide.body ])
      (plan.determined, plan.route, plan.choices) `shouldSatisfy` \ (d, r, cs) -> isNothing d && isNothing r && null cs
      fmap (.missing) plan.stopsAt `shouldBe` Just ["intern"]

    it "lists with a choice the cases its CONSIDER leaves out, and none when it covers every case" $ do
      (ver, tc) <- checkSource "consider-sample" sample
      partial <- askPlan ver tc "`is an employee`" False Map.empty
      [ (c.label, map (.label) c.lanes, c.missing) | c <- partial.choices ] `shouldBe`
        [("employment type", ["full-time employee", "part-time employee", "contractor"], ["intern"])]
      full <- askPlan ver tc sickLeave False Map.empty
      map (.missing) full.choices `shouldBe` [[], []]
      -- the browser's plan writes "missing" with every choice, without backticks
      let missingIn src rule =
            [ KeyMap.lookup "missing" c
            | Just (Aeson.Object o) <- [Aeson.decodeStrict (T.encodeUtf8 (l4QueryPlan src "file:///consider.l4" rule "{}")) :: Maybe Aeson.Value]
            , Just (Aeson.Array cs) <- [KeyMap.lookup "choices" o]
            , Aeson.Object c <- Vector.toList cs
            ]
          strings = Just . Aeson.toJSON :: [T.Text] -> Maybe Aeson.Value
      missingIn sample "`is an employee`" `shouldBe` [strings ["intern"]]
      missingIn sample sickLeave `shouldBe` [strings [], strings []]
      missingIn quotedCaseLeftOut "`is staff`" `shouldBe` [strings ["part-time employee"]]

    it "gives every atom of the browser's plan the atomId the browser's ladder draws it with" $ do
      let rule = "`may claim`"
          uri = "file:///call.l4"
          plan bindings =
            either fail pure (Aeson.eitherDecodeStrict (T.encodeUtf8 (l4QueryPlan withCall uri rule (bindingsJson bindings))))
              :: IO QP.QueryPlanResponse
      ladder <- either fail pure (Aeson.eitherDecodeStrict (T.encodeUtf8 (l4VisualizeByName withCall uri 1 rule False))) :: IO V.RenderAsLadderInfo
      let drawn = drawnAtoms ladder.funDecl.body
          drawnIds = List.sort (map snd drawn)
      call <- case [ i | ("call", i) <- drawn ] of
        [i] -> pure i
        other -> fail ("calls drawn: " <> show other)
      length [ () | ("leaf", _) <- drawn ] `shouldBe` 2
      first <- plan []
      List.sort (map (.atomId) first.stillNeeded) `shouldBe` drawnIds
      List.sort (map (.atomId) first.ranked) `shouldBe` drawnIds
      List.sort (Map.keys first.impactByAtomId) `shouldBe` drawnIds
      [ a.atomId | x <- first.asks, a <- x.atoms ] `shouldSatisfy` all (`elem` drawnIds)
      -- answering a box by the ladder's atomId binds it, the call as a whole too
      callFails <- plan [(call, False)]
      callFails.determined `shouldBe` Just False
      callHolds <- plan [(call, True)]
      List.sort (map (.atomId) callHolds.stillNeeded) `shouldBe` List.delete call drawnIds
      allHold <- plan [ (i, True) | i <- drawnIds ]
      allHold.determined `shouldBe` Just True

    for_ [sickLeave, "`the worker may be employed`", "`the claim is accepted`", "`is an employee`"] \ rule ->
      it ("routes every answer to a result, in no more questions than it says: " <> T.unpack rule) $ do
        (ver, tc) <- checkSource "consider-sample" sample
        first <- askPlan ver tc rule True Map.empty
        route <- maybe (fail "no route") pure first.route
        route.exact `shouldBe` True
        paths <- walk (askPlan ver tc rule True) Map.empty 0
        paths `shouldSatisfy` (not . null)
        maximum (map fst paths) `shouldSatisfy` (<= route.atMost)
        minimum (map fst paths) `shouldBe` route.atLeast

    it "asks in the browser as in the editor" $ do
      (_, tc, cfg, env) <- checkSourceEvaluated [] "consider-sample" sample
      let nextOf = \case
            Aeson.Object o -> KeyMap.lookup "next" o
            _ -> Nothing
      editor <- askedInputs cfg env (MkSrcPos 0 0) sickLeave mempty Map.empty tc
      browser <- l4Ask sample "file:///consider.l4" sickLeave "{}" "{}"
      next <- either (fail . T.unpack) (pure . nextOf) editor
      next `shouldSatisfy` isJust
      nextOf <$> Aeson.decodeStrict (T.encodeUtf8 browser) `shouldBe` Just next

    it "asks about the rule at the position, or the only one of its name once an edit has moved it" $ do
      (_, tc, cfg, env) <- checkSourceEvaluated [] "consider-sample" sample
      let asked pos rule = either id (const "asked") <$> askedInputs cfg env pos rule mempty Map.empty tc
      asked (MkSrcPos 25 1) sickLeave `shouldReturn` "asked"
      asked (MkSrcPos 2 1) sickLeave `shouldReturn` "asked"
      asked (MkSrcPos 2 1) "`no such rule`" >>= (`shouldSatisfy` ("No DECIDE" `T.isPrefixOf`))

  describe "the lenses above a DECIDE" $ do
    it "gives a rule that is not exported only the decision-graph lens" $ do
      lenses <- lensesIn "lens-not-exported" (T.unlines ["GIVEN a IS A BOOLEAN", "GIVETH A BOOLEAN", "DECIDE `small` IF a"])
      map fst3 lenses `shouldBe` ["Show decision graph"]

    it "gives an exported BOOLEAN rule the deploy preview, the decision graph and the Interview, in order" $ do
      lenses <- lensesIn "lens-exported" sample
      let atRule = take 3 lenses
      map fst3 atRule `shouldBe` ["Show deploy preview", "Show decision graph", "Interview"]
      map snd3 atRule `shouldBe` ["l4.showDeployPreview", "l4.visualize", "l4.askMe"]
      case map thd3 atRule of
        [[_, preview], [_, graphPos, _], [_, askPos, askName]] -> do
          preview `shouldBe` Aeson.String "is entitled to paid sick leave"
          askPos `shouldBe` graphPos
          askPos `shouldBe` Aeson.object ["line" Aeson..= (25 :: Int), "column" Aeson..= (1 :: Int)]
          askName `shouldBe` Aeson.String sickLeave
        args -> expectationFailure ("arguments: " <> show args)
      -- the rules that are not exported have the graph lens only
      drop 3 (map fst3 lenses) `shouldBe` replicate 4 "Show decision graph"

    -- It has no decision graph; the Interview works it out.
    it "gives an exported rule that does not return a BOOLEAN the deploy preview and the Interview" $ do
      lenses <- lensesIn "lens-number" (T.unlines ["@export Twice", "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "DECIDE twice IS n * 2"])
      map fst3 lenses `shouldBe` ["Show deploy preview", "Interview"]
      case map thd3 lenses of
        [_, [_, askPos, askName]] -> do
          askPos `shouldBe` Aeson.object ["line" Aeson..= (2 :: Int), "column" Aeson..= (1 :: Int)]
          askName `shouldBe` Aeson.String "twice"
        args -> expectationFailure ("arguments: " <> show args)

    it "gives a file with a type error neither the deploy preview nor the Interview" $ do
      lenses <- lensesIn "lens-type-error"
        (T.unlines ["@export Small", "GIVEN a IS A BOOLEAN", "GIVETH A BOOLEAN", "DECIDE `small` IF a", "", "DECIDE `broken` IS 1 + TRUE"])
      map fst3 lenses `shouldSatisfy` all (`notElem` ["Show deploy preview", "Interview"])

    -- The deploy leaves out an @export that reaches an ASSUME it cannot be
    -- given, so no preview of it is offered: not one that reaches the ASSUME
    -- through a rule of an imported file, which only the modules that the file
    -- imports tell the check about, and not one that reaches it through a rule
    -- of its own file. An @export that reads an ASSUME of its own file itself
    -- is published, and keeps its preview.
    it "gives an exported rule that reaches an ASSUME through another rule no deploy preview, as the deploy leaves it out" $ do
      lenses <- lensesInWith "lens-assume-reached"
        [ ( "lensassumelib.l4"
          , T.unlines
              [ "ASSUME rate IS A NUMBER"
              , ""
              , "GIVEN n IS A NUMBER"
              , "GIVETH A NUMBER"
              , "DECIDE scaled IS n * rate"
              ]
          )
        ]
        ( T.unlines
            [ "IMPORT lensassumelib"
            , ""
            , "ASSUME base IS A NUMBER"
            , ""
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "DECIDE shifted IS n + base"
            , ""
            , "@export Through an imported rule"
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "DECIDE `through import` IS scaled n"
            , ""
            , "@export Through a rule of its own file"
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "DECIDE `through own` IS shifted n"
            , ""
            , "@export Reading its own ASSUME"
            , "GIVEN n IS A NUMBER"
            , "GIVETH A NUMBER"
            , "DECIDE `reads own` IS n + base"
            ]
        )
      [ name | ("Show deploy preview", _, [_, Aeson.String name]) <- lenses ] `shouldBe` ["reads own"]

    it "gives the Interview in the browser to an exported BOOLEAN rule, after its decision-graph lens" $ do
      let titles src = case Aeson.decodeStrict (T.encodeUtf8 (l4CodeLenses src "file:///lens.l4" 1)) of
            Just (Aeson.Array xs) -> [ (t, args) | Aeson.Object o <- Vector.toList xs, Just (Aeson.Object c) <- [KeyMap.lookup "command" o], Just (Aeson.String t) <- [KeyMap.lookup "title" c], let args = KeyMap.lookup "arguments" c ]
            _ -> []
          sampleLenses = titles sample
      take 2 (map fst sampleLenses) `shouldBe` ["Show decision graph", "Interview"]
      case map snd (take 2 sampleLenses) of
        [Just (Aeson.Array g), Just (Aeson.Array a)] -> Vector.toList a `shouldBe` Vector.toList g <> [Aeson.String sickLeave]
        other -> expectationFailure ("arguments: " <> show other)
      map fst (titles (T.unlines ["GIVEN a IS A BOOLEAN", "GIVETH A BOOLEAN", "DECIDE `small` IF a"])) `shouldBe` ["Show decision graph"]
      map fst (titles (T.unlines ["@export Small", "GIVEN a IS A BOOLEAN", "GIVETH A BOOLEAN", "DECIDE `small` IF a", "", "DECIDE `broken` IS 1 + TRUE"]))
        `shouldSatisfy` notElem "Interview"

    it "gives the Interview in the browser, alone, to an exported rule that does not return a BOOLEAN" $ do
      let lenses src = case Aeson.decodeStrict (T.encodeUtf8 (l4CodeLenses src "file:///lens.l4" 1)) of
            Just (Aeson.Array xs) -> [ (t, args) | Aeson.Object o <- Vector.toList xs, Just (Aeson.Object c) <- [KeyMap.lookup "command" o], Just (Aeson.String t) <- [KeyMap.lookup "title" c], Just (Aeson.Array args) <- [KeyMap.lookup "arguments" c] ]
            _ -> []
      case lenses (T.unlines ["@export Twice", "GIVEN n IS A NUMBER", "GIVETH A NUMBER", "DECIDE twice IS n * 2"]) of
        [("Interview", args)] -> drop 1 (Vector.toList args) `shouldBe` [Aeson.String "twice", Aeson.Bool False, Aeson.String "twice"]
        other -> expectationFailure ("lenses: " <> show other)
      -- not exported: neither lens
      map fst (lenses (T.unlines ["GIVEN n IS A NUMBER", "GIVETH A NUMBER", "DECIDE twice IS n * 2"])) `shouldBe` []

-- ----------------------------------------------------------------------------
-- The sample
-- ----------------------------------------------------------------------------

-- | A CONSIDER with a call to a rule of the file in one lane, and a
-- definition the ladder can inline in another.
callInLane :: T.Text
callInLane = T.unlines
  [ "DECLARE Colour IS ONE OF Red, Green, Blue", ""
  , "GIVEN a IS A BOOLEAN", "      b IS A BOOLEAN", "GIVETH A BOOLEAN", "DECIDE `either holds` a b IF a OR b", ""
  , "GIVEN c IS A Colour", "      x IS A BOOLEAN", "      y IS A BOOLEAN", "GIVETH A BOOLEAN"
  , "DECIDE rule c x y IS", "  CONSIDER c", "    WHEN Red THEN `either holds` x y", "    WHEN Green THEN `both hold`", "    OTHERWISE FALSE"
  , "  WHERE", "    `both hold` MEANS x AND y" ]

-- | The same call in two lanes.
repeatedAtom :: T.Text
repeatedAtom = T.unlines
  [ "DECLARE Reason IS ONE OF Sickness, Holiday", ""
  , "DECLARE Event HAS", "  reason IS A Reason", "  flag IS A BOOLEAN", "  minor IS A BOOLEAN", ""
  , "GIVEN e IS AN Event", "GIVETH A BOOLEAN", "DECIDE `helper` e IF e's minor", ""
  , "GIVEN e IS AN Event", "GIVETH A BOOLEAN"
  , "DECIDE `ok` e IS", "  CONSIDER e's reason", "    WHEN Sickness THEN `helper` e AND e's flag", "    WHEN Holiday THEN `helper` e AND NOT e's flag" ]

-- | A rule that asks about two fields and a call whose argument is a
-- BOOLEAN, drawn as one box.
withCall :: T.Text
withCall = T.unlines
  [ "DECLARE Person HAS", "  `is resident` IS A BOOLEAN", "  `has a policy` IS A BOOLEAN", "  `is employed` IS A BOOLEAN", ""
  , "GIVEN covered IS A BOOLEAN", "GIVETH A BOOLEAN", "DECIDE `the person is insured` covered IF covered", ""
  , "GIVEN applicant IS A Person", "GIVETH A BOOLEAN"
  , "DECIDE `may claim` applicant IF", "      applicant's `is resident`"
  , "  AND `the person is insured` (applicant's `has a policy`)", "  AND applicant's `is employed`" ]

-- | A CONSIDER that leaves out a case whose name is quoted.
quotedCaseLeftOut :: T.Text
quotedCaseLeftOut = T.unlines
  [ "DECLARE `Employment type` IS ONE OF `full-time employee`, `part-time employee`", ""
  , "GIVEN `employment type` IS AN `Employment type`", "      `is on the payroll` IS A BOOLEAN", "GIVETH A BOOLEAN"
  , "DECIDE `is staff` IF", "  CONSIDER `employment type`", "    WHEN `full-time employee` THEN `is on the payroll`" ]

-- | Bindings as the browser sends them, keyed by atomId.
bindingsJson :: [(T.Text, Bool)] -> T.Text
bindingsJson bs = "{" <> T.intercalate "," [ "\"" <> k <> "\":" <> (if b then "true" else "false") | (k, b) <- bs ] <> "}"

-- | The atomId of every leaf and call a ladder asks about, and which it is:
-- the arguments drawn inside a call are not asked about.
drawnAtoms :: V.IRExpr -> [(T.Text, T.Text)]
drawnAtoms = \ case
  V.And _ xs -> concatMap drawnAtoms xs
  V.Or _ xs -> concatMap drawnAtoms xs
  V.Not _ x -> drawnAtoms x
  V.UBoolVar _ _ _ _ aid _ -> [("leaf", aid)]
  V.App _ _ _ aid _ -> [("call", aid)]
  V.Consider _ _ arms _ -> concat [ (case a.guard of V.ConditionGuard c -> drawnAtoms c; _ -> []) <> drawnAtoms a.body | a <- arms ]
  _ -> []

-- | What the lanes of every CONSIDER hold, outermost first.
laneBodies :: V.IRExpr -> [V.IRExpr]
laneBodies = \ case
  V.And _ xs -> concatMap laneBodies xs
  V.Or _ xs -> concatMap laneBodies xs
  V.Not _ x -> laneBodies x
  V.Consider _ _ arms _ -> concat [ a.body : laneBodies a.body | a <- arms ]
  _ -> []

sampleFile :: FilePath
sampleFile = "../jl4/examples/ok/consider-lanes.l4"

sickLeave :: T.Text
sickLeave = "`is entitled to paid sick leave`"

-- ----------------------------------------------------------------------------
-- Ladders
-- ----------------------------------------------------------------------------

-- | The editor's ladder of a rule, as the code lens draws it, missing cases
-- included.
ideLadder :: VersionedTextDocumentIdentifier -> TypeCheckResult -> T.Text -> Either T.Text V.FunDecl
ideLadder ver tc name = case ruleNamed tc name of
  Nothing -> Left ("no rule " <> name)
  Just d -> either (Left . Ladder.prettyPrintVizError) (Right . (.funDecl) . fst)
    (Ladder.doVisualize d (vizConfigOf ver tc False))

-- | The core ladder (the browser's), as 'L4.API.l4VisualizeByName' draws it.
coreLadder :: VersionedTextDocumentIdentifier -> TypeCheckResult -> T.Text -> Either T.Text V.FunDecl
coreLadder ver tc name =
  either (Left . Core.prettyPrintVizError) (Right . (.funDecl))
    (Core.visualizeByNameWithCases (missingCasesFrom tc.infos) (toNormalizedUri ver._uri) "" 0 tc.module' tc.substitution False name)

ruleNamed :: TypeCheckResult -> T.Text -> Maybe (Decide Resolved)
ruleNamed tc name = case [ d | d <- topDecides tc, nameOf d == name ] of
  [d] -> Just d
  _ -> Nothing

topDecides :: TypeCheckResult -> [Decide Resolved]
topDecides tc = go section
  where
    MkModule _ _ section = tc.module'
    go (MkSection _ _ _ decls) = concatMap top decls
    top = \ case
      Decide _ d -> [d]
      Section _ s -> go s
      _ -> []

nameOf :: Decide Resolved -> T.Text
nameOf (MkDecide _ _ (MkAppForm _ n _ _) _) =
  let t = rawNameToText (rawName (getActual n))
  in if T.any (== ' ') t then "`" <> t <> "`" else t

-- | The rules the editor draws (those that return a BOOLEAN).
booleanRules :: TypeCheckResult -> [T.Text]
booleanRules tc =
  [ nameOf d | d <- topDecides tc, Right _ <- [ideLadderOrRefused d] ]
  where
    ideLadderOrRefused d = case Ladder.doVisualize d (Ladder.mkVizConfig dummyVer tc.module' tc.substitution False) of
      Left Ladder.InvalidDecideMustHaveBoolRetType -> Left ()
      _ -> Right ()
    dummyVer = VersionedTextDocumentIdentifier (fromNormalizedUri (normalizedFilePathToUri "x.l4")) 0

takeStem :: FilePath -> String
takeStem = reverse . takeWhile (/= '/') . reverse

data Guard = Guard T.Text T.Text
  deriving stock (Eq, Show)

data Lane = Lane
  { label :: Maybe T.Text
  , guard :: Guard
  , binds :: [T.Text]
  , covers :: [T.Text]
  }
  deriving stock (Eq, Show)

data Shape = Shape
  { scrutinee :: T.Text
  , lanes :: [Lane]
  , missing :: [T.Text]
  }
  deriving stock (Eq, Show)

-- | Every CONSIDER of a ladder, outermost first, without its ids.
considers :: V.IRExpr -> [Shape]
considers = \ case
  V.And _ xs -> concatMap considers xs
  V.Or _ xs -> concatMap considers xs
  V.Not _ x -> considers x
  V.App _ _ xs _ _ -> concatMap considers xs
  V.Consider _ s arms m ->
    Shape s [ Lane (fmap (.label) a.name) (guardOf a.guard) a.binds a.covers | a <- arms ] m
      : concatMap (\ a -> condition a.guard <> considers a.body) arms
  _ -> []
  where
    guardOf = \ case
      V.PatternGuard p -> Guard "Pattern" p
      V.OtherwiseGuard k -> Guard "Otherwise" k
      V.ConditionGuard _ -> Guard "Condition" ""
    condition = \ case
      V.ConditionGuard c -> considers c
      _ -> []

-- | The atomIds of the lanes of every CONSIDER, in drawing order.
laneAtomIds :: V.IRExpr -> [T.Text]
laneAtomIds = \ case
  V.And _ xs -> concatMap laneAtomIds xs
  V.Or _ xs -> concatMap laneAtomIds xs
  V.Not _ x -> laneAtomIds x
  V.App _ _ xs _ _ -> concatMap laneAtomIds xs
  V.Consider _ _ arms _ -> concat [ maybe [] pure a.atomId <> laneAtomIds a.body | a <- arms ]
  _ -> []

-- | The uniques of the lanes of every CONSIDER.
laneUniques :: V.IRExpr -> [Int]
laneUniques = \ case
  V.And _ xs -> concatMap laneUniques xs
  V.Or _ xs -> concatMap laneUniques xs
  V.Not _ x -> laneUniques x
  V.App _ _ xs _ _ -> concatMap laneUniques xs
  V.Consider _ _ arms _ -> concat [ maybe [] (pure . (.unique)) a.name <> laneUniques a.body | a <- arms ]
  _ -> []

-- | The leaves of a ladder that ask about something.
atomsOf :: V.IRExpr -> [V.Name]
atomsOf = \ case
  V.And _ xs -> concatMap atomsOf xs
  V.Or _ xs -> concatMap atomsOf xs
  V.Not _ x -> atomsOf x
  V.UBoolVar _ n _ _ _ _ -> [n]
  V.App _ n xs _ _ -> n : concatMap atomsOf xs
  V.Consider _ _ arms _ -> concat [ (case a.guard of V.ConditionGuard c -> atomsOf c; _ -> []) <> atomsOf a.body | a <- arms ]
  _ -> []

-- ----------------------------------------------------------------------------
-- Query plans
-- ----------------------------------------------------------------------------

-- | The query plan for a rule as the editor draws it, with the route the
-- Interview follows when asked for.
askPlan :: VersionedTextDocumentIdentifier -> TypeCheckResult -> T.Text -> Bool -> Map.Map T.Text Bool -> IO QP.QueryPlanResponse
askPlan ver tc rule route bindings = do
  d <- maybe (fail ("no rule " <> T.unpack rule)) pure (ruleNamed tc rule)
  (info, st) <- either (fail . T.unpack . Ladder.prettyPrintVizError) pure (Ladder.doVisualize d (vizConfigOf ver tc False))
  -- as the editor reads it: through its JSON
  let plan = QP.queryPlanWith (QP.QueryPlanOptions route) info.funDecl.fnName.label
        (VizQueryPlan.buildParamsByUnique info) (VizQueryPlan.buildQueryPlanCache info st) (Map.toList bindings)
  case Aeson.fromJSON (Aeson.toJSON plan) of
    Aeson.Success r -> pure r
    Aeson.Error e -> fail e

-- | Follow the route from these answers through every answer to each
-- question it asks: the questions asked on each path to a result.
walk :: (Map.Map T.Text Bool -> IO QP.QueryPlanResponse) -> Map.Map T.Text Bool -> Int -> IO [(Int, Maybe Bool)]
walk plan bindings asked = do
  unless (asked <= 20) $ fail "the route goes on past 20 questions"
  r <- plan bindings
  case (r.determined, r.route) of
    (Just b, _) -> pure [(asked, Just b)]
    -- evaluation stops: a result too
    (Nothing, Nothing) | isJust r.stopsAt -> pure [(asked, Nothing)]
    (Nothing, Nothing) -> fail ("no result and no route after " <> show (Map.toList bindings))
    (Nothing, Just route) -> case route.next of
      QP.NextAtom a ->
        concat <$> forM [True, False] \ v -> walk plan (Map.insert a.atomId v bindings) (asked + 1)
      -- a lane, or a case the CONSIDER leaves out (every lane false)
      QP.NextChoice cid -> case [ c | c <- r.choices, c.choiceId == cid ] of
        [c] -> do
          let answers =
                [ Map.insert l.atomId True bindings | l <- c.lanes ]
                  <> [ foldr (\ l -> Map.insert l.atomId False) bindings c.lanes | not (null c.missing) ]
          concat <$> forM answers \ b -> walk plan b (asked + 1)
        _ -> fail ("the route names a choice not listed: " <> show cid)

-- ----------------------------------------------------------------------------
-- Lenses
-- ----------------------------------------------------------------------------

-- | The lenses above the DECIDEs of a source, as the editor gives them: the
-- title, the command, and its arguments.
lensesIn :: String -> T.Text -> IO [(T.Text, T.Text, [Aeson.Value])]
lensesIn stem = lensesInWith stem []

-- | 'lensesIn' for a source that imports other files, which are written beside
-- it first, under the file names given.
lensesInWith :: String -> [(FilePath, T.Text)] -> T.Text -> IO [(T.Text, T.Text, [Aeson.Value])]
lensesInWith stem others source = do
  tmp <- getTemporaryDirectory
  let path = tmp </> "jl4-lsp-consider-ladder-spec" </> (stem <> ".l4")
  createDirectoryIfMissing True (takeDirectory path)
  for_ others \ (name, text) -> T.writeFile (takeDirectory path </> name) text
  T.writeFile path source
  evalConfig <- resolveEvalConfig Nothing (lspDefaultPolicy defaultGraphVizOptions)
  (_, diags, (mTc, closure)) <- oneshotL4ActionAndDiagnostics evalConfig path \ nfp -> do
    let uri = normalizedFilePathToUri nfp
    _ <- Shake.addVirtualFileFromFS nfp
    mTc <- Shake.use TypeCheck uri
    closure <- importClosure uri
    _ <- Shake.use ExportCheck uri
    pure (fmap (VersionedTextDocumentIdentifier (fromNormalizedUri uri) 0,) mTc, closure)
  (ver, tc) <- maybe (fail ("fixture " <> stem <> " did not type-check")) pure mTc
  let blocked = not (null (blockingErrorsIn closure diags))
  pure
    [ (c._title, c._command, fromMaybe [] c._arguments)
    | CodeLens {_command = Just c} <- decideCodeLenses ver (deployableExports blocked tc) tc
    ]

fst3 :: (a, b, c) -> a
fst3 (a, _, _) = a

snd3 :: (a, b, c) -> b
snd3 (_, b, _) = b

thd3 :: (a, b, c) -> c
thd3 (_, _, c) = c
