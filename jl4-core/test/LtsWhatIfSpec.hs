{-# LANGUAGE OverloadedRecordDot #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE PatternSynonyms #-}

-- | LTS-VISUALISER §2.4 / P2c: the enabled set in the REPLAY form.
--
-- Every verdict below is what the evaluator said when the hypothetical was
-- appended to the trace and the whole thing re-run. Nothing in
-- "L4.Lts.WhatIf" knows that a SHANT's act breaches or that a MAY's
-- expiry discharges; these tests pin that the replay reports it anyway.
--
--   1. MUST: the act discharges, the tick past the deadline breaches;
--   2. SHANT: the act breaches, the tick discharges — the polarity comes
--      from the machine;
--   3. MAY with a HENCE: the act advances to the HENCE, the tick discharges
--      (LEST defaulting to FULFILLED);
--   4. contracts.l4's aContract, one event in: the reparation shape binds
--      `price` and is listed Untried; the tick advances to the LEST;
--   5. a barrier of three: each member's act ADVANCES (the Awaiting counts
--      up) until the last, which discharges when the HENCE is FULFILLED;
--      the tick breaches;
--   6. a fork: each member's act advances its own continuation, and the
--      other members are untouched;
--   7. the partition helpers agree with the verdicts;
--   8. a tick that reveals no expiry is refused, not reported as an
--      advance: the deadline arithmetic is held to the machine's word;
--   9. a window with an opening edge (AFTER): the act "now" is passed over
--      as too early — the machine's word, read from its EarlyAct step —
--      and the tick past opening + WITHIN breaches, both before any event
--      (the WITHIN re-anchored on the opening) and after an early act (the
--      residual's due counted from the opening, not the clock);
--  11. a pattern that BINDS describes a SET of acts, and the what-if
--      answers for the set by replaying one act drawn from it: a binder
--      that IS the whole action (any act by the bearer), one in an
--      argument with no guard (any value), and one a PROVIDED guard names
--      (any value the guard accepts). A witness the contract passes over,
--      and a set no witness could be built for, stay refused — and say so
--      in their own words, not in the unforced-local one.
--  10. an action that NAMES a local the residual holds unforced — a member's
--      pattern-bound `amount` read through a fork's HENCE; a rule GIVEN no
--      event has compared yet — is refused before any replay, with the
--      what-if's own wording, never the evaluator's "not in scope"; and one
--      the residual HAS forced (a GIVEN under a projection) is read through
--      and tried. A WHERE local under a section is refused the same way and
--      named as the rule wrote it, not section-qualified;
--  16. a start, or the stamp of an event, that the file writes as a name is
--      worked out by the evaluator, so the clock stands where the machine
--      counts from and a deadline is dated on it; the reader that works
--      nothing out ('literalOnly') still reads the literal stamps alone;
--  17. an act is held to the step of the obligation it was built for, which
--      one rule used for two obligations writes at one place: the obligations
--      of a place are paired with their own steps, and an act has the last
--      reason its own obligation gave, not the first of the place;
--  19. an act that names an input of the rule, or a name the rule defines, is
--      read back and tried with its value where the reader works things out
--      ('closedIn', @l4 lts@ and @l4 explore@), and keeps the refusal of
--      10. where it works nothing out ('literalOnly').
module LtsWhatIfSpec (spec) where

import Data.Foldable (for_)
import Data.Maybe (listToMaybe)
import qualified Data.Text as Text

import L4.API.VirtualFS (vfsFromList, checkWithImports)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Evaluate.ValueLazy (NF (..))
import L4.EvaluateLazy (EvalDirectiveResult (..), EvalDirectiveValue (..), ReductionOutcome (..), resolveEvalConfig)
import L4.EvaluateLazy.DeonticStep (Branch (..), DeonticStep (..), NormKey (..), StepOutcome (..))
import L4.EvaluateLazy.Machine (emptyEnvironment, pattern ValFulfilled)
import L4.Lts.Marking
import L4.Lts.WhatIf
import L4.Print (prettyLayout)
import L4.Syntax (DeonticModal (..), getOriginal)
import L4.TracePolicy (apiDefaultPolicy)

import Data.Time (UTCTime (..), fromGregorian, secondsToDiffTime)
import Test.Hspec

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

-- | A rig over a one-module source, and its traces in order.
rigOf :: Text.Text -> IO (Maybe (Rig, [Trace]))
rigOf src = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  case checkWithImports (vfsFromList []) src of
    Left errs -> do
      expectationFailure ("typecheck failed: " <> show errs)
      pure Nothing
    Right r -> do
      let rig = MkRig {rigConfig = cfg, rigEntityInfo = r.tcdEntityInfo, rigEnv = emptyEnvironment, rigModule = r.tcdModule}
      pure (Just (rig, tracesOf r.tcdModule))

-- | The enabled set of the n-th trace.
enabledAt :: Int -> Text.Text -> IO EnabledSet
enabledAt n src = do
  mr <- rigOf src
  case mr of
    Nothing -> fail "no rig"
    Just (rig, traces) -> case drop n traces of
      (tr : _) -> enabledSet rig tr >>= maybe (fail "the position did not evaluate") pure
      []       -> fail ("no trace " <> show n)

-- | One row per outcome: what was tried, and what came of it.
data Row = Row Tried Said
  deriving stock (Eq, Show)

data Tried
  = ActOf Text.Text Text.Text Rational   -- ^ bearer, action, stamp
  | TickAt Rational [Text.Text]          -- ^ stamp, the bearers whose deadline it passes
  | CouldNot Text.Text Text.Text         -- ^ bearer, action: not instantiable
  deriving stock (Eq, Show)

data Said
  = Discharges
  | Breaches (Maybe Text.Text)
  | Advances [Text.Text]                  -- ^ the next marking, as placementText
  | Passed PassOver                       -- ^ nobody took it; why
  | Untriable
  deriving stock (Eq, Show)

row :: Outcome -> Row
row o = Row tried said
  where
    tried = case (o.ocCandidate.cdKind, o.ocCandidate.cdHypothetical) of
      (ActBy n, Right h)      -> ActOf (bearer n) n.lnAction h.hyAt
      (ActBy n, Left _)       -> CouldNot (bearer n) n.lnAction
      (TickPast _ ns, Right h) -> TickAt h.hyAt (map bearer ns)
      (TickPast d ns, Left _)  -> TickAt d (map bearer ns)
      (NoTick n, _)            -> CouldNot (bearer n) "(tick)"
    said = case o.ocVerdict of
      Discharging  -> Discharges
      Breaching b  -> Breaches b.blParty
      Advancing m  -> Advances (map placementText m)
      PassedOver p -> Passed p
      Untried _    -> Untriable
    bearer n = case n.lnBearer of
      KnownParty t    -> t
      UnforcedParty t -> t

prologue :: [Text.Text]
prologue =
  [ "DECLARE Person IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF"
  , "  deliver"
  , "  pay HAS amount IS A NUMBER"
  , ""
  ]

-- 1. MUST
mustSrc :: Text.Text
mustSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS PARTY Alice MUST deliver WITHIN 10 HENCE PARTY Bob MUST pay 50 WITHIN 5"
  , ""
  , "#TRACE c AT 0 WITH"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 3"
  ]

-- 2. SHANT, no LEST: the act is a breach, the expiry is a discharge
shantSrc :: Text.Text
shantSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS PARTY Alice SHANT deliver WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  ]

-- 3. MAY with a HENCE and no LEST
maySrc :: Text.Text
maySrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS PARTY Alice MAY deliver WITHIN 10 HENCE PARTY Bob MUST pay 50 WITHIN 5"
  , ""
  , "#TRACE c AT 0 WITH"
  ]

