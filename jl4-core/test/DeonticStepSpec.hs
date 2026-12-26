{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}

-- | LTS-VISUALISER §4.3 (P2b): the deontic step log.
--
-- Each test runs one @#TRACE@ through 'execEvalModuleWithDeonticLog' and
-- pins the EXACT step sequence the machine logged, projected onto the
-- fields a consumer reads: bearer, activation, outcome, scrutiny, the
-- event's stamp, the clock, and §4.9's join progress. Source ranges are not
-- pinned (they are a line/column pair that moves when a fixture is edited);
-- what is pinned about the key is that members of one @EVERY@ share a site
-- and differ in bearer and ordinal.
--
-- The shapes, in order:
--
--   1. a match routed to HENCE;
--   2. an expiry routed to LEST, with the revealing event re-offered;
--   3. a MAY that expires — routed to LEST, defaulting to FULFILLED;
--   4. a party mismatch and then a match;
--   5. an OR join where both sides breach at the same instant — both decide
--      (SEESAW: no tie is broken by position);
--   6. a barrier where member 1 satisfies its arm and is NOT released, and
--      member 2 releases the join;
--   7. a fork where each member's continuation runs on its own;
--   8. a barrier whose last completion comes after the ONCE … WITHIN, and
--      whose LEST is an explicit BREACH;
--   9. an OR whose LEFT side fulfils — both sides take the event (N17), then
--      the OR is Joined;
--  10. an obligation still pending when the events run out — Waiting;
--  11. a barrier with one member still pending when the events run out —
--      the member logs Waiting, the join logs nothing;
--  12. a prohibition violated, with a LEST and without one;
--  13. a PROVIDED that comes out false;
--  14. an action that does not match the pattern;
--  15. a barrier with a LEST whose member misses its own WITHIN — the
--      barrier's LEST runs once, via JoinFailed ToLest;
--  16. a barrier with no LEST whose MAY member lets its permission lapse —
--      JoinStalled;
--  17. a barrier with no LEST whose MUST member misses — JoinFailed ToBreach;
--  18. a barrier whose last completion comes after the ONCE … WITHIN, and
--      whose LEST is an obligation — the state layer's LEST looks at the
--      members' own completion again, marked Reoffered (R6/S3, 2026-09-19);
--      18b. the same with a fresh event at the completion's own stamp, which
--      no member reached and which stays unmarked;
--  19. an act before the window's opening edge (AFTER) — a nullity, logged
--      as EarlyAct and passed over; then the act in the window;
--  20. a record-shaped party (@Tenant OF "Alice"@): the key carries the
--      bearer's rendered NAME from the step where the machine had forced
--      its fields, and not before;
--  21. a MEANS-named party that misses its deadline with no LEST: the
--      machine never forces the party, so the key has neither ledger key
--      nor name, and carries the party AS WRITTEN instead (O1, 2026-09-19);
--
-- plus: the log-off path returns the same results as the log-on path, and
-- a directive with no regulative content logs nothing.
module DeonticStepSpec (spec) where

import qualified Data.Text as Text

import L4.API.VirtualFS (vfsFromList, checkWithImports)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.EvaluateLazy
  ( EvalDirectiveResult (..)
  , execEvalModuleWithDeonticLog
  , execEvalModuleWithEnv
  , prettyEvalDirectiveResult
  , resolveEvalConfig
  )
import L4.EvaluateLazy.DeonticStep
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Lts.List (renderStep)
import L4.Evaluate.ValueLazy (RBinOp (..))
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Syntax (DeonticModal (..))
import L4.TracePolicy (apiDefaultPolicy)

import Data.Foldable (for_)
import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

-- | Typecheck a one-module source and run its directives with the log on.
runLogged :: Text.Text -> IO [(EvalDirectiveResult, [DeonticStep])]
runLogged src = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  case checkWithImports (vfsFromList []) src of
    Left errs -> do
      expectationFailure ("typecheck failed: " <> show errs)
      pure []
    Right r -> do
      (_, results) <- execEvalModuleWithDeonticLog cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      pure results

-- | The same, log off.
runPlain :: Text.Text -> IO [EvalDirectiveResult]
runPlain src = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  case checkWithImports (vfsFromList []) src of
    Left errs -> do
      expectationFailure ("typecheck failed: " <> show errs)
      pure []
    Right r -> do
      (_, results) <- execEvalModuleWithEnv cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      pure results

-- | What a test pins about one step.
data Row = Row
  { bearer     :: Maybe Text.Text
  , activation :: Int
  , modal      :: Maybe DeonticModal
  , outcome    :: StepOutcome
  , scrutiny   :: Scrutiny
  , stamp      :: Maybe Rational   -- ^ the event's
  , clock      :: Maybe Rational
  , join       :: Maybe JoinProgress
  }
  deriving stock (Eq, Show)

row :: DeonticStep -> Row
row s = Row
  { bearer     = keyPrefix <$> ((.nkBearer) =<< s.dsNorm)
  , activation = maybe 0 (.nkActivation) s.dsNorm
  , modal      = (.nkModal) <$> s.dsNorm
  , outcome    = case s.dsOutcome of
      -- where a BREACH was written is pinned by its own cases
      Breached b -> Breached b {bsSite = Nothing}
      o          -> o
  , scrutiny   = s.dsScrutiny
  , stamp      = (.ekStamp) <$> s.dsEvent
  , clock      = s.dsClock
  , join       = s.dsJoin
  }

-- | The bearer is keyed exactly as the ledger keys it ('partyKeyWHNF'), and
-- for a constructor party that is its pretty layout, whose unforced fields
-- print as heap addresses (@Tenant OF &161\@main.l4@). The address is
-- deterministic within a run but not something to pin, so the rows keep
-- the text up to it and the EVERY tests assert distinctness separately.
keyPrefix :: Text.Text -> Text.Text
keyPrefix = Text.takeWhile (/= '&')

rawBearer :: DeonticStep -> Maybe Text.Text
rawBearer s = (.nkBearer) =<< s.dsNorm

-- | The bearer as the list writes it ('nkBearerName'): the forced value,
-- fields and all, rendered as "L4.Lts.Marking" renders a live norm's
-- party — so @Tenant OF "Alice"@, comparable by equality. Recorded only
-- once the party comparison has forced the fields; 'Nothing' before.
bearerName :: DeonticStep -> Maybe Text.Text
bearerName s = (.nkBearerName) =<< s.dsNorm

