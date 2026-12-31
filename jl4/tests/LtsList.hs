-- | @l4 lts@'s output over the corpus, pinned byte for byte.
--
-- What the goldens are for, beyond "it still prints the same":
--
-- * @contracts@ is the classic corpus file: a live position whose only act is
--   a bare pattern BINDER — @PARTY B MUST return@, where @return@ names
--   nothing the file declares — so it is where the list has to say that ANY
--   act by B discharges the contract, and two explicit breaches.
-- * @obligation@, @prohibition@, @permission@, @compound@ and @branch@ are one
--   fixture for each shape of rule the list reads: an obligation with its
--   consequence and its fallback, a prohibition respected and violated, a
--   permission unused, @RAND@ and @ROR@ at each of their positions, and a
--   consequence chosen by @BRANCH@.
-- * @compound@ also holds the two shapes that tried the what-if hardest: a
--   condition the tenant's act fails beside an old match on the other side, and
--   an @ROR@ whose alternatives each declare a breach, which the evaluator
--   reduces to one breach.
-- * @out-of-order@ is a trace whose events are not in time order, which the
--   machine reads as written; @named-clock@ is one whose start and last event
--   are stamped by a name, which the list asks the evaluator to work out.
-- * @named-deadline@ is a deadline written as a name, which the list works out
--   before any event has made the machine do so.
-- * @party-input@ is a party the rule is handed as an input, in each shape a
--   @#TRACE@ gives one: a constructor, a name for one, a record by name and
--   written out, an input of an obligation that follows another, and a
--   function of an input. The list reads the party back and tries its act;
--   where it cannot read it, it says so in its own words and never in the
--   evaluator's.
-- * @act-input@ is an act the rule is handed as an input, in part or whole. The
--   list works it out and tries it with its value, before any event has made
--   the machine do so; where it has no value to write, it says why.
-- * @shared-rule@ is one rule used for two obligations, and for three: they
--   are written at one place, and two of the parties print alike. An act that
--   the contract passes over is listed with the reason of the obligation it was
--   built for.
-- * @declared-breach@ is a breach the rule declares (@LEST BREACH@), naming a
--   party, or none, or giving a reason, inside an @ROR@ that stands, beside
--   obligations of another rule whose conditions do not hold. The act of each
--   is passed over for its condition.
--
-- Two properties over all of them. The step log changes no result: the machine
-- is run over every file of the corpus and of the documentation that holds a
-- @#TRACE@, with the log on and with it off, and each directive prints the
-- same.
-- And the default output names no Haskell constructor. A reader who does not program does not know what a
-- @ValObligation@ is, and the golden alone would not notice if one crept in.
module LtsList (spec) where

import Base
import qualified Base.Text as Text
import qualified Data.Aeson.Encode.Pretty as AesonPretty
import qualified Data.ByteString.Lazy as BL
import qualified Data.Text.Encoding as Text
import System.Directory (doesDirectoryExist, listDirectory)
import System.FilePath ((</>), takeBaseName, takeDirectory, takeExtension)
import Test.Hspec
import Test.Hspec.Golden

import L4.API.VirtualFS (checkWithImports, emptyVFS, vfsFromList, TypeCheckWithDepsResult (..))
import L4.EvaluateLazy
  ( execEvalModuleWithDeonticLog
  , execEvalModuleWithEnv
  , prettyEvalDirectiveResult
  , resolveEvalConfig
  )
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Lts.List
import L4.Lts.WhatIf (Rig (..), tracesOf)
import L4.TracePolicy (apiDefaultPolicy)

import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)

import qualified Paths_jl4

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

-- | Where a case's source lives. The golden is named for the stem, under
-- @examples/lts/expected/@.
data Case = MkCase
  { csStem   :: String
  , csSource :: FilePath -> FilePath
    -- ^ the source, given the @jl4@ data dir
  }

-- | The classic corpus file, which the property below reads.
contractsCase :: Case
contractsCase = MkCase "contracts" (\ d -> d </> "examples" </> "ok" </> "contracts.l4")

