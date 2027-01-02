-- | What a kept contract keeps of an event when no duty took it
-- (legalese/l4-ide#1700). A contract of two sides is run with each side written
-- first, and what is kept must be the same.
module KeptEventSpec (spec) where

import Control.Monad (forM, forM_)
import Data.IORef (newIORef, readIORef, writeIORef)
import qualified Data.Text as Text
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

import L4.EvaluateLazy (resolveEvalConfig)
import L4.Ledger.Append
import L4.Ledger.Replay (Deployment (..))
import L4.Ledger.Row
import L4.Ledger.Store
import L4.Lts.List (renderReport)
import L4.TracePolicy (apiDefaultPolicy)

spec :: Spec
spec = describe "what is kept of an event that no duty took (#1700)" do
  describe "the reason is that of the duty that came closest" do
    it "names the sender's own duty and not the other side's" $
      kept people (ann "1000000") (bobPays "PROVIDED amount >= 100")
        [(10, "Bob", "pay 50")] [condition]
    it "says that it is not the sender's to do when no duty of theirs is open" $
      kept people (ann "1000000") (bobPays "PROVIDED amount >= 100")
        [(10, "Carol", "buy")] [notTheirs]
    it "names the duty for the same act before one for another act" $
      kept people "PARTY Bob MUST buy WITHIN 1000000" (bobPays "PROVIDED amount >= 100")
        [(10, "Bob", "pay 50"), (20, "Bob", "leave")] [condition, notAwaited]
    it "names a condition that is false before a window that is not open yet" $
      -- who waited for the window would miss what can be paid now
      kept people (bobPays "AFTER 500") "PARTY Bob MUST pay amount PROVIDED amount >= 100 WITHIN 30"
        [(10, "Bob", "pay 50")] [condition]
    it "names a duty before a ban, whose window or condition is nothing to wait for or to meet" do
      kept people "PARTY Bob SHANT pay amount AFTER 500 WITHIN 1000000" (bobPays "PROVIDED amount >= 100")
        [(10, "Bob", "pay 50")] [condition]
      kept people "PARTY Bob SHANT pay amount PROVIDED amount > 1000 WITHIN 1000000" "PARTY Bob MUST buy WITHIN 1000000"
        [(10, "Bob", "pay 50")] [notAwaited]
      kept people "PARTY Bob SHANT leave WITHIN 1000000" (ann "1000000")
        [(10, "Bob", "buy"), (20, "Carol", "buy")] [notAwaited, notTheirs]
    it "names the window that opens first" $
      kept people (bobPays "AFTER 700") (bobPays "AFTER 500")
        [(10, "Bob", "pay 50")] [tooEarly 500]
    it "counts a line that ends the contract at anybody's act as everybody's, for that act" do
      let ends which = "UNTIL ANY PARTY DOES leave " <> which <> "\n          PARTY Ann MUST buy WITHIN 1000000"
      kept people (ends "AFTER 30") (bobPays "")
        [(10, "Carol", "leave"), (11, "Bob", "leave"), (12, "Carol", "buy"), (13, "Bob", "buy")] [tooEarly 30, tooEarly 30, notTheirs, notAwaited]
      kept people (ends "PROVIDED FALSE") (bobPays "")
        [(10, "Carol", "leave"), (11, "Bob", "leave")] [condition, condition]
    it "takes the reason of the lines with which a lasting duty keeps its time only when the sender has nothing else" do
      let lasting = ["IMPORT lasting"] <> people <> insured
      kept lasting "insured" (bobPays "")
        [(10, "Carol", "leave"), (20, "Bob", "leave"), (30, "Ann", "leave")] [notTheirs, notAwaited, condition]
      kept lasting "insured" "PARTY Ann MUST pay amount AFTER 500 WITHIN 1000000"
        [(10, "Ann", "pay 50"), (20, "Ann", "leave")] [tooEarly 500, notAwaited]
    it "takes each member of a group as a party of its own" $
      forM_ ["Tenant \"Ann\"", "Tenant \"Bob\""] \ member ->
        runs cast "EVERY t IN `the cast` MUST pay amount PROVIDED amount >= 100 WITHIN 1000000"
          [(10, member, "pay 50"), (20, "Landlord \"Cy\"", "pay 50"), (30, member, "pay 100"), (40, member, "pay 50")]
          >>= (`shouldBe` [condition, notTheirs, VAdvancing, notTheirs]) . map snd
  where
    condition = VPassedOver "the act matched, and its PROVIDED came out false"
    notAwaited = VPassedOver "not the act awaited"
    notTheirs = VPassedOver "not this party's to do"
    tooEarly t = VPassedOver ("the act came before its window opened, at " <> Text.pack (show (t :: Int)))
    ann limit = "PARTY Ann MUST buy WITHIN " <> limit
    bobPays which = "PARTY Bob MUST pay amount " <> which <> " WITHIN 1000000"
    orders (a, b) = [(brackets a, brackets b), (brackets b, brackets a)]
    brackets t = "(" <> t <> ")"
    -- the rows of the two sides joined with RAND, each side first once; no
    -- deadline of theirs has a row of its own
    kept declared a b events verdicts = forM_ (orders (a, b)) \ (one, other) -> do
      rows <- runs declared (one <> "\n  RAND " <> other) events
      (one, rows) `shouldBe` (one, map ([],) verdicts)

-- | Each event's row, with the rows that were written for deadlines before it.
runs :: [Text.Text] -> Text.Text -> [(Rational, Text.Text, Text.Text)] -> IO [([RowVerdict], RowVerdict)]
runs declared contract events = fst <$> keep declared contract events

keep :: [Text.Text] -> Text.Text -> [(Rational, Text.Text, Text.Text)] -> IO ([([RowVerdict], RowVerdict)], Text.Text)
keep declared contract events = do
  st <- newMemoryStore
  now <- newIORef 0
  cfg <- resolveEvalConfig (Just (UTCTime (fromGregorian 2026 10 25) (secondsToDiffTime 0))) apiDefaultPolicy
  let l = MkLedger {store = st, clock = readIORef now, evalConfig = cfg, timeBound = 120000000, retryCap = 8}
      source = Text.unlines (declared <> ["GIVETH A DEONTIC Person Act", "`the contract` MEANS", "       " <> contract])
      inst = MkInstance MkDeployment
        { deploymentId = "kept", deploymentVersion = "1", deploymentSource = source, deploymentImports = [], versionedCells = [] } "i"
      appended = \ case
        r@Appended {} -> pure r
        other -> fail ("expected a row, got " <> show other <> "\n" <> Text.unpack source)
  _ <- createInstance l inst "`the contract`" >>= appended
  rows <- forM (zip [1 :: Int ..] events) \ (k, (t, who, what)) -> do
    writeIORef now t
    r <- appendIf l inst MkProposed
      { party = who, action = what, claimedAt = Nothing, decidedAgainst = Nothing, idempotencyKey = Text.pack (show k), strict = False } >>= appended
    pure (map (.verdict) r.ticks, r.row.verdict)
  position <- positionOf l inst >>= either (fail . ("no position: " <>) . show) pure
  pure (rows, renderReport False position.report)

people, cast, acts, insured :: [Text.Text]
people = ["DECLARE Person IS ONE OF Ann, Bob, Carol"] <> acts
cast =
  [ "DECLARE Person IS ONE OF"
  , "    Tenant HAS name IS A STRING"
  , "    Landlord HAS name IS A STRING" ]
  <> acts
  <> ["`the cast` MEANS LIST (Tenant \"Ann\"), (Tenant \"Bob\")"]
acts =
  [ "DECLARE Act IS ONE OF"
  , "    buy"
  , "    leave"
  , "    sign"
  , "    pay HAS amount IS A NUMBER" ]
insured =
  [ "GIVEN a IS AN Act"
  , "GIVETH A `Change`"
  , "`cover` a MEANS"
  , "  CONSIDER a"
  , "  WHEN sign THEN `in order until changed`"
  , "  WHEN buy THEN `out of order`"
  , "  OTHERWISE `no change`"
  , "GIVETH A DEONTIC Person Act"
  , "insured MEANS"
  , "  `lasting duty` WITH"
  , "    `liable, whoever acts`     IS Ann"
  , "    `what each act changes`    IS `cover`"
  , "    `watched from`             IS 0"
  , "    `at first it is`           IS `in order until changed`"
  , "    `must be in order from`    IS 0"
  , "    `must be in order through` IS 100000"
  , "    `if it is out of order`    IS `one failure ends the duty`"
  , "    `the consequence`          IS BREACH BY Ann BECAUSE \"not insured\"" ]