eventPartyName :: DeonticStep -> Maybe Text.Text
eventPartyName s = (.ekPartyName) =<< s.dsEvent

-- | The bearer as the rule WROTE it ('nkBearerSource'): the source form of
-- the @PARTY@ expression, rendered at arming without forcing anything.
bearerSource :: DeonticStep -> Maybe Text.Text
bearerSource s = (.nkBearerSource) =<< s.dsNorm

-- | The member's site and membership, for the EVERY shapes, so the tests can
-- say "one site, two bearers, two ordinals".
site :: DeonticStep -> Maybe SrcRange
site s = (.nkSite) =<< s.dsNorm

member :: DeonticStep -> Maybe MemberOf
member s = (.nkMember) =<< s.dsNorm

-- | Steps of the n-th directive.
stepsOf :: Int -> [(EvalDirectiveResult, [DeonticStep])] -> [DeonticStep]
stepsOf n rs = case drop n rs of
  ((_, ss) : _) -> ss
  []            -> []

-- Shared prologue: two parties, two actions.
prologue :: [Text.Text]
prologue =
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF"
  , "  deliver"
  , "  pay HAS amount IS A NUMBER"
  , ""
  ]

-- 1. match → HENCE
matchSrc :: Text.Text
matchSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 10"
  , "  HENCE PARTY Bob MUST pay 50 WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 2"
  , "  PARTY Bob DOES pay 50 AT 4"
  ]

-- 2. expiry → LEST, revealing event re-offered to the LEST and consumed there
expirySrc :: Text.Text
expirySrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 3"
  , "  LEST PARTY Alice MUST pay 100 WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES pay 100 AT 5"
  ]

-- 3. a MAY that expires: routed to LEST, which defaults to FULFILLED
maySrc :: Text.Text
maySrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MAY deliver WITHIN 3"
  , "  HENCE PARTY Bob MUST pay 50 WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Bob DOES pay 50 AT 5"
  ]

-- 4. party mismatch, then a match
mismatchSrc :: Text.Text
mismatchSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Bob DOES deliver AT 1"
  , "  PARTY Alice DOES deliver AT 2"
  ]

-- 5. an OR whose two sides both breach at the same instant: both decide the
--    compound's instant, and neither side is picked by position (SEESAW,
--    EVERY-EACH-QUANTIFIER-SPEC §6.1.2)
orSrc :: Text.Text
orSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  (PARTY Alice MUST deliver WITHIN 3)"
  , "  ROR (PARTY Bob MUST pay 50 WITHIN 3)"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES pay 1 AT 5"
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

-- 6. barrier: member 1 satisfies (NOT released), member 2 releases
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
  ]

-- 7. fork: each member's continuation runs on its own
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

-- 18. the fork whose second member never signs: the landlord's day-20
--     delivery reveals Bob's expiry, and his LEST is BREACH BY t
forkBreachSrc :: Text.Text
forkBreachSrc = Text.unlines $ everyPrologue <>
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
  , "  PARTY theLandlord DOES Deliver bob AT 20"
  ]

-- 18. the barrier at its outset: no event has been compared, so no
--     member's fields have been forced
barrierFreshSrc :: Text.Text
barrierFreshSrc = Text.unlines $ everyPrologue <>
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
  ]

-- 8. the join-line deadline: everyone signs, the last one after day 5
joinDeadlineSrc :: Text.Text
joinDeadlineSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`sign by day 5` MEANS"
  , "    EVERY Tenant t IN tenants"
  , "        MUST   Sign (EXACTLY t)"
  , "        WITHIN 14"
  , "        ONCE   ALL HAVE WITHIN 5"
  , "        HENCE  FULFILLED"
  , "        LEST   BREACH"
  , ""
  , "#TRACE `sign by day 5` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 1"
  , "  PARTY bob   DOES Sign bob   AT 9"
  ]

-- 9. an OR whose LEFT side fulfils: both alternatives take the event in
--    step (NORM-LOG-SPEC N17), then the OR is Joined, won on the left;
--    before N17 this was the RBinOp1 short-circuit, and the right side never
--    ran
orLeftSrc :: Text.Text
orLeftSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  (PARTY Alice MUST deliver WITHIN 3)"
  , "  ROR (PARTY Bob MUST pay 50 WITHIN 3)"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 1"
  ]

-- 9b. an OR whose left side is lost at 3 and dropped at 4, while the right
--     is live, and whose right side is lost at 10, revealed at 11
orBothLostSrc :: Text.Text
orBothLostSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  (PARTY Alice MUST deliver WITHIN 3)"
  , "  ROR (PARTY Bob MUST pay 50 WITHIN 10)"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES pay 1 AT 4"
  , "  PARTY Alice DOES pay 1 AT 11"
  ]

-- 10. the events run out with the obligation still pending
waitingSrc :: Text.Text
waitingSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Bob DOES deliver AT 1"
  ]

-- 22. a party written as a constructor that takes nothing, with no event yet
constantPartyWaitingSrc :: Text.Text
constantPartyWaitingSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  ]

-- 11. a barrier with one member still pending when the events run out
barrierWaitingSrc :: Text.Text
barrierWaitingSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`the tenancy` MEANS"
  , "    EVERY Tenant t IN tenants"
  , "        MUST   Sign (EXACTLY t)"
  , "        WITHIN 14"
  , "        ONCE   ALL HAVE"
  , "        HENCE  FULFILLED"
  , "        LEST   BREACH"
  , ""
  , "#TRACE `the tenancy` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 1"
  ]

-- 12. a prohibition violated: routed to LEST when there is one, else a breach
prohibitionSrc :: Text.Text
prohibitionSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST NOT deliver WITHIN 10"
  , "  LEST PARTY Alice MUST pay 100 WITHIN 10"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "d MEANS"
  , "  PARTY Alice MUST NOT deliver WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 2"
  , "  PARTY Alice DOES pay 100 AT 3"
  , ""
  , "#TRACE d AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 2"
  ]

-- 13. a PROVIDED that comes out false: the event is witnessed, the next matches
guardSrc :: Text.Text
guardSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST pay n PROVIDED n >= 50 WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES pay 10 AT 1"
  , "  PARTY Alice DOES pay 60 AT 2"
  ]

-- 14. the right party, the wrong action
actionMismatchSrc :: Text.Text
actionMismatchSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES pay 5 AT 1"
  , "  PARTY Alice DOES deliver AT 2"
  ]

