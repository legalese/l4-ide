{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | @l4 explore@'s own mechanisms (REGULATIVE-LOWERING-SPEC.md §4, WP1), each
-- on a contract cut down to show it alone. The dinner-race fixtures and
-- their counts are pinned in @jl4/tests/LtsExplore.hs@; these are the
-- decisions those fixtures do not isolate:
--
--   1. a variable that is the whole action is enumerated from the
--      contract's action type, a constructor with a @NUMBER@ field is
--      refused BY NAME while its siblings are explored, and an act that
--      changes nothing is a self-loop;
--   2. the tick past a deadline reaches @FULFILLED@, a state with nothing
--      left to do gets one @terminal@ self-loop, and the clock bound turns
--      the tick into a count instead of an edge;
--   3. a variable that is an operand is enumerated from its constructor's
--      field type, through a record, and a constructor refused INSIDE a
--      field is named as itself, not as the record it sits in;
--   4. a cell read only by @RECALL@ keeps its latest entry, one read by
--      @RECALL ALL@ its whole history (which here never closes, so the depth
--      bound stops it, and says so); a cell nothing reads is dropped and
--      named; a cell kept by request ('keepCells') splits states it did not;
--   5. a top-level rule with no inputs that reads a ledger is read again
--      once the ledger has changed (legalese/l4-ide#1237; until then it kept
--      its first answer for the rest of the run, so two positions with the
--      same residual and ledger but different first answers behaved
--      differently); the explorer still keeps the first answer in the state,
--      so such positions stay two states, which now behave alike;
--   6. the in-process checker (WP2, "L4.Lts.Explore.Check"): the verdicts
--      of each class on a contract whose only way wrong is a missed
--      deadline, so the counterexample is a tick; the printed #TRACE run
--      as source; a source replay that disagrees caught; unknown when the
--      exploration is incomplete or a cell is in two ledgers; and the
--      properties refused by name;
--   7. the cells a run keeps for its observers (§4.1, ruled 2026-10-26):
--      an input named for a cell nothing writes is listed for refusal, and
--      the cells an emitted model keeps are those of every property-shaped
--      rule that some write names;
--   8. the instants an act is tried at (smucclaw/l4-ide#1081): the graph
--      holds every position the evaluator reaches, up to the time
--      abstraction, checked against an enumeration of every act sequence at
--      every whole instant; only whole instants are tried; a cut is named
--      as untried, never "nothing untried".
module LtsExploreSpec (spec) where

import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KM
import Data.Foldable (find, toList)
import Data.List (nub, sort)
import Data.Maybe (isJust, isNothing)
import qualified Data.Map.Strict as Map
import Data.IORef (modifyIORef', newIORef, readIORef)
import qualified Data.Set as Set
import qualified Data.Text as Text
import Control.Monad (forM, forM_)
import System.Directory (doesDirectoryExist, getCurrentDirectory)
import System.FilePath (takeDirectory, (</>))
import qualified Data.Text.IO as Text
import Text.Read (readMaybe)

import L4.API.VirtualFS (vfsFromList, checkWithImports)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Evaluate.Ledger (LedgerEvent' (..), LedgerStore' (..), emptyStore)
import L4.Evaluate.ValueLazy (Value (ValBreached))
import L4.EvaluateLazy (EvalDirectiveResult (..), execEvalModuleWithDeonticLog, resolveEvalConfig)
import L4.EvaluateLazy.DeonticStep (DeonticStep (..), StepOutcome (..))
import L4.EvaluateLazy.Machine (emptyEnvironment)
import System.Timeout (timeout)
import L4.Lts.Explore
import L4.Lts.Marking (BlameEntry (..))
import L4.Lts.Explore.Check
import L4.Lts.Explore.By (ByResult (..), byGraph)
import L4.EvaluateLazy.DeonticStep (NormKey (..))
import L4.Syntax (DeonticModal (..))
import L4.Lts.WhatIf
  ( Candidate (..), CandidateKind (..), Hypothetical (..), Outcome (..), Position (..), Rig (..), Verdict (..)
  , newSteps, candidatesWith, carryBreach, closedIn, eventTaken, hypotheticalExpr, position, tickPast, tryCandidateFrom )
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.TracePolicy (apiDefaultPolicy)

import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import L4.Print (prettyLayout)

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

-- | Explore the named rule from 0, with these options and kept cells.
exploreSrc :: Text.Text -> Text.Text -> ExploreOptions -> [(Text.Text, Bool)] -> IO Graph
exploreSrc src name opts keep = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  r <- case checkWithImports (vfsFromList []) src of
    Left errs -> fail ("typecheck failed: " <> show errs)
    Right r -> pure r
  let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}
      sites = keepCells keep (readSitesOf r.tcdModule [])
  start <- either (fail . Text.unpack) pure (startNamed r.tcdEntityInfo r.tcdModule name 0)
  explore opts sites rig start >>= either (fail . Text.unpack) pure

-- | Explore from the start the source's own @#TRACE@ gives, which may be
-- negative or not a literal.
exploreTraced :: Text.Text -> ExploreOptions -> IO Graph
exploreTraced src opts = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  r <- case checkWithImports (vfsFromList []) src of
    Left errs -> fail ("typecheck failed: " <> show errs)
    Right r -> pure r
  let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}
      sites = keepCells [] (readSitesOf r.tcdModule [])
  start <- case startsOf r.tcdModule of
    [s] -> pure s
    other -> fail ("expected one start, got " <> show (length other))
  explore opts sites rig start >>= either (fail . Text.unpack) pure

-- | Explore every @#TRACE@ of the source from the position its events leave
-- ('startsFromTraces'), each start changed by the function before it is
-- explored; refused starts are 'Left'.
historiesWith :: Text.Text -> Maybe Int -> Maybe Rational -> ExploreOptions -> (Start -> Start) -> IO [Either Text.Text Graph]
historiesWith src events now opts f = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  r <- case checkWithImports (vfsFromList []) src of
    Left errs -> fail ("typecheck failed: " <> show errs)
    Right r -> pure r
  let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}
      sites = keepCells [] (readSitesOf r.tcdModule [])
  starts <- either (fail . Text.unpack) pure (startsFromTraces events now r.tcdModule)
  forM starts \ s -> explore opts sites rig (f s)

historiesEither :: Text.Text -> Maybe Int -> Maybe Rational -> ExploreOptions -> IO [Either Text.Text Graph]
historiesEither src events now opts = historiesWith src events now opts id

histories :: Text.Text -> Maybe Int -> Maybe Rational -> ExploreOptions -> IO [Graph]
histories src events now opts = historiesEither src events now opts >>= traverse (either (fail . Text.unpack) pure)

exploreFrom' :: Text.Text -> Maybe Int -> Maybe Rational -> ExploreOptions -> (Start -> Start) -> IO [Graph]
exploreFrom' src events now opts f = historiesWith src events now opts f >>= traverse (either (fail . Text.unpack) pure)

-- | The RAND sale of #869: after @(WAITUNTIL 3)@ the buyer is in breach and the
-- seller still owes delivery by 5.
carrySrc :: Text.Text
carrySrc = Text.unlines
  [ "DECLARE Person IS ONE OF Buyer, Seller"
  , "DECLARE Action IS ONE OF pay, deliver"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "sale MEANS"
  , "        (PARTY Buyer MUST pay WITHIN 2 HENCE FULFILLED LEST BREACH BY Buyer)"
  , "  RAND  (PARTY Seller MUST deliver WITHIN 5 HENCE FULFILLED LEST BREACH BY Seller)"
  , ""
  , "#TRACE sale AT 0 WITH"
  , "  WAITUNTIL 3"
  ]

-- | The sale of the page on @l4 lts@, with two histories: the delivery on
-- day 2, and that delivery with a payment of 50, which no obligation takes.
saleHistoriesSrc :: Text.Text
saleHistoriesSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Seller, Buyer"
  , "DECLARE Action IS ONE OF"
  , "  delivery"
  , "  payment HAS amount IS A NUMBER"
  , ""
  , "saleContract MEANS"
  , "  PARTY Seller MUST delivery WITHIN 3"
  , "  HENCE (PARTY Buyer MUST payment EXACTLY 100 WITHIN 7"
  , "         LEST (PARTY Buyer MUST payment EXACTLY 120 WITHIN 14))"
  , "  LEST BREACH BY Seller"
  , ""
  , "#TRACE saleContract AT 0 WITH"
  , "  PARTY Seller DOES delivery AT 2"
  , ""
  , "#TRACE saleContract AT 0 WITH"
  , "  PARTY Seller DOES delivery AT 2"
  , "  PARTY Buyer DOES payment 50 AT 4"
  ]

-- | The buyer pays at 5, after the seller's deadline of 3: no obligation takes
-- the payment, but the clock it carries reveals the seller's lapse.
lateActSrc :: Text.Text
lateActSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Seller, Buyer"
  , "DECLARE Action IS ONE OF delivery, payment"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "late MEANS PARTY Seller MUST delivery WITHIN 3 HENCE (PARTY Buyer MUST payment WITHIN 7) LEST BREACH BY Seller"
  , ""
  , "#TRACE late AT 0 WITH"
  , "  PARTY Buyer DOES payment AT 5"
  ]

-- | The delivery at 2 fulfils the right side of the ROR; the payment at 3
-- changes nothing, though the left side logs a match.
endedSrc :: Text.Text
endedSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Seller, Buyer"
  , "DECLARE Action IS ONE OF pay, deliver"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "c MEANS (PARTY Buyer MUST pay WITHIN 5 HENCE (PARTY Seller MUST deliver WITHIN 3) LEST BREACH BY Buyer)"
  , "   ROR  (PARTY Seller MUST deliver WITHIN 4 HENCE FULFILLED LEST BREACH BY Seller)"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Seller DOES deliver AT 2"
  , "  PARTY Buyer DOES pay AT 3"
  ]

-- | The buyer's breach at 3, then the seller's delivery at 4 arms the right
-- side's HENCE, which the buyer's payment at 5 performs, though the position
-- is a breach (#869's unread part).
unreadSrc :: Text.Text
unreadSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Buyer, Seller"
  , "DECLARE Action IS ONE OF pay, deliver"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "sale MEANS"
  , "        (PARTY Buyer MUST pay WITHIN 2 HENCE FULFILLED LEST BREACH BY Buyer)"
  , "  RAND  (PARTY Seller MUST deliver WITHIN 5 HENCE (PARTY Buyer MUST pay WITHIN 3) LEST BREACH BY Seller)"
  , ""
  , "#TRACE sale AT 0 WITH"
  , "  WAITUNTIL 3"
  , "  PARTY Seller DOES deliver AT 4"
  , "  PARTY Buyer DOES pay AT 5"
  ]

-- | A history whose event is a rule that names it.
expressionSrc :: Text.Text
expressionSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Seller, Buyer"
  , "DECLARE Action IS ONE OF delivery, payment"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "sale MEANS PARTY Seller MUST delivery WITHIN 3 HENCE (PARTY Buyer MUST payment WITHIN 7) LEST BREACH BY Seller"
  , ""
  , "`the delivery` MEANS PARTY Seller DOES delivery AT 2"
  , ""
  , "#TRACE sale AT 0 WITH"
  , "  `the delivery`"
  ]

-- | The deadline is 3 after the start, whatever the start is.
startedSrc :: Text.Text -> Text.Text
startedSrc at = Text.unlines
  [ "DECLARE Person IS ONE OF P"
  , "DECLARE Action IS ONE OF a"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`started` MEANS PARTY P MUST a WITHIN 3 HENCE FULFILLED LEST BREACH BY P"
  , ""
  , "#TRACE `started` AT " <> at <> " WITH"
  ]

-- | Explore the named rule from 0 and check these properties on it, the
-- cells they read kept; with a source replay, or none.
checkSrc :: Text.Text -> Text.Text -> ExploreOptions -> Maybe SourceReplay -> [Request] -> IO (Graph, [CheckResult])
checkSrc src name opts msource requests = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  r <- case checkWithImports (vfsFromList []) src of
    Left errs -> fail ("typecheck failed: " <> show errs)
    Right r -> pure r
  let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}
  props <- either (fail . Text.unpack) pure (traverse (resolveProperty r.tcdEntityInfo [r.tcdModule]) requests)
  let sites = keepCells (propertyCells props) (readSitesOf r.tcdModule [])
  start <- either (fail . Text.unpack) pure (startNamed r.tcdEntityInfo r.tcdModule name 0)
  g <- explore opts sites rig start >>= either (fail . Text.unpack) pure
  (rs, _) <- checkGraph opts rig msource g props
  pure (g, rs)

-- | Resolve one property against a source, for the refusals.
resolveIn :: Text.Text -> Request -> IO (Either Text.Text ())
resolveIn src rq = case checkWithImports (vfsFromList []) src of
  Left errs -> fail ("typecheck failed: " <> show errs)
  Right r -> pure (() <$ resolveProperty r.tcdEntityInfo [r.tcdModule] rq)

-- | The source replay the CLI does, done here with no files: the trace
-- text appended to the source, the whole run, and the ledger of the one
-- directive below the source's own lines.
sourceReplayOf :: Text.Text -> SourceReplay
sourceReplayOf src trace = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  case checkWithImports (vfsFromList []) (src <> "\n" <> trace) of
    Left errs -> pure (Left ("did not type-check: " <> Text.pack (show errs)))
    Right r -> do
      (_, results) <- execEvalModuleWithDeonticLog cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      let below = length (Text.lines src)
      pure case [ l | (MkEvalDirectiveResult {range = Just MkSrcRange {start = MkSrcPos {line = n}}, ledger = l}, _) <- results, n > below ] of
        [l] -> Right l
        ls -> Left ("gave " <> Text.pack (show (length ls)) <> " results below the source")

verdicts :: [CheckResult] -> [Text.Text]
verdicts = map (verdictWord . (.crVerdict))

pathOf :: CheckResult -> Maybe Path
pathOf r = case r.crVerdict of
  Violated _ mp -> mp
  Reached p -> Just p
  Unknown _ mp -> mp
  Holds _ -> Nothing

reasonOf :: CheckResult -> Text.Text
reasonOf r = case r.crVerdict of
  Violated why _ -> why
  Unknown why _ -> why
  Holds why -> why
  Reached _ -> "reached"

ask :: PropertyKind -> Text.Text -> Request
ask k n = MkRequest k n Nothing

counts :: Graph -> (Int, Int)
counts g = (g.gCoverage.cvStates, g.gCoverage.cvTransitions)

labels :: Graph -> [(Int, Text.Text, Int)]
labels g = [ (t.tnFrom, t.tnLabel, t.tnTo) | t <- g.gTransitions ]

-- 1. and 2.
machineSrc :: Text.Text
machineSrc = Text.unlines
  [ "DECLARE Who IS ONE OF W"
  , "DECLARE Move IS ONE OF"
  , "    tap HAS hard IS A BOOLEAN"
  , "    pay HAS amount IS A NUMBER"
  , "    stop"
  , ""
  , "GIVETH A DEONTIC Who Move"
  , "`machine` MEANS"
  , "    PARTY W"
  , "    MAY   act"
  , "    WITHIN 10"
  , "    HENCE CONSIDER act"
  , "          WHEN tap h THEN `machine`"
  , "          WHEN pay n THEN `machine`"
  , "          WHEN stop  THEN FULFILLED"
  ]

-- 3.
ordersSrc :: Text.Text
ordersSrc = Text.unlines
  [ "DECLARE Who IS ONE OF W"
  , "DECLARE Size IS ONE OF small, large, custom HAS width IS A NUMBER"
  , "DECLARE Order HAS size IS A Size, rush IS A BOOLEAN"
  , "DECLARE Move IS ONE OF"
  , "    place HAS order IS AN Order"
  , "    quote HAS price IS A NUMBER"
  , "    cancel"
  , ""
  , "GIVETH A DEONTIC Who Move"
  , "`a placing` MEANS PARTY W MAY place o WITHIN 10 HENCE FULFILLED"
  , ""
  , "GIVETH A DEONTIC Who Move"
  , "`a quote` MEANS PARTY W MAY quote p WITHIN 10 HENCE FULFILLED"
  ]

-- 4. The guard reads `light` by RECALL (or RECALL ALL); `log` is only
--    ever written.
switchSrc :: Text.Text -> Text.Text -> Text.Text
switchSrc recall inputType = Text.unlines
  [ "DECLARE Who IS ONE OF W"
  , "DECLARE Move IS ONE OF flip, flop"
  , ""
  , "GIVEN light IS " <> inputType
  , "GIVETH A BOOLEAN"
  , "`ready` MEANS TRUE"
  , ""
  , "GIVETH A DEONTIC Who Move"
  , "`switch` MEANS"
  , "    PARTY W"
  , "    MAY   act PROVIDED `ready` (" <> recall <> " W's `light`)"
  , "    WITHIN 0 OF 10"
  , "    HENCE CONSIDER act"
  , "          WHEN flip THEN RECORD `light` IS TRUE  HENCE RECORD `log` IS 1 HENCE `switch`"
  , "          WHEN flop THEN RECORD `light` IS FALSE HENCE `switch`"
  ]

-- 5. `noted` is asked by peek's guard only. Asked before note's COMMIT it
--    answers NOTHING, and peek is allowed; asked after the COMMIT, or again
--    after it, it answers JUST TRUE and peek is passed over (until
--    legalese/l4-ide#1237 an answer once given was kept for the rest of the
--    run, so peek stayed allowed after peek-then-note). note then peek, and
--    peek then note, reach the same residual and the same ledger.
cachedSrc :: Text.Text
cachedSrc = Text.unlines
  [ "DECLARE Who IS ONE OF W"
  , "DECLARE Move IS ONE OF note, peek"
  , ""
  , "`noted` MEANS RECALL OFFICIAL's `x`"
  , ""
  , "GIVEN m IS A Move"
  , "      n IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`allowed` MEANS"
  , "    CONSIDER m"
  , "    WHEN note THEN TRUE"
  , "    WHEN peek THEN `unnoted` n"
  , ""
  , "GIVEN n IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`unnoted` MEANS"
  , "    CONSIDER n"
  , "    WHEN NOTHING THEN TRUE"
  , "    WHEN JUST b THEN FALSE"
  , ""
  , "GIVETH A DEONTIC Who Move"
  , "`c` MEANS"
  , "    PARTY W"
  , "    MAY   act PROVIDED `allowed` act `noted`"
  , "    WITHIN 0 OF 10"
  , "    HENCE CONSIDER act"
  , "          WHEN note THEN COMMIT `x` IS TRUE HENCE `c`"
  , "          WHEN peek THEN `c`"
  ]

-- 5, with `noted` recording as well as reading (a cell nobody reads, `seen`):
-- a force that writes is never read again, so the evaluator keeps its first
-- answer for good, and the explorer must too (legalese/l4-ide#1237).
cachedRecordingSrc :: Text.Text
cachedRecordingSrc = Text.replace
  "`noted` MEANS RECALL OFFICIAL's `x`"
  "GIVETH A MAYBE BOOLEAN\n`noted` MEANS IF (COMMIT `seen` IS TRUE) EQUALS TRUE THEN (RECALL OFFICIAL's `x`) ELSE NOTHING"
  cachedSrc

-- 6. `go` is owed by 10; missing it COMMITs `missed`. The properties read
--    `missed` as its latest entry.
lateSrc :: Text.Text -> Text.Text
lateSrc onGo = Text.unlines
  [ "DECLARE Who IS ONE OF W"
  , "DECLARE Move IS ONE OF go"
  , ""
  , "GIVEN missed IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`nothing missed` MEANS"
  , "    CONSIDER missed"
  , "    WHEN NOTHING THEN TRUE"
  , "    WHEN JUST b THEN FALSE"
  , ""
  , "GIVEN missed IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`something missed` MEANS NOT (`nothing missed` missed)"
  , ""
  , "GIVEN missed IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`missed falsely` MEANS"
  , "    CONSIDER missed"
  , "    WHEN NOTHING THEN FALSE"
  , "    WHEN JUST b THEN NOT b"
  , ""
  , "GIVEN missed IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`never missed falsely` MEANS NOT (`missed falsely` missed)"
  , ""
  , "GIVEN missed IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`reads itself` MEANS"
  , "    CONSIDER (RECALL OFFICIAL's `missed`)"
  , "    WHEN NOTHING THEN TRUE"
  , "    WHEN JUST b THEN FALSE"
  , ""
  , "GIVEN missed IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`reads through another` MEANS `reads itself` missed"
  , ""
  , "GIVETH A BOOLEAN"
  , "`no inputs` MEANS TRUE"
  , ""
  , "GIVEN missed IS A LIST OF BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`a list of misses` MEANS TRUE"
  , ""
  , "GIVEN m IS A Move"
  , "GIVETH A BOOLEAN"
  , "`a move` MEANS TRUE"
  , ""
  , "GIVEN missed IS A MAYBE BOOLEAN"
  , "GIVETH A NUMBER"
  , "`a number` MEANS 1"
  , ""
  , "GIVETH A DEONTIC Who Move"
  , "`late` MEANS"
  , "    PARTY W"
  , "    MUST  go"
  , "    WITHIN 10"
  , "    HENCE " <> onGo
  , "    LEST  COMMIT `missed` IS TRUE HENCE FULFILLED"
  ]

-- 6. As 'lateSrc', with no rule that RECALLs `missed`.
lateNoRecall :: Text.Text
lateNoRecall = Text.unlines
  [ "DECLARE Who IS ONE OF W"
  , "DECLARE Move IS ONE OF go"
  , ""
  , "GIVEN missed IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`nothing missed` MEANS"
  , "    CONSIDER missed"
  , "    WHEN NOTHING THEN TRUE"
  , "    WHEN JUST b THEN FALSE"
  , ""
  , "GIVETH A DEONTIC Who Move"
  , "`late` MEANS"
  , "    PARTY W"
  , "    MUST  go"
  , "    WITHIN 10"
  , "    HENCE FULFILLED"
  , "    LEST  COMMIT `missed` IS TRUE HENCE FULFILLED"
  ]

-- | Explore `late` keeping only what the module's own RECALLs read, NOT the
-- property's cells, and check one always-property on it: what a caller of
-- the library that skipped 'propertyCells' gets.
uncheckedSrc :: Text.Text -> Text.Text -> IO (Graph, [CheckResult])
uncheckedSrc src name = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  r <- either (fail . show) pure (checkWithImports (vfsFromList []) src)
  let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}
  p <- either (fail . Text.unpack) pure (resolveProperty r.tcdEntityInfo [r.tcdModule] (ask Always name))
  start <- either (fail . Text.unpack) pure (startNamed r.tcdEntityInfo r.tcdModule "late" 0)
  g <- explore defaultExploreOptions (readSitesOf r.tcdModule []) rig start >>= either (fail . Text.unpack) pure
  (rs, _) <- checkGraph defaultExploreOptions rig Nothing g [p]
  pure (g, rs)

-- 8. Two deadlines, and an act that starts a third. Where the act falls
--    decides how the third orders against the second: `a` at 2, on the
--    default numbers, puts b's deadline (2 + 5) on top of Q's (7).
clocksSrc :: Int -> Int -> Int -> Text.Text
clocksSrc a b c = Text.unlines
  [ "DECLARE Person IS ONE OF P, Q"
  , "DECLARE Action IS ONE OF a, b, c"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`clocks` MEANS"
  , "    (PARTY P MUST a WITHIN " <> n a
  , "       HENCE (PARTY P MUST b WITHIN " <> n b <> " HENCE FULFILLED LEST BREACH BY P)"
  , "       LEST BREACH BY P)"
  , "    RAND"
  , "    (PARTY Q MUST c WITHIN " <> n c <> " HENCE FULFILLED LEST BREACH BY Q)"
  ]
  where n = Text.pack . show

-- | A window that opens at 3 and closes at 5 (smucclaw/l4-ide#1081, X3).
windowSrc :: Text.Text
windowSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Ben"
  , "DECLARE Action IS ONE OF ship"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`deal` MEANS"
  , "    PARTY Ben"
  , "    MUST  ship"
  , "    AFTER 3"
  , "    WITHIN 2"
  , "    HENCE FULFILLED"
  , "    LEST  BREACH BY Ben"
  ]

-- | A window that opens at 3 and never closes.
openSrc :: Text.Text
openSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Ben"
  , "DECLARE Action IS ONE OF ship"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`deal` MEANS"
  , "    PARTY Ben"
  , "    MAY   ship"
  , "    AFTER 3"
  , "    HENCE FULFILLED"
  ]

-- | Two deadlines a unit apart: the tick past the first must not be a
-- fraction, and must not reveal the second.
adjacentSrc :: Text.Text
adjacentSrc = Text.unlines
  [ "DECLARE Person IS ONE OF P, Q"
  , "DECLARE Action IS ONE OF a, c"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`adjacent` MEANS"
  , "    (PARTY P MUST a WITHIN 3 HENCE FULFILLED LEST BREACH BY P)"
  , "    RAND"
  , "    (PARTY Q MUST c WITHIN 4 HENCE FULFILLED LEST BREACH BY Q)"
  ]

-- | A deadline that is not a whole number of the contract's time unit.
halfSrc :: Text.Text
halfSrc = Text.unlines
  [ "DECLARE Person IS ONE OF P"
  , "DECLARE Action IS ONE OF a"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`half` MEANS PARTY P MUST a WITHIN 2.5 HENCE FULFILLED LEST BREACH BY P"
  ]

-- | The review of the first pass found these. A chain: an act that starts a
-- deadline (Q, 3 days) which becomes the limit of the next act (u, which
-- starts V, 2 days), beside a fixed deadline (R at 7). `u` at 5 puts V on R,
-- and it is reachable only if `a` was done at 2 or later, so `a` at 2 is a
-- boundary no tie of `a`'s own offset names (they are 4, where Q meets R, and
-- 5, where u is done). The instants the explorer tries `a` at without
-- chains are 0, 1, 4, 5 and 7, so `a` at 2 and at 3 are the ones missing,
-- and they are not the same position: Q's deadline is at 5 (the clock) or
-- at 6 (between the clock and R).
roomSrc :: Text.Text
roomSrc = Text.unlines
  [ "DECLARE Person IS ONE OF P, Q, R, U, V"
  , "DECLARE Action IS ONE OF a, b, r, u, v"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`room` MEANS"
  , "        (PARTY R MUST r WITHIN 7 HENCE FULFILLED LEST BREACH BY R)"
  , "  RAND  (PARTY P MUST a WITHIN 9 HENCE (PARTY Q MUST b WITHIN 3 HENCE FULFILLED LEST BREACH BY Q) LEST BREACH BY P)"
  , "  RAND  (PARTY U MUST u WITHIN 9 HENCE (PARTY V MUST v WITHIN 2 HENCE FULFILLED LEST BREACH BY V) LEST BREACH BY U)"
  ]

-- | A deadline STARTED BY A LAPSE: Q's deadline is 3 after `a`; when it passes,
-- W's cure starts, 2 after it. R's is fixed at 7, and the cure falls on it when
-- `a` is done at 2. No act starts W's deadline, so no act's offset names the tie.
lapseSrc :: Text.Text
lapseSrc = Text.unlines
  [ "DECLARE Person IS ONE OF P, Q, R, W"
  , "DECLARE Action IS ONE OF a, b, r, w"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`lapsed` MEANS"
  , "       (PARTY R MUST r WITHIN 7 HENCE FULFILLED LEST BREACH BY R)"
  , "  RAND (PARTY P MUST a WITHIN 9"
  , "          HENCE (PARTY Q MUST b WITHIN 3 HENCE FULFILLED"
  , "                   LEST (PARTY W MUST w WITHIN 2 HENCE FULFILLED LEST BREACH BY W))"
  , "          LEST BREACH BY P)"
  ]

-- | Two positions with ONE key and different clocks (`WITHIN 6 OF 0` is
-- anchored: it prints the same at every clock). `WAITUNTIL 5` then `q` at 5 and
-- `t`, `confirm`, `q` at 0 reach one key; from clock 0 `b` can still be done at
-- 0 to 3, and V's deadline can fall before S1's.
remergedSrc :: Text.Text
remergedSrc = Text.unlines
  [ "DECLARE Person IS ONE OF T, Q, B, V, W, S1"
  , "DECLARE Action IS ONE OF t, confirm, q, b, v, w, s1"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`rest` MEANS"
  , "       (PARTY B MUST b WITHIN 20"
  , "          HENCE (PARTY V MUST v WITHIN 2 HENCE FULFILLED"
  , "                   LEST (PARTY W MUST w WITHIN 1 HENCE FULFILLED LEST BREACH BY W))"
  , "          LEST BREACH BY B)"
  , "  RAND (PARTY S1 MUST s1 WITHIN 6 OF 0 HENCE FULFILLED LEST BREACH BY S1)"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`remerged` MEANS"
  , "  PARTY T MUST t WITHIN 4"
  , "    HENCE (PARTY T MUST confirm WITHIN 1 HENCE (PARTY Q MUST q WITHIN 10 HENCE `rest` LEST BREACH BY Q) LEST BREACH BY T)"
  , "    LEST (PARTY Q MUST q WITHIN 10 HENCE `rest` LEST BREACH BY Q)"
  ]

-- | A lapse of a deadline FIXED at the outset: R's, at 6, has the cure W, 2 after
-- it (8). `a` at 5 puts Q's deadline (3 after it) on W's.
lapseFixedSrc :: Text.Text
lapseFixedSrc = Text.unlines
  [ "DECLARE Person IS ONE OF P, Q, R, W"
  , "DECLARE Action IS ONE OF a, b, r, w"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`lapsef` MEANS"
  , "       (PARTY R MUST r WITHIN 6 HENCE FULFILLED"
  , "          LEST (PARTY W MUST w WITHIN 2 HENCE FULFILLED LEST BREACH BY W))"
  , "  RAND (PARTY P MUST a WITHIN 9"
  , "          HENCE (PARTY Q MUST b WITHIN 3 HENCE FULFILLED LEST BREACH BY Q)"
  , "          LEST BREACH BY P)"
  ]

-- | `k` is reached at clock 2 by two events and again at clock 0 by three, and
-- b's window is a unit longer from the earlier clock: under a cap of 3 instants
-- only the second visit cuts it.
capReSrc :: Text.Text
capReSrc = Text.unlines
  [ "DECLARE Person IS ONE OF T, U, Q, B, V, S1"
  , "DECLARE Action IS ONE OF t, u, q, b, v, s1"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "k MEANS"
  , "       (PARTY B MUST b WITHIN 6 OF 0"
  , "          HENCE (PARTY V MUST v WITHIN 4 HENCE FULFILLED LEST BREACH BY V)"
  , "          LEST BREACH BY B)"
  , "  RAND (PARTY S1 SHANT s1 WITHIN 5 OF 0 HENCE FULFILLED LEST BREACH BY S1)"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "qk MEANS PARTY Q MUST q WITHIN 1 HENCE k LEST BREACH BY Q"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`rc` MEANS"
  , "  PARTY T MUST t WITHIN 1"
  , "    HENCE (PARTY U MUST u WITHIN 1 HENCE qk LEST BREACH BY U)"
  , "    LEST qk"
  ]

-- | The act that discharges a deadline is not tied with the cure that deadline's
-- lapse arms: T's lapse at 4 arms Q's cure at 14, and `t` starts a chain of
-- 3 + 8 = 11, which would put a tie at 3 for `t`. But the cure exists only if `t`
-- is never done, and the chain only if it is.
ownLapseSrc :: Text.Text
ownLapseSrc = Text.unlines
  [ "DECLARE Person IS ONE OF T, U, V, Q"
  , "DECLARE Action IS ONE OF t, u, v, q"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`own` MEANS"
  , "  PARTY T MUST t WITHIN 4"
  , "    HENCE (PARTY U MUST u WITHIN 3"
  , "             HENCE (PARTY V MUST v WITHIN 8 HENCE FULFILLED LEST BREACH BY V)"
  , "             LEST BREACH BY U)"
  , "    LEST (PARTY Q MUST q WITHIN 10 HENCE FULFILLED LEST BREACH BY Q)"
  ]

-- | Doing `t` does not remove the cure of t's lapse: t's continuation holds another
-- norm with the same deadline (4) and the same cure, so `t` at 3 starts U's 11
-- (14) and the cure falls at 14 as well. K's deadline makes every clock a
-- distinct state, so what is checked is whether `t` is tried at 3.
succ2Src :: Text.Text
succ2Src = Text.unlines
  [ "DECLARE Person IS ONE OF T, U, Q, K"
  , "DECLARE Action IS ONE OF t, t2, u, q, k"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "cure MEANS PARTY Q MUST q WITHIN 10 HENCE FULFILLED LEST BREACH BY Q"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`succ2` MEANS"
  , "       (PARTY T MUST t WITHIN 4 OF 0"
  , "          HENCE (     (PARTY T MUST t2 WITHIN 4 OF 0 HENCE FULFILLED LEST cure)"
  , "                 RAND (PARTY U MUST u WITHIN 11 HENCE FULFILLED LEST BREACH BY U))"
  , "          LEST cure)"
  , "  RAND (PARTY K MUST k WITHIN 20 HENCE FULFILLED LEST BREACH BY K)"
  ]

