{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | NORM-LOG-SPEC (P1): the norm log writer.
--
-- Each test runs one @#TRACE@ with the writer on and pins the EXACT sequence
-- of norm entries the machine wrote into the directive's norm ledger,
-- projected onto what a reader uses: the fate, the modal, the bearer, the two
-- instants (N3) and the parent link (N8). The shapes:
--
--   1. a performance routed to HENCE, with its parent link;
--   2. a failure routed to a LEST obligation, whose instants are the missed
--      deadline and the revealing event's stamp;
--   3. a plain LEST BREACH on one party's MUST, which is read as no LEST
--      (smucclaw/l4-ide#1141): the failure alone, to the breach;
--   3b. a bare BREACH that a LEST reaches through an IF: the failure, then
--      the breach, with the failed party as the breach's bearer (N7 rule 2);
--   4. one named BREACH shared by two LESTs: one entry per reach (N7 rule 1);
--   5. a prohibition violated, one violated whose LEST reaches a BREACH
--      through an IF, and one kept;
--   6. a permission exercised, and one lapsed;
--   7. a party the machine never forced: the entry carries it as written;
--   8. the parent link through chained LESTs, a compound in a LEST, and an
--      EVERY barrier and fork (N8), and a fork whose plain LEST BREACH is
--      read as no LEST;
--   9. a bare BREACH on a HENCE path, after a lapsed MAY, under a barrier, and
--      a BREACH BY (N7 rule 2);
--  10. an obligation armed after its own deadline: effective floors at the
--      arming (N3's amendment).
--
-- plus the properties the spec's rulings require of every entry: effective
-- is never after observed (N3), each norm is armed exactly once, @RECALL@
-- cannot see a fate (N5), and the writer changes no answer (N6).
module NormLogSpec (spec) where

import qualified Data.Text as Text
import Base (Uri (..), toNormalizedUri)

import L4.API.VirtualFS (VFS, vfsFromList, checkWithImports)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Import.Resolution (ResolvedImport (..), TypeCheckWithDepsResult (..))
import L4.Evaluate.Ledger (LedgerEvent' (..), LedgerStore' (..), Provenance (..))
import L4.Evaluate.NormLog
import L4.Evaluate.NormLog.Read
  ( BearerPattern (..), BranchPattern (..), NormPattern (..), NormState (..), NormView (..), Refusal (..)
  , anyNorm, isCured, readNorms )
import L4.EvaluateLazy
  ( EvalConfig (..)
  , EvalDirectiveResult (..)
  , NormLogMutant (..)
  , evalDirectiveCode
  , execEvalModuleWithEnv
  , prettyEvalDirectiveResult
  , resolveEvalConfig
  )
import L4.Parser (execProgramParser)
import L4.Print (prettyLayout)
import L4.Syntax (DeonticModal (..), RawName (..), ReadWord (..), moduleReadsNormLog, readWordFits, readWordText, readWordsFor)
import L4.TypeCheck.Types (AnchorRefusal (..), CheckResult (..), CheckErrorWithContext (..), CheckError (..), CheckWarning (..), ReadRefusal (..), Severity (..), severity)
import L4.TracePolicy (apiDefaultPolicy)

import qualified Data.Text.IO as TextIO
import Control.Exception (evaluate)
import Control.DeepSeq (rnf)
import Control.Monad (forM, when)
import Data.Foldable (for_, toList)
import Data.Int (Int32)
import Data.List (findIndex, isSuffixOf, nub, sort)
import Data.Maybe (isJust)
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import System.Directory (listDirectory)
import System.Environment (lookupEnv)
import System.Mem (getAllocationCounter)
import System.FilePath (dropExtension, (</>))
import Test.Hspec

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

-- | Typecheck a one-module source and run its directives, the writer on or
-- off.
run :: Bool -> Text.Text -> IO [EvalDirectiveResult]
run writerOn = runWith (\ cfg -> cfg {normLog = writerOn})

runWith :: (EvalConfig -> EvalConfig) -> Text.Text -> IO [EvalDirectiveResult]
runWith = runIn (vfsFromList [])

runIn :: VFS -> (EvalConfig -> EvalConfig) -> Text.Text -> IO [EvalDirectiveResult]
runIn vfs tweak src = do
  cfg0 <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  let cfg = tweak cfg0
  case checkWithImports vfs src of
    Left errs -> do
      expectationFailure ("typecheck failed: " <> show errs)
      pure []
    Right r -> do
      -- what @l4 run@ does: each import is evaluated first, and its
      -- environment is what the module's own definitions see. With an empty
      -- environment an imported definition is never evaluated, which is how
      -- the extra corpus once passed without running the writer over a
      -- single imported rule (review of P1, M1)
      importEnv <- mconcat <$> forM r.tcdResolvedImports \ ri ->
        fst <$> execEvalModuleWithEnv cfg ri.riTypeChecked.entityInfo mempty ri.riTypeChecked.program
      (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo importEnv r.tcdModule
      pure results

-- | The norm entries of the n-th directive, oldest first.
fatesOf :: Int -> [EvalDirectiveResult] -> [NormEntry]
fatesOf n rs = case drop n rs of
  (r : _) -> [ e | Fate e <- toList r.ledger.normLedger ]
  []      -> []

-- | What a test pins about one entry.
data Row = Row
  { fate      :: Fate
  , modal     :: Maybe DeonticModal
  , bearer    :: Maybe Text.Text
  , effective :: Maybe Rational
  , observed  :: Maybe Rational
  , origin    :: Maybe (OriginBranch, Int)  -- ^ how it was armed, and the parent's activation
  }
  deriving stock (Eq, Show)

row :: NormEntry -> Row
row e = Row
  { fate = e.neFate
  , modal = e.neModal
  , bearer = case e.neBearer of
      KnownBearer t   -> Just (keyPrefix t)
      WrittenBearer t -> Just (keyPrefix t)
      NobodyBearer    -> Just "(nobody)"
      UnknownBearer   -> Just "(unknown)"
  , effective = e.neEffective
  , observed = e.neObserved
  , origin = (\ o -> (o.noBranch, o.noParent.nrActivation)) <$> e.neOrigin
  }

-- | A fate of a norm instance in its own right: not its arming, not a join,
-- not a declared breach.
isNormFate :: Fate -> Bool
isNormFate = \case
  FatePerformed -> True
  FateFailed _  -> True
  FateViolated  -> True
  FateKept      -> True
  FateExercised -> True
  FateLapsed    -> True
  FateDropped   -> True
  _             -> False

uniqueOf :: Eq a => [a] -> [a]
uniqueOf = foldr (\ x acc -> if x `elem` acc then acc else x : acc) []

isJoinFate :: Fate -> Bool
isJoinFate = \case
  FateJoinedFulfilled _ -> True
  FateJoinedBreached _  -> True
  FateJoinReleased -> True
  FateJoinExpired  -> True
  FateJoinFailed   -> True
  FateJoinStalled  -> True
  _                -> False

-- | The norm a fate is about, and the norm that armed it.
ownRef :: NormEntry -> Maybe NormRef
ownRef = (.neNorm)

parentOf :: NormEntry -> Maybe NormRef
parentOf e = (.noParent) <$> e.neOrigin

keyPrefix' :: NormBearer -> Text.Text
keyPrefix' = \case
  KnownBearer t   -> keyPrefix t
  WrittenBearer t -> keyPrefix t
  NobodyBearer    -> "(nobody)"
  UnknownBearer   -> "(unknown)"

-- | A constructor party's key prints unforced fields as heap addresses; keep
-- the text up to it.
-- | The result as it would print with the writer off: its norm ledger is the
-- one part of the output the writer is allowed to add. It is taken out of the
-- shown ledger as well, which is the one that prints.
withoutNormLog :: EvalDirectiveResult -> EvalDirectiveResult
withoutNormLog (MkEvalDirectiveResult a b c l d e s f) =
  MkEvalDirectiveResult a b c (l {normLedger = mempty}) d e (fmap (\ st -> st {normLedger = mempty}) s) f

keyPrefix :: Text.Text -> Text.Text
keyPrefix = Text.takeWhile (/= '&')

prologue :: [Text.Text]
prologue =
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF"
  , "  deliver"
  , "  pay HAS amount IS A NUMBER"
  , ""
  ]

-- 1. a performance routed to HENCE
henceSrc :: Text.Text
henceSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 10"
  , "  HENCE PARTY Bob MUST pay 50 WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 2"
  , "  PARTY Bob DOES pay 50 AT 4"
  ]

-- 2. a failure routed to a LEST obligation
lestSrc :: Text.Text
lestSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 3"
  , "  LEST PARTY Alice MUST pay 100 WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES pay 100 AT 5"
  ]

-- 3. a LEST that is a plain BREACH, which on one party's MUST is read as no
-- LEST (smucclaw/l4-ide#1141)
lestBreachSrc :: Text.Text
lestBreachSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 3"
  , "  LEST BREACH"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Bob DOES deliver AT 5"
  ]

-- 3b. a bare BREACH that the LEST reaches through an IF: still a LEST, so
-- N7 rule 2's bearer is taken from the failed obligation
lestIfBreachSrc :: Text.Text
lestIfBreachSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 3"
  , "  LEST IF TRUE THEN BREACH ELSE FULFILLED"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Bob DOES deliver AT 5"
  ]

-- 4. one named BREACH shared by two LESTs, each side missing its deadline
sharedBreachSrc :: Text.Text
sharedBreachSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "b MEANS BREACH"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  (PARTY Alice MUST deliver WITHIN 3 LEST b)"
  , "  RAND"
  , "  (PARTY Bob MUST pay 50 WITHIN 3 LEST b)"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 5"
  ]

-- 5a. a prohibition violated
violatedSrc :: Text.Text
violatedSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice SHANT deliver WITHIN 5"
  , "  LEST BREACH"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 2"
  ]

-- 5a'. a prohibition violated whose LEST reaches a bare BREACH through an IF:
-- still a LEST, so a breached entry follows the violation
violatedIfSrc :: Text.Text
violatedIfSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice SHANT deliver WITHIN 5"
  , "  LEST IF TRUE THEN BREACH ELSE FULFILLED"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 2"
  ]

-- 5b. a prohibition kept: its window closes with no forbidden act
keptSrc :: Text.Text
keptSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice SHANT deliver WITHIN 5"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Bob DOES pay 50 AT 7"
  ]

-- 6a. a permission exercised
exercisedSrc :: Text.Text
exercisedSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MAY deliver WITHIN 3"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 2"
  ]

-- 6b. a permission that lapses
lapsedSrc :: Text.Text
lapsedSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MAY deliver WITHIN 3"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Bob DOES pay 50 AT 5"
  ]

-- 7. a computed party that misses with no LEST: the machine never forces it
computedPartySrc :: Text.Text
computedPartySrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`deliver by day 5` MEANS"
  , "    PARTY theLandlord MUST Deliver theLandlord WITHIN 5"
  , ""
  , "#TRACE `deliver by day 5` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 8"
  , ""
  , "#TRACE `deliver by day 5` AT 0 WITH"
  ]

-- 8a. chained LESTs: the third norm is armed by the second's failure, the
-- second by the first's
chainSrc :: Text.Text
chainSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 3"
  , "  LEST (PARTY Alice MUST pay 100 WITHIN 5"
  , "        LEST PARTY Alice MUST pay 200 WITHIN 5)"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES pay 200 AT 10"
  ]

-- 8b. a compound inside a LEST: both operands are armed by the failure
compoundLestSrc :: Text.Text
compoundLestSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 3"
  , "  LEST ((PARTY Alice MUST pay 1 WITHIN 5) RAND (PARTY Bob MUST pay 2 WITHIN 5))"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES pay 1 AT 4"
  ]

-- 8c. an EVERY barrier; a barrier whose second member never signs
barrierSrc :: Text.Text
barrierSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`the tenancy` MEANS"
  , "    EVERY Tenant t IN tenants"
  , "        MUST   Sign (EXACTLY t)"
  , "        WITHIN 14"
  , "        ONCE   ALL HAVE"
  , "        HENCE  (PARTY theLandlord MUST Deliver (EXACTLY theLandlord) WITHIN 5)"
  , "        LEST   BREACH"
  , ""
  , "#TRACE `the tenancy` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 1"
  , "  PARTY bob   DOES Sign bob   AT 3"
  , "  PARTY theLandlord DOES Deliver theLandlord AT 6"
  , ""
  , "#TRACE `the tenancy` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 1"
  , "  PARTY theLandlord DOES Deliver theLandlord AT 20"
  ]

-- 8d'. an EVERY fork whose LEST is a plain BREACH: each member's obligation is
-- one party's, so it is read as no LEST (smucclaw/l4-ide#1141), and the member
-- who never signs fails to the breach
forkPlainSrc :: Text.Text
forkPlainSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`signatures` MEANS"
  , "    EVERY Tenant t IN tenants"
  , "        MUST   Sign (EXACTLY t)"
  , "        WITHIN 7"
  , "        UPON   EACH"
  , "        HENCE  FULFILLED"
  , "        LEST   BREACH"
  , ""
  , "#TRACE `signatures` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 1"
  , "  PARTY theLandlord DOES Deliver theLandlord AT 20"
  ]

-- 8d. an EVERY fork: each member's HENCE runs on its own
forkSrc :: Text.Text
forkSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`receipts` MEANS"
  , "    EVERY Tenant t IN tenants"
  , "        MUST   Sign (EXACTLY t)"
  , "        WITHIN 7"
  , "        UPON   EACH"
  , "        HENCE  (PARTY theLandlord MUST Deliver (EXACTLY t) WITHIN 5)"
  , "        LEST   BREACH BY t"
  , ""
  , "#TRACE `receipts` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 1"
  , "  PARTY theLandlord DOES Deliver alice AT 2"
  , "  PARTY bob   DOES Sign bob   AT 3"
  , "  PARTY theLandlord DOES Deliver bob AT 4"
  ]

-- 9a. a bare BREACH on a HENCE path
henceBreachSrc :: Text.Text
henceBreachSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MAY deliver WITHIN 3"
  , "  HENCE BREACH"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 2"
  ]

-- 9b. a bare BREACH after a lapsed MAY: a lapse is no failure
lapsedBreachSrc :: Text.Text
lapsedBreachSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MAY deliver WITHIN 3"
  , "  LEST BREACH"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Bob DOES pay 50 AT 5"
  ]

-- 9c. BREACH BY keeps whom the drafter named, whoever failed
breachBySrc :: Text.Text
breachBySrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 3"
  , "  LEST BREACH BY Bob"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Bob DOES pay 50 AT 5"
  ]

-- 10. an obligation armed after its own deadline (breach-clocks.l4 §4)
lateArmingSrc :: Text.Text
lateArmingSrc = Text.unlines
  [ "IMPORT prelude"
  , "DECLARE Actor IS ONE OF P, Q, R"
  , "DECLARE Action IS ONE OF x, y, z, w"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`late arming` MEANS"
  , "    PARTY P MUST x WITHIN 10"
  , "    HENCE (PARTY R MUST z WITHIN 3 OF THE ARMING)"
  , ""
  , "#TRACE `late arming` AT 0 WITH"
  , "  PARTY P DOES x AT 4"
  , "  (WAITUNTIL 5)"
  ]

-- 11. a ledger listing whose party key names a heap address (an unforced
-- field of a record party): the writer must not move the addresses, which it
-- did when its parent-link carrier took one from the supply (found by running
-- jl4-test with the writer on, on ok/every/run-lifecycle-values.l4)
recordSrc :: Text.Text
recordSrc = Text.unlines
  [ "IMPORT prelude"
  , "DECLARE Actor IS ONE OF"
  , "    Landlord HAS name IS A STRING"
  , "    Tenant   HAS name IS A STRING"
  , ""
  , "DECLARE Action IS ONE OF"
  , "    Sign    HAS signer IS AN Actor"
  , "    Refund  HAS who    IS AN Actor"
  , ""
  , "theLandlord MEANS Landlord OF \"Ms Ng\""
  , "alice       MEANS Tenant OF \"Alice\""
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`record the receipt` MEANS"
  , "    PARTY alice MUST Sign alice WITHIN 10"
  , "    HENCE RECORD `receipt` IS THE JOIN"
  , "    HENCE (PARTY theLandlord MUST Refund theLandlord WITHIN 30 OF (fromMaybe 0 (RECALL `receipt`)))"
  , ""
  , "#TRACE `record the receipt` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 4"
  , "  PARTY theLandlord DOES Refund theLandlord AT 35"
  ]

-- 8e. an EVERY armed by a HENCE (N8: a member's parent, and a barrier join's
-- parent, is whatever armed the EVERY)
everyAfterHenceForkSrc, everyAfterHenceBarrierSrc :: Text.Text
everyAfterHenceForkSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`handover, then receipts` MEANS"
  , "    PARTY theLandlord MUST Deliver theLandlord WITHIN 5"
  , "    HENCE (EVERY Tenant t IN tenants"
  , "              MUST   Sign (EXACTLY t)"
  , "              WITHIN 7"
  , "              UPON   EACH"
  , "              LEST   BREACH BY t)"
  , ""
  , "#TRACE `handover, then receipts` AT 0 WITH"
  , "  PARTY theLandlord DOES Deliver theLandlord AT 1"
  , "  PARTY alice DOES Sign alice AT 2"
  , "  PARTY bob   DOES Sign bob   AT 3"
  ]
everyAfterHenceBarrierSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`handover, then tenancy` MEANS"
  , "    PARTY theLandlord MUST Deliver theLandlord WITHIN 5"
  , "    HENCE (EVERY Tenant t IN tenants"
  , "              MUST   Sign (EXACTLY t)"
  , "              WITHIN 14"
  , "              ONCE   ALL HAVE"
  , "              LEST   BREACH)"
  , ""
  , "#TRACE `handover, then tenancy` AT 0 WITH"
  , "  PARTY theLandlord DOES Deliver theLandlord AT 1"
  , "  PARTY alice DOES Sign alice AT 2"
  , "  PARTY bob   DOES Sign bob   AT 3"
  ]

-- 12. a party that cannot be evaluated, which the run never needs: a trace
-- with no events never compares it, and the residual obligation prints the
-- party as written. (With an event past the deadline the BREACH result prints
-- the party, which evaluates it whatever the writer does: a first version of
-- this fixture had that event and was no test of anything.) A writer that evaluated the party at arming (the MutantForce
-- of the observer test) would fail this run with a division by zero; the
-- real writer only peeks, so the run is unchanged. This is the fixture that
-- shows the observer test is sensitive to a writer that forces a thunk.
unforcedPartySrc :: Text.Text
unforcedPartySrc = Text.unlines $ everyPrologue <>
  [ "`a party nobody should evaluate` MEANS"
  , "    IF (1 DIVIDED BY 0) EQUALS 0 THEN alice ELSE bob"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`deliver by day 5` MEANS"
  , "    PARTY `a party nobody should evaluate` MUST Deliver theLandlord WITHIN 5"
  , ""
  , "#TRACE `deliver by day 5` AT 0 WITH"
  ]

-- The EVERY shapes share a cast of two tenants.
everyPrologue :: [Text.Text]
everyPrologue =
  [ "IMPORT prelude"
  , "DECLARE Actor IS ONE OF"
  , "    Landlord HAS name IS A STRING"
  , "    Tenant   HAS name IS A STRING"
  , ""
  , "DECLARE Action IS ONE OF"
  , "    Sign    HAS signer IS AN Actor"
  , "    Deliver HAS who    IS AN Actor"
  , ""
  , "theLandlord MEANS Landlord OF \"Ms Ng\""
  , "alice       MEANS Tenant OF \"Alice\""
  , "bob         MEANS Tenant OF \"Bob\""
  , "tenants     MEANS LIST alice, bob"
  , ""
  ]

-- | A prologue with four parties, for the fixtures of the review of P1.
prologue4 :: [Text.Text]
prologue4 =
  [ "DECLARE Person IS ONE OF Alice, Bob, Carol, Dan"
  , "DECLARE Action IS ONE OF"
  , "  deliver"
  , "  pay HAS amount IS A NUMBER"
  , ""
  ]