-- 4. jl4/examples/ok/contracts.l4's aContract, verbatim, one event in
aContractSrc :: Text.Text
aContractSrc = Text.unlines
  [ "DECLARE Person IS ONE OF B, S"
  , "DECLARE Action IS ONE OF"
  , "  delivery"
  , "  payment HAS amount IS A NUMBER"
  , "  foo"
  , ""
  , "aContract MEANS"
  , "  PARTY S"
  , "  MUST delivery"
  , "  WITHIN 3"
  , "  HENCE"
  , "    PARTY B"
  , "    MUST payment price PROVIDED price >= 20"
  , "    WITHIN 3"
  , "    HENCE (IF price = 20 THEN FULFILLED ELSE PARTY B MUST return WITHIN 10)"
  , "    LEST"
  , "      PARTY B"
  , "      MUST EXACTLY payment fine"
  , "      WITHIN 3"
  , "  WHERE"
  , "  fine MEANS 10"
  , ""
  , "#TRACE aContract AT 0 WITH"
  , "  PARTY S DOES delivery AT 2"
  ]

-- 11. the whole action is the binder: jl4/examples/ok/contracts.l4's
--     aContract at the file's own first #TRACE, where `return` names
--     nothing the file declares, so the pattern binds it and B doing
--     ANYTHING discharges the contract. No constructor wraps the binder, so
--     there is no declared type to read a value from; the witness is an act
--     the #TRACE itself writes ('authoredAct').
aReturnSrc :: Text.Text
aReturnSrc = Text.unlines
  [ "DECLARE Person IS ONE OF B, S"
  , "DECLARE Action IS ONE OF"
  , "  delivery"
  , "  payment HAS amount IS A NUMBER"
  , "  foo"
  , ""
  , "aContract MEANS"
  , "  PARTY S"
  , "  MUST delivery"
  , "  WITHIN 3"
  , "  HENCE"
  , "    PARTY B"
  , "    MUST payment price PROVIDED price >= 20"
  , "    WITHIN 3"
  , "    HENCE (IF price = 20 THEN FULFILLED ELSE PARTY B MUST return WITHIN 10)"
  , "    LEST"
  , "      PARTY B"
  , "      MUST EXACTLY payment fine"
  , "      WITHIN 3"
  , "  WHERE"
  , "  fine MEANS 10"
  , ""
  , "#TRACE aContract AT 0 WITH"
  , "  PARTY S DOES delivery AT 2"
  , "  PARTY B DOES payment 21 AT 4"
  , "  (WAITUNTIL 10)"
  ]

-- 11'. the same shape with nothing authored to draw a witness from: the set
--      is still named, and the refusal says plainly that nothing was tried.
aReturnFreshSrc :: Text.Text
aReturnFreshSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS PARTY Alice MUST whatever WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  ]

-- 12. an argument binder with no guard: `amount` is one of `pay`'s declared
--     fields, so its type is the type checker's own and the simplest value
--     of it is 0 — which the contract takes, because the rule binds the
--     amount and does not test it.
payAnySrc :: Text.Text
payAnySrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS PARTY Alice MUST pay amount WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  ]

-- 12'. the same, with a guard the witness does NOT satisfy. The witness is
--      the guard's own other side (20), and 20 is not MORE than 20, so the
--      contract passes it over — which confirms nothing about the set, and
--      is reported as untried rather than as the contract's answer for
--      every amount.
payOverSrc :: Text.Text
payOverSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS PARTY Alice MUST pay amount PROVIDED amount GREATER THAN 20 WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  ]

-- 12''. the same shape under a PROHIBITION. Doing an act the condition
--       accepts is what BREACHES a SHANT, so the refusal's last clause
--       cannot be the MUST's ("what would discharge it"); it is the
--       obligation's own question, which the modal decides ('outcomeWord').
shantOverSrc :: Text.Text
shantOverSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS PARTY Alice SHANT pay amount PROVIDED amount GREATER THAN 20 WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  ]

