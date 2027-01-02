-- | The instance ledger of OPERATIONAL-LOWERING-SPEC, work packages WPO0
-- (the pure ledger: rows, the store interface and its in-memory store,
-- 'appendIf', the position query) and WPO1 (time: the clock, ticks).
--
-- The conformance fixture is the brief's own
-- @jl4/examples/explore/brief/d3-atomic.l4@, read from the tree, and the
-- strict-mode pair is @jl4/examples/explore/ledger/d3-reopen.l4@. Every
-- verdict below is the evaluator's, read back through "L4.Lts.WhatIf"'s
-- classification; nothing here knows what the dinner rule says.
--
-- §8 acceptance items covered here: Sequence A, Sequence B (less its
-- @l4 run@ half, which is @l4-cli-test@'s "two oracles"), bitemporal,
-- idempotency before the guard. Concurrency against the in-memory store is
-- sampled, not the WPO2 item.
module LedgerSpec (spec) where

import Control.Concurrent (forkIO)
import Control.Concurrent.MVar (newEmptyMVar, putMVar, takeMVar)
import Control.Monad (forM, forM_, when)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.Ratio ((%))
import qualified Data.Text as Text
import qualified Data.Text.IO as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import System.Directory (doesFileExist, getCurrentDirectory)
import System.FilePath (takeDirectory, (</>))
import Test.Hspec
import Test.Hspec.QuickCheck (modifyMaxSuccess, prop)
import Test.QuickCheck hiding (Result, replay)

import Data.Either (isRight)
import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.EvaluateLazy (resolveEvalConfig)
import L4.EvaluateLazy.DeonticStep (DeonticStep (..), StepOutcome (..))
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Ledger.Append
import L4.Ledger.Offer (offersFor)
import L4.Ledger.Replay
import L4.Ledger.Row
import L4.Ledger.Store
import L4.Lts.WhatIf (Candidate (..), CandidateKind (..), Hypothetical (..), Outcome (..), discharging, hypotheticalExpr)
import L4.Syntax (Expr (..), Lit (..), getUnique)
import L4.TracePolicy (apiDefaultPolicy)
import qualified L4.TypeCheck as TypeCheck

spec :: Spec
spec = do
  deps <- runIO loadDeployments
  pureSpec
  storeSpec
  dinnerSpec deps
  strictSpec deps
  positionSpec deps
  timeSpec deps
  underHeadingSpec deps
  calendarSpec
  namedDaySpec
  readsTheDaySpec

----------------------------------------------------------------------------
-- Fixtures
----------------------------------------------------------------------------

data Deps = MkDeps
  { dinner :: Deployment
    -- ^ d3-atomic.l4, versioned on the dinner status record
  , reopen :: Deployment
    -- ^ d3-reopen.l4, the same
  , properties :: Text.Text
    -- ^ properties.l4, the module both import
  }

-- | The fixtures, read from the tree. `cabal test` runs in the package
-- directory, so the repository is found by walking up to it; a missing
-- fixture fails loudly rather than skipping.
loadDeployments :: IO Deps
loadDeployments = do
  root <- getCurrentDirectory >>= findRoot
  let read' rel = Text.readFile (root </> rel)
  d3 <- read' "jl4/examples/explore/brief/d3-atomic.l4"
  props <- read' "jl4/examples/explore/brief/properties.l4"
  re <- read' "jl4/examples/explore/ledger/d3-reopen.l4"
  let dep i src = MkDeployment
        { deploymentId = i
        , deploymentVersion = i <> "-v1"
        , deploymentSource = src
        , deploymentImports = [("properties", props)]
        , versionedCells = ["dinner status record"]
        }
  pure MkDeps {dinner = dep "d3-atomic" d3, reopen = dep "d3-reopen" re, properties = props}
  where
    findRoot d = do
      found <- doesFileExist (d </> "jl4/examples/explore/brief/d3-atomic.l4")
      if found then pure d
      else if takeDirectory d == d then fail "LedgerSpec: the repository root (jl4/examples/explore/brief/d3-atomic.l4) was not found above the working directory"
      else findRoot (takeDirectory d)

-- | A ledger over a fresh in-memory store, with a clock the test sets.
data Env = MkEnv
  { ledgerOf :: Ledger
  , clockRef :: IORef Rational
  }

newEnv :: IO Env
newEnv = do
  st <- newMemoryStore
  ref <- newIORef 0
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  pure MkEnv
    { ledgerOf = MkLedger {store = st, clock = readIORef ref, evalConfig = cfg, timeBound = 120000000, retryCap = 8}
    , clockRef = ref
    }

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 10 25) (secondsToDiffTime 0)

-- | Set the clock, then do something.
atClock :: Env -> Rational -> IO a -> IO a
atClock env t act = writeIORef env.clockRef t >> act

-- The evening's acts, as the fixtures spell them.
check, bobBuys, bobCancels, buy, buyUnanswered, deliver, done :: Text.Text
check = "`Alice checks whether dinner is bought`"
bobBuys = "`ledger records Bob's purchase`"
bobCancels = "`ledger records Bob's cancellation`"
buy = "`Alice buys dinner` TRUE"
buyUnanswered = "`Alice buys dinner` FALSE"
deliver = "`Messages delivers the message`"
done = "`Alice is done`"