-- 15. a barrier with a LEST: bob never signs, the landlord's event at 20
--     reveals his expiry; the barrier's LEST (an explicit BREACH) runs once
barrierFailSrc :: Text.Text
barrierFailSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`the tenancy` MEANS"
  , "    EVERY Tenant t IN tenants"
  , "        MUST   Sign (EXACTLY t)"
  , "        WITHIN 14"
  , "        ONCE   ALL HAVE"
  , "        HENCE  FULFILLED"
  , "        LEST   BREACH"
  , ""
  , "#TRACE `the tenancy` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 1"
  , "  PARTY theLandlord DOES Deliver theLandlord AT 20"
  ]

-- 16. a barrier with no LEST whose MAY member lets its permission lapse:
--     nothing was owed, the join can never fire
barrierStallSrc :: Text.Text
barrierStallSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`the resolution` MEANS"
  , "    EVERY Tenant t IN tenants"
  , "        MAY    Sign (EXACTLY t)"
  , "        WITHIN 14"
  , "        ONCE   ALL HAVE"
  , "        HENCE  FULFILLED"
  , ""
  , "#TRACE `the resolution` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 1"
  , "  PARTY theLandlord DOES Deliver theLandlord AT 20"
  ]

-- 17. a barrier with no LEST whose MUST member misses: the member's own
--     breach stands as the barrier's
barrierBreachSrc :: Text.Text
barrierBreachSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`the tenancy` MEANS"
  , "    EVERY Tenant t IN tenants"
  , "        MUST   Sign (EXACTLY t)"
  , "        WITHIN 14"
  , "        ONCE   ALL HAVE"
  , "        HENCE  FULFILLED"
  , ""
  , "#TRACE `the tenancy` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 1"
  , "  PARTY theLandlord DOES Deliver theLandlord AT 20"
  ]

-- 18. the join-line deadline missed, with a LEST that is an obligation: the
--     state layer's LEST is handed the members' stream from the first event
--     past the state deadline on (Machine's BarrierTrim, EVERY-EACH-QUANTIFIER-SPEC
--     §5.2, 2026-09-16); since 2026-09-19 (R6/S3) the log marks its second
--     look at a cell a member had looked at
joinLestSrc :: Text.Text
joinLestSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`sign by day 5` MEANS"
  , "    EVERY Tenant t IN tenants"
  , "        MUST   Sign t"
  , "        WITHIN 14"
  , "        ONCE   ALL HAVE WITHIN 5"
  , "        HENCE  FULFILLED"
  , "        LEST   (PARTY theLandlord MUST Deliver theLandlord WITHIN 10)"
  , ""
  , "#TRACE `sign by day 5` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 1"
  , "  PARTY bob   DOES Sign bob   AT 9"
  , "  PARTY theLandlord DOES Deliver theLandlord AT 12"
  ]

-- 18b. a member looks at the event that ends its own window, and the LEST
--      looks at it again; the landlord's Deliver, at the same stamp but after
--      it in the trace, no member reached, so the LEST's look at it is a first
--      look. This is the corner a stamp watermark ("re-offered up to the last
--      completion") would get wrong, and why the mark is by the cell the
--      member looked at rather than by stamp.
joinLestTieSrc :: Text.Text
joinLestTieSrc = Text.unlines $ everyPrologue <>
  [ "GIVEN t IS AN Actor"
  , "GIVETH A NUMBER"
  , "`quiet until` t MEANS IF t EQUALS alice THEN 3 ELSE 14"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`sign by day 5` MEANS"
  , "    EVERY Tenant t IN tenants"
  , "        SHANT  Sign t"
  , "        WITHIN (`quiet until` t)"
  , "        ONCE   ALL HAVE WITHIN 5"
  , "        HENCE  FULFILLED"
  , "        LEST   (PARTY theLandlord MUST Deliver theLandlord WITHIN 10)"
  , ""
  , "#TRACE `sign by day 5` AT 0 WITH"
  , "  PARTY bob   DOES Deliver bob AT 9"
  , "  PARTY theLandlord DOES Deliver theLandlord AT 9"
  ]

-- 19. the window's opening edge (EVERY-EACH-QUANTIFIER-SPEC §5.1.2, R-X6):
--     an act before the window opens is a nullity — logged, since 2026-09-17,
--     as EarlyAct carrying the opening; the obligation stands and the act in
--     the window is the match. The SHANT reads the same way: an early act
--     is not a violation.
earlyActSrc :: Text.Text
earlyActSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "  PARTY Alice MUST deliver AFTER 5 WITHIN 10"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "d MEANS"
  , "  PARTY Alice SHANT deliver AFTER 5 WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 2"
  , "  PARTY Alice DOES deliver AT 7"
  , ""
  , "#TRACE d AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 2"
  , "  PARTY Bob DOES deliver AT 16"
  ]

-- 21. a computed party — a MEANS name — that misses its deadline with no
--     LEST (the shape of ok/every/run-lest.l4's trace at :108). The expiry
--     is found from the event's stamp alone, before any party comparison,
--     and with no continuation to run there is no ResolveParty frame to
--     force the party in: the breach's own party cell is allocated as a
--     thunk and only peeked. The second trace has no events at all, so
--     the obligation logs Waiting before anything has looked at the party.
computedPartyBreachSrc :: Text.Text
computedPartyBreachSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`deliver by day 5` MEANS"
  , "    PARTY theLandlord MUST Deliver theLandlord WITHIN 5"
  , ""
  , "#TRACE `deliver by day 5` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 8"
  , ""
  , "#TRACE `deliver by day 5` AT 0 WITH"
  ]

-- 22. two declared BREACH sites that print alike, on two sides of a RAND
twoSitesSrc :: Text.Text
twoSitesSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "       (PARTY Alice MAY deliver WITHIN 10 HENCE BREACH BY Alice BECAUSE \"x\")"
  , "  RAND (PARTY Bob MAY deliver WITHIN 10 HENCE BREACH BY Bob BECAUSE \"x\")"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 1"
  , "  PARTY Bob DOES deliver AT 2"
  ]

-- 22''. a bare BREACH, and a BREACH BY a LIST, on two sides of a RAND
bareAndListSrc :: Text.Text
bareAndListSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS"
  , "       (PARTY Alice MAY deliver WITHIN 10 HENCE BREACH)"
  , "  RAND (PARTY Bob MAY deliver WITHIN 10 HENCE BREACH BY LIST Alice, Bob BECAUSE \"x\")"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 1"
  , "  PARTY Bob DOES deliver AT 2"
  ]