cases :: [Case]
cases =
  [ contractsCase
  , MkCase "obligation" (\ d -> d </> "examples" </> "lts" </> "obligation.l4")
  , MkCase "prohibition" (\ d -> d </> "examples" </> "lts" </> "prohibition.l4")
  , MkCase "permission" (\ d -> d </> "examples" </> "lts" </> "permission.l4")
  , MkCase "compound" (\ d -> d </> "examples" </> "lts" </> "compound.l4")
  , MkCase "branch" (\ d -> d </> "examples" </> "lts" </> "branch.l4")
  , MkCase "named-deadline" (\ d -> d </> "examples" </> "lts" </> "named-deadline.l4")
  , MkCase "out-of-order" (\ d -> d </> "examples" </> "lts" </> "out-of-order.l4")
  , MkCase "named-clock" (\ d -> d </> "examples" </> "lts" </> "named-clock.l4")
  , partyInputCase
  , MkCase "act-input" (\ d -> d </> "examples" </> "lts" </> "act-input.l4")
  , sharedRuleCase
  , declaredBreachCase
  ]

-- | Rules whose party is an input of the rule, handed over by each @#TRACE@.
partyInputCase :: Case
partyInputCase = MkCase "party-input" (\ d -> d </> "examples" </> "lts" </> "party-input.l4")

-- | One rule used for two obligations, or for three: each obligation is written
-- at the same place, and two of the parties print alike.
sharedRuleCase :: Case
sharedRuleCase = MkCase "shared-rule" (\ d -> d </> "examples" </> "lts" </> "shared-rule.l4")

-- | A breach the rule declares, inside an @ROR@ that stands, beside obligations
-- of another rule whose conditions do not hold.
declaredBreachCase :: Case
declaredBreachCase = MkCase "declared-breach" (\ d -> d </> "examples" </> "lts" </> "declared-breach.l4")

-- | Every @.l4@ file under a directory, in a stable order.
l4FilesUnder :: FilePath -> IO [FilePath]
l4FilesUnder dir = do
  entries <- sort <$> listDirectory dir
  fmap concat $ for entries \ e -> do
    let path = dir </> e
    isDir <- doesDirectoryExist path
    if isDir then l4FilesUnder path else pure [ path | takeExtension path == ".l4" ]

-- | The reports of a case, in order.
reportsOf :: Case -> IO [TraceReport]
reportsOf c = do
  dataDir <- Paths_jl4.getDataDir
  src <- Text.readFile (c.csSource dataDir)
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  r <- case checkWithImports emptyVFS src of
    Left errs -> fail (c.csStem <> ": typecheck failed: " <> show errs)
    Right r -> pure r
  let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}
  fmap catMaybes $ for (tracesOf r.tcdModule) \ tr -> reportOf 0 rig tr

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

