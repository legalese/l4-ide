{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | The parts of @l4 explore --emit@ (REGULATIVE-LOWERING-SPEC.md §6.1,
-- WP3) that the dinner-race fixtures cannot reach, because no label of
-- theirs has the character or the name that triggers them. The emitted
-- files of the fixtures are pinned in @jl4/tests/LtsExplore.hs@.
--
--   1. the @.aut@ is one line per edge, in order, under a @des@ header of
--      the counts; a double quote in a label is written as a single quote,
--      since mCRL2's reader cannot escape one; a file in which that would
--      merge two labels, or turn one into @tau@, mCRL2's silent action, is
--      refused by name, not written;
--   2. an identifier is ASCII letters, digits and underscores, starting with
--      a letter, whatever the name it came from;
--   3. a fair act that is a self-loop in some states and moves in others is
--      fair on its moving edges only: @WF_vars(A /\ s' # s)@ in TLA+, and in
--      NuSMV its self-loops record another value, so that pausing on it
--      never counts as taking it, and its JUSTICE is enabled only where it
--      moves. No dinner fixture has such an act; @switch@ below does, twice;
--   4. every format says which states are in breach and whom the breach
--      names (legalese/l4-ide#1085). No dinner fixture reaches a breach;
--      @late@ below does.
module LtsEmitSpec (spec) where

import Data.Containers.ListUtils (nubOrd)
import Data.Foldable (for_)
import Data.List (sort)
import Data.Maybe (isJust)
import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import L4.API.VirtualFS (vfsFromList, checkWithImports)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.EvaluateLazy (resolveEvalConfig)
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Lts.Explore
import L4.Lts.Explore.Emit (EmitInput (..), emitFiles)
import L4.Lts.Explore.Emit.Aut (emitAut)
import L4.Lts.Explore.Emit.Model (EmAction (..), Fairness (..), Model (..), Predicate (..), buildModel, identifier)
import L4.Lts.Explore.Emit.Smv (emitSmv)
import L4.Lts.Explore.Emit.Tla (TlaFiles (..), emitTla)
import L4.Lts.WhatIf (Rig (..))
import L4.TracePolicy (apiDefaultPolicy)

edge :: Int -> Text.Text -> Int -> Transition
edge i l j = MkTransition {tnFrom = i, tnLabel = l, tnTo = j, tnKind = EdgeAct}

-- | @flip@ records the light on, @flop@ off: each is a self-loop where the
-- light is already as it would leave it, and moves elsewhere.
switchSrc :: Text.Text
switchSrc = Text.unlines
  [ "DECLARE Who IS ONE OF W"
  , "DECLARE Move IS ONE OF flip, flop"
  , ""
  , "GIVEN light IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`ready` MEANS TRUE"
  , ""
  , "GIVETH A DEONTIC Who Move"
  , "`switch` MEANS"
  , "    PARTY W"
  , "    MAY   act PROVIDED `ready` (RECALL W's `light`)"
  , "    WITHIN 0 OF 10"
  , "    HENCE CONSIDER act"
  , "          WHEN flip THEN RECORD `light` IS TRUE  HENCE `switch`"
  , "          WHEN flop THEN RECORD `light` IS FALSE HENCE `switch`"
  ]

switchModel :: IO Model
switchModel = do
  cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0))) apiDefaultPolicy
  r <- either (fail . ("typecheck failed: " <>) . show) pure (checkWithImports (vfsFromList []) switchSrc)
  let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}
  start <- either (fail . Text.unpack) pure (startNamed r.tcdEntityInfo r.tcdModule "switch" 0)
  g <- explore defaultExploreOptions {eoUntil = Just 10} (readSitesOf r.tcdModule []) rig start
         >>= either (fail . Text.unpack) pure
  pure (buildModel MkEmitInput
    { eiBase = "switch", eiSource = "switch.l4", eiGraph = g
    , eiProperties = [], eiLabels = mempty, eiFair = ["W"] })