-- | `k` is reached at clock 2 and again at clock 0, and S1's deadline is fixed
-- at 6.5, so b's window always holds a fraction: the reason text names a
-- different fraction (6.5 from clock 2, 1.5 from clock 0) at each visit of the
-- one state.
fracReSrc :: Text.Text
fracReSrc = Text.unlines
  [ "DECLARE Person IS ONE OF T, U, Q, B, V, S1"
  , "DECLARE Action IS ONE OF t, u, q, b, v, s1"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "k MEANS"
  , "       (PARTY B MUST b WITHIN 20"
  , "          HENCE (PARTY V MUST v WITHIN 5 HENCE FULFILLED LEST BREACH BY V)"
  , "          LEST BREACH BY B)"
  , "  RAND (PARTY S1 MUST s1 WITHIN 6.5 OF 0 HENCE FULFILLED LEST BREACH BY S1)"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "qk MEANS PARTY Q MUST q WITHIN 1 HENCE k LEST BREACH BY Q"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`rc` MEANS"
  , "  PARTY T MUST t WITHIN 1"
  , "    HENCE (PARTY U MUST u WITHIN 1 HENCE qk LEST BREACH BY U)"
  , "    LEST qk"
  ]

-- | `k` just armed is reached at three clocks, the first two in decreasing order
-- of discovery and the last at clock 0, so the records of b's acts at it are
-- written three times for one state: the chain note must count states, not
-- records.
famSrc :: Text.Text
famSrc = Text.unlines
  [ "DECLARE Person IS ONE OF T1, T2, Q, B, V, W, S1"
  , "DECLARE Action IS ONE OF t1, t2, q, b, v, w, s1"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "k MEANS"
  , "       (PARTY B MUST b WITHIN 40"
  , "          HENCE (PARTY V MUST v WITHIN 5 HENCE FULFILLED"
  , "                   LEST (PARTY W MUST w WITHIN 1 HENCE FULFILLED LEST BREACH BY W))"
  , "          LEST BREACH BY B)"
  , "  RAND (PARTY S1 MUST s1 WITHIN 30 HENCE FULFILLED LEST BREACH BY S1)"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "qk MEANS PARTY Q MUST q WITHIN 10 HENCE k LEST BREACH BY Q"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`fam` MEANS PARTY T1 MUST t1 WITHIN 2 HENCE (PARTY T2 MUST t2 WITHIN 1 HENCE qk LEST qk) LEST qk"
  ]

-- | A CHAIN tie with the cure of t's own lapse, which t's continuation re-arms
-- (t2: the same deadline, 6, and the same cure), so the cure stands: `t` at 2
-- starts U's 1 (3), `u` at 3 starts V's 13 (16), and t2's lapse at 6 arms Q's 10
-- after it (16). Only a chain names 2 or 3.
succ4Src :: Text.Text
succ4Src = Text.unlines
  [ "DECLARE Person IS ONE OF T, U, V, Q, K"
  , "DECLARE Action IS ONE OF t, t2, u, v, q, k"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "cure MEANS PARTY Q MUST q WITHIN 10 HENCE FULFILLED LEST BREACH BY Q"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`succ4` MEANS"
  , "       (PARTY T MUST t WITHIN 6 OF 0"
  , "          HENCE (     (PARTY T MUST t2 WITHIN 6 OF 0 HENCE FULFILLED LEST cure)"
  , "                 RAND (PARTY U MUST u WITHIN 1"
  , "                         HENCE (PARTY V MUST v WITHIN 13 HENCE FULFILLED LEST BREACH BY V)"
  , "                         LEST BREACH BY U))"
  , "          LEST cure)"
  , "  RAND (PARTY K MUST k WITHIN 20 HENCE FULFILLED LEST BREACH BY K)"
  ]

-- | cap-re with B's deadline relative: from clock 2 b's window [2, 7] holds the
-- ties 6 and 7 (V's 4 on the fixed 10 and 11), from clock 0 it is [0, 5] and
-- holds neither, so the FIRST visit needs more instants than the last.
capShiftSrc :: Text.Text
capShiftSrc = Text.unlines
  [ "DECLARE Person IS ONE OF T, U, Q, B, V, S1, S2"
  , "DECLARE Action IS ONE OF t, u, q, b, v, s1, s2"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "k MEANS"
  , "       (PARTY B MUST b WITHIN 5"
  , "          HENCE (PARTY V MUST v WITHIN 4 HENCE FULFILLED LEST BREACH BY V)"
  , "          LEST BREACH BY B)"
  , "  RAND (PARTY S1 SHANT s1 WITHIN 10 OF 0 HENCE FULFILLED LEST BREACH BY S1)"
  , "  RAND (PARTY S2 SHANT s2 WITHIN 11 OF 0 HENCE FULFILLED LEST BREACH BY S2)"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "qk MEANS PARTY Q MUST q WITHIN 1 HENCE k LEST BREACH BY Q"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`rc` MEANS"
  , "  PARTY T MUST t WITHIN 1"
  , "    HENCE (PARTY U MUST u WITHIN 1 HENCE qk LEST BREACH BY U)"
  , "    LEST qk"
  ]

-- | smucclaw/l4-ide#1087: the left side of a RAND is breached by the buyer's
-- deadline at 2, and the seller's, at 5, is still being waited on: the
-- evaluator adds the seller's blame when time passes it.
soldSrc :: Text.Text
soldSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Buyer, Seller"
  , "DECLARE Action IS ONE OF pay, deliver"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`sold` MEANS"
  , "        (PARTY Buyer MUST pay WITHIN 2 HENCE FULFILLED LEST BREACH BY Buyer)"
  , "  RAND  (PARTY Seller MUST deliver WITHIN 5 HENCE FULFILLED LEST BREACH BY Seller)"
  ]

-- | 'soldSrc' with the duties written in the other order: the seller's first,
-- though the buyer's deadline is the earlier.
sold2Src :: Text.Text
sold2Src = Text.unlines
  [ "DECLARE Person IS ONE OF Buyer, Seller"
  , "DECLARE Action IS ONE OF pay, deliver"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`sold2` MEANS"
  , "        (PARTY Seller MUST deliver WITHIN 5 HENCE FULFILLED LEST BREACH BY Seller)"
  , "  RAND  (PARTY Buyer MUST pay WITHIN 2 HENCE FULFILLED LEST BREACH BY Buyer)"
  ]

-- | A lapse that arms a cure, whose own deadline falls before the tick's stamp.
lapseCascadeSrc :: Text.Text
lapseCascadeSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Ann, Ben, Cat"
  , "DECLARE Action IS ONE OF pay, cure, ship"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`cascade` MEANS"
  , "        (PARTY Ann MUST pay WITHIN 2 HENCE FULFILLED"
  , "           LEST (PARTY Ben MUST cure WITHIN 2 HENCE FULFILLED LEST BREACH BY Ben))"
  , "  RAND  (PARTY Cat MUST ship WITHIN 5 HENCE FULFILLED LEST BREACH BY Cat)"
  , ""
  , "#TRACE `cascade` AT 0 WITH"
  ]

-- | Started at 5, past both deadlines: the tick named for the earlier one fires
-- at a stamp that passes the later one too.
behindSrc :: Text.Text
behindSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Ann, Cat"
  , "DECLARE Action IS ONE OF pay, ship"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`behind` MEANS"
  , "        (PARTY Ann MUST pay WITHIN 2 OF 0 HENCE FULFILLED LEST BREACH BY Ann)"
  , "  RAND  (PARTY Cat MUST ship WITHIN 3 OF 0 HENCE FULFILLED LEST BREACH BY Cat)"
  , ""
  , "#TRACE `behind` AT 5 WITH"
  ]

-- | An OR whose left alternative is lost to a breach while the contract stands.
lostAlternativeSrc :: Text.Text
lostAlternativeSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Ann, Cat"
  , "DECLARE Action IS ONE OF pay, ship"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`lost` MEANS"
  , "        (PARTY Ann MUST pay WITHIN 2 HENCE FULFILLED LEST BREACH BY Ann)"
  , "  ROR   (PARTY Cat MUST ship WITHIN 5 HENCE FULFILLED LEST BREACH BY Cat)"
  ]

-- | Two duties with one deadline.
tiedSrc :: Text.Text
tiedSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Ann, Cat"
  , "DECLARE Action IS ONE OF pay, ship"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`tied` MEANS"
  , "        (PARTY Ann MUST pay WITHIN 3 HENCE FULFILLED LEST BREACH BY Ann)"
  , "  RAND  (PARTY Cat MUST ship WITHIN 3 HENCE FULFILLED LEST BREACH BY Cat)"
  ]

-- | A MUST whose window has not opened beside a SHANT: an act at 0 is early for the MUST.
earlySrc :: Text.Text
earlySrc = Text.unlines
  [ "DECLARE Person IS ONE OF Ben"
  , "DECLARE Action IS ONE OF ship"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`early` MEANS"
  , "  (PARTY Ben MUST ship AFTER 3 WITHIN 10 HENCE FULFILLED LEST BREACH BY Ben)"
  , "  RAND (PARTY Ben SHANT ship WITHIN 20 HENCE FULFILLED LEST BREACH BY Ben)"
  ]

-- | A party that is a computed expression, never forced: the default breach of
-- its missed deadline is the one place the machine names it only as written.
computedPartySrc :: Text.Text
computedPartySrc = Text.unlines
  [ "DECLARE Actor IS ONE OF"
  , "    Landlord HAS name IS A STRING"
  , "    Tenant   HAS name IS A STRING"
  , ""
  , "DECLARE Action IS ONE OF"
  , "    Deliver HAS who IS AN Actor"
  , ""
  , "theLandlord MEANS Landlord OF \"Ms Ng\""
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`computed` MEANS"
  , "    PARTY theLandlord MUST Deliver theLandlord WITHIN 5"
  ]

-- | A late act that the lapse's own cure matches: the duty lapses at 2 and its
-- cure asks for the same act.
reofferSrc :: Text.Text
reofferSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Ann"
  , "DECLARE Action IS ONE OF pay"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`reoffer` MEANS"
  , "  PARTY Ann MUST pay WITHIN 2 OF 0"
  , "    HENCE FULFILLED"
  , "    LEST (PARTY Ann MUST pay WITHIN 5 HENCE FULFILLED LEST BREACH BY Ann)"
  , ""
  , "#TRACE `reoffer` AT 3 WITH"
  ]

-- | A state that two paths reach at different clocks, so it is explored twice.
revisitSrc :: Text.Text
revisitSrc = Text.unlines
  [ "DECLARE Person IS ONE OF T, U, Q, X"
  , "DECLARE Action IS ONE OF t, u, q, x"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "k MEANS PARTY X MUST x WITHIN 4 HENCE FULFILLED LEST BREACH BY X"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "qk MEANS PARTY Q MUST q WITHIN 1 HENCE k LEST BREACH BY Q"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`rc` MEANS"
  , "  PARTY T MUST t WITHIN 1"
  , "    HENCE (PARTY U MUST u WITHIN 1 HENCE qk LEST BREACH BY U)"
  , "    LEST qk"
  ]

-- | A breach that names nobody: @LEST BREACH BECAUSE@ with no @BY@ on both
-- duties, so the one breached state is entered by either party's lapse. (A
-- plain @LEST BREACH@ no longer names nobody: 'plainSrc'.)
bareSrc :: Text.Text
bareSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Ann, Ben"
  , "DECLARE Action IS ONE OF pay, ship"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`bare` MEANS"
  , "  PARTY Ann MUST pay WITHIN 10"
  , "    HENCE (PARTY Ben MUST ship WITHIN 10 HENCE FULFILLED LEST BREACH BECAUSE \"late\")"
  , "    LEST BREACH BECAUSE \"late\""
  ]

-- | The same two duties with a plain @LEST BREACH@ on both, which on one
-- party's @MUST@ means what no @LEST@ means (smucclaw/l4-ide#1141).
plainSrc :: Text.Text
plainSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Ann, Ben"
  , "DECLARE Action IS ONE OF pay, ship"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`plain` MEANS"
  , "  PARTY Ann MUST pay WITHIN 10"
  , "    HENCE (PARTY Ben MUST ship WITHIN 10 HENCE FULFILLED LEST BREACH)"
  , "    LEST BREACH"
  ]

-- | The same two duties with no @LEST@ at all: the default breach, which
-- names the party whose deadline was missed.
defaultBreachSrc :: Text.Text
defaultBreachSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Ann, Ben"
  , "DECLARE Action IS ONE OF pay, ship"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`dflt` MEANS"
  , "  PARTY Ann MUST pay WITHIN 10"
  , "    HENCE (PARTY Ben MUST ship WITHIN 10 HENCE FULFILLED)"
  ]

-- | One act that is a MUST's and a SHANT's at once. Each @LEST@ gives a
-- reason and no party, so its breach names nobody, as a plain @LEST BREACH@'s
-- did before smucclaw/l4-ide#1141, and the graph is the one this test was
-- written against; with a plain @LEST BREACH@ the breach names Ben and the
-- time of the act, so each act instant the explorer tries is an edge to a
-- state of its own. The test is of the modals on the act edges, not of blame.
twoNormSrc :: Text.Text
twoNormSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Ben"
  , "DECLARE Action IS ONE OF ship"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`two` MEANS"
  , "  (PARTY Ben MUST ship WITHIN 10 HENCE FULFILLED LEST BREACH BECAUSE \"not shipped\")"
  , "  RAND (PARTY Ben SHANT ship WITHIN 20 HENCE FULFILLED LEST BREACH BECAUSE \"shipped\")"
  ]

-- | The same act with a plain @LEST BREACH@ on both, which on one party's
-- @MUST@ or @SHANT@ means what no @LEST@ means (smucclaw/l4-ide#1141).
twoNormPlainSrc :: Text.Text
twoNormPlainSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Ben"
  , "DECLARE Action IS ONE OF ship"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`two` MEANS"
  , "  (PARTY Ben MUST ship WITHIN 10 HENCE FULFILLED LEST BREACH)"
  , "  RAND (PARTY Ben SHANT ship WITHIN 20 HENCE FULFILLED LEST BREACH)"
  ]

-- | The issue's own contract: the right side is a prohibition, breached by the act.
resoldSrc :: Text.Text
resoldSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Buyer, Seller"
  , "DECLARE Action IS ONE OF pay, resell"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`resold` MEANS"
  , "  (PARTY Buyer MUST pay WITHIN 2 LEST BREACH BY Buyer)"
  , "  RAND"
  , "  (PARTY Seller SHANT resell LEST BREACH BY Seller)"
  ]

-- | What cannot be read: the seller's delivery has a continuation, armed after
-- the breach.
invoicedSrc :: Text.Text
invoicedSrc = Text.unlines
  [ "DECLARE Person IS ONE OF Buyer, Seller"
  , "DECLARE Action IS ONE OF pay, deliver, invoice"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`invoiced` MEANS"
  , "        (PARTY Buyer MUST pay WITHIN 2 HENCE FULFILLED LEST BREACH BY Buyer)"
  , "  RAND  (PARTY Seller MUST deliver WITHIN 5"
  , "           HENCE (PARTY Seller MUST invoice WITHIN 3 HENCE FULFILLED LEST BREACH BY Seller)"
  , "           LEST BREACH BY Seller)"
  ]

-- | A deadline that is fixed in absolute time and only the successor holds
-- (an anchor on the arming of the outset): Q's is at 3, S's at 7, whichever
-- instant `a` is done at, so `a` at 3 and at 7 are boundaries.
anchoredSrc :: Text.Text
anchoredSrc = Text.unlines
  [ "DECLARE Person IS ONE OF P, Q, S"
  , "DECLARE Action IS ONE OF a, b, s"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`anchored` MEANS"
  , "  PARTY P MUST a WITHIN 10"
  , "    HENCE (     (PARTY Q MUST b WITHIN 3 OF THE ARMING HENCE FULFILLED LEST BREACH BY Q)"
  , "           RAND (PARTY S MUST s WITHIN 7 OF THE ARMING HENCE FULFILLED LEST BREACH BY S))"
  , "    LEST BREACH BY P"
  ]

