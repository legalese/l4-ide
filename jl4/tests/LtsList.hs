-- | The P2a′ list baseline (LTS-VISUALISER.md §1.1a, §7.2): `l4 lts`'s
-- output over three corpus files, pinned byte for byte.
--
-- What the goldens are for, beyond "it still prints the same":
--
-- * @tenancy@ holds the barrier and the fork side by side, at their outset
--   (the file carries no @#TRACE@, so the list is asked for the fresh
--   position, as @--contract@ does). The two used to export identically
--   (P2h); the list must tell them apart in words, and the assertions
--   below say which words.
-- * @every-run-example@ is the reference page's own pair with events, so
--   its step log shows a barrier counting up to its release and a fork
--   continuing per member.
-- * @contracts@ is the classic corpus: a live position whose only act is
--   a bare pattern BINDER — @PARTY B MUST return@, where @return@ names
--   nothing the file declares — so it is where the list has to say that
--   ANY act by B discharges the contract, and two explicit breaches.
-- * @after-example@ is the AFTER reference page's own file: a window with
--   an opening edge (EVERY-EACH-QUANTIFIER-SPEC §5.1.2), seen from an early
--   act — the deadline listed from the OPENING, not the clock, the act
--   "now" passed over as too early, the step log showing the nullity —
--   plus the two-offset window, a right that vests, and the date forms.
--   Added 2026-09-17 (adversarial round 1 of the wave's third rebase, F1\/S1\/S2):
--   no golden had an @AFTER@ before it, and the seam between the wave's
--   opening-relative residual and this list's clock-relative reading went
--   unpinned.
--
-- And one property over all of them: the default output names no Haskell
-- constructor. The reader §1.1a has in mind does not know what a
-- @ValObligation@ is, and the golden alone would not notice if one crept
-- in.
module LtsList (spec, importsEnv) where

import Base
import qualified Base.Map as Map
import qualified Base.Text as Text
import qualified Data.Aeson.Encode.Pretty as AesonPretty
import qualified Data.ByteString.Lazy as BL
import qualified Data.Text.Encoding as Text
import System.FilePath ((</>), joinPath, splitDirectories)
import Test.Hspec
import Test.Hspec.Golden

import L4.API.VirtualFS (checkWithImports, emptyVFS, TypeCheckWithDepsResult (..))
import L4.Evaluate.ValueLazy (Environment)
import L4.EvaluateLazy (EvalConfig, execEvalModuleWithEnv, resolveEvalConfig)
import L4.Import.Resolution (ResolvedImport (..), extractImportNames)
import L4.Lts.List
import L4.Lts.WhatIf (Rig (..), Trace, closedInWith, tracesOf)
import L4.TracePolicy (apiDefaultPolicy)
import L4.TypeCheck (CheckResult (..))

import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)

import qualified Paths_jl4

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

-- | Where a case's source lives, and which traces to list.
data Case = MkCase
  { csStem   :: String
    -- ^ the golden's name under @examples/lts/expected/@
  , csSource :: FilePath -> FilePath
    -- ^ the source, given the @jl4@ data dir
  , csFresh  :: [Text]
    -- ^ empty: the file's own @#TRACE@s; else these rules at their outset
  }