-- | An act by World (every act's party, option C), keyed.
proposal :: Text.Text -> Text.Text -> Proposed
proposal key a = MkProposed
  { party = "World", action = a, claimedAt = Nothing, decidedAgainst = Nothing
  , idempotencyKey = key, strict = False }

claiming :: Rational -> Proposed -> Proposed
claiming t p = p {claimedAt = Just t}

-- | Decided against this head, strictly or not.
against :: SeqNo -> Bool -> Proposed -> Proposed
against seen s p = MkProposed
  { party = p.party, action = p.action, claimedAt = p.claimedAt, decidedAgainst = Just seen
  , idempotencyKey = p.idempotencyKey, strict = s }

-- | The result, which must be 'Appended'.
appended :: HasCallStack => Result -> IO Result
appended r = case r of
  Appended {} -> pure r
  other -> do
    expectationFailure ("expected Appended, got " <> show other)
    pure other

rowsOf :: Env -> Instance -> IO [Row]
rowsOf env inst = env.ledgerOf.store.readRows (instanceKey inst)

-- | Create the instance at 18:00 and propose each act at its time.
history :: Env -> Instance -> [(Rational, Proposed)] -> IO [Result]
history env inst acts = do
  _ <- atClock env 64800 (createInstance env.ledgerOf inst "`the arrangement`") >>= appended
  forM acts \ (t, p) -> atClock env t (appendIf env.ledgerOf inst p) >>= appended

commitsDinner :: Result -> Bool
commitsDinner r = any (Text.isPrefixOf "COMMIT `dinners bought`") r.wrote

-- | What a result says it committed, as the lines @wrote@ would carry.
commitLines :: Result -> [Text.Text]
commitLines r = [ "COMMIT `" <> c.cell <> "` IS " <> c.value | Just cs <- [r.commits], c <- cs ]

recordsTaken :: Result -> Bool
recordsTaken r = "COMMIT `dinner status record` IS taken" `elem` r.wrote

positionNow :: HasCallStack => Env -> Instance -> IO LedgerPosition
positionNow env inst = positionOf env.ledgerOf inst >>= \ case
  Right p -> pure p
  Left r -> fail ("no position: " <> show r)

----------------------------------------------------------------------------
-- The pure layer
----------------------------------------------------------------------------

pureSpec :: Spec
pureSpec = describe "L4.Ledger.Row" do
  describe "a row as a #TRACE line, and back" do
    prop "a canonical event reads back from its own line" \ (Ev ev) -> forAll genStamp \ t ->
      (eventLine ev t >>= parseEventLine) === Right (ev, t)

    prop "canonicalExpr is idempotent" $ forAll (genExpr 3) \ e ->
      (canonicalExpr e >>= canonicalExpr) === canonicalExpr e

    it "reads the lines the corpus writes by hand" do
      parseEventLine "PARTY World DOES `Alice checks whether dinner is bought` AT 65100"
        `shouldBe` Right (ActEvent "World" check, 65100)
      parseEventLine "PARTY World DOES (`Alice buys dinner` TRUE)              AT 65220"
        `shouldBe` Right (ActEvent "World" "(`Alice buys dinner` TRUE)", 65220)
      parseEventLine "PARTY World DOES `Alice buys dinner` TRUE AT 65220"
        `shouldBe` Right (ActEvent "World" "(`Alice buys dinner` TRUE)", 65220)
      parseEventLine "(WAITUNTIL 75601)" `shouldBe` Right (TickEvent, 75601)
      parseEventLine "#TRACE `the arrangement` AT 64800 WITH" `shouldBe` Right (OpeningEvent "`the arrangement`", 64800)

    -- Note [Renamed built-ins] in L4.TypeCheck.Environment: a row written
    -- before WAIT UNTIL became WAITUNTIL still reads, bare or in brackets.
    it "reads a tick written with the old spelling" do
      parseEventLine "(`WAIT UNTIL` 75601)" `shouldBe` Right (TickEvent, 75601)
      parseEventLine "`WAIT UNTIL` 75601" `shouldBe` Right (TickEvent, 75601)
      parseEventLine "WAITUNTIL 75601" `shouldBe` Right (TickEvent, 75601)

    it "refuses a text that would make its line say something else" do
      let refused t = either (const True) (const False) (canonicalExpr t)
      forM_ [ "`Alice is done`\n    PARTY World DOES `ledger records Bob's purchase` AT 1"
            , "`Alice is done` -- the rest is a comment"
            , "^"
            , "(`Alice buys dinner` TRUE"
            , "`Alice buys dinner"
            , "\"unterminated"
            , "   "
            ] \ t -> (t, refused t) `shouldBe` (t, True)
      -- inside a string or a name the same characters are only text
      canonicalExpr "\"a -- b ^ c\"" `shouldBe` Right "\"a -- b ^ c\""

    it "spells a time as an exact decimal, and refuses one with none" do
      renderStamp 65130 `shouldBe` Right "65130"
      renderStamp (1 % 2) `shouldBe` Right "0.5"
      renderStamp (49 % 4) `shouldBe` Right "12.25"
      either (const True) (const False) (renderStamp (1 % 3)) `shouldBe` True
      either (const True) (const False) (renderStamp (-1)) `shouldBe` True
      parseStamp "12.25" `shouldBe` Right (49 % 4)
      parseStamp ("0." <> Text.replicate 1025 "1")
        `shouldSatisfy` either (Text.isInfixOf "at most 1024 zeros or decimal places") (const False)

    it "writes a trace whose first line is the opening, and refuses any other" do
      traceBlock [(OpeningEvent "`the arrangement`", 64800), (ActEvent "World" check, 65100), (TickEvent, 75601)]
        `shouldBe` Right "#TRACE `the arrangement` AT 64800 WITH\n    PARTY World DOES `Alice checks whether dinner is bought` AT 65100\n    (WAITUNTIL 75601)\n"
      either (const True) (const False) (traceBlock [(ActEvent "World" check, 65100)]) `shouldBe` True

  describe "the two times of a row (§3.4)" do
    prop "txTime never decreases, and a reported act's at stays in [previous at, txTime]" $
      forAll (listOf ((,,) <$> genStamp <*> genStamp <*> arbitrary)) \ steps ->
        let go _ _ [] = property True
            go prevAt prevTx ((now, claimed, decides) : rest) =
              let tx = nextTxTime (Just prevTx) now
                  t = if decides then tx else clampReported prevAt tx claimed
              in counterexample (show (prevAt, prevTx, now, claimed, decides, tx, t))
                   (tx >= prevTx .&&. tx >= now .&&. t >= prevAt .&&. t <= tx .&&. go t tx rest)
        in go 0 0 steps

    it "clamps a claimed time to the previous row's at and to txTime" do
      clampReported 64800 65100 60000 `shouldBe` 64800
      clampReported 64800 65100 99999 `shouldBe` 65100
      clampReported 64800 65100 65000 `shouldBe` 65000
      nextTxTime (Just 65300) 65250 `shouldBe` 65300

-- | An event in canonical form, for the round trip.
newtype Ev = Ev RowEvent
  deriving stock Show

instance Arbitrary Ev where
  arbitrary = Ev <$> oneof
    [ OpeningEvent <$> canonical (genExpr 3)
    , ActEvent <$> canonical (genExpr 2) <*> canonical (genExpr 3)
    , pure TickEvent ]
    where
      canonical g = g >>= \ e -> either (const discard) pure (canonicalExpr e)

-- | L4-ish expressions, with the keywords a line splits on hidden where
-- the line must not see them: in names, in strings, in parentheses.
genExpr :: Int -> Gen Text.Text
genExpr 0 = genAtom
genExpr n = oneof
  [ genAtom
  , (\ a b -> a <> " " <> b) <$> genExpr (n - 1) <*> genAtom
  , (\ e -> "(" <> e <> ")") <$> genExpr (n - 1)
  , (\ e -> "(" <> e <> " AT 5)") <$> genExpr (n - 1)
  ]

genAtom :: Gen Text.Text
genAtom = oneof
  [ elements ["World", "Alice", "TRUE", "FALSE", "0", "42", "`Alice buys dinner`", "`a name with DOES and AT in it`", "`Bob's`"]
  , (\ s -> "\"" <> s <> "\"") . Text.concat <$> listOf (elements ["a", " ", "DOES", "AT", "\\\"", "\\\\", "(", ")", "`", "^", "--", "#TRACE"])
  , Text.pack <$> listOf1 (elements ['a' .. 'z'])
  ]

-- | Times with an exact decimal form, as the ledger clock gives.
genStamp :: Gen Rational
genStamp = do
  n <- chooseInteger (0, 10000000)
  a <- chooseInt (0, 3)
  b <- chooseInt (0, 3)
  pure (n % (2 ^ a * 5 ^ b))

----------------------------------------------------------------------------
-- The store
----------------------------------------------------------------------------

storeSpec :: Spec
storeSpec = describe "L4.Ledger.Store (in-memory)" do
  let k = MkInstanceKey {deployment = "d", instanceName = "i"}
      mkRow n tag = MkRow
        { seqNo = n, event = TickEvent, at = 0, txTime = 0, verdict = VAdvancing
        , decidedAgainst = Nothing, idempotencyKey = Just tag, ruleVersion = "t" }

  it "appends only at head plus one, and says the head when it refuses" do
    st <- newMemoryStore
    st.readRows k >>= (`shouldBe` [])
    st.appendRow k 1 (mkRow 1 "a") >>= (`shouldBe` Right ())
    st.appendRow k 1 (mkRow 1 "b") >>= (`shouldBe` Left 1)
    st.appendRow k 3 (mkRow 3 "c") >>= (`shouldBe` Left 1)
    st.appendRow k 2 (mkRow 2 "d") >>= (`shouldBe` Right ())
    map (.seqNo) <$> st.readRows k >>= (`shouldBe` [1, 2])
    st.readRows k {instanceName = "other"} >>= (`shouldBe` [])

  it "leaves a gapless history when appenders race" do
    st <- newMemoryStore
    let threads = 8
        each = 20
        appendOne tag = do
          rows <- st.readRows k
          let n = length rows + 1
          st.appendRow k n (mkRow n tag) >>= either (const (appendOne tag)) pure
    dones <- forM [1 .. threads :: Int] \ t -> do
      v <- newEmptyMVar
      _ <- forkIO (mapM_ (\ i -> appendOne (Text.pack (show (t, i)))) [1 .. each :: Int] >> putMVar v ())
      pure v
    mapM_ takeMVar dones
    rows <- st.readRows k
    map (.seqNo) rows `shouldBe` [1 .. threads * each]
    length (filter (\ r -> maybe False (Text.isPrefixOf "(3,") r.idempotencyKey) rows) `shouldBe` each

----------------------------------------------------------------------------
-- appendIf on the dinner fixture
----------------------------------------------------------------------------

dinnerSpec :: Deps -> Spec
dinnerSpec deps = describe "appendIf on d3-atomic.l4" do
  it "Sequence A (§6): four rows, the fourth row's step logs the block, and no dinner is committed" do
    env <- newEnv
    let inst = MkInstance deps.dinner "A"
    rs <- history env inst
      [ (65100, proposal "A2" check)
      , (65160, proposal "A3" bobBuys)
      , (65220, proposal "A4" buy) ]
    rows <- rowsOf env inst
    map (.seqNo) rows `shouldBe` [1 .. 4]
    map (.at) rows `shouldBe` [64800, 65100, 65160, 65220]
    map (.verdict) rows `shouldBe` replicate 4 VAdvancing
    case rs of
      [_, r3, r4] -> do
        recordsTaken r3 `shouldBe` True
        r4.row.event `shouldBe` ActEvent "World" "(`Alice buys dinner` TRUE)"
        r4.wrote `shouldBe` ["RECORD Alice's `belief` IS taken", "RECORD Alice's `plan` IS stopped"]
        -- appended, and it committed nothing: a recorded attempt, not a purchase
        r4.commits `shouldBe` Just []
      _ -> expectationFailure "three appends"
    forM_ rs \ r -> commitLines r `shouldBe` filter (Text.isPrefixOf "COMMIT ") r.wrote
    any commitsDinner rs `shouldBe` False
    pos <- positionNow env inst
    officialCount "dinners bought" pos.ledgerAtHead `shouldBe` 0

  it "Sequence B (§6): the buy is row 3 and commits the dinner, Bob's purchase is row 4, and the evening closes FULFILLED with one dinner" do
    env <- newEnv
    let inst = MkInstance deps.dinner "B"
    rs <- history env inst
      [ (65100, proposal "B2" check)
      , (65130, proposal "B3" buy)
      , (65160, proposal "B4" bobBuys) ]
    case rs of
      [_, r3, r4] -> do
        r3.row.seqNo `shouldBe` 3
        r3.wrote `shouldContain` ["COMMIT `dinners bought` IS `dinner for two`", "COMMIT `open at acceptance` IS TRUE"]
        r3.commits `shouldBe` Just [MkCommit "dinners bought" "`dinner for two`", MkCommit "open at acceptance" "TRUE"]
        r4.row.seqNo `shouldBe` 4
        recordsTaken r4 `shouldBe` True
        commitsDinner r4 `shouldBe` False
        r4.commits `shouldBe` Just [MkCommit "dinner status record" "taken"]
      _ -> expectationFailure "three appends"
    ticked <- atClock env 75700 (appendDueTicks env.ledgerOf inst)
    case ticked of
      Right [t] -> do
        t.seqNo `shouldBe` 5
        t.event `shouldBe` TickEvent
        t.at `shouldBe` 75601
        t.txTime `shouldBe` 75700
        t.verdict `shouldBe` VDischarging
      other -> expectationFailure ("one tick, got " <> show other)
    pos <- positionNow env inst
    pos.terminal `shouldBe` True
    officialCount "dinners bought" pos.ledgerAtHead `shouldBe` 1

  it "is bitemporal (§3.4, R-O1): a reported act's claimed time is clamped, a committing act takes txTime, and txTime never decreases" do
    env <- newEnv
    let inst = MkInstance deps.dinner "bitemporal"
    rs <- history env inst
      [ (65100, claiming 60000 (proposal "t2" check))     -- before the previous row's at
      , (65160, claiming 65000 (proposal "t3" bobBuys))   -- COMMITs: the claim is ignored
      , (65300, claiming 65280 (proposal "t4" deliver))   -- inside the window: kept
      , (65250, claiming 99999 (proposal "t5" done)) ]    -- the clock stepped back; a claim past txTime
    -- a step that wrote to the official record is stamped at txTime, so a reply
    -- that lists commits is never one of a row at a claimed, earlier time
    forM_ rs \ r -> when (maybe False (not . null) r.commits) (r.row.at `shouldBe` r.row.txTime)
    any (maybe False (not . null) . (.commits)) rs `shouldBe` True
    rows <- rowsOf env inst
    map (.at) rows `shouldBe` [64800, 64800, 65160, 65280, 65300]
    map (.txTime) rows `shouldBe` [64800, 65100, 65160, 65300, 65300]
    map (.verdict) rows `shouldBe` replicate 5 VAdvancing

  it "looks the idempotency key up before the guard: a retry reads done, never forbidden" do
    env <- newEnv
    let inst = MkInstance deps.dinner "idempotent"
        l = env.ledgerOf
    _ <- history env inst [(65100, proposal "k" check), (65160, proposal "b" bobBuys)]
    -- the same proposal again
    r <- atClock env 65170 (appendIf l inst (proposal "k" check)) >>= appended
    r.row.seqNo `shouldBe` 2
    r.replayed `shouldBe` False
    -- the step is not replayed, so what it committed is not known: the field
    -- is absent, and not the empty list that would say nothing was committed
    r.commits `shouldBe` Nothing
    -- the same key, sent strict against head 1: the guard would refuse it...
    atClock env 65180 (appendIf l inst (against 1 True (proposal "fresh" check))) >>= \ case
      Conflict {} -> pure ()
      other -> expectationFailure ("a fresh key is held to the guard: " <> show other)
    -- ...and the key is found first, so the original row is returned
    r' <- atClock env 65180 (appendIf l inst (against 1 True (proposal "k" check))) >>= appended
    r'.row.seqNo `shouldBe` 2
    -- a reused key with a different payload is not compared (D-O1, open)
    r'' <- atClock env 65190 (appendIf l inst (proposal "k" "`no such act`")) >>= appended
    r''.row.seqNo `shouldBe` 2
    map (.seqNo) <$> rowsOf env inst >>= (`shouldBe` [1, 2, 3])

  it "lists what the opening committed, and reports a retry of a committing act as absent and not as empty" do
    env <- newEnv
    let inst = MkInstance deps.dinner "commits"
        l = env.ledgerOf
    created <- atClock env 64800 (createInstance l inst "`the arrangement`") >>= appended
    created.commits `shouldBe` Just [MkCommit "dinner status record" "opened"]
    _ <- atClock env 65100 (appendIf l inst (proposal "c2" check)) >>= appended
    bought <- atClock env 65130 (appendIf l inst (proposal "c3" buy)) >>= appended
    commitsDinner bought `shouldBe` True
    bought.commits `shouldSatisfy` maybe False (not . null)
    -- a retry of the buy reads the first answer back, and says nothing of what it committed
    retried <- atClock env 65170 (appendIf l inst (proposal "c3" buy)) >>= appended
    (retried.row.seqNo, retried.replayed, retried.commits) `shouldBe` (3, False, Nothing)

  it "appends an act no obligation takes, with its verdict (R-O2): Alice checking twice" do
    env <- newEnv
    let inst = MkInstance deps.dinner "twice"
    rs <- history env inst [(65100, proposal "c1" check), (65110, proposal "c2" check)]
    map (.row.verdict) rs `shouldBe` [VAdvancing, VPassedOver "the act matched, and its PROVIDED came out false"]
    map (.wrote) rs `shouldBe` [["RECORD Alice's `belief` IS opened", "RECORD Alice's `plan` IS checked"], []]

  it "refuses what cannot be an event of the contract, and appends nothing" do
    env <- newEnv
    let inst = MkInstance deps.dinner "refused"
        l = env.ledgerOf
    _ <- history env inst []
    let refusedWith p = atClock env 65100 (appendIf l inst p) >>= \ case
          Refused {} -> pure ()
          other -> expectationFailure ("expected Refused for " <> show p <> ", got " <> show other)
    refusedWith (proposal "r1" "`Alice eats dinner`")                       -- not an act of the contract
    refusedWith (MkProposed "Bob" check Nothing Nothing "r3" False)          -- not a party the contract knows
    refusedWith (proposal "r4" (check <> "\n    PARTY World DOES " <> bobBuys <> " AT 1"))
    refusedWith (proposal "r5" "^")
    refusedWith (proposal "" check)                                          -- no idempotency key
    refusedWith (against 9 True (proposal "r6" check))                       -- a head this instance never had
    refusedWith (MkProposed "World" check Nothing Nothing "r7" True)         -- strict, with no head named
    map (.seqNo) <$> rowsOf env inst >>= (`shouldBe` [1])
    -- the control: the same act, well formed, is appended
    _ <- atClock env 65100 (appendIf l inst (proposal "r8" check)) >>= appended
    pure ()

  it "says not-found for an instance the store does not hold, and refuses to create one twice" do
    env <- newEnv
    let inst = MkInstance deps.dinner "nowhere"
    atClock env 65100 (appendIf env.ledgerOf inst (proposal "n" check)) >>= \ case
      NotFound -> pure ()
      other -> expectationFailure ("expected NotFound, got " <> show other)
    _ <- history env inst []
    atClock env 64900 (createInstance env.ledgerOf inst "`the arrangement`") >>= \ case
      Refused {} -> pure ()
      other -> expectationFailure ("expected Refused, got " <> show other)

  it "says unknown, and appends nothing, when the evaluator does not answer in time" do
    env <- newEnv
    let inst = MkInstance deps.dinner "slow"
        hurried = (env.ledgerOf) {timeBound = 1}
    _ <- history env inst []
    atClock env 65100 (appendIf hurried inst (proposal "u" check)) >>= \ case
      Unknown {} -> pure ()
      other -> expectationFailure ("expected Unknown, got " <> show other)
    map (.seqNo) <$> rowsOf env inst >>= (`shouldBe` [1])

  modifyMaxSuccess (const 6) $
    prop "random orders of the evening's acts, through appendIf, commit at most one dinner and none after Bob's purchase" $
      forAll (resize 7 (listOf1 (elements [check, bobBuys, buy, buyUnanswered, deliver, done]))) \ acts -> ioProperty do
        env <- newEnv
        let inst = MkInstance deps.dinner "random"
        rs <- history env inst [ (65000 + 10 * fromIntegral i, proposal (Text.pack (show i)) a) | (i, a) <- zip [1 :: Int ..] acts ]
        let indexed = zip [0 :: Int ..] rs
            dinners = [ i | (i, r) <- indexed, commitsDinner r ]
            takens  = [ i | (i, r) <- indexed, recordsTaken r ]
        pure $ counterexample (show (acts, map (.wrote) rs)) $
          length dinners <= 1 .&&. and [ d < t | d <- dinners, t <- takens ]

----------------------------------------------------------------------------
-- Strict mode: the per-cell version (§2, R-O4)
----------------------------------------------------------------------------

strictSpec :: Deps -> Spec
strictSpec deps = describe "strict mode on d3-reopen.l4: Bob's purchase recorded and cancelled between Alice's read and her buy" do
  let pairHistory env name = do
        let inst = MkInstance deps.reopen name
        _ <- history env inst
          [ (65100, proposal "p2" check)
          , (65160, proposal "p3" bobBuys)
          , (65190, proposal "p4" bobCancels) ]
        pure inst

  it "the default semantic guard lets Alice buy: dinner is unbought again" do
    env <- newEnv
    inst <- pairHistory env "default"
    r <- atClock env 65220 (appendIf env.ledgerOf inst (against 2 False (proposal "p5" buy))) >>= appended
    r.row.seqNo `shouldBe` 5
    commitsDinner r `shouldBe` True
    r.wrote `shouldContain` ["COMMIT `open at acceptance` IS TRUE"]

  it "strict = True refuses the same proposal with Conflict: the cell's version moved by two, and nothing is appended" do
    env <- newEnv
    inst <- pairHistory env "strict"
    atClock env 65220 (appendIf env.ledgerOf inst (against 2 True (proposal "p5" buy))) >>= \ case
      Conflict why h _ -> do
        h `shouldBe` 4
        why `shouldBe` "the version of `dinner status record` moved from 1 to 3"
      other -> expectationFailure ("expected Conflict, got " <> show other)
    map (.seqNo) <$> rowsOf env inst >>= (`shouldBe` [1 .. 4])
    -- read again, decide against the true head, and the strict buy goes through
    r <- atClock env 65230 (appendIf env.ledgerOf inst (against 4 True (proposal "p6" buy))) >>= appended
    commitsDinner r `shouldBe` True

  it "versions the cell, not the log: an append that leaves the record alone is no conflict, unless the whole head is versioned" do
    env <- newEnv
    let perCell = MkInstance deps.dinner "per cell"
        wholeHead = MkInstance ((deps.dinner) {versionedCells = []}) "whole head"
    forM_ [perCell, wholeHead] \ inst ->
      history env inst [(65100, proposal "w2" check), (65110, proposal "w3" buyUnanswered)]
    r <- atClock env 65120 (appendIf env.ledgerOf perCell (against 2 True (proposal "w4" buy))) >>= appended
    commitsDinner r `shouldBe` True
    atClock env 65120 (appendIf env.ledgerOf wholeHead (against 2 True (proposal "w4" buy))) >>= \ case
      Conflict why 3 _ -> why `shouldBe` "the head moved from 2 to 3"
      other -> expectationFailure ("expected Conflict at head 3, got " <> show other)

----------------------------------------------------------------------------
-- The position query (§3.3)
----------------------------------------------------------------------------

positionSpec :: Deps -> Spec
positionSpec deps = describe "the position query" do
  it "answers what may be done now (§3.3), stamped with its head" do
    env <- newEnv
    let inst = MkInstance deps.dinner "position"
    _ <- history env inst [(65100, proposal "q2" check)]
    pos <- positionNow env inst
    pos.headSeq `shouldBe` 2
    pos.nextDeadline `shouldBe` Just 75600
    pos.terminal `shouldBe` False
    [ () | o <- discharging pos.enabled, TickPast 75600 _ <- [o.ocCandidate.cdKind] ] `shouldBe` [()]

----------------------------------------------------------------------------
-- Time: ticks from the marking's next deadline (WPO1)
----------------------------------------------------------------------------

timeSpec :: Deps -> Spec
timeSpec deps = describe "ticks (WPO1)" do
  it "a deadline that expires with no act yields a tick row, and the replay shows Expired" do
    env <- newEnv
    let inst = MkInstance deps.dinner "tick"
        l = env.ledgerOf
    _ <- history env inst [(65100, proposal "t2" check)]
    -- nothing is due while the clock is short of the deadline, or on it
    atClock env 75600 (appendDueTicks l inst) >>= \ r -> either (const []) (map (.seqNo)) r `shouldBe` []
    ticked <- atClock env 75700 (appendDueTicks l inst)
    case ticked of
      Right [t] -> (t.seqNo, t.at, t.verdict) `shouldBe` (3, 75601, VDischarging)
      other -> expectationFailure ("one tick, got " <> show other)
    rows <- rowsOf env inst
    rep <- replay l.evalConfig l.timeBound deps.dinner rows Nothing
    case rep of
      Right r -> any (\ s -> case s.dsOutcome of Expired _ _ -> True; _ -> False) r.headSteps `shouldBe` True
      Left f -> expectationFailure (show f)
    -- the instance is FULFILLED, so no deadline is left and nothing more is due
    atClock env 75800 (appendDueTicks l inst) >>= \ r -> either (const [-1]) (map (.seqNo)) r `shouldBe` []

  -- found with an instance of a contract that reads the norm log (2026-12-27): the replay behind
  -- the ledger cannot answer a read, so it passed over an act the contract took and would not see
  -- a deadline pass; the ledger now refuses such a contract by name, at every route
  it "refuses a contract that reads the norm log, by name, and still takes the same contract without the read" do
    let source guard = Text.unlines
          [ "DECLARE Party IS ONE OF Customer, Provider"
          , "DECLARE Act IS ONE OF deliver, terminate"
          , "GIVETH A DEONTIC Party Act"
          , "`no ending` MEANS"
          , "  (PARTY Customer MAY terminate PROVIDED " <> guard <> " WITHIN 100) RAND (PARTY Provider MUST deliver WITHIN 3)"
          ]
        dep guard = deps.dinner {deploymentSource = source guard, deploymentImports = []}
        events = [(OpeningEvent "`no ending`", 0), (ActEvent "Provider" "deliver", 1)]
    case liftEvents (dep "EVER FAILED (PARTY Provider MUST deliver)") events of
      Left (Malformed why) -> do
        why `shouldSatisfy` Text.isInfixOf "reads the norm log"
        why `shouldSatisfy` Text.isInfixOf "instance ledger"
      other -> expectationFailure ("a refusal by name, got " <> either show (show . length) other)
    case liftEvents (dep "TRUE") events of
      Right [_] -> pure ()
      other -> expectationFailure ("the same contract without a read is taken, got " <> either show (show . length) other)

  -- an IMPORT below a § heading is let through when a deployment is restored, and a read must not
  -- be let through with it: the ledger asks for the blocking errors itself, and the read is checked
  -- after them (the merge of the two checks, 2026-12-27)
  it "refuses a contract that reads the norm log for the read, even when its source also has an IMPORT below a § heading" do
    let source guard = Text.unlines
          [ "DECLARE Party IS ONE OF Customer, Provider"
          , "DECLARE Act IS ONE OF deliver, terminate"
          , "GIVETH A DEONTIC Party Act"
          , "`no ending` MEANS"
          , "  (PARTY Customer MAY terminate PROVIDED " <> guard <> " WITHIN 100) RAND (PARTY Provider MUST deliver WITHIN 3)"
          ]
        dep guard = deps.dinner {deploymentSource = belowHeading "Dinner" (source guard), deploymentImports = []}
        events = [(OpeningEvent "`no ending`", 0), (ActEvent "Provider" "deliver", 1)]
    case liftEvents (dep "EVER FAILED (PARTY Provider MUST deliver)") events of
      Left (Malformed why) -> do
        why `shouldSatisfy` Text.isInfixOf "reads the norm log"
        why `shouldNotSatisfy` Text.isInfixOf "import/under-heading"
      other -> expectationFailure ("a refusal for the read, got " <> either show (show . length) other)
    -- without the read the same source is taken, as #1453 has it
    case liftEvents (dep "TRUE") events of
      Right [_] -> pure ()
      other -> expectationFailure ("the same source without a read is taken, got " <> either show (show . length) other)

  it "a tick row lifts to the WAITUNTIL that the what-if builds for a tick (D-O3)" do
    eventLine TickEvent 75601 `shouldBe` Right "(WAITUNTIL 75601)"
    case liftEvents deps.dinner [(OpeningEvent "`the arrangement`", 64800), (ActEvent "World" check, 65100), (TickEvent, 75601)] of
      Right [_, lifted] -> sameTick lifted (hypotheticalExpr (Tick 75601)) `shouldBe` True
      other -> expectationFailure ("two events, got " <> either show (show . length) other)

  it "appends a due tick before the act proposed after it; the act on a FULFILLED instance is passed over" do
    env <- newEnv
    let inst = MkInstance deps.dinner "late act"
    _ <- history env inst [(65100, proposal "t2" check)]
    r <- atClock env 75700 (appendIf env.ledgerOf inst (proposal "t4" done)) >>= appended
    map (\ t -> (t.seqNo, t.at, t.verdict)) r.ticks `shouldBe` [(3, 75601, VDischarging)]
    (r.row.seqNo, r.row.at, r.row.verdict) `shouldBe` (4, 75700, VPassedOver "no obligation in force took it")

  it "lists the due tick on a refusal that follows it, with the head past the tick: an instance at head 2 past its deadline, given an act that is not the contract's" do
    env <- newEnv
    let inst = MkInstance deps.dinner "late refusal"
    _ <- history env inst [(65100, proposal "t2" check)]
    atClock env 75700 (appendIf env.ledgerOf inst (proposal "t4" "`Alice eats dinner`")) >>= \ case
      Refused _ h ts -> do
        h `shouldBe` 3
        map (\ t -> (t.seqNo, t.at, t.verdict)) ts `shouldBe` [(3, 75601, VDischarging)]
      other -> expectationFailure ("expected Refused at head 3, listing the tick, got " <> show other)
    -- the refusal left the tick written, as a row
    map (.seqNo) <$> rowsOf env inst >>= (`shouldBe` [1, 2, 3])

  it "lists the due tick on a strict conflict that the tick itself causes, when the whole head is versioned" do
    env <- newEnv
    let inst = MkInstance ((deps.dinner) {versionedCells = []}) "late strict"
    _ <- history env inst [(65100, proposal "t2" check)]
    atClock env 75700 (appendIf env.ledgerOf inst (against 2 True (proposal "t4" done))) >>= \ case
      Conflict why h ts -> do
        (why, h) `shouldBe` ("the head moved from 2 to 3", 3)
        map (.seqNo) ts `shouldBe` [3]
      other -> expectationFailure ("expected Conflict at head 3, listing the tick, got " <> show other)

  it "lists the ticks of an attempt that lost the race to append the act: by the retry they are rows, no longer due, and only the call remembers them" do
    env <- newEnv
    lost <- newIORef False
    let inst = MkInstance deps.dinner "lost race"
        real = env.ledgerOf.store
        -- the first append of an act loses, as if another appender had won
        flaky = MkLedgerStore
          { readRows = real.readRows
          , appendRow = \ k n r -> case r.event of
              ActEvent {} -> do
                already <- readIORef lost
                writeIORef lost True
                if already then real.appendRow k n r else pure (Left (n - 1))
              _ -> real.appendRow k n r
          }
    _ <- history env inst [(65100, proposal "t2" check)]
    r <- atClock env 75700 (appendIf ((env.ledgerOf) {store = flaky}) inst (proposal "t4" done)) >>= appended
    r.row.seqNo `shouldBe` 4
    map (.seqNo) r.ticks `shouldBe` [3]
    map (.seqNo) <$> rowsOf env inst >>= (`shouldBe` [1, 2, 3, 4])

  it "offers no tick on a fresh instance, whose deadline's anchor no act has forced yet (measured); the late act reveals the expiry itself" do
    env <- newEnv
    let inst = MkInstance deps.dinner "fresh"
    _ <- history env inst []
    atClock env 75700 (appendDueTicks env.ledgerOf inst) >>= \ r -> either (const [-1]) (map (.seqNo)) r `shouldBe` []
    r <- atClock env 75700 (appendIf env.ledgerOf inst (proposal "f2" check)) >>= appended
    (r.row.seqNo, r.row.at, r.row.verdict) `shouldBe` (2, 75700, VDischarging)
    any (\ s -> case s.dsOutcome of Expired _ _ -> True; _ -> False) r.steps `shouldBe` True

  where
    sameTick a b = case (a, b) of
      (App _ f [Lit _ (NumericLit _ x)], App _ g [Lit _ (NumericLit _ y)]) ->
        getUnique f == TypeCheck.waitUntilUnique && getUnique g == TypeCheck.waitUntilUnique && x == y
      _ -> False

----------------------------------------------------------------------------
-- An IMPORT below a § heading
----------------------------------------------------------------------------

-- | The source with a heading, and below it an IMPORT of a module that does
-- not exist, put after its first lines (up to the first blank line): the rest
-- of the file is below the heading.
belowHeading :: Text.Text -> Text.Text -> Text.Text
belowHeading heading src = case Text.breakOn "\n\n" src of
  (top, rest) -> top <> "\n\n§ " <> heading <> "\n\nIMPORT `no such module`" <> rest

-- | A deployment stored before @import/under-heading@ existed may hold an
-- IMPORT below a heading, which was never read, and jl4-service lets it
-- through at a restart. The ledger runs that deployment's source, and the
-- source it recorded when an instance was made, and must not be stopped by
-- the error a new check gives. Everything after the heading below is under it,
-- the rule file's own rules included.
underHeadingSpec :: Deps -> Spec
underHeadingSpec deps = describe "a deployment whose source has an IMPORT below a § heading" do
  let faulty = deps.dinner {deploymentSource = belowHeading "Dinner" deps.dinner.deploymentSource}
      -- the module that the contract imports is the one with the fault
      faultyImport = deps.dinner {deploymentImports = [("properties", belowHeading "Properties" deps.properties)]}
      refusedBy d = case checkWithImports (vfsFromList d.deploymentImports) d.deploymentSource of
        Right r -> (r.tcdSuccess, [ e | e <- r.tcdErrors, TypeCheck.isImportUnderHeading e.kind ])
        Left _ -> (False, [])
  it "is still refused by the check that the playground and l4 check use: that is not what the ledger changes" do
    let (ok, errs) = refusedBy faulty
    ok `shouldBe` False
    length errs `shouldBe` 1

  it "is offered its acts, the same as the deployment without the IMPORT" do
    offersFor faulty `shouldSatisfy` isRight
    offersFor faulty `shouldBe` offersFor deps.dinner

  it "is offered its acts when the module it imports is the one with the IMPORT below a heading" do
    -- the importing module is not told its import has an error: 'tcdSuccess'
    -- reads the module's own errors alone
    let (importOk, importErrs) = refusedBy deps.dinner {deploymentSource = belowHeading "Properties" deps.properties, deploymentImports = []}
    (importOk, length importErrs) `shouldBe` (False, 1)
    offersFor faultyImport `shouldSatisfy` isRight
    offersFor faultyImport `shouldBe` offersFor deps.dinner

  it "replays: an instance is created, takes acts, and reaches the same position, rows and verdicts as one of the deployment without it" do
    let script =
          [ (65100, proposal "u2" check)
          , (65130, proposal "u3" buy)
          , (65160, proposal "u4" bobBuys) ]
        run dep = do
          env <- newEnv
          let inst = MkInstance dep "under-heading"
          rs <- history env inst script
          rows <- rowsOf env inst
          pos <- positionNow env inst
          pure (map (.wrote) rs, map (.commits) rs, map (.verdict) rows, pos.headSeq, pos.terminal)
    plain <- run deps.dinner
    run faulty `shouldReturn` plain
    run faultyImport `shouldReturn` plain

----------------------------------------------------------------------------
-- A contract with a part that counts by the calendar
----------------------------------------------------------------------------

-- | Contracts with a period in them, and contracts without one, in one file
-- and in a file that it imports (legalese/l4-ide#1639).
calendarDeployment :: Deployment
calendarDeployment = MkDeployment
  { deploymentId = "calendar"
  , deploymentVersion = "calendar-v1"
  , deploymentSource = Text.unlines
      [ "IMPORT periods"
      , "IMPORT terms"
      , "GIVETH A DEONTIC Person Act"
      , "monthly MEANS PARTY Alice MUST pay WITHIN 2 months"
      , "GIVETH A DEONTIC Person Act"
      , "`in seconds` MEANS PARTY Alice MUST pay WITHIN 1000"
      , "GIVETH A DEONTIC Person Act"
      , "later MEANS PARTY Alice MUST pay WITHIN 1000 HENCE PARTY Bank MUST lend WITHIN 2 months"
      , "GIVETH A DEONTIC Person Act"
      , "`through a rule` MEANS PARTY Alice MUST pay WITHIN 1000 HENCE `the second part`"
      , "GIVETH A DEONTIC Person Act"
      , "`the second part` MEANS PARTY Bank MUST lend WITHIN 1000 HENCE monthly"
      , "GIVETH A DEONTIC Person Act"
      , "`through an import` MEANS PARTY Alice MUST pay WITHIN 1000 HENCE `the loan`"
      , "`the time allowed` MEANS 3 weeks"
      , "GIVETH A DEONTIC Person Act"
      , "`by a name` MEANS PARTY Alice MUST pay WITHIN `the time allowed`"
      , "GIVEN p IS A PERIOD"
      , "GIVETH A DEONTIC Person Act"
      , "`by an input` MEANS PARTY Alice MUST pay WITHIN p"
      , "GIVETH A DEONTIC Person Act"
      , "`by a WHERE` MEANS PARTY Alice MUST pay WITHIN allowed"
      , "  WHERE allowed MEANS 3 weeks"
      , "GIVETH A DEONTIC Person Act"
      , "`opens after` MEANS PARTY Alice MUST pay AFTER 1 month WITHIN 5"
      , "GIVETH A DEONTIC Person Act"
      , "`a term` MEANS"
      , "  EXPIRES AFTER 2 months"
      , "    PARTY Alice MUST pay WITHIN 1000"
      , "GIVETH A DEONTIC Person Act"
      , "`a power to end` MEANS"
      , "  UNTIL PARTY Bank DOES lend WITHIN 2 months"
      , "    PARTY Alice MUST pay WITHIN 1000"
      , "DECLARE Terms HAS"
      , "  sum IS A NUMBER"
      , "  `the duty` IS A DEONTIC Person Act MEANS PARTY Alice MUST pay WITHIN 2 months"
      , "`the terms` MEANS Terms WITH sum IS 1"
      , "GIVETH A DEONTIC Person Act"
      , "`never taken` MEANS PARTY Alice MUST pay WITHIN 1000 HENCE (IF 1 EQUALS 2 THEN monthly ELSE FULFILLED)"
      ]
  , deploymentImports = [("terms", Text.unlines
      [ "IMPORT periods"
      , "DECLARE Person IS ONE OF Alice, Bank"
      , "DECLARE Act IS ONE OF pay, lend"
      , ""
      , "GIVETH A DEONTIC Person Act"
      , "`the loan` MEANS PARTY Bank MUST lend WITHIN 2 months"
      ])]
  , versionedCells = []
  }

-- | The clock of these tests is the service's: whole seconds since 1970.
secondsNow :: Rational
secondsNow = 1798817832

-- | The reason an instance of the contract is refused, or 'Nothing' when it
-- is made.
refusalOf :: HasCallStack => Deployment -> Text.Text -> IO (Maybe Text.Text)
refusalOf dep contract = do
  env <- newEnv
  let inst = MkInstance dep "i"
  r <- atClock env secondsNow (createInstance env.ledgerOf inst contract)
  rows <- rowsOf env inst
  case r of
    Appended {} -> Nothing <$ (length rows `shouldBe` 1)
    Refused why _ _ -> Just why <$ (length rows `shouldBe` 0)
    other -> fail ("neither made nor refused: " <> show other)

-- | An instance whose opening an earlier build wrote, before it refused such a
-- contract.
madeBefore :: Env -> Text.Text -> Text.Text -> IO Instance
madeBefore env name contract = do
  let inst = MkInstance calendarDeployment name
  r <- env.ledgerOf.store.appendRow (instanceKey inst) 1 MkRow
    { seqNo = 1, event = OpeningEvent contract, at = secondsNow, txTime = secondsNow, verdict = VAdvancing
    , decidedAgainst = Nothing, idempotencyKey = Nothing, ruleVersion = "calendar-v1" }
  inst <$ (r `shouldBe` Right ())

calendarSpec :: Spec
calendarSpec = describe "a contract with a part that counts by the calendar (legalese/l4-ide#1639)" do
  let says ps = maybe False (\ why -> all (`Text.isInfixOf` why) ps)
      act p a key = MkProposed
        { party = p, action = a, claimedAt = Nothing, decidedAgainst = Nothing, idempotencyKey = key, strict = False }
  it "is refused when the instance is made, and the refusal names the rule, the line and the period" do
    why <- refusalOf calendarDeployment "monthly"
    why `shouldSatisfy` says ["`monthly` (line 4) says WITHIN 2 months, a period", "counts seconds from a number", "Write the time in seconds"]
  it "is made when it has no such part, though others in its file do" do
    refusalOf calendarDeployment "`in seconds`" `shouldReturn` Nothing
  it "is refused when the period stands in a later part, in a rule that it reaches through another, or in an imported file" do
    refusalOf calendarDeployment "later" >>= (`shouldSatisfy` says ["`later` (line 8) says WITHIN 2 months"])
    refusalOf calendarDeployment "`through a rule`" >>= (`shouldSatisfy` says ["`monthly` (line 4) says WITHIN 2 months"])
    refusalOf calendarDeployment "`through an import`" >>= (`shouldSatisfy` says ["`the loan` (in the imported file terms, line 6) says WITHIN 2 months"])
  it "is refused when the period is a name, an input, a WHERE or a part of what the instance asks for" do
    refusalOf calendarDeployment "`by a name`" >>= (`shouldSatisfy` says ["`by a name`", "WITHIN `the time allowed`"])
    refusalOf calendarDeployment "`by an input` (2 months)" >>= (`shouldSatisfy` says ["`by an input`", "WITHIN p"])
    refusalOf calendarDeployment "`by a WHERE`" >>= (`shouldSatisfy` says ["`by a WHERE`", "WITHIN allowed"])
    refusalOf calendarDeployment "(PARTY Alice MUST pay WITHIN 2 months)" >>= (`shouldSatisfy` says ["The contract that was asked for says WITHIN 2 months, a period"])
  it "is refused for AFTER, EXPIRES AFTER and the time that a power to end the contract has" do
    refusalOf calendarDeployment "`opens after`" >>= (`shouldSatisfy` says ["`opens after`", "AFTER 1 month,"])
    refusalOf calendarDeployment "`a term`" >>= (`shouldSatisfy` says ["`a term`", "EXPIRES AFTER 2 months"])
    refusalOf calendarDeployment "`a power to end`" >>= (`shouldSatisfy` says ["`a power to end`", "WITHIN 2 months"])
  it "is refused when the contract is a computed field of a record" do
    refusalOf calendarDeployment "(`the terms`'s `the duty`)" >>= (`shouldSatisfy` says ["`the duty`", "WITHIN 2 months"])
  -- a limit, and not an aim: nothing is run to find the period
  it "is refused also when the part with the period can never be reached" do
    refusalOf calendarDeployment "`never taken`" >>= (`shouldSatisfy` says ["`monthly` (line 4) says WITHIN 2 months"])
  it "says how many more such parts there are" do
    refusalOf calendarDeployment "(monthly RAND later)" >>= (`shouldSatisfy` says ["One more place in the contract counts by the calendar or reads the day."])

  it "answers as it did for an instance that an earlier build made: the position is worked out, and an event is unknown, with the evaluator's reason" do
    env <- newEnv
    inst <- madeBefore env "old" "monthly"
    pos <- atClock env (secondsNow + 10) (positionNow env inst)
    (pos.headSeq, pos.terminal) `shouldBe` (1, False)
    atClock env (secondsNow + 10) (appendIf env.ledgerOf inst (act "Alice" "pay" "k1")) >>= \ case
      Unknown why _ -> why `shouldSatisfy` Text.isInfixOf "WITHIN takes a calendar period here"
      other -> expectationFailure ("expected Unknown, got " <> show other)
    length <$> rowsOf env inst `shouldReturn` 1
  it "still takes the events before the part with the period, for an instance that an earlier build made" do
    env <- newEnv
    inst <- madeBefore env "old-later" "later"
    _ <- atClock env (secondsNow + 10) (appendIf env.ledgerOf inst (act "Alice" "pay" "k1")) >>= appended
    pos <- atClock env (secondsNow + 20) (positionNow env inst)
    (pos.headSeq, pos.terminal) `shouldBe` (2, False)
    atClock env (secondsNow + 20) (appendIf env.ledgerOf inst (act "Bank" "lend" "k2")) >>= \ case
      Unknown why _ -> why `shouldSatisfy` Text.isInfixOf "WITHIN takes a calendar period here"
      other -> expectationFailure ("expected Unknown, got " <> show other)

-- | Contracts with a limit that names a day, and contracts whose limits are all
-- numbers.
namedDayDeployment :: Deployment
namedDayDeployment = MkDeployment
  { deploymentId = "named-day"
  , deploymentVersion = "named-day-v1"
  , deploymentSource = Text.unlines
      [ "IMPORT periods"
      , "DECLARE Person IS ONE OF Alice, Bank"
      , "DECLARE Act IS ONE OF pay, lend"
      , "GIVETH A DEONTIC Person Act"
      , "`due before` MEANS PARTY Alice MUST pay BEFORE (YMD 2090 6 1)"
      , "GIVETH A DEONTIC Person Act"
      , "`open after` MEANS PARTY Alice MAY pay AFTER (YMD 2090 6 1)"
      , "GIVETH A DEONTIC Person Act"
      , "`days of a day` MEANS PARTY Alice MUST pay WITHIN 30 OF (YMD 2090 6 1)"
      , "GIVETH A DEONTIC Person Act"
      , "`open days of a day` MEANS PARTY Alice MUST pay AFTER 30 OF (YMD 2090 6 1) WITHIN 1000"
      , "GIVETH A DEONTIC Person Act"
      , "`until a day` MEANS"
      , "  EXPIRES ON (YMD 2090 6 1)"
      , "    PARTY Alice MUST pay WITHIN 1000"
      , "`the day` MEANS YMD 2090 6 1"
      , "GIVETH A DEONTIC Person Act"
      , "`later, by a name` MEANS PARTY Alice MUST pay WITHIN 1000 HENCE PARTY Bank MUST lend WITHIN 30 OF `the day`"
      , "GIVETH A DEONTIC Person Act"
      , "`banned before` MEANS PARTY Alice SHANT lend BEFORE (YMD 2090 6 1)"
      , "GIVEN d IS A DATE"
      , "GIVETH A DEONTIC Person Act"
      , "`by an input` MEANS PARTY Alice MUST pay BEFORE d"
      , "GIVETH A DEONTIC Person Act"
      , "`as a number` MEANS PARTY Alice SHANT lend WITHIN 30 OF (DATE_SERIAL (YMD 2090 6 1))"
      , "GIVETH A DEONTIC Person Act"
      , "`as the right second` MEANS PARTY Alice SHANT lend WITHIN 0 OF ((DATE_SERIAL `the day` MINUS DATE_SERIAL (YMD 1970 1 1)) TIMES 86400)"
      , "`chosen by a day` MEANS IF (DATE_SERIAL `the day`) AT LEAST (DATE_SERIAL (YMD 2024 1 1)) THEN 1000 ELSE 2000"
      , "GIVETH A DEONTIC Person Act"
      , "`a number chosen by a day` MEANS PARTY Alice MUST pay WITHIN `chosen by a day`"
      , "GIVETH A DEONTIC Person Act"
      , "`all of them` MEANS"
      , "  EVERY p IN (LIST Alice, Bank)"
      , "    MUST pay"
      , "    WITHIN 1000"
      , "    ONCE ALL HAVE WITHIN 30 OF (YMD 2090 6 1)"
      , "    HENCE FULFILLED"
      , "    LEST PARTY Bank MUST lend WITHIN 1000"
      , "GIVETH A DEONTIC Person Act"
      , "`numbers only` MEANS"
      , "  PARTY Alice MUST pay AFTER 10 WITHIN 1000"
      , "  HENCE PARTY Bank MUST lend WITHIN 30 OF THE JOIN"
      , "GIVETH A DEONTIC Person Act"
      , "`until a number` MEANS"
      , "  EXPIRES ON 2000000000"
      , "    PARTY Alice MUST pay WITHIN 1000"
      ]
  , deploymentImports = []
  , versionedCells = []
  }

-- | A contract that reads the day on which it is worked out (legalese/l4-ide#1707).
readsTheDayDeployment :: Deployment
readsTheDayDeployment = MkDeployment
  { deploymentId = "reads-the-day"
  , deploymentVersion = "reads-the-day-v1"
  , deploymentSource = Text.unlines
      [ "IMPORT periods"
      , "TIMEZONE IS \"Asia/Singapore\""
      , "DECLARE Person IS ONE OF Alice, Bank"
      , "DECLARE Act IS ONE OF"
      , "  tell"
      , "  lend"
      , "  pay HAS `paid on` IS A DATE"
      , "GIVETH A DEONTIC Person Act"
      , "secret MEANS PARTY Alice SHANT tell PROVIDED TODAY AT MOST (YMD 2027 6 1) WITHIN 100000"
      , "`still open` MEANS NOW EQUALS NOW"
      , "GIVETH A DEONTIC Person Act"
      , "`later, by a name` MEANS PARTY Alice MUST tell WITHIN 1000 HENCE PARTY Bank MUST lend PROVIDED `still open` WITHIN 1000"
      , "GIVETH A DEONTIC Person Act"
      , "`by the hour` MEANS IF CURRENTTIME EQUALS CURRENTTIME THEN PARTY Alice MUST tell WITHIN 1000 ELSE FULFILLED"
      , "GIVETH A DEONTIC Person Act"
      , "`the act says its day` MEANS PARTY Alice MUST pay `paid on` PROVIDED `paid on` AT MOST (YMD 2027 6 1) WITHIN 100000"
      , "GIVEN made IS A DATE"
      , "GIVETH A DEONTIC Person Act"
      , "`the day is given` MEANS PARTY Alice MUST pay `paid on` PROVIDED `paid on` AT LEAST made WITHIN 100000"
      , "GIVETH A DEONTIC Person Act"
      , "`by the day of the rules` MEANS PARTY Alice MUST tell PROVIDED `RULES EFFECTIVE DATE` AT MOST (YMD 2027 6 1) WITHIN 100000"
      , "GIVETH A DEONTIC Person Act"
      , "`with a day set for the rules` MEANS `EVAL UNDER RULES EFFECTIVE AT` (YMD 2023 6 1) `by the day of the rules`"
      , "GIVETH A BOOLEAN"
      , "`a rule beside it` MEANS TODAY AT MOST (YMD 2027 6 1)"
      ]
  , deploymentImports = []
  , versionedCells = []
  }

readsTheDaySpec :: Spec
readsTheDaySpec = describe "a contract that reads the day on which it is worked out (legalese/l4-ide#1707)" do
  let refuses contract ps = refusalOf readsTheDayDeployment contract
        >>= (`shouldSatisfy` maybe False (\ why -> all (`Text.isInfixOf` why) ps))
  it "is refused when the instance is made, for TODAY, NOW and CURRENTTIME, and the refusal names the rule and the line" do
    refuses "secret" ["`secret` (line 9) says TODAY, which is the day or the hour on which the contract is worked out, and not that of an act.", "what has already happened would change with the day", "Let the act say its day"]
    refuses "`later, by a name`" ["`still open` (line 10) says NOW,"]
    refuses "`by the hour`" ["`by the hour` (line 14) says CURRENTTIME,", "One more place in the contract"]
  it "is refused for RULES EFFECTIVE DATE too, which is today where no date is set, and a date set around the contract does not help" do
    refuses "`by the day of the rules`" ["`by the day of the rules`", "RULES EFFECTIVE DATE"]
    refuses "`with a day set for the rules`" ["RULES EFFECTIVE DATE"]
  it "takes no act that reads the day, and keeps nothing of it; the same act with the day written is kept" do
    env <- newEnv
    let inst = MkInstance readsTheDayDeployment "i"
        pays what k = appendIf env.ledgerOf inst MkProposed
          { party = "Alice", action = what, claimedAt = Nothing, decidedAgainst = Nothing, idempotencyKey = k, strict = False }
    _ <- atClock env secondsNow (createInstance env.ledgerOf inst "`the act says its day`") >>= appended
    atClock env (secondsNow + 1) (pays "pay TODAY" "k1") >>= \ case
      Refused why _ _ -> why `shouldSatisfy` Text.isInfixOf "The act says TODAY"
      other -> expectationFailure (show other)
    length <$> rowsOf env inst `shouldReturn` 1
    r <- atClock env (secondsNow + 2) (pays "pay (YMD 2027 5 1)" "k2") >>= appended
    r.row.verdict `shouldBe` VDischarging
  it "is made when the act says its day, when the day is an input, and when only another rule of the file reads the day" do
    refusalOf readsTheDayDeployment "`the act says its day`" `shouldReturn` Nothing
    refusalOf readsTheDayDeployment "`the day is given` (YMD 2027 1 2)" `shouldReturn` Nothing
  it "is refused when the contract that is asked for reads the day itself" do
    refuses "`the day is given` TODAY" ["The contract that was asked for says TODAY,"]

-- | The evaluator reads a date on this clock as its day number, which a clock of
-- seconds passed long ago, so a duty due before a day in 2090 was in breach at its
-- first event.
namedDaySpec :: Spec
namedDaySpec = describe "a contract with a limit that names a day" do
  let refuses contract ps = refusalOf namedDayDeployment contract
        >>= (`shouldSatisfy` maybe False (\ why -> all (`Text.isInfixOf` why) ps))
  it "is refused when the instance is made, for BEFORE, AFTER, OF and EXPIRES ON, and the refusal names the rule, the line and the limit" do
    refuses "`due before`" ["`due before` (line 5) says BEFORE (YMD 2090 6 1), which names a day.", "L4 does not say yet which day a second is on", "Write the day as its seconds since the start of 1970, such as WITHIN 0 OF 3799958400 for"]
    refuses "`open after`" ["`open after` (line 7) says AFTER (YMD 2090 6 1), which names a day."]
    refuses "`days of a day`" ["`days of a day` (line 9) says WITHIN 30 OF (YMD 2090 6 1), which names a day."]
    refuses "`open days of a day`" ["`open days of a day` (line 11) says AFTER 30 OF (YMD 2090 6 1), which names a day."]
    refuses "`until a day`" ["`until a day` (line 14) says EXPIRES ON (YMD 2090 6 1), which names a day."]
  -- the worst of them: the ban was over at once, and the act that broke it was no breach
  it "is refused for a ban until a day" do
    refuses "`banned before`" ["`banned before`", "BEFORE (YMD 2090 6 1)"]
  it "is refused when the day is an input, or stands in the line that joins a group" do
    refuses "`by an input` (YMD 2090 6 1)" ["`by an input`", "BEFORE d, which names a day"]
    refuses "`all of them`" ["`all of them`", "WITHIN 30 OF (YMD 2090 6 1)"]
  it "is refused when the day is a name, in a later part" do
    refuses "`later, by a name`" ["says WITHIN 30 OF `the day`, which names a day."]
  it "is made when its limits are numbers, or are counted from an instant of its own" do
    refusalOf namedDayDeployment "`numbers only`" `shouldReturn` Nothing
    refusalOf namedDayDeployment "`until a number`" `shouldReturn` Nothing
  it "is made when a date only decides which number of seconds its limit is, or the right second is worked out from it" do
    refusalOf namedDayDeployment "`a number chosen by a day`" `shouldReturn` Nothing
    refusalOf namedDayDeployment "`as the right second`" `shouldReturn` Nothing
  -- a limit of the check, which the page states: a day's number is a number
  it "is made, and wrong, when the day was turned into its number first" do
    refusalOf namedDayDeployment "`as a number`" `shouldReturn` Nothing
  it "answers as it did for an instance that an earlier build made" do
    env <- newEnv
    let inst = MkInstance namedDayDeployment "old"
    made <- env.ledgerOf.store.appendRow (instanceKey inst) 1 MkRow
      { seqNo = 1, event = OpeningEvent "`due before`", at = secondsNow, txTime = secondsNow, verdict = VAdvancing
      , decidedAgainst = Nothing, idempotencyKey = Nothing, ruleVersion = "named-day-v1" }
    made `shouldBe` Right ()
    pos <- atClock env (secondsNow + 10) (positionNow env inst)
    (pos.headSeq, pos.terminal) `shouldBe` (1, False)
    r <- atClock env (secondsNow + 10) (appendIf env.ledgerOf inst MkProposed
      { party = "Alice", action = "pay", claimedAt = Nothing, decidedAgainst = Nothing, idempotencyKey = "k1", strict = False }) >>= appended
    r.row.verdict `shouldBe` VBreaching (Just "Alice")