-- 22'. one declared BREACH site, run for each member of an EVERY ... UPON EACH
perMemberBreachSrc :: Text.Text
perMemberBreachSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`each` MEANS"
  , "    EVERY Tenant t IN tenants"
  , "        MAY    Sign (EXACTLY t)"
  , "        WITHIN 7"
  , "        UPON   EACH"
  , "        HENCE  BREACH BY theLandlord BECAUSE \"late\""
  , ""
  , "#TRACE `each` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 1"
  , "  PARTY bob DOES Sign bob AT 2"
  ]

-- Off-path proof: every fixture, both ways, same rendered result.
allSrcs :: [(String, Text.Text)]
allSrcs =
  [ ("match", matchSrc), ("expiry", expirySrc), ("may", maySrc), ("mismatch", mismatchSrc)
  , ("or", orSrc), ("barrier", barrierSrc), ("fork", forkSrc), ("join-deadline", joinDeadlineSrc)
  , ("or-left", orLeftSrc), ("waiting", waitingSrc), ("barrier-waiting", barrierWaitingSrc)
  , ("prohibition", prohibitionSrc), ("guard", guardSrc), ("action-mismatch", actionMismatchSrc)
  , ("barrier-fail", barrierFailSrc), ("barrier-stall", barrierStallSrc), ("barrier-breach", barrierBreachSrc)
  , ("join-lest", joinLestSrc), ("early-act", earlyActSrc)
  , ("barrier-fresh", barrierFreshSrc), ("fork-breach", forkBreachSrc)
  , ("computed-party-breach", computedPartyBreachSrc), ("constant-party-waiting", constantPartyWaitingSrc) ]

-- | The 'Breached' step an explicit @BREACH@ with no @BY@ logs.
bareBreach :: Row
bareBreach = Row Nothing 0 Nothing
  (Breached MkBreachSummary
    { bsBlame = Nothing, bsBlameName = Nothing, bsStamp = Nothing, bsDeadline = Nothing
    -- R-T3: one declared failure, naming nobody, its own anchor
    , bsFailures = [DeclaredSummary NobodyNamed Nothing False], bsAnchor = 0, bsSite = Nothing })
  NoEvent Nothing Nothing Nothing