-- review of P1, W4: a declared BREACH is reached while the clock of a norm
-- armed before it is still unforced; the norm's Armed entry must still come first
breachFirstSrc :: Text.Text
breachFirstSrc = Text.unlines $ prologue4 <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  (PARTY Alice MUST deliver WITHIN 3) RAND (BREACH BY Carol)"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 1"
  ]

-- review of P1, W2: a LEST reached on an event long after the deadline; the
-- continuation's norm is armed at the missed deadline and SEEN on that event
lateRevealSrc :: Text.Text
lateRevealSrc = Text.unlines $ prologue4 <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 3"
  , "  HENCE PARTY Bob MUST pay 50 WITHIN 10"
  , "  LEST PARTY Alice MUST pay 100 WITHIN 10"
  , "       LEST BREACH"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Bob DOES deliver AT 100"
  ]

-- review of P1, W3: compounds whose operands both miss, revealed by one event
randJoinSrc, rorJoinSrc, lestJoinSrc, nestedJoinSrc :: Text.Text
randJoinSrc = Text.unlines $ prologue4 <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  (PARTY Alice MUST deliver WITHIN 3) RAND (PARTY Bob MUST pay 1 WITHIN 5)"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Dan DOES deliver AT 10"
  ]
rorJoinSrc = Text.unlines $ prologue4 <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  (PARTY Alice MUST deliver WITHIN 3) ROR (PARTY Bob MUST pay 1 WITHIN 5)"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Dan DOES deliver AT 10"
  ]
lestJoinSrc = Text.unlines $ prologue4 <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Carol MUST deliver WITHIN 3"
  , "  LEST ((PARTY Alice MUST pay 1 WITHIN 5) RAND (PARTY Bob MUST pay 2 WITHIN 5))"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Dan DOES deliver AT 20"
  ]
nestedJoinSrc = Text.unlines $ prologue4 <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  ((PARTY Alice MUST deliver WITHIN 3) RAND (PARTY Bob MUST pay 1 WITHIN 4))"
  , "  RAND ((PARTY Alice MUST pay 2 WITHIN 5) RAND (PARTY Bob MUST deliver WITHIN 6))"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Dan DOES deliver AT 20"
  ]

-- review of P1, W3(e): an EVERY barrier met after its ONCE ... WITHIN deadline
barrierExpiredSrc :: Text.Text
barrierExpiredSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "c MEANS"
  , "    PARTY theLandlord MUST Deliver theLandlord WITHIN 1"
  , "    HENCE (EVERY Tenant t IN tenants"
  , "              MUST   Sign (EXACTLY t)"
  , "              WITHIN 14"
  , "              ONCE   ALL HAVE WITHIN 5"
  , "              HENCE  (PARTY theLandlord MUST Deliver theLandlord WITHIN 5)"
  , "              LEST   BREACH)"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY theLandlord DOES Deliver theLandlord AT 0"
  , "  PARTY alice DOES Sign alice AT 1"
  , "  PARTY bob DOES Sign bob AT 8"
  ]

-- review of P1, M1 and W1: a rule in an imported module, whose residual is
-- shared between directives
importLibSrc, importUserSrc, importLocalSrc :: Text.Text
importLibSrc = Text.unlines $ prologue4 <> importLibBody
importUserSrc = Text.unlines ("IMPORT wlib" : "" : importUserDirectives)
-- the same two files as one: what each directive reads, written in the file
-- itself (smucclaw/l4-ide#1116)
importLocalSrc = Text.unlines $ prologue4 <> importLibBody <> [""] <> importUserDirectives

importLibBody, importUserDirectives :: [Text.Text]
importLibBody =
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 3"
  , "  HENCE PARTY Bob MUST pay 50 WITHIN 10 LEST BREACH"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "other MEANS"
  , "  PARTY Carol MUST deliver WITHIN 3"
  , "  LEST PARTY Dan MUST deliver WITHIN 30"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "r MEANS EVALTRACE c 0 (LIST EVENT Alice deliver 1)"
  ]
importUserDirectives =
  [ "#EVAL r"
  , "#EVAL EVALTRACE r 1 (LIST EVENT Bob (pay 50) 2)"
  , "#EVAL LIST (EVALTRACE other 0 (LIST EVENT Carol deliver 5)), (EVALTRACE r 1 (LIST EVENT Bob (pay 50) 2))"
  ]

-- review of P1, re-verification (np10): a residual that a hand-off armed is
-- armed again, in another trace. The hand-off's stamp belongs to the trace it
-- came from: in this one there is no event at 5, or at 1.
retraceSrc :: Text.Text
retraceSrc = Text.unlines $ prologue4 <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 3"
  , "  LEST PARTY Bob MUST pay 2 WITHIN 10"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "r MEANS EVALTRACE c 0 (LIST EVENT Carol deliver 5)"
  , ""
  , "#EVAL EVALTRACE r 9 (LIST EVENT Bob (pay 2) 12)"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "h MEANS"
  , "  PARTY Alice MUST deliver WITHIN 3"
  , "  HENCE PARTY Bob MUST pay 2 WITHIN 10"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "rh MEANS EVALTRACE h 0 (LIST EVENT Alice deliver 1)"
  , ""
  , "#EVAL EVALTRACE rh 9 (LIST EVENT Bob (pay 2) 12)"
  ]

-- the same residual, defined in an imported module and re-traced twice, and a
-- user whose only directive names it
retraceLibSrc, retraceUserSrc, retraceLocalSrc, holeUserSrc :: Text.Text
retraceLibSrc = Text.unlines $ prologue4 <> retraceLibBody
retraceUserSrc = Text.unlines ("IMPORT rtlib" : "" : retraceUserDirectives)
-- the same two files as one (smucclaw/l4-ide#1116)
retraceLocalSrc = Text.unlines $ prologue4 <> retraceLibBody <> [""] <> retraceUserDirectives
holeUserSrc = Text.unlines
  [ "IMPORT rtlib"
  , ""
  , "#EVAL r"
  ]

retraceLibBody, retraceUserDirectives :: [Text.Text]
retraceLibBody =
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 3"
  , "  LEST PARTY Bob MUST pay 2 WITHIN 10"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "r MEANS EVALTRACE c 0 (LIST EVENT Carol deliver 5)"
  ]
retraceUserDirectives =
  [ "#EVAL EVALTRACE r 5 (LIST EVENT Bob (pay 2) 7)"
  , "#EVAL EVALTRACE r 5 (LIST EVENT Bob (pay 2) 7)"
  ]

-- review of P1, L1: a party that prints over more than one line
multilineSrc :: Text.Text
multilineSrc = Text.unlines
  [ "DECLARE Action IS ONE OF"
  , "  deliver"
  , "  pay HAS amount IS A NUMBER"
  , ""
  , "GIVETH DEONTIC STRING Action"
  , "c MEANS"
  , "  PARTY \"Alice\\n\" MUST deliver WITHIN 3"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY \"Alice\\n\" DOES deliver AT 1"
  ]

allSources :: [(String, Text.Text)]
allSources =
  [ ("hence", henceSrc), ("lest", lestSrc), ("lest breach", lestBreachSrc)
  , ("lest if breach", lestIfBreachSrc), ("violated if breach", violatedIfSrc)
  , ("fork, plain lest breach", forkPlainSrc)
  , ("shared breach", sharedBreachSrc), ("violated", violatedSrc), ("kept", keptSrc)
  , ("exercised", exercisedSrc), ("lapsed", lapsedSrc)
  , ("chain", chainSrc), ("compound in a lest", compoundLestSrc)
  , ("barrier", barrierSrc), ("fork", forkSrc), ("hence breach", henceBreachSrc)
  , ("lapsed breach", lapsedBreachSrc), ("breach by", breachBySrc)
  , ("late arming", lateArmingSrc), ("computed party", computedPartySrc)
  , ("record in a hence", recordSrc)
  , ("unforced party", unforcedPartySrc)
  , ("every after hence (fork)", everyAfterHenceForkSrc)
  , ("every after hence (barrier)", everyAfterHenceBarrierSrc)
  , ("breach first", breachFirstSrc), ("late reveal", lateRevealSrc)
  , ("rand join", randJoinSrc), ("ror join", rorJoinSrc)
  , ("join in a lest", lestJoinSrc), ("nested joins", nestedJoinSrc)
  , ("barrier expired", barrierExpiredSrc), ("retrace", retraceSrc) ]

-- | Whether a file of the corpus runs a trace, so that the writer should write
-- a fate there: it has a directive, and a trace is run in it or in a module it
-- imports, however far back. A file whose only directive is @#EVAL r@, with
-- @r@ an @EVALTRACE@ in an imported module, writes fates, and had no control
-- (re-verification of P1). The test is on the text, so it can be wrong in the
-- other direction: a file that imports a module with a trace and never forces
-- it is called a trace here, and its control fails; that is a file to look at.
runsATrace :: [(Text.Text, Text.Text)] -> (Text.Text, Text.Text) -> Bool
runsATrace modules (_, src) =
  any ("#" `Text.isPrefixOf`) (Text.lines src)
    && any (Text.isInfixOf "TRACE") (src : [ t | m <- closure, Just t <- [lookup m modules] ])
  where
    importsIn t = [ Text.strip rest | l <- Text.lines t, Just rest <- [Text.stripPrefix "IMPORT " (Text.strip l)] ]
    closure = go [] (importsIn src)
    go seen [] = seen
    go seen (m : todo)
      | m `elem` seen = go seen todo
      | otherwise = go (m : seen) (todo <> maybe [] importsIn (lookup m modules))

-- | An opt-in extra corpus: when @NORMLOG_EXTRA_DIR@ names a directory, every
-- @.l4@ file in it is run with the writer on and off, and the printed results
-- must agree. The modules in the directory may import each other by file name.
-- This is how a corpus that does not live in this repository (the
-- agent-shopping files in @legalese/solutions@) is held to the same test.
extraCorpus :: Spec
extraCorpus = do
  mdir <- runIO (lookupEnv "NORMLOG_EXTRA_DIR")
  for_ mdir \ dir -> do
    files <- runIO (sort . filter (".l4" `isSuffixOf`) <$> listDirectory dir)
    modules <- runIO (mapM (\ f -> (\ t -> (Text.pack (dropExtension f), t)) <$> TextIO.readFile (dir </> f)) files)
    let vfs = vfsFromList modules
    describe ("the extra corpus " <> dir) do
      for_ modules \ (name, src) ->
        it (Text.unpack name <> ": the writer changes no answer") do
          on <- runIn vfs (\ cfg -> cfg {normLog = True}) src
          off <- runIn vfs (\ cfg -> cfg {normLog = False}) src
          map (prettyEvalDirectiveResult . withoutNormLog) on `shouldBe` map prettyEvalDirectiveResult off
      -- the positive control, one per file that runs a trace: a differential
      -- over a file that writes no fate would pass whatever the writer did,
      -- and a control for the directory as a whole is satisfied by one file
      -- and hides the others (review of P1, M1)
      for_ modules \ (name, src) -> when (runsATrace modules (name, src)) do
        it (Text.unpack name <> ": it runs a trace, so the writer wrote fates there") do
          on <- runIn vfs (\ cfg -> cfg {normLog = True}) src
          length [ () | r <- on, Fate _ <- toList r.ledger.normLedger ] `shouldSatisfy` (> 0)

-- | The bytes this thread allocates evaluating a module's directives with the
-- writer off and on, from one type check, and the number of fates the writer
-- wrote.
evalAllocated :: Text.Text -> IO (Double, Double, Int)
evalAllocated src = do
  cfg0 <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  case checkWithImports (vfsFromList []) src of
    Left errs -> fail ("the module failed to check: " <> show errs)
    Right r -> do
      let measure on = do
            a0 <- getAllocationCounter
            (_, results) <- execEvalModuleWithEnv (cfg0 {normLog = on}) r.tcdEntityInfo mempty r.tcdModule
            n <- evaluate (length (fatesOf 0 results))
            a1 <- getAllocationCounter
            pure (fromIntegral (a0 - a1) :: Double, n)
      -- the first evaluation of a type-checked module computes what its lazy
      -- parts hold once, so it is not the one that is counted
      _ <- measure False
      (off, _) <- measure False
      (on, n) <- measure True
      pure (off, on, n)

-- | An EVERY of @n@ tenants, each owing a payment with a HENCE and a LEST,
-- traced against no events: every member is armed with its clock still a
-- thunk, and logs a Waiting step.
everyEmptySrc :: Int -> Text.Text
everyEmptySrc n = Text.unlines $
  [ "DECLARE Actor IS ONE OF"
  , "    Landlord HAS name IS A STRING"
  , "    Tenant   HAS name IS A STRING"
  , "DECLARE Action IS ONE OF"
  , "    Pay     HAS payer  IS AN Actor"
  , "    Receipt HAS issuer IS AN Actor, to IS AN Actor"
  , ""
  , "ll MEANS Landlord OF \"L\""
  ]
  <> [ "t" <> i <> " MEANS Tenant OF \"T" <> i <> "\"" | k <- [0 .. n - 1], let i = Text.pack (show k) ]
  <> [ "tenants MEANS LIST " <> Text.intercalate ", " [ "t" <> Text.pack (show k) | k <- [0 .. n - 1] ]
     , ""
     , "GIVETH A DEONTIC Actor Action"
     , "receipts MEANS"
     , "    EVERY Tenant t IN tenants"
     , "        MUST   Pay t"
     , "        WITHIN 100000"
     , "        UPON   EACH"
     , "        HENCE  (PARTY ll MUST Receipt ll t WITHIN 5)"
     , "        LEST   BREACH BY t"
     , ""
     , "#TRACE receipts AT 0 WITH"
     ]

-- N18: two operands, to see the operand path each entry carries
operandSrc :: Text.Text -> Text.Text
operandSrc op = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  (PARTY Alice MUST deliver WITHIN 3) " <> op <> " (PARTY Bob MUST deliver WITHIN 3)"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 1"
  , "  PARTY Bob DOES deliver AT 2"
  ]

-- the same with a RECORD or COMMIT after each, for the drafter's entries. An
-- ROR whose alternatives write runs them one after the other, not in step
operandRecordSrc :: Text.Text -> Text.Text -> Text.Text
operandRecordSrc op verb = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "a MEANS"
  , "  PARTY Alice"
  , "  MUST deliver"
  , "  WITHIN 3"
  , "  HENCE " <> verb <> " `k` IS 1"
  , "        FULFILLED"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "b MEANS"
  , "  PARTY Bob"
  , "  MUST deliver"
  , "  WITHIN 3"
  , "  HENCE " <> verb <> " `k` IS 2"
  , "        FULFILLED"
  , ""
  , "#TRACE a " <> op <> " b AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 1"
  , "  PARTY Bob DOES deliver AT 2"
  ]

-- a RAND lost inside a RAND inside an ROR, so a nested compound's own entry
-- is logged from where the machine stands when it sees the loss
operandNestedSrc :: Text.Text
operandNestedSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  (((PARTY Alice MUST deliver WITHIN 1) RAND (PARTY Bob MUST deliver WITHIN 10))"
  , "    RAND (PARTY Bob MUST pay 1 WITHIN 10))"
  , "  ROR (PARTY Alice MUST pay 2 WITHIN 10)"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES pay 3 AT 5"
  ]

-- a declared BREACH reached inside an operand
operandBreachSrc :: Text.Text
operandBreachSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  (PARTY Alice MUST deliver WITHIN 1 LEST BREACH BY Bob) RAND (PARTY Bob MUST deliver WITHIN 10)"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Bob DOES pay 3 AT 5"
  ]

-- the writing ROR with only the right alternative fulfilled: the left one
-- misses first, so the choice settles after the left operand has run
operandRightWinsSrc :: Text.Text
operandRightWinsSrc =
  Text.replace "  PARTY Alice DOES deliver AT 1\n  PARTY Bob DOES deliver AT 2"
    "  PARTY Bob DOES deliver AT 2\n  PARTY Alice DOES pay 1 AT 5"
    (operandRecordSrc "ROR" "RECORD")

-- the writing ROR as an operand of a RAND
operandInsideSrc :: Text.Text
operandInsideSrc =
  Text.replace "#TRACE a ROR b AT 0 WITH" "#TRACE (a ROR b) RAND (PARTY Bob MUST pay 1 WITHIN 10) AT 0 WITH"
    (operandRecordSrc "ROR" "RECORD")