-- | A letter with no deadline, then an answer due by day 30 whenever the
-- letter arrived: some positions are in breach, and the Body is who is blamed.
lateSrc :: Text.Text
lateSrc = Text.unlines
  [ "DECLARE Party IS ONE OF Post, Body"
  , "DECLARE Act IS ONE OF deliver, answer"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`late` MEANS"
  , "  PARTY Post DO deliver"
  , "    HENCE PARTY Body MUST answer WITHIN 30 OF 0 LEST BREACH BY Body"
  ]

-- | The buyer's breach leaves the seller still owing, so the breached position
-- has a move of its own, and a depth bound of 1 keeps it from being taken.
cutSrc :: Text.Text
cutSrc = Text.unlines
  [ "DECLARE Party IS ONE OF Buyer, Seller"
  , "DECLARE Act IS ONE OF pay, deliver"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`cut` MEANS"
  , "      (PARTY Buyer MUST pay WITHIN 2)"
  , "  RAND (PARTY Seller MUST deliver WITHIN 5)"
  ]

-- | Two parties whose names spell the same identifier.
alikeSrc :: Text.Text
alikeSrc = Text.unlines
  [ "DECLARE Party IS ONE OF `A-B`, `A B`"
  , "DECLARE Act IS ONE OF pay, deliver"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`alike` MEANS"
  , "      (PARTY `A-B` MUST pay WITHIN 2)"
  , "  RAND (PARTY `A B` MUST deliver WITHIN 5)"
  ]

inputOf :: Text.Text -> Text.Text -> ExploreOptions -> IO EmitInput
inputOf src name opts = do
  cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0))) apiDefaultPolicy
  r <- either (fail . ("typecheck failed: " <>) . show) pure (checkWithImports (vfsFromList []) src)
  let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}
  start <- either (fail . Text.unpack) pure (startNamed r.tcdEntityInfo r.tcdModule name 0)
  g <- explore opts (readSitesOf r.tcdModule []) rig start >>= either (fail . Text.unpack) pure
  pure MkEmitInput
    { eiBase = name, eiSource = name <> ".l4", eiGraph = g
    , eiProperties = [], eiLabels = mempty, eiFair = [] }

lateInput :: IO EmitInput
lateInput = inputOf lateSrc "late" defaultExploreOptions

emitted :: EmitInput -> Text.Text -> IO Text.Text
emitted ei name = case [ t | Right (n, t) <- emitFiles ei, n == name ] of
  [t] -> pure t
  _ -> fail ("no file " <> Text.unpack name)