-- 12'''. a guard whose comparison is an APPLICATION rather than an
--        operator, and whose two argument places are DIFFERENT types. The
--        operand beside the binder is a STRING; `amount` is a NUMBER. The
--        guard route must not hand that back ('fitsType'), because the
--        replay does not type-check a hypothetical: an unchecked witness
--        surfaces either as the evaluator's internal error in the reader's
--        list or, silently, as the contract's answer for a value the
--        contract could never have been given. The fallback (0) is a
--        NUMBER, `sized OF 0, "big"` is true, and the act discharges.
payMistypedSrc :: Text.Text
payMistypedSrc = Text.unlines $ prologue <>
  [ "GIVEN n IS A NUMBER"
  , "      s IS A STRING"
  , "GIVETH A BOOLEAN"
  , "sized MEANS s EQUALS \"big\""
  , ""
  , "GIVETH DEONTIC Person Action"
  , "c MEANS PARTY Alice MUST pay amount PROVIDED sized OF amount, \"big\" WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  ]

-- 9. the window's opening edge: AFTER 5 WITHIN 10 is [5, 15]. Two
--    positions: before any event (the edges unforced, the WITHIN
--    re-anchored on the opening — R-X5 as amended) and after an early act
--    at 2 (the residual then holds the opening as 3-to-go and the due as
--    10-from-the-opening, EVERY-EACH-QUANTIFIER-SPEC §5.1.2).
afterSrc :: Text.Text
afterSrc = Text.unlines $ prologue <>
  [ "GIVETH DEONTIC Person Action"
  , "c MEANS PARTY Alice MUST deliver AFTER 5 WITHIN 10"
  , ""
  , "#TRACE c AT 0 WITH"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 2"
  ]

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
  , "carol       MEANS Tenant OF \"Carol\""
  , "tenants     MEANS LIST alice, bob, carol"
  , ""
  ]

-- 5. the barrier, HENCE FULFILLED, LEST BREACH
barrierSrc :: Text.Text
barrierSrc = Text.unlines $ everyPrologue <>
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
  , ""
  , "#TRACE `the tenancy` AT 0 WITH"
  , "  PARTY alice DOES Sign alice AT 1"
  , "  PARTY bob   DOES Sign bob   AT 2"
  ]

-- 6. the fork
forkSrc :: Text.Text
forkSrc = Text.unlines $ everyPrologue <>
  [ "GIVETH A DEONTIC Actor Action"
  , "`receipts` MEANS"
  , "    EVERY Tenant t IN tenants"
  , "        MUST   Sign (EXACTLY t)"
  , "        WITHIN 7"
  , "        UPON   EACH"
  , "        HENCE  (PARTY theLandlord MUST Deliver (EXACTLY t) WITHIN 5)"
  , ""
  , "#TRACE `receipts` AT 0 WITH"
  ]

-- 10. jl4/examples/ok/every/run-fork.l4's `receipts`, verbatim, at its
--     second trace: Alice paid at 1 and was not receipted; Bob paid at 3 and
--     was receipted at 4. Alice's receipt is still owed. Its `amount` is the
--     one her Pay bound — closed over by the HENCE, never compared (Bob's
--     receipt stopped at `t`), so unforced in the residual — and the replay
--     evaluates a hypothetical in the module's scope, where no `amount`
--     exists. Until 2026-09-19 that surfaced as "Internal error: amount is
--     not in scope" under "What could not be tried" (every-each round 2,
--     O2; the reader proxy's one actionable finding).
runForkSrc :: Text.Text
runForkSrc = Text.unlines
  [ "IMPORT prelude"
  , "DECLARE Actor IS ONE OF"
  , "    Landlord HAS name IS A STRING"
  , "    Tenant   HAS name IS A STRING"
  , "DECLARE Action IS ONE OF"
  , "    Pay     HAS payer  IS AN Actor, payee IS AN Actor, amount IS A NUMBER"
  , "    Receipt HAS issuer IS AN Actor, to    IS AN Actor, amount IS A NUMBER"
  , "theLandlord MEANS Landlord OF \"Ms Ng\""
  , "alice       MEANS Tenant OF \"Alice\""
  , "bob         MEANS Tenant OF \"Bob\""
  , "everyone MEANS LIST alice, bob, theLandlord"
  , "GIVETH A DEONTIC Actor Action"
  , "`receipts` MEANS"
  , "    EVERY Tenant t IN everyone"
  , "        MUST   Pay t theLandlord amount"
  , "        WITHIN 7"
  , "        UPON   EACH"
  , "        HENCE  (PARTY theLandlord"
  , "                    MUST   Receipt theLandlord t amount"
  , "                    WITHIN 5)"
  , "        LEST   BREACH BY t"
  , ""
  , "#TRACE `receipts` AT 0 WITH"
  , "  PARTY alice DOES Pay alice theLandlord 100 AT 1"
  , "  PARTY bob   DOES Pay bob   theLandlord 200 AT 3"
  , "  PARTY theLandlord DOES Receipt theLandlord bob 200 AT 4"
  ]

-- 10'. jl4/examples/ok/regulative-reference-expressions.l4's cases (1) and
--      (2), verbatim. A rule GIVEN is a local the obligation closed over,
--      like a pattern's binding; whether the what-if can read it is whether
--      the residual has forced it. `price` at the outset: no event has
--      compared `price PLUS 50`, so it is unforced and the act is refused.
--      `p` one mismatched event in: the comparison forced `p's landlord`,
--      so `p` is read through as `Person OF Tenant, Landlord` — under the
--      projection, which the first cut of `reifyExpr` did not look under —
--      and the act is tried and discharges.
givenSrc :: Text.Text
givenSrc = Text.unlines
  [ "DECLARE Thing IS ONE OF Widget, Gadget"
  , "DECLARE Actor IS ONE OF Landlord, Tenant"
  , "DECLARE Person HAS who IS AN Actor"
  , "                   landlord IS AN Actor"
  , "DECLARE Action IS ONE OF"
  , "    pay HAS `how much` IS A NUMBER"
  , "    Deliver HAS sender IS AN Actor"
  , "                recipient IS AN Actor"
  , "                what IS A Thing"
  , ""
  , "GIVEN price IS A NUMBER"
  , "GIVETH A DEONTIC Actor Action"
  , "`arithmetic operand` MEANS"
  , "    PARTY Tenant MUST pay (price PLUS 50) WITHIN 10 HENCE FULFILLED LEST BREACH"
  , ""
  , "GIVEN p IS A Person"
  , "      what IS A Thing"
  , "GIVETH A DEONTIC Actor Action"
  , "`projection operand` MEANS"
  , "    PARTY Tenant MUST Deliver Tenant (p's landlord) what WITHIN 10 HENCE FULFILLED LEST BREACH"
  , ""
  , "#TRACE `arithmetic operand` 100 AT 0 WITH"
  , ""
  , "#TRACE `projection operand` (Person Tenant Landlord) Widget AT 0 WITH"
  , "    PARTY Tenant DOES Deliver Tenant Tenant Widget AT 1"
  ]

-- 10''. A WHERE local under a section. `y` is fixed by the rule, not by
--       the event, but the residual holds it unforced at the outset, so the
--       what-if cannot supply it either and refuses as it does a GIVEN. The
--       resolver spells a local declared under `§ inner` as `inner.y`; the
--       refusal must spell it as the action beside it does.
whereSrc :: Text.Text
whereSrc = Text.unlines
  [ "DECLARE Actor IS ONE OF Alice, Bob"
  , "DECLARE Action IS ONE OF pay HAS amt IS A NUMBER"
  , ""
  , "§ inner"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "c1 MEANS"
  , "  PARTY Alice"
  , "  MUST pay (y PLUS 1)"
  , "  WITHIN 10"
  , "  WHERE y MEANS 41"
  , ""
  , "#TRACE c1 AT 0 WITH"
  , ""
  , "#TRACE c1 AT 0 WITH"
  , "  PARTY Alice DOES pay OF 42 AT 1"
  ]

-- 16. a start and a stamp written as names
namedClockSrc :: Text.Text
namedClockSrc = Text.unlines $ prologue <>
  [ "GIVETH A NUMBER"
  , "start MEANS 5"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "c MEANS PARTY Alice MUST deliver WITHIN 7"
  , ""
  , "-- the start is a name whose value is 5"
  , "#TRACE c AT start WITH"
  , ""
  , "-- the contract is done at 1, and the last event is stamped by a name whose value is 5"
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES deliver AT 1"
  , "  PARTY Alice DOES deliver AT start"
  ]

-- 18. the order of a trace's events (legalese/l4-ide#1348): names, a WAITUNTIL
--     written after a later event, a contract that ended before its last event
stampsSrc :: Text.Text
stampsSrc = Text.unlines $ prologue <>
  [ "GIVETH A NUMBER"
  , "five MEANS 5"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "c MEANS PARTY Alice MUST deliver WITHIN 10"
  , ""
  , "-- a name, then an event before it, then a WAITUNTIL before both"
  , "#TRACE c AT 0 WITH"
  , "  PARTY Bob DOES deliver AT five"
  , "  PARTY Bob DOES deliver AT 3"
  , "  WAITUNTIL 2"
  , ""
  , "-- the contract is breached by the WAITUNTIL, and an earlier event is written after it"
  , "#TRACE c AT 0 WITH"
  , "  WAITUNTIL 12"
  , "  PARTY Alice DOES deliver AT 5"
  ]

-- 17. one rule, used for two obligations: both are written at one place
sharedRuleSrc :: Text.Text
sharedRuleSrc = Text.unlines $ prologue <>
  [ "GIVEN who IS A Person"
  , "GIVETH DEONTIC Person Action"
  , "guarded who MEANS PARTY who MUST pay 5 PROVIDED 1 > 2 WITHIN 7"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "c MEANS (guarded Alice) RAND (guarded Bob)"
  , ""
  , "#TRACE c AT 0 WITH"
  ]

-- 17. the same rule, each use with an amount of its own, and an event that
--     neither takes: the steps hold a reason for that event and, beside it,
--     the reason each obligation had for the trace's own
sharedRuleEventSrc :: Text.Text
sharedRuleEventSrc = Text.unlines $ prologue <>
  [ "GIVEN who IS A Person"
  , "      sum IS A NUMBER"
  , "      least IS A NUMBER"
  , "GIVETH DEONTIC Person Action"
  , "sized who sum least MEANS PARTY who MUST pay (EXACTLY sum) PROVIDED least > 9 WITHIN 10"
  , ""
  , "GIVETH DEONTIC Person Action"
  , "c MEANS (sized Alice 7 3) RAND (sized Alice 9 4)"
  , ""
  , "#TRACE c AT 0 WITH"
  , "  PARTY Alice DOES pay 1 AT 1"
  ]

-- 8'. two groups, one of them over already with no member waiting, the other still waiting: the
--     smokers' permission lapsed at 5 and their group's next step can never begin, and Carol and Dave
--     still owe a signature by 6. A tick onto 6 does nothing to the signers' group, and the verdict
--     the smokers' group gave is not the signers' end
twoGroupsSrc :: Text.Text
twoGroupsSrc = Text.unlines
  [ "DECLARE Actor  IS ONE OF Alice, Bob, Carol, Dave"
  , "DECLARE Action IS ONE OF smoke, sign"
  , ""
  , "smokers MEANS LIST Alice, Bob"
  , "signers MEANS LIST Carol, Dave"
  , ""
  , "GIVETH A DEONTIC Actor Action"
  , "`two groups` MEANS"
  , "        (EVERY t IN smokers MAY smoke WITHIN 6 ONCE ALL HAVE WITHIN 4)"
  , "  RAND  (EVERY s IN signers MUST sign WITHIN 6 ONCE ALL HAVE WITHIN 9)"
  , ""
  , "#TRACE `two groups` AT 0 WITH"
  , "    WAITUNTIL 5"
  ]

-- 17. a breach that leaves a duty running: bob's deadline passes and breaches the RAND at once, and alice's
--     duty is carried past the breach
carriedSrc :: Text.Text
carriedSrc = Text.unlines
  [ "DECLARE Person IS ONE OF alice, bob"
  , "DECLARE Step IS ONE OF stop"
  , ""
  , "GIVETH A DEONTIC Person Step"
  , "c MEANS"
  , "       (PARTY alice MUST stop WITHIN 5 LEST BREACH BY alice)"
  , "  RAND (PARTY bob MUST stop WITHIN 3 LEST BREACH BECAUSE \"late\")"
  , ""
  , "#TRACE c AT 0 WITH"
  ]

-- 17. a use of a rule beside a lost ROR side: carol's act loses the left side,
--     where dave's duty goes on running (the position carries it), and erin's
--     use of the same rule is live on the right. The place of `duty` holds two
--     waiting steps and one obligation in force
sharedRuleLostSideSrc :: Text.Text
sharedRuleLostSideSrc = Text.unlines
  [ "DECLARE Person IS ONE OF alice, carol, dave, erin"
  , "DECLARE Step IS ONE OF go, stop"
  , ""
  , "GIVEN p IS A Person"
  , "GIVETH A DEONTIC Person Step"
  , "duty p MEANS PARTY p MUST stop WITHIN 5 HENCE FULFILLED LEST BREACH BY p"
  , ""
  , "GIVETH A DEONTIC Person Step"
  , "stale MEANS"
  , "       ((PARTY carol MAY go WITHIN 10 HENCE BREACH BY carol) RAND (duty dave))"
  , "  ROR  ((duty erin) RAND (PARTY alice MAY go WITHIN 10 HENCE BREACH BY alice))"
  , ""
  , "#TRACE stale AT 0 WITH"
  ]

spec :: Spec
spec = describe "LTS-VISUALISER §2.4 / P2c: the enabled set by replay" $ do

  it "1. MUST at the start: the act discharges into the HENCE, the tick past 10 breaches" $ do
    es <- enabledAt 0 mustSrc
    es.esPosition.posClock `shouldBe` 0
    map row es.esOutcomes `shouldBe`
      [ Row (ActOf "Alice" "deliver" 0) (Advances ["in effect: Bob MUST pay 50 WITHIN 5"])
      , Row (TickAt 11 ["Alice"]) (Breaches (Just "Alice")) ]

  it "1'. MUST one event in: the clock is the last stamp, Bob's act discharges, the tick past 3+5 breaches" $ do
    es <- enabledAt 1 mustSrc
    es.esPosition.posClock `shouldBe` 3
    map row es.esOutcomes `shouldBe`
      [ Row (ActOf "Bob" "pay 50" 3) Discharges
      , Row (TickAt 9 ["Bob"]) (Breaches (Just "Bob")) ]

  it "2. SHANT: the act BREACHES and the tick DISCHARGES — the machine's routing, not this module's" $ do
    es <- enabledAt 0 shantSrc
    map row es.esOutcomes `shouldBe`
      [ Row (ActOf "Alice" "deliver" 0) (Breaches (Just "Alice"))
      , Row (TickAt 11 ["Alice"]) Discharges ]

  it "3. MAY: the act advances into the HENCE, the tick discharges (LEST defaults to FULFILLED)" $ do
    es <- enabledAt 0 maySrc
    map row es.esOutcomes `shouldBe`
      [ Row (ActOf "Alice" "deliver" 0) (Advances ["in effect: Bob MUST pay 50 WITHIN 5"])
      , Row (TickAt 11 ["Alice"]) Discharges ]

  it "4/13. aContract one event in: `payment price PROVIDED price >= 20` is tried with the guard's own threshold and DISCHARGES; the tick advances to the LEST" $ do
    -- Until 2026-09-21 the first row was `CouldNot "B" "payment price"`,
    -- Untriable, "the action binds `price`, which the what-if cannot
    -- choose" — the tier-3 half of LTS-VISUALISER §7.7 point 2. The
    -- witness is the guard's other side, 20; the HENCE is
    -- `IF price = 20 THEN FULFILLED`, so it discharges.
    es <- enabledAt 0 aContractSrc
    es.esPosition.posClock `shouldBe` 2
    map row es.esOutcomes `shouldBe`
      [ Row (ActOf "B" "payment price" 2) Discharges
      -- the source writes EXACTLY, so the deontic printer keeps it, in its own
      -- bracketed form — the same form `l4 run`'s DEONTIC print uses. The
      -- LEST's WITHIN 3 counts from the missed deadline (5), not from the
      -- tick that revealed the miss (6): EVERY-EACH-QUANTIFIER-SPEC §5.2,
      -- 2026-09-16, so one unit has run by the time it is listed. Pinned
      -- from the runtime on 2026-09-17, when that change was rebased over
      -- this module; it read WITHIN 3 before it.
      , Row (TickAt 6 ["B"]) (Advances ["in effect: B MUST (EXACTLY (payment OF fine)) WITHIN 2"]) ]
    case es.esOutcomes of
      (o : _) -> case o.ocCandidate.cdBound of
        Just b -> do
          b.baScope `shouldBe` BoundArgument
          map (prettyLayout . getOriginal) b.baBinders `shouldBe` ["price"]
          -- the guard is printed as the rule wrote it, and it is what
          -- narrows the set
          b.baGuard `shouldBe` Just "price AT LEAST 20"
          -- the witness is the guard's own other side, not a value invented here
          fmap (map (prettyLayout . snd)) b.baWitness `shouldBe` Right ["20"]
          -- and the act that was replayed carries it
          fmap (prettyLayout . (.hyAction)) o.ocCandidate.cdHypothetical `shouldBe` Right "payment OF 20"
        Nothing -> expectationFailure "expected a bound act"
      []      -> expectationFailure "no outcomes"

  it "11. the whole action is the binder: B does ANYTHING and the contract is fulfilled, checked on an act the #TRACE itself writes" $ do
    es <- enabledAt 0 aReturnSrc
    es.esPosition.posClock `shouldBe` 10
    map row es.esOutcomes `shouldBe`
      [ Row (ActOf "B" "return" 10) Discharges
      , Row (TickAt 15 ["B"]) (Breaches (Just "B")) ]
    case es.esOutcomes of
      (o : _) -> case o.ocCandidate.cdBound of
        Just b -> do
          b.baScope `shouldBe` BoundWholeAction
          b.baGuard `shouldBe` Nothing
          map (prettyLayout . getOriginal) b.baBinders `shouldBe` ["return"]
          -- `delivery` is the first act the #TRACE writes; the what-if did
          -- not invent it, and the replay is what says it discharges
          fmap (map (prettyLayout . snd)) b.baWitness `shouldBe` Right ["delivery"]
        Nothing -> expectationFailure "expected a bound act"
      []      -> expectationFailure "no outcomes"

  it "11'. a whole-action binder with nothing authored to try: the set is named, the refusal says nothing was replayed, and it is not the unforced-local sentence" $ do
    es <- enabledAt 0 aReturnFreshSrc
    map row es.esOutcomes `shouldBe`
      [ Row (CouldNot "Alice" "whatever") Untriable
      , Row (TickAt 11 ["Alice"]) (Breaches (Just "Alice")) ]
    case es.esOutcomes of
      (o : _) -> do
        o.ocCandidate.cdHypothetical `shouldBe`
          Left "the rule binds `whatever`, so any act by this party would match this obligation; no witness could be built to check that (this #TRACE writes no act of its own to try), so nothing was replayed"
        o.ocSteps `shouldBe` []
      [] -> expectationFailure "no outcomes"

  it "12. an argument binder with no guard: any amount counts, checked with the simplest value of its declared type" $ do
    es <- enabledAt 0 payAnySrc
    map row es.esOutcomes `shouldBe`
      [ Row (ActOf "Alice" "pay amount" 0) Discharges
      , Row (TickAt 11 ["Alice"]) (Breaches (Just "Alice")) ]
    case es.esOutcomes of
      (o : _) -> case o.ocCandidate.cdBound of
        Just b -> do
          b.baScope `shouldBe` BoundArgument
          b.baGuard `shouldBe` Nothing
          fmap (map (prettyLayout . snd)) b.baWitness `shouldBe` Right ["0"]
        Nothing -> expectationFailure "expected a bound act"
      [] -> expectationFailure "no outcomes"

  it "12'. a guard the witness does not satisfy: the pass-over is reported as untried, not as the contract's answer for every amount" $ do
    es <- enabledAt 0 payOverSrc
    map row es.esOutcomes `shouldBe`
      [ Row (ActOf "Alice" "pay amount" 0) Untriable
      , Row (TickAt 11 ["Alice"]) (Breaches (Just "Alice")) ]
    case es.esOutcomes of
      (o : _) -> do
        -- the bare replay still says what the machine said; only the
        -- verdict is held back, because one value proves nothing about the rest
        o.ocVerdict `shouldBe`
          Untried "the rule binds `amount`, which the condition amount GREATER THAN 20 tests; the one value tried, `amount` = 20, was passed over, so what would discharge it is not confirmed here"
      [] -> expectationFailure "no outcomes"

  it "12''. the same guard under a SHANT: the refusal asks what would BREACH it, not what would discharge it" $ do
    -- Until 2026-09-21 this sentence was the MUST's for every modal, so a
    -- prohibition's reader was told the opposite of what the rule does:
    -- an act clearing the threshold breaches this rule, it does not
    -- discharge it. Live on doc/reference/regulative/shant-example.l4's
    -- own `debt restriction` when it was found.
    es <- enabledAt 0 shantOverSrc
    case es.esOutcomes of
      (o : _) ->
        o.ocVerdict `shouldBe`
          Untried "the rule binds `amount`, which the condition amount GREATER THAN 20 tests; the one value tried, `amount` = 20, was passed over, so what would breach it is not confirmed here"
      [] -> expectationFailure "no outcomes"

  it "12'''. a guard application whose other argument is a different type: the witness falls to the declared type, not to the guard's string" $ do
    es <- enabledAt 0 payMistypedSrc
    map row es.esOutcomes `shouldBe`
      [ Row (ActOf "Alice" "pay amount" 0) Discharges
      , Row (TickAt 11 ["Alice"]) (Breaches (Just "Alice")) ]
    case es.esOutcomes of
      (o : _) -> case o.ocCandidate.cdBound of
        Just b -> do
          -- NOT "big": route 1 read the guard's shape, route 1's value did
          -- not fit `amount`'s declared NUMBER, so route 2 supplied 0
          fmap (map (prettyLayout . snd)) b.baWitness `shouldBe` Right ["0"]
          fmap (prettyLayout . (.hyAction)) o.ocCandidate.cdHypothetical `shouldBe` Right "pay OF 0"
        Nothing -> expectationFailure "expected a bound act"
      [] -> expectationFailure "no outcomes"

  it "5. a barrier of three, nobody acted: each member's act ADVANCES to 1 of 3; the tick breaches" $ do
    es <- enabledAt 0 barrierSrc
    let blocked n = "continuation blocked: " <> n <> " of 3 have acted (ONCE ALL HAVE)"
        member who = "in effect: Tenant OF \"" <> who <> "\" MUST Sign (EXACTLY t) WITHIN 14 (member of a barrier of 3)"
    map row es.esOutcomes `shouldBe`
      [ Row (ActOf "Tenant OF \"Alice\"" "Sign (EXACTLY t)" 0) (Advances [member "Bob", member "Carol", blocked "1"])
      , Row (ActOf "Tenant OF \"Bob\"" "Sign (EXACTLY t)" 0) (Advances [member "Alice", member "Carol", blocked "1"])
      , Row (ActOf "Tenant OF \"Carol\"" "Sign (EXACTLY t)" 0) (Advances [member "Alice", member "Bob", blocked "1"])
      , Row (TickAt 15 ["Tenant OF \"Alice\"", "Tenant OF \"Bob\"", "Tenant OF \"Carol\""]) (Breaches Nothing) ]

  it "5'. a barrier of three, two acted: the last member's act DISCHARGES; the tick breaches" $ do
    es <- enabledAt 1 barrierSrc
    es.esPosition.posClock `shouldBe` 2
    map placementText es.esPosition.posMarking `shouldBe`
      [ "in effect: Tenant OF \"Carol\" MUST Sign (EXACTLY t) WITHIN 12 (member of a barrier of 3)"
      , "continuation blocked: 2 of 3 have acted (ONCE ALL HAVE)" ]
    map row es.esOutcomes `shouldBe`
      [ Row (ActOf "Tenant OF \"Carol\"" "Sign (EXACTLY t)" 2) Discharges
      , Row (TickAt 15 ["Tenant OF \"Carol\""]) (Breaches Nothing) ]

  it "6. a fork: each member's act advances its OWN continuation and leaves the others waiting" $ do
    es <- enabledAt 0 forkSrc
    let waiting who n = "in effect: Tenant OF \"" <> who <> "\" MUST Sign (EXACTLY t) WITHIN " <> n <> " (member of a fork of 3)"
        delivery = "in effect: theLandlord MUST Deliver (EXACTLY t) WITHIN 5"
    map row es.esOutcomes `shouldBe`
      [ Row (ActOf "Tenant OF \"Alice\"" "Sign (EXACTLY t)" 0) (Advances [delivery, waiting "Bob" "7", waiting "Carol" "7"])
      , Row (ActOf "Tenant OF \"Bob\"" "Sign (EXACTLY t)" 0) (Advances [waiting "Alice" "7", delivery, waiting "Carol" "7"])
      , Row (ActOf "Tenant OF \"Carol\"" "Sign (EXACTLY t)" 0) (Advances [waiting "Alice" "7", waiting "Bob" "7", delivery])
      , Row (TickAt 8 ["Tenant OF \"Alice\"", "Tenant OF \"Bob\"", "Tenant OF \"Carol\""]) (Breaches (Just "Tenant OF \"Alice\"")) ]

  it "7. the partition helpers agree with the verdicts" $ do
    es <- enabledAt 0 barrierSrc
    length (discharging es) `shouldBe` 0
    length (breaching es) `shouldBe` 1
    length (advancing es) `shouldBe` 3
    length (untried es) `shouldBe` 0
    es' <- enabledAt 1 barrierSrc
    length (discharging es') `shouldBe` 1
    length (breaching es') `shouldBe` 1

  it "the steps an outcome carries are the hypothetical's own, past the position's" $ do
    es <- enabledAt 1 mustSrc
    case es.esOutcomes of
      (o : _) -> do
        length es.esPosition.posSteps `shouldBe` 2   -- Alice matched, Bob waiting
        map (.dsOutcome) o.ocSteps `shouldBe` [Matched ToHence]
      [] -> expectationFailure "no outcomes"

  it "8. a tick landing ON the deadline (what an anchor one unit low would produce) is Untried, naming deadlineOf; one past it breaches" $ do
    mr <- rigOf mustSrc
    (rig, tr) <- case mr of
      Just (rig, tr : _) -> pure (rig, tr)
      _ -> fail "no rig"
    pos <- position rig tr >>= maybe (fail "no position") pure
    cands <- candidatesOf rig tr pos
    tick <- case [ c | c@MkCandidate {cdKind = TickPast 10 _} <- cands ] of
      (c : _) -> pure c
      []      -> fail "no tick candidate at 10"
    -- as computed: one past the deadline, and the machine expires it
    good <- tryCandidate rig tr pos tick
    row good `shouldBe` Row (TickAt 11 ["Alice"]) (Breaches (Just "Alice"))
    -- forced one unit short: the machine treats a stamp AT the deadline as
    -- timely, so nothing expires, and the guard says so instead of Advancing
    bad <- tryCandidate rig tr pos tick {cdHypothetical = Right (Tick 10)}
    case bad.ocVerdict of
      Untried why -> why `shouldBe` "the tick to 10 past the deadline computed as 10 revealed no expiry: deadlineOf's arithmetic did not agree with the machine"
      other -> expectationFailure ("expected Untried, got " <> show other)
    -- and without the guard it would have read as a plain advance
    (raw, _) <- whatIf rig tr pos (Tick 10)
    case raw of
      Advancing m -> map placementText m `shouldBe` ["in effect: Alice MUST deliver WITHIN 0"]
      other -> expectationFailure ("expected Advancing, got " <> show other)

  it "8'. a tick that does nothing to a group is Untried although another group was lost before it: a group's end is read for the tick's own groups" $ do
    mr <- rigOf twoGroupsSrc
    (rig, tr) <- case mr of
      Just (rig, tr : _) -> pure (rig, tr)
      _ -> fail "no rig"
    pos <- position rig tr >>= maybe (fail "no position") pure
    -- the smokers' group is over and none of its members waits; Carol and Dave still wait
    cands <- candidatesOf rig tr pos
    tick <- case [ c | c@MkCandidate {cdKind = TickPast 6 _} <- cands ] of
      (c : _) -> pure c
      []      -> fail "no tick candidate at 6"
    -- as computed: one past the deadline, and the machine expires it
    good <- tryCandidate rig tr pos tick
    case good.ocVerdict of
      Untried why -> expectationFailure ("expected a verdict, got Untried: " <> Text.unpack why)
      _           -> pure ()
    -- forced onto the deadline, where nothing expires: the verdict of the smokers' group is in the
    -- log, and none of its members waits, but it is not the signers' group
    bad <- tryCandidate rig tr pos tick {cdHypothetical = Right (Tick 6)}
    case bad.ocVerdict of
      Untried why -> why `shouldBe` "the tick to 6 past the deadline computed as 6 revealed no expiry: deadlineOf's arithmetic did not agree with the machine"
      other -> expectationFailure ("expected Untried, got " <> show other)

  it "9. AFTER: the act now is passed over as too early, and the tick past opening + WITHIN breaches — before any event and after an early act" $ do
    -- Pinned from the runtime on 2026-09-17 (adversarial round 1 of the
    -- wave's third rebase, F1/S1/S2). Before it: the act read as taken by
    -- nobody (NoTaker — the early act logged no step), and the tick was
    -- computed at clock + 10 (10, then 12), landed short of the real
    -- deadline 15, revealed no expiry and was reported Untried.
    es <- enabledAt 0 afterSrc
    es.esPosition.posClock `shouldBe` 0
    map placementText es.esPosition.posMarking `shouldBe` ["in effect: Alice MUST deliver AFTER 5 WITHIN 10"]
    map row es.esOutcomes `shouldBe`
      [ Row (ActOf "Alice" "deliver" 0) (Passed (TooEarly 5))
      , Row (TickAt 16 ["Alice"]) (Breaches (Just "Alice")) ]
    es' <- enabledAt 1 afterSrc
    es'.esPosition.posClock `shouldBe` 2
    -- the residual: 3 to the opening, 10 from the opening to the close
    map placementText es'.esPosition.posMarking `shouldBe` ["in effect: Alice MUST deliver AFTER 3 WITHIN 10"]
    map row es'.esOutcomes `shouldBe`
      [ Row (ActOf "Alice" "deliver" 2) (Passed (TooEarly 5))
      , Row (TickAt 16 ["Alice"]) (Breaches (Just "Alice")) ]

  it "10. a fork's HENCE naming the member's open `amount`: refused before the replay, in the what-if's words, never the evaluator's" $ do
    es <- enabledAt 0 runForkSrc
    es.esPosition.posClock `shouldBe` 4
    map row es.esOutcomes `shouldBe`
      [ Row (CouldNot "Landlord OF \"Ms Ng\"" "Receipt theLandlord t amount") Untriable
      , Row (TickAt 7 ["Landlord OF \"Ms Ng\""]) (Breaches (Just "Landlord OF \"Ms Ng\"")) ]
    case es.esOutcomes of
      (o : _) -> do
        o.ocCandidate.cdHypothetical `shouldBe` Left "the action binds `amount`, which the what-if cannot choose"
        -- the refusal is the candidate's, so no replay ran and no steps came of it
        o.ocSteps `shouldBe` []
        -- and the shape is still named as far as the residual could read it:
        -- the member `t` is Alice, only `amount` is open
        fmap prettyLayout o.ocCandidate.cdShape `shouldBe` Just "Receipt OF (Landlord OF \"Ms Ng\"), (Tenant OF \"Alice\"), amount"
      [] -> expectationFailure "no outcomes"
    -- nothing anywhere says "not in scope"
    for_ es.esOutcomes \ o -> case o.ocVerdict of
      Untried why -> why `shouldNotSatisfy` Text.isInfixOf "not in scope"
      _           -> pure ()

  it "10'. a rule GIVEN: unforced at the outset it is refused the same way; forced by a comparison it is read through a projection and tried" $ do
    outset <- enabledAt 0 givenSrc
    map row outset.esOutcomes `shouldBe`
      [ Row (CouldNot "Tenant" "pay (price PLUS 50)") Untriable
      -- a plain LEST BREACH names the party, as no LEST does (smucclaw/l4-ide#1141)
      , Row (TickAt 11 ["Tenant"]) (Breaches (Just "Tenant")) ]
    case outset.esOutcomes of
      (o : _) -> o.ocCandidate.cdHypothetical `shouldBe` Left "the action binds `price`, which the what-if cannot choose"
      []      -> expectationFailure "no outcomes"
    forced <- enabledAt 1 givenSrc
    map row forced.esOutcomes `shouldBe`
      [ Row (ActOf "Tenant" "Deliver Tenant (p's landlord) what" 1) Discharges
      , Row (TickAt 11 ["Tenant"]) (Breaches (Just "Tenant")) ]
    case forced.esOutcomes of
      (o : _) -> fmap prettyLayout o.ocCandidate.cdShape `shouldBe` Just "Deliver OF Tenant, ((Person OF Tenant, Landlord)'s landlord), Widget"
      []      -> expectationFailure "no outcomes"

  it "10''. a WHERE local under a section: refused by its unqualified name, the one the action beside it prints" $ do
    -- Pinned from the runtime on 2026-09-19: before it the line read
    -- `pay OF (y PLUS 1) — the action binds `inner.y``, one name two ways.
    outset <- enabledAt 0 whereSrc
    map row outset.esOutcomes `shouldBe`
      [ Row (CouldNot "Alice" "pay (y PLUS 1)") Untriable
      , Row (TickAt 11 ["Alice"]) (Breaches (Just "Alice")) ]
    case outset.esOutcomes of
      (o : _) -> do
        o.ocCandidate.cdHypothetical `shouldBe` Left "the action binds `y`, which the what-if cannot choose"
        fmap prettyLayout o.ocCandidate.cdShape `shouldBe` Just "pay OF (y PLUS 1)"
      [] -> expectationFailure "no outcomes"
    -- the rule fixes y at 41, so the act with 42 is the one the contract
    -- takes: the position after it is fulfilled, nothing owed, nothing to try
    done <- enabledAt 1 whereSrc
    done.esPosition.posClock `shouldBe` 1
    done.esPosition.posResult.result `shouldSatisfy` \ case
      Reduction (Reduced (MkNF ValFulfilled)) -> True
      _                                       -> False
    done.esPosition.posMarking `shouldBe` []
    map row done.esOutcomes `shouldBe` []

  it "tickPast lands one unit past a lone deadline, and half-way to a nearer next one" $ do
    tickPast [10] 10 `shouldBe` 11
    tickPast [10, 20] 10 `shouldBe` 11
    tickPast [10, 10.5] 10 `shouldBe` 10.25
    tickPast [10, 11] 11 `shouldBe` 12

  it "the modal is read from the residual, not decided here" $ do
    es <- enabledAt 0 shantSrc
    [ n.lnModal | InEffect n <- es.esPosition.posMarking ] `shouldBe` [DMustNot]

  it "16. a start and an event's stamp written as names are worked out by the evaluator: the clock stands where the machine counts from" $ do
    mr <- rigOf namedClockSrc
    (rig, traces) <- maybe (fail "no rig") pure mr
    let enabledWith closed tr = enabledSetWith closed rig tr >>= maybe (fail "the position did not evaluate") pure
    -- the start is a name whose value is 5: the clock is 5, the deadline 12, and the tick past it 13
    es <- enabledWith (closedIn rig) (traces !! 0)
    es.esPosition.posClock `shouldBe` 5
    map row es.esOutcomes `shouldBe`
      [ Row (ActOf "Alice" "deliver" 5) Discharges
      , Row (TickAt 13 ["Alice"]) (Breaches (Just "Alice")) ]
    -- the last event is stamped by a name: the clock is its value
    es' <- enabledWith (closedIn rig) (traces !! 1)
    es'.esPosition.posClock `shouldBe` 5
    -- the reader that works nothing out (the durable ledger's, 'enabledSet') reads the literals alone
    lit <- enabledWith literalOnly (traces !! 0)
    lit.esPosition.posClock `shouldBe` 0
    lit' <- enabledWith literalOnly (traces !! 1)
    lit'.esPosition.posClock `shouldBe` 1

  describe "19. an act that names an input of the rule (legalese/l4-ide#1415)" $ do
    -- the acts of a rule @r@ that takes @x@, handed @arg@: how each is written, and what came of it
    let actsIn reader input body arg = do
          mr <- rigOf $ Text.unlines $ prologue <>
            [ "GIVEN x IS A " <> input
            , "GIVETH DEONTIC Person Action"
            , "r MEANS PARTY Alice MUST " <> body <> " WITHIN 30"
            , ""
            , "#TRACE (r " <> arg <> ") AT 0 WITH" ]
          (rig, traces) <- maybe (fail "no rig") pure mr
          tr <- maybe (fail "no trace") pure (listToMaybe traces)
          es <- enabledSetWith (reader rig) rig tr >>= maybe (fail "the position did not evaluate") pure
          pure [ (written o, said)
               | o <- es.esOutcomes, ActBy _ <- [o.ocCandidate.cdKind], let Row _ said = row o ]
        written o = case o.ocCandidate.cdHypothetical of
          Right Act {hyAction = a} -> Right (prettyLayout a)
          Right (Tick _)           -> Right "a tick"
          Left why                 -> Left why
    it "is tried with the input's value, before any event has been read" $
      actsIn closedIn "NUMBER" "pay x" "1000" `shouldReturn` [(Right "pay OF 1000", Discharges)]
    it "is tried with what a computation over the input comes to" $
      actsIn closedIn "NUMBER" "pay (x PLUS 50)" "1000" `shouldReturn` [(Right "pay OF 1050", Discharges)]
    it "is tried when the input is the whole act" $
      actsIn closedIn "Action" "x" "(pay 7)" `shouldReturn` [(Right "pay OF 7", Discharges)]
    it "takes the witness from a condition that reads the input" $
      actsIn closedIn "NUMBER" "pay n PROVIDED n AT LEAST x" "1000" `shouldReturn` [(Right "pay OF 1000", Discharges)]
    it "takes the witness from a condition that computes with the input" $
      actsIn closedIn "NUMBER" "pay n PROVIDED n AT LEAST x DIVIDED BY 2" "1000" `shouldReturn` [(Right "pay OF 500", Discharges)]
    it "is listed as the sum the input came to where the value would not print as the number it is" $ do
      actsIn closedIn "NUMBER" "pay x" "(2 DIVIDED BY 7)" `shouldReturn` [(Right "pay OF (2 DIVIDED BY 7)", Discharges)]
      actsIn closedIn "NUMBER" "pay x" "(0.1 PLUS 0.2)" `shouldReturn` [(Right "pay OF 0.3", Discharges)]
    it "is refused, with the evaluator's reason on one line, when the input's value cannot be worked out" $
      actsIn closedIn "NUMBER" "pay x" "(1 DIVIDED BY 0)" >>= \ case
        [(Left why, Untriable)] -> why `shouldBe` "the value of x could not be worked out; the evaluator says: Division by zero in the operation: DIVIDED BY"
        other -> expectationFailure ("expected one untried act, got " <> show other)
    it "is not tried where the reader works nothing out: the refusal is the one it has always been" $
      actsIn (const literalOnly) "NUMBER" "pay x" "1000"
        `shouldReturn` [(Left "the action binds `x`, which the what-if cannot choose", Untriable)]

  describe "18. the order of a trace's events (legalese/l4-ide#1348)" $ do
    let withRig = do
          mr <- rigOf stampsSrc
          maybe (fail "no rig") pure mr

    it "a position keeps one stamp for each event the trace has been given, however it was reached" $ do
      (rig, traces) <- withRig
      tr <- maybe (fail "no trace") pure (listToMaybe traces)
      let closed = closedIn rig
          events = length tr.trEvents
      pos <- positionWith closed rig tr >>= maybe (fail "the position did not evaluate") pure
      length pos.posStamps `shouldBe` events
      -- an event of the history added to it
      (_, mchild) <- stepEvent closed rig tr pos (hypotheticalExpr (Tick 20))
      child <- maybe (fail "no position after the event") pure mchild
      length child.posStamps `shouldBe` events + 1
      -- and a candidate tried on it, whatever the verdict
      es <- enabledSetWith closed rig tr >>= maybe (fail "the position did not evaluate") pure
      length es.esPosition.posStamps `shouldBe` events
      for_ es.esOutcomes \ o -> do
        (_, mp) <- tryCandidateFrom rig tr es.esPosition o.ocCandidate
        for_ mp \ p -> length p.posStamps `shouldBe` events + 1

    it "stands at the time of the last event in the order the run takes them, a WAITUNTIL counting as one" $ do
      (rig, traces) <- withRig
      tr <- maybe (fail "no trace") pure (listToMaybe traces)
      -- 5 (a name), 3, then WAITUNTIL 2: the keyed events are put in time order, the WAITUNTIL stays last
      pos <- positionWith (closedIn rig) rig tr >>= maybe (fail "the position did not evaluate") pure
      pos.posClock `shouldBe` 2

    it "stands no earlier than the last event the run looked at, when the contract ended before the last event" $ do
      (rig, traces) <- withRig
      tr <- maybe (fail "no trace") pure (listToMaybe (drop 1 traces))
      -- breached by WAITUNTIL 12; the event at 5 is written after it, and nothing looks at it
      pos <- positionWith (closedIn rig) rig tr >>= maybe (fail "the position did not evaluate") pure
      pos.posClock `shouldBe` 12

  describe "17. the obligation an act was built for" $ do
    let refsOf src = do
          mr <- rigOf src
          (rig, traces) <- maybe (fail "no rig") pure mr
          tr <- case traces of
            (t : _) -> pure t
            []      -> fail "no trace"
          pos <- position rig tr >>= maybe (fail "no position") pure
          pure (stepRefs pos (map (renderLive pos.posContext) (obligationsOf pos)))
        acts es = [ s | Row (ActOf {}) s <- map row es.esOutcomes ]
    it "pairs the obligations written at one place with their own steps, in the order the residual holds them" $ do
      refs <- refsOf sharedRuleSrc
      map (fmap (.srActivation)) refs `shouldBe` [Just 1, Just 2]
      case refs of
        [Just a, Just b] -> a.srSite `shouldBe` b.srSite
        _ -> expectationFailure ("expected two keys, got " <> show refs)
    it "pairs none of the obligations of a place that holds a step of an obligation no longer in force" $ do
      mr <- rigOf sharedRuleLostSideSrc
      (rig, tr) <- case mr of
        Just (rig, tr : _) -> pure (rig, tr)
        _ -> fail "no rig"
      pos <- position rig tr >>= maybe (fail "no position") pure
      -- carol's act loses the left side, and dave's duty goes on running beside erin's use of the same rule:
      -- two steps wait at the place of `duty` and one obligation is in force there
      cands <- candidatesOf rig tr pos
      carol <- case [ c | c <- cands, Right Act {hyParty = p} <- [c.cdHypothetical], prettyLayout p == "carol" ] of
        (c : _) -> pure c
        []      -> fail "no act of carol"
      child <- tryCandidateFrom rig tr pos carol >>= maybe (fail "no position after carol") pure . snd
      let refs = stepRefs child (map (renderLive child.posContext) (obligationsOf child))
      -- erin's duty is not paired, and alice's, which is alone at its own place, is
      case refs of
        [Nothing, Just _] -> pure ()
        _ -> expectationFailure ("expected [Nothing, Just _], got " <> show refs)
    it "pairs an obligation the position carried from the one before by the key it was carried with" $ do
      mr <- rigOf carriedSrc
      (rig, tr) <- case mr of
        Just (rig, tr : _) -> pure (rig, tr)
        _ -> fail "no rig"
      pos <- position rig tr >>= maybe (fail "no position") pure
      -- bob's deadline passes, which breaches the RAND at once, and alice's duty goes on running
      cands <- candidatesOf rig tr pos
      tick <- case [ c | c@MkCandidate {cdKind = TickPast 3 _} <- cands ] of
        (c : _) -> pure c
        []      -> fail "no tick past 3"
      child <- tryCandidateFrom rig tr pos tick >>= maybe (fail "no position after the tick") pure . snd
      carried <- carryBreach (closedIn rig) pos child
      case carried.posPending of
        [p] -> stepRefs carried (map (renderLive carried.posContext) (obligationsOf carried)) `shouldBe` [Just (stepRefOf p.pdKey)]
        ps  -> expectationFailure ("expected one obligation carried, got " <> show (length ps))
    it "gives each act the reason of its own obligation: the second use of the rule is not passed over for the first's" $ do
      es <- enabledAt 0 sharedRuleSrc
      acts es `shouldBe` [Passed GuardFalse, Passed GuardFalse]
    it "gives an act the reason its own obligation had for the hypothetical event, and not one it had for an earlier event" $ do
      -- `pay 9` is not taken by the first use, and the first use passed over the trace's own event
      -- (`pay 1`) as not the act awaited; the second use passed `pay 1` over the same way and
      -- `pay 9` for its condition, which is its own reason
      es <- enabledAt 0 sharedRuleEventSrc
      acts es `shouldBe` [Passed GuardFalse, Passed GuardFalse]
    it "gives the act of an obligation that has no key the reason its place gives when they agree, and none when they differ" $ do
      es <- enabledAt 0 sharedRuleSrc
      let candidate = [ o | o <- es.esOutcomes, Just ref <- [o.ocCandidate.cdStep], ref.srActivation == 2 ]
      case candidate of
        (o : _) -> do
          -- the steps of the two obligations at the place: Alice's did not match the party, Bob's did not hold
          confirmAct o.ocCandidate.cdKind o.ocCandidate.cdStep o.ocSteps (Advancing []) `shouldBe` PassedOver GuardFalse
          case confirmAct o.ocCandidate.cdKind Nothing o.ocSteps (Advancing []) of
            Untried why -> why `shouldSatisfy` Text.isInfixOf "cannot tell this act's obligation from another of the same rule"
            other -> expectationFailure ("expected Untried, got " <> show other)
        [] -> expectationFailure "no candidate for the second obligation"
    it "is Untried, and gives no reason, when the step of the obligation the act was built for says the party did not match" $ do
      es <- enabledAt 0 sharedRuleSrc
      case [ o | o <- es.esOutcomes, Just ref <- [o.ocCandidate.cdStep], ref.srActivation == 2 ] of
        (o : _) | Just ref <- o.ocCandidate.cdStep -> do
          let own :: DeonticStep -> Bool
              own s = case s.dsNorm of
                Just k -> k.nkSite == ref.srSite && k.nkActivation == ref.srActivation && s.dsOutcome == GuardFailed
                Nothing -> False
              -- the machine's own step for the obligation, said the other way
              mismatched = [ if own s then s {dsOutcome = PartyMismatch} else s | s <- o.ocSteps ]
          length (filter own o.ocSteps) `shouldBe` 1
          case confirmAct o.ocCandidate.cdKind o.ocCandidate.cdStep mismatched (Advancing []) of
            Untried why -> why `shouldSatisfy` Text.isInfixOf "did not take it as that party's"
            other -> expectationFailure ("expected Untried, got " <> show other)
        _ -> expectationFailure "no candidate for the second obligation"

  describe "18. the steps a hypothetical caused" $ do
    let stepsOf src = do
          mr <- rigOf src
          (rig, tr) <- case mr of
            Just (rig, tr : _) -> pure (rig, tr)
            _ -> fail "no rig"
          pos <- position rig tr >>= maybe (fail "no position") pure
          pure pos.posSteps
    it "are the replay's steps less those the position already had, wherever the logs part" $ do
      steps <- stepsOf sharedRuleEventSrc
      length steps `shouldSatisfy` (> 2)
      -- nothing is new when the replay is the log again, or the log in another order: the logs share
      -- no prefix, and a comparison of prefixes would count the steps after the first that differs
      newSteps steps steps `shouldBe` []
      newSteps (reverse steps) steps `shouldBe` []
      -- everything is new to an empty log
      newSteps [] steps `shouldBe` steps
    it "keep a step the replay repeats beyond the times the position had it" $ do
      steps <- stepsOf sharedRuleEventSrc
      -- one occurrence is removed for each the position had, and the order of the replay is kept
      newSteps steps (steps <> steps) `shouldBe` steps
      newSteps steps (steps <> take 1 steps) `shouldBe` take 1 steps