-- | A deadline that only the successor holds, after an act that has none of
-- its own (legalese/l4-ide#1085): the Body's day 30 is fixed whenever the
-- letter is delivered, so delivery on day 31 leaves no move that avoids the
-- breach.
successorHeldSrc :: Text.Text
successorHeldSrc = Text.unlines
  [ "DECLARE Party IS ONE OF Post, Body"
  , "DECLARE Act IS ONE OF deliver, answer"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`late` MEANS"
  , "  PARTY Post DO deliver"
  , "    HENCE PARTY Body MUST answer WITHIN 30 OF 0 LEST BREACH BY Body"
  ]

-- | The same with a window that opens at 3, so that the act's own opening is
-- not the clock.
successorHeldWindowSrc :: Text.Text
successorHeldWindowSrc = Text.unlines
  [ "DECLARE Party IS ONE OF Post, Body"
  , "DECLARE Act IS ONE OF deliver, answer"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`latewindow` MEANS"
  , "  PARTY Post DO deliver AFTER 3"
  , "    HENCE PARTY Body MUST answer WITHIN 30 OF 0 LEST BREACH BY Body"
  ]

-- | 'successorHeldSrc' with a cure anchored to the deadline that lapsed
-- (legalese/l4-ide#1088): delivery on day 31 and on day 36 print one position,
-- and only the second leaves the Body no way to comply.
cureSrc :: Text.Text
cureSrc = Text.unlines
  [ "DECLARE Party IS ONE OF Post, Body"
  , "DECLARE Act IS ONE OF deliver, answer, pay"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`cure` MEANS"
  , "  PARTY Post DO deliver"
  , "    HENCE PARTY Body MUST answer WITHIN 30 OF 0"
  , "          LEST PARTY Body MUST pay WITHIN 5 OF THE DEADLINE LEST BREACH BY Body"
  ]

-- | 'successorHeldSrc' beside a duty that recurs (legalese/l4-ide#1088): the
-- position holds a deadline, so no instant past the last one is added.
besideSrc :: Text.Text
besideSrc = Text.unlines
  [ "DECLARE Party IS ONE OF Post, Body, Clerk"
  , "DECLARE Act IS ONE OF deliver, answer, file"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`filing` MEANS"
  , "  PARTY Clerk MUST file WITHIN 5 HENCE `filing` LEST BREACH BY Clerk"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`beside` MEANS"
  , "      `filing`"
  , "  RAND (PARTY Post DO deliver"
  , "          HENCE PARTY Body MUST answer WITHIN 30 OF 0 LEST BREACH BY Body)"
  ]

-- | Two fixed deadlines and an offset (the review's cascade): a fixed deadline
-- plus an offset is one instant, not a cascade of them.
cascadeSrc :: Int -> Int -> Int -> Text.Text
cascadeSrc rd sd qd = Text.unlines
  [ "DECLARE Person IS ONE OF P, Q, R, S"
  , "DECLARE Action IS ONE OF a, b, r, s"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`cascade` MEANS"
  , "        (PARTY R MUST r WITHIN " <> n rd <> " HENCE FULFILLED LEST BREACH BY R)"
  , "  RAND  (PARTY S MUST s WITHIN " <> n sd <> " HENCE FULFILLED LEST BREACH BY S)"
  , "  RAND  (PARTY P MUST a WITHIN 1000 HENCE (PARTY Q MUST b WITHIN " <> n qd <> " HENCE FULFILLED LEST BREACH BY Q) LEST BREACH BY P)"
  ]
  where n = Text.pack . show

-- | The rig, the read sites and the start 'exploreSrc' builds, kept.
setupSrc :: Text.Text -> Text.Text -> IO (Rig, ReadSites, Start)
setupSrc src name = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  r <- case checkWithImports (vfsFromList []) src of
    Left errs -> fail ("typecheck failed: " <> show errs)
    Right r -> pure r
  let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}
  start <- either (fail . Text.unpack) pure (startNamed r.tcdEntityInfo r.tcdModule name 0)
  pure (rig, readSitesOf r.tcdModule [], start)

-- | What the instants scheme is held to, and not the scheme itself: every
-- position the evaluator reaches in at most @depth@ events when each act the
-- contract offers is tried at EVERY whole instant from the clock to the
-- earliest live deadline (to the clock plus @horizon@ when none is live), and
-- each deadline is ticked past. It does not call 'instantsFor'. Its answer is
-- the positions' time-abstract signatures ('timeSignature') and their keys
-- ('keyText'). A position reached again under the same key is expanded once,
-- which is the explorer's own merge and not what is under test.
enumerated :: Explorer -> Int -> Integer -> IO (Set.Set Text.Text, Set.Set Text.Text)
enumerated ex depth horizon = do
  let (rig0, tr0) = rigFor ex []
  pos0 <- position rig0 tr0 >>= maybe (fail "the outset gave no position") pure
  -- every act the contract has offered at any position met so far: what is
  -- tried, at every instant, at a breached position, which offers none of its
  -- own (the evaluator holds the right side of a breached RAND to later events
  -- all the same; the explorer carries it, and the oracle does not)
  universe <- newIORef []
  go universe (0 :: Int) [([], pos0)] Set.empty Set.empty
  where
    -- a position is expanded once per key AND CLOCK: two positions with one key
    -- can differ in how far the clock is from a deadline anchored in absolute
    -- time, and so in what they can still reach; expanding only the first one
    -- met would be the blind spot the graph itself used to have
    go universe d frontier seen sigs
      | null frontier = pure (sigs, Set.map fst seen)
      | otherwise = do
          keyed <- forM frontier \ (ev, pos) -> do
            k <- keyText ex pos
            sg <- timeSignature ex pos
            pure (k, sg, ev, pos)
          let fresh = firstByKey seen keyed
              seen' = seen <> Set.fromList [ (k, p.posClock) | (k, _, _, p) <- fresh ]
              sigs' = sigs <> Set.fromList [ sg | (_, sg, _, _) <- keyed ]
          if d >= depth
            then pure (sigs', Set.map fst seen')
            else do
              next <- concat <$> forM fresh \ (_, _, ev, pos) -> successors universe ev pos
              go universe (d + 1) next seen' sigs'
    firstByKey _ [] = []
    firstByKey seen (x@(k, _, _, p) : xs)
      | Set.member (k, p.posClock) seen = firstByKey seen xs
      | otherwise = x : firstByKey (Set.insert (k, p.posClock) seen) xs
    successors universe ev pos = case pos.posResidual of
      Just (ValBreached _) -> breachedSuccessors universe ev pos
      _ -> liveSuccessors universe ev pos
    liveSuccessors universe ev pos = do
      let (rig, tr) = rigFor ex ev
          c = pos.posClock
      cands <- candidatesWith (closedIn rig) rig tr pos
      deadlines <- liveDeadlines ex pos
      let ahead = [ d | (_, Just (Right d)) <- deadlines, d >= c ]
          limit = if null ahead then c + fromInteger horizon else minimum ahead
          try cand = do
            (outcome, mpos) <- tryCandidateFrom rig tr pos cand
            case (outcome.ocVerdict, cand.cdHypothetical, mpos) of
              (Untried _, _, _)    -> pure []
              (PassedOver _, _, _) -> pure []
              (_, Right hyp, Just pos') | isJust pos'.posResidual -> do
                carried <- carryBreach (closedIn rig) pos pos'
                pure [(ev <> [hypotheticalExpr hyp], carried)]
              _ -> pure []
      forM_ cands \ cand -> case cand.cdHypothetical of
        Right Act {hyParty = p, hyAction = a} -> modifyIORef' universe (\ u -> if (p, a) `elem` u then u else u <> [(p, a)])
        _ -> pure ()
      concat <$> forM cands \ cand -> case (cand.cdKind, cand.cdHypothetical) of
        (ActBy _, Right act@Act {}) ->
          concat <$> forM [ceiling c .. floor limit :: Integer] \ t ->
            try cand {cdHypothetical = Right act {hyAt = fromInteger t}}
        (TickPast d _, Right (Tick _)) ->
          -- the tick the explorer takes: one unit past the deadline, and never
          -- earlier than the clock
          try cand {cdHypothetical = Right (Tick (max c (d + 1)))}
        _ -> pure []
    -- a breached position offers nothing, and the evaluator goes on holding
    -- the right side to events: every act met so far at every whole instant,
    -- and the clock at every whole instant, each kept when the evaluator says
    -- something took it
    breachedSuccessors universe ev pos = do
      acts <- readIORef universe
      let c = pos.posClock
          instants = [ceiling c .. floor (c + fromInteger horizon) :: Integer]
          actEvents =
            [ hypotheticalExpr Act {hyParty = p, hyAction = a, hyAt = fromInteger t} | (p, a) <- acts, t <- instants ]
          expiries child = [ k | st <- newSteps pos.posSteps child.posSteps, Expired _ _ <- [st.dsOutcome], Just k <- [st.dsNorm] ]
          next e = do
            let (rig', tr') = rigFor ex (ev <> [e])
            position rig' tr'
      fromActs <- fmap concat $ forM actEvents \ e -> next e >>= \ case
        -- an act that comes after a deadline only shows the deadline's expiry,
        -- which the clock showing it is already the answer to
        Just child | isJust child.posResidual, eventTaken (newSteps pos.posSteps child.posSteps), null (expiries child) -> do
          carried <- carryBreach (closedIn (fst (rigFor ex ev))) pos child
          pure [(ev <> [e], carried)]
        _ -> pure []
      -- the clock at every whole instant, but only where it first shows an
      -- expiry the instant before it did not: the evaluator's own answer to
      -- "one unit past a deadline", with no deadline read by the explorer
      ticks <- forM [ t | t <- instants, fromInteger t > c ] \ t -> do
        let e = hypotheticalExpr (Tick (fromInteger t))
        (,) e <$> next e
      let revealed = [ maybe [] expiries m | (_, m) <- ticks ]
          firstShown = [ (e, child) | ((e, Just child), now, prior) <- zip3 ticks revealed ([] : revealed), isJust child.posResidual, not (null now), now /= prior ]
      fromTicks <- forM firstShown \ (e, child) -> do
        carried <- carryBreach (closedIn (fst (rigFor ex ev))) pos child
        pure (ev <> [e], carried)
      pure (fromActs <> fromTicks)

-- | The graph's states, each replayed from its own path, as the signatures
-- and the keys 'enumerated' gives its positions.
graphViews :: Explorer -> Graph -> IO (Set.Set Text.Text, Set.Set Text.Text)
graphViews ex g = do
  views <- forM g.gStates \ s -> do
    pos <- positionAlong ex s.snPath >>= maybe (fail "a state's path gave no position") pure
    (,) <$> timeSignature ex pos <*> keyText ex pos
  pure (Set.fromList (map fst views), Set.fromList (map snd views))

-- | What a graph leaves untried besides the norms armed behind a breach
-- (smucclaw/l4-ide#1087): those are named (`(unread)`) and cannot be read back,
-- so a contract whose right side of a `RAND` has a continuation is incomplete
-- after a breach on the left, and says so. The tests of the instants and the
-- chains are about everything else.
besidesUnread :: Graph -> [UntriedNote]
besidesUnread g = [ n | n <- g.gCoverage.cvUntried, not ("(unread)" `Text.isPrefixOf` n.unWhat) ]

-- | A tender whose winner is who the next rule is about, under a name the run
-- has not worked out when the two bids are told apart (legalese/l4-ide#1165).
tenderSrc :: [Text.Text] -> Text.Text
tenderSrc rules = Text.unlines $
  [ "DECLARE Person IS ONE OF buyer, `the wholesaler`, `the importer`"
  , "DECLARE Bid IS ONE OF `the first bid`, `the second bid`"
  , "DECLARE Act IS ONE OF"
  , "  award HAS winner IS A Bid"
  , "  confirm"
  , ""
  , "GIVEN b IS A Bid"
  , "GIVETH A Person"
  , "`the bidder of` b MEANS IF b EQUALS `the first bid` THEN `the wholesaler` ELSE `the importer`"
  , ""
  , "GIVEN `appointed` IS A MAYBE Person"
  , "GIVETH A BOOLEAN"
  , "`the importer is never appointed` MEANS NOT (`appointed` EQUALS JUST `the importer`)"
  , ""
  ] <> rules

awardThen :: Text.Text -> [Text.Text]
awardThen next =
  [ ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MUST award b WITHIN 5"
  , "  HENCE " <> next
  ]

-- | @confirmation of@ whoever it is given, which records them.
confirmationRule :: [Text.Text]
confirmationRule =
  [ "GIVEN supplier IS A Person"
  , "GIVETH A DEONTIC Person Act"
  , "`confirmation of` supplier MEANS"
  , "  PARTY buyer MUST confirm WITHIN 10"
  , "  HENCE COMMIT `appointed` IS supplier"
  , "        HENCE FULFILLED"
  ]

-- | The name is an input of the rule.
tenderInputSrc :: Text.Text
tenderInputSrc = tenderSrc (confirmationRule <> awardThen "(`confirmation of` (`the bidder of` b))")

-- | The same, both bids leading to the same words and the same bidder.
tenderSameSrc :: Text.Text
tenderSameSrc = tenderSrc (confirmationRule <> awardThen "(`confirmation of` (`the bidder of` `the first bid`))")

-- | The name is a section @GIVEN@ that a @WITH@ gives another value.
tenderSectionSrc :: Text.Text
tenderSectionSrc = tenderSrc $
  [ "§ `the parties`"
  , "    GIVEN `the supplier` IS A Person TYPICALLY `the wholesaler`"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`supply` MEANS"
  , "  PARTY buyer MUST confirm WITHIN 10"
  , "  HENCE COMMIT `appointed` IS `the supplier`"
  , "        HENCE FULFILLED"
  ] <> awardThen "(`supply` WITH `the supplier` IS (`the bidder of` b))"

-- | The name is a function the rule is given, applied.
tenderFunctionSrc :: Text.Text
tenderFunctionSrc = tenderSrc
  [ "GIVEN pick IS A FUNCTION FROM Bid TO Person"
  , "GIVETH A DEONTIC Person Act"
  , "`confirmation by` pick MEANS"
  , "  PARTY buyer MUST confirm WITHIN 10"
  , "  HENCE COMMIT `appointed` IS (pick `the second bid`)"
  , "        HENCE FULFILLED"
  , ""
  , "GIVEN x IS A Bid"
  , "GIVETH A Person"
  , "`always the wholesaler` x MEANS `the wholesaler`"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MUST award b WITHIN 5"
  , "  HENCE IF b EQUALS `the first bid`"
  , "        THEN (`confirmation by` `always the wholesaler`)"
  , "        ELSE (`confirmation by` `the bidder of`)"
  ]

-- | The name is a deadline: 3 days after one bid, 30 after the other.
tenderDeadlineSrc :: Text.Text
tenderDeadlineSrc = tenderSrc $
  [ "GIVEN b IS A Bid"
  , "GIVETH A NUMBER"
  , "`days of` b MEANS IF b EQUALS `the first bid` THEN 3 ELSE 30"
  , ""
  , "GIVEN days IS A NUMBER"
  , "GIVETH A DEONTIC Person Act"
  , "`confirmation in` days MEANS"
  , "  PARTY buyer MUST confirm WITHIN 100"
  , "  HENCE PARTY buyer MUST confirm WITHIN days"
  ] <> awardThen "(`confirmation in` (`days of` b))"

-- | The name is a field of a record a ledger holds, after the obligations have
-- stopped mentioning it.
tenderRecordSrc :: Text.Text
tenderRecordSrc = tenderSrc $
  [ "DECLARE Slate HAS who IS A Person"
  , ""
  , "GIVEN supplier IS A Person"
  , "GIVETH A DEONTIC Person Act"
  , "`record` supplier MEANS"
  , "  PARTY buyer MUST confirm WITHIN 10"
  , "  HENCE COMMIT `slate` IS (Slate WITH who IS supplier)"
  , "        HENCE PARTY buyer MUST confirm WITHIN 10"
  ] <> awardThen "(`record` (`the bidder of` b))"

-- | The name is read only after a join, which a member's residual writes as
-- @the join@ and no more.
tenderJoinSrc :: Text.Text
tenderJoinSrc = tenderSrc $
  [ "DECLARE Signer IS ONE OF alice, bob"
  , ""
  , "`both signers` MEANS LIST alice, bob"
  , ""
  , "GIVEN supplier IS A Person"
  , "GIVETH A DEONTIC Signer Act"
  , "`signing for` supplier MEANS"
  , "  EVERY t IN `both signers`"
  , "    MUST confirm"
  , "    WITHIN 10"
  , "    ONCE ALL HAVE"
  , "    HENCE COMMIT `appointed` IS supplier"
  , "          HENCE FULFILLED"
  , ""
  , "GIVETH A DEONTIC Signer Act"
  , "`the tender` MEANS"
  , "  PARTY alice MUST award b WITHIN 5"
  , "  HENCE (`signing for` (`the bidder of` b))"
  ]

-- | Two joins with the same members and the same names, and different lines after
-- them: which one a member belongs to is written only in the source.
twoJoinsSrc :: Text.Text
twoJoinsSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, alice, bob"
  , "DECLARE Act IS ONE OF opta, optb, pay"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MAY opta WITHIN 5"
  , "  HENCE (EVERY p IN (LIST alice, bob)"
  , "           MUST pay WITHIN 10"
  , "           ONCE ALL HAVE"
  , "           HENCE COMMIT `x` IS \"chose a\" HENCE FULFILLED)"
  , "  LEST  (PARTY buyer MAY optb WITHIN 5"
  , "         HENCE (EVERY p IN (LIST alice, bob)"
  , "                  MUST pay WITHIN 10"
  , "                  ONCE ALL HAVE"
  , "                  HENCE COMMIT `x` IS \"chose b\" HENCE FULFILLED))"
  , ""
  , "GIVEN `x` IS A MAYBE STRING"
  , "GIVETH A BOOLEAN"
  , "`never b` MEANS NOT (`x` EQUALS JUST \"chose b\")"
  ]

-- | A breached position that still waits on an obligation whose continuation
-- reads a name the run has not worked out: the seller's delivery lapses inside a
-- @RAND@, and the buyer's confirmation is still owed.
pendingSrc :: Text.Text
pendingSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, seller, `the wholesaler`, `the importer`"
  , "DECLARE Bid IS ONE OF `the first bid`, `the second bid`"
  , "DECLARE Act IS ONE OF"
  , "  award HAS winner IS A Bid"
  , "  confirm"
  , "  deliver"
  , ""
  , "GIVEN b IS A Bid"
  , "GIVETH A Person"
  , "`the bidder of` b MEANS IF b EQUALS `the first bid` THEN `the wholesaler` ELSE `the importer`"
  , ""
  , "GIVEN supplier IS A Person"
  , "GIVETH A DEONTIC Person Act"
  , "`confirmation of` supplier MEANS"
  , "  PARTY buyer MUST confirm AFTER 2 WITHIN 10"
  , "  HENCE COMMIT `appointed` IS supplier"
  , "        HENCE FULFILLED"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MUST award b WITHIN 5"
  , "  HENCE ((PARTY seller MUST deliver WITHIN 1 HENCE RECORD `delivered` IS TRUE HENCE FULFILLED)"
  , "         RAND (`confirmation of` (`the bidder of` b)))"
  , ""
  , "GIVEN `appointed` IS A MAYBE Person"
  , "      `delivered` IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`the importer is appointed only after delivery` MEANS"
  , "  (`appointed` EQUALS JUST `the importer`) IMPLIES (`delivered` EQUALS JUST TRUE)"
  ]

-- | A value built up and handed on, never read.
counterSrc :: Text.Text
counterSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer"
  , "DECLARE Act IS ONE OF tick"
  , ""
  , "GIVEN n IS A NUMBER"
  , "GIVETH A DEONTIC Person Act"
  , "`loop` n MEANS"
  , "  PARTY buyer MAY tick WITHIN 5"
  , "  HENCE `loop` (n PLUS 1)"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS `loop` 0"
  ]

-- | A finite roll of twelve, held by name and read by a guard each round.
rollSrc :: Text.Text
rollSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, p1, p2, p3, p4, p5, p6, p7, p8, p9, p10, p11, p12"
  , "DECLARE Act IS ONE OF ping"
  , ""
  , "GIVEN who IS A LIST OF Person"
  , "GIVETH A BOOLEAN"
  , "`has the buyer` who MEANS"
  , "  CONSIDER who"
  , "  WHEN EMPTY THEN FALSE"
  , "  WHEN x FOLLOWED BY rest THEN IF x EQUALS buyer THEN TRUE ELSE `has the buyer` rest"
  , ""
  , "GIVEN who IS A LIST OF Person"
  , "GIVETH A DEONTIC Person Act"
  , "`watch` who MEANS"
  , "  PARTY buyer MAY ping PROVIDED (`has the buyer` who) WITHIN 5"
  , "  HENCE `watch` who"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS `watch` (LIST p1, p2, p3, p4, p5, p6, p7, p8, p9, p10, p11, p12, buyer)"
  ]

-- | Two rules of one name in different sections, reached by different acts (#1167).
sameNameSrc :: Text.Text
sameNameSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, seller"
  , "DECLARE Act IS ONE OF opta, optb, pay"
  , ""
  , "§ `first`"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`pay up` MEANS"
  , "  PARTY buyer MUST pay WITHIN 10"
  , "  HENCE COMMIT `x` IS \"first\" HENCE FULFILLED"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`start a` MEANS"
  , "  PARTY seller MUST pay WITHIN 3"
  , "  HENCE `pay up`"
  , ""
  , "§ `second`"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`pay up` MEANS"
  , "  PARTY buyer MUST pay WITHIN 10"
  , "  HENCE COMMIT `x` IS \"second\" HENCE FULFILLED"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`start b` MEANS"
  , "  PARTY seller MUST pay WITHIN 3"
  , "  HENCE `pay up`"
  , ""
  , "§ `third`"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MAY opta WITHIN 5"
  , "  HENCE `start a`"
  , "  LEST  (PARTY buyer MAY optb WITHIN 5"
  , "         HENCE `start b`)"
  , ""
  , "GIVEN `x` IS A MAYBE STRING"
  , "GIVETH A BOOLEAN"
  , "`never second` MEANS NOT (`x` EQUALS JUST \"second\")"
  ]

-- | A breached position that still waits on an obligation whose continuation differs from its sibling's only in a literal (#1168).
pendingLiteralSrc :: Text.Text
pendingLiteralSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, seller, `the wholesaler`, `the importer`"
  , "DECLARE Bid IS ONE OF `the first bid`, `the second bid`"
  , "DECLARE Act IS ONE OF"
  , "  award HAS winner IS A Bid"
  , "  confirm"
  , "  deliver"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MUST award b WITHIN 5"
  , "  HENCE IF b EQUALS `the first bid`"
  , "        THEN ((PARTY seller MUST deliver WITHIN 1 HENCE RECORD `delivered` IS TRUE HENCE FULFILLED) RAND (PARTY buyer MUST confirm AFTER 2 WITHIN 10 HENCE COMMIT `appointed` IS `the wholesaler` HENCE FULFILLED))"
  , "        ELSE ((PARTY seller MUST deliver WITHIN 1 HENCE RECORD `delivered` IS TRUE HENCE FULFILLED) RAND (PARTY buyer MUST confirm AFTER 2 WITHIN 10 HENCE COMMIT `appointed` IS `the importer` HENCE FULFILLED))"
  , ""
  , "GIVEN `appointed` IS A MAYBE Person"
  , "      `delivered` IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`the importer is appointed only after delivery` MEANS"
  , "  (`appointed` EQUALS JUST `the importer`) IMPLIES (`delivered` EQUALS JUST TRUE)"
  ]

-- | Two numbers a double cannot tell apart (#1169), as a value a rule's deadline-free obligation holds.
ratioSrc :: Text.Text
ratioSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, seller"
  , "DECLARE Kind IS ONE OF `the first kind`, `the second kind`"
  , "DECLARE Act IS ONE OF"
  , "  choose HAS kind IS A Kind"
  , "  confirm"
  , ""
  , "GIVEN k IS A Kind"
  , "GIVETH A NUMBER"
  , "`share of` k MEANS IF k EQUALS `the first kind` THEN 1 / 3 ELSE (1 / 3) PLUS 0.000000000000000000000000000001"
  , ""
  , "GIVEN share IS A NUMBER"
  , "GIVETH A DEONTIC Person Act"
  , "`settle` share MEANS"
  , "  IF share GREATER THAN 0"
  , "  THEN (PARTY buyer MUST confirm WITHIN 10"
  , "        HENCE COMMIT `exact third` IS (share EQUALS (1 / 3))"
  , "              HENCE FULFILLED)"
  , "  ELSE BREACH"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MUST choose k WITHIN 5"
  , "  HENCE (`settle` (`share of` k))"
  , ""
  , "GIVEN `exact third` IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`always an exact third` MEANS NOT (`exact third` EQUALS JUST FALSE)"
  ]

-- | The same two numbers, committed to a ledger cell itself (#1169).
ratioLedgerSrc :: Text.Text
ratioLedgerSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, seller"
  , "DECLARE Kind IS ONE OF `the first kind`, `the second kind`"
  , "DECLARE Act IS ONE OF"
  , "  choose HAS kind IS A Kind"
  , "  confirm"
  , ""
  , "GIVEN k IS A Kind"
  , "GIVETH A NUMBER"
  , "`share of` k MEANS IF k EQUALS `the first kind` THEN 1 / 3 ELSE (1 / 3) PLUS 0.000000000000000000000000000001"
  , ""
  , "GIVEN share IS A NUMBER"
  , "GIVETH A DEONTIC Person Act"
  , "`settle` share MEANS"
  , "  PARTY buyer MUST confirm WITHIN 10"
  , "  HENCE COMMIT `share recorded` IS share"
  , "        HENCE FULFILLED"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MUST choose k WITHIN 5"
  , "  HENCE (`settle` (`share of` k))"
  , ""
  , "GIVEN `share recorded` IS A MAYBE NUMBER"
  , "GIVETH A BOOLEAN"
  , "`not the shifted third` MEANS NOT (`share recorded` EQUALS JUST ((1 / 3) PLUS 0.000000000000000000000000000001))"
  ]

-- | A party written as a record, handed a join: the type and its constructor are spelled alike, and that is no reason to tell two positions apart (#1167).
recordHandoverSrc :: Text.Text
recordHandoverSrc = Text.unlines
  [ "DECLARE Person HAS name IS A STRING"
  , "DECLARE Action IS ONE OF sign, `hand over the keys`"
  , ""
  , "alice MEANS Person OF \"Alice\""
  , "bob MEANS Person OF \"Bob\""
  , "tenants MEANS LIST alice, bob"
  , ""
  , "GIVETH A DEONTIC Person Action"
  , "`the tenancy` MEANS"
  , "  EVERY t IN tenants"
  , "    MUST sign"
  , "    WITHIN 14"
  , "    ONCE ALL HAVE"
  , "    HENCE PARTY (Person OF \"Ms Ng\") MUST `hand over the keys` WITHIN 5"
  , "    LEST BREACH"
  ]

-- | A breached position that still waits on obligations that differ from its sibling's only in a @PROVIDED@ guard (#1168): the waiting line prints the action and not the guard.
pendingGuardSrc :: Text.Text
pendingGuardSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, seller"
  , "DECLARE Level IS ONE OF cheap, dear"
  , "DECLARE Bid IS ONE OF `the first bid`, `the second bid`"
  , "DECLARE Act IS ONE OF"
  , "  award HAS winner IS A Bid"
  , "  confirm HAS level IS A Level"
  , "  deliver"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MUST award b WITHIN 5"
  , "  HENCE IF b EQUALS `the first bid`"
  , "        THEN ((PARTY seller MUST deliver WITHIN 1 HENCE RECORD `delivered` IS TRUE HENCE FULFILLED) RAND (PARTY buyer MUST confirm l PROVIDED l EQUALS cheap AFTER 2 WITHIN 10 HENCE COMMIT `confirmed` IS l HENCE FULFILLED))"
  , "        ELSE ((PARTY seller MUST deliver WITHIN 1 HENCE RECORD `delivered` IS TRUE HENCE FULFILLED) RAND (PARTY buyer MUST confirm l PROVIDED l EQUALS dear AFTER 2 WITHIN 10 HENCE COMMIT `confirmed` IS l HENCE FULFILLED))"
  , ""
  , "GIVEN `confirmed` IS A MAYBE Level"
  , "      `delivered` IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`dear only after delivery` MEANS (`confirmed` EQUALS JUST dear) IMPLIES (`delivered` EQUALS JUST TRUE)"
  ]

-- | Two constructors spelled alike, of two types, committed to one cell by two paths (#1167, in the checker's answer table).
callKeySpellingSrc :: Text.Text
callKeySpellingSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, seller"
  , "DECLARE Act IS ONE OF opta, optb, pay"
  , ""
  , "§ `first`"
  , ""
  , "DECLARE Colour IS ONE OF red, blue"
  , ""
  , "GIVETH A Colour"
  , "`the colour` MEANS red"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`start a` MEANS"
  , "  PARTY seller MUST pay WITHIN 3"
  , "  HENCE COMMIT `tone` IS `the colour` HENCE FULFILLED"
  , ""
  , "§ `second`"
  , ""
  , "DECLARE Shade IS ONE OF red, green"
  , ""
  , "GIVETH A Shade"
  , "`the shade` MEANS red"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`start b` MEANS"
  , "  PARTY seller MUST pay WITHIN 3"
  , "  HENCE COMMIT `tone` IS `the shade` HENCE FULFILLED"
  , ""
  , "GIVEN `tone` IS A MAYBE Shade"
  , "GIVETH A BOOLEAN"
  , "`never shade red` MEANS NOT (`tone` EQUALS JUST red)"
  , ""
  , "§ `third`"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MAY opta WITHIN 5"
  , "  HENCE `start a`"
  , "  LEST  (PARTY buyer MAY optb WITHIN 5"
  , "         HENCE `start b`)"
  ]

-- | A ledger-reading rule with no inputs, its answer a number a double cannot tell apart from another, after the cell it read has been overwritten (#1169). Since legalese/l4-ide#1237 the rule is read again after the overwrite and the state does not keep its answer: the number is in the ledger cell, which the state holds as a number.
keptRatioSrc :: Text.Text
keptRatioSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, seller"
  , "DECLARE Kind IS ONE OF `the first kind`, `the second kind`"
  , "DECLARE Act IS ONE OF"
  , "  choose HAS kind IS A Kind"
  , "  look"
  , "  confirm"
  , ""
  , "GIVEN k IS A Kind"
  , "GIVETH A NUMBER"
  , "`share of` k MEANS IF k EQUALS `the first kind` THEN 1 / 3 ELSE (1 / 3) PLUS 0.000000000000000000000000000001"
  , ""
  , "GIVETH A NUMBER"
  , "`the share` MEANS"
  , "  CONSIDER (RECALL OFFICIAL's `share`)"
  , "  WHEN NOTHING THEN 0"
  , "  WHEN JUST x THEN x"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MUST choose k WITHIN 5"
  , "  HENCE (COMMIT `share` IS (`share of` k)"
  , "         HENCE (PARTY buyer MUST look PROVIDED (`the share` GREATER THAN 0) WITHIN 5"
  , "                HENCE (COMMIT `share` IS 0"
  , "                       HENCE (PARTY buyer MUST confirm WITHIN 10"
  , "                              HENCE (COMMIT `exact third` IS (`the share` EQUALS (1 / 3))"
  , "                                     HENCE FULFILLED)))))"
  , ""
  , "GIVEN `exact third` IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`always an exact third` MEANS NOT (`exact third` EQUALS JUST FALSE)"
  ]

-- | A number a double cannot tell apart from another, read only in the guard of a live obligation (#1169).
guardRatioSrc :: Text.Text
guardRatioSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, seller"
  , "DECLARE Kind IS ONE OF `the first kind`, `the second kind`"
  , "DECLARE Act IS ONE OF"
  , "  choose HAS kind IS A Kind"
  , "  confirm"
  , ""
  , "GIVEN k IS A Kind"
  , "GIVETH A NUMBER"
  , "`share of` k MEANS IF k EQUALS `the first kind` THEN 1 / 3 ELSE (1 / 3) PLUS 0.000000000000000000000000000001"
  , ""
  , "GIVEN share IS A NUMBER"
  , "GIVETH A DEONTIC Person Act"
  , "`settle` share MEANS"
  , "  IF share GREATER THAN 0"
  , "  THEN (PARTY buyer MAY confirm PROVIDED share GREATER THAN (1 / 3) WITHIN 10"
  , "        HENCE COMMIT `confirmed` IS TRUE HENCE FULFILLED)"
  , "  ELSE BREACH"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MUST choose k WITHIN 5"
  , "  HENCE (`settle` (`share of` k))"
  , ""
  , "GIVEN `confirmed` IS A MAYBE BOOLEAN"
  , "GIVETH A BOOLEAN"
  , "`never confirmed` MEANS NOT (`confirmed` EQUALS JUST TRUE)"
  ]

-- | A rule with an alias spelled like a rule of another section (#1167): the alias is a name of the rule too.
akaSrc :: Text.Text
akaSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, seller"
  , "DECLARE Act IS ONE OF opta, optb, pay"
  , ""
  , "§ `first`"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`pay up` AKA `settle` MEANS"
  , "  PARTY buyer MUST pay WITHIN 10"
  , "  HENCE COMMIT `x` IS \"first\" HENCE FULFILLED"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`start a` MEANS"
  , "  PARTY seller MUST pay WITHIN 3"
  , "  HENCE `settle`"
  , ""
  , "§ `second`"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`settle` MEANS"
  , "  PARTY buyer MUST pay WITHIN 10"
  , "  HENCE COMMIT `x` IS \"second\" HENCE FULFILLED"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`start b` MEANS"
  , "  PARTY seller MUST pay WITHIN 3"
  , "  HENCE `settle`"
  , ""
  , "§ `third`"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MAY opta WITHIN 5"
  , "  HENCE `start a`"
  , "  LEST  (PARTY buyer MAY optb WITHIN 5"
  , "         HENCE `start b`)"
  , ""
  , "GIVEN `x` IS A MAYBE STRING"
  , "GIVETH A BOOLEAN"
  , "`never second` MEANS NOT (`x` EQUALS JUST \"second\")"
  ]

-- | A pending obligation whose local the replay forced in one position and not in the other, which mean the same (#1168).
forcedLocalSrc :: Text.Text
forcedLocalSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, seller"
  , "DECLARE Answer IS ONE OF yes, no"
  , "DECLARE Act IS ONE OF"
  , "  choose HAS answer IS A Answer"
  , "  confirm"
  , "  deliver"
  , ""
  , "GIVEN chosen IS A NUMBER"
  , "GIVETH A DEONTIC Person Act"
  , "`rest` chosen MEANS"
  , "  (PARTY seller MUST deliver WITHIN 1 HENCE FULFILLED)"
  , "  RAND (PARTY buyer MUST confirm PROVIDED chosen GREATER THAN 3 AFTER 2 WITHIN 10 HENCE FULFILLED)"
  , ""
  , "GIVEN chosen IS A NUMBER"
  , "GIVETH A DEONTIC Person Act"
  , "`settle` chosen MEANS"
  , "  PARTY buyer MUST choose a WITHIN 5"
  , "  HENCE IF (a EQUALS yes) AND (chosen GREATER THAN 0) THEN `rest` chosen ELSE `rest` chosen"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS `settle` 5"
  ]

-- | One rule used for two parties in one RAND (#1170).
twicePartiesSrc :: Text.Text
twicePartiesSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF alice, bob"
  , "DECLARE Act IS ONE OF deliver"
  , ""
  , "GIVEN who IS AN Actor"
  , "GIVETH A DEONTIC Actor Act"
  , "`delivery by` who MEANS PARTY who MUST deliver WITHIN 10"
  , ""
  , "GIVETH A DEONTIC Actor Act"
  , "`both deliver` MEANS `delivery by` alice RAND `delivery by` bob"
  , ""
  , "GIVETH A DEONTIC Actor Act"
  , "`both deliver bob first` MEANS `delivery by` bob RAND `delivery by` alice"
  , ""
  , "GIVETH A DEONTIC Actor Act"
  , "`both deliver written out` MEANS"
  , "  (PARTY alice MUST deliver WITHIN 10) RAND (PARTY bob MUST deliver WITHIN 10)"
  ]

-- | The same, with a window that opens later (#1170).
twiceWindowSrc :: Text.Text
twiceWindowSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF alice, bob"
  , "DECLARE Act IS ONE OF deliver"
  , ""
  , "GIVEN who IS AN Actor"
  , "GIVETH A DEONTIC Actor Act"
  , "`delivery by` who MEANS PARTY who MUST deliver AFTER 5 WITHIN 10"
  , ""
  , "GIVETH A DEONTIC Actor Act"
  , "`both deliver` MEANS `delivery by` alice RAND `delivery by` bob"
  , ""
  , "GIVETH A DEONTIC Actor Act"
  , "`both deliver written out` MEANS"
  , "  (PARTY alice MUST deliver AFTER 5 WITHIN 10) RAND (PARTY bob MUST deliver AFTER 5 WITHIN 10)"
  ]

-- | One rule used for two parties, each delivery recorded in a cell: "alice delivers before bob" (#1170).
twiceRecordedSrc :: Text.Text
twiceRecordedSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF alice, bob"
  , "DECLARE Act IS ONE OF deliver"
  , ""
  , "GIVEN who IS AN Actor"
  , "GIVETH A DEONTIC Actor Act"
  , "`delivery by` who MEANS"
  , "  PARTY who MUST deliver WITHIN 10"
  , "  HENCE COMMIT `delivered` IS who"
  , "        HENCE FULFILLED"
  , ""
  , "GIVETH A DEONTIC Actor Act"
  , "`both deliver` MEANS `delivery by` alice RAND `delivery by` bob"
  , ""
  , "GIVEN who IS AN Actor"
  , "      history IS A LIST OF Actor"
  , "GIVETH A BOOLEAN"
  , "`was recorded` who history MEANS"
  , "  CONSIDER history"
  , "  WHEN EMPTY THEN FALSE"
  , "  WHEN x FOLLOWED BY rest THEN IF x EQUALS who THEN TRUE ELSE `was recorded` who rest"
  , ""
  , "GIVEN `delivered` IS A LIST OF Actor"
  , "GIVETH A BOOLEAN"
  , "`alice first` MEANS"
  , "  NOT (`was recorded` bob `delivered` AND NOT (`was recorded` alice `delivered`))"
  ]

-- | One rule used for two parties whose deadlines differ and print alike (the @IF@ forces the anchor @d@, so the explorer can read it), and what a delivery starts is handed in (#1170).
twiceTiedSrc :: Text.Text
twiceTiedSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF alice, bob, carol"
  , "DECLARE Act IS ONE OF deliver, pay"
  , ""
  , "GIVEN who IS AN Actor"
  , "      d IS A NUMBER"
  , "      k IS A DEONTIC Actor Act"
  , "GIVETH A DEONTIC Actor Act"
  , "`delivery from` who d k MEANS"
  , "  IF d GREATER THAN 0"
  , "  THEN PARTY who MUST deliver WITHIN 3 OF d"
  , "       HENCE k"
  , "       LEST FULFILLED"
  , "  ELSE FULFILLED"
  , ""
  , "-- bob's use is due at 8 and alice's at 5; alice's delivery starts carol's payment, due 5 later,"
  , "-- so alice delivering at 3 puts carol's deadline on bob's"
  , "GIVETH A DEONTIC Actor Act"
  , "`tie used` MEANS"
  , "       `delivery from` bob 5 FULFILLED"
  , "  RAND `delivery from` alice 2 (PARTY carol MUST pay WITHIN 5)"
  , ""
  , "GIVETH A DEONTIC Actor Act"
  , "`tie used, alice first` MEANS"
  , "       `delivery from` alice 2 (PARTY carol MUST pay WITHIN 5)"
  , "  RAND `delivery from` bob 5 FULFILLED"
  , ""
  , "GIVETH A DEONTIC Actor Act"
  , "`tie written` MEANS"
  , "       (PARTY bob MUST deliver WITHIN 3 OF 5 HENCE FULFILLED LEST FULFILLED)"
  , "  RAND (PARTY alice MUST deliver WITHIN 3 OF 2 HENCE (PARTY carol MUST pay WITHIN 5) LEST FULFILLED)"
  ]

-- | A contract held by name that is breached, handed round.
heldBreachSrc :: Text.Text
heldBreachSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, seller"
  , "DECLARE Act IS ONE OF pay"
  , ""
  , "GIVEN penalty IS A DEONTIC Person Act"
  , "GIVETH A DEONTIC Person Act"
  , "`loop` penalty MEANS"
  , "  penalty ROR (PARTY buyer MAY pay WITHIN 5 HENCE `loop` penalty)"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS `loop` (BREACH BY seller)"
  ]

-- | Nullary constructors that reach one position written two ways.
sameWordsSrc :: Text.Text
sameWordsSrc = Text.unlines
  [ "DECLARE Person IS ONE OF buyer, `the wholesaler`"
  , "DECLARE Kind IS ONE OF `the first kind`, `the second kind`"
  , "DECLARE Act IS ONE OF"
  , "  choose HAS kind IS A Kind"
  , "  confirm"
  , ""
  , "GIVEN p IS A Person"
  , "GIVETH A Person"
  , "`same` p MEANS p"
  , ""
  , "GIVEN t IS A Person"
  , "GIVETH A DEONTIC Person Act"
  , "`hold` t MEANS"
  , "  PARTY buyer MUST confirm WITHIN 10"
  , "  HENCE COMMIT `appointed` IS t"
  , "        HENCE FULFILLED"
  , ""
  , "GIVEN k IS A Kind"
  , "      s IS A Person"
  , "GIVETH A DEONTIC Person Act"
  , "`begin` k s MEANS"
  , "  IF k EQUALS `the second kind`"
  , "  THEN `hold` (`same` s)"
  , "  ELSE `hold` (`same` s)"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MUST choose k WITHIN 5"
  , "  HENCE (`begin` k x"
  , "         WHERE x MEANS `the wholesaler`)"
  ]

-- | A join followed by an act with its own deadline, and no name to tell two
-- positions apart.
handoverSrc :: Text.Text
handoverSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF Landlord, alice, bob"
  , "DECLARE Action IS ONE OF sign, `hand over the keys`"
  , ""
  , "tenants MEANS LIST alice, bob"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`the tenancy` MEANS"
  , "  EVERY t IN tenants"
  , "    MUST sign"
  , "    WITHIN 14"
  , "    ONCE ALL HAVE"
  , "    HENCE PARTY Landlord MUST `hand over the keys` WITHIN 5"
  , "    LEST BREACH"
  ]

-- | An input nothing works out, handed on to the next round of a contract that
-- comes back to itself.
handedOnSrc :: Text.Text
handedOnSrc = tenderSrc
  [ "GIVEN supplier IS A Person"
  , "GIVETH A DEONTIC Person Act"
  , "`rounds` supplier MEANS"
  , "  PARTY buyer MAY confirm WITHIN 10"
  , "  HENCE (`rounds` supplier)"
  , "  LEST COMMIT `appointed` IS supplier"
  , "       HENCE FULFILLED"
  , ""
  , "GIVETH A DEONTIC Person Act"
  , "`the tender` MEANS"
  , "  PARTY buyer MUST award b WITHIN 5"
  , "  HENCE (`rounds` (`the bidder of` b))"
  ]

-- | Where each award leads from the outset.
afterAwards :: Graph -> [Int]
afterAwards g = [ t.tnTo | t <- g.gTransitions, t.tnFrom == 0, "DOES award" `Text.isInfixOf` t.tnLabel ]

-- | The differential the issue asks for: follow every walk of the graph up to
-- this many edges, replay its events on the evaluator, and say which end with
-- a ledger other than the one the graph gives the state they end in.
walksThatDisagree :: Text.Text -> Graph -> Int -> IO [[Text.Text]]
walksThatDisagree src g depth = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  r <- case checkWithImports (vfsFromList []) src of
    Left errs -> fail ("typecheck failed: " <> show errs)
    Right r -> pure r
  let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}
      walks 0 _ = [[]]
      walks n i =
        [] : [ (t, ev) : rest
             | t <- g.gTransitions, t.tnFrom == i
             , Just ev <- [Map.lookup (t.tnFrom, t.tnLabel, t.tnTo) g.gEdgeEvents]
             , rest <- walks (n - 1 :: Int) t.tnTo ]
      cells store = [ prettyLayout v | Assign _ v _ <- toList store.officialLedger ]
  fmap concat $ forM [ w | w@(_ : _) <- walks depth 0 ] \ walk -> do
    let end = (fst (last walk)).tnTo
    mpos <- replayPath rig g.gStart (map snd walk)
    pure [ map ((.tnLabel) . fst) walk
         | pos <- maybe [] pure mpos, s <- g.gStates, s.snId == end
         , cells pos.posResult.ledger /= cells s.snStore ]