cases :: [Case]
cases =
  [ MkCase "contracts" (\ d -> d </> "examples" </> "ok" </> "contracts.l4") []
    -- The reference page's example is not under jl4/: it is read from the
    -- sibling doc/ tree, which is where `doc/test-docs.sh` type-checks it.
    -- An installed data dir would not have it; the golden suite runs in
    -- the source tree, and a missing file fails loudly rather than skips.
  , MkCase "every-run-example" (\ d -> repoRoot d </> "doc" </> "reference" </> "regulative" </> "every-run-example.l4") []
  , MkCase "tenancy" (\ d -> d </> "examples" </> "bpmn" </> "tenancy.l4") ["the tenancy", "receipts"]
  , MkCase "after-example" (\ d -> repoRoot d </> "doc" </> "reference" </> "regulative" </> "after-example.l4") []
    -- EVERY-EACH-QUANTIFIER-SPEC §2.6 B1: a lifecycle noun written as a
    -- value that is the whole anchor, @OF (THE JOIN)@, is the bare noun's
    -- anchor ('L4.Syntax.lifecyclePointOfAnchor'), and the list must date
    -- it as it dates @OF THE JOIN@. Added 2026-10-24: no golden had the
    -- bracketed spelling, so the arms in 'L4.Lts.WhatIf' that read it could
    -- be deleted with nothing failing.
  , MkCase "lifecycle-anchors" (\ d -> d </> "examples" </> "lts" </> "lifecycle-anchors.l4") []
    -- Time Units U4: traces that start at a DATE list every instant as a
    -- date in the text, and as a day number in the JSON
  , MkCase "dated" (\ d -> d </> "examples" </> "lts" </> "dated.l4") []
    -- a start, or the stamp of an event, that the file writes as a name: the
    -- list asks the evaluator what it is, so that the clock stands where the
    -- machine counts from, and a deadline is dated on it (legalese/l4-ide#1292).
    -- The machine puts the events written with AT in time order, a name by what
    -- it is (legalese/l4-ide#1325), and the list reads the clock as the time of
    -- the last event in the order the machine takes them, a WAITUNTIL counting as
    -- one (legalese/l4-ide#1348), so the two stand at the same time. A WAITUNTIL
    -- stays where it is written, and so does a name that cannot be worked out
    -- before the events run (it fails, goes over its own budget, or needs an
    -- effect or a ledger): the list works it out as the machine does, so that the
    -- machine reaches it in that order and the list reads its time as the last
    -- event's, as the machine's clock does
  , MkCase "named-clock" (\ d -> d </> "examples" </> "lts" </> "named-clock.l4") []
    -- one rule used for two obligations, and for three: they are written at one
    -- place, so where they are written does not say which is which, and two of
    -- the parties print alike. An act the contract passes over is listed with
    -- the reason of the obligation it was built for (legalese/l4-ide#1291). The
    -- comments in the file say that the list cannot tell which obligation passed
    -- some of the acts over, as main's list cannot; on this list those acts are
    -- passed over for their conditions, which do not hold
  , MkCase "shared-rule" (\ d -> d </> "examples" </> "lts" </> "shared-rule.l4") []
    -- one rule with an EVERY, used twice for one party: an act is passed over for
    -- its condition by one use and for its window by the other, and the steps
    -- do not say which use is which. The list says so, and gives no reason
    -- (legalese/l4-ide#1291)
  , MkCase "every-same-party" (\ d -> d </> "examples" </> "lts" </> "every-same-party.l4") []
    -- an act the rule is handed as an input, in part or whole: the list reads each
    -- name back, works the act out and tries it with its value, before any event
    -- has made the machine do so (legalese/l4-ide#1415). Where it cannot (a
    -- function the rule defines, a value the #TRACE leaves unknown, a value whose
    -- evaluation fails), it says why; the file is main's, where #1410 built it
  , MkCase "act-input" (\ d -> d </> "examples" </> "lts" </> "act-input.l4") []
    -- an event whose time is written as a name is put in time order as one
    -- written as a number is: the list's clock and the run's agree for every
    -- spelling of the same two times (legalese/l4-ide#1325); the file is the
    -- run's own fixture, under ok/
  , MkCase "named-stamp-order" (\ d -> d </> "examples" </> "ok" </> "named-stamp-order.l4") []
    -- the events of a trace in the order the run takes them, for the clock: a
    -- WAITUNTIL written after a later event, a start later than the event, a
    -- contract that ended before its last event, a name the run cannot work out
    -- before the events, and an event written EVENT p a t (legalese/l4-ide#1348);
    -- the files are the run's own fixtures, under ok/
  , MkCase "trace-order-history" (\ d -> d </> "examples" </> "ok" </> "trace-order-history.l4") []
  , MkCase "trace-order-waituntil" (\ d -> d </> "examples" </> "ok" </> "trace-order-waituntil.l4") []
  , MkCase "trace-order-unplaced" (\ d -> d </> "examples" </> "ok" </> "trace-order-unplaced.l4") []
  , MkCase "trace-order-event-expr" (\ d -> d </> "examples" </> "ok" </> "trace-order-event-expr.l4") []
  , MkCase "trace-order-ended" (\ d -> d </> "examples" </> "ok" </> "trace-order-ended.l4") []
  , MkCase "trace-order-event-rule" (\ d -> d </> "examples" </> "ok" </> "trace-order-event-rule.l4") []
  , MkCase "trace-order-recall" (\ d -> d </> "examples" </> "ok" </> "trace-order-recall.l4") []
  , MkCase "trace-order-held-apart" (\ d -> d </> "examples" </> "ok" </> "trace-order-held-apart.l4") []
  , MkCase "trace-order-late-signer" (\ d -> d </> "examples" </> "ok" </> "trace-order-late-signer.l4") []
    -- an ROR that the machine runs apart from its other alternative (a LEST that
    -- can REFUSE holds it apart): an act whose condition does not hold is passed
    -- over for it, and its replay's repeats of the other alternative's earlier
    -- looks at events are not read as the act being taken (legalese/l4-ide#1324)
  , MkCase "guarded-ror" (\ d -> d </> "examples" </> "lts" </> "guarded-ror.l4") []
    -- a contract with a part that can be ended: its ending lines, the last day
    -- that is running, and a withdrawal, beside what is owed
  , MkCase "endings" (\ d -> d </> "examples" </> "lts" </> "endings.l4") []
  ]

-- | The repository root, from the @jl4@ data dir: one level up. `cabal
-- test` hands the package directory over as @jl4_datadir@, spelled with a
-- trailing @/.@ on some versions, so the path is split and cleaned rather
-- than just @takeDirectory@'d.
repoRoot :: FilePath -> FilePath
repoRoot d = joinPath (init (filter (`notElem` [".", ""]) (splitDirectories d)))

-- | The reports of a case, in order.
reportsOf :: Case -> IO [TraceReport]
reportsOf c = do
  dataDir <- Paths_jl4.getDataDir
  src <- Text.readFile (c.csSource dataDir)
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  r <- case checkWithImports emptyVFS src of
    Left errs -> fail (c.csStem <> ": typecheck failed: " <> show errs)
    Right r -> pure r
  env <- importsEnv cfg r.tcdResolvedImports
  let rig0 = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = env, rigModule = r.tcdModule}
      pick :: Rig -> [Text] -> [Trace] -> IO (Rig, [Trace])
      pick rig [] acc = pure (rig, reverse acc)
      pick rig (n : ns) acc = case freshTrace rig.rigEntityInfo rig.rigModule n of
        Left why -> fail (c.csStem <> ": " <> Text.unpack why)
        Right (m', tr) -> pick rig {rigModule = m'} ns (tr : acc)
  (rig, traces) <- case c.csFresh of
    [] -> pure (rig0, tracesOf r.tcdModule)
    names -> pick rig0 names []
  -- the imported modules too, as `l4 lts` reads a deadline that names an
  -- imported rule ('closedInWith')
  let closed = closedInWith [ ri.riTypeChecked.program | ri <- r.tcdResolvedImports ] rig
  fmap catMaybes $ for traces \ tr -> reportOfWith closed rig tr

-- | The imports' heaps, as `l4 lts` assembles them (jl4-lsp's
-- @GetLazyEvaluationDependencies@ rule): every resolved import evaluated on
-- top of its own imports' heaps, dependencies first, and the union handed
-- to the rig. 'checkWithImports' type-checks the imports and evaluates
-- nothing, so without this a library VALUE — @YMD@ from @daydate@, which
-- @after-example@'s date traces stamp their clock with — is "not in
-- scope" at replay and the trace lists as "could not be worked out".
-- Added 2026-09-17 with the @after-example@ case; the first three cases
-- use no library value and list the same with or without it.
importsEnv :: EvalConfig -> [ResolvedImport] -> IO Environment
importsEnv cfg imports = fst <$> foldM visit (Map.empty, Map.empty) (Map.keys byName)
  where
    byName = Map.fromList [ (ri.riModuleName, ri) | ri <- imports ]
    -- (every heap evaluated so far, and each module's own heap by name)
    visit (acc, memo) name = case Map.lookup name memo of
      Just _  -> pure (acc, memo)
      Nothing -> case Map.lookup name byName of
        -- not among the resolved imports: nothing to evaluate; the replay
        -- reports whatever is missing
        Nothing -> pure (acc, memo)
        Just ri -> do
          let deps = extractImportNames ri.riParsed
          (acc', memo') <- foldM visit (acc, memo) deps
          let depEnv = mconcat [ e | d <- deps, Just e <- [Map.lookup d memo'] ]
          (own, _) <- execEvalModuleWithEnv cfg ri.riTypeChecked.entityInfo depEnv ri.riTypeChecked.program
          let env = own <> depEnv
          pure (acc' <> env, Map.insert name env memo')

goldenOf :: String -> String -> Text -> IO (Golden Text)
goldenOf stem ext output = do
  dataDir <- Paths_jl4.getDataDir
  let root = dataDir </> "examples" </> "lts" </> "expected"
  pure Golden
    { output = output
    , encodePretty = Text.unpack
    , writeToFile = Text.writeFile
    , readFromFile = Text.readFile
    , goldenFile = root </> (stem <> ext)
    , actualFile = Just (root </> (stem <> ext <> ".actual"))
    , failFirstTime = True
    }

-- | Constructor names a reader must never see. Every 'StepOutcome',
-- 'Branch', 'NormPlacement', 'Verdict' and value constructor the list
-- renders from; if a new one is added to the back end, add it here.
constructorNames :: [Text]
constructorNames =
  [ "Waiting", "PartyMismatch", "ActionMismatch", "GuardFailed", "Matched", "Expired", "Breached"
  , "Joined", "JoinReleased", "JoinExpired", "JoinFailed", "JoinStalled"
  , "ToHence", "ToLest", "ToBreach", "MemberSatisfied", "ForkContinued"
  , "Created", "InEffect", "Violated", "Lapsed", "Awaiting"
  , "Discharging", "Breaching", "Advancing", "PassedOver", "Untried"
  , "GuardFalse", "TooEarly", "WrongAct", "WrongParty", "NoTaker", "EarlyAct"
  , "ValObligation", "ValBreached", "ValFulfilled", "ValROp", "ValQuantified", "ValHeld"
  , "DeadlineMissed", "ExplicitBreach", "MkBlame", "KnownParty", "UnforcedParty"
  , "NobodyNamed", "PartyNamed", "UnforcedDeadline", "UnforcedBefore", "NoDeadline", "Remaining"
  , "NoOpening", "UnforcedOpening", "OpensIn"
  , "neverMatches", "NEVERMATCHES"
  ]

spec :: Spec
spec = do
  describe "golden" $ forM_ cases \ c -> do
    it (c.csStem <> " lists to stable text (with the step log)") $ do
      reports <- reportsOf c
      goldenOf c.csStem ".txt" (Text.intercalate "\n" (map (renderReport True) reports))

    it (c.csStem <> " lists to stable JSON (with the step log)") $ do
      reports <- reportsOf c
      let cfg = AesonPretty.defConfig {AesonPretty.confIndent = AesonPretty.Spaces 2, AesonPretty.confCompare = compare}
          bytes = AesonPretty.encodePretty' cfg (map (reportJson True) reports)
      goldenOf c.csStem ".json" (Text.decodeUtf8 (BL.toStrict bytes) <> "\n")

  -- Time Units U4: the text report dates a dated trace's instants; the JSON
  -- keeps the day numbers it has always printed (decided by Claude
  -- 2026-12-03, pending Meng's review)
  describe "a dated trace's JSON" $
    it "prints each instant as its day number, and no date" $ do
      reports <- concat <$> traverse reportsOf [ c | c <- cases, c.csStem == "dated" ]
      let json = Text.decodeUtf8 (BL.toStrict (AesonPretty.encodePretty (map (reportJson True) reports)))
      (not (null reports), "740132" `Text.isInfixOf` json, "2026-" `Text.isInfixOf` json) `shouldBe` (True, True, False)

  describe "the text names no constructor" $ forM_ cases \ c ->
    it c.csStem $ do
      reports <- reportsOf c
      let txt = Text.intercalate "\n" (map (renderReport True) reports)
          -- a plain substring search: the names are capitalised and the
          -- prose is not, so "Expired" is caught and "expired" is allowed
          hits = [ n | n <- constructorNames, n `Text.isInfixOf` txt ]
      hits `shouldBe` []

  describe "tenancy: the barrier and the fork read differently" $ do
    it "the barrier's members wait for each other; the fork's do not" $ do
      reports <- reportsOf (cases !! 2)
      case map (renderReport False) reports of
        [barrier, fork] -> do
          barrier `shouldSatisfy` Text.isInfixOf "who must all act before the next step"
          barrier `shouldSatisfy` Text.isInfixOf "the next step is held back until all have acted: 0 of 3 have"
          -- one member acting takes the count to 1 of 3 and releases nothing
          barrier `shouldSatisfy` Text.isInfixOf "the next step is held back until all have acted: 1 of 3 have"
          fork `shouldSatisfy` Text.isInfixOf "each with a next step of their own"
          fork `shouldNotSatisfy` Text.isInfixOf "held back"
          -- the tick breaches both, but the fork's LEST names the member
          barrier `shouldSatisfy` Text.isInfixOf "nothing happens by 14 (the clock reaches 15) → the contract is in breach (no party is named)"
          fork `shouldSatisfy` Text.isInfixOf "nothing happens by 7 (the clock reaches 8) → Tenant OF \"Alice\" is in breach"
        other -> expectationFailure ("expected two reports, got " <> show (length other))

  describe "every-run-example: the step log shows the join" $ do
    it "the barrier counts up and releases once; the fork continues per member" $ do
      reports <- reportsOf (cases !! 1)
      case map (renderReport True) reports of
        (barrierOk : _ : forkOk : _) -> do
          barrierOk `shouldSatisfy` Text.isInfixOf "(3 of 3 have acted; the shared next step waits for the rest)"
          barrierOk `shouldSatisfy` Text.isInfixOf "everyone has acted; the shared next step begins"
          forkOk `shouldSatisfy` Text.isInfixOf "(member 1 of 3: their own next step begins)"
          forkOk `shouldNotSatisfy` Text.isInfixOf "shared next step"
        other -> expectationFailure ("expected four reports, got " <> show (length other))

  describe "lifecycle-anchors: a bracketed noun is the noun's anchor" $ do
    it "OF (THE JOIN) and OF (THE ARMING) are dated as OF THE JOIN is; arithmetic on a noun is not worked out" $ do
      reports <- reportsOf (cases !! 4)
      case map (renderReport False) reports of
        [bare, bracketed, arming, arithmetic] -> do
          bare `shouldSatisfy` Text.isInfixOf "Next deadline: 13"
          bracketed `shouldSatisfy` Text.isInfixOf "Next deadline: 13"
          arming `shouldSatisfy` Text.isInfixOf "Next deadline: 13"
          arithmetic `shouldSatisfy` Text.isInfixOf "not known here"
        other -> expectationFailure ("expected four reports, got " <> show (length other))

  describe "named-stamp-order: a time written as a name" $ do
    it "puts its event in time order, as the same number written in place does: the clock stands at 5 in all four spellings" $ do
      reports <- concat <$> traverse reportsOf [ c | c <- cases, c.csStem == "named-stamp-order" ]
      case map (renderReport False) reports of
        spellings@[_, _, _, _, rentInPlace, rentNamed, inTurnInPlace, inTurnNamed] -> do
          -- the same clock and the same deadline in each: "due by 10" is 5 from now
          forM_ (take 4 spellings) \ r -> do
            r `shouldSatisfy` Text.isInfixOf "after 2 events, the clock stands at 5"
            r `shouldSatisfy` Text.isInfixOf "tenant MUST pay — due by 10 (5 from now)"
          -- a payment at 3 is in time whichever way the later event's time is written
          rentInPlace `shouldSatisfy` Text.isInfixOf "Standing: FULFILLED"
          rentNamed `shouldSatisfy` Text.isInfixOf "Standing: FULFILLED"
          -- events at one time keep the order they are written in
          inTurnInPlace `shouldSatisfy` Text.isInfixOf "tenant MUST second"
          inTurnNamed `shouldSatisfy` Text.isInfixOf "tenant MUST second"
        other -> expectationFailure ("expected eight reports, got " <> show (length other))

  describe "guarded-ror: an act whose condition fails, under an ROR held apart from its other alternative" $ do
    it "is passed over for its condition, and not listed as moving things along" $ do
      reports <- concat <$> traverse reportsOf [ c | c <- cases, c.csStem == "guarded-ror" ]
      case map (renderReport False) reports of
        [oneUse, bothSides, withValue] -> do
          -- the first trace: alice's act, with bob's earlier sign in the other alternative
          oneUse `shouldSatisfy` Text.isInfixOf "alice does pay OF 7 now (at 1) — its condition (PROVIDED) does not hold"
          oneUse `shouldNotSatisfy` Text.isInfixOf "alice does pay OF 7 now (at 1) → then:"
          -- the second: carol's act, on the other side of the RAND
          bothSides `shouldSatisfy` Text.isInfixOf "carol does pay OF 7 now (at 1) — its condition (PROVIDED) does not hold"
          bothSides `shouldNotSatisfy` Text.isInfixOf "carol does pay OF 7 now (at 1) → then:"
          -- the third: the earlier event holds a value
          withValue `shouldSatisfy` Text.isInfixOf "alice does pay OF 7 now (at 1) — its condition (PROVIDED) does not hold"
          withValue `shouldNotSatisfy` Text.isInfixOf "alice does pay OF 7 now (at 1) → then:"
        other -> expectationFailure ("expected three reports, got " <> show (length other))

  describe "contracts: a live position" $ do
    it "the first trace owes B a return, lists the tick as breaching and ANY act by B as discharging" $ do
      reports <- reportsOf (cases !! 0)
      case reports of
        (rp : _) -> do
          rp.rpStanding `shouldBe` InProgress
          rp.rpClock `shouldBe` 10
          fmap fst rp.rpNext `shouldBe` Just 14
          let txt = renderReport False rp
          txt `shouldSatisfy` Text.isInfixOf "B MUST return — due by 14 (4 from now)"
          -- LTS-VISUALISER §7.7 point 2: until 2026-09-21 this said
          -- "What could not be tried:" and named the binder. The set is
          -- the answer; the witness is how it was checked.
          txt `shouldSatisfy` Text.isInfixOf "B does anything now (at 10) → fulfilled"
          txt `shouldSatisfy` Text.isInfixOf "this obligation's pattern matches any act by B: the rule binds `return` rather than naming an act"
          txt `shouldSatisfy` Text.isInfixOf "the verdict above is one act's, not the set's: `return` = delivery was replayed, and another member may end elsewhere"
          txt `shouldNotSatisfy` Text.isInfixOf "What could not be tried:"
        [] -> expectationFailure "no reports"