-- | Constructor names a reader must never see. Every 'StepOutcome', 'Branch',
-- 'NormPlacement', 'Verdict' and value constructor the list renders from; if a
-- new one is added to the back end, add it here.
constructorNames :: [Text]
constructorNames =
  [ "Waiting", "PartyMismatch", "ActionMismatch", "GuardFailed", "Matched", "Expired", "Breached"
  , "Joined", "ToHence", "ToLest", "ToBreach"
  , "Created", "InEffect", "Violated", "Lapsed"
  , "Discharging", "Breaching", "Advancing", "PassedOver", "Untried"
  , "GuardFalse", "WrongAct", "WrongParty", "NoTaker"
  , "ValObligation", "ValBreached", "ValFulfilled", "ValROp"
  , "DeadlineMissed", "ExplicitBreach", "MkBlame", "MkBlameEntry", "KnownParty", "UnforcedParty"
  , "UnforcedDeadline", "NoDeadline", "Remaining"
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

  describe "the step log changes no result" $
    it "gives every directive of every corpus and doc file that holds a #TRACE the same result with the log on as off" $ do
      dataDir <- Paths_jl4.getDataDir
      cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
      found <- fmap concat $ for [dataDir </> "examples", dataDir </> ".." </> "doc"] l4FilesUnder
      files <- fmap catMaybes $ for found \ f -> do
        src <- Text.readFile f
        -- a file that asks the network, or reads the environment, is not run
        pure if "#TRACE" `Text.isInfixOf` src && not (any (`Text.isInfixOf` src) ["FETCH", "POST", "ENV"]) then Just (f, src) else Nothing
      -- the harness must have found the corpus, or the property says nothing
      length files `shouldSatisfy` (>= 25)
      forM_ files \ (f, src) -> do
        -- a file that imports a sibling finds it by its name, as the command line finds it
        vfs <- if "IMPORT" `Text.isInfixOf` src
          then do
            siblings <- listDirectory (takeDirectory f)
            vfsFromList <$> for [ s' | s' <- sort siblings, takeExtension s' == ".l4" ] \ s' -> do
              contents <- Text.readFile (takeDirectory f </> s')
              pure (Text.pack (takeBaseName s'), contents)
          else pure emptyVFS
        r <- case checkWithImports vfs src of
          Left errs -> fail (f <> ": typecheck failed: " <> show errs)
          Right r -> pure r
        (_, plain) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
        (_, logged) <- execEvalModuleWithDeonticLog cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
        (f, map (prettyEvalDirectiveResult . fst) logged) `shouldBe` (f, map prettyEvalDirectiveResult plain)

  describe "the text names no constructor" $ forM_ cases \ c ->
    it c.csStem $ do
      reports <- reportsOf c
      let txt = Text.intercalate "\n" (map (renderReport True) reports)
          -- a plain substring search: the names are capitalised and the
          -- prose is not, so "Expired" is caught and "expired" is allowed
          hits = [ n | n <- constructorNames, n `Text.isInfixOf` txt ]
      hits `shouldBe` []

  describe "contracts: a live position" $
    it "the first trace owes B a return, lists the tick as breaching and ANY act by B as discharging" $ do
      reports <- reportsOf contractsCase
      case reports of
        (rp : _) -> do
          rp.rpStanding `shouldBe` InProgress
          rp.rpClock `shouldBe` Just 10
          fmap fst rp.rpNext `shouldBe` Just 14
          let txt = renderReport False rp
          txt `shouldSatisfy` Text.isInfixOf "B MUST return — due by 14 (4 from now)"
          txt `shouldSatisfy` Text.isInfixOf "B does anything now (at 10) → fulfilled"
          txt `shouldSatisfy` Text.isInfixOf "this obligation's pattern matches any act by B: the rule binds `return` rather than naming an act"
          txt `shouldSatisfy` Text.isInfixOf "the verdict above is one act's, not the set's: `return` = delivery was replayed, and another member may end elsewhere"
          txt `shouldNotSatisfy` Text.isInfixOf "What could not be tried:"
        [] -> expectationFailure "no reports"

  describe "party-input: a party the #TRACE handed the rule" do
    it "works the party out, lists the act under it, and says in its own words why it cannot where it cannot" do
      reports <- reportsOf partyInputCase
      let txts = map (renderReport False) reports
          has needle = Text.isInfixOf needle
          at i = txts !! i
      length txts `shouldBe` 24
      -- most traces list the act of the party as what discharges the contract,
      -- under the party the breach beside it names, and not under the input
      let discharging =
            [ (0, "alice does repay OF 1000 now (at 0) → fulfilled")
            , (1, "alice does repay OF 1000 now (at 0) → fulfilled")
            , (2, "Person OF \"Ada\" does repay OF 1000 now (at 0) → fulfilled")
            , (3, "Person OF \"Alice\" does repay OF 1000 now (at 0) → fulfilled")
            , (4, "Person OF \"Bea\" does pay OF 100 now (at 2) → fulfilled")
            , (5, "bank does repay OF 1000 now (at 0) → fulfilled")
            , (6, "bank does repay OF 1000 now (at 0) → fulfilled")
            , (7, "bank does repay OF 1000 now (at 0) → fulfilled")
            , (8, "alice does repay OF 1000 now (at 0) → fulfilled")
            , (9, "bank does repay OF 1000 now (at 0) → fulfilled")
            , (10, "Acct OF 2 does repay OF 5 now (at 0) → fulfilled")
            , (14, "Booking OF (DATE OF 1, 1, 2000), (TIME OF 9, 30, 0.0) does repay OF 5 now (at 0) → fulfilled")
            , (18, "alice does repay OF 1000 now (at 0) → fulfilled")
            , (19, "bank does repay OF 5 now (at 0) → fulfilled")
            , (20, "alice does repay OF 5 now (at 0) → fulfilled")
            , (23, "Stamp OF (DATE OF 1, 1, 2000), (TIME OF 23, 59, 60.0) does repay OF 5 now (at 0) → fulfilled")
            ]
      forM_ discharging \ (i, actor) -> do
        at i `shouldSatisfy` has "What would discharge it (the contract ends fulfilled):"
        at i `shouldSatisfy` has actor
        at i `shouldNotSatisfy` has "borrower does"
        at i `shouldNotSatisfy` has "buyer does"
        at i `shouldNotSatisfy` has "who does"
      -- the obligation keeps the rule's own wording
      at 0 `shouldSatisfy` has "borrower MUST repay OF 1000 — due by 30 (30 from now)"
      at 4 `shouldSatisfy` has "buyer MUST pay OF 100 — due by 9 (7 from now)"
      -- under RAND neither act discharges the contract; each moves it on, and
      -- each is by the party the breach names
      at 11 `shouldSatisfy` has "alice does repay OF 1 now (at 0) → then:"
      at 11 `shouldSatisfy` has "bank does deliver now (at 0) → then:"
      at 11 `shouldNotSatisfy` has "What could not be tried:"
      -- the clock is the document's: TODAY in the declared zone is 31 December
      at 18 `shouldSatisfy` has "alice is in breach"
      -- a deadline named by an input, which the party read, is known, and is said as a number
      at 19 `shouldSatisfy` has "due by 7 (7 from now)"
      at 19 `shouldNotSatisfy` has "grace from now"
      -- and so is the one of the same rule without the party reading it
      at 20 `shouldSatisfy` has "due by 7 (7 from now)"
      at 20 `shouldNotSatisfy` has "grace from now"
      -- the ones it cannot work out: the list's sentence, and the evaluator's message said to be the evaluator's
      let untried =
            [ (12, "the party is an assumed term, which stands for no value, so the list cannot build an act by it")
            , (13, "the party could not be worked out; the evaluator says: Division by zero in the operation: DIVIDED BY")
            , (15, "the party is nested more than 200 levels deep, which the list does not write out, so the list cannot build an act by it")
            , (16, "the party is a date with a time and a time zone, which the list does not write out, so the list cannot build an act by it")
            , (17, "the party is a function, so the list cannot build an act by it")
            , (21, "the party holds a date with a time and a time zone, which the list does not write out, so the list cannot build an act by it")
            , (22, "the party holds a function, so the list cannot build an act by it")
            ]
      forM_ untried \ (i, why) -> do
        at i `shouldSatisfy` has "What could not be tried:"
        at i `shouldSatisfy` has why
        at i `shouldNotSatisfy` has "What would discharge it"
      forM_ txts \ txt -> do
        txt `shouldNotSatisfy` has "Internal error"
        txt `shouldNotSatisfy` has "is not in scope"
        txt `shouldNotSatisfy` has "what-if"

  describe "shared-rule: one rule, several obligations" do
    it "gives an act the reason of the obligation it was built for" do
      reports <- reportsOf sharedRuleCase
      let txts = map (renderReport False) reports
          -- the lines under "What the contract would pass over", without their bullets
          passedOver txt =
            map (Text.strip . Text.drop 1 . Text.strip)
              (takeWhile (not . Text.null . Text.strip)
                (drop 1 (dropWhile (not . Text.isInfixOf "What the contract would pass over") (Text.lines txt))))
          condition = " — its condition (PROVIDED) does not hold"
      length txts `shouldBe` 14
      -- two parties, and the condition of neither holds: each act is passed over for its own condition
      map passedOver (take 8 txts) `shouldBe`
        [ [ "alice does pay OF 7 now (at 0)" <> condition
          , "bob does pay OF 7 now (at 0)" <> condition ]
        -- the condition of bob's holds, and his act moves things along
        , [ "alice does pay OF 7 now (at 0)" <> condition ]
        -- one party twice, and the second obligation takes the act: nothing is passed over
        , []
        -- one party twice, and the condition of neither holds
        , [ "alice does pay OF 7 now (at 0)" <> condition
          , "alice does pay OF 7 now (at 0)" <> condition ]
        -- three parties
        , [ "alice does pay OF 7 now (at 0)" <> condition
          , "bob does pay OF 7 now (at 0)" <> condition
          , "carol does pay OF 7 now (at 0)" <> condition ]
        -- one party, two amounts: the act of the second is not passed over for the first's amount
        , [ "alice does pay OF 7 now (at 1)" <> condition
          , "alice does pay OF 9 now (at 1)" <> condition ]
        -- a third and 0.3333333333333333 print alike, before and after the machine works them out
        , [ "0.3333333333333333 does pay OF 7 now (at 0)" <> condition
          , "0.3333333333333333 does pay OF 7 now (at 0)" <> condition ]
        , [ "0.3333333333333333 does pay OF 7 now (at 1)" <> condition
          , "0.3333333333333333 does pay OF 7 now (at 1)" <> condition ]
        ]
      forM_ txts \ txt -> do
        txt `shouldNotSatisfy` Text.isInfixOf "it is not this party's to do"
        txt `shouldNotSatisfy` Text.isInfixOf "it is not the act awaited"

    it "says so, and gives no reason, when it cannot tell which obligation of the rule passed an act over" do
      reports <- reportsOf sharedRuleCase
      let txts = map (renderReport False) reports
          has needle = Text.isInfixOf needle
          cannotTell = "no obligation took it, but the list cannot tell this act's obligation from another of the same rule, and they give different reasons"
          condition = " — its condition (PROVIDED) does not hold"
          at i = txts !! i
      -- an obligation of the rule logged a step and is gone, and the steps do not say which one is carol's
      at 8 `shouldSatisfy` has ("carol does pay OF 7 now (at 1) — " <> cannotTell)
      -- carol's name is known, so the steps that name her are hers alone
      at 9 `shouldSatisfy` has ("carol does pay OF 7 now (at 1)" <> condition)
      at 9 `shouldNotSatisfy` has cannotTell
      -- one party with three amounts: the acts of the two that are in force
      at 10 `shouldSatisfy` has ("alice does pay OF 11 now (at 1) — " <> cannotTell)
      at 10 `shouldSatisfy` has ("alice does pay OF 13 now (at 1) — " <> cannotTell)
      at 11 `shouldSatisfy` has ("alice does pay OF 11 now (at 2) — " <> cannotTell)
      at 11 `shouldSatisfy` has ("alice does pay OF 13 now (at 2) — " <> cannotTell)

    it "passes over an act whose condition is false, when an earlier act of an obligation on the right of the rule was a payment" do
      reports <- reportsOf sharedRuleCase
      let txts = map (renderReport False) reports
          has needle = Text.isInfixOf needle
          passedOver = "What the contract would pass over"
          condition = "alice does pay OF 7 now (at 1) — its condition (PROVIDED) does not hold"
          at i = txts !! i
      -- bob has paid, on the right of an RAND, and alice's act is not taken
      at 12 `shouldSatisfy` has passedOver
      at 12 `shouldSatisfy` has condition
      at 12 `shouldNotSatisfy` has "What would move things along"
      -- the same, with an ROR met by its right alternative
      at 13 `shouldSatisfy` has passedOver
      at 13 `shouldSatisfy` has condition
      at 13 `shouldNotSatisfy` has "What would move things along"

  describe "declared-breach: a breach the rule declares, in an ROR that stands" do
    it "passes over each act whose condition does not hold, whoever the declared breach names" do
      reports <- reportsOf declaredBreachCase
      let txts = map (renderReport False) reports
          has needle = Text.isInfixOf needle
          condition = " — its condition (PROVIDED) does not hold"
      length txts `shouldBe` 6
      forM_ (zip [0 :: Int ..] txts) \ (i, txt) -> do
        -- the party who breached is bob; alice and carol still owe, and neither condition holds
        (i, txt) `shouldSatisfy` \ _ -> has "What the contract would pass over" txt
        (i, txt) `shouldSatisfy` \ _ -> has ("Person OF \"alice\", 1 does pay OF 7 now (at 2)" <> condition) txt
        (i, txt) `shouldSatisfy` \ _ -> has ("Person OF \"carol\", 3 does pay OF 7 now (at 2)" <> condition) txt
        (i, txt) `shouldSatisfy` \ _ -> not (has "What would move things along" txt)
        (i, txt) `shouldSatisfy` \ _ -> not (has "What could not be tried" txt)