-- | A day fixed at the outset held beside a fresh countdown, after an act whose
-- instant decides how the two stand (#1088).
anchorBesideSrc :: Text.Text
anchorBesideSrc = Text.unlines
  [ "DECLARE Party IS ONE OF Pat, Cleo, Sam"
  , "DECLARE Act IS ONE OF tell, pay, file, sell"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`anchorbeside` MEANS"
  , "  PARTY Pat MAY tell WITHIN 20"
  , "    HENCE     (PARTY Cleo MAY pay WITHIN 5 LEST (PARTY Cleo MAY file WITHIN 3))"
  , "         RAND (PARTY Sam MAY sell WITHIN 10 OF 0)"
  ]

-- | A day fixed at the outset that comes into force only when a countdown
-- lapses, after an act whose instant moves that countdown (#1088).
lapseDaySrc :: Text.Text
lapseDaySrc = Text.unlines
  [ "DECLARE Party IS ONE OF Post, Clerk, Body"
  , "DECLARE Act IS ONE OF deliver, file, pay"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`ticktrap` MEANS"
  , "  PARTY Post MAY deliver WITHIN 40"
  , "    HENCE PARTY Clerk MUST file WITHIN 5 HENCE FULFILLED"
  , "      LEST (PARTY Body MUST pay WITHIN 20 OF 0 HENCE FULFILLED LEST BREACH BY Body)"
  , "           RAND (PARTY Body SHANT pay WITHIN 3 HENCE FULFILLED LEST BREACH BY Body)"
  ]

-- | 'besideSrc' with the Body's day written from the arming of the delivery's
-- obligation, which is the outset (#1088).
besideArmSrc :: Text.Text
besideArmSrc = Text.replace "`beside`" "`besidearm`" (Text.replace "WITHIN 30 OF 0" "WITHIN 30 OF THE ARMING" besideSrc)

-- | Only the answer's opening is written against the outset. Its deadline
-- counts from that opening, so it is day 30, and the position the delivery is
-- made from is first reached after day 20 (#1088).
lateOpenSrc :: Text.Text
lateOpenSrc = Text.unlines
  [ "DECLARE Party IS ONE OF Registrar, Post, Body, Clerk"
  , "DECLARE Act IS ONE OF register, deliver, answer, file"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`filing` MEANS"
  , "  PARTY Clerk MUST file WITHIN 5"
  , "    HENCE `filing`"
  , "    LEST BREACH BY Clerk"
  , ""
  , "GIVETH A DEONTIC Party Act"
  , "`lateopen` MEANS"
  , "  PARTY Registrar MUST register AFTER 21 OF 0 WITHIN 3"
  , "    HENCE `filing`"
  , "          RAND (PARTY Post DO deliver"
  , "                  HENCE PARTY Body MUST answer AFTER 20 OF 0 WITHIN 10 LEST BREACH BY Body)"
  , "    LEST BREACH BY Registrar"
  ]

-- | The entry for positions merged although they differ (#1088).
mergedClocks :: Graph -> [UntriedNote]
mergedClocks g = [ n | n <- g.gCoverage.cvUntried, n.unWhat == "positions that differ only in the clock" ]

-- | Complete but for the norms armed behind a breach and the positions merged
-- although they differ.
completeBesidesUnreadAndMerged :: Graph -> Bool
completeBesidesUnreadAndMerged g =
  besidesUnread g == mergedClocks g && null g.gCoverage.cvRefused && null g.gCoverage.cvStops && g.gCoverage.cvBeyondClock == 0

-- | Complete but for the norms armed behind a breach.
completeBesidesUnread :: Graph -> Bool
completeBesidesUnread g = null (besidesUnread g) && null g.gCoverage.cvRefused && null g.gCoverage.cvStops && g.gCoverage.cvBeyondClock == 0

hasUnread :: Graph -> Bool
hasUnread g = length (besidesUnread g) /= length g.gCoverage.cvUntried

hasFraction :: Text.Text -> Bool
hasFraction t = or [ isDigit' a && b == '.' && isDigit' c | (a, b, c) <- zip3 s (drop 1 s) (drop 2 s) ]
  where
    s = Text.unpack t
    isDigit' ch = ch >= '0' && ch <= '9'

-- | Every text a graph shows: labels, residuals and the events of paths.
graphTexts :: Graph -> [Text.Text]
graphTexts g = [ t.tnLabel | t <- g.gTransitions ]
  <> [ s.snResidual | s <- g.gStates ]
  <> concat [ s.snEvents | s <- g.gStates ]

spec :: Spec
spec = describe "l4 explore" do
  describe "1. a whole-action variable is enumerated; a NUMBER constructor is refused by name" do
    it "explores tap TRUE, tap FALSE and stop, refuses pay naming its field, and is not complete" do
      g <- exploreSrc machineSrc "machine" defaultExploreOptions []
      counts g `shouldBe` (2, 5)
      labels g `shouldBe`
        [ (0, "PARTY W DOES tap OF TRUE", 0)
        , (0, "PARTY W DOES tap OF FALSE", 0)
        , (0, "PARTY W DOES stop", 1)
        , (0, "time passes the deadline 10 (WAITUNTIL 11)", 1)
        , (1, "terminal", 1)
        ]
      case g.gCoverage.cvRefused of
        [r] -> do
          (r.rfVariable, r.rfType, r.rfWhole, r.rfConstructor) `shouldBe` ("act", "Move", True, Just "pay")
          r.rfReason `shouldBe` "its field `amount` is a NUMBER, and a NUMBER has no finite set of values"
        other -> expectationFailure ("expected one refusal, got " <> show other)
      coverageComplete g.gCoverage `shouldBe` False
      coverageLine g.gCoverage `shouldSatisfy` Text.isInfixOf "REFUSED 1: `act` of type Move, constructor `pay`"

  describe "2. ticks, terminal states and the clock bound" do
    it "the FULFILLED state is terminal, with one self-loop, and is marked so" do
      g <- exploreSrc machineSrc "machine" defaultExploreOptions []
      [ s.snId | s <- g.gStates, s.snTerminal ] `shouldBe` [1]
      [ t | t <- g.gTransitions, t.tnKind == EdgeTerminal ] `shouldBe` [MkTransition 1 "terminal" 1 EdgeTerminal]
    it "--until 10 does not take the tick to 11, counts it, and still ends at FULFILLED by stop" do
      g <- exploreSrc machineSrc "machine" defaultExploreOptions {eoUntil = Just 10} []
      counts g `shouldBe` (2, 4)
      g.gCoverage.cvBeyondClock `shouldBe` 1
      [ t | t <- g.gTransitions, t.tnKind == EdgeTick ] `shouldBe` []

  describe "3. an operand variable is enumerated from its field type" do
    it "lists the four Orders whose size is not custom, and names custom as the constructor refused" do
      g <- exploreSrc ordersSrc "a placing" defaultExploreOptions []
      counts g `shouldBe` (2, 6)
      [ l | (_, l, _) <- labels g, "place" `Text.isInfixOf` l ] `shouldBe`
        [ "PARTY W DOES place OF (Order OF small, TRUE)"
        , "PARTY W DOES place OF (Order OF small, FALSE)"
        , "PARTY W DOES place OF (Order OF large, TRUE)"
        , "PARTY W DOES place OF (Order OF large, FALSE)"
        ]
      case g.gCoverage.cvRefused of
        [r] -> do
          (r.rfVariable, r.rfType, r.rfWhole, r.rfConstructor) `shouldBe` ("o", "Order", False, Just "custom")
          r.rfReason `shouldBe` "it sits in `size` of `Order`, and its field `width` is a NUMBER, and a NUMBER has no finite set of values"
        other -> expectationFailure ("expected one refusal, got " <> show other)
    it "refuses an operand that is itself a NUMBER, naming the action's constructor, and explores nothing in its place" do
      g <- exploreSrc ordersSrc "a quote" defaultExploreOptions []
      [ l | (_, l, _) <- labels g, "quote" `Text.isInfixOf` l ] `shouldBe` []
      case g.gCoverage.cvRefused of
        [r] -> (r.rfVariable, r.rfType, r.rfWhole, r.rfConstructor) `shouldBe` ("p", "NUMBER", False, Just "quote")
        other -> expectationFailure ("expected one refusal, got " <> show other)

  describe "4. the ledger in the state" do
    it "a cell read by RECALL keeps its latest entry: three positions and their FULFILLED twins; the write-only cell is named" do
      g <- exploreSrc (switchSrc "RECALL" "A MAYBE BOOLEAN") "switch" defaultExploreOptions []
      counts g `shouldBe` (6, 12)
      coverageComplete g.gCoverage `shouldBe` True
      g.gCoverage.cvDropped `shouldBe` [("W", "log")]
      [ (c.lcCell, c.lcKeep, c.lcValues) | s <- take 3 g.gStates, c <- s.snLedger ] `shouldBe`
        [ ("light", KeptLatest, ["TRUE"]), ("light", KeptLatest, ["FALSE"]) ]
    -- NORM-LOG-SPEC N18: a property is asked of what a plain RECALL sees, so
    -- the record a dropped ROR side made is not there once the choice settles
    it "a property reads a cell as a plain RECALL does, without what a dropped ROR side wrote (N18)" $ do
      let src = Text.unlines
            [ "DECLARE Who IS ONE OF P, Q"
            , "DECLARE Move IS ONE OF x, y"
            , ""
            , "GIVEN m IS A MAYBE BOOLEAN"
            , "GIVETH A BOOLEAN"
            , "`m is unset` MEANS"
            , "    CONSIDER m"
            , "    WHEN NOTHING THEN TRUE"
            , "    WHEN JUST b THEN FALSE"
            , ""
            , "GIVETH A DEONTIC Who Move"
            , "`choice` MEANS"
            , "    (COMMIT `m` IS TRUE HENCE PARTY P MUST x WITHIN 10)"
            , "    ROR"
            , "    (PARTY Q MUST y WITHIN 10)"
            ]
      -- the record is made as the left side is armed, so it can only be
      -- unset in a position after the right side has won
      (_, rs) <- checkSrc src "choice" defaultExploreOptions Nothing [ask Reachable "m is unset"]
      map reasonOf rs `shouldBe` ["reached"]

    it "a cell read by RECALL ALL keeps its whole history, which never closes here: the depth bound stops it and says so" do
      g <- exploreSrc (switchSrc "RECALL ALL" "A LIST OF BOOLEAN") "switch" defaultExploreOptions {eoMaxDepth = 3} []
      -- depth 3 holds 12 states: 8 still switching, which the bound cut,
      -- and 4 FULFILLED ones, which have nothing to cut and are terminal
      g.gCoverage.cvStops `shouldBe` [StopDepth 3 8]
      length [ () | s <- g.gStates, s.snDepth == 3, s.snTerminal ] `shouldBe` 4
      coverageComplete g.gCoverage `shouldBe` False
      coverageLine g.gCoverage `shouldSatisfy` Text.isInfixOf "frontier NOT exhausted: 8 states with a visit at the depth bound 3 not expanded"
    it "a cell kept by request is no longer dropped, and splits the states it tells apart" do
      g <- exploreSrc (switchSrc "RECALL" "A MAYBE BOOLEAN") "switch" defaultExploreOptions [("log", False)]
      counts g `shouldBe` (8, 16)
      g.gCoverage.cvDropped `shouldBe` []

  describe "5. a ledger-reading rule with no inputs is read again once the ledger has changed, and the state keeps its first answer only if the rule records too" do
    it "note-then-peek and peek-then-note reach one residual and one ledger, and are one state" do
      g <- exploreSrc cachedSrc "c" defaultExploreOptions {eoUntil = Just 10} []
      -- s0 the outset; s1 note (never asked); s2 peek (NOTHING); s3 peek
      -- then note. Until legalese/l4-ide#1237 the evaluator kept the first
      -- answer, so from s1 peek was passed over and from s3 it was taken:
      -- merged, they would have been one state with two behaviours. The
      -- evaluator now reads the rule again after the note, so peek is passed
      -- over from both, the explorer does not key a state on the answer of a
      -- rule that only reads, and the states after a note are one (s1 and s3).
      (counts g, g.gCoverage.cvPassedOver, length [ () | s <- g.gStates, [ c.lcValues | c <- s.snLedger ] == [["TRUE"]] ]) `shouldBe` ((2, 3), 1, 1)

    it "a rule that records too is worked out once, and the state keeps its first answer: note-then-peek and peek-then-note are two states" do
      g <- exploreSrc cachedRecordingSrc "c" defaultExploreOptions {eoUntil = Just 10} []
      -- the same graph with `noted` also committing `seen`: its force writes,
      -- so the evaluator caches its first answer for good (NOTHING after
      -- peek), peek is allowed again from s3 and passed over from s1, and the
      -- two have different futures
      (counts g, g.gCoverage.cvPassedOver, length [ () | s <- g.gStates, [ c.lcValues | c <- s.snLedger ] == [["TRUE"]] ]) `shouldBe` ((4, 7), 1, 2)

  describe "6. the in-process checker" do
    let late = lateSrc "FULFILLED"
    it "answers each class: the counterexample is the tick past the deadline, printed as a runnable #TRACE" do
      (g, rs) <- checkSrc late "late" defaultExploreOptions (Just (sourceReplayOf late))
        [ ask Always "nothing missed", ask Reachable "something missed", ask Reachable "missed falsely"
        , ask Stays "nothing missed", ask Always "never missed falsely", ask Eventually "something missed" ]
      counts g `shouldBe` (3, 4)
      verdicts rs `shouldBe` ["violated", "holds", "violated", "violated", "holds", "unknown"]
      [always, _, unreachable, stays, _, liveness] <- pure rs
      reasonOf unreachable `shouldBe` "no state of the 3 states explored satisfies it"
      reasonOf liveness `shouldBe` livenessUnknown
      case pathOf always of
        Nothing -> expectationFailure "no counterexample"
        Just p -> traceText g.gStart "c" p.ptEvents `shouldBe` Text.unlines
          [ "-- c", "#TRACE late AT 0 WITH", "    (WAITUNTIL OF 11)" ]
      -- the step leaves the outset: its path is the tick alone
      fmap (\ p -> (p.ptState, p.ptStep, length p.ptEvents)) (pathOf stays) `shouldBe` Just (0, True, 1)
      reasonOf stays `shouldSatisfy` Text.isInfixOf "it holds at the outset, and the first event takes it away"

    it "the printed #TRACE, run as source, leaves `missed` as the replay did" do
      (g, rs) <- checkSrc late "late" defaultExploreOptions Nothing [ask Always "nothing missed"]
      [r] <- pure rs
      p <- maybe (fail "no counterexample") pure (pathOf r)
      sourceReplayOf late (traceText g.gStart "c" p.ptEvents) >>= \ case
        Left why -> expectationFailure (Text.unpack why)
        Right store -> decisionArgsText store `shouldReturn` ["JUST OF TRUE"]

    it "a source replay that disagrees with the in-process one is caught: unknown, the path kept, not printed as a counterexample" do
      (_, rs) <- checkSrc late "late" defaultExploreOptions (Just (\ _ -> pure (Right emptyStore))) [ask Always "nothing missed"]
      [r] <- pure rs
      verdicts rs `shouldBe` ["unknown"]
      reasonOf r `shouldSatisfy` Text.isInfixOf "the printed #TRACE, run as source, gives the property NOTHING where the replay gives it JUST OF TRUE"
      fmap (length . (.ptEvents)) (pathOf r) `shouldBe` Just 1

    it "holds becomes unknown when the exploration is incomplete; a violation found is still one, here at the outset" do
      (_, rs) <- checkSrc late "late" defaultExploreOptions {eoMaxDepth = 0} (Just (sourceReplayOf late))
        [ask Always "nothing missed", ask Reachable "something missed", ask Always "something missed"]
      verdicts rs `shouldBe` ["unknown", "unknown", "violated"]
      [incomplete, _, outset] <- pure rs
      reasonOf incomplete `shouldSatisfy` Text.isInfixOf "the exploration was not complete"
      fmap (length . (.ptEvents)) (pathOf outset) `shouldBe` Just 0

    it "a cell found in two ledgers across the states is not guessed between: unknown" do
      let twoLedgers = lateSrc "RECORD `missed` IS FALSE HENCE FULFILLED"
      (_, rs) <- checkSrc twoLedgers "late" defaultExploreOptions Nothing [ask Always "nothing missed"]
      [r] <- pure rs
      verdicts rs `shouldBe` ["unknown"]
      reasonOf r `shouldSatisfy` Text.isInfixOf "is in more than one ledger across the states explored (W's, OFFICIAL's)"

    it "a state explored without the property's cell kept is not labelled: unknown, never a guess from the first position" do
      -- nothing RECALLs `missed` and nothing keeps it: `go` (nothing missed)
      -- and the tick (missed) reach one FULFILLED state, first by `go`, so
      -- labelled from that position the property would hold
      (g, rs) <- uncheckedSrc lateNoRecall "nothing missed"
      counts g `shouldBe` (2, 3)
      [res] <- pure rs
      verdicts rs `shouldBe` ["unknown"]
      reasonOf res `shouldSatisfy` Text.isInfixOf "the cell `missed` was not kept in the state, so positions merged"

    it "nor when the cell was kept as its latest entry and the input reads its whole history" do
      (_, rs) <- uncheckedSrc late "a list of misses"
      [res] <- pure rs
      verdicts rs `shouldBe` ["unknown"]
      reasonOf res `shouldSatisfy` Text.isInfixOf "the cell `missed` was not kept in the state whole, only its latest entry"

    it "refuses, by name, a property that could not mean the same at every state" do
      let refusal rq = resolveIn late rq >>= either pure (const (fail "not refused"))
      refusal (ask Always "reads itself") >>= (`shouldSatisfy` Text.isInfixOf "reads a ledger itself")
      refusal (ask Always "reads through another") >>= (`shouldSatisfy` Text.isInfixOf "reads a ledger itself")
      refusal (ask Always "no inputs") >>= (`shouldSatisfy` Text.isInfixOf "takes no inputs")
      refusal (ask Always "a move") >>= (`shouldSatisfy` Text.isInfixOf "the input `m` of `a move` is a Move")
      refusal (ask Always "a number") >>= (`shouldSatisfy` Text.isInfixOf "gives a NUMBER, not a BOOLEAN")
      refusal (ask Always "no such rule") >>= (`shouldSatisfy` Text.isInfixOf "no rule named `no such rule`")
      refusal (MkRequest Always "nothing missed" (Just "something missed")) >>= (`shouldSatisfy` Text.isInfixOf "is for an eventually property")
      resolveIn late (ask Always "`nothing missed`") `shouldReturn` Right ()

  describe "7. the cells a run keeps for its observers (§4.1)" do
    let typoSrc = lateSrc "FULFILLED" <> Text.unlines
          [ ""
          , "GIVEN misssed IS A MAYBE BOOLEAN"
          , "GIVETH A BOOLEAN"
          , "`a typo` MEANS TRUE"
          ]
        modulesOf = do
          r <- either (fail . show) pure (checkWithImports (vfsFromList []) typoSrc)
          pure (r, \ n -> either (fail . Text.unpack) pure (resolveProperty r.tcdEntityInfo [r.tcdModule] (ask Always n)))

    it "lists an input named for a cell nothing writes, once, and neither a written cell nor an exempted one" do
      (_, propOf) <- modulesOf
      typo <- propOf "a typo"
      fine <- propOf "nothing missed"
      unwrittenInputs [] [typo, fine, typo] `shouldBe` [("always `a typo`", "misssed")]
      unwrittenInputs ["misssed"] [typo, fine] `shouldBe` []
      -- an exemption lifts the cell it names and no other
      unwrittenInputs ["missed"] [typo, fine] `shouldBe` [("always `a typo`", "misssed")]

    it "keeps, for an emitted model, the written cells of every property-shaped rule, and passes over the rest" do
      (r, _) <- modulesOf
      -- `missed` is written; `misssed` is not, so it is not kept; `m` is a
      -- Move, `no inputs` has none and `reads itself` reads a ledger, so
      -- none of those is a property
      sort (nub (allPropertyCells r.tcdEntityInfo [r.tcdModule])) `shouldBe` [("missed", False), ("missed", True)]

  describe "8. the instants an act is tried at (#1081)" do
    let regions = defaultExploreOptions
        grid1 = defaultExploreOptions {eoTime = Grid 1}
        -- every position the evaluator reaches, up to the time abstraction,
        -- is in the graph
        holdsEvery name src opts until' depth horizon = it name do
          (rig, sites, start) <- setupSrc src (contractOf src)
          let o = opts {eoUntil = until'}
          ex <- newExplorer o sites rig start
          g <- explore o sites rig start >>= either (fail . Text.unpack) pure
          (wantSigs, wantKeys) <- enumerated ex depth horizon
          (haveSigs, haveKeys) <- graphViews ex g
          -- a graph that names a norm armed behind a breach says it cannot
          -- hold what follows it; then what it owes is to say so
          if hasUnread g
            then coverageComplete g.gCoverage `shouldBe` False
            else case o.eoTime of
              Regions -> Set.toList (wantSigs `Set.difference` haveSigs) `shouldBe` []
              Grid _  -> Set.toList (wantKeys `Set.difference` haveKeys) `shouldBe` []
        -- what the oracle finds missing from the graph, and whether the graph
        -- says it is complete
        auditOf name src opts until' depth horizon = do
          (rig, sites, start) <- setupSrc src name
          let o = opts {eoUntil = until'}
          ex <- newExplorer o sites rig start
          g <- explore o sites rig start >>= either (fail . Text.unpack) pure
          (wantSigs, _) <- enumerated ex depth horizon
          (haveSigs, _) <- graphViews ex g
          pure (Set.toList (wantSigs `Set.difference` haveSigs), g)
        -- the property the coverage line exists for: when it says nothing is
        -- untried, nothing is missing
        honest name src opts until' depth horizon = it ("never says complete with a position missing: " <> name) do
          (missing, g) <- auditOf (contractOf src) src opts until' depth horizon
          if coverageComplete g.gCoverage then missing `shouldBe` [] else pure ()
        contractOf src
          | "`clocks`" `Text.isInfixOf` src = "clocks"
          | "`adjacent`" `Text.isInfixOf` src = "adjacent"
          | "`half`" `Text.isInfixOf` src = "half"
          | "`room`" `Text.isInfixOf` src = "room"
          | "`anchored`" `Text.isInfixOf` src = "anchored"
          | "`cascade`" `Text.isInfixOf` src = "cascade"
          | "`lapsed`" `Text.isInfixOf` src = "lapsed"
          | "`own`" `Text.isInfixOf` src = "own"
          | "`succ4`" `Text.isInfixOf` src = "succ4"
          | "`succ2`" `Text.isInfixOf` src = "succ2"
          | "`fam`" `Text.isInfixOf` src = "fam"
          | "`lapsef`" `Text.isInfixOf` src = "lapsef"
          | "`rc`" `Text.isInfixOf` src = "rc"
          | "`sold`" `Text.isInfixOf` src = "sold"
          | "`resold`" `Text.isInfixOf` src = "resold"
          | "`invoiced`" `Text.isInfixOf` src = "invoiced"
          | "`remerged`" `Text.isInfixOf` src = "remerged"
          | "`late`" `Text.isInfixOf` src = "late"
          | "`latewindow`" `Text.isInfixOf` src = "latewindow"
          | otherwise = "deal"
        clocks = clocksSrc 3 5 7
        wide = clocksSrc 8 10 15
        -- the whole-instant pairs of the position in which the two
        -- deadlines fall together
        together g = [ s.snId | s <- g.gStates, "MUST b WITHIN 5 HENCE" `Text.isInfixOf` s.snResidual, "MUST c WITHIN 5 HENCE" `Text.isInfixOf` s.snResidual ]

    describe "regions: the graph holds every position the evaluator reaches, up to the time abstraction" do
      holdsEvery "two clocks, where the act that starts b meets Q's deadline at 2" clocks regions Nothing 3 3
      holdsEvery "two clocks with wide gaps, so the scheme does not try every instant" wide regions Nothing 2 3
      holdsEvery "a window that opens at 3 and closes at 5" windowSrc regions Nothing 2 3
      holdsEvery "a window that opens at 3 and never closes, bounded at 10" openSrc regions (Just 10) 1 10
      -- the review of the first pass (2026-11-22)
      holdsEvery "with --chains: a tie that a LATER act's offset puts in reach (u at 5 puts V on R, and only if a was done at 2 or later)" roomSrc regions {eoChains = True} Nothing 2 5
      holdsEvery "deadlines that are fixed in absolute time and that only the successor holds (OF THE ARMING)" anchoredSrc regions Nothing 2 3
      holdsEvery "two fixed deadlines and one offset (the review's cascade): no chain, so nothing is missing and nothing is said" (cascadeSrc 8 10 4) regions Nothing 2 11
      -- legalese/l4-ide#1085: with no live deadline and no --until, the region past
      -- the last tie has no tick to carry an act into it
      holdsEvery "an act with no deadline, past a deadline that only its successor holds" successorHeldSrc regions Nothing 2 40
      holdsEvery "the same, for a window that opens at 3" successorHeldWindowSrc regions Nothing 2 40

    describe "a deadline that only the successor holds, with no --until (#1085)" do
      it "the graph holds the position from which every move ends in breach" do
        g <- exploreSrc successorHeldSrc "late" regions []
        let breached = Set.fromList [ s.snId | s <- g.gStates, isJust s.snBlame ]
            movesFrom i = [ t.tnTo | t <- g.gTransitions, t.tnFrom == i, t.tnKind /= EdgeTerminal ]
            trapped = [ s.snId | s <- g.gStates, Set.notMember s.snId breached
                      , let next = movesFrom s.snId, not (null next), all (`Set.member` breached) next ]
        length trapped `shouldBe` 1

    -- legalese/l4-ide#1088: known misses, pinned by the count of positions from
    -- which every move ends in breach. A change that finds one of these fails
    -- here, and should take the case out of the docs with it
    describe "what the instant past the last one does not reach (#1088)" do
      let trappedIn name src opts = do
            g <- exploreSrc src name opts []
            let breached = Set.fromList [ s.snId | s <- g.gStates, isJust s.snBlame ]
                movesFrom i = [ t.tnTo | t <- g.gTransitions, t.tnFrom == i, t.tnKind /= EdgeTerminal ]
            pure (length [ () | s <- g.gStates, Set.notMember s.snId breached
                             , let next = movesFrom s.snId, not (null next), all (`Set.member` breached) next ])
          missed name src horizon = it name do
            regionsFound <- trappedIn (nameOf src) src regions
            chainsFound <- trappedIn (nameOf src) src regions {eoChains = True}
            gridFound <- trappedIn (nameOf src) src grid1 {eoUntil = Just horizon}
            (regionsFound, chainsFound) `shouldBe` (0, 0)
            gridFound `shouldSatisfy` (> 0)
            -- and the miss is named: by the chain note or the merged-clock
            -- entry by default, and by the merged-clock entry under --chains
            d <- exploreSrc src (nameOf src) regions []
            coverageComplete d.gCoverage `shouldBe` False
            c <- exploreSrc src (nameOf src) regions {eoChains = True} []
            mergedClocks c `shouldSatisfy` (not . null)
          nameOf src = if "`beside`" `Text.isInfixOf` src then "beside" else "cure"
      missed "a cure anchored to the deadline that lapsed" cureSrc 50
      missed "a recurring duty beside the act" besideSrc 40

      let namedIn src name opts = mergedClocks <$> exploreSrc src name opts []
      it "names the instant, and no number in what it left out" do
        [u] <- namedIn besideSrc "beside" regions
        u.unWhat `shouldBe` "positions that differ only in the clock"
        u.unWhy `shouldSatisfy` Text.isInfixOf "fixed at 30"
        u.unWhy `shouldSatisfy` Text.isInfixOf "--grid 1"

      -- found by this entry: read as complete before it, and missing edges
      -- that --grid 1 has (a relative duty beside two fixed prohibitions)
      it "names a run that read as complete and was not (capShift)" do
        u <- namedIn capShiftSrc "rc" regions {eoMaxInstants = 5}
        u `shouldSatisfy` (not . null)

      -- the day is held by the position itself, beside a countdown that moves
      -- with the clock: under --chains this run read as complete
      it "names a day held here beside a countdown (anchorbeside)" do
        forM_ [regions, regions {eoChains = True}] \ o -> do
          u <- namedIn anchorBesideSrc "anchorbeside" o
          map (.unWhy) u `shouldSatisfy` any (Text.isInfixOf "fixed at 10")

      -- OF THE ARMING counts from the outset here, so the day is fixed at 30
      -- whenever the delivery comes
      it "names a day anchored to the arming of the enclosing obligation" do
        u <- namedIn besideArmSrc "besidearm" regions
        map (.unWhy) u `shouldSatisfy` any (Text.isInfixOf "fixed at 30")

      it "names a deadline counted from a fixed opening" do
        forM_ [regions, regions {eoChains = True}] \ o -> do
          u <- namedIn lateOpenSrc "lateopen" o
          map (.unWhy) u `shouldSatisfy` any (Text.isInfixOf "fixed at 30")

      -- the fixed day is brought into force by a lapse, beside a countdown that
      -- starts afresh: forced by then, it no longer reads as anchored
      it "names a fixed day that only a lapse brings into force (ticktrap)" do
        u <- namedIn lapseDaySrc "ticktrap" regions {eoChains = True}
        map (.unWhy) u `shouldSatisfy` any (Text.isInfixOf "fixed at 20")

      it "says nothing where no later arrival can lose anything" do
        -- (not the anchored contract: it writes OF THE ARMING, so it is named,
        -- although it loses nothing that was found)
        forM_ [ (successorHeldSrc, "late"), (successorHeldWindowSrc, "latewindow")
              , (cascadeSrc 8 10 4, "cascade"), (clocksSrc 3 5 7, "clocks") ] \ (src, name) ->
          forM_ [regions, regions {eoChains = True}] \ o -> do
            u <- namedIn src name o
            map (.unWhy) u `shouldBe` []

      it "says nothing on a grid, where the clock is in the state" do
        u <- namedIn besideSrc "beside" grid1 {eoUntil = Just 40}
        map (.unWhy) u `shouldBe` []

    describe "the second review's findings (2026-11-23)" do
      -- a deadline started by a lapse is on the chain, searched with --chains
      holdsEvery "a deadline started by a LAPSE, with --chains" lapseSrc regions {eoChains = True} Nothing 2 9
      honest "a deadline started by a LAPSE" lapseSrc regions Nothing 2 9
      it "without --chains the lapse is named, and the oracle finds the position missing" do
        (missing, g) <- auditOf "lapsed" lapseSrc regions Nothing 2 9
        missing `shouldSatisfy` (not . null)
        coverageComplete g.gCoverage `shouldBe` False
        coverageLine g.gCoverage `shouldSatisfy` Text.isInfixOf "ties through chains of acts"
      -- two positions with one key at different clocks: the graph is explored
      -- again from the earlier one
      honest "two positions with one key at different clocks" remergedSrc regions Nothing 4 5
      holdsEvery "two positions with one key at different clocks, with --chains" remergedSrc regions {eoChains = True} Nothing 4 5
      -- a lapse of a deadline that no act started: the cure's instant is
      -- learned at the tick that reveals the lapse, and the acts tried at that
      -- state are tied with it
      holdsEvery "a lapse of a deadline FIXED at the outset, by default" lapseFixedSrc regions Nothing 4 9
      holdsEvery "a lapse of a deadline FIXED at the outset, with --chains" lapseFixedSrc regions {eoChains = True} Nothing 4 9
      honest "a lapse of a deadline FIXED at the outset" lapseFixedSrc regions Nothing 4 9
      -- the act that discharges a deadline is not tied with the cure its lapse arms
      it "the act whose own lapse arms a cure is tried at the tie with it, which is not real, and nothing is said" do
        g <- exploreSrc ownLapseSrc "own" regions []
        coverageComplete g.gCoverage `shouldBe` True
        c <- exploreSrc ownLapseSrc "own" regions {eoChains = True} []
        coverageComplete c.gCoverage `shouldBe` True
      holdsEvery "an act and the cure its own lapse would arm" ownLapseSrc regions Nothing 3 16
      -- a chain tie with the cure of an act's own lapse that its continuation re-arms is real
      honest "a chain tie with the cure of an act's own lapse, re-armed" succ4Src regions Nothing 3 17
      holdsEvery "a chain tie with the cure of an act's own lapse, re-armed, by default" succ4Src regions Nothing 3 17
      holdsEvery "a chain tie with the cure of an act's own lapse, re-armed, with --chains" succ4Src regions {eoChains = True} Nothing 3 17
      holdsEvery "an act that re-arms its own lapse, by default" succ2Src regions Nothing 3 16
      holdsEvery "an act that re-arms its own lapse, with --chains" succ2Src regions {eoChains = True} Nothing 3 16
      it "a state reached again says the larger shortfall of the instant cap over its visits, whichever visit came first" do
        forM_ [(2, "needs 3 more"), (3, "needs 2 more"), (4, "needs 1 more")] \ (k, expected) -> do
          g <- exploreSrc capShiftSrc "rc" regions {eoMaxInstants = k} []
          let caps = [ n | n <- g.gCoverage.cvUntried, "PARTY B DOES b" `Text.isInfixOf` n.unWhat, "instant cap" `Text.isInfixOf` n.unWhat ]
          map (.unWhy) caps `shouldSatisfy` any (Text.isInfixOf expected)
        -- complete but for what every run of it says: norms behind a breach,
        -- and positions merged although they differ in the clock (#1088)
        full <- exploreSrc capShiftSrc "rc" regions {eoMaxInstants = 5} []
        completeBesidesUnreadAndMerged full `shouldBe` True
      it "a state reached again says the larger shortfall of the instant cap, which its earlier clock has (cap-re)" do
        g <- exploreSrc capReSrc "rc" regions {eoMaxInstants = 2} []
        let caps = [ n | n <- g.gCoverage.cvUntried, "PARTY B DOES b" `Text.isInfixOf` n.unWhat, "instant cap" `Text.isInfixOf` n.unWhat ]
        -- the state reached again says 2 (another state can need less)
        map (.unWhy) caps `shouldSatisfy` any (Text.isInfixOf "needs 2 more")
      -- an instant-cap cut that only a second visit to a state makes is named
      it "a cut that only the second visit to a state makes is named, with the cap at 3 (it is not with the cap at 4)" do
        capped <- exploreSrc capReSrc "rc" regions {eoMaxInstants = 3} []
        coverageComplete capped.gCoverage `shouldBe` False
        coverageLine capped.gCoverage `shouldSatisfy` Text.isInfixOf "past the instant cap"
        roomy <- exploreSrc capReSrc "rc" regions {eoMaxInstants = 4} []
        completeBesidesUnreadAndMerged roomy `shouldBe` True
      -- the tallies are per state: a state reached again adds what the first visit
      -- did not find and repeats nothing
      it "the chain note counts states, not the records of their visits: no more than the states in which the act is tried" do
        g <- exploreSrc famSrc "fam" regions []
        let notes = [ n | n <- g.gCoverage.cvUntried, "ties through chains of acts, for PARTY B DOES b" `Text.isInfixOf` n.unWhat ]
            statesWithB = Set.fromList [ t.tnFrom | t <- g.gTransitions, t.tnKind == EdgeAct, "PARTY B DOES b" `Text.isInfixOf` t.tnLabel ]
        -- a state is counted only if something was left out there, so the count is
        -- at most the states in which the act is tried (before: one per record, so
        -- more than the states: 8 against 4 here)
        case map (.unStates) notes of
          [n] -> do
            n `shouldSatisfy` (> 0)
            n `shouldSatisfy` (<= Set.size statesWithB)
          other -> expectationFailure ("expected one note for b, got counts " <> show other)
      it "a state reached again names a fraction once, whatever fraction its visit finds" do
        g <- exploreSrc fracReSrc "rc" regions []
        let fractions = [ n | n <- g.gCoverage.cvUntried, "PARTY B DOES b" `Text.isInfixOf` n.unWhat, "not whole numbers" `Text.isInfixOf` n.unWhat ]
        map (.unStates) fractions `shouldBe` [1]
      it "ticks past the clock bound are counted once per state, as its first visit sees them" do
        forM_ [(remergedSrc, "remerged")] \ (src, name) -> do
          (rig, sites, start) <- setupSrc src name
          let o = regions {eoUntil = Just 12, eoChains = True}
          ex <- newExplorer o sites rig start
          g <- explore o sites rig start >>= either (fail . Text.unpack) pure
          expected <- fmap sum $ forM g.gStates \ st -> do
            pos <- positionAlong ex st.snPath >>= maybe (fail "a state's path gave no position") pure
            ds <- liveDeadlines ex pos
            let known = nub [ d | (_, Just (Right d)) <- ds ]
            pure (length [ () | d <- known, max pos.posClock (tickPast known d) > 12 ])
          g.gCoverage.cvBeyondClock `shouldBe` expected
      it "the states a state bound keeps out are counted as states: no more than the full graph has beyond the bound" do
        full <- exploreSrc remergedSrc "remerged" regions {eoChains = True} []
        cut <- exploreSrc remergedSrc "remerged" regions {eoChains = True, eoMaxStates = 20} []
        case cut.gCoverage.cvStops of
          [StopStates 20 n] -> do
            n `shouldSatisfy` (> 0)
            n `shouldSatisfy` (<= full.gCoverage.cvStates - 20)
          other -> expectationFailure ("expected the state bound alone, got " <> show other)

      it "no tick runs time backwards (the anchored deadlines)" do
        g <- exploreSrc anchoredSrc "anchored" regions []
        let clockOf = Map.fromList [ (s.snId, s.snClock) | s <- g.gStates ]
            stampOf l = case Text.breakOnEnd "(WAITUNTIL " l of
              (_, rest) | not (Text.null rest) -> readMaybe (Text.unpack (Text.takeWhile (/= ')') rest)) :: Maybe Integer
              _ -> Nothing
            backwards = [ (t.tnFrom, t.tnLabel) | t <- g.gTransitions, t.tnKind == EdgeTick
                        , Just stamp <- [stampOf t.tnLabel], Just c <- [Map.lookup t.tnFrom clockOf], fromInteger stamp < c ]
        backwards `shouldBe` []

    describe "a breached position that still has a part waiting (#1087)" do
      holdsEvery "the right side of a RAND whose left side is breached still has its deadline" soldSrc regions Nothing 3 6
      honest "the right side of a RAND whose left side is breached" soldSrc regions Nothing 3 6
      holdsEvery "a prohibition on the right side of a breached RAND" resoldSrc regions Nothing 3 6
      honest "a prohibition on the right side of a breached RAND" resoldSrc regions Nothing 3 6
      it "the buyer's breach is not the end: the seller's deadline passing adds the seller's blame, and the breach is not terminal" do
        g <- exploreSrc soldSrc "sold" regions []
        let afterBuyer = [ s | s <- g.gStates, s.snEvents == ["WAITUNTIL OF 3"] ]
            residualOf i = [ s.snResidual | s <- g.gStates, s.snId == i ]
        map (.snTerminal) afterBuyer `shouldBe` [False]
        [ s.snResidual | s <- afterBuyer ] `shouldSatisfy` all (Text.isInfixOf "still waiting on: Seller MUST deliver WITHIN 2")
        -- the tick past the seller's deadline leaves the state that blames both
        let ticks = [ t | s <- afterBuyer, t <- g.gTransitions, t.tnFrom == s.snId, t.tnKind == EdgeTick ]
        map (\ t -> [ "BY Buyer" `Text.isInfixOf` r && "BY Seller" `Text.isInfixOf` r | r <- residualOf t.tnTo ]) ticks `shouldBe` [[True]]
        coverageComplete g.gCoverage `shouldBe` True
      it "a state with the seller still waiting and one without are two states (the key holds what is pending)" do
        g <- exploreSrc soldSrc "sold" regions []
        let breachedByBuyer = [ s | s <- g.gStates, "BY Buyer" `Text.isInfixOf` s.snResidual, not ("BY Seller" `Text.isInfixOf` s.snResidual) ]
        length breachedByBuyer `shouldBe` length (nub (map (.snResidual) breachedByBuyer))
        length [ () | s <- breachedByBuyer, "still waiting on" `Text.isInfixOf` s.snResidual ] `shouldSatisfy` (> 0)
        length [ () | s <- breachedByBuyer, not ("still waiting on" `Text.isInfixOf` s.snResidual) ] `shouldSatisfy` (> 0)
      it "an obligation armed after the breach is named as untried, never dropped, and the line says so" do
        (_, g) <- auditOf "invoiced" invoicedSrc regions Nothing 3 8
        coverageComplete g.gCoverage `shouldBe` False
        coverageLine g.gCoverage `shouldSatisfy` Text.isInfixOf "armed after the breach"
        -- the state is there, and is not called finished
        [ s.snTerminal | s <- g.gStates, "(unread)" `Text.isInfixOf` s.snResidual ] `shouldBe` [False]

    describe "the coverage line is honest about time" do
      honest "two clocks" clocks regions Nothing 3 3
      honest "two clocks with wide gaps" wide regions Nothing 2 3
      honest "a window" windowSrc regions Nothing 2 3
      honest "the room (a chain)" roomSrc regions Nothing 2 5
      honest "the room (a chain), with --chains" roomSrc regions {eoChains = True} Nothing 2 5
      honest "deadlines fixed in absolute time, held only by the successor" anchoredSrc regions Nothing 2 3
      honest "the cascade" (cascadeSrc 8 10 4) regions Nothing 2 11

    describe "a tie through a chain of acts is searched only on request, and never silently left out" do
      it "without --chains the oracle finds the position the chain reaches missing, and the coverage line says which act and that --chains tries it" do
        (missing, g) <- auditOf "room" roomSrc regions Nothing 2 5
        missing `shouldSatisfy` (not . null)
        coverageComplete g.gCoverage `shouldBe` False
        coverageLine g.gCoverage `shouldSatisfy` Text.isInfixOf "ties through chains of acts"
        coverageLine g.gCoverage `shouldSatisfy` Text.isInfixOf "--chains tries them"
      it "with --chains it is searched, and nothing is left out but what is armed behind a breach" do
        g <- exploreSrc roomSrc "room" regions {eoChains = True} []
        completeBesidesUnread g `shouldBe` True
        coverageLine g.gCoverage `shouldSatisfy` (not . Text.isInfixOf "ties through chains")
      it "a contract with no chain says nothing about chains" do
        g <- exploreSrc clocks "clocks" regions []
        coverageComplete g.gCoverage `shouldBe` True
        coverageLine g.gCoverage `shouldSatisfy` (not . Text.isInfixOf "chains")
      it "the review's cascade, where one act starts a deadline and nothing follows it, says nothing about chains" do
        g <- exploreSrc (cascadeSrc 20 25 10) "cascade" regions []
        completeBesidesUnread g `shouldBe` True
        coverageLine g.gCoverage `shouldSatisfy` (not . Text.isInfixOf "ties through chains")

    describe "the instants one act is tried at do not snowball" do
      it "two fixed deadlines and one offset: the whole graph of the review's cascade (20, 25 and 10) is small" do
        g <- exploreSrc (cascadeSrc 20 25 10) "cascade" regions []
        g.gCoverage.cvStates `shouldSatisfy` (< 200)
        completeBesidesUnread g `shouldBe` True
      it "the same at ten times the size is no larger in instants, and not cut at the cap" do
        small <- exploreSrc (cascadeSrc 20 25 10) "cascade" regions []
        g <- exploreSrc (cascadeSrc 200 250 100) "cascade" regions []
        completeBesidesUnread g `shouldBe` True
        g.gCoverage.cvInstants.isInstants `shouldSatisfy` (<= small.gCoverage.cvInstants.isInstants)
        g.gCoverage.cvStates `shouldBe` small.gCoverage.cvStates
      it "--chains on the cascade converges (it is a chain after all: r, then a) and is bounded" do
        g <- exploreSrc (cascadeSrc 8 10 4) "cascade" regions {eoChains = True} []
        completeBesidesUnread g `shouldBe` True
        g.gCoverage.cvStates `shouldSatisfy` (< 600)

    describe "--grid 1: the graph holds every position the evaluator reaches" do
      holdsEvery "two clocks" clocks grid1 Nothing 3 3
      holdsEvery "a window that opens at 3 and closes at 5" windowSrc grid1 Nothing 2 3
      holdsEvery "a window that opens at 3 and never closes, bounded at 10" openSrc grid1 (Just 10) 1 10

    describe "the position in which both deadlines fall together" do
      it "is in the graph by regions" do
        g <- exploreSrc clocks "clocks" regions []
        together g `shouldSatisfy` (not . null)
      it "is in the graph on a grid of 1" do
        g <- exploreSrc clocks "clocks" grid1 []
        together g `shouldSatisfy` (not . null)

    describe "only whole instants" do
      it "regions: no label, residual or event holds a fraction" do
        g <- exploreSrc clocks "clocks" regions []
        filter hasFraction (graphTexts g) `shouldBe` []
      it "a grid of 1: no label, residual or event holds a fraction" do
        g <- exploreSrc clocks "clocks" grid1 []
        filter hasFraction (graphTexts g) `shouldBe` []
      it "the tick past a deadline is one unit past it, even when the next deadline is one unit further" do
        g <- exploreSrc adjacentSrc "adjacent" regions []
        [ l | (_, l, _) <- labels g, "time passes" `Text.isInfixOf` l ] `shouldSatisfy` elem "time passes the deadline 3 (WAITUNTIL 4)"
        filter hasFraction (graphTexts g) `shouldBe` []

    describe "a window that opens later" do
      it "--grid 1 reaches FULFILLED by ship inside the window" do
        g <- exploreSrc windowSrc "deal" grid1 []
        [ l | (_, l, _) <- labels g ] `shouldSatisfy` elem "PARTY Ben DOES ship"
      it "regions and --grid 1 with a bound reach FULFILLED when the window never closes" do
        gr <- exploreSrc openSrc "deal" regions {eoUntil = Just 10} []
        gg <- exploreSrc openSrc "deal" grid1 {eoUntil = Just 10} []
        [ l | (_, l, _) <- labels gr ] `shouldSatisfy` elem "PARTY Ben DOES ship"
        [ l | (_, l, _) <- labels gg ] `shouldSatisfy` elem "PARTY Ben DOES ship"

    describe "what is not tried is named, never 'nothing untried'" do
      it "--grid 1 with no deadline and no bound says so and is not complete" do
        g <- exploreSrc openSrc "deal" grid1 []
        coverageComplete g.gCoverage `shouldBe` False
        coverageLine g.gCoverage `shouldSatisfy` Text.isInfixOf "no deadline and no --until"
        coverageLine g.gCoverage `shouldSatisfy` (not . Text.isInfixOf "nothing untried")
      it "a deadline that is not a whole number: the instants it needs are untried, and counted" do
        g <- exploreSrc halfSrc "half" regions []
        coverageComplete g.gCoverage `shouldBe` False
        coverageLine g.gCoverage `shouldSatisfy` Text.isInfixOf "not a whole number"
        filter hasFraction [ l | t <- g.gTransitions, let l = t.tnLabel, "DOES" `Text.isInfixOf` l ] `shouldBe` []
      it "a deadline that is not a whole number: the line says what is tried by default and under --grid, not that only whole instants are" do
        g <- exploreSrc halfSrc "half" regions []
        let line = coverageLine g.gCoverage
        line `shouldSatisfy` Text.isInfixOf "by default only whole instants, and the clock where it stands, are tried; --grid N tries the multiples of N"
        line `shouldSatisfy` (not . Text.isInfixOf "and only whole instants are tried")
      it "--grid 0.5 on the same deadline tries it: no fraction is named as left untried" do
        g <- exploreSrc halfSrc "half" regions {eoTime = Grid (1 / 2)} []
        coverageComplete g.gCoverage `shouldBe` True
        coverageLine g.gCoverage `shouldSatisfy` (not . Text.isInfixOf "not a whole number")
      it "--grid 2 on a deadline that is not a multiple of 2 says so" do
        g <- exploreSrc clocks "clocks" regions {eoTime = Grid 2} []
        coverageComplete g.gCoverage `shouldBe` False
        coverageLine g.gCoverage `shouldSatisfy` Text.isInfixOf "off the grid of 2"
      it "a cap on the instants cuts, and says how many" do
        g <- exploreSrc (clocksSrc 3 5 700) "clocks" grid1 {eoMaxInstants = 2} []
        coverageComplete g.gCoverage `shouldBe` False
        coverageLine g.gCoverage `shouldSatisfy` Text.isInfixOf "cap"
      it "a run with nothing cut says 'nothing untried' and how many instants it tried" do
        g <- exploreSrc clocks "clocks" regions []
        coverageComplete g.gCoverage `shouldBe` True
        coverageLine g.gCoverage `shouldSatisfy` Text.isInfixOf "nothing untried"
        coverageLine g.gCoverage `shouldSatisfy` Text.isInfixOf "instants:"

  describe "9. the clock the exploration starts at (the explorer's X2)" do
    -- the replay's clock was floored at 0, so a start below 0 explored a
    -- contract that had already begun at 0, and a start that is not a
    -- literal (`AT (10 + 5)`) explored one that began at 0
    let clocksOf g = [ (s.snClock, s.snResidual == "FULFILLED", "DEONTIC BREACHED" `Text.isInfixOf` s.snResidual) | s <- g.gStates ]
        holdsFrom start deadline g = do
          map (.snClock) (take 1 g.gStates) `shouldBe` [start]
          let cs = clocksOf g
          -- an act in time fulfils, and only before the deadline's tick
          [ c | (c, True, _) <- cs, c > deadline ] `shouldBe` []
          [ c | (c, True, _) <- cs ] `shouldSatisfy` (not . null)
          -- the tick past the deadline breaches, one unit after it
          [ c | (c, _, True) <- cs ] `shouldSatisfy` (\ xs -> not (null xs) && all (> deadline) xs)
    it "a start below 0 is the clock: the deadline is 3 after it, and an act in time fulfils" do
      g <- exploreTraced (startedSrc "-5") defaultExploreOptions
      holdsFrom (-5) (-2) g
    it "a start that is not a literal is read: AT (10 + 5) puts the deadline at 18" do
      g <- exploreTraced (startedSrc "(10 + 5)") defaultExploreOptions
      holdsFrom 15 18 g
    it "a literal start is as before: AT 4 puts the deadline at 7" do
      g <- exploreTraced (startedSrc "4") defaultExploreOptions
      holdsFrom 4 7 g
    -- Time Units U4: 1 June 2026 is day 740132 as DATE_SERIAL counts it
    it "a dated start is read as its serial, and the exploration counts on day numbers" do
      g <- exploreTraced (startedSrc "(DATE_FROM_DMY 1 6 2026)") defaultExploreOptions
      holdsFrom 740132 740135 g
    it "a dated path pasted back writes its stamps as DATEs, or, with a time of day, on the number scale" do
      let src = startedSrc "(DATE_FROM_DMY 1 6 2026)"
      g <- exploreTraced src defaultExploreOptions
      let dated    = traceText g.gStart "c" [hypotheticalExpr (Tick 740136)]
          numbered = traceText g.gStart "c" [hypotheticalExpr (Tick (740135 + 1 / 2))]
      dated `shouldBe` Text.unlines
        [ "-- c", "#TRACE started AT (DATE_FROM_DMY OF 1, 6, 2026) WITH", "    (WAITUNTIL OF (DATE_FROM_DMY OF 5, 6, 2026))" ]
      numbered `shouldBe` Text.unlines
        [ "-- c", "#TRACE started AT 740132 WITH", "    (WAITUNTIL OF 740135.5)" ]
      forM_ [dated, numbered] \ t ->
        sourceReplayOf src t >>= either (expectationFailure . Text.unpack) (const (pure ()))
  describe "10. the JSON says whose move each edge is, and who is blamed" do
    let json = defaultExploreOptions
        arrayOf k g = case graphJson g of
          Aeson.Object o | Just (Aeson.Array xs) <- KM.lookup (Key.fromText k) o -> [ e | Aeson.Object e <- toList xs ]
          _ -> []
        field k = KM.lookup (Key.fromText k)
        str k o = case field k o of Just (Aeson.String t) -> Just t; _ -> Nothing
        bool k o = case field k o of Just (Aeson.Bool b) -> Just b; _ -> Nothing
        num k o = case field k o of Just (Aeson.Number n) -> Just (toRational n); _ -> Nothing
        strs k o = case field k o of
          Just (Aeson.Array xs) -> Just [ t | Aeson.String t <- toList xs ]
          _ -> Nothing
        whose o = case field "whose" o of
          Just (Aeson.Array xs) -> Just [ (str "party" w, str "modal" w, str "action" w, bool "known" w, num "rank" w) | Aeson.Object w <- toList xs ]
          _ -> Nothing
        edges kind g = [ e | e <- arrayOf "transitions" g, str "kind" e == Just kind ]
        stateOf g i = [ s | s <- arrayOf "states" g, num "id" s == Just (toRational (i :: Int)) ]
        pathTexts s = strs "path" s
    it "an act edge names its party, its act and its modals, and its label is those spelled" do
      g <- exploreSrc soldSrc "sold" json []
      let acts = edges "act" g
      acts `shouldSatisfy` (not . null)
      forM_ acts \ e -> do
        (,) <$> str "party" e <*> str "act" e `shouldSatisfy` isJust
        str "label" e `shouldBe` (\ p a -> "PARTY " <> p <> " DOES " <> a) <$> str "party" e <*> str "act" e
      nub [ (str "party" e, str "act" e, strs "modals" e) | e <- acts ]
        `shouldMatchList` [ (Just "Buyer", Just "pay", Just ["MUST"]), (Just "Seller", Just "deliver", Just ["MUST"]) ]
    it "one act that is a MUST's and a SHANT's says both" do
      g <- exploreSrc twoNormSrc "two" json []
      -- from the outset the act is both; once the MUST has lapsed, only the SHANT is left
      sort [ (num "from" e, strs "modals" e) | e <- edges "act" g ]
        `shouldBe` [(Just 0, Just ["MUST", "SHANT"]), (Just 2, Just ["SHANT"])]
    it "a tick edge names its deadline, whether it is the first, and whose duty lapses on it" do
      g <- exploreSrc soldSrc "sold" json []
      let s0Ticks = [ e | e <- edges "tick" g, num "from" e == Just 0 ]
          buyer = (Just "Buyer", Just "MUST", Just "pay", Just True, Just 0)
      sort [ (num "deadline" e, bool "first" e, whose e) | e <- s0Ticks ]
        `shouldBe` [ (Just 2, Just True, Just [buyer])
                   -- the tick named for 5 passes the buyer's 2 as well: both lapse on it, the buyer's first
                   , (Just 5, Just False, Just [buyer, (Just "Seller", Just "MUST", Just "deliver", Just True, Just 1)]) ]
    it "a tick lapses only what is still live: after the buyer's lapse it is the seller's alone" do
      g <- exploreSrc soldSrc "sold" json []
      let lapsesAfter = [ whose e | e <- edges "tick" g, num "from" e == Just 7 ]
      lapsesAfter `shouldBe` [Just [(Just "Seller", Just "MUST", Just "deliver", Just True, Just 0)]]
    it "an edge that is not an act or a tick carries none of those keys" do
      g <- exploreSrc soldSrc "sold" json []
      let terminals = edges "terminal" g
      terminals `shouldSatisfy` (not . null)
      forM_ terminals \ e ->
        [ k | k <- ["party", "act", "modals", "deadline", "first", "whose"], KM.member (Key.fromText k) e ] `shouldBe` []
    it "a state says whether it is breached and, when the breach names them, who is blamed" do
      g <- exploreSrc soldSrc "sold" json []
      let named p = [ (bool "breached" s, strs "breach" s) | s <- arrayOf "states" g, pathTexts s == Just p ]
      named [] `shouldBe` [(Just False, Just [])]
      -- the tick past the buyer's deadline: the seller's duty is still waiting
      named ["WAITUNTIL OF 3"] `shouldBe` [(Just True, Just ["Buyer"])]
      -- the tick past the seller's: both are named
      named ["WAITUNTIL OF 6"] `shouldBe` [(Just True, Just ["Buyer", "Seller"])]
    it "the breach lists the parties in the contract's order, which is not the order they lapsed; the order they lapsed is the tick's whose" do
      g <- exploreSrc sold2Src "sold2" json []
      let both = [ s | s <- arrayOf "states" g, strs "breach" s == Just ["Seller", "Buyer"] ]
      -- the seller's duty is written first, though the buyer's deadline is the earlier
      map (num "id") both `shouldSatisfy` ((== 1) . length)
      -- the tick that reaches it lapses both at once, and ranks the buyer first
      [ whose e | s <- both, e <- edges "tick" g, num "to" e == num "id" s, num "from" e == Just 0 ]
        `shouldBe` [Just [ (Just "Buyer", Just "MUST", Just "pay", Just True, Just 0)
                         , (Just "Seller", Just "MUST", Just "deliver", Just True, Just 1) ]]
    it "a default breach names the party whose deadline was missed" do
      g <- exploreSrc defaultBreachSrc "dflt" json []
      sort [ (bool "breached" s, strs "breach" s) | s <- arrayOf "states" g, bool "breached" s == Just True ]
        `shouldBe` [(Just True, Just ["Ann"]), (Just True, Just ["Ben"])]
    it "a plain LEST BREACH on one party's MUST names the party, as no LEST does (smucclaw/l4-ide#1141)" do
      g <- exploreSrc plainSrc "plain" json []
      sort [ (bool "breached" s, strs "breach" s) | s <- arrayOf "states" g, bool "breached" s == Just True ]
        `shouldBe` [(Just True, Just ["Ann"]), (Just True, Just ["Ben"])]
    it "a plain LEST BREACH on a SHANT names the party too: every breached state blames Ben" do
      g <- exploreSrc twoNormPlainSrc "two" json []
      let breached = [ s | s <- arrayOf "states" g, bool "breached" s == Just True ]
      breached `shouldSatisfy` (not . null)
      [ strs "breach" s | s <- breached, maybe True (notElem "Ben") (strs "breach" s) ] `shouldBe` []
    it "a LEST BREACH with a reason and no party names nobody: the state is breached with no one blamed, and the blame is the lapse edge's whose" do
      g <- exploreSrc bareSrc "bare" json []
      let breached = [ s | s <- arrayOf "states" g, bool "breached" s == Just True ]
      map (strs "breach") breached `shouldBe` [Just []]
      -- one state, entered by Ann's lapse and by Ben's
      [ whose e | s <- breached, e <- edges "tick" g, num "to" e == num "id" s ]
        `shouldMatchList` [ Just [(Just "Ann", Just "MUST", Just "pay", Just True, Just 0)], Just [(Just "Ben", Just "MUST", Just "ship", Just True, Just 0)] ]
    it "a party the machine had not forced is reported as written and not known; a key is elided, a name is known" do
      let key = MkNormKey
            { nkSite = Nothing, nkActivation = 1, nkBearer = Nothing, nkBearerKey = Nothing, nkBearerName = Nothing, nkBearerSource = Just "the tenant"
            , nkModal = DMustNot, nkMember = Nothing, nkAction = Just "stay", nkOrigin = Nothing, nkActionHead = Nothing, nkSides = [], nkEnclosing = [], nkResumes = Nothing, nkPower = False, nkAside = False }
      lapseOfKey 2 key
        `shouldBe` MkLapse {lpParty = Nothing, lpAsWritten = Just "the tenant", lpKnown = False, lpModal = DMustNot, lpAction = "stay", lpRank = 2}
      lapseOfKey 0 key {nkBearer = Just "Tenant OF &154@f.l4"}
        `shouldBe` MkLapse {lpParty = Just "Tenant OF …", lpAsWritten = Nothing, lpKnown = False, lpModal = DMustNot, lpAction = "stay", lpRank = 0}
      lapseOfKey 0 key {nkBearerName = Just "Ann", nkBearer = Just "Ann"}
        `shouldBe` MkLapse {lpParty = Just "Ann", lpAsWritten = Nothing, lpKnown = True, lpModal = DMustNot, lpAction = "stay", lpRank = 0}
    it "a lapse that arms a cure whose deadline the tick's stamp also passes lists the cure, between the duties around it" do
      g <- exploreSrc lapseCascadeSrc "cascade" json []
      let tick5 = [ whose e | e <- edges "tick" g, num "from" e == Just 0, num "deadline" e == Just 5 ]
      tick5 `shouldBe` [Just [ (Just "Ann", Just "MUST", Just "pay", Just True, Just 0)
                             , (Just "Ben", Just "MUST", Just "cure", Just True, Just 1)
                             , (Just "Cat", Just "MUST", Just "ship", Just True, Just 2) ]]
    it "a tick whose stamp is past a later deadline lists that duty too, whichever deadline names the tick" do
      g <- exploreTraced behindSrc json
      let parties e = fmap (map (\ (p, _, _, _, _) -> p)) (whose e)
      sort [ (num "deadline" e, parties e) | e <- edges "tick" g ]
        `shouldBe` [(Just 2, Just [Just "Ann", Just "Cat"]), (Just 3, Just [Just "Ann", Just "Cat"])]
    it "duties with one deadline share a rank" do
      g <- exploreSrc tiedSrc "tied" json []
      [ [ r | (_, _, _, _, r) <- ws ] | e <- edges "tick" g, num "from" e == Just 0, Just ws <- [whose e] ]
        `shouldBe` [[Just 0, Just 0]]
    it "a MUST the act was too early for is not among the modals; once its window is open it is" do
      g <- exploreSrc earlySrc "early" json []
      sort (nub [ strs "modals" e | e <- edges "act" g, num "from" e == Just 0 ])
        `shouldBe` [Just ["MUST", "SHANT"], Just ["SHANT"]]
    it "an act that comes after a deadline matches nothing and carries the lapse it revealed" do
      g <- exploreTraced behindSrc json
      let acts = edges "act" g
          parties e = fmap (map (\ (p, _, _, _, _) -> p)) (whose e)
      acts `shouldSatisfy` (not . null)
      nub [ (strs "modals" e, parties e) | e <- acts ] `shouldBe` [(Just [], Just [Just "Ann", Just "Cat"])]
    it "an act in time carries no whose" do
      g <- exploreSrc soldSrc "sold" json []
      [ e | e <- edges "act" g, KM.member (Key.fromText "whose") e ] `shouldBe` []
    -- restated for NORM-LOG-SPEC N17 (S2 build PR 3a, 2026-12-15): the
    -- lost alternative is dropped, so the residual is the live one alone,
    -- where before it still started with the breach
    it "a lost alternative of an OR is not a breach of the state: breached is false, nobody is listed, and the residual is the live alternative alone" do
      g <- exploreSrc lostAlternativeSrc "lost" json []
      let residual s = maybe "" id (str "residual" s)
          lost = [ s | s <- arrayOf "states" g, "PARTY Cat MUST ship" `Text.isPrefixOf` residual s ]
      lost `shouldSatisfy` (not . null)
      forM_ lost \ s -> (bool "breached" s, strs "breach" s) `shouldBe` (Just False, Just [])
      [ s | s <- arrayOf "states" g, "DEONTIC BREACHED" `Text.isPrefixOf` residual s, bool "breached" s == Just False ] `shouldBe` []
    it "a party the machine never forced is null, with the party as written beside it, and the breach it ends in names the value" do
      g <- exploreSrc computedPartySrc "computed" json []
      let lapsed = [ w | e <- edges "tick" g, Just (Aeson.Array ws) <- [KM.lookup (Key.fromText "whose") e], Aeson.Object w <- toList ws ]
      [ (KM.lookup (Key.fromText "party") w, str "partyAsWritten" w, bool "known" w) | w <- lapsed ]
        `shouldBe` [(Just Aeson.Null, Just "theLandlord", Just False)]
      [ strs "breach" s | s <- arrayOf "states" g, bool "breached" s == Just True ] `shouldBe` [Just ["Landlord OF \"Ms Ng\""]]
    it "the earliest tick is first, and one is first in each state of a contract with one duty per window" do
      g <- exploreSrc soldSrc "sold" json []
      let ticks = edges "tick" g
      forM_ (nub [ num "from" e | e <- ticks ]) \ from ->
        length [ () | e <- ticks, num "from" e == from, bool "first" e == Just True ] `shouldBe` 1
    it "an act after a deadline that the lapse's own cure matches has modals and a whose naming the same act" do
      g <- exploreTraced reofferSrc json
      nub [ (strs "modals" e, fmap (map (\ (p, m, a, _, _) -> (p, m, a))) (whose e)) | e <- edges "act" g, KM.member (Key.fromText "whose") e ]
        `shouldBe` [(Just ["MUST"], Just [(Just "Ann", Just "MUST", Just "pay")])]
    it "a state explored from two clocks has a first tick in each visit" do
      g <- exploreSrc revisitSrc "rc" json []
      let ticksFrom = [ [ (num "deadline" e, bool "first" e) | e <- edges "tick" g, num "from" e == Just (toRational i) ] | i <- [0 .. 12 :: Int] ]
          twice = [ sort ts | ts <- ticksFrom, length ts == 2 ]
      twice `shouldBe` [[(Just 4, Just True), (Just 6, Just True)]]
    it "a state that is not breached says so, and names nobody" do
      g <- exploreSrc soldSrc "sold" json []
      [ (bool "breached" s, strs "breach" s) | s <- arrayOf "states" g, bool "breached" s /= Just True, "BREACHED" `Text.isInfixOf` maybe "" id (str "residual" s) ]
        `shouldBe` []
      [ strs "breach" s | s <- stateOf g 0 ] `shouldBe` [Just []]

  describe "11. from the position a #TRACE's events leave (--from-trace)" do
    let json = defaultExploreOptions
    it "every state of the outset graph, its path given as a history, is the state the history starts from: residual, what it waits on and ledger alike" do
      -- the RAND sale: a breach of one side with the other still waiting is a
      -- state only a carried breach keeps (#869)
      g0 <- exploreTraced carrySrc json
      length g0.gStates `shouldSatisfy` (> 5)
      forM_ g0.gStates \ st -> do
        [g1] <- exploreFrom' carrySrc (Just 0) Nothing json (\ s0 -> s0 {stHistory = st.snPath})
        case g1.gStates of
          s1 : _ -> (s1.snResidual, s1.snLedger) `shouldBe` (st.snResidual, st.snLedger)
          [] -> expectationFailure "no state"
    it "--events 0 explores the graph of the outset, and says it is as at the start" do
      g0 <- exploreTraced carrySrc json
      [g1] <- histories carrySrc (Just 0) Nothing json
      map (\ st -> (st.snResidual, st.snEvents)) g1.gStates `shouldBe` map (\ st -> (st.snResidual, st.snEvents)) g0.gStates
      g1.gTransitions `shouldBe` g0.gTransitions
      fmap (.fnClock) g1.gCoverage.cvFrom `shouldBe` Just 0
    it "a history behind a breach keeps the part still waiting, so the later lapse is explored" do
      [g] <- histories carrySrc Nothing Nothing json
      case g.gStates of
        s0 : _ -> s0.snResidual `shouldSatisfy` ("deliver" `Text.isInfixOf`)
        [] -> expectationFailure "no state"
      [ () | st <- g.gStates, "BY Seller" `Text.isInfixOf` st.snResidual ] `shouldSatisfy` (not . null)
    it "one exploration per #TRACE, two traces of one contract included, each with its own history" do
      gs <- histories saleHistoriesSrc Nothing Nothing json
      map (\ g -> fmap (\ o -> (o.toEvents, o.toOf)) g.gStart.stFrom) gs `shouldBe` [Just (1, 1), Just (2, 2)]
    it "an act no obligation takes is named with its place in the history; an act taken is not; a WAITUNTIL never is" do
      [g1, g2] <- histories saleHistoriesSrc Nothing (Just 5) json
      fmap (map (.peIndex) . (.fnPassed)) g1.gCoverage.cvFrom `shouldBe` Just []
      fmap (map (\ p -> (p.peIndex, p.peWhy)) . (.fnPassed)) g2.gCoverage.cvFrom `shouldBe` Just [(2, "no obligation took it")]
    it "an act whose only effect was to move the clock past a deadline is named, and says so" do
      [g] <- histories lateActSrc Nothing Nothing json
      fmap (map (\ p -> (p.peIndex, p.peWhy)) . (.fnPassed)) g.gCoverage.cvFrom
        `shouldBe` Just [(1, "no obligation took it; it only moved the clock past a deadline")]
    it "--now at a deadline does not reveal its lapse, and names it as due and not lapsed; one instant later reveals it" do
      [at9, _] <- histories saleHistoriesSrc Nothing (Just 9) json
      fmap (.fnDue) at9.gCoverage.cvFrom `shouldBe` Just [(9, "Buyer MUST payment (EXACTLY 100)")]
      [at10, _] <- histories saleHistoriesSrc Nothing (Just 10) json
      fmap (.fnDue) at10.gCoverage.cvFrom `shouldBe` Just []
      case (at9.gStates, at10.gStates) of
        (a : _, b : _) -> do
          a.snResidual `shouldSatisfy` ("EXACTLY 100" `Text.isInfixOf`)
          b.snResidual `shouldSatisfy` (not . ("EXACTLY 100" `Text.isInfixOf`))
        _ -> expectationFailure "no state"
    it "--now before the history's last instant is refused, naming both instants" do
      rs <- historiesEither saleHistoriesSrc Nothing (Just 1) json
      map (either Just (const Nothing)) rs `shouldBe` map Just [ "--now 1 is before the history's last instant, 2, and time does not run backwards", "--now 1 is before the history's last instant, 4, and time does not run backwards"]
    it "--events past a trace's events is refused, naming the trace" do
      r <- either (fail . show) pure (checkWithImports (vfsFromList []) saleHistoriesSrc)
      either id (const "accepted") (startsFromTraces (Just 2) Nothing r.tcdModule) `shouldBe` "--events 2: the #TRACE on line 12 has 1 event"
    it "an act after the contract has ended is named, though an ROR's alternative decided against still logs a match" do
      [g] <- histories endedSrc Nothing Nothing json
      fmap (map (\ p -> (p.peIndex, p.peWhy)) . (.fnPassed)) g.gCoverage.cvFrom `shouldBe` Just [(2, "the contract was already fulfilled")]
    it "an act taken by a part armed after a breach is not named: the contract has not ended while a part is still owed" do
      [g] <- histories unreadSrc Nothing Nothing json
      fmap (map (.peIndex) . (.fnPassed)) g.gCoverage.cvFrom `shouldBe` Just []
    it "a history event written as an expression is refused, naming it" do
      rs <- historiesEither expressionSrc Nothing Nothing json
      map (either (Text.takeWhile (/= ',')) (const "explored")) rs `shouldBe`
        ["the history's event `the delivery` is written as an expression"]
    it "a counterexample's #TRACE is the history, a comment, and then the path" do
      [g] <- histories carrySrc Nothing Nothing json
      let path = [ e | st <- g.gStates, not (null st.snPath), e <- take 1 st.snPath ]
      take 1 (drop 2 (Text.lines (traceText g.gStart "c" (take 1 path)))) `shouldBe` ["    (WAITUNTIL OF 3)"]
      take 1 (drop 3 (Text.lines (traceText g.gStart "c" (take 1 path)))) `shouldBe` ["    -- l4 explore's own moves from here"]

  describe "12. two positions are one state only when the names in them stand for the same (#1165)" do
    let neverAppointed src = do
          (g, rs) <- checkSrc src "the tender" defaultExploreOptions Nothing [ask Always "the importer is never appointed"]
          verdicts rs `shouldBe` ["violated"]
          pure g
    it "an input not yet worked out: the second bid's importer is found" do
      g <- neverAppointed tenderInputSrc
      length (nub (afterAwards g)) `shouldBe` 2
    it "a section GIVEN a WITH has given another value" do
      g <- neverAppointed tenderSectionSrc
      length (nub (afterAwards g)) `shouldBe` 2
    it "a function local to the rule, applied" do
      g <- neverAppointed tenderFunctionSrc
      length (nub (afterAwards g)) `shouldBe` 2
    it "a name read only after a join" do
      g <- neverAppointed tenderJoinSrc
      length (nub (afterAwards g)) `shouldBe` 2
    it "two joins with the same members and names, and different lines after them" do
      (g, rs) <- checkSrc twoJoinsSrc "the tender" defaultExploreOptions Nothing [ask Always "never b"]
      verdicts rs `shouldBe` ["violated"]
      g.gCoverage.cvMergedByName `shouldBe` []
    it "a breached position's pending obligation, whose continuation reads a name not yet worked out" do
      (_, rs) <- checkSrc pendingSrc "the tender" defaultExploreOptions Nothing [ask Always "the importer is appointed only after delivery"]
      verdicts rs `shouldBe` ["violated"]
    it "a value built up and handed on, never read, is compared by name only, and says the graph is incomplete" do
      g <- exploreSrc counterSrc "the tender" defaultExploreOptions []
      g.gCoverage.cvStops `shouldBe` []
      g.gCoverage.cvMergedByName `shouldBe` ["n"]
      coverageComplete g.gCoverage `shouldBe` False
      map (.unWhat) g.gCoverage.cvUntried `shouldBe` ["positions that differ only in what a name stands for"]
      g.gCoverage.cvStates `shouldSatisfy` (< 40)
    it "a finite roll of twelve, held by name, is no deeper for being long" do
      g <- exploreSrc rollSrc "the tender" defaultExploreOptions []
      g.gCoverage.cvMergedByName `shouldBe` []
      coverageComplete g.gCoverage `shouldBe` True
    it "a held breach, which has no text two runs agree on, is compared by name only and says so" do
      g <- exploreSrc heldBreachSrc "the tender" defaultExploreOptions []
      g.gCoverage.cvMergedByName `shouldBe` ["penalty"]
      coverageComplete g.gCoverage `shouldBe` False
    it "a nullary constructor reached two ways is one state" do
      g <- exploreSrc sameWordsSrc "the tender" defaultExploreOptions []
      length [ s | s <- g.gStates, "COMMIT" `Text.isInfixOf` s.snResidual ] `shouldBe` 1
    it "positions that differ only in when a signer signed, or in what the replay worked out, are still one state" do
      g <- exploreSrc handoverSrc "the tenancy" defaultExploreOptions []
      [ s.snResidual | s <- g.gStates, "hand over" `Text.isInfixOf` s.snResidual, "MUST" `Text.isInfixOf` s.snResidual, not ("the join" `Text.isInfixOf` s.snResidual), not ("BREACHED" `Text.isInfixOf` s.snResidual) ]
        `shouldBe` ["PARTY Landlord MUST `hand over the keys` WITHIN 5 HENCE FULFILLED"]
    it "a deadline not yet worked out keeps the two positions apart" do
      g <- exploreSrc tenderDeadlineSrc "the tender" defaultExploreOptions []
      length (nub (afterAwards g)) `shouldBe` 2
    it "a record field in a ledger keeps them apart after the obligations no longer name it" do
      g <- exploreSrc tenderRecordSrc "the tender" defaultExploreOptions [("slate", True)]
      let settled = [ s | s <- g.gStates, s.snResidual == "FULFILLED" ]
      length settled `shouldBe` 2
    it "positions whose names stand for the same are still one state" do
      g <- exploreSrc tenderSameSrc "the tender" defaultExploreOptions []
      length (afterAwards g) `shouldBe` 2
      length (nub (afterAwards g)) `shouldBe` 1
    it "a value handed on from round to round does not make a new state each round" do
      g <- exploreSrc handedOnSrc "the tender" defaultExploreOptions []
      g.gCoverage.cvStops `shouldBe` []
      g.gCoverage.cvStates `shouldSatisfy` (< 12)
    it "every walk of the graph, replayed, ends with the ledger of the state it ends in" do
      forM_ [tenderInputSrc, tenderSectionSrc, tenderFunctionSrc, tenderJoinSrc] \ src -> do
        (g, _) <- checkSrc src "the tender" defaultExploreOptions Nothing [ask Always "the importer is never appointed"]
        wrong <- walksThatDisagree src g 3
        wrong `shouldBe` []
  describe "13. wrong answers of the same kind that #1165 did not reach (#1167 to #1170)" do
    it "two rules of one name in different sections are two states (#1167)" do
      (_, rs) <- checkSrc sameNameSrc "the tender" defaultExploreOptions Nothing [ask Always "never second"]
      verdicts rs `shouldBe` ["violated"]
    it "a breached position's pending obligations that differ only in a literal are two states (#1168)" do
      (_, rs) <- checkSrc pendingLiteralSrc "the tender" defaultExploreOptions Nothing [ask Always "the importer is appointed only after delivery"]
      verdicts rs `shouldBe` ["violated"]
    it "two numbers a double cannot tell apart are two states, held by an obligation (#1169)" do
      (_, rs) <- checkSrc ratioSrc "the tender" defaultExploreOptions Nothing [ask Always "always an exact third"]
      verdicts rs `shouldBe` ["violated"]
    it "two numbers a double cannot tell apart are two states, held in a ledger cell (#1169)" do
      (_, rs) <- checkSrc ratioLedgerSrc "the tender" defaultExploreOptions Nothing [ask Always "not the shifted third"]
      verdicts rs `shouldBe` ["violated"]
    it "a pending obligation whose local the replay forced in one position and not in the other is one state (#1168)" do
      g <- exploreSrc forcedLocalSrc "the tender" defaultExploreOptions []
      g.gCoverage.cvStates `shouldBe` 14
    it "a rule's alias spelled like a rule of another section is told apart from it (#1167)" do
      (_, rs) <- checkSrc akaSrc "the tender" defaultExploreOptions Nothing [ask Always "never second"]
      verdicts rs `shouldBe` ["violated"]
    it "two numbers a double cannot tell apart are two states, read by a rule with no inputs (#1169; since #1237 the state does not keep the rule's answer, and the cell holds the number)" do
      (_, rs) <- checkSrc keptRatioSrc "the tender" defaultExploreOptions Nothing [ask Always "always an exact third"]
      verdicts rs `shouldBe` ["violated"]
    it "two numbers a double cannot tell apart are two states, read only in the guard of a live obligation (#1169)" do
      (_, rs) <- checkSrc guardRatioSrc "the tender" defaultExploreOptions Nothing [ask Always "never confirmed"]
      verdicts rs `shouldBe` ["violated"]
    it "two constructors spelled alike, of two types, written to one cell, do not share an answer (#1188)" do
      (_, rs) <- checkSrc callKeySpellingSrc "the tender" defaultExploreOptions Nothing [ask Always "never shade red"]
      verdicts rs `shouldBe` ["violated"]
    it "a breached position's pending obligations that differ only in a guard are two states (#1168)" do
      (_, rs) <- checkSrc pendingGuardSrc "the tender" defaultExploreOptions Nothing [ask Always "dear only after delivery"]
      verdicts rs `shouldBe` ["violated"]
    it "a party written as a record is no reason to tell two positions apart (#1167)" do
      g <- exploreSrc recordHandoverSrc "the tenancy" defaultExploreOptions []
      [ s.snResidual | s <- g.gStates, "hand over" `Text.isInfixOf` s.snResidual, "MUST" `Text.isInfixOf` s.snResidual, not ("the join" `Text.isInfixOf` s.snResidual), not ("BREACHED" `Text.isInfixOf` s.snResidual) ]
        `shouldBe` ["PARTY Person OF \"Ms Ng\" MUST `hand over the keys` WITHIN 5 HENCE FULFILLED"]
    it "a rule used for two parties draws both parties' acts from the outset (#1170)" do
      g <- exploreSrc twicePartiesSrc "both deliver" defaultExploreOptions []
      let fromOutset = [ t.tnLabel | t <- g.gTransitions, t.tnFrom == 0 ]
      fromOutset `shouldSatisfy` any ("PARTY alice DOES deliver" `Text.isInfixOf`)
      fromOutset `shouldSatisfy` any ("PARTY bob DOES deliver" `Text.isInfixOf`)
    it "the same with the parties the other way round, and with a window (#1170)" do
      g <- exploreSrc twicePartiesSrc "both deliver bob first" defaultExploreOptions []
      let fromOutset = [ t.tnLabel | t <- g.gTransitions, t.tnFrom == 0 ]
      fromOutset `shouldSatisfy` any ("PARTY alice DOES deliver" `Text.isInfixOf`)
      fromOutset `shouldSatisfy` any ("PARTY bob DOES deliver" `Text.isInfixOf`)
      w <- exploreSrc twiceWindowSrc "both deliver" defaultExploreOptions []
      [ t.tnLabel | t <- w.gTransitions, t.tnFrom == 0 ] `shouldSatisfy` any ("PARTY bob DOES deliver" `Text.isInfixOf`)
    it "a rule used for two parties explores as many states and transitions as the two obligations written out (#1170)" do
      used <- exploreSrc twicePartiesSrc "both deliver" defaultExploreOptions []
      written <- exploreSrc twicePartiesSrc "both deliver written out" defaultExploreOptions []
      counts used `shouldBe` counts written
      w1 <- exploreSrc twiceWindowSrc "both deliver" defaultExploreOptions []
      w2 <- exploreSrc twiceWindowSrc "both deliver written out" defaultExploreOptions []
      counts w1 `shouldBe` counts w2
    it "a property that only the second party's act can break is not said to hold because the act was never drawn (#1170)" do
      (_, rs) <- checkSrc twiceRecordedSrc "both deliver" defaultExploreOptions Nothing [ask Always "alice first"]
      verdicts rs `shouldBe` ["violated"]
    it "the instants one use of a rule is tried at do not depend on the other use being written first or second (#1170)" do
      used <- exploreSrc twiceTiedSrc "tie used" defaultExploreOptions []
      swapped <- exploreSrc twiceTiedSrc "tie used, alice first" defaultExploreOptions []
      written <- exploreSrc twiceTiedSrc "tie written" defaultExploreOptions []
      counts used `shouldBe` counts written
      counts swapped `shouldBe` counts written
  describe "14. which breach decides: the verdict is in the state" do
    root <- runIO (getCurrentDirectory >>= findBreachOrderRoot)
    src <- runIO (Text.readFile (root </> "jl4/examples/explore/breach-order/breach-order.l4"))
    let json = defaultExploreOptions
        arrayOf k g = case graphJson g of
          Aeson.Object o | Just (Aeson.Array xs) <- KM.lookup (Key.fromText k) o -> [ e | Aeson.Object e <- toList xs ]
          _ -> []
        field k = KM.lookup (Key.fromText k)
        str k o = case field k o of Just (Aeson.String t) -> Just t; _ -> Nothing
        num k o = case field k o of Just (Aeson.Number n) -> Just (toRational n); _ -> Nothing
        decisiveParties v = [ p | (i, e) <- zip [0 :: Int ..] v.bvFailures, i `elem` v.bvDecisive, Just p <- [e.beParty] ]
        twoFailures g = [ (s, v) | s <- g.gStates, Just v <- [s.snVerdict], length v.bvFailures == 2 ]
        -- the instant at which a party's act arms its duty, read from the first path that reached the state
        armedAt who s = case [ t | e <- s.snEvents, ("PARTY " <> who <> " DOES go AT ") `Text.isPrefixOf` e
                                 , Just t <- [readMaybe (Text.unpack (Text.takeWhile (`notElem` [' ', ')']) (Text.drop (Text.length ("PARTY " <> who <> " DOES go AT ")) e)))] ] of
          (t : _) -> Just (t :: Double)
          []      -> Nothing
        -- the distinct breached states of a graph as --json writes them: the parties
        -- named, each failure's type, party and deadline, the positions that decide, and provisional
        verdictRows g = Set.fromList
          [ (breach, fails, dec, prov)
          | o <- arrayOf "states" g, field "breached" o == Just (Aeson.Bool True)
          , Just (Aeson.Array bs) <- [field "breach" o]
          , Just (Aeson.Array fs) <- [field "failures" o]
          , Just (Aeson.Array ds) <- [field "decisive" o]
          , let breach = [ t | Aeson.String t <- toList bs ]
                fails = [ (str "type" fo, str "party" fo, num "deadline" fo) | Aeson.Object fo <- toList fs ]
                dec = [ round n :: Int | Aeson.Number n <- toList ds ]
                prov = field "provisional" o == Just (Aeson.Bool True) ]
        explicit p = (Just "explicit_breach" :: Maybe Text.Text, p :: Maybe Text.Text, Nothing :: Maybe Rational)
        missed p d = (Just "deadline_missed" :: Maybe Text.Text, Just p :: Maybe Text.Text, Just d :: Maybe Rational)
    it "two declared breaches that can come in either order are three states, and the printed breach is the same in all three" do
      g <- exploreSrc src "two clocks" json []
      let two = twoFailures g
      length two `shouldBe` 3
      nub (sort [ s.snResidual | (s, _) <- two ]) `shouldSatisfy` ((== 1) . length)
      sort [ decisiveParties v | (_, v) <- two ] `shouldBe` [["alice"], ["alice", "bob"], ["bob"]]
    it "in a RAND the earliest failure decides: the party whose duty lapsed first, both when they lapsed together" do
      g <- exploreSrc src "two clocks" json []
      forM_ (twoFailures g) \ (s, v) ->
        case (armedAt "carol" s, armedAt "dave" s) of
          (Just c, Just d) -> decisiveParties v `shouldBe` (if c < d then ["alice"] else if c > d then ["bob"] else ["alice", "bob"])
          _ -> expectationFailure ("a state of the two clocks without both acts on its path: " <> show s.snEvents)
    it "in an ROR the LATEST failure decides, and the breach names only it: the party whose duty lapsed last, both when together" do
      g <- exploreSrc src "two clocks, either side" json []
      let breached = [ (s, v) | s <- g.gStates, Just v <- [s.snVerdict] ]
      -- the three orders print three different breaches (BY bob, BY alice, both), so none was ever merged
      sort (nub [ decisiveParties v | (_, v) <- breached ]) `shouldBe` [["alice"], ["alice", "bob"], ["bob"]]
      forM_ breached \ (s, v) -> do
        -- an ROR's breach keeps only the failures that decide it
        v.bvDecisive `shouldBe` [0 .. length v.bvFailures - 1]
        case (armedAt "carol" s, armedAt "dave" s) of
          (Just c, Just d) -> decisiveParties v `shouldBe` (if c < d then ["bob"] else if c > d then ["alice"] else ["alice", "bob"])
          _ -> expectationFailure ("a breached state of the ROR without both acts on its path: " <> show s.snEvents)
    it "in a barrier the failure that came first decides, not the first on the roll" do
      g <- exploreSrc src "staggered signing" json []
      -- bob (14 days) is before carol (5 days) on the roll, and carol failed first
      let decided = [ decisiveParties v | s <- g.gStates, Just v <- [s.snVerdict]
                                        , map (.beParty) v.bvFailures == [Just "Tenant OF \"Bob\"", Just "Tenant OF \"Carol\""] ]
      decided `shouldSatisfy` (not . null)
      nub decided `shouldBe` [["Tenant OF \"Carol\""]]
    it "a breach from a compound with an operand still open is provisional; one that a later event has settled is not" do
      g <- exploreSrc src "breach at once" json []
      let vs = [ v | s <- g.gStates, Just v <- [s.snVerdict] ]
      any (.bvProvisional) vs `shouldBe` True
      any (not . (.bvProvisional)) vs `shouldBe` True
      -- the two print differently (the provisional one says so and waits on the other operand),
      -- and they are two states
      length (nub [ s.snResidual | s <- g.gStates, Just _ <- [s.snVerdict] ]) `shouldSatisfy` (> 1)
    it "--json writes the breach as l4 batch does: failures, decisive (positions in failures) and provisional only when true" do
      g <- exploreSrc src "two clocks" json []
      h <- exploreSrc src "breach at once" json []
      n <- exploreSrc src "nobody because" json []
      b <- exploreSrc src "staggered signing" json []
      let keys o = [ Key.toText k | k <- KM.keys o ]
          breachedIn x = [ o | o <- arrayOf "states" x, field "breached" o == Just (Aeson.Bool True) ]
          unbreachedIn x = [ o | o <- arrayOf "states" x, field "breached" o /= Just (Aeson.Bool True) ]
      -- a state not in breach has none of the three keys
      forM_ (concatMap unbreachedIn [g, h, n, b]) \ o ->
        keys o `shouldSatisfy` (\ ks -> not (any (`elem` ks) ["failures", "decisive", "provisional"]))
      -- every distinct breach of these contracts, as written: the failures in the evaluator's order, decisive as positions in them
      verdictRows g `shouldBe` Set.fromList
        [ (["alice", "bob"], [explicit (Just "alice"), explicit (Just "bob")], [0, 1], False)
        , (["alice", "bob"], [explicit (Just "alice"), explicit (Just "bob")], [0], False)
        , (["alice", "bob"], [explicit (Just "alice"), explicit (Just "bob")], [1], False)
        , (["alice"], [explicit (Just "alice")], [0], False)
        , (["bob"], [explicit (Just "bob")], [0], False) ]
      -- provisional is written only when true, and it is true here
      verdictRows h `shouldBe` Set.fromList
        [ (["carol"], [explicit (Just "carol")], [0], False)
        , (["carol"], [explicit (Just "carol")], [0], True) ]
      forM_ (breachedIn h) \ o -> case field "provisional" o of
        Nothing -> pure ()
        Just v  -> v `shouldBe` Aeson.Bool True
      -- a failure that names nobody has a null party, is left out of `breach`, and decides
      verdictRows n `shouldBe` Set.fromList
        [ (["alice"], [explicit (Just "alice"), explicit Nothing], [1], False)
        , (["alice"], [explicit (Just "alice")], [0], False)
        , ([], [explicit Nothing], [0], False) ]
      -- a missed deadline says so and carries its deadline: carol's, the earliest, decides the three
      let alice = "Tenant OF \"Alice\""
          bob = "Tenant OF \"Bob\""
          carol = "Tenant OF \"Carol\""
      verdictRows b `shouldBe` Set.fromList
        [ ([alice, bob], [missed alice 14, missed bob 14], [0, 1], False)
        , ([alice, bob, carol], [missed alice 14, missed bob 14, missed carol 5], [2], False)
        , ([alice, carol], [missed alice 14, missed carol 5], [1], False)
        , ([alice], [missed alice 14], [0], False)
        , ([bob, carol], [missed bob 14, missed carol 5], [1], False)
        , ([bob], [missed bob 14], [0], False)
        , ([carol], [missed carol 5], [0], False) ]
      -- the action a failure missed and the reason of a declared breach are written as the evaluator prints them
      let failureValues k x = [ v | o <- breachedIn x, Just (Aeson.Array fs) <- [field "failures" o], Aeson.Object fo <- toList fs, Just v <- [str k fo] ]
      failureValues "action" b `shouldSatisfy` (\ as -> not (null as) && all (Text.isInfixOf "Sign") as)
      nub (failureValues "reason" n) `shouldSatisfy` (\ rs -> not (null rs) && all (Text.isInfixOf "late") rs)
      -- and the action it missed is written beside it
      forM_ (breachedIn b) \ o -> case field "failures" o of
        Just (Aeson.Array fs) -> forM_ (toList fs) \ x -> case x of
          Aeson.Object fo -> keys fo `shouldSatisfy` (\ ks -> "action" `elem` ks && "deadline" `elem` ks)
          _ -> expectationFailure "a failure that is not an object"
        _ -> expectationFailure "a breached state with no failures array"
    it "the text output and the dot picture say who decides, where fewer decide than the breach names, and when it may still grow" do
      g <- exploreSrc src "two clocks" json []
      let text = renderGraph g
          decidedLines = [ l | l <- Text.lines text, "    breach decided by" `Text.isPrefixOf` l ]
      -- of the three states that name both, two are decided by one: the one decided by both says nothing
      sort decidedLines `shouldBe` ["    breach decided by alice", "    breach decided by bob"]
      graphDot g `shouldSatisfy` Text.isInfixOf "decided by alice"
      graphDot g `shouldSatisfy` Text.isInfixOf "decided by bob"
      n <- exploreSrc src "nobody because" json []
      renderGraph n `shouldSatisfy` Text.isInfixOf "    breach decided by (nobody named)\n"
      graphDot n `shouldSatisfy` Text.isInfixOf "decided by (nobody named)"
      h <- exploreSrc src "breach at once" json []
      renderGraph h `shouldSatisfy` Text.isInfixOf "    breach may still grow\n"
      graphDot h `shouldSatisfy` Text.isInfixOf "may still grow"
    it "the explorer's verdict equals the evaluator's on the path that first reached each breached state" do
      forM_ ["two clocks", "two clocks, either side", "nobody because", "breach at once", "staggered signing"] \ name -> do
        (checked, wrong) <- pathVerdictsOfSource src name Nothing
        (name, checked > 0, wrong) `shouldBe` (name, True, [])
    it "the regions graph has every breach verdict that a grid trying every instant has, and no other" do
      forM_ ["two clocks", "two clocks, either side", "nobody because", "breach at once", "staggered signing"] \ name -> do
        r <- exploreSrc src name json []
        gr <- exploreSrc src name json {eoTime = Grid 1, eoUntil = Just 20} []
        (name, verdictRows r) `shouldBe` (name, verdictRows gr)
    it "a use of a rule beside a lost ROR side is still carried past a breach: the number of waiting steps at its site is not the test" do
      -- erin's use of `duty` stays live on the right side while dave's, on the side carol's act loses, still runs (#1217) and
      -- leaves a waiting step at the same site. A guard that refused a site where the live obligations and the waiting
      -- steps differ in number dropped erin's duty and states with it (78 became 69 on the command line, before the lost
      -- side's own running duty was carried too); `l4 run` carries it. The count is this suite's own, and it moves when
      -- the key does: it explores with the default options and no library.
      g <- exploreSrc src "stale" json []
      -- (142 became 132 when a lost side's duties were let go as soon as time went on, legalese/l4-ide#1200;
      -- 132 became 148 when a provisional breach got its tick, legalese/l4-ide#1503: the clock leaving the instant
      -- of the provisional states reaches 16 states that were not in the graph)
      length g.gStates `shouldBe` 148
      [ v | s <- g.gStates, Just v <- [s.snVerdict], map (.beParty) v.bvFailures == [Just "erin", Just "alice"] ] `shouldSatisfy` (not . null)
    it "over the corpus files where a merge could have lost the order: every breached state has the evaluator's verdict on its path" do
      listing <- Text.readFile (root </> "jl4/examples/explore/breach-order/corpus-files.txt")
      let files = [ Text.unpack l | l <- Text.lines listing, not (Text.null l), not ("#" `Text.isPrefixOf` l) ]
      results <- forM files \ f -> do
        fsrc <- Text.readFile (root </> f)
        r <- corpusVerdicts fsrc
        pure (f, r)
      let skipped = [ f | (f, Nothing) <- results ]
          done = [ (f, r) | (f, Just r) <- results ]
      -- a file that imports a sibling file cannot be read alone and would be the only kind not checked: none is listed now
      sort skipped `shouldBe` []
      -- every other file explored, and had walks checked
      -- no library is loaded here (the command line loads it), so a start written as a date is not read and a
      -- contract that calls a library function (`elem`, `filter`) cannot run at its outset: the explorer says
      -- so, and nothing else is refused
      let noLibrary e = any (`Text.isInfixOf` e) ["is neither a number nor a date the explorer can read", "is not in scope"]
          failures = [ (f, e) | (f, (failed, _, _)) <- done, e <- failed ]
      [ fe | fe@(_, e) <- failures, not (noLibrary e) ] `shouldBe` []
      sort (map fst failures) `shouldBe`
        [ "jl4/examples/ok/declared-breach-instant.l4"
        , "jl4/examples/ok/every/run-anchors.l4"
        , "jl4/examples/ok/every/run-anchors.l4"
        , "jl4/examples/ok/every/run-in.l4"
        , "jl4/examples/ok/every/run-in.l4"
        , "jl4/examples/ok/every/run-in.l4"
        , "jl4/tests-cli/fixtures/breach-text/declared-breach.l4" ]
      [ f | (f, (_, checked, _)) <- done, checked == 0 ] `shouldBe` []
      sum [ checked | (_, (_, checked, _)) <- done ] `shouldSatisfy` (>= 800)
      [ (f, w) | (f, (_, _, ws)) <- done, w <- ws ] `shouldBe` []
  describe "15. a lost ROR side is in the state (legalese/l4-ide#1217)" do
    root <- runIO (getCurrentDirectory >>= findBreachOrderRoot)
    src <- runIO (Text.readFile (root </> "jl4/examples/explore/breach-order/breach-order.l4"))
    let walk name evs = do
          g <- exploreSrc src name defaultExploreOptions []
          rig <- rigOfSource src
          walkSays rig g evs
        act who what at = "PARTY " <> who <> " DOES " <> what <> " AT " <> at
        go who at = act who "go" at
        names = map Just
    it "the issue: after dave's act and then erin's the breach names dave and erin; after carol's and then erin's, carol and erin" do
      (gd, ed, sd) <- walk "lost side" [go "dave" "0", go "erin" "0"]
      (gc, ec, sc) <- walk "lost side" [go "carol" "0", go "erin" "0"]
      ed `shouldBe` Just (names ["dave", "erin"])
      ec `shouldBe` Just (names ["carol", "erin"])
      gd `shouldBe` ed
      gc `shouldBe` ec
      -- the two histories are two states, from the first act on
      sd `shouldSatisfy` (/= sc)
    it "the mirror image, the lost side on the right: the breach names erin and then the one that lost it" do
      (gd, ed, sd) <- walk "lost right" [go "dave" "0", go "erin" "0"]
      (gc, ec, sc) <- walk "lost right" [go "carol" "0", go "erin" "0"]
      ed `shouldBe` Just (names ["erin", "dave"])
      ec `shouldBe` Just (names ["erin", "carol"])
      gd `shouldBe` ed
      gc `shouldBe` ec
      sd `shouldSatisfy` (/= sc)
    it "a lost side that is an alternative of another ROR" do
      forM_ [ [go "dave" "0", go "erin" "0", go "fay" "0"]
            , [go "carol" "0", go "erin" "0", go "fay" "0"]
            , [go "dave" "0", go "fay" "0", go "erin" "0"]
            , [go "carol" "0", go "fay" "0", go "erin" "0"] ] \ evs -> do
        (g, e, _) <- walk "lost nested" evs
        (evs, e) `shouldSatisfy` (isJust . snd)
        (evs, g) `shouldBe` (evs, e)
    it "a lost side whose duty is still running: the duty's failure joins the breach, whoever lost the side" do
      -- carol's act loses the left side. erin's, on the same day, loses the ROR, and dave's duty (due on day 5) goes on
      (g1, e1, _) <- walk "lost running" [go "carol" "0", go "erin" "0", "WAITUNTIL OF 6"]
      e1 `shouldBe` Just (names ["carol", "dave", "erin"])
      g1 `shouldBe` e1
      -- dave does his duty, on the day the left side was lost: nothing of his is named
      (g2, e2, _) <- walk "lost running" [go "carol" "0", act "dave" "stop" "0", go "erin" "0"]
      e2 `shouldBe` Just (names ["carol", "erin"])
      g2 `shouldBe` e2
      -- carol's act and erin's fall on the day dave's duty is due
      (g3, e3, _) <- walk "lost running" [go "carol" "5", go "erin" "5", "WAITUNTIL OF 6"]
      e3 `shouldBe` Just (names ["carol", "dave", "erin"])
      g3 `shouldBe` e3
    it "a duty on a lost side is over at the next instant: it is tried at the clock and nowhere else, and nothing is left untried (legalese/l4-ide#1200)" do
      -- erin's breach is then later than carol's, and decides alone, whatever dave does
      (g1, e1, s1) <- walk "lost running" [go "carol" "0", go "erin" "1"]
      e1 `shouldBe` Just (names ["erin"])
      g1 `shouldBe` e1
      g <- exploreSrc src "lost running" defaultExploreOptions []
      [ st.snTerminal | st <- g.gStates, Just st.snId == s1 ] `shouldBe` [True]
      (_, _, afterCarol) <- walk "lost running" [go "carol" "0"]
      let from1 = [ (t.tnLabel, Text.unwords (Text.words (prettyLayout ev)))
                  | t <- g.gTransitions, Just t.tnFrom == afterCarol
                  , Just ev <- [Map.lookup (t.tnFrom, t.tnLabel, t.tnTo) g.gEdgeEvents] ]
      [ ev | (l, ev) <- from1, "dave" `Text.isInfixOf` l ] `shouldBe` [act "dave" "stop" "0"]
      [ l | (l, _) <- from1, "deadline 5" `Text.isInfixOf` l ] `shouldBe` []
      -- the contract calls a rule with an input party beside breaches by constructors, and the
      -- note on breach sites that print alike (legalese/l4-ide#1377) names that, though a run does
      -- not confuse them: it is the only thing left untried
      [ u.unWhat | u <- g.gCoverage.cvUntried ] `shouldSatisfy` all ("lost-side failures whose BREACH sites print alike" ==)
      (null g.gCoverage.cvRefused && null g.gCoverage.cvStops) `shouldBe` True
    it "one party who breaks one promise or two is named once or twice, as the evaluator names her" do
      -- carol's act at 0 breaks both promises (the second is still open); after time passes day 2 her act breaks only the first
      (g1, e1, s1) <- walk "twice" [go "carol" "0", go "erin" "0"]
      (g2, e2, s2) <- walk "twice" ["WAITUNTIL OF 3", go "carol" "3", go "erin" "3"]
      e1 `shouldBe` Just (names ["carol", "carol", "erin"])
      e2 `shouldBe` Just (names ["carol", "erin"])
      g1 `shouldBe` e1
      g2 `shouldBe` e2
      s1 `shouldSatisfy` (/= s2)
    it "one party who loses either of two sides, for different reasons, is named once, whichever she lost" do
      (gw, ew, sw) <- walk "which reason" ["PARTY carol DOES stop AT 0", go "carol" "1", go "gus" "1"]
      (gs, es, ss) <- walk "which reason" [go "carol" "0", act "carol" "stop" "1", go "gus" "1"]
      ew `shouldBe` Just (names ["carol", "gus"])
      es `shouldBe` Just (names ["carol", "gus"])
      gw `shouldBe` ew
      gs `shouldBe` es
      -- who is named is the same whichever she lost, but the reason she gave is not (below): two states
      sw `shouldNotBe` ss
    it "and with the reason she gave for the side she lost (legalese/l4-ide#1225)" do
      -- the breach after `stop` then `go` says BECAUSE "went" and the one after `go` then `stop` says BECAUSE "stopped".
      -- The step log holds the reason of a declared breach that is a text written out, so the two histories are two
      -- states, and each has the reason a run gives it
      g <- exploreSrc src "which reason" defaultExploreOptions []
      rig <- rigOfSource src
      let reasonsAfter evs = do
            (_, _, end) <- walkSays rig g evs
            pure [ [ r | e <- v.bvFailures, Just r <- [e.beReason] ] | st <- g.gStates, Just st.snId == end, Just v <- [st.snVerdict] ]
      w <- reasonsAfter ["PARTY carol DOES stop AT 0", go "carol" "1", go "gus" "1"]
      s <- reasonsAfter [go "carol" "0", act "carol" "stop" "1", go "gus" "1"]
      (w, s) `shouldBe` ([["\"went\""]], [["\"stopped\""]])
    it "the regions graph of each has the breach verdicts that a grid trying every instant has, and the evaluator's verdict on the path that first reached each" do
      forM_ ["lost side", "lost right", "lost running", "lost nested", "stale", "twice", "which reason"] \ name -> do
        let breachVerdicts g = Set.fromList [ (map (.beParty) v.bvFailures, v.bvDecisive, v.bvProvisional) | st <- g.gStates, Just v <- [st.snVerdict] ]
        r <- exploreSrc src name defaultExploreOptions []
        gr <- exploreSrc src name defaultExploreOptions {eoTime = Grid 1, eoUntil = Just 14} []
        (name, breachVerdicts r) `shouldBe` (name, breachVerdicts gr)
        (checked, wrong) <- pathVerdictsOfSource src name Nothing
        (name, checked > 0, wrong) `shouldBe` (name, True, [])
  describe "16. what a lost side still runs is named where it is not carried (legalese/l4-ide#1225)" do
    root <- runIO (getCurrentDirectory >>= findBreachOrderRoot)
    src <- runIO (Text.readFile (root </> "jl4/examples/explore/breach-order/breach-order.l4"))
    let unreadAfter name evs = do
          g <- exploreSrc src name defaultExploreOptions []
          rig <- rigOfSource src
          (_, _, end) <- walkSays rig g evs
          pure (end, [ st.snUnread | st <- g.gStates, Just st.snId == end ], g)
    it "the members of an EVERY on the lost side are named unread after the act that lost it" do
      (end, unread, g) <- unreadAfter "lost fork" ["PARTY carol DOES go AT 0"]
      end `shouldSatisfy` isJust
      concat unread `shouldSatisfy` (not . null)
      coverageComplete g.gCoverage `shouldBe` False
    it "the duties of a lost side that cannot be told apart from the live ones are named unread" do
      (end, unread, _) <- unreadAfter "twins" ["PARTY carol DOES go AT 0"]
      end `shouldSatisfy` isJust
      concat unread `shouldSatisfy` (not . null)
    it "a side lost by its barrier's join deadline is let go with the fork beside it, and names it unread where an ROR runs one side after the other" do
      let lost = ["PARTY dave DOES stop AT 0", "WAITUNTIL OF 6"]
      (end, unread, g) <- unreadAfter "lost by join" lost
      end `shouldSatisfy` isJust
      concat unread `shouldBe` []
      coverageComplete g.gCoverage `shouldBe` True
      -- a side that could read an input that is not known (`unknown`, which the file assumes for `sibling fork`) keeps the ROR off the in-step path (NORM-LOG-SPEC N17)
      let held = Text.replace "ONCE ALL HAVE WITHIN 5 HENCE FULFILLED)" "ONCE ALL HAVE WITHIN 5 HENCE (IF FALSE AND unknown THEN FULFILLED ELSE FULFILLED))" src
      held `shouldSatisfy` (/= src)
      heldGraph <- exploreSrc held "lost by join" defaultExploreOptions []
      rig <- rigOfSource held
      (_, _, heldEnd) <- walkSays rig heldGraph lost
      heldEnd `shouldSatisfy` isJust
      concat [ st.snUnread | st <- heldGraph.gStates, Just st.snId == heldEnd ] `shouldSatisfy` (not . null)
    it "the other side of an ROR that was fulfilled names the fork it still runs unread, with no failure in the log" do
      (end, unread, _) <- unreadAfter "sibling fork" ["PARTY bob DOES go AT 0", "PARTY alice DOES go AT 1"]
      end `shouldSatisfy` isJust
      concat unread `shouldSatisfy` (not . null)
    it "a barrier that is not on a lost side, and a lost side whose duty is carried, name nothing in a state that is not in breach" do
      forM_ ["staggered signing", "lost running", "lost side", "lost right", "lost nested", "twice"] \ name -> do
        g <- exploreSrc src name defaultExploreOptions []
        (name, [ st.snId | st <- g.gStates, isNothing st.snVerdict, not (null st.snUnread) ]) `shouldBe` (name, [])
  describe "17. a party that is a rule's input, handed a call (legalese/l4-ide#1193)" do
    root <- runIO (getCurrentDirectory >>= findBreachOrderRoot)
    src <- runIO (Text.readFile (root </> "jl4/examples/explore/unforced-party/unforced-party.l4"))
    let exploreNamed name = do
          g <- exploreSrc src name defaultExploreOptions []
          pure (g, [ t.tnLabel | t <- g.gTransitions, t.tnKind == EdgeAct ])
    forM_
      [ ("argument is a name", "PARTY Ann DOES complain")
      , ("argument is a call", "PARTY Ann DOES complain")
      , ("party is a call on a call", "PARTY Bob DOES complain")
      , ("call on the rule's own input", "PARTY Ann DOES complain")
      ] \ (name, act) ->
      it ("tries the act of the party it is handed, spelled by who does it: " <> Text.unpack name) do
        (g, actLabels) <- exploreNamed name
        coverageComplete g.gCoverage `shouldBe` True
        actLabels `shouldSatisfy` any (act `Text.isInfixOf`)
    it "says why a party it cannot read back is not tried, in the rule's own words and never as an internal error" do
      (g, _) <- exploreNamed "ten rules deep"
      let notes = [ n.unWhat <> " " <> n.unWhy | n <- g.gCoverage.cvUntried ]
      notes `shouldSatisfy` any ("the party reads `w`" `Text.isInfixOf`)
      notes `shouldSatisfy` all (not . ("Internal error" `Text.isInfixOf`))
    -- what is not the contract's own to work out is refused, with a reason, and never drawn as
    -- another party's act: a call that reads a section GIVEN a WITH supplies, a function the
    -- rule holds, and a call too large to read back
    readsSrc <- runIO (Text.readFile (root </> "jl4/examples/explore/unforced-party/unforced-party-reads.l4"))
    let exploreReads name = do
          g <- exploreSrc readsSrc name defaultExploreOptions []
          pure ( g
               , [ n.unWhat <> " " <> n.unWhy | n <- g.gCoverage.cvUntried ]
               , [ t.tnLabel | t <- g.gTransitions, t.tnKind == EdgeAct ] )
    forM_
      [ ("a call that reads a section GIVEN", "a section GIVEN, which a WITH can supply")
      , ("an in-place call that reads a section GIVEN", "a section GIVEN, which a WITH can supply")
      , ("a local function", "the party reads `pick`")
      , ("a function input", "the party reads `f`")
      , ("a chain too wide to read back", "too large to read back")
      ] \ (name, why) ->
      it ("refuses with a reason, not an internal error: " <> Text.unpack name) do
        (g, notes, _) <- exploreReads name
        coverageComplete g.gCoverage `shouldBe` False
        notes `shouldSatisfy` any (why `Text.isInfixOf`)
        notes `shouldSatisfy` all (not . ("Internal error" `Text.isInfixOf`))
    forM_ ["a call that reads a section GIVEN", "an in-place call that reads a section GIVEN"] \ name ->
      it ("does not draw the act of the party the GIVEN names where a WITH supplies another: " <> Text.unpack name) do
        (_, _, acts) <- exploreReads name
        filter ("DOES pay" `Text.isInfixOf`) acts `shouldBe` []
  describe "18. a deadline counted from THE ARMING is in the state under --grid (legalese/l4-ide#1489)" do
    -- P may counter-sign (z) within 4 days; then P must pay (x) on day 6; then Q must deliver (y)
    -- within 5 days of the counter-signing. Counter-signed on day 0, delivery is due on day 5;
    -- counter-signed on day 4, it is due on day 9. Both histories are at clock 6 after the
    -- payment, and the text of what they wait on is the same.
    let armedSrc = Text.unlines
          [ "DECLARE Who IS ONE OF P, Q"
          , "DECLARE Step IS ONE OF x, y, z"
          , "GIVETH A DEONTIC Who Step"
          , "e MEANS"
          , "  PARTY P MAY z WITHIN 4"
          , "    HENCE (PARTY P MUST x WITHIN 0 OF 6 HENCE (PARTY Q MUST y WITHIN 5 OF THE ARMING))" ]
        -- a state is named by the history that first reached it: two histories with one key are one state, named by the first
        paidAfter zAt = [ "PARTY P DOES z AT " <> zAt, "PARTY P DOES x AT 6" ]
        statesAfter g evs = [ st | st <- g.gStates, st.snEvents == evs ]
        gridOf = exploreSrc armedSrc "e" defaultExploreOptions {eoTime = Grid 1, eoUntil = Just 12} []
        edgesAfter g evs = [ (t, st') | st <- statesAfter g evs, t <- g.gTransitions, t.tnFrom == st.snId, st' <- g.gStates, st'.snId == t.tnTo ]
    -- (the control: the first history to reach this state is this one, so the state is there with or without the fix)
    it "after the counter-signing on day 0 and the payment on day 6 the delivery is due on day 5, and a delivery then breaches, as l4 run says" do
      g <- gridOf
      [ t.tnLabel | (t, _) <- edgesAfter g (paidAfter "0"), t.tnKind == EdgeTick ] `shouldBe` ["time passes the deadline 5 (WAITUNTIL 6)"]
      let deliveries = [ st' | (t, st') <- edgesAfter g (paidAfter "0"), t.tnKind == EdgeAct ]
      (not (null deliveries), all (isJust . (.snVerdict)) deliveries) `shouldBe` (True, True)
    it "after the counter-signing on day 4 and the payment on day 6 the delivery is due on day 9, and a delivery then fulfils, as l4 run says: the day it counts from is in the state" do
      g <- gridOf
      [ t.tnLabel | (t, _) <- edgesAfter g (paidAfter "4"), t.tnKind == EdgeTick ] `shouldBe` ["time passes the deadline 9 (WAITUNTIL 10)"]
      let deliveries = [ st' | (t, st') <- edgesAfter g (paidAfter "4"), t.tnKind == EdgeAct ]
      (not (null deliveries), any (isJust . (.snVerdict)) deliveries) `shouldBe` (True, False)
    -- the same, with the duty that arms the delivery still waiting when the clock reaches it, beside another duty
    -- that R meets on day 1: at clock 1 both histories wait on P's payment, due on day 8 in both, and print alike
    -- (after R's act the duty has looked at an event, and its residual counts its deadline from the clock);
    -- only the day on which the payment duty was entered tells them apart, and the delivery counts 5 days
    -- from it (legalese/l4-ide#1489, the review of the first mend)
    let parallelSrc = Text.unlines
          [ "DECLARE Who IS ONE OF P, Q, R"
          , "DECLARE Step IS ONE OF x, y, z, w"
          , "GIVETH A DEONTIC Who Step"
          , "e MEANS"
          , "  (PARTY P MAY z WITHIN 4"
          , "    HENCE (PARTY P MUST x WITHIN 0 OF 8 HENCE (PARTY Q MUST y WITHIN 5 OF THE ARMING)))"
          , "  RAND (PARTY R MAY w WITHIN 4)" ]
        gridParallel = exploreSrc parallelSrc "e" defaultExploreOptions {eoTime = Grid 1, eoUntil = Just 10} []
        parallelAfter zAt = [ "PARTY P DOES z AT " <> zAt, "PARTY R DOES w AT 1", "PARTY P DOES x AT 2" ]
        -- a history is followed along the edges of the graph, not looked up by the first path to a state: that path may be another
        followIn g = foldl step (Just 0)
          where
            step (Just i) e = case
              [ t.tnTo | t <- g.gTransitions, t.tnFrom == i
                       , Just ev <- [Map.lookup (t.tnFrom, t.tnLabel, t.tnTo) g.gEdgeEvents]
                       , Text.unwords (Text.words (prettyLayout ev)) == e ] of
                next : _ -> Just next
                [] -> Nothing
            step Nothing _ = Nothing
        ticksAfter g walk = [ t.tnLabel | Just i <- [followIn g walk], t <- g.gTransitions, t.tnFrom == i, t.tnKind == EdgeTick ]
        -- the two histories are both in the graph, in two states, and the delivery is due on the day each one's run says
        twoStates g walkA walkB ticksA ticksB = do
          (isJust (followIn g walkA), isJust (followIn g walkB)) `shouldBe` (True, True)
          followIn g walkA `shouldNotBe` followIn g walkB
          (ticksAfter g walkA, ticksAfter g walkB) `shouldBe` (ticksA, ticksB)
    it "when the duty that arms the delivery was entered on day 0 or on day 1, and waited beside another until day 1, the delivery is due on day 5 or on day 6, in two states" do
      g <- gridParallel
      twoStates g (parallelAfter "0") (parallelAfter "1") ["time passes the deadline 5 (WAITUNTIL 6)"] ["time passes the deadline 6 (WAITUNTIL 7)"]
    -- a barrier hands on its HENCE through its members, which hold a sentinel and not the HENCE itself: the delivery
    -- after ONCE ALL HAVE counts from when the barrier was armed, on day 0 or on day 1
    let barrierSrc = Text.unlines
          [ "DECLARE Actor IS ONE OF"
          , "    Landlord HAS name IS A STRING"
          , "    Tenant   HAS name IS A STRING"
          , "DECLARE Action IS ONE OF"
          , "    Sign    HAS signer IS AN Actor"
          , "    Deliver HAS who    IS AN Actor"
          , "    Start   HAS who    IS AN Actor"
          , "    Wave    HAS who    IS AN Actor"
          , "theLandlord MEANS Landlord OF \"Ms Ng\""
          , "alice       MEANS Tenant OF \"Alice\""
          , "bob         MEANS Tenant OF \"Bob\""
          , "tenants     MEANS LIST alice, bob"
          , "GIVETH A DEONTIC Actor Action"
          , "fe MEANS"
          , "  (PARTY alice MAY Start alice WITHIN 4"
          , "    HENCE (EVERY Tenant t IN tenants MUST Sign t WITHIN 0 OF 12"
          , "             ONCE ALL HAVE"
          , "             HENCE (PARTY theLandlord MUST Deliver theLandlord WITHIN 5 OF THE ARMING)))"
          , "  RAND (PARTY bob MAY Wave bob WITHIN 4)" ]
        barrierAfter startAt =
          [ "PARTY alice DOES Start OF alice AT " <> startAt, "PARTY Tenant OF \"Bob\" DOES Wave OF (Tenant OF \"Bob\") AT 1"
          , "PARTY Tenant OF \"Alice\" DOES Sign OF (Tenant OF \"Alice\") AT 2", "PARTY Tenant OF \"Bob\" DOES Sign OF (Tenant OF \"Bob\") AT 2" ]
    it "when the barrier was armed on day 0 or on day 1, and waited beside another duty until day 1, the delivery after it is due on day 5 or on day 6, in two states" do
      g <- exploreSrc barrierSrc "fe" defaultExploreOptions {eoTime = Grid 1, eoUntil = Just 8} []
      twoStates g (barrierAfter "0") (barrierAfter "1") ["time passes the deadline 5 (WAITUNTIL 6)"] ["time passes the deadline 6 (WAITUNTIL 7)"]
    -- one continuation handed to two branches: once the first is worked out it is an obligation, and the second is armed
    -- at another instant than the first
    let sharedSrc = Text.unlines
          [ "DECLARE Who IS ONE OF P, Q, R"
          , "DECLARE Step IS ONE OF x, y, z, w, v"
          , "GIVEN k IS A DEONTIC Who Step"
          , "GIVETH A DEONTIC Who Step"
          , "both k MEANS"
          , "  (PARTY P MAY z WITHIN 4"
          , "     HENCE (PARTY P MUST x WITHIN 0 OF 8 HENCE k))"
          , "  RAND"
          , "  (PARTY R MAY w WITHIN 4"
          , "     HENCE (PARTY R MUST v WITHIN 0 OF 8 HENCE k))"
          , "GIVETH A DEONTIC Who Step"
          , "e MEANS both (PARTY Q MUST y WITHIN 5 OF THE ARMING)" ]
        sharedAfter = [ "PARTY R DOES w AT 0", "PARTY P DOES z AT 1", "PARTY P DOES x AT 2", "PARTY Q DOES y AT 3", "PARTY R DOES v AT 4" ]
        sharedLate = [ "PARTY P DOES z AT 1", "PARTY R DOES w AT 1", "PARTY P DOES x AT 2", "PARTY Q DOES y AT 3", "PARTY R DOES v AT 4" ]
    it "when R's duty was entered on day 0 or on day 1, the delivery after it is due on day 5 or on day 6, in two states, though the continuation was worked out once for P's" do
      g <- exploreSrc sharedSrc "e" defaultExploreOptions {eoTime = Grid 1, eoUntil = Just 8} []
      twoStates g sharedAfter sharedLate ["time passes the deadline 5 (WAITUNTIL 6)"] ["time passes the deadline 6 (WAITUNTIL 7)"]
    -- THE ARMING two duties down is that duty's own: the state does not keep when the first was armed for it
    -- (305 states at --grid 1 --until 12, where a key that kept it drew 319, measured on the build before 2026-12-29).
    -- The count is this contract's, and it moves with anything that changes what the explorer draws; the 319 is what
    -- fails it when the pruning is taken out
    let deepSrc = Text.unlines
          [ "DECLARE Who IS ONE OF P, Q, R, S"
          , "DECLARE Step IS ONE OF x, y, z, w, s"
          , "GIVETH A DEONTIC Who Step"
          , "e MEANS"
          , "  (PARTY P MAY z WITHIN 4"
          , "    HENCE (PARTY P MUST x WITHIN 0 OF 8"
          , "      HENCE (PARTY S MUST s WITHIN 20"
          , "        HENCE (PARTY Q MUST y WITHIN 5 OF THE ARMING))))"
          , "  RAND (PARTY R MAY w WITHIN 4)" ]
    it "does not keep when a duty was armed for a continuation that reads only the arming of a duty after it" do
      g <- exploreSrc deepSrc "e" defaultExploreOptions {eoTime = Grid 1, eoUntil = Just 12} []
      length g.gStates `shouldBe` 305
    -- a rule that comes round (a rent that is owed again) names itself: the test of what it hands on followed the name for ever
    -- when the module wrote THE ARMING anywhere (22 states at --grid 1 --until 12; before 2026-12-29 the exploration did not end)
    let rentSrc = Text.unlines
          [ "DECLARE Who IS ONE OF P, Q"
          , "DECLARE Step IS ONE OF x, y"
          , "GIVETH A DEONTIC Who Step"
          , "unused MEANS PARTY Q MUST y WITHIN 5 OF THE ARMING"
          , "GIVETH A DEONTIC Who Step"
          , "rent MEANS PARTY Q MUST y WITHIN 5 HENCE rent"
          , "GIVETH A DEONTIC Who Step"
          , "e MEANS PARTY P MUST x WITHIN 5 HENCE rent" ]
    it "ends on a rule that names itself, in a module that writes THE ARMING elsewhere" do
      r <- timeout 120000000 (exploreSrc rentSrc "e" defaultExploreOptions {eoTime = Grid 1, eoUntil = Just 12} [])
      fmap (length . (.gStates)) r `shouldBe` Just 22
    -- a continuation worked out once, and handed to two branches, that is a compound: its operands are read for what counts
    -- from the arming, as a lone obligation is
    let compoundSrc = Text.unlines
          [ "DECLARE Who IS ONE OF P, Q, R, S"
          , "DECLARE Step IS ONE OF x, y, z, w, v, s"
          , "GIVEN k IS A DEONTIC Who Step"
          , "GIVETH A DEONTIC Who Step"
          , "both k MEANS"
          , "  (PARTY P MAY z WITHIN 4"
          , "     HENCE (PARTY P MUST x WITHIN 0 OF 8 HENCE k))"
          , "  RAND"
          , "  (PARTY R MAY w WITHIN 4"
          , "     HENCE (PARTY R MUST v WITHIN 0 OF 8 HENCE k))"
          , "GIVETH A DEONTIC Who Step"
          , "e2 MEANS both ((PARTY Q MUST y WITHIN 5 OF THE ARMING) RAND (PARTY S MUST s WITHIN 20))" ]
        compoundA = [ "PARTY R DOES w AT 0", "PARTY P DOES z AT 1", "PARTY P DOES x AT 2" ]
        compoundB = [ "PARTY P DOES z AT 1", "PARTY R DOES w AT 1", "PARTY P DOES x AT 2" ]
    it "when a RAND handed to two branches was armed on day 0 or on day 1, the histories are two states" do
      g <- exploreSrc compoundSrc "e2" defaultExploreOptions {eoTime = Grid 1, eoUntil = Just 3} []
      (isJust (followIn g compoundA), isJust (followIn g compoundB)) `shouldBe` (True, True)
      followIn g compoundA `shouldNotBe` followIn g compoundB
    -- the same, for every other form in which a continuation already worked out can be handed on: an EVERY, a field of
    -- a record, a cell of a list, a function that is called where it is handed on, a duty whose guard reads THE ARMING,
    -- and a rule that a RECALL works out again (what it first answered does not count from the arming, what it answers
    -- after the record does)
    let who = "DECLARE Who IS ONE OF P, Q, R, S"
        step = "DECLARE Step IS ONE OF x, y, z, w, v, s"
        delivery = "PARTY Q MAY y WITHIN 5 OF THE ARMING HENCE (PARTY S MAY s WITHIN 3)"
        contract = "GIVETH A DEONTIC Who Step"
        handing decls givenK next k = Text.unlines $ [who, step] <> decls <>
          [ "GIVEN k IS " <> givenK
          , contract
          , "both k MEANS"
          , "  (PARTY P MAY z WITHIN 4 HENCE (PARTY P MUST x WITHIN 0 OF 8 HENCE (" <> next <> ")))"
          , "  RAND (PARTY R MAY w WITHIN 4 HENCE (PARTY R MUST v WITHIN 0 OF 8 HENCE (" <> next <> ")))"
          , contract
          , "e MEANS both (" <> k <> ")" ]
        plainly = handing [] "A DEONTIC Who Step" "k"
        handedOn =
          [ ("an EVERY ... ONCE ALL HAVE", plainly "EVERY t IN (LIST Q) MAY y WITHIN 5 OF THE ARMING ONCE ALL HAVE HENCE (PARTY S MAY s WITHIN 3)", [])
          , ("an EVERY ... UPON EACH", plainly "EVERY t IN (LIST Q) MAY y WITHIN 5 OF THE ARMING UPON EACH HENCE (PARTY S MAY s WITHIN 3)", [])
          , ("a field of a record", handing ["DECLARE Terms HAS next IS A DEONTIC Who Step"] "A Terms" "k's next" ("Terms WITH next IS (" <> delivery <> ")"), [])
          , ("a cell of a list", handing ["GIVEN l IS A LIST OF DEONTIC Who Step", contract, "one l MEANS", "  CONSIDER l", "    WHEN EMPTY THEN FULFILLED", "    WHEN a FOLLOWED BY more THEN a"]
              "A LIST OF DEONTIC Who Step" "one k" ("LIST (" <> delivery <> ")"), [])
          , ("a function", handing [] "A FUNCTION FROM NUMBER TO DEONTIC Who Step" "k 1" ("GIVEN n YIELD (" <> delivery <> ")"), [])
          , ("a duty whose guard reads THE ARMING", plainly "PARTY Q MAY y PROVIDED THE TIME OF THE ACTION AT LEAST (THE ARMING PLUS 5) WITHIN 0 OF 8 HENCE (PARTY S MAY s WITHIN 3)", [])
          , ("a rule that a RECALL works out again", handing ["GIVEN m IS A MAYBE BOOLEAN", "GIVETH A BOOLEAN", "`is set` m MEANS", "  CONSIDER m", "    WHEN NOTHING THEN FALSE", "    WHEN JUST b THEN b"] "A DEONTIC Who Step" "k"
              ("IF `is set` (RECALL Q's `flag`) THEN (" <> delivery <> ") ELSE (PARTY Q MAY y WITHIN 0 OF 3 HENCE (RECORD `flag` IS TRUE HENCE FULFILLED))"), ["PARTY Q DOES y AT 3"]) ]
    forM_ handedOn \ (form, src, further) ->
      it ("when " <> form <> " was handed to two branches and one was armed on day 0 or on day 1, the histories are two states") do
        g <- exploreSrc src "e" defaultExploreOptions {eoTime = Grid 1, eoUntil = Just 4} []
        let (a, b) = (compoundA <> further, compoundB <> further)
        (isJust (followIn g a), isJust (followIn g b)) `shouldBe` (True, True)
        followIn g a `shouldNotBe` followIn g b
    -- an instant that the guard of a live duty reads is in no deadline: Q may claim (y) up to day 5 and from 5 days
    -- after the counter-signing, so on day 5 only the history that signed on day 0 can
    let guarded k decls = Text.unlines $ [who, step] <> decls <>
          [ contract
          , "e MEANS"
          , "  (PARTY P MAY z WITHIN 4 HENCE (PARTY P MUST x WITHIN 0 OF 8 HENCE (" <> k <> ")))"
          , "  RAND (PARTY R MAY w WITHIN 4)" ]
        claim t = "PARTY Q MAY y PROVIDED THE TIME OF THE ACTION AT LEAST (" <> t <> " PLUS 5) WITHIN 0 OF 5 HENCE (PARTY S MAY s WITHIN 3)"
        guards =
          [ ("in the guard", guarded (claim "THE ARMING") [])
          , ("under a WHERE name", guarded ("(" <> claim "t" <> ") WHERE t MEANS THE ARMING") [])
          , ("as an argument", guarded "mk THE ARMING" ["GIVEN a IS A NUMBER", contract, "mk a MEANS " <> claim "a"]) ]
        claimsOnDay5 g walk = or [ "PARTY S MAY s" `Text.isInfixOf` st.snResidual | Just i <- [followIn g (walk <> ["PARTY Q DOES y AT 5"])], st <- g.gStates, st.snId == i ]
    forM_ guards \ (form, src) ->
      it ("when the guard of a live duty reads THE ARMING, written " <> form <> ", the histories are two states, and only one can claim") do
        g <- exploreSrc src "e" defaultExploreOptions {eoTime = Grid 1, eoUntil = Just 6} []
        (isJust (followIn g (parallelAfter "0")), isJust (followIn g (parallelAfter "1"))) `shouldBe` (True, True)
        followIn g (parallelAfter "0") `shouldNotBe` followIn g (parallelAfter "1")
        (claimsOnDay5 g (parallelAfter "0"), claimsOnDay5 g (parallelAfter "1")) `shouldBe` (True, False)
    -- the text of the key writes a name that two parts share once. Here the first to write `t` is a duty already worked
    -- out that has it in its HENCE, and the second is the guard of a live duty, through an argument: the instant is
    -- said where the name is first written, or it is said nowhere
    let sharedName = Text.unlines
          [ who, step
          , "GIVEN k IS A DEONTIC Who Step, a IS A NUMBER"
          , contract
          , "three k a MEANS (PARTY R MAY w WITHIN 0 OF 9 HENCE k) RAND (PARTY S MAY s PROVIDED a AT LEAST 1 WITHIN 0 OF 9 HENCE (PARTY P MAY v WITHIN 1)) RAND k"
          , contract
          , "e MEANS"
          , "  PARTY P MAY z WITHIN 1"
          , "    HENCE (PARTY P MUST x WITHIN 0 OF 8"
          , "      HENCE (three (PARTY Q MAY y WITHIN 3 HENCE (PARTY S MAY s PROVIDED t AT LEAST 1 WITHIN 2)) t WHERE t MEANS THE ARMING))" ]
        sharedNameAfter zAt = [ "PARTY P DOES z AT " <> zAt, "PARTY P DOES x AT 2" ]
        servedOn3 g walk = or [ "PARTY P MAY v" `Text.isInfixOf` st.snResidual | Just i <- [followIn g (walk <> ["PARTY S DOES s AT 3"])], st <- g.gStates, st.snId == i ]
    it "when a duty already worked out and the guard of a live duty share the name of an instant, the histories are two states, and only one can serve" do
      g <- exploreSrc sharedName "e" defaultExploreOptions {eoTime = Grid 1, eoUntil = Just 4} []
      (isJust (followIn g (sharedNameAfter "0")), isJust (followIn g (sharedNameAfter "1"))) `shouldBe` (True, True)
      followIn g (sharedNameAfter "0") `shouldNotBe` followIn g (sharedNameAfter "1")
      (servedOn3 g (sharedNameAfter "0"), servedOn3 g (sharedNameAfter "1")) `shouldBe` (False, True)
    -- the instants in the state are read off the machine, and the start of the trace is the one instant it may
    -- not have worked out yet: a contract started on a date draws as many states as it draws from 0
    let handOnSrc at = Text.unlines
          [ "DECLARE Who IS ONE OF P, Q"
          , "DECLARE Step IS ONE OF x, y, z, w"
          , "GIVETH A DEONTIC Who Step"
          , "e MEANS"
          , "  PARTY P MAY z WITHIN 3"
          , "    HENCE (PARTY P MUST x WITHIN 4 HENCE (PARTY Q MUST y WITHIN 6 OF THE ARMING))"
          , "    LEST (PARTY Q MAY w WITHIN 4)"
          , "#TRACE e AT " <> at <> " WITH"
          , "  WAITUNTIL " <> at ]
    it "draws as many states from a trace started on a date as from one started at 0" do
      zero <- exploreTraced (handOnSrc "0") defaultExploreOptions {eoTime = Grid 1, eoUntil = Just 20}
      dated <- exploreTraced (handOnSrc "(DATE_FROM_DMY 1 1 2026)") defaultExploreOptions {eoTime = Grid 1, eoUntil = Just 740000}
      (length zero.gStates, length dated.gStates) `shouldBe` (44, 44)
  describe "19. an act that no rule reads is told apart by its field (legalese/l4-ide#1528)" do
    -- carol may not do any act (a bare variable matches whatever she does) within 2 days, nor may
    -- gus; dave may stop. Carol pays 7 or 5, dave stops, gus pays 5, all on day 0: every side is lost,
    -- and the breach names the act of the first failure, which is carol's, so it differs between the
    -- two histories. The machine never reads the act that a bare variable matches, so its log can
    -- not say which act it was and the state's key has to take it from the path.
    let bareActsSrc = Text.unlines
          [ "DECLARE Person IS ONE OF carol, dave, gus"
          , "DECLARE Coin IS ONE OF five, seven"
          , "DECLARE Step IS ONE OF"
          , "  pay HAS amount IS A Coin"
          , "  stop"
          , "GIVETH A DEONTIC Person Step"
          , "`bare` MEANS"
          , "       (PARTY carol SHANT x WITHIN 2)"
          , "  ROR  (PARTY dave MAY stop WITHIN 2 HENCE BREACH BY dave BECAUSE \"y\")"
          , "  ROR  (PARTY gus SHANT x WITHIN 2)" ]
        coinPath coin = [ "PARTY carol DOES pay OF " <> coin <> " AT 0", "PARTY dave DOES stop AT 0", "PARTY gus DOES pay OF five AT 0" ]
        statesAt g evs = [ st | st <- g.gStates, st.snEvents == evs ]
    it "draws the histories that differ only in carol's coin as two states, each naming its own act" do
      g <- exploreSrc bareActsSrc "bare" defaultExploreOptions []
      let five = statesAt g (coinPath "five")
          seven = statesAt g (coinPath "seven")
      (length five, length seven, map (.snId) five == map (.snId) seven) `shouldBe` (1, 1, False)
      let named coin = Text.isInfixOf ("who did action pay OF " <> coin <> " at 0") . Text.unwords . Text.words . (.snResidual)
      (map (named "five") five, map (named "seven") seven) `shouldBe` ([True], [True])
    it "says nothing untried: the exploration is complete" do
      g <- exploreSrc bareActsSrc "bare" defaultExploreOptions []
      coverageComplete g.gCoverage `shouldBe` True
    -- carol holds two norms at once, so she can do two acts at day 0, and the log (a bare variable never reads
    -- the act) does not say which of them showed a failure of a lost side: the line holds both, in the order they came
    let twoActsSrc = Text.unlines
          [ "DECLARE Person IS ONE OF carol, dave"
          , "DECLARE Coin IS ONE OF five, seven"
          , "DECLARE Step IS ONE OF"
          , "  pay HAS amount IS A Coin"
          , "  stop"
          , "GIVETH A DEONTIC Person Step"
          , "`par` MEANS"
          , "       ((PARTY carol SHANT x WITHIN 2) RAND (PARTY carol MUST stop WITHIN 2))"
          , "  ROR  (PARTY dave MAY stop WITHIN 2 HENCE BREACH BY dave BECAUSE \"y\")" ]
    it "keeps the acts of one party at one instant in the line: 64 states, where a line that names none of them gives 61" do
      g <- exploreSrc twoActsSrc "par" defaultExploreOptions []
      (length g.gStates, coverageComplete g.gCoverage) `shouldBe` (64, True)
    -- carol holds a prohibition with a bare variable, which any act of hers violates, and two duties that stay live
    -- after it. She pays seven (which violates the prohibition and is no duty of hers), and then does the other two
    -- acts at day 0 in either order. The log does not say which of the three showed the failure of a lost side, and the
    -- act that did is the first in both, so only the order of the other two tells the histories apart: each order is a
    -- state of its own, though the order cannot matter to the run (more states than a contract written out, never fewer)
    let orderSrc = Text.unlines
          [ "DECLARE Person IS ONE OF carol, dave"
          , "DECLARE Coin IS ONE OF five, seven"
          , "DECLARE Step IS ONE OF"
          , "  pay HAS amount IS A Coin"
          , "  stop"
          , "GIVETH A DEONTIC Person Step"
          , "`ban3` MEANS"
          , "       ((PARTY carol SHANT x WITHIN 2) RAND (PARTY carol MUST stop WITHIN 2) RAND (PARTY carol MUST pay OF five WITHIN 2))"
          , "  ROR  (PARTY dave MAY stop WITHIN 2 HENCE BREACH BY dave BECAUSE \"y\")" ]
        threeActs second third = [ "PARTY carol DOES pay OF seven AT 0", "PARTY carol DOES " <> second <> " AT 0", "PARTY carol DOES " <> third <> " AT 0" ]
        -- a history is followed along the edges of the graph, not looked up by the first path to a state: that path may be another
        followIn g = foldl step (Just 0)
          where
            step (Just i) e = case
              [ t.tnTo | t <- g.gTransitions, t.tnFrom == i
                       , Just ev <- [Map.lookup (t.tnFrom, t.tnLabel, t.tnTo) g.gEdgeEvents]
                       , Text.unwords (Text.words (prettyLayout ev)) == e ] of
                next : _ -> Just next
                [] -> Nothing
            step Nothing _ = Nothing
    it "tells two acts of one party at one instant apart by their order: each order is a state of its own" do
      g <- exploreSrc orderSrc "ban3" defaultExploreOptions []
      let stopFirst = followIn g (threeActs "stop" "pay OF five")
          payFirst = followIn g (threeActs "pay OF five" "stop")
      (isJust stopFirst, isJust payFirst, stopFirst /= payFirst) `shouldBe` (True, True, True)
    -- a declared breach prints a party and a reason and not the act that led to it: two acts that differ only in
    -- the coin, which no rule reads here, are one state there, as they were before the act was taken from the path
    let declaredSrc = Text.unlines
          [ "DECLARE Person IS ONE OF carol, dave"
          , "DECLARE Coin IS ONE OF five, seven"
          , "DECLARE Step IS ONE OF"
          , "  pay HAS amount IS A Coin"
          , "  stop"
          , "GIVETH A DEONTIC Person Step"
          , "`via` MEANS"
          , "       (PARTY carol MUST x WITHIN 2 HENCE BREACH BY carol BECAUSE \"r\")"
          , "  ROR  (PARTY dave SHANT stop WITHIN 2)" ]
    it "does not tell two acts apart by a coin that the breach after them never prints: 19 states" do
      g <- exploreSrc declaredSrc "via" defaultExploreOptions []
      (length g.gStates, coverageComplete g.gCoverage) `shouldBe` (19, True)
  describe "20. a breach that may still grow is settled by the clock leaving its instant (legalese/l4-ide#1503)" do
    -- ann may not tell for 4 days and ben must pay within 7. Ann tells on day 0: the contract is breached, and
    -- ben's duty is still open, so another failure may turn out to have happened at that same instant and the
    -- breach is provisional. A run says the breach is final once an event is at a later instant, though no
    -- deadline is crossed; the graph draws that as one more tick.
    let dealSrc = Text.unlines
          [ "DECLARE Person IS ONE OF ann, ben"
          , "DECLARE Act IS ONE OF tell, pay"
          , "GIVETH A DEONTIC Person Act"
          , "`deal` MEANS"
          , "  (PARTY ann SHANT tell WITHIN 4)"
          , "  RAND"
          , "  (PARTY ben MUST pay WITHIN 7)" ]
        provisionalOf st = maybe False (.bvProvisional) st.snVerdict
        settleEdges g = [ (t, from, to) | t <- g.gTransitions, isSettleTickLabel t.tnLabel
                                         , from <- g.gStates, from.snId == t.tnFrom, to <- g.gStates, to.snId == t.tnTo ]
    it "draws one tick from a provisional breach to the same breach, final, and from no other state" do
      g <- exploreSrc dealSrc "deal" defaultExploreOptions []
      let edges = settleEdges g
          provisional = [ st | st <- g.gStates, provisionalOf st ]
      (length edges, length provisional) `shouldBe` (3, 3)
      -- each provisional breach has its tick, which leads to the breach it was, no longer provisional, one instant on
      sort [ from.snId | (_, from, _) <- edges ] `shouldBe` sort [ st.snId | st <- provisional ]
      [ (provisionalOf to, fmap (.bvDecisive) to.snVerdict == fmap (.bvDecisive) from.snVerdict, to.snClock > from.snClock, t.tnKind == EdgeTick) | (t, from, to) <- edges ]
        `shouldBe` replicate 3 (False, True, True, True)
    it "draws it a point of the grid on, with the clock in the state" do
      g <- exploreSrc dealSrc "deal" defaultExploreOptions {eoTime = Grid 2, eoUntil = Just 12} []
      [ (from.snClock, to.snClock, provisionalOf to) | (_, from, to) <- settleEdges g, from.snClock == 0 ] `shouldBe` [(0, 2, False)]
    it "is no move of `--by`: its answer on a graph is the same with the settle edges taken out, even where one is a state's only edge" do
      g <- exploreSrc dealSrc "deal" defaultExploreOptions []
      let isSettle t = isSettleTickLabel t.tnLabel
          without gr = gr {gTransitions = filter (not . isSettle) gr.gTransitions}
          -- the first provisional state with nothing else to do: it has no act and no deadline
          stuck = case [ st.snId | st <- g.gStates, provisionalOf st ] of
            i : _ -> g {gTransitions = [ t | t <- g.gTransitions, t.tnFrom /= i || isSettle t ]}
            [] -> g
          answer gr = let r = byGraph "ann" Nothing gr in (r.brClass, r.brOpen, r.brRests, r.brWhy)
      answer g `shouldBe` answer (without g)
      answer stuck `shouldBe` answer (without stuck)
    it "does not draw it past the clock bound, and says so" do
      g <- exploreSrc dealSrc "deal" defaultExploreOptions {eoUntil = Just 0} []
      length (settleEdges g) `shouldBe` 0
      -- 4 of these are deadlines' ticks, and the fifth is the settle tick that was not taken
      (g.gCoverage.cvBeyondClock, coverageComplete g.gCoverage) `shouldBe` (5, True)
    -- both deadlines are 4, so where ann tells at 4 the tick past ben's deadline goes to the instant that
    -- settles the breach: it is the one edge, and it says whose duty lapsed
    it "does not draw it where a deadline's tick goes to the same instant: that tick settles the breach and names the lapse" do
      let onDeadline = Text.replace "WITHIN 7" "WITHIN 4" dealSrc
      g <- exploreSrc onDeadline "deal" defaultExploreOptions []
      let atFour = [ st | st <- g.gStates, provisionalOf st, st.snClock == 4 ]
      null atFour `shouldBe` False
      forM_ atFour \ st ->
        [ (t.tnLabel, provisionalOf to) | t <- g.gTransitions, t.tnFrom == st.snId, t.tnKind == EdgeTick, to <- g.gStates, to.snId == t.tnTo ]
          `shouldBe` [("time passes the deadline 4 (WAITUNTIL 5)", False)]
      -- and it is still drawn from the breach that no deadline's tick settles
      null (settleEdges g) `shouldBe` False
    -- ann tells at 3, her last instant, and ben's deadline is half a unit on: the edge goes half way to it
    it "draws it half way to a deadline that is less than a unit away" do
      let halfAway = Text.replace "tell WITHIN 4" "tell WITHIN 3" (Text.replace "WITHIN 7" "WITHIN 3.5" dealSrc)
      g <- exploreSrc halfAway "deal" defaultExploreOptions []
      [ (t.tnLabel, to.snClock, provisionalOf to) | (t, from, to) <- settleEdges g, from.snClock == 3 ]
        `shouldBe` [("the breach becomes final (WAITUNTIL 3.25)", 13 / 4, False)]

  describe "21. which side of an ROR a waiting duty is on is part of the state (legalese/l4-ide#1457)" do
    -- what the graph says of the breach at the end of a walk, and what the run says of the same history
    let bothSay src name walk = do
          g <- exploreSrc src name defaultExploreOptions []
          rig <- rigOfSource src
          (graph, run, _) <- walkSays rig g walk
          pure (graph, run)
        agreeAndName src name walk parties = do
          (graph, run) <- bothSay src name walk
          (graph, run) `shouldBe` (Just (map Just parties), Just (map Just parties))
    -- class 3: after either history the same prohibition is all that is left, on one side or the other
    let commonSrc = Text.unlines
          [ "DECLARE Person IS ONE OF carol, dave"
          , "DECLARE Step IS ONE OF sign, pay, withdraw, resell"
          , "GIVETH A DEONTIC Person Step"
          , "`common` MEANS"
          , "       (PARTY carol MUST sign WITHIN 1 HENCE (PARTY carol SHANT resell WITHIN 10))"
          , "  ROR  (PARTY dave MAY withdraw WITHIN 10 HENCE BREACH BY dave BECAUSE \"withdrew\")"
          , "  ROR  (PARTY carol MUST pay WITHIN 1 HENCE (PARTY carol SHANT resell WITHIN 10))" ]
    it "tells apart two histories that leave one prohibition on different sides" do
      let walk first = ["PARTY carol DOES " <> first <> " AT 0", "WAITUNTIL OF 2", "PARTY dave DOES withdraw AT 2", "PARTY carol DOES resell AT 2"]
      agreeAndName commonSrc "common" (walk "pay") ["dave", "carol"]
      agreeAndName commonSrc "common" (walk "sign") ["carol", "dave"]
    -- class 2: after either choice the same two duties wait behind carol's breach, joined by RAND or by ROR
    let pendSrc = Text.unlines
          [ "DECLARE Person IS ONE OF carol, dave, erin, gus"
          , "DECLARE Step IS ONE OF strict, lenient, a, r, z"
          , "GIVETH A DEONTIC Person Step"
          , "`dave's` MEANS PARTY dave MAY r WITHIN 10 HENCE BREACH BY dave BECAUSE \"r\""
          , "GIVETH A DEONTIC Person Step"
          , "`erin's` MEANS PARTY erin MAY z WITHIN 10 HENCE BREACH BY erin BECAUSE \"z\""
          , "GIVETH A DEONTIC Person Step"
          , "`pend` MEANS"
          , "  PARTY gus MAY x PROVIDED x EQUALS strict OR x EQUALS lenient WITHIN 10 HENCE"
          , "    ((PARTY carol MAY a WITHIN 10 HENCE BREACH BY carol BECAUSE \"a\")"
          , "      RAND (IF x EQUALS strict THEN (`dave's` RAND `erin's`) ELSE (`dave's` ROR `erin's`)))" ]
    it "tells apart duties that wait behind a breach joined by RAND and by ROR" do
      let walk choice = ["PARTY gus DOES " <> choice <> " AT 0", "PARTY carol DOES a AT 0", "PARTY dave DOES r AT 0"]
      agreeAndName pendSrc "pend" (walk "strict") ["carol", "dave"]
      agreeAndName pendSrc "pend" (walk "lenient") ["carol"]
    -- class 2 again: one rule used for three parties, so the places are the same whoever stands where
    let partiesSrc = Text.unlines
          [ "IMPORT prelude"
          , "DECLARE Person IS ONE OF carol, dave, erin, fay, gus"
          , "DECLARE Step IS ONE OF strict, lenient, a, r"
          , "GIVEN p IS A Person"
          , "GIVETH A DEONTIC Person Step"
          , "`q` MEANS PARTY p SHANT r WITHIN 2"
          , "GIVEN u IS A Person"
          , "      v IS A Person"
          , "      w IS A Person"
          , "GIVETH A DEONTIC Person Step"
          , "`g` MEANS (`q` u RAND `q` v) ROR `q` w"
          , "GIVETH A DEONTIC Person Step"
          , "`pend` MEANS"
          , "  PARTY gus MAY x PROVIDED x EQUALS strict OR x EQUALS lenient WITHIN 3 HENCE"
          , "    ((PARTY carol SHANT a WITHIN 2)"
          , "      RAND (IF x EQUALS strict THEN `g` dave erin fay ELSE `g` fay erin dave))" ]
    it "tells apart which party is on which side of one rule used for several" do
      -- carol's breach leaves the same three duties waiting after either choice
      g <- exploreSrc partiesSrc "pend" defaultExploreOptions []
      rig <- rigOfSource partiesSrc
      let endOf choice = do
            (_, _, end) <- walkSays rig g ["PARTY gus DOES " <> choice <> " AT 0", "PARTY carol DOES a AT 0"]
            pure end
      strictly <- endOf "strict"
      leniently <- endOf "lenient"
      (isJust strictly, isJust leniently) `shouldBe` (True, True)
      strictly `shouldNotBe` leniently
    -- class 2 with no ROR: the same two duties wait, in the other order
    it "tells apart the order of duties joined only by RAND" do
      let src = Text.unlines
            [ "DECLARE Person IS ONE OF dave, erin, gus"
            , "DECLARE Step IS ONE OF one, two, r"
            , "GIVETH A DEONTIC Person Step"
            , "`dave's` MEANS PARTY dave SHANT r WITHIN 2"
            , "GIVETH A DEONTIC Person Step"
            , "`erin's` MEANS PARTY erin SHANT r WITHIN 2"
            , "GIVETH A DEONTIC Person Step"
            , "`c` MEANS"
            , "  PARTY gus MAY x PROVIDED x EQUALS one OR x EQUALS two WITHIN 3 HENCE"
            , "    (IF x EQUALS one THEN (`dave's` RAND `erin's`) ELSE (`erin's` RAND `dave's`))" ]
          walk choice = ["PARTY gus DOES " <> choice <> " AT 0", "PARTY dave DOES r AT 0", "PARTY erin DOES r AT 0"]
      agreeAndName src "c" (walk "one") ["dave", "erin"]
      agreeAndName src "c" (walk "two") ["erin", "dave"]
    -- class 2 through a fold: one helper rule used at two depths, so two duties have the same
    -- places once a repeat is taken out of each duty's list alone
    it "tells apart the sides of one rule used at two depths of a fold" do
      let src = Text.unlines
            [ "DECLARE Person IS ONE OF carol, dave, erin, fay, hal, gus"
            , "DECLARE Step IS ONE OF one, two, a, r"
            , "GIVETH A DEONTIC Person Step"
            , "`dave's` MEANS PARTY dave SHANT r WITHIN 2"
            , "GIVETH A DEONTIC Person Step"
            , "`erin's` MEANS PARTY erin SHANT r WITHIN 2"
            , "GIVETH A DEONTIC Person Step"
            , "`fay's` MEANS PARTY fay MUST r WITHIN 2"
            , "GIVETH A DEONTIC Person Step"
            , "`hal's` MEANS PARTY hal MUST r WITHIN 2"
            , "GIVEN x IS A DEONTIC Person Step"
            , "      y IS A DEONTIC Person Step"
            , "GIVETH A DEONTIC Person Step"
            , "`either` MEANS x ROR y"
            , "GIVEN l IS A LIST OF DEONTIC Person Step"
            , "GIVETH A DEONTIC Person Step"
            , "`all of` MEANS"
            , "  CONSIDER l"
            , "    WHEN EMPTY THEN FULFILLED"
            , "    WHEN h FOLLOWED BY t THEN (h RAND (`all of` t))"
            , "GIVETH A DEONTIC Person Step"
            , "`c` MEANS"
            , "  PARTY gus MAY x PROVIDED x EQUALS one OR x EQUALS two WITHIN 3 HENCE"
            , "    (`all of` (LIST (PARTY carol SHANT a WITHIN 2), (`either` `dave's` (IF x EQUALS one THEN `erin's` ELSE `fay's`)), (`either` `hal's` (IF x EQUALS one THEN `fay's` ELSE `erin's`))))" ]
          walk choice = ["PARTY gus DOES " <> choice <> " AT 0", "PARTY carol DOES a AT 0", "PARTY erin DOES r AT 0", "PARTY dave DOES r AT 0"]
      agreeAndName src "c" (walk "one") ["carol", "dave", "erin"]
      agreeAndName src "c" (walk "two") ["carol"]
    -- the members of an EVERY, called in one order or the other: a breach names them in the order of the roll
    it "tells apart two orders of the members of an EVERY, inside a RAND and on its own" do
      let src body = Text.unlines
            [ "DECLARE Person IS ONE OF carol, dave, erin, gus"
            , "DECLARE Step IS ONE OF one, two, a, r"
            , "GIVEN l IS A LIST OF Person"
            , "GIVETH A DEONTIC Person Step"
            , "`all` MEANS EVERY t IN l SHANT r WITHIN 2"
            , "GIVETH A DEONTIC Person Step"
            , "`c` MEANS"
            , "  PARTY gus MAY x PROVIDED x EQUALS one OR x EQUALS two WITHIN 3 HENCE"
            , "    (" <> body <> ")" ]
          members = "IF x EQUALS one THEN `all` (LIST dave, erin) ELSE `all` (LIST erin, dave)"
          walk choice acts = ["PARTY gus DOES " <> choice <> " AT 0"] <> [ "PARTY " <> act <> " AT 0" | act <- acts ]
          inRand = src ("(PARTY carol SHANT a WITHIN 2) RAND (" <> members <> ")")
      agreeAndName inRand "c" (walk "one" ["carol DOES a", "dave DOES r", "erin DOES r"]) ["carol", "dave", "erin"]
      agreeAndName inRand "c" (walk "two" ["carol DOES a", "dave DOES r", "erin DOES r"]) ["carol", "erin", "dave"]
      agreeAndName (src members) "c" (walk "one" ["dave DOES r", "erin DOES r"]) ["dave", "erin"]
      agreeAndName (src members) "c" (walk "two" ["dave DOES r", "erin DOES r"]) ["erin", "dave"]
    it "keeps one state for two choices written in two places, with no ROR and nothing held apart" do
      let src = Text.unlines
            [ "DECLARE Person IS ONE OF dave, erin, gus"
            , "DECLARE Step IS ONE OF one, two, r"
            , "GIVETH A DEONTIC Person Step"
            , "`dave's` MEANS PARTY dave MAY r WITHIN 2"
            , "GIVETH A DEONTIC Person Step"
            , "`erin's` MEANS PARTY erin MAY r WITHIN 2"
            , "GIVETH A DEONTIC Person Step"
            , "`c` MEANS"
            , "  PARTY gus MAY x PROVIDED x EQUALS one OR x EQUALS two WITHIN 3 HENCE"
            , "    (IF x EQUALS one THEN (`dave's` RAND `erin's`) ELSE (`dave's` RAND `erin's`))" ]
      g <- exploreSrc src "c" defaultExploreOptions []
      rig <- rigOfSource src
      let endOf choice = do
            (_, _, end) <- walkSays rig g ["PARTY gus DOES " <> choice <> " AT 0"]
            pure end
      first' <- endOf "one"
      second' <- endOf "two"
      isJust first' `shouldBe` True
      first' `shouldBe` second'

  describe "22. a breach is not missed without a word (legalese/l4-ide#1645, #1650, #1651, #1663)" do
    let header = ["DECLARE Person IS ONE OF Ann, Ben", "DECLARE Act IS ONE OF a, b, c"]
        contract body = Text.unlines (header <> ["GIVETH A DEONTIC Person Act", "`it` MEANS"] <> body)
        traced at body = contract body <> Text.unlines ["#TRACE `it` AT " <> at <> " WITH", "  WAITUNTIL " <> at]
        byDay = defaultExploreOptions {eoTime = Grid 1}
        blamed g = nub (sort [ names | st <- g.gStates, Just names <- [st.snBlame] ])
        readsInstants g = [ n | n <- g.gCoverage.cvUntried, n.unWhat == "the instants a rule reads" ]
    describe "a tie with a deadline that a second or third lapse in a row arms (#1651)" do
      let lapses n = contract
            [ "  (PARTY Ann MUST a WITHIN 4 HENCE PARTY Ann MUST c WITHIN " <> Text.pack (show (5 * n - 3 :: Int)) <> ")"
            , "  ROR (" <> Text.intercalate " LEST " (replicate n "PARTY Ben MUST b WITHIN 5") <> ")" ]
      forM_ [2, 3, 4] \ n ->
        it (show n <> " deadlines: the breach that names both is found, by default and by --chains, as --grid 1 finds it") do
          g <- exploreSrc (lapses n) "it" defaultExploreOptions []
          c <- exploreSrc (lapses n) "it" defaultExploreOptions {eoChains = True} []
          d <- exploreSrc (lapses n) "it" byDay []
          blamed d `shouldSatisfy` elem ["Ann", "Ben"]
          (blamed g, blamed c) `shouldBe` (blamed d, blamed d)
          map (.gCoverage.cvUntried) [g, c] `shouldBe` [[], []]
    describe "a rule or a property that reads an instant as a value (#1645)" do
      let clerk = contract
            [ "  PARTY Ann MAY a WITHIN 4"
            , "  HENCE IF THE JOIN EQUALS 3 THEN BREACH BY Ben BECAUSE \"no clerk\" ELSE PARTY Ben MUST b WITHIN 5" ]
          recorded = contract ["  PARTY Ann MAY a WITHIN 9 HENCE COMMIT `paid on` IS THE JOIN HENCE FULFILLED"]
          untriedIn src opts keep = readsInstants <$> exploreSrc src "it" opts keep
      it "is said to be untried, in the states where an act was not tried at every instant" do
        g <- exploreSrc clerk "it" defaultExploreOptions []
        map (.unAt) (readsInstants g) `shouldBe` [Just [0, 1]]
      it "is said for THE TIME OF THE ACTION in a guard, and for an instant handed to a rule" do
        guarded <- untriedIn (contract ["  PARTY Ann MUST a PROVIDED THE TIME OF THE ACTION EQUALS 3 WITHIN 9"]) defaultExploreOptions []
        handed <- untriedIn (Text.unlines (header <>
          [ "GIVEN t IS A NUMBER", "GIVETH A DEONTIC Person Act", "`next` MEANS IF t EQUALS 3 THEN BREACH BY Ben ELSE FULFILLED"
          , "GIVETH A DEONTIC Person Act", "`it` MEANS PARTY Ann MUST a WITHIN 9 HENCE `next` THE JOIN" ])) defaultExploreOptions []
        (length guarded, length handed) `shouldBe` (1, 1)
      it "is said for a recorded instant only where something reads the cell" do
        alone <- untriedIn recorded defaultExploreOptions []
        kept <- untriedIn recorded defaultExploreOptions [("paid on", False)]
        (length alone, length kept) `shouldBe` (0, 1)
      -- the length of Cy's deadline turns on the day that Ben missed, and the lapse measures it at once
      it "is said for a deadline whose length turns on the day, on a duty that a lapse brings in" do
        chosen <- untriedIn (contract
          [ "  PARTY Ann MUST a WITHIN 6"
          , "    HENCE PARTY Ben MUST b WITHIN 3"
          , "      LEST ((PARTY Ann MUST c WITHIN (IF THE DEADLINE EQUALS 6 THEN 12 ELSE 2) LEST BREACH BY Ann)"
          , "            RAND (PARTY Ben MUST a WITHIN 5 LEST BREACH BY Ben))" ]) defaultExploreOptions []
        summed <- untriedIn (contract
          [ "  PARTY Ann MUST a WITHIN 6 HENCE PARTY Ben MUST b WITHIN 3 LEST (PARTY Ann MUST c WITHIN (THE DEADLINE PLUS 1) LEST BREACH BY Ann)" ]) defaultExploreOptions []
        (length chosen, length summed) `shouldBe` (1, 1)
      it "is not said for a recorded instant that only a rule the contract does not reach reads" do
        g <- exploreSrc (recorded <> Text.unlines ["GIVETH A MAYBE NUMBER", "`the day` MEANS RECALL `paid on`"]) "it" defaultExploreOptions []
        length (readsInstants g) `shouldBe` 0
      it "is not said by --grid 1, nor where every instant was tried, nor for an anchor; it is by --grid 2" do
        grid <- untriedIn clerk byDay []
        short <- untriedIn (contract ["  PARTY Ann MUST a WITHIN 1 HENCE IF THE JOIN EQUALS 1 THEN BREACH BY Ben ELSE FULFILLED"]) defaultExploreOptions []
        anchor <- untriedIn (contract ["  PARTY Ann MUST a WITHIN 9 HENCE PARTY Ben MUST b WITHIN 5 OF THE JOIN"]) defaultExploreOptions []
        coarse <- untriedIn clerk defaultExploreOptions {eoTime = Grid 2} []
        map length [grid, short, anchor, coarse] `shouldBe` [0, 0, 0, 1]
    describe "a deadline or an opening that is a date (#1650)" do
      let june d = "(DATE_FROM_DMY " <> d <> " 6 2026)"
      it "the lapse of a BEFORE is a tick, and its breach is found" do
        g <- exploreTraced (traced (june "1") ["  PARTY Ann MUST a BEFORE " <> june "10"]) defaultExploreOptions
        (blamed g, g.gCoverage.cvUntried) `shouldBe` ([["Ann"]], [])
      it "an AFTER opens the window: the act is tried from that day on" do
        g <- exploreTraced (traced (june "1") ["  PARTY Ann MUST a AFTER " <> june "5" <> " WITHIN 3"]) defaultExploreOptions
        (blamed g, g.gCoverage.cvUntried) `shouldBe` ([["Ann"]], [])
        [ st.snClock | st <- g.gStates, isNothing st.snBlame, st.snDepth > 0 ] `shouldSatisfy` all (>= 740136)
      it "an AFTER counted from a date opens the window" do
        g <- exploreTraced (traced (june "1") ["  PARTY Ann MUST a AFTER 2 OF " <> june "5" <> " WITHIN 3"]) defaultExploreOptions
        (blamed g, g.gCoverage.cvUntried) `shouldBe` ([["Ann"]], [])
      -- Ann's day is past when Ben's lapse brings her duty in, unless he acted on the first day: she
      -- fails as the duty begins, so no state holds the day, and two histories that differ in it are one state
      it "a duty whose date is past when it begins is counted among the days that the clock can tell apart" do
        g <- exploreTraced (traced (june "1") ["  PARTY Ben MUST b WITHIN 2 HENCE (PARTY Ben MUST c WITHIN 3 LEST (PARTY Ann MUST a BEFORE " <> june "4" <> "))"]) defaultExploreOptions
        map (.unWhat) g.gCoverage.cvUntried `shouldBe` ["positions that differ only in the clock"]
      it "an AFTER that cannot be read is said to be untried" do
        g <- exploreSrc (contract ["  PARTY Ann MUST a WITHIN 9 HENCE PARTY Ben MUST b AFTER (THE JOIN PLUS 1) WITHIN 20"]) "it" defaultExploreOptions []
        [ n.unWhat | n <- g.gCoverage.cvUntried ] `shouldSatisfy` elem "the opening of the window for b"
    it "two positions where a different member of a group still owes something, a record, are two states (#1663)" do
      let src person = Text.unlines (
            [ "DECLARE Who IS ONE OF Ann, Bob" ] <> person <>
            [ "DECLARE Act IS ONE OF", "  pick HAS w IS A Who", "  sign", "  look"
            , "GIVEN w IS A Who", "GIVETH A Person", "chosen w MEANS IF w EQUALS Ann THEN ann ELSE bob"
            , "GIVETH A DEONTIC Person Act"
            , "`it` MEANS (PARTY clerk MUST look WITHIN 5) RAND (PARTY clerk MUST pick w WITHIN 20 HENCE (EVERY Person t IN LIST (chosen w) MUST sign WITHIN 10))" ])
          records = src ["DECLARE Person HAS name IS A STRING", "ann MEANS Person \"Ann\"", "bob MEANS Person \"Bob\"", "clerk MEANS Person \"Clerk\""]
          names = Text.replace "EVERY Person t" "EVERY t" (src ["DECLARE Person IS ONE OF ann, bob, clerk"])
      sizes <- forM [records, names] \ s' -> length . (.gStates) <$> exploreSrc s' "it" defaultExploreOptions []
      sizes `shouldBe` [52, 52]
    -- each of two members brings in a duty of their own boss, a record: who picked is all that tells them apart
    it "and so are two where the person is chosen by who acted, and not by the act (#1663)" do
      let src = Text.unlines
            [ "DECLARE Person HAS name IS A STRING", "ann MEANS Person \"Ann\"", "bob MEANS Person \"Bob\"", "xav MEANS Person \"Xav\"", "yol MEANS Person \"Yol\"", "clerk MEANS Person \"Clerk\""
            , "DECLARE Act IS ONE OF pick, sign, look"
            , "GIVEN p IS A Person", "GIVETH A Person", "boss MEANS IF p EQUALS ann THEN xav ELSE yol"
            , "GIVETH A DEONTIC Person Act"
            , "`it` MEANS (PARTY clerk MUST look WITHIN 5) RAND (EVERY Person p IN LIST ann, bob MUST pick WITHIN 20 UPON EACH HENCE (EVERY Person t IN LIST (boss p) MUST sign WITHIN 10))" ]
      g <- exploreSrc src "it" defaultExploreOptions []
      length g.gStates `shouldBe` 476

  where
    decisionArgsText store = do
      r <- either (fail . show) pure (checkWithImports (vfsFromList []) (lateSrc "FULFILLED"))
      d <- either (fail . Text.unpack) (pure . (.prDecision)) (resolveProperty r.tcdEntityInfo [r.tcdModule] (ask Always "nothing missed"))
      either (fail . Text.unpack) (pure . map prettyLayout) =<< decisionArgs d store

-- | The repository, found by walking up from the package directory to the one
-- that holds the breach-order fixtures.
findBreachOrderRoot :: FilePath -> IO FilePath
findBreachOrderRoot d = do
  found <- doesDirectoryExist (d </> "jl4/examples/explore/breach-order")
  if found then pure d
  else if takeDirectory d == d then fail "LtsExploreSpec: jl4/examples/explore/breach-order was not found above the working directory"
  else findBreachOrderRoot (takeDirectory d)

-- | The differential for the verdict of a breach.
-- For every breached state, replay the events of the path that first reached it
-- on the evaluator, and say which states have a verdict (the parties, the
-- deciding positions, provisional) other than the one the graph gives them. A
-- position the replay does not reach counts as a disagreement.
--
-- This is the explorer's own replay of its own path; what it does not do is ask
-- about the other paths merged into a state. An edge says where it goes but not
-- which of its source's merged positions it was taken from, and the event it
-- carries names an instant, so the evaluator cannot be asked about each edge: whether a
-- merge lost a verdict is checked by the state key itself (the three orders are
-- three states) and by comparing the regions graph with one that tries every
-- day, where the clock tells states apart.
--
-- With a cap, that many states, spread over the graph.
pathVerdicts :: Rig -> Graph -> Maybe Int -> IO (Int, [Text.Text])
pathVerdicts rig g cap = do
  let summary v = (map (.beParty) v.bvFailures, v.bvDecisive, v.bvProvisional)
      breached = [ (st, v) | st <- g.gStates, Just v <- [st.snVerdict] ]
      spread n xs = let k = max 1 (length xs `div` n) in [ x | (i, x) <- zip [0 :: Int ..] xs, i `mod` k == 0 ]
      chosen = maybe id spread cap breached
  rows <- forM chosen \ (st, v) -> do
    mpos <- replayPath rig g.gStart st.snPath
    pure $ case mpos of
      Nothing -> Just ("no position at s" <> Text.pack (show st.snId) <> " by " <> Text.intercalate " ; " st.snEvents)
      Just pos
        | fmap summary (breachVerdictOf pos) == Just (summary v) -> Nothing
        | otherwise -> Just ("s" <> Text.pack (show st.snId) <> " by " <> Text.intercalate " ; " st.snEvents)
  pure (length chosen, [ d | Just d <- rows ])

-- | Follow the graph along exactly these printed events, from its start, and
-- replay the same events on the evaluator: what the breach of the state the
-- graph reaches names (each failure as the function given reads it), what the
-- evaluator's breach names, and the state reached. 'Nothing' for the graph's
-- answer when an event is not an edge of the graph from the state it has
-- reached, or the state is not in breach.
walkSaysWith :: (BlameEntry -> a) -> Rig -> Graph -> [Text.Text] -> IO (Maybe [a], Maybe [a], Maybe Int)
walkSaysWith read' rig g walk = do
  let step (Just (i, evs)) e =
        case [ (t, ev) | t <- g.gTransitions, t.tnFrom == i
                       , Just ev <- [Map.lookup (t.tnFrom, t.tnLabel, t.tnTo) g.gEdgeEvents]
                       , Text.unwords (Text.words (prettyLayout ev)) == e ] of
          ((t, ev) : _) -> Just (t.tnTo, evs <> [ev])
          []            -> Nothing
      step Nothing _ = Nothing
      reached = foldl step (Just (0, [])) walk
      entries v = map read' v.bvFailures
      graphSays = do
        (i, _) <- reached
        st <- find ((== i) . (.snId)) g.gStates
        entries <$> st.snVerdict
  evaluatorSays <- case reached of
    Nothing -> pure Nothing
    Just (_, evs) -> do
      mpos <- replayPath rig g.gStart evs
      pure (mpos >>= breachVerdictOf >>= pure . entries)
  pure (graphSays, evaluatorSays, fst <$> reached)

-- | 'walkSaysWith' reading the party of each failure.
walkSays :: Rig -> Graph -> [Text.Text] -> IO (Maybe [Maybe Text.Text], Maybe [Maybe Text.Text], Maybe Int)
walkSays = walkSaysWith (.beParty)

-- | The rig of a source that type-checks alone.
rigOfSource :: Text.Text -> IO Rig
rigOfSource src = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  r <- case checkWithImports (vfsFromList []) src of
    Left errs -> fail ("typecheck failed: " <> show errs)
    Right r -> pure r
  pure MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}

-- | Explore the named rule from 0 and run 'pathVerdicts' on its graph.
pathVerdictsOfSource :: Text.Text -> Text.Text -> Maybe Int -> IO (Int, [Text.Text])
pathVerdictsOfSource src name cap = do
  g <- exploreSrc src name defaultExploreOptions []
  rig <- rigOfSource src
  pathVerdicts rig g cap

-- | Every contract the source's own @#TRACE@s start, explored from the outset to
-- at most 300 states, with 'pathVerdicts' run on each graph:
-- the explorations that failed, how many states were checked, and the states
-- whose verdict differs. 'Nothing' for a source that does not type-check on
-- its own (it imports a file that is not an embedded library).
corpusVerdicts :: Text.Text -> IO (Maybe ([Text.Text], Int, [Text.Text]))
corpusVerdicts src = case checkWithImports (vfsFromList []) src of
  Left _ -> pure Nothing
  Right r -> do
    cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
    let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}
        sites = readSitesOf r.tcdModule []
        opts = defaultExploreOptions {eoMaxStates = 300}
    graphs <- forM (startsOf r.tcdModule) \ start -> explore opts sites rig start
    rows <- forM [ g | Right g <- graphs ] \ g -> pathVerdicts rig g Nothing
    pure (Just ([ e | Left e <- graphs ], sum (map fst rows), concatMap snd rows))