spec :: Spec
spec = describe "the deontic step log (LTS-VISUALISER §4.3, P2b)" $ do

  it "1. a match is Consumed and routed to HENCE; the continuation is its own activation" $ do
    rs <- runLogged matchSrc
    map row (stepsOf 0 rs) `shouldBe`
      [ Row (Just "Alice") 1 (Just DMust) (Matched ToHence) Consumed (Just 2) (Just 2) Nothing
      , Row (Just "Bob")   1 (Just DMust) (Matched ToHence) Consumed (Just 4) (Just 4) Nothing
      ]
    -- two sites: the outer obligation and the HENCE are different clauses
    length (nubOrd (map site (stepsOf 0 rs))) `shouldBe` 2

  it "2. an expiry is WitnessedOnly, routed to LEST with the deadline; the LEST sees the event Reoffered" $ do
    rs <- runLogged expirySrc
    map row (stepsOf 0 rs) `shouldBe`
      [ Row (Just "Alice") 1 (Just DMust) (Expired ToLest 3) WitnessedOnly (Just 5) (Just 0) Nothing
      , Row (Just "Alice") 1 (Just DMust) (Matched ToHence) Reoffered     (Just 5) (Just 5) Nothing
      ]

  it "3. a MAY that expires routes to LEST (defaulting to FULFILLED); its HENCE never runs" $ do
    rs <- runLogged maySrc
    map row (stepsOf 0 rs) `shouldBe`
      [ Row (Just "Alice") 1 (Just DMay) (Expired ToLest 3) WitnessedOnly (Just 5) (Just 0) Nothing ]

  it "4. a party mismatch is WitnessedOnly and advances the clock; then the match" $ do
    rs <- runLogged mismatchSrc
    map row (stepsOf 0 rs) `shouldBe`
      [ Row (Just "Alice") 1 (Just DMust) PartyMismatch     WitnessedOnly (Just 1) (Just 1) Nothing
      , Row (Just "Alice") 1 (Just DMust) (Matched ToHence) Consumed      (Just 2) (Just 2) Nothing
      ]
    -- the mismatching event's party is reported
    map (\s -> (.ekParty) =<< s.dsEvent) (stepsOf 0 rs) `shouldBe` [Just "Bob", Just "Alice"]

  it "5. an OR whose sides breach at the same instant is Joined with both sides deciding" $ do
    rs <- runLogged orSrc
    let ss = stepsOf 0 rs
    -- With no LEST there is no continuation to force the party in, so the
    -- bearer is whatever the breach's own party cell holds; a nullary
    -- constructor is allocated as a value, so here it is known. (A computed
    -- party would report Nothing: the log peeks, it never forces.)
    map row ss `shouldBe`
      [ Row (Just "Alice") 1 (Just DMust) (Expired ToBreach 3) WitnessedOnly (Just 5) (Just 0) Nothing
      , Row (Just "Bob")   1 (Just DMust) (Expired ToBreach 3) WitnessedOnly (Just 5) (Just 0) Nothing
      , Row Nothing 0 Nothing
          (Joined ValROr MkJoinNote
            { jnResult   = JoinBreached MkBreachSummary
                { bsBlame = Just "Alice", bsBlameName = Just "Alice", bsStamp = Just 5, bsDeadline = Just 3
                -- R-T3: the compound names BOTH failures, left operand first;
                -- both missed 3, so both are decisive and the anchor is the
                -- first of them (SEESAW: a tie on kind, instant and
                -- observation falls to order, and decides nothing)
                , bsFailures = [MissedSummary (Just "Alice") "MUST deliver" 3, MissedSummary (Just "Bob") "MUST pay 50" 3]
                , bsAnchor = 0, bsSite = Nothing }
            , jnWinner   = Just BothSides
            , jnTieBreak = False
            -- what only the norm log writer fills in
            , jnRef = Nothing, jnOrigin = Nothing, jnEnclosing = [], jnEffective = Nothing, jnObserved = Nothing })
          NoEvent Nothing Nothing Nothing
      ]
    -- the two expiries are two different sites, one activation each
    length (nubOrd (map site (take 2 ss))) `shouldBe` 2

  it "6. a barrier: member 1 satisfies one arm and is NOT released; member 2 satisfies the last and the join releases" $ do
    rs <- runLogged barrierSrc
    let ss = stepsOf 0 rs
    -- A member's match hands control to the join's checkpoint sentinel, so
    -- a member that COMPLETES never logs a Waiting step of its own. (A
    -- member still pending when the stream runs out does — see 11.)
    map row ss `shouldBe`
      [ Row (Just "Tenant OF ") 1 (Just DMust) (Matched ToHence) Consumed (Just 1) (Just 1) (Just (MemberSatisfied 1 2))
      , Row (Just "Tenant OF ") 2 (Just DMust) PartyMismatch WitnessedOnly (Just 1) (Just 1) Nothing
      , Row (Just "Tenant OF ") 2 (Just DMust) (Matched ToHence) Consumed (Just 3) (Just 3) (Just (MemberSatisfied 2 2))
      , Row Nothing 1 (Just DMust) JoinReleased NoEvent Nothing (Just 3) Nothing
      , Row (Just "Landlord OF ") 1 (Just DMust) (Matched ToHence) Consumed (Just 6) (Just 6) Nothing
      ]
    -- the two members share one site, are two bearers, and two activations of it
    let members' = [ s | s <- ss, Just m <- [member s], isBarrier m.moJoin ]
    length (nubOrd (map site members')) `shouldBe` 1
    length (nubOrd (map rawBearer members')) `shouldBe` 2
    map (\s -> fmap (.moIndex) (member s)) members' `shouldBe` [Just 1, Just 2, Just 2]
    -- and the join's own step is keyed by a different site from the members'
    map site [ s | s <- ss, s.dsOutcome == JoinReleased ] `shouldNotBe` take 1 (map site members')

  it "7. a fork: each member's own continuation runs, independently" $ do
    rs <- runLogged forkSrc
    let ss = stepsOf 0 rs
    -- Alice's continuation (the landlord's first obligation) starts on her
    -- own act and runs without waiting for Bob — that is what "on its own"
    -- means — and the landlord's second obligation is a second activation
    -- of the same continuation site. The members run in step
    -- (smucclaw/l4-ide#1069), so the log goes event by event: every member
    -- looks at the event at 1 before any looks at the event at 2.
    map row ss `shouldBe`
      [ Row (Just "Tenant OF ") 1 (Just DMust) (Matched ToHence) Consumed (Just 1) (Just 1) (Just (ForkContinued 1 2))
      , Row (Just "Tenant OF ") 2 (Just DMust) PartyMismatch WitnessedOnly (Just 1) (Just 1) Nothing
      , Row (Just "Landlord OF ") 1 (Just DMust) (Matched ToHence) Consumed (Just 2) (Just 2) Nothing
      , Row (Just "Tenant OF ") 2 (Just DMust) PartyMismatch WitnessedOnly (Just 2) (Just 2) Nothing
      , Row (Just "Tenant OF ") 2 (Just DMust) (Matched ToHence) Consumed (Just 3) (Just 3) (Just (ForkContinued 2 2))
      , Row (Just "Landlord OF ") 2 (Just DMust) (Matched ToHence) Consumed (Just 4) (Just 4) Nothing
      , Row Nothing 0 Nothing (Joined ValRAnd MkJoinNote {jnResult = JoinFulfilled, jnWinner = Just BothSides, jnTieBreak = False, jnRef = Nothing, jnOrigin = Nothing, jnEnclosing = [], jnEffective = Nothing, jnObserved = Nothing}) NoEvent Nothing Nothing Nothing
      ]
    let members' = [ s | s <- ss, Just m <- [member s], m.moJoin == Fork ]
    length (nubOrd (map rawBearer members')) `shouldBe` 2
    -- a fork has no join step: nothing carries the join's site
    [ s | s <- ss, s.dsOutcome `elem` [JoinReleased, JoinFailed ToLest, JoinStalled] ] `shouldBe` []

  it "8. a join-line deadline that passes before every arm is satisfied; JoinExpired to LEST, whose BREACH is logged" $ do
    rs <- runLogged joinDeadlineSrc
    let ss = stepsOf 0 rs
    -- Bob signs at 9, after the group's deadline at 5: his member does not
    -- look at it (legalese/l4-ide#1274), and the join decides. The
    -- LEST is an explicit BREACH, and the log says so: without the last
    -- row, "JoinExpired ToLest" could as well have been a reparation.
    map row ss `shouldBe`
      [ Row (Just "Tenant OF ") 1 (Just DMust) (Matched ToHence) Consumed (Just 1) (Just 1) (Just (MemberSatisfied 1 2))
      , Row (Just "Tenant OF ") 2 (Just DMust) PartyMismatch WitnessedOnly (Just 1) (Just 1) Nothing
      , Row Nothing 1 (Just DMust) (JoinExpired ToLest 5) NoEvent Nothing (Just 9) Nothing
      , bareBreach
      ]

  it "9. an OR whose LEFT side fulfils: both sides take the event (N17), then it is Joined, won on the left" $ do
    rs <- runLogged orLeftSrc
    map row (stepsOf 0 rs) `shouldBe`
      [ Row (Just "Alice") 1 (Just DMust) (Matched ToHence) Consumed (Just 1) (Just 1) Nothing
      , Row (Just "Bob") 1 (Just DMust) PartyMismatch WitnessedOnly (Just 1) (Just 1) Nothing
      , Row Nothing 0 Nothing (Joined ValROr MkJoinNote {jnResult = JoinFulfilled, jnWinner = Just LeftSide, jnTieBreak = False, jnRef = Nothing, jnOrigin = Nothing, jnEnclosing = [], jnEffective = Nothing, jnObserved = Nothing}) NoEvent Nothing Nothing Nothing
      ]

  -- NORM-LOG-SPEC N17 (S2 build PR 3a, 2026-12-15)
  it "9b. an OR whose left side is lost and dropped, and whose right side is then lost too, is Joined breached, decided by the right" $ do
    rs <- runLogged orBothLostSrc
    [ (op, n.jnWinner, n.jnEffective)
      | s <- stepsOf 0 rs, Joined op n <- [s.dsOutcome], JoinBreached _ <- [n.jnResult] ]
      `shouldBe` [(ValROr, Just RightSide, Nothing)]

  it "10. the events run out with the obligation pending: Waiting, at the clock the last event advanced it to" $ do
    rs <- runLogged waitingSrc
    map row (stepsOf 0 rs) `shouldBe`
      [ Row (Just "Alice") 1 (Just DMust) PartyMismatch WitnessedOnly (Just 1) (Just 1) Nothing
      , Row (Just "Alice") 1 (Just DMust) Waiting NoEvent Nothing (Just 1) Nothing
      ]

  it "11. a barrier with a member still pending when the events run out: the member logs Waiting, the join logs nothing" $ do
    rs <- runLogged barrierWaitingSrc
    let ss = stepsOf 0 rs
    map row ss `shouldBe`
      [ Row (Just "Tenant OF ") 1 (Just DMust) (Matched ToHence) Consumed (Just 1) (Just 1) (Just (MemberSatisfied 1 2))
      , Row (Just "Tenant OF ") 2 (Just DMust) PartyMismatch WitnessedOnly (Just 1) (Just 1) Nothing
      , Row (Just "Tenant OF ") 2 (Just DMust) Waiting NoEvent Nothing (Just 1) Nothing
      ]
    -- the Waiting step is the member's, and says so
    fmap (isBarrier . (.moJoin)) (member (ss !! 2)) `shouldBe` Just True

  it "12. a prohibition violated is Consumed and routed to LEST, or to a breach when it has none" $ do
    rs <- runLogged prohibitionSrc
    map row (stepsOf 0 rs) `shouldBe`
      [ Row (Just "Alice") 1 (Just DMustNot) (Matched ToLest)  Consumed (Just 2) (Just 2) Nothing
      , Row (Just "Alice") 1 (Just DMust)    (Matched ToHence) Consumed (Just 3) (Just 3) Nothing
      ]
    map row (stepsOf 1 rs) `shouldBe`
      [ Row (Just "Alice") 1 (Just DMustNot) (Matched ToBreach) Consumed (Just 2) (Just 2) Nothing ]

  it "13. a PROVIDED that comes out false is WitnessedOnly and advances the clock; then the match" $ do
    rs <- runLogged guardSrc
    map row (stepsOf 0 rs) `shouldBe`
      [ Row (Just "Alice") 1 (Just DMust) GuardFailed       WitnessedOnly (Just 1) (Just 1) Nothing
      , Row (Just "Alice") 1 (Just DMust) (Matched ToHence) Consumed      (Just 2) (Just 2) Nothing
      ]

  it "14. an action that does not match the pattern is WitnessedOnly and advances the clock; then the match" $ do
    rs <- runLogged actionMismatchSrc
    map row (stepsOf 0 rs) `shouldBe`
      [ Row (Just "Alice") 1 (Just DMust) ActionMismatch    WitnessedOnly (Just 1) (Just 1) Nothing
      , Row (Just "Alice") 1 (Just DMust) (Matched ToHence) Consumed      (Just 2) (Just 2) Nothing
      ]
    -- the mismatching action is reported; its unforced field prints as a
    -- heap address, pinned by prefix as the bearer is
    map (\s -> keyPrefix <$> ((.ekAction) =<< s.dsEvent)) (stepsOf 0 rs) `shouldBe` [Just "pay OF ", Just "deliver"]

  it "15. a barrier with a LEST whose member misses: Expired ToLest reports the failure, JoinFailed ToLest runs the LEST once, and its BREACH is logged" $ do
    rs <- runLogged barrierFailSrc
    let ss = stepsOf 0 rs
    map row ss `shouldBe`
      [ Row (Just "Tenant OF ") 1 (Just DMust) (Matched ToHence) Consumed (Just 1) (Just 1) (Just (MemberSatisfied 1 2))
      , Row (Just "Tenant OF ") 2 (Just DMust) PartyMismatch WitnessedOnly (Just 1) (Just 1) Nothing
      , Row (Just "Tenant OF ") 2 (Just DMust) (Expired ToLest 14) WitnessedOnly (Just 20) (Just 1) Nothing
        -- clocked at the failing member's missed deadline, not at the stamp
        -- the miss was seen at: the barrier's LEST is armed at R-Q5's
        -- failure time (EVERY-EACH-QUANTIFIER-SPEC §5.2, 2026-09-16), and
        -- this row reads the clock the LEST is pushed with. Pinned from the
        -- runtime on 2026-09-17, when that change was rebased over this
        -- log; it read 20 before it.
      , Row Nothing 1 (Just DMust) (JoinFailed ToLest) NoEvent Nothing (Just 14) Nothing
      , bareBreach
      ]

  it "16. a barrier with no LEST whose MAY member lapses: Expired ToLest (defaulting to FULFILLED), then JoinStalled" $ do
    rs <- runLogged barrierStallSrc
    let ss = stepsOf 0 rs
    map row ss `shouldBe`
      [ Row (Just "Tenant OF ") 1 (Just DMay) (Matched ToHence) Consumed (Just 1) (Just 1) (Just (MemberSatisfied 1 2))
      , Row (Just "Tenant OF ") 2 (Just DMay) PartyMismatch WitnessedOnly (Just 1) (Just 1) Nothing
      , Row (Just "Tenant OF ") 2 (Just DMay) (Expired ToLest 14) WitnessedOnly (Just 20) (Just 1) Nothing
      , Row Nothing 1 (Just DMay) JoinStalled NoEvent Nothing Nothing Nothing
      ]

  it "17. a barrier with no LEST whose MUST member misses: Expired ToBreach, then JoinFailed ToBreach" $ do
    rs <- runLogged barrierBreachSrc
    let ss = stepsOf 0 rs
    map row ss `shouldBe`
      [ Row (Just "Tenant OF ") 1 (Just DMust) (Matched ToHence) Consumed (Just 1) (Just 1) (Just (MemberSatisfied 1 2))
      , Row (Just "Tenant OF ") 2 (Just DMust) PartyMismatch WitnessedOnly (Just 1) (Just 1) Nothing
      , Row (Just "Tenant OF ") 2 (Just DMust) (Expired ToBreach 14) WitnessedOnly (Just 20) (Just 1) Nothing
        -- clocked at the stamp the member's miss was seen at: the member's
        -- DeadlineMissed carries it (a breach is dated at the revealing
        -- event; §5.2 moved the LEST's clock, not this stamp — so this row
        -- and case 15's JoinFailed ToLest read different clocks since
        -- 2026-09-17)
      , Row Nothing 1 (Just DMust) (JoinFailed ToBreach) NoEvent Nothing (Just 20) Nothing
      ]

  it "18. a join-line deadline whose LEST is an obligation: the LEST is the first to look at the event that showed it, and then takes its own" $ do
    rs <- runLogged joinLestSrc
    let ss = stepsOf 0 rs
    -- Bob's Sign at 9 is the first event past the state deadline 5, so it
    -- is the head of the stream the LEST is handed. His member does not
    -- look at it (legalese/l4-ide#1274; until then he was the second to
    -- sign, and this was a second look at one event).
    map row ss `shouldBe`
      [ Row (Just "Tenant OF ") 1 (Just DMust) (Matched ToHence) Consumed (Just 1) (Just 1) (Just (MemberSatisfied 1 2))
      , Row (Just "Tenant OF ") 2 (Just DMust) PartyMismatch WitnessedOnly (Just 1) (Just 1) Nothing
      , Row Nothing 1 (Just DMust) (JoinExpired ToLest 5) NoEvent Nothing (Just 9) Nothing
      , Row (Just "Landlord OF ") 1 (Just DMust) PartyMismatch WitnessedOnly (Just 9) (Just 9) Nothing
      , Row (Just "Landlord OF ") 1 (Just DMust) (Matched ToHence) Consumed (Just 12) (Just 12) Nothing
      ]

  it "18b. an event a member did look at, because it ends that member's own window, is looked at again by the LEST, marked Reoffered (the state layer's mark, R6/S3); a fresh one at the same stamp is not: the mark is the cell, not the stamp" $ do
    rs <- runLogged joinLestTieSrc
    let ss = stepsOf 0 rs
    -- Alice was not to sign before day 3 was over, nor Bob before day 14,
    -- and the group's deadline is 5. The event at 9 ends Alice's window and
    -- shows that day 5 has passed. The landlord's Deliver, also at 9 but
    -- after it, no member reached: a first look.
    map row ss `shouldBe`
      [ Row (Just "Tenant OF ") 1 (Just DMustNot) (Expired ToHence 3) WitnessedOnly (Just 9) (Just 0) (Just (MemberSatisfied 1 2))
      , Row Nothing 1 (Just DMustNot) (JoinExpired ToLest 5) NoEvent Nothing (Just 9) Nothing
      , Row (Just "Landlord OF ") 1 (Just DMust) PartyMismatch Reoffered (Just 9) (Just 9) Nothing
      , Row (Just "Landlord OF ") 1 (Just DMust) (Matched ToHence) Consumed (Just 9) (Just 9) Nothing
      ]

  it "19. an act before the window opens is EarlyAct, WitnessedOnly, carrying the opening; the obligation stands, and the act in the window matches" $ do
    rs <- runLogged earlyActSrc
    -- MUST: the early act at 2 is a nullity (R-X6), logged with the
    -- opening at 5; the act at 7 is the match. Pinned from the runtime on
    -- 2026-09-17 (adversarial round 1 of the third rebase, S2): before it
    -- the early act logged nothing, and a what-if reading the log took
    -- the act as one no obligation in force had looked at.
    map row (stepsOf 0 rs) `shouldBe`
      [ Row (Just "Alice") 1 (Just DMust) (EarlyAct 5)      WitnessedOnly (Just 2) (Just 2) Nothing
      , Row (Just "Alice") 1 (Just DMust) (Matched ToHence) Consumed      (Just 7) (Just 7) Nothing
      ]
    -- SHANT: the early act is not a violation; the prohibition then runs
    -- its window [5, 15] out, revealed by Bob's event at 16 — kept, to HENCE
    map row (stepsOf 1 rs) `shouldBe`
      [ Row (Just "Alice") 1 (Just DMustNot) (EarlyAct 5)          WitnessedOnly (Just 2)  (Just 2) Nothing
      , Row (Just "Alice") 1 (Just DMustNot) (Expired ToHence 15)  WitnessedOnly (Just 16) (Just 2) Nothing
      ]

  it "20. a record-shaped party: the rendered name is recorded once the party comparison has forced the fields, not before" $ do
    -- With events (fixture 6's source): Alice's match, Bob's mismatch and
    -- Bob's match all lie past the party equality at Contract7, which
    -- forces the fields on both sides, so every member step names its
    -- bearer and its event's party in the list's own rendering. The
    -- expiry path (fixture 15's source) names the bearer at ResolveParty.
    rs <- runLogged barrierSrc
    let ss = stepsOf 0 rs
    map bearerName ss `shouldBe`
      [ Just "Tenant OF \"Alice\"", Just "Tenant OF \"Bob\"", Just "Tenant OF \"Bob\"", Nothing, Just "Landlord OF \"Ms Ng\"" ]
    map eventPartyName ss `shouldBe`
      [ Just "Tenant OF \"Alice\"", Just "Tenant OF \"Alice\"", Just "Tenant OF \"Bob\"", Nothing, Just "Landlord OF \"Ms Ng\"" ]
    -- the ledger key stays what it was: the same head, an unforced-field
    -- address after it. The two fields are two renderings, not one moved.
    map (fmap keyPrefix . rawBearer) ss `shouldBe`
      [ Just "Tenant OF ", Just "Tenant OF ", Just "Tenant OF ", Nothing, Just "Landlord OF " ]
    rs15 <- runLogged barrierFailSrc
    map bearerName (stepsOf 0 rs15) `shouldBe`
      [ Just "Tenant OF \"Alice\"", Just "Tenant OF \"Bob\"", Just "Tenant OF \"Bob\"", Nothing, Nothing ]
    -- Before any event: the roll call has forced each member to WHNF (the
    -- cast test needs the constructor) but nothing has looked at a field,
    -- so the key is the address form and the name is Nothing. The log
    -- did not force it for its own sake.
    fresh <- runLogged barrierFreshSrc
    let ws = stepsOf 0 fresh
    map (\ s -> s.dsOutcome) ws `shouldBe` [Waiting, Waiting]
    map bearerName ws `shouldBe` [Nothing, Nothing]
    map (fmap keyPrefix . rawBearer) ws `shouldBe` [Just "Tenant OF ", Just "Tenant OF "]
    -- A nullary constructor party renders the same both ways.
    rs1 <- runLogged matchSrc
    map bearerName (stepsOf 0 rs1) `shouldBe` [Just "Alice", Just "Bob"]
    -- A record-shaped blame: `LEST BREACH BY t` under a fork, where t is
    -- Bob. The breach's party cell is the member's own, forced by the roll
    -- call and the comparisons before it, so the summary names him in
    -- the list's rendering beside the ledger key.
    rsFork <- runLogged forkBreachSrc
    [ (fmap keyPrefix b.bsBlame, b.bsBlameName) | s <- stepsOf 0 rsFork, Breached b <- [s.dsOutcome] ]
      `shouldBe` [(Just "Tenant OF ", Just "Tenant OF \"Bob\"")]

  it "21. a MEANS-named party that misses with no LEST: no key, no name, the party as written — and the step says so" $ do
    rs <- runLogged computedPartyBreachSrc
    -- The breach: one step, Expired ToBreach, at the arming clock, revealed
    -- by the event at 8. The machine never looked at the party, so the two
    -- value renderings are Nothing; the written form is what there is.
    map (\ s -> (s.dsOutcome, rawBearer s, bearerName s, bearerSource s)) (stepsOf 0 rs) `shouldBe`
      [(Expired ToBreach 5, Nothing, Nothing, Just "theLandlord")]
    map renderStep (stepsOf 0 rs) `shouldBe`
      ["at 0: the event at 8; theLandlord (as written; not yet resolved) MUST — deadline 5 passed without the act; that is a breach"]
    -- No events: Waiting, before anything has looked at the party either.
    map (\ s -> (s.dsOutcome, rawBearer s, bearerName s, bearerSource s)) (stepsOf 1 rs) `shouldBe`
      [(Waiting, Nothing, Nothing, Just "theLandlord")]
    map renderStep (stepsOf 1 rs) `shouldBe`
      ["at —: theLandlord (as written; not yet resolved) MUST — no more events; still waiting"]
    -- A party written as a constructor that takes nothing is a value from the
    -- start, and an EVERY member arrives as a value: neither has a written
    -- form, its bearer being known already.
    rs1 <- runLogged matchSrc
    map bearerSource (stepsOf 0 rs1) `shouldBe` [Nothing, Nothing]
    fresh <- runLogged barrierFreshSrc
    map bearerSource (stepsOf 0 fresh) `shouldBe` [Nothing, Nothing]
    -- The written form is not a resolved party: where the machine did
    -- force it (the landlord's HENCE in fixture 6, matched at 6), the
    -- name is what the step prints, and the source sits unused beside it.
    rs6 <- runLogged barrierSrc
    map (\ s -> (bearerSource s, bearerName s)) (drop 4 (stepsOf 0 rs6)) `shouldBe`
      [(Just "theLandlord", Just "Landlord OF \"Ms Ng\"")]
    map renderStep (drop 4 (stepsOf 0 rs6)) `shouldBe`
      ["at 6: Landlord OF \"Ms Ng\" does Deliver OF … at 6; Landlord OF \"Ms Ng\" MUST — done; on to what follows"]

  it "23. a declared BREACH logs where it was written: two sites that print alike are two sites, and one site run for each member is one" $ do
    -- the sites of the BREACH expressions in the source, as (line, column)
    let written src = [ (ln, Text.length (fst (Text.breakOn "BREACH" l)) + 1) | (ln, l) <- zip [1 :: Int ..] (Text.lines src), Text.isInfixOf "BREACH" l ]
        sitesOf rs = [ (r.start.line, r.start.column) | s <- stepsOf 0 rs, Breached b <- [s.dsOutcome], Just r <- [b.bsSite] ]
    rs <- runLogged twoSitesSrc
    sitesOf rs `shouldBe` [ (fromIntegral ln, fromIntegral c) | (ln, c) <- written twoSitesSrc ]
    length (nubOrd (sitesOf rs)) `shouldBe` 2
    -- a bare BREACH and a BREACH BY LIST name their own places, the list's two failures one place
    rb <- runLogged bareAndListSrc
    sitesOf rb `shouldBe` [ (fromIntegral ln, fromIntegral c) | (ln, c) <- written bareAndListSrc ]
    length [ () | s <- stepsOf 0 rb, Breached b <- [s.dsOutcome], length b.bsFailures == 2 ] `shouldBe` 1
    -- one site, the HENCE of each member's obligation: the same place twice, and each member's own step before it
    rm <- runLogged perMemberBreachSrc
    let each = sitesOf rm
    length each `shouldBe` 2
    length (nubOrd each) `shouldBe` 1
    -- each declared by its own member's obligation: the step before it is that member's own
    let routedBy = [ rawBearer prev | (prev, now) <- zip (stepsOf 0 rm) (drop 1 (stepsOf 0 rm)), Breached _ <- [now.dsOutcome] ]
    length routedBy `shouldBe` 2
    length (nubOrd routedBy) `shouldBe` 2
    each `shouldBe` replicate 2 (case written perMemberBreachSrc of [(ln, c)] -> (fromIntegral ln, fromIntegral c); other -> error (show other))

  it "22. a party written as a constructor that takes nothing is known from the start, and keeps no written form" $ do
    -- before any event has looked at it: the environment holds the constructor
    -- evaluated, so arming reads its key off and the step names it. The name
    -- the party comparison records is still learned there, and the written form
    -- has no use once the key is known
    rs <- runLogged constantPartyWaitingSrc
    map (\ s -> (s.dsOutcome, rawBearer s, bearerName s, bearerSource s)) (stepsOf 0 rs) `shouldBe`
      [(Waiting, Just "Alice", Nothing, Nothing)]
    map renderStep (stepsOf 0 rs) `shouldBe`
      ["at —: Alice MUST — no more events; still waiting"]
    -- a party that is a name stays unknown until the machine looks at it
    rs' <- runLogged computedPartyBreachSrc
    map (\ s -> (rawBearer s, bearerSource s)) (stepsOf 1 rs') `shouldBe`
      [(Nothing, Just "theLandlord")]

  it "the log-off path is unchanged: every fixture renders the same result both ways" $
    for_ allSrcs \(name, src) -> do
      logged <- runLogged src
      plain  <- runPlain src
      (name, map (prettyEvalDirectiveResult . fst) logged) `shouldBe` (name, map prettyEvalDirectiveResult plain)

  it "a directive with nothing regulative logs nothing" $ do
    rs <- runLogged (Text.unlines ["#EVAL 1 PLUS 2"])
    map snd rs `shouldBe` [[]]
  where
    nubOrd :: Ord a => [a] -> [a]
    nubOrd = foldr (\x acc -> if x `elem` acc then acc else x : acc) []