spec :: Spec
spec = describe "the norm log writer (NORM-LOG-SPEC, P1)" do
  extraCorpus
  it "1. a performance: armed, performed; the HENCE norm is armed with its parent" do
    rs <- run True henceSrc
    map row (fatesOf 0 rs) `shouldBe`
      [ Row FateArmed (Just DMust) (Just "Alice") (Just 0) (Just 0) Nothing
      , Row FatePerformed (Just DMust) (Just "Alice") (Just 2) (Just 2) Nothing
      , Row FateArmed (Just DMust) (Just "Bob") (Just 2) (Just 2) (Just (ViaHence, 1))
      , Row FatePerformed (Just DMust) (Just "Bob") (Just 4) (Just 4) (Just (ViaHence, 1))
      ]

  it "2. a failure: effective is the missed deadline, observed is the revealing event; the LEST norm names its parent" do
    rs <- run True lestSrc
    map row (fatesOf 0 rs) `shouldBe`
      [ Row FateArmed (Just DMust) (Just "Alice") (Just 0) (Just 0) Nothing
      , Row (FateFailed FailedToLest) (Just DMust) (Just "Alice") (Just 3) (Just 5) Nothing
      , Row FateArmed (Just DMust) (Just "Alice") (Just 3) (Just 5) (Just (ViaLest, 1))
      , Row FatePerformed (Just DMust) (Just "Alice") (Just 5) (Just 5) (Just (ViaLest, 1))
      ]

  it "3. a plain LEST BREACH on one party's MUST is no LEST (smucclaw/l4-ide#1141): the failure alone, to the breach, naming the party" do
    rs <- run True lestBreachSrc
    map row (fatesOf 0 rs) `shouldBe`
      [ Row FateArmed (Just DMust) (Just "Alice") (Just 0) (Just 0) Nothing
      , Row (FateFailed FailedToBreach) (Just DMust) (Just "Alice") (Just 3) (Just 5) Nothing
      ]

  it "3b. a bare BREACH the LEST reaches through an IF: the failure, then the breach, which takes the failed party (N7 rule 2)" do
    rs <- run True lestIfBreachSrc
    map row (fatesOf 0 rs) `shouldBe`
      [ Row FateArmed (Just DMust) (Just "Alice") (Just 0) (Just 0) Nothing
      , Row (FateFailed FailedToLest) (Just DMust) (Just "Alice") (Just 3) (Just 5) Nothing
      , Row FateBreached Nothing (Just "Alice") (Just 3) (Just 5) (Just (ViaLest, 1))
      ]

  it "4. one BREACH shared by two LESTs is logged once per reach, each with its own failed party (N7 rule 1)" do
    rs <- run True sharedBreachSrc
    let breaches = [ row e | e <- fatesOf 0 rs, e.neFate == FateBreached ]
    length breaches `shouldBe` 2
    map (.bearer) breaches `shouldMatchList` [Just "Alice", Just "Bob"]

  it "5a. a prohibition violated: its plain LEST BREACH is no LEST (smucclaw/l4-ide#1141), so no breached entry follows" do
    rs <- run True violatedSrc
    map ((.fate) . row) (fatesOf 0 rs) `shouldBe` [FateArmed, FateViolated]
    map ((.observed) . row) (fatesOf 0 rs) `shouldBe` [Just 0, Just 2]

  it "5a'. a prohibition violated whose LEST reaches a bare BREACH through an IF: the breached entry follows" do
    rs <- run True violatedIfSrc
    map ((.fate) . row) (fatesOf 0 rs) `shouldBe` [FateArmed, FateViolated, FateBreached]
    map ((.observed) . row) (fatesOf 0 rs) `shouldBe` [Just 0, Just 2, Just 2]

  it "5b. a prohibition kept: effective is the window's end, observed the event that showed it" do
    rs <- run True keptSrc
    map row (fatesOf 0 rs) `shouldBe`
      [ Row FateArmed (Just DMustNot) (Just "Alice") (Just 0) (Just 0) Nothing
      , Row FateKept (Just DMustNot) (Just "Alice") (Just 5) (Just 7) Nothing
      ]

  it "6a. a permission exercised" do
    rs <- run True exercisedSrc
    map ((.fate) . row) (fatesOf 0 rs) `shouldBe` [FateArmed, FateExercised]

  it "6b. a permission lapsed is not a failure" do
    rs <- run True lapsedSrc
    map ((.fate) . row) (fatesOf 0 rs) `shouldBe` [FateArmed, FateLapsed]

  it "7. a party the machine never forced is carried as written, not as nobody and not as unknown" do
    rs <- run True computedPartySrc
    -- the expiry is found from the event's stamp alone and, with no LEST, the
    -- party is never forced: every entry says so, and the clock of an entry
    -- armed on a trace with no events stays unknown
    map (.neBearer) (fatesOf 0 rs) `shouldBe` replicate 2 (WrittenBearer "theLandlord")
    map ((.effective) . row) (fatesOf 0 rs) `shouldBe` [Just 0, Just 5]
    map (.neFate) (fatesOf 0 rs) `shouldBe` [FateArmed, FateFailed FailedToBreach]
    map (.neBearer) (fatesOf 1 rs) `shouldBe` [WrittenBearer "theLandlord"]
    map (\ e -> (e.neEffective, e.neObserved)) (fatesOf 1 rs) `shouldBe` [(Nothing, Nothing)]

  it "8a. chained LESTs: each norm's parent is the norm whose LEST armed it" do
    rs <- run True chainSrc
    let es = fatesOf 0 rs
    map (.neFate) es `shouldBe`
      [ FateArmed, FateFailed FailedToLest, FateArmed, FateFailed FailedToLest, FateArmed, FatePerformed ]
    map parentOf es `shouldBe`
      [Nothing, Nothing, ownRef (es !! 0), ownRef (es !! 0), ownRef (es !! 2), ownRef (es !! 2)]
    map ((.origin) . row) (drop 2 es) `shouldBe`
      [ Just (ViaLest, 1), Just (ViaLest, 1), Just (ViaLest, 1), Just (ViaLest, 1) ]

  it "8b. a compound in a LEST: both operands are armed by the failed norm" do
    rs <- run True compoundLestSrc
    let es = fatesOf 0 rs
        armed = [ e | e <- es, e.neFate == FateArmed ]
    length armed `shouldBe` 3
    map parentOf armed `shouldBe` [Nothing, ownRef (es !! 0), ownRef (es !! 0)]
    map (fmap (.noBranch) . (.neOrigin)) (drop 1 armed) `shouldBe` [Just ViaLest, Just ViaLest]

  it "8c. a barrier: the shared HENCE hangs from the join's entry, which hangs from nothing; members are roots" do
    rs <- run True barrierSrc
    let es = fatesOf 0 rs
        join = [ e | e <- es, e.neFate == FateJoinReleased ]
        landlord = [ e | e <- es, e.neFate == FateArmed, e.neModal == Just DMust, e.neOrigin /= Nothing ]
    length join `shouldBe` 1
    length landlord `shouldBe` 1
    map parentOf landlord `shouldBe` map ownRef join
    map (fmap (.noBranch) . (.neOrigin)) landlord `shouldBe` [Just ViaHence]
    -- the members are roots, and each is armed once
    [ e.neOrigin | e <- es, e.neFate == FateArmed, e.neMember /= Nothing ] `shouldBe` [Nothing, Nothing]
    map (fmap (.nmIndex) . (.neMember)) [ e | e <- es, e.neFate == FatePerformed, e.neMember /= Nothing ]
      `shouldBe` [Just 1, Just 2]

  it "8d'. a fork whose LEST is a plain BREACH: the member who never signs fails to the breach, and no breached entry is written (smucclaw/l4-ide#1141)" do
    rs <- run True forkPlainSrc
    let es = fatesOf 0 rs
    [ e.neFate | e <- es, e.neFate == FateBreached ] `shouldBe` []
    -- one failure, Bob's: the second member of the roll
    [ fmap (.nmIndex) e.neMember | e <- es, e.neFate == FateFailed FailedToBreach ] `shouldBe` [Just 2]
    [ e | e <- es, e.neFate == FateFailed FailedToLest ] `shouldSatisfy` null

  it "8d. a fork: each member's HENCE hangs from that member" do
    rs <- run True forkSrc
    let es = fatesOf 0 rs
        members = [ e | e <- es, e.neFate == FatePerformed, e.neMember /= Nothing ]
        children = [ e | e <- es, e.neFate == FateArmed, e.neOrigin /= Nothing ]
    length members `shouldBe` 2
    length children `shouldBe` 2
    map parentOf children `shouldBe` map ownRef members

  it "8e. an EVERY armed by a HENCE: its members, and a barrier's join, hang from the norm whose HENCE armed it" do
    forkRs <- run True everyAfterHenceForkSrc
    let fes = fatesOf 0 forkRs
        landlord = [ e | e <- fes, e.neFate == FatePerformed, e.neMember == Nothing ]
        members = [ e | e <- fes, e.neFate == FateArmed, e.neMember /= Nothing ]
    length landlord `shouldBe` 1
    length members `shouldBe` 2
    map parentOf members `shouldBe` map ownRef (landlord <> landlord)
    map (fmap (.noBranch) . (.neOrigin)) members `shouldBe` [Just ViaHence, Just ViaHence]
    barrierRs <- run True everyAfterHenceBarrierSrc
    let bes = fatesOf 0 barrierRs
        landlordB = [ e | e <- bes, e.neFate == FatePerformed, e.neMember == Nothing ]
        join = [ e | e <- bes, e.neFate == FateJoinReleased ]
    length join `shouldBe` 1
    map parentOf join `shouldBe` map ownRef landlordB

  it "9a. a bare BREACH on a HENCE path names nobody" do
    rs <- run True henceBreachSrc
    [ e.neBearer | e <- fatesOf 0 rs, e.neFate == FateBreached ] `shouldBe` [NobodyBearer]

  it "9b. a bare BREACH after a lapsed MAY names nobody: a lapse is no failure" do
    rs <- run True lapsedBreachSrc
    [ e.neBearer | e <- fatesOf 0 rs, e.neFate == FateBreached ] `shouldBe` [NobodyBearer]

  it "9c. BREACH BY keeps whom the drafter named, not the party that failed" do
    rs <- run True breachBySrc
    [ keyPrefix' e.neBearer | e <- fatesOf 0 rs, e.neFate == FateBreached ] `shouldBe` ["Bob"]

  it "9d. a bare BREACH under a barrier names nobody and hangs from the join's failure" do
    rs <- run True barrierSrc
    let es = fatesOf 1 rs
        join = [ e | e <- es, e.neFate == FateJoinFailed ]
        breaches = [ e | e <- es, e.neFate == FateBreached ]
    length join `shouldBe` 1
    map (.neBearer) breaches `shouldBe` [NobodyBearer]
    map parentOf breaches `shouldBe` map ownRef join
    -- the member that missed reports its failure to the join
    [ e.neFate | e <- es, e.neMember /= Nothing, e.neFate /= FateArmed, e.neFate /= FatePerformed ]
      `shouldBe` [FateFailed FailedToJoin]

  it "10. an obligation armed after its own deadline fails at its arming, not at the deadline it could not meet" do
    rs <- run True lateArmingSrc
    let es = fatesOf 0 rs
    [ (e.neEffective, e.neObserved) | e <- es, e.neFate == FateFailed FailedToBreach ]
      `shouldBe` [(Just 4, Just 5)]

  describe "the review of P1 (2026-11-23)" do
    let importVfs = vfsFromList [("wlib", importLibSrc)]
        runImports = runIn importVfs (\ cfg -> cfg {normLog = True}) importUserSrc

    it "M1: an imported rule is evaluated, so the writer runs over it" do
      rs <- runImports
      length rs `shouldBe` 3
      length (fatesOf 0 rs) `shouldSatisfy` (> 0)

    it "W1: a residual defined in an imported module is made by each directive that forces it, so its parent link is that directive's own" do
      rs <- runImports
      -- the one LEST hand-off in the third directive is Carol's, and Dan's norm hangs from it
      [ o.noBranch | e <- fatesOf 2 rs, e.neFate == FateArmed, keyPrefix' e.neBearer == "Dan", Just o <- [e.neOrigin] ]
        `shouldBe` [ViaLest]
      -- Bob's norm is armed by Alice's HENCE, in the evaluation of `r` this
      -- directive made: each directive reads an imported rule afresh, as it
      -- reads one written in the file (smucclaw/l4-ide#1116). Before that
      -- the residual was made once, in the first directive, and this one read
      -- a hand-off that was not in its own log, so the link was left out. The
      -- link is now in the log it is read from, and the same as the rule
      -- written in the file gives.
      let bob = [ e | e <- fatesOf 2 rs, keyPrefix' e.neBearer == "Bob" ]
          own = map ownRef (fatesOf 2 rs)
      length bob `shouldSatisfy` (> 0)
      [ (isJust (parentOf e), parentOf e `elem` own) | e <- bob ] `shouldBe` map (const (True, True)) bob
      local <- run True importLocalSrc
      let linksOf es = [ (o.noBranch, o.noParent.nrActivation, o.noParentBearer) | e <- es, keyPrefix' e.neBearer == "Bob", Just o <- [e.neOrigin] ]
      linksOf (fatesOf 2 rs) `shouldBe` linksOf (fatesOf 2 local)

    it "W4: a declared BREACH reached before a norm's clock is forced is written after that norm's Armed entry" do
      rs <- run True breachFirstSrc
      let fates = map (.neFate) (fatesOf 0 rs)
      length (filter (== FateBreached) fates) `shouldBe` 1
      findIndex (== FateArmed) fates `shouldSatisfy` (< findIndex (== FateBreached) fates)

    it "W2: a norm armed by a LEST is armed at the missed deadline and seen on the event that revealed the miss" do
      rs <- run True lateRevealSrc
      [ (e.neFate, e.neEffective, e.neObserved) | e <- fatesOf 0 rs ] `shouldBe`
        [ (FateArmed, Just 0, Just 0)
        , (FateFailed FailedToLest, Just 3, Just 100)
        , (FateArmed, Just 3, Just 100)
        -- the reparation's plain LEST BREACH is no LEST (smucclaw/l4-ide#1141)
        , (FateFailed FailedToBreach, Just 13, Just 100) ]

    -- the Armed entries of Bob's norm in the n-th directive: when it took
    -- effect, when it was seen, and how it was armed
    let bobArmed d rs =
          [ (e.neEffective, e.neObserved, (.noBranch) <$> e.neOrigin)
          | e <- fatesOf d rs, e.neFate == FateArmed, keyPrefix' e.neBearer == "Bob" ]

    it "W2b: a residual armed by a hand-off is armed again at its new clock, and the hand-off's stamp is not carried into the new trace" do
      rs <- run True retraceSrc
      length rs `shouldBe` 2
      for_ [0, 1] \ d -> for_ (fatesOf d rs) \ e -> case (e.neEffective, e.neObserved) of
        (Just a, Just b) -> a `shouldSatisfy` (<= b)
        _                -> pure ()
      -- armed by a LEST at the missed deadline 3, seen at 5; armed again at 9
      bobArmed 0 rs `shouldBe` [(Just 3, Just 5, Just ViaLest), (Just 9, Just 9, Just ViaLest)]
      -- armed by a HENCE at 1; armed again at 9
      bobArmed 1 rs `shouldBe` [(Just 1, Just 1, Just ViaHence), (Just 9, Just 9, Just ViaHence)]

    it "W2c: an imported residual re-traced in two identical directives is armed at the same instants in both" do
      rs <- runIn (vfsFromList [("rtlib", retraceLibSrc)]) (\ cfg -> cfg {normLog = True}) retraceUserSrc
      length rs `shouldBe` 2
      let instants d = [ (a, b) | (a, b, _) <- bobArmed d rs ]
      -- each directive makes the residual, then re-traces it: the first does
      -- not leave its residual to the second (smucclaw/l4-ide#1116, before
      -- which the second only re-traced one made in the first, and its parent
      -- link was another evaluation's (W1))
      instants 0 `shouldBe` [(Just 3, Just 5), (Just 5, Just 5)]
      instants 1 `shouldBe` instants 0
      -- and they are what the rule written in the file gives
      local <- run True retraceLocalSrc
      [ bobArmed d rs | d <- [0, 1] ] `shouldBe` [ bobArmed d local | d <- [0, 1] ]

    it "M1b: the extra corpus's control reaches a file whose only trace is an imported EVALTRACE" do
      let modules = [("rtlib", retraceLibSrc), ("rtuser", holeUserSrc)]
      runsATrace modules ("rtuser", holeUserSrc) `shouldBe` True
      runsATrace modules ("rtlib", retraceLibSrc) `shouldBe` False
      -- and the file does write fates, which is what the control asks of it
      rs <- runIn (vfsFromList modules) (\ cfg -> cfg {normLog = True}) holeUserSrc
      length (fatesOf 0 rs) `shouldSatisfy` (> 0)

    it "W3a: a compound's breach is dated along its operands: RAND at the earlier effective instant, ROR at the later" do
      randRs <- run True randJoinSrc
      rorRs <- run True rorJoinSrc
      [ (e.neFate, e.neEffective, e.neObserved) | e <- fatesOf 0 randRs, isJoinFate e.neFate ]
        `shouldBe` [(FateJoinedBreached JoinAnd, Just 3, Just 10)]
      [ (e.neFate, e.neEffective, e.neObserved) | e <- fatesOf 0 rorRs, isJoinFate e.neFate ]
        `shouldBe` [(FateJoinedBreached JoinOr, Just 5, Just 10)]

    it "W3b: a compound armed by a LEST hangs from the norm whose LEST armed it, as its operands do" do
      rs <- run True lestJoinSrc
      let es = fatesOf 0 rs
          joins = [ e | e <- es, isJoinFate e.neFate ]
          operands = [ e | e <- es, e.neFate == FateArmed, e.neOrigin /= Nothing ]
      length joins `shouldBe` 1
      length operands `shouldBe` 2
      map (.neOrigin) joins `shouldBe` take 1 (map (.neOrigin) operands)
      map (.neOrigin) joins `shouldNotBe` [Nothing]

    it "W3c: two compounds in one trace are two joins, each with a site" do
      rs <- run True nestedJoinSrc
      let joins = [ e | e <- fatesOf 0 rs, isJoinFate e.neFate ]
      length joins `shouldBe` 3
      length (uniqueOf (map (.neNorm) joins)) `shouldBe` 3
      [ e.neNorm >>= (.nrSite) | e <- joins ] `shouldSatisfy` all (/= Nothing)

    it "W3d: a barrier's join names nobody as its bearer" do
      rs <- run True barrierSrc
      [ e.neBearer | d <- [0, 1], e <- fatesOf d rs, e.neFate `elem` [FateJoinReleased, FateJoinFailed] ]
        `shouldBe` [NobodyBearer, NobodyBearer]

    it "W3e: a barrier's failure has the instants of the member failure that caused it; an expiry is at the ONCE deadline and seen at the last completion" do
      rs <- run True barrierSrc
      let es = fatesOf 1 rs
      [ (e.neEffective, e.neObserved) | e <- es, e.neFate == FateJoinFailed ]
        `shouldBe` [ (e.neEffective, e.neObserved) | e <- es, e.neFate == FateFailed FailedToJoin ]
      [ (e.neEffective, e.neObserved) | e <- es, e.neFate == FateJoinFailed ] `shouldBe` [(Just 14, Just 20)]
      expired <- run True barrierExpiredSrc
      [ (e.neEffective, e.neObserved) | e <- fatesOf 0 expired, e.neFate == FateJoinExpired ]
        `shouldBe` [(Just 5, Just 8)]

    -- NORM-LOG-SPEC P2: two things a read of the log needs and P1 did not write

    it "R1: an operand's entry names the compound it is armed inside, and a compound's names the one it sits in (N13)" do
      rs <- run True nestedJoinSrc
      let es = fatesOf 0 rs
          joins = [ e | e <- es, isJoinFate e.neFate ]
          armed = [ e | e <- es, e.neFate == FateArmed ]
          outers = [ e | e <- joins, null e.neEnclosing ]
          inners = [ e | e <- joins, not (null e.neEnclosing) ]
      length outers `shouldBe` 1
      length inners `shouldBe` 2
      -- the two inner compounds sit in the one outer
      let outerRefs = [ r | o <- outers, Just r <- [o.neNorm] ]
      length outerRefs `shouldBe` 1
      map (.neEnclosing) inners `shouldBe` [outerRefs, outerRefs]
      -- each of the four operands is armed inside the inner compound it belongs
      -- to, two to each, and inside the outer one: innermost first
      length armed `shouldBe` 4
      [ length [ a | a <- armed, Just r <- [i.neNorm], a.neEnclosing == r : outerRefs ] | i <- inners ] `shouldBe` [2, 2]

    it "R2: a norm outside every compound has no enclosing compound, and a compound in a LEST names none either" do
      hs <- run True henceSrc
      map (.neEnclosing) (fatesOf 0 hs) `shouldSatisfy` all null
      rs <- run True lestJoinSrc
      let es = fatesOf 0 rs
          joins = [ e | e <- es, isJoinFate e.neFate ]
          operands = [ e | e <- es, e.neFate == FateArmed, e.neOrigin /= Nothing ]
          carol = [ e | e <- es, e.neFate == FateArmed, e.neOrigin == Nothing ]
      map (.neEnclosing) joins `shouldBe` [[]]
      map (.neEnclosing) carol `shouldBe` [[]]
      let joinRefs = [ r | j <- joins, Just r <- [j.neNorm] ]
      length joinRefs `shouldBe` 1
      map (.neEnclosing) operands `shouldBe` [joinRefs, joinRefs]

    it "R3: an entry carries the constructor of its action, from the syntax (N2)" do
      rs <- run True randJoinSrc
      let es = fatesOf 0 rs
      sort [ e.neActionHead | e <- es, e.neFate == FateArmed ] `shouldBe` [Just "deliver", Just "pay"]
      [ e.neActionHead | e <- es, isJoinFate e.neFate ] `shouldBe` [Nothing]
      [ e.neActionHead | e <- es, e.neFate == FateBreached ] `shouldBe` []

    -- NORM-LOG-SPEC N4 (P2): THE TIME OF THE ACTION, the contract clock inside a guard

    it "I1: THE TIME OF THE ACTION in a PROVIDED guard is the stamp of the event being matched, not the arming" do
      let src = Text.unlines $ prologue4 <>
            [ "GIVETH DEONTIC Person Action"
            , "c MEANS"
            , "  PARTY Alice MUST pay n PROVIDED n = THE TIME OF THE ACTION"
            , "  WITHIN 10"
            , ""
            , "#TRACE c AT 0 WITH"
            , "  PARTY Alice DOES pay 3 AT 3"
            , ""
            , "#TRACE c AT 0 WITH"
            , "  PARTY Alice DOES pay 5 AT 3"
            , ""
            , "#TRACE c AT 0 WITH"
            , "  PARTY Alice DOES pay 0 AT 3"
            ]
      rs <- run True src
      -- armed at 0, the act is seen at 3: the guard holds only for 3
      [ (e.neFate, e.neObserved) | e <- fatesOf 0 rs, isNormFate e.neFate ] `shouldBe` [(FatePerformed, Just 3)]
      [ e.neFate | e <- fatesOf 1 rs, isNormFate e.neFate ] `shouldBe` []
      -- and 0, the arming instant, is not it
      [ e.neFate | e <- fatesOf 2 rs, isNormFate e.neFate ] `shouldBe` []

    it "I2: THE TIME OF THE ACTION reads the same with the writer off" do
      let src = Text.unlines $ prologue4 <>
            [ "GIVETH DEONTIC Person Action"
            , "c MEANS"
            , "  PARTY Alice MUST pay n PROVIDED n = THE TIME OF THE ACTION"
            , "  WITHIN 10"
            , ""
            , "#TRACE c AT 0 WITH"
            , "  PARTY Alice DOES pay 3 AT 3"
            ]
      on <- run True src
      off <- run False src
      map prettyEvalDirectiveResult off `shouldBe` map (prettyEvalDirectiveResult . withoutNormLog) on

    it "I3: THE TIME OF THE ACTION is refused outside a guard, as a value and as an anchor" do
      let refused body = case checkWithImports (vfsFromList []) (Text.unlines (prologue4 <> body)) of
            Left _  -> False
            Right r -> not (null [ () | e <- r.tcdErrors, LifecycleUnavailable _ _ InstantOutsideGuard <- [e.kind] ])
      refused [ "GIVETH A NUMBER", "t MEANS THE TIME OF THE ACTION" ] `shouldBe` True
      refused [ "GIVETH DEONTIC Person Action", "c MEANS PARTY Alice MUST deliver WITHIN 5 OF THE TIME OF THE ACTION" ] `shouldBe` True
      -- the body of a function is not a guard, even when a guard calls it
      refused [ "GIVEN n IS A NUMBER", "GIVETH A BOOLEAN", "late n MEANS n > THE TIME OF THE ACTION" ] `shouldBe` True
      -- and the one place it is allowed is accepted
      case checkWithImports (vfsFromList [])
             (Text.unlines (prologue4 <>
               [ "GIVETH DEONTIC Person Action"
               , "c MEANS"
               , "  PARTY Alice MUST pay n PROVIDED n = THE TIME OF THE ACTION"
               , "  WITHIN 10"
               ])) of
        Left errs -> expectationFailure ("a guard may read THE TIME OF THE ACTION: " <> show errs)
        Right r   -> r.tcdSuccess `shouldBe` True

    it "I4: NOW in a PROVIDED draws a warning that it is the wall clock, and THE TIME OF THE ACTION draws none (N4)" do
      let guarded g = Text.unlines $ prologue4 <>
            [ "GIVETH DEONTIC Person Action"
            , "c MEANS"
            , "  PARTY Alice MUST pay n PROVIDED " <> g
            , "  WITHIN 10"
            ]
          nowWarnings src = case checkWithImports (vfsFromList []) src of
            Left errs -> error ("typecheck failed: " <> show errs)
            Right r   -> length [ () | e <- r.tcdErrors, CheckWarning (NowInGuard _ _) <- [e.kind] ]
      nowWarnings (guarded "n > NOW") `shouldBe` 1
      -- TODAY and CURRENTTIME read the same clock
      nowWarnings (guarded "TODAY = TODAY") `shouldBe` 2
      nowWarnings (guarded "CURRENTTIME = CURRENTTIME") `shouldBe` 2
      nowWarnings (guarded "n = THE TIME OF THE ACTION") `shouldBe` 0

    -- The rename of 2026-12-26 (card STAMP): THE INSTANT became THE TIME OF THE
    -- ACTION (first ruled THE TIME OF THE EVENT; Meng changed it the same day, before
    -- any prerelease carried it). THE INSTANT is read for one more prerelease, and
    -- says so.

    it "I5: THE INSTANT, the old spelling, reads the same time of the action and says what to write instead" do
      let guarded g = Text.unlines $ prologue4 <>
            [ "GIVETH DEONTIC Person Action"
            , "c MEANS"
            , "  PARTY Alice MUST pay n PROVIDED " <> g
            , "  WITHIN 10"
            , ""
            , "#TRACE c AT 0 WITH"
            , "  PARTY Alice DOES pay 3 AT 3"
            ]
          renames src = case checkWithImports (vfsFromList []) src of
            Left errs -> error ("typecheck failed: " <> show errs)
            Right r   -> [ (old, new) | e <- r.tcdErrors, CheckWarning (RenamedLifecycleNoun _ old new) <- [e.kind] ]
          -- the columns the warning covers: THE INSTANT and nothing after it
          -- (the editor strikes that range through)
          spans src = case checkWithImports (vfsFromList []) src of
            Left errs -> error ("typecheck failed: " <> show errs)
            Right r   -> [ (rg.start.line == rg.end.line, rg.end.column - rg.start.column)
                         | e <- r.tcdErrors, CheckWarning (RenamedLifecycleNoun (Just rg) _ _) <- [e.kind] ]
      renames (guarded "n = THE INSTANT") `shouldBe` [("THE INSTANT", "THE TIME OF THE ACTION")]
      renames (guarded "n = THE TIME OF THE ACTION") `shouldBe` []
      spans (guarded "n = THE INSTANT AND n >= 1") `shouldBe` [(True, 11)]
      -- not where THE INSTANT is refused: that error is the one to read
      renames (Text.unlines (prologue4 <> ["t MEANS THE INSTANT"])) `shouldBe` []
      -- and no value of the program's own can hide the five words
      renames (Text.unlines (prologue4 <> ["`TIME OF THE ACTION` MEANS 5", ""] <> drop (length prologue4) (Text.lines (guarded "n = THE INSTANT")))) `shouldBe` [("THE INSTANT", "THE TIME OF THE ACTION")]
      -- the same event time, whichever way it is spelled
      for_ ["n = THE INSTANT", "n = THE TIME OF THE ACTION"] \ g -> do
        rs <- run True (guarded g)
        [ (e.neFate, e.neObserved) | e <- fatesOf 0 rs, isNormFate e.neFate ] `shouldBe` [(FatePerformed, Just 3)]

    it "I6: THE TIME OF THE ACTION can be passed to a function by position and by name, and THE TIME alone is still a name" do
      let guarded decls g = Text.unlines $ prologue4 <> decls <>
            [ "GIVEN x IS A NUMBER"
            , "GIVETH A BOOLEAN"
            , "late x MEANS x > 2"
            , ""
            , "GIVETH DEONTIC Person Action"
            , "c MEANS"
            , "  PARTY Alice MUST pay n PROVIDED " <> g
            , "  WITHIN 10"
            , ""
            , "#TRACE c AT 0 WITH"
            , "  PARTY Alice DOES pay 3 AT 3"
            ]
          performed src = do
            rs <- run True src
            [ (e.neFate, e.neObserved) | e <- fatesOf 0 rs, isNormFate e.neFate ] `shouldBe` [(FatePerformed, Just 3)]
      performed (guarded [] "late THE TIME OF THE ACTION")
      performed (guarded [] "late WITH x IS THE TIME OF THE ACTION")
      -- two of its words are no reserved words: a value named TIME is still reached
      -- by the optional article of a named argument, which does not take the THE
      -- of the full noun but takes every other
      performed (guarded ["GIVETH A NUMBER", "TIME MEANS 5", ""] "late WITH x IS THE TIME")

    it "I7: THE TIME OF THE EVENT, the first name of 2026-12-26, is not read: no prerelease carried it" do
      let refused g = case checkWithImports (vfsFromList [])
            (Text.unlines (prologue4 <>
              [ "GIVETH DEONTIC Person Action"
              , "c MEANS"
              , "  PARTY Alice MUST pay n PROVIDED " <> g
              , "  WITHIN 10"
              ])) of
            Left _  -> True
            Right r -> not r.tcdSuccess
      refused "n = THE TIME OF THE EVENT" `shouldBe` True
      refused "n = THE TIME OF THE ACTION" `shouldBe` False

    -- NORM-LOG-SPEC P2, the review of the first half (2026-11-24): the reader on
    -- real traces, with the writer on. The reviewer's probes, as fixtures.

    describe "carrier addresses fit a 32-bit Int (the WASM target)" do
      -- CI's WASM job found `negate (2^40 + h)` in the first half of P2: an Int
      -- is 32 bits there, and neither the native build nor the gate builds it
      let lo = toInteger (minBound :: Int32)
          hi = toInteger (maxBound :: Int32)
          fits a = lo <= toInteger a && toInteger a <= hi
          originEdges  = [0, 1, 2, 1000, 1000000, originCarrierLimit - 2, originCarrierLimit - 1]
          instantEdges = [0, 1, 2, 1000, 1000000, instantCarrierLimit - 2, instantCarrierLimit - 1]
      it "every carrier address is a negative number inside an Int32" do
        for_ originEdges \ n -> case originCarrierAddress n of
          Just a  -> (n, fits a, a < 0) `shouldBe` (n, True, True)
          Nothing -> expectationFailure ("no address for origin carrier " <> show n)
        for_ instantEdges \ k -> case instantCarrierAddress k of
          Just a  -> (k, fits a, a < 0) `shouldBe` (k, True, True)
          Nothing -> expectationFailure ("no address for instant carrier " <> show k)
      it "no instant carrier's address is an origin carrier's, and neither is a supply address" do
        for_ originEdges \ n -> for_ instantEdges \ k ->
          (originCarrierAddress n, instantCarrierAddress k) `shouldSatisfy` \ case
            (Just o, Just i) -> i < o && o < 0
            _                -> False
      it "within one half, each index has its own address" do
        [ originCarrierAddress n | n <- [0 .. 5] ] `shouldBe` map Just [-1, -2, -3, -4, -5, -6]
        [ instantCarrierAddress k | k <- [0 .. 2] ] `shouldBe` map Just [-1073741824, -1073741825, -1073741826]
      it "running out of a half is a refusal, never a wrap into the other half" do
        originCarrierAddress originCarrierLimit `shouldBe` Nothing
        originCarrierAddress (-1) `shouldBe` Nothing
        instantCarrierAddress instantCarrierLimit `shouldBe` Nothing
        instantCarrierAddress (-1) `shouldBe` Nothing
        -- the last of each is the edge of its half
        originCarrierAddress (originCarrierLimit - 1) `shouldBe` Just (-1073741823)
        instantCarrierAddress (instantCarrierLimit - 1) `shouldBe` Just (-2147483647)

    -- NORM-LOG-SPEC N4b: the read as written. Built by Claude 2026-11-24 as the
    -- fallback of the card's option A, decided pending Meng's review.
    describe "N4b: the read as written (the fallback spelling)" do
      let tracePrologue = prologue4 <> ["GIVETH DEONTIC Person Action"]
          src body = Text.unlines (tracePrologue <> body)
          errorsOf body = case checkWithImports (vfsFromList []) (src body) of
            Left _  -> Nothing
            Right r -> Just r.tcdErrors
          checked body = fmap null (errorsOf body) == Just True
          refusals body = case errorsOf body of
            Just es -> [ r | e <- es, ReadNormRefused r _ <- [e.kind] ]
            Nothing -> []
          performed rs i = not (null [ () | e <- fatesOf i rs, e.neFate == FatePerformed, e.neActionHead == Just "pay" ])
          -- does the guard hold at the event of trace 0?
          -- and was it answered: a read that is refused (a party never forced,
          -- a clock not reached) is a directive that came to an error, which
          -- writes no fate, so without the second assertion every
          -- `holds ... shouldReturn False` would pass on a refusal (review of
          -- P2b, second review, finding 4)
          holds body = do
            rs <- run False (src body)
            map (evalDirectiveCode . (.result)) rs `shouldBe` ["eval/result"]
            pure (performed rs 0)
          lestPay g =
            [ "c MEANS"
            , "  PARTY Alice MUST deliver WITHIN 3"
            , "  LEST (PARTY Alice MUST pay n PROVIDED " <> g <> " WITHIN 10)"
            , "#TRACE c AT 0 WITH"
            , "  PARTY Alice DOES pay 1 AT 5"
            ]

      it "R1: EVER FAILED, read in a guard, is true once the norm failed, and the guard decides the event" do
        checked (lestPay "EVER FAILED (PARTY Alice MUST deliver)") `shouldBe` True
        holds (lestPay "EVER FAILED (PARTY Alice MUST deliver)") `shouldReturn` True
        holds (lestPay "NOT EVER FAILED (PARTY Alice MUST deliver)") `shouldReturn` False

      it "R2: PARTY _ matches any party, a named party only its own norms, and UNDER LEST narrows to the reparation's branch" do
        holds (lestPay "EVER FAILED (PARTY _ MUST deliver)") `shouldReturn` True
        holds (lestPay "EVER FAILED (PARTY Bob MUST deliver)") `shouldReturn` False
        -- deliver was armed from the top level, so under LEST there is none
        holds (lestPay "EVER FAILED (PARTY Alice MUST deliver UNDER LEST)") `shouldReturn` False
        -- a MAY read of a norm that is only ever a MUST is a check error (R9), not a run
        refusals (lestPay "LAPSED (PARTY Alice MAY deliver)") `shouldBe` [ReadMatchesNoSite (NormalName "deliver")]
        -- and a word that cannot fit a MAY (a permission does not fail) is refused for that, first
        refusals (lestPay "EVER FAILED (PARTY Alice MAY deliver)") `shouldSatisfy` (ReadWordNotForModal ReadEverFailed DMay `elem`)

      it "R3: AS OF reads the past: a norm performed at 4 was still outstanding as of 2, and not as of 5" do
        let asOf t =
              [ "c MEANS"
              , "  PARTY Alice MUST deliver WITHIN 10"
              , "  HENCE (PARTY Alice MUST pay n PROVIDED OUTSTANDING (PARTY Alice MUST deliver) AS OF " <> t <> " WITHIN 10)"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES deliver AT 4"
              , "  PARTY Alice DOES pay 1 AT 6"
              ]
        holds (asOf "2") `shouldReturn` True
        holds (asOf "5") `shouldReturn` False

      it "R4: from inside a reparation's own continuation a failure is not yet cured, because the continuation includes the rule asking" do
        let inside w =
              [ "c MEANS"
              , "  PARTY Alice MUST deliver WITHIN 3"
              , "  LEST (PARTY Alice MUST pay n WITHIN 10"
              , "        HENCE (PARTY Alice MUST pay m PROVIDED " <> w <> " (PARTY Alice MUST deliver) WITHIN 10))"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES pay 1 AT 5"
              , "  PARTY Alice DOES pay 2 AT 6"
              ]
            both rs = (length [ () | e <- fatesOf 0 rs, e.neFate == FatePerformed ])
        rsA <- run False (src (inside "UNCURED"))
        rsB <- run False (src (inside "REPAIRED"))
        -- the first pay is performed in either; the second only where the read holds
        both rsA `shouldBe` 2
        both rsB `shouldBe` 1

      it "R5: a read where it has no answer is a check error that says why" do
        refusals (lestPay "TRUE") `shouldBe` []
        -- outside a guard, with no AS OF
        let aSite = "c MEANS PARTY Alice MUST deliver WITHIN 3"
        refusals [ aSite, "x MEANS OUTSTANDING (PARTY Alice MUST deliver)" ] `shouldBe` [ReadNoInstant]
        -- with AS OF it has an instant
        refusals [ aSite, "x MEANS OUTSTANDING (PARTY Alice MUST deliver) AS OF 3" ] `shouldBe` []
        -- inside a RAND operand it is no longer a check error: the run answers it from the log
        -- as the operands left it, or refuses by name (STATES, condition 5, 2026-12-26)
        let inRand =
              [ "c MEANS"
              , "  (PARTY Alice MUST deliver WITHIN 3)"
              , "  RAND (PARTY Bob MUST pay n PROVIDED OUTSTANDING (PARTY Alice MUST deliver) WITHIN 10)"
              ]
        checked inRand `shouldBe` True   -- the module checks at all (`refusals` gives [] for one that does not)
        refusals inRand `shouldBe` []
        -- the wrong number of _ for the constructor's fields
        refusals (lestPay "OUTSTANDING (PARTY Alice MUST pay _ _)") `shouldBe` [ReadArity (NormalName "pay") 1 2]
        refusals (lestPay "OUTSTANDING (PARTY Alice MUST pay)") `shouldBe` [ReadArity (NormalName "pay") 1 0]

      it "R7: a wildcard outside a read is refused by name, not left to a bare 'unexpected'" do
        let wild = src [ "x MEANS _" ]
        case checkWithImports (vfsFromList []) wild of
          Left msgs -> Text.unlines msgs `shouldSatisfy` Text.isInfixOf "wildcard of a norm-log read pattern"
          Right _   -> expectationFailure "a lone _ was accepted"

      it "R9: a read whose pattern matches no norm of the module is a check error, and one that might match is not" do
        let site = [ "c MEANS PARTY Alice MUST deliver WITHIN 3"
                   , "d MEANS PARTY Alice MUST pay n PROVIDED OUTSTANDING (PARTY Alice MAY deliver) AS OF 1 WITHIN 3"
                   ]
        -- the modal differs: deliver is only ever MUST
        refusals site `shouldBe` [ReadMatchesNoSite (NormalName "deliver")]
        -- the same modal matches
        refusals [ "c MEANS PARTY Alice MUST deliver WITHIN 3"
                 , "d MEANS PARTY Alice MUST pay n PROVIDED OUTSTANDING (PARTY Alice MUST deliver) AS OF 1 WITHIN 3" ] `shouldBe` []
        -- a norm armed in a continuation is a site too
        refusals [ "c MEANS PARTY Alice MUST pay n WITHIN 3 HENCE (PARTY Bob MAY deliver)"
                 , "d MEANS PARTY Alice MUST pay n PROVIDED OUTSTANDING (PARTY Bob MAY deliver) AS OF 1 WITHIN 3" ] `shouldBe` []
        -- a norm whose action is not a constructor is taken to match any pattern
        refusals [ "GIVEN a IS AN Action"
                 , "c MEANS PARTY Alice MAY a WITHIN 3"
                 , "d MEANS PARTY Alice MUST pay n PROVIDED OUTSTANDING (PARTY Alice MAY deliver) AS OF 1 WITHIN 3" ] `shouldBe` []

      it "R10: a read in an imported module switches the log on: it is answered from the log of the run, and refused only as a read in the file itself is" do
        let lib asAt = Text.unlines $ prologue4 <>
              [ "GIVETH DEONTIC Person Action"
              , "c MEANS PARTY Alice MUST deliver WITHIN 3"
              , ""
              , "GIVETH A BOOLEAN"
              , "failedAlready MEANS EVER FAILED (PARTY Alice MUST deliver) AS OF " <> asAt
              ]
            user = Text.unlines
              [ "IMPORT rlib"
              , "GIVETH DEONTIC Person Action"
              , "d MEANS"
              , "  PARTY Alice MUST deliver WITHIN 3"
              , "  LEST (PARTY Alice MUST pay n PROVIDED failedAlready WITHIN 10)"
              , "#TRACE d AT 0 WITH"
              , "  PARTY Alice DOES pay 1 AT 5"
              ]
            askedAt asAt = runIn (vfsFromList [("rlib", lib asAt)]) id user
        -- the duty to deliver failed at 3, so the duty to pay is performed at 5
        inTime <- askedAt "5"
        map (map Text.strip . Text.lines . prettyEvalDirectiveResult . withoutNormLog) inTime `shouldSatisfy` all (elem "FULFILLED")
        -- as at 10 the question is too early, and that is the reason given
        late <- Text.pack . show . map (.result) <$> askedAt "10"
        late `shouldSatisfy` Text.isInfixOf "the read asks as at 10, but the contract has only reached 5"
        late `shouldNotSatisfy` Text.isInfixOf "switched off"

      it "R11: a phrase applied to a bracketed event is still an application; applied to a bracketed regulative it is a read" do
        -- Nothing: the text did not parse; Just b: it parsed, and b says whether it holds a read
        let isRead body = case execProgramParser uri (Text.unlines body) of
              Left _ -> Nothing
              Right (m, _) -> Just ("ReadNorm" `Text.isInfixOf` Text.pack (show m))
            uri = toNormalizedUri (Uri "file:///norm-log-r11")
            -- an event has a party and an action, and no modal
            event w = [ "x MEANS " <> w <> " (PARTY Tenant DOES pay AT 30)" ]
            -- with a modal in the same place the text is a regulative
            regulative w = [ "x MEANS " <> w <> " (PARTY Tenant MUST pay)" ]
        -- each of the nine phrases (the words are readWordText's: none contains a keyword)
        let phrases = map readWordText [minBound .. maxBound]
        length phrases `shouldBe` 9
        for_ phrases \ w ->
          (w, isRead (event w)) `shouldBe` (w, Just False)
        -- the control: each is a read of a bracketed regulative
        for_ phrases \ w ->
          (w, isRead (regulative w)) `shouldBe` (w, Just True)

      it "R13: an argument other than _ in a read pattern is a parse error (loud, and it does not say why)" do
        let parses body = case execProgramParser (toNormalizedUri (Uri "file:///norm-log-r13")) (Text.unlines body) of
              Left _ -> False
              Right _ -> True
        -- the control: the same read with _ for the argument parses
        parses [ "x MEANS OUTSTANDING (PARTY Tenant MUST pay _)" ] `shouldBe` True
        parses [ "x MEANS OUTSTANDING (PARTY Tenant MUST pay 3)" ] `shouldBe` False

      it "R22: AS after a read, not followed by OF, is not a parse error at OF (review of P2b, N2)" do
        let parses body = case execProgramParser (toNormalizedUri (Uri "file:///norm-log-r22")) (Text.unlines body) of
              Left _ -> False
              Right _ -> True
        -- the control: the read with its own AS OF parses
        parses [ "x MEANS OUTSTANDING (PARTY Tenant MUST pay _) AS OF 3" ] `shouldBe` True
        -- AS STRING is the postfix operator of as-string.l4, applied to the
        -- read's answer; the AS OF option used to take the AS and fail at STRING
        parses [ "x MEANS OUTSTANDING (PARTY Tenant MUST pay _) AS STRING" ] `shouldBe` True

      it "R23: a bracketed bearer is printed in brackets, so the printed read parses again and prints the same (review of P2b, N1)" do
        let parse text = execProgramParser (toNormalizedUri (Uri "file:///norm-log-r23")) text
        case parse "x MEANS OUTSTANDING (PARTY (a PLUS b) MUST pay _)\n" of
          Left _ -> expectationFailure "the read with a bracketed bearer did not parse"
          Right (m1, _) -> do
            let printed = prettyLayout m1
            printed `shouldSatisfy` Text.isInfixOf "PARTY ("
            case parse printed of
              Left _ -> expectationFailure ("the printed read did not parse again: " <> Text.unpack printed)
              Right (m2, _) -> prettyLayout m2 `shouldBe` printed

      it "R12: a read named once and used in two guards is read again at the second, not served from the first" do
        -- the shared-thunk probe (NORM-LOG-SPEC N4): `pending` is one rule
        -- used in two guards, and its answer at the first, where deliver is
        -- outstanding, must not be the answer at the second, where it is not
        -- (Carol's payment arms Alice's delivery, so Alice's norm is armed at a
        -- forced clock when her own guard reads it; R14 is the root case). The
        -- rule takes the instant as an input and each guard passes the time of the action:
        -- a rule cannot reach that time itself, and an AS OF later than the
        -- clock is refused (R18)
        let shared =
              [ "c MEANS"
              , "  PARTY Carol MUST pay m WITHIN 10"
              , "  HENCE (PARTY Alice MUST deliver PROVIDED pending (THE TIME OF THE ACTION) WITHIN 10"
              , "         HENCE (PARTY Bob MUST pay n PROVIDED NOT pending (THE TIME OF THE ACTION) WITHIN 10))"
              , "GIVEN t IS A NUMBER"
              , "GIVETH A BOOLEAN"
              , "pending t MEANS OUTSTANDING (PARTY _ MUST deliver) AS OF t"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Carol DOES pay 1 AT 1"
              , "  PARTY Alice DOES deliver AT 2"
              , "  PARTY Bob DOES pay 1 AT 3"
              ]
        checked shared `shouldBe` True
        rs <- run False (src shared)
        -- Carol's payment and Bob's: Bob's guard is NOT pending, true only if pending was read again
        length [ () | e <- fatesOf 0 rs, e.neFate == FatePerformed, e.neActionHead == Just "pay" ] `shouldBe` 2

      it "R12b: a read in a rule with no input, shared by two guards at two instants, is read again at the second (the shared thunk of N4; review of P2b, second review, finding 3)" do
        -- R12 now passes the instant in, so no thunk is shared between its two
        -- guards, and the mutant "the read does not set crNormRead" survived
        -- it. Here `pending` is one thunk: at Alice's guard, at 2, her
        -- delivery is outstanding as of 2; at Bob's, at 3, it was performed at
        -- 2 and is not (the reader compares with <=), so Bob's `NOT pending`
        -- holds only if the read was made again
        let shared =
              [ "c MEANS"
              , "  PARTY Carol MUST pay m WITHIN 10"
              , "  HENCE (PARTY Alice MUST deliver PROVIDED pending WITHIN 10"
              , "         HENCE (PARTY Bob MUST pay n PROVIDED NOT pending WITHIN 10))"
              , "GIVETH A BOOLEAN"
              , "pending MEANS OUTSTANDING (PARTY _ MUST deliver) AS OF 2"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Carol DOES pay 1 AT 1"
              , "  PARTY Alice DOES deliver AT 2"
              , "  PARTY Bob DOES pay 1 AT 3"
              ]
        checked shared `shouldBe` True
        rs <- run False (src shared)
        map (evalDirectiveCode . (.result)) rs `shouldBe` ["eval/result"]
        length [ () | e <- fatesOf 0 rs, e.neFate == FatePerformed, e.neActionHead == Just "pay" ] `shouldBe` 2

      it "R14: a norm's own guard can read the norm, as outstanding, at its first event" do
        -- a root norm's arming clock is not forced until its first event, and the
        -- writer waits for it (tellArmed); the read must not see the log without it
        let own =
              [ "c MEANS"
              , "  PARTY Alice MUST deliver PROVIDED OUTSTANDING (PARTY _ MUST deliver) WITHIN 10"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES deliver AT 2"
              ]
        checked own `shouldBe` True
        rs <- run False (src own)
        length [ () | e <- fatesOf 0 rs, e.neFate == FatePerformed, e.neActionHead == Just "deliver" ] `shouldBe` 1

      it "R16: a read in an event's own time, before the norm's clock has been used, still sees the norm as outstanding" do
        -- the forcing in 'readNormForcing': a root norm's clock is forced when its
        -- first event is taken, after the event's own time is evaluated, so a read
        -- in that time meets the norm's Armed entry while its clock is unevaluated
        -- (`start` has not been used). R14 does not reach this: a guard comes after
        -- the clock is forced, and flushing is enough there.
        let own =
              [ "c MEANS"
              , "  PARTY Alice MUST deliver WITHIN 10"
              , "GIVETH A NUMBER"
              , "start MEANS 1 - 1"
              , "GIVETH A NUMBER"
              , "arrival MEANS IF OUTSTANDING (PARTY _ MUST deliver) AS OF 0 THEN 2 ELSE 70"
              , "#TRACE c AT start WITH"
              , "  PARTY Alice DOES deliver AT arrival"
              ]
        checked own `shouldBe` True
        rs <- run False (src own)
        -- seen as outstanding the delivery is at 2 and performed; not seen, it is at 70 and late
        length [ () | e <- fatesOf 0 rs, e.neFate == FatePerformed, e.neActionHead == Just "deliver" ] `shouldBe` 1

      it "R15: the same read with the party named, a constructor written out, is answered: the machine knows it at arming" do
        -- since the merge of unstable into this branch (2026-12-26) a party written as a
        -- constructor that takes nothing is a value when the norm is armed ('armNormKey'),
        -- so the log knows the bearer; a party only known as written still refuses a read
        -- that filters by bearer (N7 rule 4: NormLogReadSpec)
        let own =
              [ "c MEANS"
              , "  PARTY Alice MUST deliver PROVIDED OUTSTANDING (PARTY Alice MUST deliver) WITHIN 10"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES deliver AT 2"
              ]
        checked own `shouldBe` True
        rs <- run False (src own)
        length [ () | e <- fatesOf 0 rs, e.neFate == FatePerformed, e.neActionHead == Just "deliver" ] `shouldBe` 1

      -- STATES B (Meng's instruction of 2026-12-26: build B first, with comprehensive tests of
      -- every word against every kind of rule; then C; then B again on C's primitives). The
      -- table is the proof the rebuild on C has to pass: it asks every word that fits a kind of
      -- rule at every state the rule can be in, with the asker and the rule on the two sides of
      -- a RAND written both ways round, and every word that does not fit is a check error.
      describe "STATES B: every word against every kind of rule" do
        let prologueS =
              [ "DECLARE Person IS ONE OF Alice, Bob"
              , "DECLARE Action IS ONE OF deliver, repair, ask"
              , ""
              , "GIVETH DEONTIC Person Action"
              ]
            srcS body = Text.unlines (prologueS <> body)
            errorsS body = case checkWithImports (vfsFromList []) (srcS body) of
              Left _  -> Nothing
              Right r -> Just r.tcdErrors
            refusalsS body = case errorsS body of
              Just es -> [ r | e <- es, ReadNormRefused r _ <- [e.kind] ]
              Nothing -> []
            modalText = \ case { DMust -> "MUST"; DMay -> "MAY"; DMustNot -> "SHANT"; DDo -> "DO" }
            askedOf w m = readWordText w <> " (PARTY Alice " <> modalText m <> " deliver)"
            -- Bob asks at 20, if the read holds as at 20
            bobAsks w m = "PARTY Bob MUST ask PROVIDED " <> askedOf w m <> " WITHIN 100"
            -- a kind of rule in a state: Alice's side, the events before Bob's at 20, and the
            -- words that are true of it then. An event of Alice's that nothing takes ("ask" at
            -- 10) lets the deadlines before it settle, so that what they decided is in the log
            -- at an earlier event than Bob's read (N19: a sibling's entry at the same event is
            -- not seen).
            scenarios :: [(String, DeonticModal, Text.Text, [Text.Text], [ReadWord])]
            scenarios =
              [ ("a MUST still owed", DMust, "PARTY Alice MUST deliver WITHIN 50", [], [ReadOutstanding])
              , ("a MUST performed", DMust, "PARTY Alice MUST deliver WITHIN 50", ["PARTY Alice DOES deliver AT 1"], [ReadPerformed])
              , ("a MUST failed, its reparation still owed", DMust
                , "PARTY Alice MUST deliver WITHIN 3 LEST (PARTY Alice MUST repair WITHIN 100)"
                , ["PARTY Alice DOES ask AT 10"], [ReadEverFailed, ReadUncured])
              , ("a MUST failed, its reparation performed", DMust
                , "PARTY Alice MUST deliver WITHIN 3 LEST (PARTY Alice MUST repair WITHIN 100)"
                , ["PARTY Alice DOES ask AT 10", "PARTY Alice DOES repair AT 12"], [ReadEverFailed, ReadRepaired])
              , ("a MAY still open", DMay, "PARTY Alice MAY deliver WITHIN 50", [], [ReadOutstanding])
              , ("a MAY exercised", DMay, "PARTY Alice MAY deliver WITHIN 50", ["PARTY Alice DOES deliver AT 1"], [ReadExercised])
              , ("a MAY lapsed", DMay, "PARTY Alice MAY deliver WITHIN 3", ["PARTY Alice DOES ask AT 10"], [ReadLapsed])
              , ("a SHANT still binding", DMustNot, "PARTY Alice SHANT deliver WITHIN 50", [], [ReadOutstanding])
              , ("a SHANT violated", DMustNot
                , "PARTY Alice SHANT deliver WITHIN 50 LEST (PARTY Alice MUST repair WITHIN 100)"
                , ["PARTY Alice DOES deliver AT 1"], [ReadViolated])
              , ("a SHANT kept", DMustNot, "PARTY Alice SHANT deliver WITHIN 3", ["PARTY Alice DOES ask AT 10"], [ReadKept])
              ]
        for_ scenarios \ (name, m, aliceSide, prior, truths) ->
          for_ (readWordsFor m) \ w ->
            for_ [False, True] \ swapped ->
              it (name <> ", " <> Text.unpack (readWordText w) <> (if swapped then ", the sides written the other way round" else "")) do
                let side1 = "(" <> aliceSide <> ")"
                    side2 = "(" <> bobAsks w m <> ")"
                    (l, r) = if swapped then (side2, side1) else (side1, side2)
                    body = [ "c MEANS " <> l <> " RAND " <> r, "#TRACE c AT 0 WITH" ]
                           <> map ("  " <>) (prior <> ["PARTY Bob DOES ask AT 20"])
                fmap null (errorsS body) `shouldBe` Just True
                rs <- run False (srcS body)
                map (evalDirectiveCode . (.result)) rs `shouldBe` ["eval/result"]
                let bobAsked = not (null [ () | e <- fatesOf 0 rs, e.neFate == FatePerformed, e.neActionHead == Just "ask" ])
                bobAsked `shouldBe` (w `elem` truths)

        -- an ending (UNTIL, EXPIRES) drops what waits in its part, and no word asks about that; a
        -- remedy that the ending keeps is the norm it was
        let endings :: [(String, DeonticModal, [Text.Text], [Text.Text], [ReadWord])]
            endings =
              [ ("a MUST that an act ended", DMust, ["UNTIL PARTY Bob DOES repair", "  PARTY Alice MUST deliver WITHIN 50"], ["PARTY Bob DOES repair AT 5"], [])
              , ("a MAY that an act ended", DMay, ["UNTIL PARTY Bob DOES repair", "  PARTY Alice MAY deliver WITHIN 50"], ["PARTY Bob DOES repair AT 5"], [])
              , ("a SHANT that an act ended", DMustNot, ["UNTIL PARTY Bob DOES repair", "  PARTY Alice SHANT deliver WITHIN 50"], ["PARTY Bob DOES repair AT 5"], [])
              , ("a MUST that a last day ended", DMust, ["EXPIRES ON 7", "  PARTY Alice MUST deliver WITHIN 50"], ["PARTY Alice DOES ask AT 10"], [])
              , ("a MAY that a last day ended", DMay, ["EXPIRES ON 7", "  PARTY Alice MAY deliver WITHIN 50"], ["PARTY Alice DOES ask AT 10"], [])
              , ("a MUST failed before the ending, its reparation kept", DMust
                , ["UNTIL PARTY Bob DOES repair", "  PARTY Alice MUST deliver WITHIN 3 LEST (PARTY Alice MUST repair WITHIN 100)"]
                , ["PARTY Bob DOES repair AT 5"], [ReadEverFailed, ReadUncured])
              , ("a MUST failed before the ending, its reparation performed after it", DMust
                , ["UNTIL PARTY Bob DOES repair", "  PARTY Alice MUST deliver WITHIN 3 LEST (PARTY Alice MUST repair WITHIN 100)"]
                , ["PARTY Bob DOES repair AT 5", "PARTY Alice DOES repair AT 12"], [ReadEverFailed, ReadRepaired])
              , ("a MUST failed, and the second step of its reparation dropped", DMust
                , ["UNTIL PARTY Bob DOES repair", "  PARTY Alice MUST deliver WITHIN 3 LEST (PARTY Alice MUST repair WITHIN 100 HENCE PARTY Bob MUST deliver WITHIN 100)"]
                , ["PARTY Alice DOES repair AT 4", "PARTY Bob DOES repair AT 5"], [ReadEverFailed, ReadUncured])
              ]
        for_ endings \ (name, m, ended, prior, truths) ->
          for_ (readWordsFor m) \ w ->
            for_ [False, True] \ swapped ->
              it (name <> ", " <> Text.unpack (readWordText w) <> (if swapped then ", the sides written the other way round" else "")) do
                let asks = "(" <> bobAsks w m <> ")"
                    body = [ "c MEANS " <> (if swapped then asks <> " RAND ended" else "ended RAND " <> asks), "#TRACE c AT 0 WITH" ]
                           <> map ("  " <>) (prior <> ["PARTY Bob DOES ask AT 20"])
                           <> ["", "GIVETH DEONTIC Person Action", "ended MEANS"] <> map ("  " <>) ended
                fmap (filter ((== SError) . severity)) (errorsS body) `shouldSatisfy` maybe False null
                rs <- run False (srcS body)
                map (evalDirectiveCode . (.result)) rs `shouldBe` ["eval/result"]
                let bobAsked = not (null [ () | e <- fatesOf 0 rs, e.neFate == FatePerformed, e.neActionHead == Just "ask" ])
                bobAsked `shouldBe` (w `elem` truths)

        it "a word that cannot fit the kind of rule it asks about is a check error, for every word and every kind of rule" do
          for_ [DMust, DMay, DMustNot] \ m ->
            for_ [minBound .. maxBound :: ReadWord] \ w -> do
              let body =
                    [ "c MEANS"
                    , "  PARTY Alice " <> modalText m <> " deliver WITHIN 3"
                    , "  HENCE (PARTY Bob MUST ask PROVIDED " <> askedOf w m <> " WITHIN 10)"
                    ]
              -- the module checked at all (a parse error would give no refusal and pass for the wrong reason)
              (m, w, isJust (errorsS body)) `shouldBe` (m, w, True)
              (m, w, refusalsS body) `shouldBe` (m, w, if readWordFits w m then [] else [ReadWordNotForModal w m])
              -- a word that fits is a clean check; one that does not is the only error
              fmap length (errorsS body) `shouldBe` Just (if readWordFits w m then 0 else 1)

        -- a read beside a sibling's write (STATES condition 5; N19, N20): the answer never depends
        -- on which side is written first, which member is listed first, or which goes first
        describe "a read beside a sibling's write, the sides in either order" do
          let prologueE =
                [ "IMPORT prelude"
                , "DECLARE Actor IS ONE OF P, Q"
                , "DECLARE Step IS ONE OF"
                , "    Go HAS who IS AN Actor"
                , "    Look"
                , ""
                , "GIVETH A DEONTIC Actor Step"
                ]
              srcE body = Text.unlines (prologueE <> body)
              exercised rs h = length [ () | e <- fatesOf 0 rs, e.neFate == FateExercised, e.neActionHead == Just h ]
              refused rs = "here the norm log" `Text.isInfixOf` Text.pack (show (map (.result) rs))
              guardNot = "PROVIDED NOT (EXERCISED (PARTY _ MAY Go _)) WITHIN 100"
              lookRead = "PARTY P MAY Look PROVIDED EXERCISED (PARTY _ MAY Go _) WITHIN 100"
          for_ ["P, Q", "Q, P"] \ listing ->
            for_ [("P", "Q"), ("Q", "P")] \ (first, second) ->
              it ("EVERY, members listed " <> Text.unpack listing <> ", " <> Text.unpack first <> " goes first: the one that goes second is blocked") do
                rs <- run False (srcE
                  [ "c MEANS EVERY a IN LIST " <> listing <> " MAY Go a " <> guardNot
                  , "#TRACE c AT 0 WITH"
                  , "  PARTY " <> first <> " DOES Go " <> first <> " AT 1"
                  , "  PARTY " <> second <> " DOES Go " <> second <> " AT 2" ])
                refused rs `shouldBe` False
                exercised rs "Go" `shouldBe` 1
          it "EVERY, two members for one party at one event: refused by name, whichever it is that reads" do
            rs <- run False (srcE
              [ "c MEANS EVERY a IN LIST P, P MAY Go a " <> guardNot
              , "#TRACE c AT 0 WITH"
              , "  PARTY P DOES Go P AT 1" ])
            refused rs `shouldBe` True
          for_ ["P, Q", "Q, P"] \ listing ->
            for_ [False, True] \ swapped -> do
              let members = "(EVERY a IN LIST " <> listing <> " MAY Go a WITHIN 100)"
                  pair r = if swapped then "(" <> r <> ") RAND " <> members else members <> " RAND (" <> r <> ")"
                  how = " (listed " <> Text.unpack listing <> ", sides " <> (if swapped then "swapped" else "as written") <> ")"
              it ("a reader beside EVERY, at a later event than the member's write: answered" <> how) do
                rs <- run False (srcE
                  [ "c MEANS " <> pair lookRead
                  , "#TRACE c AT 0 WITH"
                  , "  PARTY Q DOES Go Q AT 1"
                  , "  PARTY P DOES Look AT 2" ])
                refused rs `shouldBe` False
                (exercised rs "Go", exercised rs "Look") `shouldBe` (1, 1)
              it ("a reader beside EVERY, at the same event as the member's write: refused by name" <> how) do
                rs <- run False (srcE
                  [ "c MEANS " <> pair ("PARTY P MAY Go P " <> guardNot)
                  , "#TRACE c AT 0 WITH"
                  , "  PARTY P DOES Go P AT 1" ])
                refused rs `shouldBe` True

        -- the review of 2026-12-26 (the head 0ca3df9229): three cases the first matrix did not
        -- have, and the comparison of the two orders that no test made
        describe "the sides written either way round, from the review of #893" do
          let prologueR =
                [ "DECLARE Actor IS ONE OF P, Q"
                , "DECLARE Step IS ONE OF go, pay, fee, look"
                , ""
                ]
              srcR body = Text.unlines (prologueR <> body)
              refusedR rs i = case drop i rs of
                (r : _) -> "here the norm log" `Text.isInfixOf` Text.pack (show r.result)
                []      -> False
              logOf rs i = sort [ (show e.neFate, e.neActionHead) | e <- fatesOf i rs ]
              decl n body = ["GIVETH A DEONTIC Actor Step", "`" <> n <> "` MEANS " <> body]
              twoWays name l r trace = decl (name <> "1") (l <> " RAND " <> r) <> decl (name <> "2") (r <> " RAND " <> l)
                <> ["#TRACE `" <> name <> "1` AT 0 WITH"] <> map ("  " <>) trace
                <> ["#TRACE `" <> name <> "2` AT 0 WITH"] <> map ("  " <>) trace
          it "a read of UNCURED beside the performance of the reparation at its own event: refused in both orders (F1)" do
            -- the failure is of `go`, the reparation is `pay`: the read names `go`
            for_ ["RAND", "ROR"] \ op -> do
              let l = "(PARTY P MUST go WITHIN 3 LEST (PARTY P MUST pay WITHIN 10))"
                  r = "(PARTY P MAY pay PROVIDED UNCURED (PARTY P MUST go) WITHIN 100)"
                  body = decl "c1" (l <> " " <> op <> " " <> r) <> decl "c2" (r <> " " <> op <> " " <> l)
                    <> ["#TRACE `c1` AT 0 WITH", "  PARTY P DOES pay AT 5", "#TRACE `c2` AT 0 WITH", "  PARTY P DOES pay AT 5"]
              rs <- run False (srcR body)
              (op, refusedR rs 0, refusedR rs 1) `shouldBe` (op, True, True)
          it "a read beside a compound that decides at its event: refused in both orders (F3)" do
            let l = "((PARTY P MUST go WITHIN 3 LEST (PARTY P MUST pay WITHIN 10)) ROR (PARTY P MUST fee WITHIN 50))"
                r = "(PARTY P MAY pay PROVIDED OUTSTANDING (PARTY P MUST go) WITHIN 100)"
            rs <- run False (srcR (twoWays "j" l r ["PARTY P DOES pay AT 5"]))
            (refusedR rs 0, refusedR rs 1) `shouldBe` (True, True)
          it "a norm armed at 0 and written at event 2 is not a write at event 2: the same answer in both orders (F2)" do
            -- EVER FAILED as at 0 can have nothing to see, so the guard is false either way round
            let l = "(PARTY P MUST go WITHIN 5)"
                r = "(PARTY P MAY go PROVIDED EVER FAILED (PARTY P MUST go) AS OF 0 WITHIN 100)"
            rs <- run False (srcR (twoWays "l" l r ["PARTY P DOES go AT 2"]))
            (refusedR rs 0, refusedR rs 1) `shouldBe` (False, False)
            logOf rs 0 `shouldBe` logOf rs 1
            [ () | e <- fatesOf 0 rs, e.neFate == FateExercised ] `shouldBe` []
          it "every word that fits, as the asker of a sibling that writes it, on every trace: the two orders answer alike, or both refuse" do
            let writers = [ (DMay, "PARTY P MAY go WITHIN 100")
                          , (DMust, "PARTY P MUST go WITHIN 3 LEST (PARTY P MUST pay WITHIN 10)") ]
                askers = [ \ w -> "PARTY Q MAY look PROVIDED " <> w <> " WITHIN 100"
                         , \ w -> "PARTY P MAY pay PROVIDED " <> w <> " WITHIN 100" ]
                traces = [ ["PARTY P DOES go AT 1", "PARTY Q DOES look AT 2"]
                         , ["PARTY Q DOES look AT 1", "PARTY P DOES go AT 2"]
                         , ["PARTY P DOES pay AT 5"]
                         , ["PARTY Q DOES look AT 5", "PARTY P DOES pay AT 6"] ]
            for_ ["RAND", "ROR"] \ op ->
              for_ writers \ (m, wr) ->
                for_ (readWordsFor m) \ w ->
                  for_ askers \ asker -> do
                    let l = "(" <> wr <> ")"
                        r = "(" <> asker (readWordText w <> " (PARTY P " <> modalText m <> " go)") <> ")"
                        body = decl "c1" (l <> " " <> op <> " " <> r) <> decl "c2" (r <> " " <> op <> " " <> l)
                          <> concat [ ["#TRACE `c1` AT 0 WITH"] <> map ("  " <>) t <> ["#TRACE `c2` AT 0 WITH"] <> map ("  " <>) t | t <- traces ]
                    rs <- run False (srcR body)
                    for_ (zip [0 ..] traces) \ (k, t) -> do
                      let i = 2 * k; j = 2 * k + 1
                          what = (op, wr, readWordText w, t)
                      (what, refusedR rs i) `shouldBe` (what, refusedR rs j)
                      when (not (refusedR rs i)) $ (what, logOf rs i) `shouldBe` (what, logOf rs j)

        -- the GM session's decision of 2026-12-26, pending Meng's review: a run that goes on from an earlier one (EVALTRACE on what an
        -- earlier EVALTRACE returned) does not have that run's record. A read whose answer could
        -- turn on it is refused by name; it is never answered "no" as if the first call had not
        -- happened. The treaty cut in two calls at each event.
        describe "a run that goes on from an earlier one" do
          let prologueT =
                [ "DECLARE State IS ONE OF Alpha, Beta"
                , "DECLARE Step IS ONE OF suspend, notify, object"
                , ""
                , "GIVETH A DEONTIC State Step"
                , "alpha MEANS PARTY Alpha MAY suspend WITHIN 100 HENCE (PARTY Alpha MUST notify WITHIN 10) LEST FULFILLED"
                , "GIVETH A DEONTIC State Step"
                ]
              treaty guard =
                [ "treaty MEANS alpha RAND (PARTY Beta MAY object PROVIDED " <> guard <> " WITHIN 100)" ]
              events = [ ("Alpha", "suspend", 5 :: Int), ("Alpha", "notify", 6), ("Beta", "object", 7) ]
              lst es = "(LIST " <> Text.intercalate ", " [ "(EVENT " <> p <> " " <> a <> " " <> Text.pack (show t) <> ")" | (p, a, t) <- es ] <> ")"
              cutAt k = let (f, r) = splitAt k events
                            t0 = if null f then 0 else (\ (_, _, t) -> t) (last f)
                        in "#EVAL EVALTRACE (EVALTRACE treaty 0 " <> lst f <> ") " <> Text.pack (show t0) <> " " <> lst r
              srcT guard cutK = Text.unlines (prologueT <> treaty guard
                <> [ "#EVAL EVALTRACE treaty 0 " <> lst events, cutAt cutK ])
              objected rs i = not (null [ () | e <- fatesOf i rs, e.neFate == FateExercised, e.neActionHead == Just "object" ])
              goesOn rs i = "goes on from an earlier one" `Text.isInfixOf` Text.pack (show (map (.result) (take 1 (drop i rs))))
          for_ ["NOT (OUTSTANDING (PARTY Alpha MAY suspend))", "EXERCISED (PARTY Alpha MAY suspend)"] \ guard ->
            for_ [0, 1, 2, 3 :: Int] \ k ->
              it ("the treaty, " <> Text.unpack guard <> ", cut after " <> show k <> " events: refused by name, or the whole trace's answer") do
                rs <- run False (srcT guard k)
                -- the whole trace answers: Alpha suspended at 5, so Beta may object at 7
                objected rs 0 `shouldBe` True
                if k == 3
                  then (goesOn rs 1, length (fatesOf 1 rs) > 0) `shouldBe` (False, True)  -- no event left for a read to be made at
                  else do
                    goesOn rs 1 `shouldBe` True
                    objected rs 1 `shouldBe` False
        it "a read of a norm that the earlier call never recorded is answered" do
          -- `ask` is first armed after the cut: the answer cannot turn on the first call
          let prologueU =
                [ "DECLARE Person IS ONE OF Alice, Bob"
                , "DECLARE Action IS ONE OF deliver, repair, ask, report"
                , ""
                , "GIVETH DEONTIC Person Action"
                , "c MEANS"
                , "  PARTY Alice MUST deliver WITHIN 100"
                , "  HENCE (PARTY Alice MUST repair WITHIN 100"
                , "    HENCE (PARTY Bob MUST ask WITHIN 100"
                , "      HENCE (PARTY Alice MUST report PROVIDED PERFORMED (PARTY Bob MUST ask) WITHIN 100)))"
                ]
              ev p a t = "(EVENT " <> p <> " " <> a <> " " <> t <> ")"
              all4 = [ev "Alice" "deliver" "1", ev "Alice" "repair" "2", ev "Bob" "ask" "3", ev "Alice" "report" "4"]
              lstU es = "(LIST " <> Text.intercalate ", " es <> ")"
              cutU k = let (f, r) = splitAt k all4
                       in "#EVAL EVALTRACE (EVALTRACE c 0 " <> lstU f <> ") " <> (if k == 0 then "0" else Text.pack (show k)) <> " " <> lstU r
              reported rs i = not (null [ () | e <- fatesOf i rs, e.neFate == FatePerformed, e.neActionHead == Just "report" ])
              goesOnU rs i = "goes on from an earlier one" `Text.isInfixOf` Text.pack (show (map (.result) (take 1 (drop i rs))))
          rs <- run False (Text.unlines (prologueU <> [ "#EVAL EVALTRACE c 0 " <> lstU all4, cutU 1, cutU 2 ]))
          reported rs 0 `shouldBe` True
          -- cut after the first event: `ask` is armed only in the second call, so the read answers
          (goesOnU rs 1, reported rs 1) `shouldBe` (False, True)
          -- cut after the second: `ask` was armed in the first call, whose record the read lacks
          goesOnU rs 2 `shouldBe` True

        it "every word fits at least one kind of rule, and OUTSTANDING fits them all" do
          for_ [minBound .. maxBound :: ReadWord] \ w ->
            filter (readWordFits w) [DMust, DMay, DMustNot] `shouldNotBe` []
          filter (readWordFits ReadOutstanding) [DMust, DMay, DMustNot, DDo] `shouldBe` [DMust, DMay, DMustNot, DDo]

      it "R17: a MUST pattern reads a norm written with DO, as the checker already takes it to (review of P2b, B3)" do
        -- the checker maps DO to MUST when it looks for a site, so a read of
        -- `MUST deliver` against a DO site passes the check; it must also be
        -- answered, not false on every trace
        let doSite g =
              [ "c MEANS"
              , "  PARTY Alice DO deliver WITHIN 3"
              , "  HENCE FULFILLED"
              , "  LEST (PARTY Alice MUST pay n PROVIDED " <> g <> " WITHIN 10)"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES pay 1 AT 5"
              ]
        checked (doSite "EVER FAILED (PARTY _ MUST deliver)") `shouldBe` True
        holds (doSite "EVER FAILED (PARTY _ MUST deliver)") `shouldReturn` True
        holds (doSite "NOT EVER FAILED (PARTY _ MUST deliver)") `shouldReturn` False

      it "R18: an AS OF later than the clock is refused by name, not answered from the log written so far (review of P2b, B1; decided by Claude 2026-11-26, pending Meng's review)" do
        let refusedWith needle body = do
              rs <- run False (src body)
              Text.pack (show (map (.result) rs)) `shouldSatisfy` Text.isInfixOf needle
            -- in the event's own time, before any event: the run is at 0
            inTime t =
              [ "c MEANS"
              , "  PARTY Alice MUST deliver WITHIN 10"
              , "GIVETH A NUMBER"
              , "start MEANS 1 - 1"
              , "GIVETH A NUMBER"
              , "arrival MEANS IF OUTSTANDING (PARTY _ MUST deliver) AS OF " <> t <> " THEN 2 ELSE 70"
              , "#TRACE c AT start WITH"
              , "  PARTY Alice DOES deliver AT arrival"
              ]
            -- in a guard at the event at 2
            inGuard t =
              [ "c MEANS"
              , "  PARTY Alice MUST deliver PROVIDED OUTSTANDING (PARTY _ MUST deliver) AS OF " <> t <> " WITHIN 10"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES deliver AT 2"
              ]
        refusedWith "has only reached 0" (inTime "5")
        refusedWith "has only reached 2" (inGuard "10")
        -- the clock itself and the past are answered
        checked (inGuard "2") `shouldBe` True
        rsNow <- run False (src (inGuard "2"))
        length [ () | e <- fatesOf 0 rsNow, e.neFate == FatePerformed, e.neActionHead == Just "deliver" ] `shouldBe` 1
        -- with nothing run yet there is no clock: a read outside a contract run is refused,
        -- not answered "no" from an empty log
        refusedWith "no contract has run yet"
          [ "c MEANS PARTY Alice MUST deliver WITHIN 10"
          , "GIVETH A BOOLEAN"
          , "x MEANS OUTSTANDING (PARTY _ MUST deliver) AS OF 0"
          , "#EVAL x"
          ]

      it "R19: a second contract run in one directive does not read the first's norms (review of P2b, B2)" do
        -- c's delivery fails in the first run; g's guard asks whether any
        -- delivery ever failed, and g's own run has none
        let two =
              [ "c MEANS PARTY Alice MUST deliver WITHIN 3"
              , "GIVETH DEONTIC Person Action"
              , "g MEANS PARTY Bob MUST pay n PROVIDED NOT EVER FAILED (PARTY _ MUST deliver) WITHIN 10"
              , "#EVAL LIST (EVALTRACE c 0 (LIST EVENT Bob (pay 50) 5)), (EVALTRACE g 0 (LIST EVENT Bob (pay 1) 7))"
              ]
        checked two `shouldBe` True
        rs <- run False (src two)
        length [ () | e <- fatesOf 0 rs, e.neFate == FatePerformed, e.neActionHead == Just "pay" ] `shouldBe` 1
        length [ () | e <- fatesOf 0 rs, e.neFate == FateArmed, e.neActionHead == Just "deliver" ] `shouldBe` 1

      it "R19b: a run that saw no event leaves nothing for the next run to read (review of P2b, second review, finding 1)" do
        -- a root norm's arming clock is forced at its first event, so a run
        -- with no event leaves its root norm waiting for a clock; the next
        -- run's first read forced and wrote it after that run had begun, and
        -- g's guard counted c's delivery as outstanding
        let noEvent =
              [ "c MEANS PARTY Alice MUST deliver WITHIN 10"
              , "GIVETH DEONTIC Person Action"
              , "g MEANS PARTY Bob MUST pay n PROVIDED NOT OUTSTANDING (PARTY _ MUST deliver) WITHIN 10"
              , "#EVAL LIST (EVALTRACE c 0 (LIST)), (EVALTRACE g 0 (LIST EVENT Bob (pay 1) 5))"
              ]
        checked noEvent `shouldBe` True
        rs <- run False (src noEvent)
        map (evalDirectiveCode . (.result)) rs `shouldBe` ["eval/result"]
        -- g alone is fulfilled by Bob's payment; with c before it, so is g
        length [ () | e <- fatesOf 0 rs, e.neFate == FatePerformed, e.neActionHead == Just "pay" ] `shouldBe` 1
        length [ () | e <- fatesOf 0 rs, e.neFate == FateArmed, e.neActionHead == Just "deliver" ] `shouldBe` 1

      it "R19c: after the last run of a directive, a root norm that saw no event is written by a read outside any run, or by the end of the directive (GM's question on the fix of finding 1)" do
        -- the fix writes a run's waiting rows at the start of the next run; the
        -- last run has no next one. A read made after it forces the clock and
        -- writes the row inside the last run's window, so it answers from it;
        -- with no read, the end of the directive writes it with no instant.
        -- The two branches differ, so the answer is seen and not only the row
        -- (a third review's item A: with equal branches "answered from the
        -- last run's norms", nit 8, was untested)
        let lone read' =
              [ "c MEANS PARTY Alice MUST deliver WITHIN 10"
              , "GIVETH A BOOLEAN"
              , "still MEANS OUTSTANDING (PARTY _ MUST deliver) AS OF 0"
              , "GIVETH DEONTIC Person Action"
              , "yes MEANS PARTY Bob MUST pay n WITHIN 5"
              , "GIVETH DEONTIC Person Action"
              , "no MEANS PARTY Carol MUST pay n WITHIN 5"
              , "#EVAL LIST (EVALTRACE c 0 (LIST))" <> read'
              ]
            observedOfDeliver rs = [ e.neObserved | e <- fatesOf 0 rs, e.neFate == FateArmed, e.neActionHead == Just "deliver" ]
            shown rs = prettyEvalDirectiveResult (rs !! 0)
        withRead <- run False (src (lone ", (IF still THEN yes ELSE no)"))
        map (evalDirectiveCode . (.result)) withRead `shouldBe` ["eval/result"]
        observedOfDeliver withRead `shouldBe` [Just 0]
        -- the read saw c's delivery, so it is outstanding and `yes` is chosen
        shown withRead `shouldSatisfy` Text.isInfixOf "Bob"
        shown withRead `shouldSatisfy` (not . Text.isInfixOf "Carol")
        withoutRead <- run False (src (lone ""))
        map (evalDirectiveCode . (.result)) withoutRead `shouldBe` ["eval/result"]
        observedOfDeliver withoutRead `shouldBe` [Nothing]

      it "R19d: a read outside any run, after a run in the same directive, is answered from that run's norms and clock (review of P2b, second review, nit 8)" do
        -- the run's window and clock are kept after it, so the read sees what
        -- the run wrote: c's delivery was armed at 0 and performed at 2, so it
        -- was outstanding as at 1. A window that closed with the run would
        -- answer "no" (the log it reads is empty). This test does not pin
        -- the clock: with the clock reset at the end of a run it stays green,
        -- because the latest instant in the norms the run wrote (2) already
        -- reaches 1; the clock half is pinned by R19e alone
        let afterRun =
              [ "c MEANS PARTY Alice MUST deliver WITHIN 10"
              , "GIVETH A BOOLEAN"
              , "still MEANS OUTSTANDING (PARTY _ MUST deliver) AS OF 1"
              , "GIVETH DEONTIC Person Action"
              , "yes MEANS PARTY Bob MUST pay n WITHIN 5"
              , "GIVETH DEONTIC Person Action"
              , "no MEANS PARTY Carol MUST pay n WITHIN 5"
              , "#EVAL LIST (EVALTRACE c 0 (LIST EVENT Alice deliver 2)), (IF still THEN yes ELSE no)"
              ]
        checked afterRun `shouldBe` True
        rs <- run False (src afterRun)
        map (evalDirectiveCode . (.result)) rs `shouldBe` ["eval/result"]
        prettyEvalDirectiveResult (rs !! 0) `shouldSatisfy` Text.isInfixOf "Bob"
        prettyEvalDirectiveResult (rs !! 0) `shouldSatisfy` (not . Text.isInfixOf "Carol")

      it "R19e: the clock is kept after a run, so a read outside any run may ask as at an event's instant that no norm was recorded at (review of P2b, second review, nit 8)" do
        -- c's guard is false at the event (Alice's delivery at 8), so the run
        -- records nothing at 8, and the latest instant in the norms it
        -- recorded is 0; the event's own stamp is what makes 6 an instant the
        -- run has been at. A clock that did not last would refuse the read
        let afterGuard =
              [ "c MEANS PARTY Alice MUST deliver PROVIDED FALSE WITHIN 20"
              , "GIVETH A BOOLEAN"
              , "still MEANS OUTSTANDING (PARTY _ MUST deliver) AS OF 6"
              , "GIVETH DEONTIC Person Action"
              , "yes MEANS PARTY Bob MUST pay n WITHIN 5"
              , "GIVETH DEONTIC Person Action"
              , "no MEANS PARTY Carol MUST pay n WITHIN 5"
              , "#EVAL LIST (EVALTRACE c 0 (LIST EVENT Alice deliver 8)), (IF still THEN yes ELSE no)"
              ]
        checked afterGuard `shouldBe` True
        rs <- run False (src afterGuard)
        map (evalDirectiveCode . (.result)) rs `shouldBe` ["eval/result"]
        prettyEvalDirectiveResult (rs !! 0) `shouldSatisfy` Text.isInfixOf "Bob"
        prettyEvalDirectiveResult (rs !! 0) `shouldSatisfy` (not . Text.isInfixOf "Carol")

      it "R20: a run named once and used twice is run once, though it holds a read (review of P2b, S2)" do
        -- the run's value does not depend on the log it read as it ran; a
        -- force span marked as a read of the log was never cached, so the
        -- second use ran the contract again and wrote every fate again
        let twice =
              [ "c MEANS PARTY Alice MUST deliver PROVIDED OUTSTANDING (PARTY _ MUST deliver) WITHIN 10"
              , "GIVETH DEONTIC Person Action"
              , "r MEANS EVALTRACE c 0 (LIST EVENT Alice deliver 2)"
              , "#EVAL LIST r, r"
              ]
        checked twice `shouldBe` True
        rs <- run False (src twice)
        length [ () | e <- fatesOf 0 rs, e.neFate == FateArmed, e.neActionHead == Just "deliver" ] `shouldBe` 1

      it "R24: a limit: a named run that reads, started inside an outer run, is run again by each outer run that uses it (review of P2b, third review, item E)" do
        -- S2's restore of crNormRead is in endNormRun, and a run started
        -- inside another pushes no EndNormRun, so the span of the named inner
        -- run stays marked as a read of the log and is not served again: the
        -- inner run is run again, and writes its norms again, for each outer
        -- run that uses it. Pinned as found (probed on lhs 2026-11-27: 1 and
        -- 2, where a run named once and used twice at the top is run once,
        -- R20). Not established: that the crNormRead mark is the cause (no
        -- mutant isolates it; it is inferred from where the restore sits), and
        -- what two uses inside ONE outer run do (a read in an operand is
        -- refused, I thought of no other form of two uses in one run, and I
        -- ran none)
        let nested =
              [ "inner MEANS PARTY Alice MUST deliver PROVIDED OUTSTANDING (PARTY _ MUST deliver) WITHIN 10"
              , "GIVETH DEONTIC Person Action"
              , "r MEANS EVALTRACE inner 0 (LIST EVENT Alice deliver 2)"
              , "GIVETH DEONTIC Person Action"
              , "o MEANS PARTY Bob MUST pay n WITHIN 5 HENCE r"
              , "#EVAL LIST (EVALTRACE o 0 (LIST EVENT Bob (pay 1) 1))"
              , "#EVAL LIST (EVALTRACE o 0 (LIST EVENT Bob (pay 1) 1)), (EVALTRACE o 0 (LIST EVENT Bob (pay 1) 1))"
              ]
        checked nested `shouldBe` True
        rs <- run False (src nested)
        map (evalDirectiveCode . (.result)) rs `shouldBe` ["eval/result", "eval/result"]
        let delivers i = length [ () | e <- fatesOf i rs, e.neFate == FateArmed, e.neActionHead == Just "deliver" ]
        -- one outer run: the inner run's norm is written once; two outer
        -- runs: once for each, where one run named once would write it once
        (delivers 0, delivers 1) `shouldBe` (1, 2)

      it "R21: a read behind a rule an operand of RAND uses is answered from the log as the operands left it, in either order (STATES, condition 5)" do
        -- the read of `a`'s guard is made at Alice's event, at 1, as at 0, behind a called rule.
        -- With EVER FAILED nothing has failed, so the guard is false and Alice's payment is
        -- passed over; with OUTSTANDING the delivery Bob owes is armed at 0, so it is true and
        -- the payment is performed. The two together show the read was answered (a read that
        -- answered True always, or False always, fails one of them), and the sides written
        -- either way round agree.
        let behind w sides =
              [ "a MEANS PARTY Alice MUST pay n PROVIDED helper WITHIN 10"
              , "GIVETH A BOOLEAN"
              , "helper MEANS " <> w <> " (PARTY _ MUST deliver) AS OF 0"
              , "GIVETH DEONTIC Person Action"
              , "b MEANS PARTY Bob MUST deliver WITHIN 10"
              , "GIVETH DEONTIC Person Action"
              , "c MEANS " <> sides
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES pay 1 AT 1"
              ]
        for_ [("EVER FAILED", False), ("OUTSTANDING", True)] \ (w, expectPaid) ->
          for_ ["a RAND b", "b RAND a"] \ sides -> do
            checked (behind w sides) `shouldBe` True
            rs <- run False (src (behind w sides))
            map (evalDirectiveCode . (.result)) rs `shouldBe` ["eval/result"]
            performed rs 0 `shouldBe` expectPaid

      it "R8: a module's reads are found from its names, and the pass costs a fraction of one evaluation" do
        let readsLog body = case checkWithImports (vfsFromList []) (src body) of
              Right r -> moduleReadsNormLog r.tcdModule
              Left es -> error ("the module failed to check: " <> show es)
        readsLog (lestPay "OUTSTANDING (PARTY Alice MUST deliver)") `shouldBe` True
        readsLog (lestPay "TRUE") `shouldBe` False
        -- measured with the module forced: a walk over every expression
        -- allocated 12.0 MB for the module below and its evaluation 10.7 MB,
        -- a names walk through gplate 0.6 MB, and this question 24 bytes
        case checkWithImports (vfsFromList []) (everyEmptySrc 400) of
          Left es -> expectationFailure ("the module failed to check: " <> show es)
          Right r -> do
            (off, _, _) <- evalAllocated (everyEmptySrc 400)
            -- what the checked module holds lazily is computed once, and not by the question
            _ <- evaluate (rnf r.tcdModule)
            a0 <- getAllocationCounter
            found <- evaluate (moduleReadsNormLog r.tcdModule)
            a1 <- getAllocationCounter
            found `shouldBe` False
            (fromIntegral (a0 - a1) :: Double) `shouldSatisfy` (< off / 20)

      it "R6: the phrases are not reserved: a program may still name a value OUTSTANDING" do
        -- no prologue: its dangling GIVETH would swallow the first line
        let named = Text.unlines
              [ "GIVETH A NUMBER"
              , "OUTSTANDING MEANS 3"
              , "#EVAL OUTSTANDING PLUS 1"
              ]
        either (const Nothing) (Just . (.tcdErrors)) (checkWithImports (vfsFromList []) named)
          `shouldSatisfy` maybe False null

    describe "the reader on real traces (review of P2, first half)" do
      let tracePrologue = prologue4 <> ["GIVETH DEONTIC Person Action"]
          src body = Text.unlines (tracePrologue <> body)
          -- each norm by the constructor of its action, with its state
          readAt d es = [ (v.nvArmed.neActionHead, v.nvState) | v <- vs ]
            where vs = either (const []) id (readNorms d anyNorm es)
          readEither d es = fmap (map (\ v -> (v.nvArmed.neActionHead, v.nvState))) (readNorms d anyNorm es)
          -- is the failure of the first failed norm named so cured, as at d?
          curedAs d name es = case readNorms d anyNorm {npAction = Just name, npBranch = TopLevel} es of
            Left r -> Left r
            Right vs -> case [ v | v <- vs, isFailure v.nvState ] of
              v : _ -> Just <$> isCured d es v
              []    -> Right Nothing
          isFailure = \case { Failed _ -> True; Violated -> True; _ -> False }

      it "S0: an EVERY barrier member left armed when the barrier failed is decided without, not outstanding for ever" do
        let barrier = Text.unlines $ everyPrologue <>
              [ "GIVETH A DEONTIC Actor Action"
              , "`the tenancy` MEANS"
              , "    EVERY Tenant t IN tenants"
              , "        MUST   Sign (EXACTLY t)"
              , "        WITHIN (IF t EQUALS alice THEN 5 ELSE 20)"
              , "        ONCE   ALL HAVE"
              , "        HENCE  (PARTY theLandlord MUST Deliver (EXACTLY theLandlord) WITHIN 5)"
              , "        LEST   BREACH"
              , ""
              , "#TRACE `the tenancy` AT 0 WITH"
              , "  PARTY theLandlord DOES Sign theLandlord AT 10"
              ]
        rs <- run True barrier
        let es = fatesOf 0 rs
            members = [ e | e <- es, e.neFate == FateArmed, e.neMember /= Nothing ]
        length members `shouldBe` 2
        -- both members name the barrier they are in
        [ length e.neEnclosing | e <- members ] `shouldBe` [1, 1]
        readAt 6 es `shouldBe` [(Just "Sign", Outstanding), (Just "Sign", Outstanding)]
        readAt 10 es `shouldBe` [(Just "Sign", Failed FailedToJoin), (Just "Sign", DecidedWithout)]
        readAt 30 es `shouldBe` [(Just "Sign", Failed FailedToJoin), (Just "Sign", DecidedWithout)]

      it "S1: an ROR operand that fails after the other alternative settled the choice is not read as a failure, nor as anything the reader cannot place" do
        let k = src
              [ "c MEANS (PARTY Alice MUST deliver WITHIN 5) ROR (PARTY Bob MUST pay 1 WITHIN 20)"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Bob DOES pay 1 AT 3"
              , "  PARTY Dan DOES deliver AT 6"
              , ""
              , "#TRACE c AT 0 WITH"
              , "  PARTY Bob DOES pay 1 AT 3"
              , "  PARTY Dan DOES deliver AT 10"
              ]
        rs <- run True k
        for_ [0, 1] \ i -> do
          let es = fatesOf i rs
          -- restated for N17 (S2 build PR 3a, 2026-12-15): the ROR runs in
          -- step and drops Alice's alternative when Bob's settles it at 3, so
          -- the log no longer holds the failure at 5 the contract never had
          -- (before N17 the machine ran the left operand over the whole
          -- trace); her norm has no fate. Restated for #1450 (remedy 4): the
          -- fulfilment carries the instant of the event that showed the settle,
          -- so a read places her norm: outstanding until the settle, decided
          -- without after it (and a read that leaves a side that lost out, by
          -- the settle record, does not see it at all: 'readNormsWith')
          [ e.neFate | e <- es, isJoinFate e.neFate ] `shouldBe` [FateJoinedFulfilled JoinOr]
          [ e.neFate | e <- es, e.neFate == FateFailed FailedToBreach ] `shouldBe` []
          [ e.neObserved | e <- es, isJoinFate e.neFate ] `shouldBe` [Just 3]
          readEither 2 es `shouldBe` Right [(Just "deliver", Outstanding), (Just "pay", Outstanding)]
          for_ [11, 30] \ d -> readEither d es `shouldBe` Right [(Just "deliver", DecidedWithout), (Just "pay", Performed)]

      it "D2: a real miss inside the alternative that settled an ROR counts, and is placed by the settle's instant (restated for #1450, remedy 4)" do
        let w1 = src
              [ "c MEANS"
              , "  (PARTY Alice MUST deliver WITHIN 3 LEST PARTY Alice MUST pay 1 WITHIN 5)"
              , "  ROR (PARTY Bob MUST pay 2 WITHIN 20)"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES pay 1 AT 4"
              ]
        rs <- run True w1
        let es = fatesOf 0 rs
        -- the left alternative failed, was repaired, and settled the ROR
        [ e.neFate | e <- es, isJoinFate e.neFate ] `shouldBe` [FateJoinedFulfilled JoinOr]
        [ e.neFate | e <- es, e.neFate == FateFailed FailedToLest ] `shouldSatisfy` (not . null)
        -- the fulfilment carries the instant of the event that showed the settle, 4
        [ e.neObserved | e <- es, isJoinFate e.neFate ] `shouldBe` [Just 4]
        -- before the settle every norm stands as it stood; the miss, shown at 4, counts
        -- from then, because it is on the side that won, and Bob's norm, on the side that
        -- lost, is decided without
        for_ [0, 3] \ d ->
          readEither d es `shouldBe` Right [(Just "deliver", Outstanding), (Just "pay", Outstanding)]
        for_ [4, 30] \ d -> do
          readEither d es `shouldBe` Right [(Just "deliver", Failed FailedToLest), (Just "pay", DecidedWithout), (Just "pay", Performed)]
          fmap (map (.nvState)) (readNorms d anyNorm {npAction = Just "deliver"} es) `shouldBe` Right [Failed FailedToLest]
          fmap (map (.nvState)) (readNorms d anyNorm {npBranch = TopLevel} es) `shouldBe` Right [Failed FailedToLest, DecidedWithout]
        -- restated for N17 (S2 build PR 3a, 2026-12-15): Bob's alternative
        -- now runs in step and is dropped with no fate when Alice's settles
        -- the ROR, and a fulfilment carries no instant, so a read that
        -- matches his norm refuses too, where before N17 his alternative
        -- never ran and the read answered (the claim of the spec's N13 note);
        -- N18's settle record is what lets it answer again
        fmap (map (.nvState)) (readNorms 30 anyNorm {npAction = Just "pay"} es) `shouldBe` Right [DecidedWithout, Performed]

      it "S2: a failure cured through an ROR reparation is cured when the alternative that settled the choice was the failing party's" do
        let c1 = src
              [ "c MEANS"
              , "  PARTY Alice MUST deliver WITHIN 3"
              , "  LEST ((PARTY Alice MUST pay 1 WITHIN 5) ROR (PARTY Alice MUST pay 2 WITHIN 20))"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Dan DOES deliver AT 4"
              , "  PARTY Dan DOES deliver AT 9"
              , "  PARTY Alice DOES pay 2 AT 12"
              , ""
              , "#TRACE c AT 0 WITH"
              , "  PARTY Dan DOES deliver AT 4"
              , "  PARTY Alice DOES pay 2 AT 12"
              , ""
              , "#TRACE c AT 0 WITH"
              , "  PARTY Dan DOES deliver AT 4"
              , "  PARTY Bob DOES pay 2 AT 12"
              ]
        rs <- run True c1
        -- the losing alternative failed first, then the other was performed
        curedAs 12 "deliver" (fatesOf 0 rs) `shouldBe` Right (Just True)
        curedAs 30 "deliver" (fatesOf 0 rs) `shouldBe` Right (Just True)
        -- not yet, as at 11
        curedAs 11 "deliver" (fatesOf 0 rs) `shouldBe` Right (Just False)
        -- the losing alternative still armed when the other was performed
        curedAs 12 "deliver" (fatesOf 1 rs) `shouldBe` Right (Just True)
        -- and when the other party performed it, it is not a cure
        curedAs 12 "deliver" (fatesOf 2 rs) `shouldBe` Right (Just False)

      it "D1: an ROR alternative whose first norm was performed, but whose HENCE reached a BREACH, did not settle the choice" do
        let t7 = src
              [ "t7 MEANS"
              , "  PARTY Alice MUST deliver WITHIN 3"
              , "  LEST ((PARTY Alice MUST pay 1 WITHIN 10 HENCE BREACH) ROR (PARTY Alice MUST pay 2 WITHIN 20))"
              , "#TRACE t7 AT 0 WITH"
              , "  PARTY Dan DOES deliver AT 4"
              , "  PARTY Alice DOES pay 1 AT 5"
              , "  PARTY Alice DOES pay 2 AT 9"
              ]
            t8 = src
              [ "t8 MEANS"
              , "  PARTY Alice MUST deliver WITHIN 3"
              , "  LEST ((PARTY Bob MUST pay 1 WITHIN 10 HENCE PARTY Bob SHANT deliver WITHIN 10) ROR (PARTY Alice MUST pay 2 WITHIN 20))"
              , "#TRACE t8 AT 0 WITH"
              , "  PARTY Dan DOES deliver AT 4"
              , "  PARTY Bob DOES pay 1 AT 5"
              , "  PARTY Bob DOES deliver AT 6"
              , "  PARTY Alice DOES pay 2 AT 9"
              ]
            -- the left alternative's HENCE is a norm that fails (t1) or is still owed (t2)
            t1 = src
              [ "t1 MEANS"
              , "  PARTY Alice MUST deliver WITHIN 3"
              , "  LEST ((PARTY Alice MUST pay 1 WITHIN 10 HENCE PARTY Alice MUST pay 3 WITHIN 2) ROR (PARTY Alice MUST pay 2 WITHIN 20))"
              , "#TRACE t1 AT 0 WITH"
              , "  PARTY Dan DOES deliver AT 4"
              , "  PARTY Alice DOES pay 1 AT 5"
              , "  PARTY Alice DOES pay 2 AT 9"
              , ""
              , "t2 MEANS"
              , "  PARTY Alice MUST deliver WITHIN 3"
              , "  LEST ((PARTY Alice MUST pay 1 WITHIN 10 HENCE PARTY Alice MUST pay 3 WITHIN 100) ROR (PARTY Alice MUST pay 2 WITHIN 20))"
              , "#TRACE t2 AT 0 WITH"
              , "  PARTY Dan DOES deliver AT 4"
              , "  PARTY Alice DOES pay 1 AT 5"
              , "  PARTY Alice DOES pay 2 AT 9"
              ]
        rs7 <- run True t7
        -- the machine says FULFILLED: the ROR was settled by pay 2, by the party that failed
        [ e.neFate | e <- fatesOf 0 rs7, isJoinFate e.neFate ] `shouldBe` [FateJoinedFulfilled JoinOr]
        curedAs 5 "deliver" (fatesOf 0 rs7) `shouldBe` Right (Just False)
        curedAs 9 "deliver" (fatesOf 0 rs7) `shouldBe` Right (Just True)
        curedAs 30 "deliver" (fatesOf 0 rs7) `shouldBe` Right (Just True)
        rs8 <- run True t8
        [ e.neFate | e <- fatesOf 0 rs8, isJoinFate e.neFate ] `shouldBe` [FateJoinedFulfilled JoinOr]
        curedAs 9 "deliver" (fatesOf 0 rs8) `shouldBe` Right (Just True)
        rs1 <- run True t1
        for_ [0, 1] \ i -> do
          [ e.neFate | e <- fatesOf i rs1, isJoinFate e.neFate ] `shouldBe` [FateJoinedFulfilled JoinOr]
          curedAs 9 "deliver" (fatesOf i rs1) `shouldBe` Right (Just True)
          curedAs 30 "deliver" (fatesOf i rs1) `shouldBe` Right (Just True)

      it "S3: a violated SHANT whose own LEST was then performed by the failing party is cured; a violation with nothing armed after it is not" do
        let d = src
              [ "c MEANS"
              , "  PARTY Alice MUST deliver WITHIN 3"
              , "  LEST (PARTY Alice SHANT pay 1 WITHIN 5 LEST PARTY Alice MUST pay 2 WITHIN 5)"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES pay 1 AT 4"
              , "  PARTY Alice DOES pay 2 AT 6"
              , ""
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES pay 1 AT 4"
              , ""
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES pay 1 AT 4"
              , "  PARTY Bob DOES pay 2 AT 6"
              ]
            noLest = src
              [ "c MEANS"
              , "  PARTY Alice MUST deliver WITHIN 3"
              , "  LEST (PARTY Alice SHANT pay 1 WITHIN 5)"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES pay 1 AT 4"
              ]
        rs <- run True d
        curedAs 7 "deliver" (fatesOf 0 rs) `shouldBe` Right (Just True)
        curedAs 7 "deliver" (fatesOf 1 rs) `shouldBe` Right (Just False)
        curedAs 7 "deliver" (fatesOf 2 rs) `shouldBe` Right (Just False)
        rs' <- run True noLest
        curedAs 7 "deliver" (fatesOf 0 rs') `shouldBe` Right (Just False)

      it "J: a lapsed MAY in a reparation whose own LEST is a BREACH is not a cure" do
        let j = src
              [ "c MEANS"
              , "  PARTY Alice MUST deliver WITHIN 3"
              , "  LEST (PARTY Alice MAY pay 1 WITHIN 5 LEST BREACH)"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES deliver AT 4"
              , "  PARTY Dan DOES deliver AT 20"
              ]
        rs <- run True j
        curedAs 30 "deliver" (fatesOf 0 rs) `shouldBe` Right (Just False)

      it "L2: a RAND that ends fulfilled does not make every earlier read refuse: an operand whose fate comes later is not yet decided" do
        let h = src
              [ "c MEANS"
              , "  PARTY Alice MUST deliver WITHIN 3"
              , "  LEST ((PARTY Alice MUST pay 1 WITHIN 5) RAND (PARTY Bob MUST pay 2 WITHIN 5))"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES pay 1 AT 4"
              , "  PARTY Bob DOES pay 2 AT 5"
              ]
        rs <- run True h
        readEither 4 (fatesOf 0 rs)
          `shouldBe` Right [(Just "deliver", Failed FailedToLest), (Just "pay", Performed), (Just "pay", Outstanding)]
        readEither 5 (fatesOf 0 rs)
          `shouldBe` Right [(Just "deliver", Failed FailedToLest), (Just "pay", Performed), (Just "pay", Performed)]

      it "Q: a bearer filter refuses on an ordinary outstanding norm whose party was never forced (N7 rule 3 is not built), and is answered where the party is a constructor" do
        let q = src
              [ "c MEANS"
              , "  PARTY Alice MUST deliver WITHIN 3"
              , "  HENCE PARTY bobby MUST pay 1 WITHIN 10"
              , ""
              , "GIVETH A Person"
              , "bobby MEANS Bob"
              , ""
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES deliver AT 1"
              ]
        rs <- run True q
        let es = fatesOf 0 rs
            refused who = case readNorms 5 anyNorm {npBearer = BearerIs who} es of
              Left (BearerNotKnown _ (WrittenBearer _)) -> True
              _ -> False
        refused "Bob" `shouldBe` True
        refused "Alice" `shouldBe` True
        -- a party written as a constructor that takes nothing is known from
        -- arming, so the same filter is answered, and for the party it names
        let constants = src
              [ "c MEANS"
              , "  PARTY Alice MUST deliver WITHIN 3"
              , "  HENCE PARTY Bob MUST pay 1 WITHIN 10"
              , "#TRACE c AT 0 WITH"
              , "  PARTY Alice DOES deliver AT 1"
              ]
        rs' <- run True constants
        let answered who = fmap (map (\ v -> v.nvArmed.neActionHead)) (readNorms 5 anyNorm {npBearer = BearerIs who} (fatesOf 0 rs'))
        answered "Bob" `shouldBe` Right [Just "pay"]
        answered "Alice" `shouldBe` Right [Just "deliver"]

    -- The writer's cost must be linear in the norms it writes. An EVERY of N
    -- members traced with no events logs one Waiting step per member, and each
    -- step walked the whole list of Armed rows still waiting on a clock (all N
    -- of them): +346 MB at 800 members and +3,903 MB at 3,200, 11.3 times the
    -- excess for a step of 4 in N (the reviewers' figures, on their build). A step
    -- that writes no fate has nothing to put the waiting rows before, so it
    -- no longer walks them.
    --
    -- Counted in the bytes this thread allocates, as ConsiderScaleSpec does:
    -- the writer's excess is the evaluation with the writer on less the same
    -- evaluation with it off, from one type check. Linear is 4 for a step of
    -- 4 in N, quadratic 16.
    it "S2/cost: the writer's allocation on an EVERY with no events grows linearly in its members" do
      _ <- evalAllocated (everyEmptySrc 1)
      (off1, on1, n1) <- evalAllocated (everyEmptySrc 400)
      (off2, on2, n2) <- evalAllocated (everyEmptySrc 1600)
      -- the writer wrote the Armed rows it is being measured for
      (n1 >= 400, n2 >= 1600) `shouldBe` (True, True)
      let excess1 = on1 - off1
          excess2 = on2 - off2
      excess1 `shouldSatisfy` (> 0)
      excess2 / excess1 `shouldSatisfy` (< 6)

    it "L1: a bearer that prints over several lines still prints one row per line" do
      rs <- run True multilineSrc
      let ls = Text.lines (prettyEvalDirectiveResult (rs !! 0))
          block = filter (not . Text.null . Text.strip) (drop 1 (dropWhile (\ l -> Text.strip l /= "Norm log:") ls))
      length block `shouldSatisfy` (> 0)
      for_ block \ l -> Text.strip l `shouldSatisfy` ("FATE " `Text.isPrefixOf`)

  describe "properties of every entry" do
    for_ allSources \ (name, src) -> do
      it (name <> ": effective is never after observed (N3), in every directive") do
        rs <- run True src
        for_ [ e | d <- [0 .. length rs - 1], e <- fatesOf d rs ] \ e ->
          case (e.neEffective, e.neObserved) of
            (Just a, Just b) -> a `shouldSatisfy` (<= b)
            _                -> pure ()

      it (name <> ": a norm's Armed entry comes before any other fate of it") do
        rs <- run True src
        let indexed = zip [0 :: Int ..] (fatesOf 0 rs)
        for_ indexed \ (i, e) ->
          for_ e.neNorm \ r -> when (e.neFate /= FateArmed && not (isJoinFate e.neFate)) do
            [ j | (j, a) <- indexed, a.neFate == FateArmed, a.neNorm == Just r ] `shouldSatisfy` any (< i)

      -- The fate of a norm (performed, failed, violated, kept, exercised,
      -- lapsed) is written where the machine sees it, so its observed stamp
      -- never goes backwards. The other rows are not so ordered, each for its
      -- own reason (see 'neObserved'): an Armed entry is written when the
      -- machine first forces the clock the norm was armed at, which can be
      -- after a fate of another norm with a later stamp; a compound's or a
      -- declared BREACH's instants are SEESAW's, the earliest moment the
      -- breach could be known, which can be earlier than the rows written
      -- before it. A reader that windows on time orders by (observed, log
      -- position).
      it (name <> ": the fates of norms never go backwards in observed time") do
        rs <- run True src
        let observed = [ o | e <- fatesOf 0 rs, isNormFate e.neFate, Just o <- [e.neObserved] ]
        observed `shouldBe` sort observed

      it (name <> ": every norm is armed exactly once and has at most one fate of its own") do
        rs <- run True src
        -- a join (an EVERY's own key) is not a norm that is armed, so it has
        -- no Armed entry; only its outcome
        let norms = [ (e.neNorm, e.neFate) | e <- fatesOf 0 rs, Just _ <- [e.neNorm], not (isJoinFate e.neFate) ]
            armedCount = length [ () | (_, FateArmed) <- norms ]
            normCount = length (uniq (map fst norms))
        armedCount `shouldBe` normCount

  -- A party that is a record is named in the log by its whole value, however far the machine had
  -- worked it out when the entry was written (legalese/l4-ide#1594): a field not yet worked out
  -- once printed as a heap address, `Person OF &137@file.l4`, which changes with the file and is
  -- no reader's to see, and the same party had another text once it was met.
  describe "the parties are records (legalese/l4-ide#1594)" do
    for_ recordPartySources \ (name, src) -> do
      it (name <> ": no FATE row holds a heap address, and every bearer is the whole party") do
        rs <- run True src
        let rows = [ e | d <- [0 .. length rs - 1], e <- fatesOf d rs ]
        rows `shouldSatisfy` (not . null)
        for_ rows \ e -> do
          prettyNormEntry e `shouldSatisfy` (not . holdsAddress)
          case e.neBearer of
            KnownBearer t   -> t `shouldSatisfy` ("Person OF \"" `Text.isPrefixOf`)
            NobodyBearer    -> pure ()
            WrittenBearer w -> expectationFailure ("a party that was worked out is shown as written: " <> Text.unpack w)
            UnknownBearer   -> expectationFailure "a party that was worked out is shown as not known"

    it "an EVERY over two equal records, one act of theirs: both members perform, and the read agrees" do
      rs <- run True equalMembersSrc
      let performed = [ e | e <- fatesOf 0 rs, e.neFate == FatePerformed, e.neAction == Just "sign" ]
      map (.neBearer) performed `shouldBe` replicate 2 (KnownBearer "Person OF \"Ann\"")
      [ r | r <- fatesOf 0 rs, r.neFate == FatePerformed, r.neAction == Just "look" ] `shouldSatisfy` ((== 1) . length)

  -- legalese/l4-ide#1595
  describe "a question in a value that a record holds, and the clock that AS OF is compared with (legalese/l4-ide#1595)" do
    let parties =
          [ ("names", ["DECLARE Person IS ONE OF alice, clerk"])
          , ("records", [ "DECLARE Person HAS name IS A STRING", "alice MEANS Person \"Alice\"", "clerk MEANS Person \"Clerk\"" ])
          ]
        declaring who = who <>
          [ "DECLARE Act IS ONE OF pay, look"
          , "GIVEN n IS A NUMBER"
          , "GIVETH A NUMBER"
          , "count n MEANS IF n <= 0 THEN 0 ELSE 1 + count (n - 1)"
          ]
        -- the clerk's look records `owed`, and a second look is done if it was recorded TRUE
        recording value who = Text.unlines $ declaring who <>
          [ "c MEANS (PARTY alice MUST pay WITHIN 20) RAND (PARTY clerk MUST look HENCE COMMIT `owed` IS (LIST (" <> value <> ")) HENCE (PARTY clerk MUST look PROVIDED (RECALL OFFICIAL's `owed`) EQUALS (JUST (LIST TRUE))))"
          , "#TRACE c AT 0 WITH"
          , "  PARTY clerk DOES look AT 3"
          , "  PARTY alice DOES pay AT 4"
          , "  PARTY clerk DOES look AT 5"
          ]
        stillOwed = "OUTSTANDING (PARTY alice MUST pay) AS OF 3"
        -- the question put after a run in which only `event` happened, at 2
        askedAfter event asAt who = Text.unlines $ declaring who <>
          [ "GIVEN r IS A DEONTIC Person Act"
          , "      b IS A BOOLEAN"
          , "after r b MEANS"
          , "  CONSIDER r"
          , "  WHEN FULFILLED THEN b"
          , "  OTHERWISE b"
          , "GIVETH A DEONTIC Person Act"
          , "d MEANS PARTY alice MUST pay WITHIN 10"
          , "#EVAL after (EVALTRACE d 0 (LIST (EVENT " <> event <> " 2))) (OUTSTANDING (PARTY alice MUST pay) AS OF " <> asAt <> ")"
          ]
        printedBy src = do
          rs <- run True src
          length rs `shouldBe` 1
          pure (map Text.strip (concatMap (Text.lines . prettyEvalDirectiveResult) rs))

    for_ parties \ (kind, who) -> do
      it ("parties that are " <> kind <> ": a value that asks and then takes more steps than a record is made with is worked out later, as one that asks nothing is") do
        for_ [stillOwed, "count 3000 > 5", "IF " <> stillOwed <> " THEN count 3000 > 5 ELSE FALSE"] \ value -> do
          ls <- printedBy (recording value who)
          ls `shouldSatisfy` elem "FULFILLED"
          ls `shouldNotSatisfy` any ("could not be evaluated" `Text.isInfixOf`)

      it ("parties that are " <> kind <> ": a question that is refused when the record is made keeps the reason it was refused for") do
        ls <- printedBy (recording "OUTSTANDING (PARTY alice MUST pay) AS OF 99" who)
        ls `shouldSatisfy` any ("the read asks as at 99, but the contract has only reached 3" `Text.isInfixOf`)
        ls `shouldNotSatisfy` any ("switched off" `Text.isInfixOf`)

      it ("parties that are " <> kind <> ": an act that nobody owes moves the clock, whoever does it: the party that owes another act, or somebody else") do
        for_ ["alice look", "clerk look"] \ event -> do
          reached <- printedBy (askedAfter event "2" who)
          reached `shouldSatisfy` elem "TRUE"
          early <- printedBy (askedAfter event "3" who)
          early `shouldSatisfy` any ("the read asks as at 3, but the contract has only reached 2" `Text.isInfixOf`)

  describe "the writer is an observer (N6) and the log is separate (N5)" do
    for_ allSources \ (name, src) -> do
      it (name <> ": the writer changes no answer") do
        on <- run True src
        off <- run False src
        map (prettyEvalDirectiveResult . withoutNormLog) on `shouldBe` map prettyEvalDirectiveResult off

      it (name <> ": the writer leaves every party's ledger and the official record with no fate") do
        on <- run True src
        for_ on \ r -> do
          let own = concatMap toList (toList r.ledger.ownLedgers)
              official = toList r.ledger.officialLedger
          [ () | Fate _ <- own <> official ] `shouldBe` []

    it "mutant: a writer that also writes the official record turns the observer test red" do
      -- the proof that the test above can fail: with the deliberately wrong
      -- writer, the printed result is NOT the one the writer-off run prints
      on <- runWith (\ cfg -> cfg {normLog = True, normLogMutant = MutantOfficial}) henceSrc
      off <- run False henceSrc
      map (prettyEvalDirectiveResult . withoutNormLog) on `shouldNotBe` map prettyEvalDirectiveResult off

    it "mutant: a writer that evaluates a party nothing has asked for turns the observer test red" do
      -- GM's requirement for P1: the differential must fail on a writer that
      -- forces a thunk, not only on one that writes the wrong ledger
      on <- runWith (\ cfg -> cfg {normLog = True, normLogMutant = MutantForce}) unforcedPartySrc
      off <- run False unforcedPartySrc
      map (prettyEvalDirectiveResult . withoutNormLog) on `shouldNotBe` map prettyEvalDirectiveResult off
      -- and the real writer does not: the same run is unchanged
      real <- run True unforcedPartySrc
      map (prettyEvalDirectiveResult . withoutNormLog) real `shouldBe` map prettyEvalDirectiveResult off

    it "control: with the writer off, the norm ledger is empty" do
      rs <- run False henceSrc
      fatesOf 0 rs `shouldBe` []
  describe "every entry carries the operand path of whatever wrote it (N18)" do
    it "outside every compound the path is empty" do
      rs <- run True henceSrc
      map (.neOperand) (fatesOf 0 rs) `shouldSatisfy` all null

    for_ ["RAND", "ROR"] \ op ->
      it (Text.unpack op <> ": each operand's entries carry its own path, the compound's own the path outside it") do
        rs <- run True (operandSrc op)
        let es = fatesOf 0 rs
            of_ who = [ e.neOperand | e <- es, keyPrefix' e.neBearer == who ]
            alice = nub (of_ "Alice")
            bob = nub (of_ "Bob")
            joins = [ e.neOperand | e <- es, keyPrefix' e.neBearer == "(nobody)" ]
        -- an armed row that waited for its clock is written while another
        -- operand runs; it keeps the path it was armed on, so one path each
        length alice `shouldBe` 1
        length bob `shouldBe` 1
        map (map fst) alice `shouldBe` map (map fst) bob
        map (map snd) alice `shouldBe` [[0]]
        map (map snd) bob `shouldBe` [[1]]
        joins `shouldSatisfy` all null

    it "a RECORD is tagged with its operand, with the writer off too" do
      for_ [True, False] \ writerOn -> do
        rs <- run writerOn (operandRecordSrc "RAND" "RECORD")
        let entries =
              [ (p.party, map snd p.operand)
              | r <- take 1 rs
              , Assign _ _ p <- concatMap toList (toList r.ledger.ownLedgers) ]
        sort entries `shouldBe` [("Alice", [0]), ("Bob", [1])]

    for_ ["RAND", "ROR"] \ op ->
      it (Text.unpack op <> ": a compound's own entry carries the path outside it, when its operands write too") do
        rs <- run True (operandRecordSrc op "RECORD")
        let joins = [ e.neOperand | e <- fatesOf 0 rs, keyPrefix' e.neBearer == "(nobody)" ]
        joins `shouldSatisfy` (not . null)
        joins `shouldSatisfy` all null

    it "a nested compound's own entry carries the path outside it, however late it is logged" do
      rs <- run True operandNestedSrc
      let joins = [ length e.neOperand | e <- fatesOf 0 rs, keyPrefix' e.neBearer == "(nobody)" ]
      -- the innermost RAND sits in an operand of a RAND, itself in an operand
      -- of the ROR, and is logged first; the ROR ends pending
      joins `shouldBe` [2, 1]

    it "a declared BREACH is tagged with the operand it was reached in" do
      rs <- run True operandBreachSrc
      [ map snd e.neOperand | e <- fatesOf 0 rs, e.neFate == FateBreached ] `shouldBe` [[0]]

    it "a COMMIT is tagged with its operand" do
      rs <- run True (operandRecordSrc "RAND" "COMMIT")
      let entries =
            [ (p.party, map snd p.operand)
            | r <- take 1 rs
            , Assign _ _ p <- toList r.ledger.officialLedger ]
      sort entries `shouldBe` [("Alice", [0]), ("Bob", [1])]

    it "a compound's own entry is as deep as the compounds around it, wherever its join is logged" do
      for_ [operandSrc "ROR", operandRecordSrc "ROR" "RECORD", operandRightWinsSrc, operandInsideSrc, operandNestedSrc] \ src -> do
        rs <- run True src
        let joins = [ e | e <- fatesOf 0 rs, keyPrefix' e.neBearer == "(nobody)" ]
        joins `shouldSatisfy` (not . null)
        map (length . (.neOperand)) joins `shouldBe` map (length . (.neEnclosing)) joins

    it "a writing ROR whose right alternative wins: its join carries the path outside it" do
      rs <- run True operandRightWinsSrc
      [ e.neOperand | e <- fatesOf 0 rs, keyPrefix' e.neBearer == "(nobody)" ] `shouldBe` [[]]

    it "a writing ROR inside a RAND: its join is in the RAND's operand, not its own" do
      rs <- run True operandInsideSrc
      [ map snd e.neOperand | e <- fatesOf 0 rs, keyPrefix' e.neBearer == "(nobody)", not (null e.neEnclosing) ]
        `shouldBe` [[0]]

  where
    uniq = foldr (\ x acc -> if x `elem` acc then acc else x : acc) []

-- | Programs whose parties are records, as the issue gives them (legalese/l4-ide#1594): a duty
-- paid, a default put right, and a group.
recordPartySources :: [(String, Text.Text)]
recordPartySources =
  [ ("receipt", Text.unlines (recordPrologue <>
      [ "receipt MEANS debt RAND (PARTY clerk MUST look PROVIDED PERFORMED (PARTY alice MUST pay))"
      , "#TRACE receipt AT 0 WITH"
      , "  PARTY alice DOES pay AT 3"
      , "  PARTY clerk DOES look AT 4" ]))
  , ("cured", Text.unlines (recordPrologue <>
      [ "cured MEANS debt RAND (PARTY clerk MUST look PROVIDED REPAIRED (PARTY _ MUST pay))"
      , "#TRACE cured AT 0 WITH"
      , "  PARTY alice DOES fine AT 13"
      , "  PARTY clerk DOES look AT 14" ]))
  , ("group", Text.unlines (recordPrologue <>
      [ "g MEANS EVERY Person t IN LIST ann, bob MUST sign WITHIN 10"
      , "#TRACE g AT 0 WITH"
      , "  PARTY ann DOES sign AT 1"
      , "  PARTY bob DOES sign AT 2" ]))
  ]

recordPrologue :: [Text.Text]
recordPrologue =
  [ "DECLARE Person HAS name IS A STRING"
  , "DECLARE Act IS ONE OF pay, fine, look, sign"
  , "alice MEANS Person \"Alice\""
  , "clerk MEANS Person \"Clerk\""
  , "ann MEANS Person \"Ann\""
  , "bob MEANS Person \"Bob\""
  , "debt MEANS PARTY alice MUST pay WITHIN 10 LEST (PARTY alice MUST fine WITHIN 5)"
  ]

-- | A group over two equal records written apart: which member this is is the register's, and
-- whose act it was is the log's.
equalMembersSrc :: Text.Text
equalMembersSrc = Text.unlines
  [ "DECLARE Person HAS name IS A STRING"
  , "DECLARE Act IS ONE OF sign, look"
  , "ann MEANS Person \"Ann\""
  , "clerk MEANS Person \"Clerk\""
  , "apart MEANS (EVERY Person t IN LIST (Person \"Ann\"), (Person \"Ann\") MUST sign WITHIN 10) RAND (PARTY clerk MUST look PROVIDED PERFORMED (PARTY ann MUST sign))"
  , "#TRACE apart AT 0 WITH"
  , "  PARTY ann DOES sign AT 1"
  , "  PARTY clerk DOES look AT 2"
  ]