spec :: Spec
spec = describe "l4 explore --emit" $ do
  describe "the states in breach (legalese/l4-ide#1085)" $ do
    let breachedIn ei = [ s.snId | s <- ei.eiGraph.gStates, isJust s.snBlame ]
        setOf is = "s in {" <> Text.intercalate ", " (map tshow is) <> "}"

    it "are a predicate for all of them and one for each party blamed, in TLA+ and NuSMV" $ do
      ei <- lateInput
      let bs = breachedIn ei
          m = buildModel ei
      bs `shouldNotBe` []
      length bs `shouldSatisfy` (< length ei.eiGraph.gStates)
      [ (p.pdIdent, p.pdDecision, p.pdTrue) | p <- m.mdBreach ]
        `shouldBe` [ ("breached", "breached", bs), ("breached_by_Body", "breached by Body", bs) ]
      let inSet = "s \\in {" <> Text.intercalate ", " (map tshow bs) <> "}"
      for_ ["breached == ", "breached_by_Body == "] \ name ->
        Text.lines (emitTla m).tfModule `shouldContain` [name <> inSet]
      for_ ["  breached := ", "  breached_by_Body := "] \ name ->
        Text.lines (emitSmv m) `shouldContain` [name <> setOf bs <> ";"]

    it "are self-loops after the graph's edges in the .aut, and counted in its header" $ do
      ei <- lateInput
      let bs = breachedIn ei
          edges = length ei.eiGraph.gTransitions
      aut <- Text.lines <$> emitted ei "late.aut"
      take 1 aut `shouldBe` [ "des (0," <> tshow (edges + 2 * length bs) <> "," <> tshow (length ei.eiGraph.gStates) <> ")" ]
      drop (1 + edges) aut `shouldBe`
        [ "(" <> tshow i <> ",\"" <> l <> "\"," <> tshow i <> ")" | l <- ["breached", "breached by Body"], i <- bs ]

    it "add no loop to a state the exploration did not go past, so it stays a deadlock in the .aut" $ do
      ei <- inputOf cutSrc "cut" defaultExploreOptions {eoMaxDepth = 1}
      let g = ei.eiGraph
          sources = nubOrd (sort [ t.tnFrom | t <- g.gTransitions ])
          stuck = [ i | i <- breachedIn ei, i `notElem` sources ]
      stuck `shouldNotBe` []
      aut <- Text.lines <$> emitted ei "cut.aut"
      let from l = read (Text.unpack (Text.takeWhile (/= ',') (Text.drop 1 l))) :: Int
      nubOrd (sort (map from (drop 1 aut))) `shouldBe` sources

    it "say beside each name which party it is, two spelled alike included" $ do
      ei <- inputOf alikeSrc "alike" defaultExploreOptions
      let m = buildModel ei
          names = [ (p.pdIdent, p.pdDecision) | p <- m.mdBreach ]
      map fst names `shouldBe` ["breached", "breached_by_A_B", "breached_by_A_B_2"]
      smv <- Text.lines <$> emitted ei "alike.smv"
      pnml <- Text.lines <$> emitted ei "alike.pnml"
      for_ names \ (ident, label) -> do
        -- the comment is the line before the definition
        [ a | (a, b) <- zip smv (drop 1 smv), ("  " <> ident <> " := ") `Text.isPrefixOf` b ]
          `shouldBe` ["  -- `" <> label <> "`"]
        [ a | (a, b) <- zip pnml (drop 1 pnml), b == "      <place id=\"" <> ident <> "\">" ]
          `shouldBe` ["      <!-- " <> label <> " -->"]

    it "are places in the .pnml, each marked exactly while the token is on such a state" $ do
      ei <- lateInput
      let bs = breachedIn ei
          mark i = if i `elem` bs then 1 else 0 :: Int
      pnml <- emitted ei "late.pnml"
      for_ ["breached", "breached_by_Body"] \ place -> do
        pnml `shouldSatisfy` Text.isInfixOf ("<place id=\"" <> place <> "\">")
        for_ (zip [0 :: Int ..] ei.eiGraph.gTransitions) \ (k, t) -> do
          let arcs from to = Text.count ("source=\"" <> from <> "\" target=\"" <> to <> "\"") pnml
              tk = "t" <> tshow k
          arcs tk place - arcs place tk `shouldBe` mark t.tnTo - mark t.tnFrom
        -- state 0 is not in breach, so nothing marks the place at the start
        Text.breakOn ("<place id=\"" <> place <> "\">") pnml
          `shouldSatisfy` (not . Text.isInfixOf "initialMarking" . fst . Text.breakOn "</place>" . snd)

    it "say so on their node in the .dot" $ do
      ei <- lateInput
      dot <- emitted ei "late.dot"
      for_ (breachedIn ei) \ i ->
        dot `shouldSatisfy` Text.isInfixOf ("s" <> tshow i <> " [label=\"s" <> tshow i <> "\\nbreached by Body\"")

    it "are the empty set where nothing is breached, so never-breached can still be asked" $ do
      m <- switchModel
      [ (p.pdIdent, p.pdTrue) | p <- m.mdBreach ] `shouldBe` [ ("breached", []) ]
      Text.lines (emitTla m).tfModule `shouldContain` ["breached == s \\in {}"]
      Text.lines (emitSmv m) `shouldContain` ["  breached := FALSE;"]

  describe "the .aut" $ do
    it "is a des header of the counts and one line per edge, in order" $
      emitAut 2 [edge 0 "PARTY World DOES `Bob's act`" 1, edge 1 "terminal" 1]
        `shouldBe` Right (Text.unlines
          [ "des (0,2,2)"
          , "(0,\"PARTY World DOES `Bob's act`\",1)"
          , "(1,\"terminal\",1)" ])

    it "writes a double quote in a label as a single quote, and a label over two lines on one" $
      emitAut 2 [edge 0 "PARTY World DOES pay \"rent\"" 1, edge 1 "time passes\n  the deadline" 1]
        `shouldBe` Right (Text.unlines
          [ "des (0,2,2)"
          , "(0,\"PARTY World DOES pay 'rent'\",1)"
          , "(1,\"time passes the deadline\",1)" ])

    it "refuses, naming both, two labels that would be written the same" $
      case emitAut 2 [edge 0 "pay \"rent\"" 1, edge 0 "pay 'rent'" 1] of
        Left why -> do
          why `shouldSatisfy` Text.isInfixOf "pay \"rent\""
          why `shouldSatisfy` Text.isInfixOf "pay 'rent'"
          why `shouldSatisfy` Text.isInfixOf "would merge them"
        Right t -> expectationFailure ("expected a refusal, got " <> show t)

    it "refuses a label that would be mCRL2's silent action" $
      case emitAut 1 [edge 0 "tau" 0] of
        Left why -> why `shouldSatisfy` Text.isInfixOf "silent action"
        Right t -> expectationFailure ("expected a refusal, got " <> show t)

  describe "identifiers" $
    it "are ASCII letters, digits and underscores, starting with a letter" $
      map identifier ["Alice's belief is stale", "`ledger records Bob's purchase`", "1st act", "été", "--"]
        `shouldBe` ["Alice_s_belief_is_stale", "ledger_records_Bob_s_purchase", "x_1st_act", "t", "x"]

  describe "a fair act that is a self-loop in some states" $
    it "is fair on its moving edges only, in TLA+ and in NuSMV" $ do
      m <- switchModel
      -- three states: the outset, the light on, the light off; each act
      -- moves from two of them and is a self-loop at the third
      m.mdStates `shouldBe` 3
      [ (a.eaIdent, a.eaFairness, a.eaStill, length [ () | (i, j) <- a.eaEdges, i == j ]) | a <- m.mdActions ]
        `shouldBe` [ ("W_flip", Fair, Just "W_flip_still", 1), ("W_flop", Fair, Just "W_flop_still", 1) ]
      let tla = (emitTla m).tfModule
          smv = emitSmv m
          selfLoopOf ident = [ i | a <- m.mdActions, a.eaIdent == ident, (i, j) <- a.eaEdges, i == j ]
          movesFrom ident = [ i | a <- m.mdActions, a.eaIdent == ident, (i, j) <- a.eaEdges, i /= j ]
      tla `shouldSatisfy` Text.isInfixOf "FairSpec == Spec /\\ WF_vars(W_flip /\\ s' # s) /\\ WF_vars(W_flop /\\ s' # s)\n"
      for_ ["W_flip", "W_flop"] \ ident -> do
        -- its self-loop records the other value, its moves its own
        [ l | l <- Text.lines smv, Text.pack ("next(act) = " <> ident <> "_still") `Text.isInfixOf` l ]
          `shouldBe` [ "   | (s = " <> tshow i <> " & next(s) = " <> tshow i <> " & next(act) = " <> Text.pack ident <> "_still)" | i <- selfLoopOf (Text.pack ident) ]
        -- and its JUSTICE is enabled where it moves, not where it pauses
        [ l | l <- Text.lines smv, "JUSTICE " `Text.isPrefixOf` l, Text.pack ("act = " <> ident <> ";") `Text.isSuffixOf` l ]
          `shouldBe` [ "JUSTICE !(s in {" <> Text.intercalate ", " (map tshow (movesFrom (Text.pack ident))) <> "}) | act = " <> Text.pack ident <> ";" ]
  where
    tshow = Text.pack . show
