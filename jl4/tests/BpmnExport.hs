-- | BPMN 2.0 export from the regulative layer (PROCESS-TRACK.md).
--
-- The tests that matter here are the ones that would still pass if the
-- exporter were wrong in the interesting way. Two in particular:
--
-- * @RAND@ and @ROR@ must produce /different/ gateways. Before P0 gave the
--   state graph explicit junctions the two operators were indistinguishable in
--   the IR, and a test that merely asserted \"a gateway appears\" would have
--   passed for both while the diagram said the opposite of the rule.
-- * A deadline we cannot express as an ISO 8601 duration must produce /no/
--   duration. Inventing @P30D@ from an expression nobody can evaluate is the
--   failure mode that makes an exported model worse than no model.
module BpmnExport (spec) where

import Base
import qualified Base.Text as Text
import Control.Exception (evaluate)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import GHC.Clock (getMonotonicTime)
import System.FilePath ((</>))
import Test.Hspec
import Test.Hspec.Golden

import L4.API.VirtualFS (checkWithImports, emptyVFS, TypeCheckWithDepsResult (..))
import L4.Bpmn.Emit (renderBpmn)
import L4.Bpmn.IR
import L4.Bpmn.Lower (stateGraphToBpmn)
import L4.Bpmn.Wiring (wiringFromDrg)
import L4.Dmn.IR (Decision (..), Drg (..), drgDecisions)
import L4.Interchange.Fidelity
import L4.StateGraph
import L4.Syntax (DeonticModal (..))
import qualified L4.TypeCheck as TC
import L4.TypeCheck.Types (Severity (..))

import DmnExport (drgAsCli)

import qualified Paths_jl4

--------------------------------------------------------------------------------
-- Fixtures
--------------------------------------------------------------------------------

preamble :: [Text]
preamble =
  [ "DECLARE Person IS ONE OF Alice, Bob, Carol"
  , "DECLARE Action IS ONE OF"
  , "  pay"
  , "  deliver"
  , "  notify"
  , "  gamble HAS amount IS A NUMBER"
  , ""
  ]

-- | A @CONSIDER@ over an input, one regulative arm each. The extractor draws it
-- as an exclusive junction whose arms carry the value they select on, so the
-- exporter has to treat it as it treats an @IF@: an exclusive gateway, a
-- condition on each flow, and no decision to wire it to.
considerSrc :: [Text]
considerSrc =
  [ "DECLARE Direction IS ONE OF"
  , "  dismiss"
  , "  `refer back`"
  , ""
  , "GIVEN d IS A Direction"
  , "GIVETH DEONTIC Person Action"
  , "`after the direction` MEANS"
  , "  CONSIDER d"
  , "  WHEN dismiss THEN PARTY Alice MUST pay WITHIN 3"
  , "  WHEN `refer back` THEN PARTY Bob MUST deliver WITHIN 5"
  ]

-- | 'considerSrc' with an @OTHERWISE@ for its last arm: the arms then cover
-- every case, which is what an @IF@'s trailing @ELSE@ always does.
considerOtherwiseSrc :: [Text]
considerOtherwiseSrc =
  [ "DECLARE Direction IS ONE OF"
  , "  dismiss"
  , "  `refer back`"
  , ""
  , "GIVEN d IS A Direction"
  , "GIVETH DEONTIC Person Action"
  , "`after the direction` MEANS"
  , "  CONSIDER d"
  , "  WHEN dismiss THEN PARTY Alice MUST pay WITHIN 3"
  , "  OTHERWISE PARTY Bob MUST deliver WITHIN 5"
  ]

-- | A @CONSIDER@ over numbers with no @OTHERWISE@: it covers 1 and 2 and says
-- nothing of anything else, which @l4 check@ warns about
-- (@lint\/non-exhaustive-match@). Review of 2c64a4b8fe, finding N1.
considerNonExhaustiveSrc :: [Text]
considerNonExhaustiveSrc =
  [ "GIVEN k IS A NUMBER"
  , "GIVETH DEONTIC Person Action"
  , "`by code` MEANS"
  , "  CONSIDER k"
  , "  WHEN 1 THEN FULFILLED"
  , "  WHEN 2 THEN PARTY Alice MUST pay WITHIN 3"
  ]

-- | A plain HENCE chain across two parties. No RAND, no ROR, so no gateway may
-- appear anywhere in the output.
linearSrc :: [Text]
linearSrc =
  [ "`chain` MEANS"
  , "  PARTY Alice"
  , "  MUST pay"
  , "  WITHIN 3"
  , "  HENCE"
  , "    PARTY Bob"
  , "    MUST deliver"
  , "    WITHIN 5"
  ]

-- | An explicit LEST continuation: the reparation is another obligation, not a
-- terminal, so the boundary event has somewhere interesting to go.
lestSrc :: [Text]
lestSrc =
  [ "`late` MEANS"
  , "  PARTY Alice"
  , "  MUST pay"
  , "  WITHIN 3"
  , "  HENCE FULFILLED"
  , "  LEST"
  , "    PARTY Alice"
  , "    MUST notify"
  , "    WITHIN 1"
  ]

randSrc, rorSrc :: [Text]
randSrc =
  [ "`split` MEANS"
  , "      (PARTY Alice MUST pay WITHIN 3)"
  , "  RAND (PARTY Bob MUST deliver WITHIN 5)"
  ]
rorSrc =
  [ "`split` MEANS"
  , "      (PARTY Alice MUST pay WITHIN 3)"
  , "  ROR  (PARTY Bob MUST deliver WITHIN 5)"
  ]

-- | Both branches are permissions with no deadline, so each contributes
-- exactly one token by exactly one route: no LEST arm, no lapse timer, no
-- guard. That is the only shape for which a converging parallel gateway is
-- sound, and it is deliberately a narrow one.
randJoinSrc :: [Text]
randJoinSrc =
  [ "`both` MEANS"
  , "      (PARTY Alice MAY pay)"
  , "  RAND (PARTY Bob MAY deliver)"
  ]

-- | The same, but each branch carries a deadline. The lapse timer gives every
-- branch a SECOND route to the join point, and the two are mutually exclusive,
-- so a parallel join would wait for four tokens where two arrive.
randDeadlockSrc :: [Text]
randDeadlockSrc =
  [ "`both` MEANS"
  , "      (PARTY Alice MAY pay WITHIN 3)"
  , "  RAND (PARTY Bob MAY deliver WITHIN 5)"
  ]

-- | A ROR inside a RAND branch: the exclusive gateway sends one token down one
-- of two edges, and both edges arrive at the join.
rorInRandSrc :: [Text]
rorInRandSrc =
  [ "`mixed` MEANS"
  , "      (PARTY Alice MAY pay)"
  , "  RAND ((PARTY Bob MAY deliver) ROR (PARTY Carol MAY notify))"
  ]

-- | A PROVIDED guard inside a RAND branch: that branch reaches the join by a
-- CONDITIONAL flow, which may never fire at all.
guardInRandSrc :: [Text]
guardInRandSrc =
  [ "`mixed` MEANS"
  , "      (PARTY Alice MAY gamble amt PROVIDED amt > 100)"
  , "  RAND (PARTY Bob MAY deliver)"
  ]

-- | A RAND inside the HENCE of a branch of another RAND — nested for real,
-- since an associative @a RAND b RAND c@ is flattened into one junction. Both
-- are joinable and both want the same terminal, but only the outer one can have
-- the join: by the time the inner is considered, its branches' edges already
-- point at the outer gateway. The hazard this guards against is a converging
-- gateway with nothing flowing into it.
nestedJoinSrc :: [Text]
nestedJoinSrc =
  [ "`nested` MEANS"
  , "      (PARTY Alice MAY pay WITHIN 3"
  , "         HENCE ((PARTY Bob MAY deliver WITHIN 5) RAND (PARTY Carol MAY notify WITHIN 7)))"
  , "  RAND (PARTY Alice MAY notify WITHIN 9)"
  ]

-- | A quantified obligation under each join. They differ in exactly one line,
-- and until 2026-09-15 they lowered to byte-identical XML and a byte-identical
-- fidelity report, because the state graph never read the join. See
-- @specs\/todo\/EVERY-EACH-QUANTIFIER-SPEC.md@ §2.5.
everyBarrierSrc, everyForkSrc :: [Text]
everyBarrierSrc = everySrc "ONCE ALL HAVE"
everyForkSrc = everySrc "UPON EACH"

everySrc :: Text -> [Text]
everySrc joinLine =
  [ "`group` MEANS"
  , "  EVERY p"
  , "    MUST pay"
  , "    WITHIN 3"
  , "    " <> joinLine
  , "    HENCE FULFILLED"
  , "    LEST BREACH"
  ]

-- | The same rule with an @IN@ roll, which is what gives the multi-instance
-- activity a collection to name. Without one there is no list for the file to
-- point at: the cast is every value of the party type, narrowed by a @WHO@
-- condition, which is a predicate and not an enumeration.
everyRollSrc :: [Text]
everyRollSrc =
  [ "everyone MEANS LIST Alice, Bob"
  , "`group` MEANS"
  , "  EVERY p IN everyone"
  , "    MUST pay"
  , "    WITHIN 3"
  , "    ONCE ALL HAVE"
  , "    HENCE FULFILLED"
  , "    LEST BREACH"
  ]

-- | A deadline on the join line beside the act's; and one on the join line
-- alone, which is then the deadline that expires each member.
everyBothDeadlinesSrc, everyJoinDeadlineSrc :: [Text]
everyBothDeadlinesSrc = everySrc "ONCE ALL HAVE WITHIN 30"
everyJoinDeadlineSrc =
  [ "`group` MEANS"
  , "  EVERY p"
  , "    MUST pay"
  , "    ONCE ALL HAVE WITHIN 30"
  , "    HENCE FULFILLED"
  , "    LEST BREACH"
  ]

-- | The other cells of the modal × join product. The multi-instance marker is
-- right for MUST and, unqualified, wrong for both of these: a SHANT barrier
-- drawn as breaching only when EVERY member has offended, and a MAY barrier
-- whose lapse timer manufactures the duty that follows a passed resolution.
-- Found by the concurrency review of 2026-09-15; nothing here exercised them.
shantBarrierSrc, shantForkSrc, mayBarrierSrc, mayForkSrc :: [Text]
shantBarrierSrc = modalJoinSrc "SHANT notify" "ONCE ALL HAVE"
shantForkSrc = modalJoinSrc "SHANT notify" "UPON EACH"
mayBarrierSrc = modalJoinSrc "MAY pay" "ONCE ALL HAVE"
mayForkSrc = modalJoinSrc "MAY pay" "UPON EACH"

-- | Two barriers side by side, whose @LEST@ arms converge on ONE breach
-- terminal, and a barrier beside a single-party obligation, where they converge
-- for a different reason. Both are @F6@'s hazards and neither was covered by any
-- golden: no committed fixture has two barriers in one rule, and none has a
-- barrier sharing its breach end with a @PARTY@ duty.
--
-- 'loneBarrierSrc' is the control. It is 'everyBarrierSrc' spelled on one line so
-- the three read as a family; the only arm to @BREACH@ is the barrier's own.
-- 'barrierInsideForkSrc' is the third hazard, and the one that shipped a
-- DANGLING element: a barrier in a fork's @HENCE@ has its breach terminal
-- absorbed by @addForkScope@, so the terminal the state graph names is not in
-- the emitted file at all.
twoBarriersSrc, barrierBesidePartySrc, loneBarrierSrc, barrierInsideForkSrc :: [Text]
twoBarriersSrc =
  [ "`group` MEANS"
  , "      (EVERY p MUST pay WITHIN 3 ONCE ALL HAVE HENCE FULFILLED LEST BREACH)"
  , "  RAND (EVERY q MUST deliver WITHIN 5 ONCE ALL HAVE HENCE FULFILLED LEST BREACH)"
  ]
barrierBesidePartySrc =
  [ "`group` MEANS"
  , "      (EVERY p MUST pay WITHIN 3 ONCE ALL HAVE HENCE FULFILLED LEST BREACH)"
  , "  RAND (PARTY Bob MUST deliver WITHIN 5 HENCE FULFILLED LEST BREACH)"
  ]
loneBarrierSrc =
  [ "`group` MEANS"
  , "  EVERY p MUST pay WITHIN 3 ONCE ALL HAVE HENCE FULFILLED LEST BREACH"
  ]
barrierInsideForkSrc =
  [ "`group` MEANS"
  , "  EVERY p MUST pay WITHIN 3"
  , "    UPON EACH"
  , "    HENCE (EVERY q MUST deliver WITHIN 5"
  , "             ONCE ALL HAVE HENCE FULFILLED LEST BREACH)"
  , "    LEST BREACH"
  ]

-- | A single-party permission whose @HENCE@ is somebody else's OBLIGATION: the
-- shape in which the lapse arm and the HENCE arm have different destinations.
-- Exercising it obliges Bob; letting it expire obliges nobody. The exporter
-- used to synthesise a lapse timer and send it "wherever HENCE lands", which
-- here drew Bob owing a delivery because Alice did nothing.
--
-- 'permissionNoDeadlineSrc' is the control: with no @WITHIN@ there is no expiry
-- event, so there is no arm and no boundary to hang it on.
permissionHenceObligationSrc, permissionNoDeadlineSrc :: [Text]
permissionHenceObligationSrc =
  [ "`rule` MEANS"
  , "  PARTY Alice"
  , "  MAY pay"
  , "  WITHIN 5"
  , "  HENCE (PARTY Bob MUST deliver WITHIN 10)"
  ]
permissionNoDeadlineSrc =
  [ "`rule` MEANS"
  , "  PARTY Alice"
  , "  MAY pay"
  , "  HENCE (PARTY Bob MUST deliver WITHIN 10)"
  ]

modalJoinSrc :: Text -> Text -> [Text]
modalJoinSrc act joinLine =
  [ "`group` MEANS"
  , "  EVERY p"
  , "    " <> act
  , "    WITHIN 3"
  , "    " <> joinLine
  , "    HENCE (PARTY Bob MUST deliver WITHIN 5)"
  ]

-- | A prohibition with a deadline, and the same shape as a MUST. Deliberately
-- named identically so that the two sources differ in exactly one token: any
-- difference in the output is attributable to the modal and nothing else.
shantSrc, mustSrc :: [Text]
shantSrc =
  [ "`rule` MEANS"
  , "  PARTY Alice"
  , "  SHANT notify"
  , "  WITHIN 30"
  ]
mustSrc =
  [ "`rule` MEANS"
  , "  PARTY Alice"
  , "  MUST notify"
  , "  WITHIN 30"
  ]

-- | The same pair again, but with a deadline that is a /name/, so no ISO
-- duration can be built and the boundary event falls back to naming itself
-- after the LEST edge's own label ('L4.StateGraph.lestArmWording'). That is
-- the only path on which the fallback is visible, so it is the only path that
-- can show a caption meant for one arm leaking onto the other.
shantOpaqueSrc, mustOpaqueSrc :: [Text]
shantOpaqueSrc =
  [ "`grace` MEANS 30"
  , ""
  , "`rule` MEANS"
  , "  PARTY Alice"
  , "  SHANT notify"
  , "  WITHIN grace"
  ]
mustOpaqueSrc =
  [ "`grace` MEANS 30"
  , ""
  , "`rule` MEANS"
  , "  PARTY Alice"
  , "  MUST notify"
  , "  WITHIN grace"
  ]

-- | A permission with a deadline and no LEST: nothing to hang a LEST boundary
-- on, but the lapse still has a knowable destination.
mayNoLestSrc :: [Text]
mayNoLestSrc =
  [ "`optional` MEANS"
  , "  PARTY Alice"
  , "  MAY notify"
  , "  WITHIN 30"
  ]

-- | A @PROVIDED@ guard. In L4 this is a precondition on the obligation; BPMN
-- has no activity precondition, so it can only become a condition on the way
-- out.
guardSrc :: [Text]
guardSrc =
  [ "`guarded` MEANS"
  , "  PARTY Alice"
  , "  MUST gamble amt PROVIDED amt > 100"
  , "  WITHIN 3"
  ]

-- | A deadline that is a name, not a number. @prettyLayout@ hands us @grace@,
-- which is not a duration and never will be.
opaqueDeadlineSrc :: [Text]
opaqueDeadlineSrc =
  [ "`grace` MEANS 30"
  , ""
  , "`deferred` MEANS"
  , "  PARTY Alice"
  , "  MUST pay"
  , "  WITHIN grace"
  , "  HENCE FULFILLED"
  , "  LEST BREACH BY Alice BECAUSE \"late\""
  ]

-- | An anchored closing edge (@WITHIN d OF anchor@, R-Q7): the unit is as
-- readable as a bare @30@'s, and what the exporter cannot do is resolve the
-- anchor. Beside it, an APPLIED duration with and without an anchor: the
-- label brackets the application, so the @OF@ of the call and the @OF@ of
-- the anchor cannot be confused — @(grace OF 2) OF THE ARMING@ is one
-- anchored deadline, @(grace OF 2)@ is none.
anchoredDeadlineSrc, appliedDeadlineSrc, appliedAnchoredDeadlineSrc :: [Text]
anchoredDeadlineSrc = anchoredSrc "WITHIN 30 OF THE ARMING"
appliedDeadlineSrc = anchoredSrc "WITHIN grace 2"
appliedAnchoredDeadlineSrc = anchoredSrc "WITHIN (grace 2) OF THE ARMING"

-- | A backticked NAME whose spelling contains @OF@ is one word to the lexer
-- and must be one word to the anchor reader too (adversarial pass of
-- 2026-09-16, round 2, R2-SEM-2): @WITHIN `days OF grace`@ is unanchored,
-- and @WITHIN `days OF grace` OF THE ARMING@ is anchored at @THE ARMING@ and
-- nowhere else.
quotedDeadlineSrc, quotedAnchoredDeadlineSrc :: [Text]
quotedDeadlineSrc = anchoredSrc "WITHIN `days OF grace`"
quotedAnchoredDeadlineSrc = anchoredSrc "WITHIN `days OF grace` OF THE ARMING"

-- | The closing edge as an absolute date (@BEFORE date@, R-X5).
beforeDeadlineSrc :: [Text]
beforeDeadlineSrc =
  [ "ASSUME closing IS A DATE"
  , ""
  , "`dated` MEANS"
  , "  PARTY Alice"
  , "  MUST pay"
  , "  BEFORE closing"
  , "  HENCE FULFILLED"
  , "  LEST BREACH"
  ]

anchoredSrc :: Text -> [Text]
anchoredSrc closing =
  [ "GIVEN n IS A NUMBER"
  , "GIVETH A NUMBER"
  , "grace n MEANS n TIMES 7"
  , ""
  , "`days OF grace` MEANS 5"
  , ""
  , "`anchored` MEANS"
  , "  PARTY Alice"
  , "  MUST pay"
  , "  " <> closing
  , "  HENCE FULFILLED"
  , "  LEST BREACH"
  ]

-- | The window's opening edge (@AFTER@, §5.1.2) beside each shape of closing
-- edge the note has to tell apart: a bare @WITHIN@ (re-anchors on the
-- opening), an anchored one (does not), a @BEFORE@ date (an instant), none at
-- all, and — under @EVERY@ — a join line's @WITHIN@ demoted to the member.
afterBareSrc, afterAnchoredSrc, afterBeforeSrc, afterAloneSrc, afterDemotedSrc :: [Text]
afterBareSrc = afterSrc " WITHIN 30"
afterAnchoredSrc = afterSrc " WITHIN 30 OF THE ARMING"
afterBeforeSrc = "ASSUME closing IS A DATE" : "" : afterSrc " BEFORE closing"
afterAloneSrc = afterSrc ""

-- | A bare @WITHIN@ whose duration is a backticked name spelling @OF@: still
-- bare (round 2 of the adversarial pass, R2-SEM-2 — the @OF@ inside the name
-- used to read as an anchor here too).
afterQuotedSrc :: [Text]
afterQuotedSrc = "`days OF grace` MEANS 5" : "" : afterSrc " WITHIN `days OF grace`"
afterDemotedSrc =
  [ "`group` MEANS"
  , "  EVERY p"
  , "    MUST pay"
  , "    AFTER 3"
  , "    ONCE ALL HAVE WITHIN 30"
  , "    HENCE FULFILLED"
  , "    LEST BREACH"
  ]

afterSrc :: Text -> [Text]
afterSrc closing =
  [ "`window` MEANS"
  , "  PARTY Alice"
  , "  MUST pay"
  , "  AFTER 3" <> closing
  , "  HENCE FULFILLED"
  , "  LEST BREACH"
  ]

-- | Two arms of one @IF@ chain guarded by the /same/ @DECIDE@ applied to
-- /different/ arguments.
--
-- The guard shape identifies a decision by 'Unique', and a @Unique@ says which
-- decide, not which question: @conforms a@ and @conforms b@ are one decide and
-- two questions. Collapsing them onto one decision variable would make the
-- second arm read @not(conforms) and conforms@ — a contradiction the diagram
-- would assert in FEEL, on a rule whose second arm is perfectly reachable.
--
-- Reached through the CLI this shape is currently unreachable, and by an
-- accident of the /other/ backend: two call sites lift @conforms@ to a
-- @businessKnowledgeModel@ (measured — a probe of exactly this source exports
-- @bkm_the_notice_conforms@ and no decision), and a BKM is never in the wiring
-- table. That is a fact about the DMN tiering rule and not about this exporter,
-- so the refusal is asserted here directly against a hand-built wiring rather
-- than left to a coincidence to maintain.
sameDecideTwoArgsSrc :: [Text]
sameDecideTwoArgsSrc =
  [ "DECLARE Notice HAS"
  , "  `is conforming` IS A BOOLEAN"
  , ""
  , "GIVEN n IS A Notice"
  , "GIVETH A BOOLEAN"
  , "`conforms` n MEANS n's `is conforming`"
  , ""
  , "GIVETH A Notice"
  , "`the first notice` MEANS Notice WITH `is conforming` IS TRUE"
  , ""
  , "GIVETH A Notice"
  , "`the second notice` MEANS Notice WITH `is conforming` IS FALSE"
  , ""
  , "`two args` MEANS"
  , "  IF `conforms` `the first notice`"
  , "  THEN PARTY Alice MUST pay WITHIN 3"
  , "  ELSE IF `conforms` `the second notice`"
  , "       THEN PARTY Bob MUST deliver WITHIN 5"
  , "       ELSE PARTY Carol MUST notify WITHIN 7"
  ]

--------------------------------------------------------------------------------
-- Hand-built state graphs
--------------------------------------------------------------------------------

-- Three shapes the 'StateGraph' types permit and no L4 source can currently
-- produce, so they are built by hand. That is not a contrivance: 'L4.Bpmn.Lower'
-- is written against the types, every one of these lowers to a diagram that
-- says something the source did not, and \"the extractor happens not to emit it
-- this month\" is a property of the extractor, not of the exporter.
--
-- Each is deliberately minimal — one anomaly, nothing else — so that a failure
-- names the anomaly rather than a fixture.

node :: StateId -> Text -> StateType -> FanKind -> ContractState
node i nm ty fan =
  -- A hand-built state records no rule construct and no obligation site: the
  -- fixture is not extracted from source, so there is no range to correlate
  -- with, and the renderer's suppression ('L4.StateGraph.stateSite') stays off.
  ContractState
    { stateId = i
    , stateName = nm
    , stateType = ty
    , stateFan = fan
    , stateConstruct = Nothing
    , stateSite = Nothing
    }

-- | An obligation edge. The label is as plain as the type allows: any
-- difference between two of these is the thing under test.
edge :: StateId -> StateId -> TransitionType -> Text -> Transition
edge src dst ty act =
  Transition
    { transFrom = src
    , transTo = dst
    , transLabel =
        TransitionLabel
          { labelParty = Just "Alice"
          , labelModal = Just DMust
          , labelAction = act
          , labelBinds = Nothing
          , labelOpening = Nothing
          , labelDeadline = Nothing
          , labelGuard = Nothing
          , labelBranch = Nothing
          , labelQuantifier = Nothing
          , labelSite = Nothing
          , labelDeadlinePeriod = Nothing
          }
    , transType = ty
    }

byHand :: Text -> [ContractState] -> [Transition] -> StateGraph
byHand nm ss ts =
  StateGraph
    { sgName = nm
    -- These fixtures are graph SHAPES, built without a module behind them, so
    -- there is no DECIDE to name — and nothing here is about the DMN wiring,
    -- which 'defaultBpmnOptions' leaves off.
    , sgDecide = Nothing
    , sgReaches = []
    , sgStates = ss
    , sgTransitions = ts
    , sgInitialState = 0
    }

-- | Two HENCE arms out of one state. Both leave the same task, neither carries
-- a condition, and BPMN reads that as an implicit AND-split.
multiHenceGraph :: StateGraph
multiHenceGraph =
  byHand
    "two ways on"
    [ node 0 "start" InitialState Linear
    , node 1 "Fulfilled" TerminalFulfilled Linear
    , node 2 "Breach" TerminalBreach Linear
    ]
    [edge 0 1 HenceTransition "pay", edge 0 2 HenceTransition "deliver"]

-- | The control for it: the same graph with one HENCE.
oneHenceGraph :: StateGraph
oneHenceGraph =
  byHand
    "one way on"
    [ node 0 "start" InitialState Linear
    , node 1 "Fulfilled" TerminalFulfilled Linear
    ]
    [edge 0 1 HenceTransition "pay"]

-- | A state that is both an @AllOf@ junction and an obligation.
junctionObligationGraph :: StateGraph
junctionObligationGraph =
  byHand
    "junction that is also a duty"
    [ node 0 "start" InitialState AllOf
    , node 1 "left" IntermediateState Linear
    , node 2 "right" IntermediateState Linear
    , node 3 "Fulfilled" TerminalFulfilled Linear
    ]
    [ edge 0 1 DefaultTransition "left branch"
    , edge 0 2 DefaultTransition "right branch"
    , edge 0 3 HenceTransition "pay"
    , edge 1 3 HenceTransition "do the left thing"
    , edge 2 3 HenceTransition "do the right thing"
    ]

-- | The control: the same junction with no obligation on it.
plainJunctionGraph :: StateGraph
plainJunctionGraph =
  byHand
    "junction that is only a junction"
    [ node 0 "start" InitialState AllOf
    , node 1 "left" IntermediateState Linear
    , node 2 "right" IntermediateState Linear
    , node 3 "Fulfilled" TerminalFulfilled Linear
    ]
    [ edge 0 1 DefaultTransition "left branch"
    , edge 0 2 DefaultTransition "right branch"
    , edge 1 3 HenceTransition "do the left thing"
    , edge 2 3 HenceTransition "do the right thing"
    ]

-- | A back edge: state 2 returns to state 1.
cyclicGraph :: StateGraph
cyclicGraph =
  byHand
    "round and round"
    [ node 0 "start" InitialState Linear
    , node 1 "review" IntermediateState Linear
    , node 2 "revise" IntermediateState Linear
    , node 3 "Breach" TerminalBreach Linear
    ]
    [ edge 0 1 HenceTransition "submit"
    , edge 1 2 HenceTransition "reject"
    , edge 2 1 HenceTransition "resubmit"
    , edge 1 3 LestTransition "timeout"
    ]

-- | Two nested @AllOf@ junctions sharing a terminal, with the __inner__ one
-- listed first so that 'addJoin' reaches it first and its gateway claims the
-- arrivals before the outer junction goes looking for them.
--
-- The outer then finds no arrival it can call its own and declines, which is
-- right — and the decline is a real loss, which is the point. The join that
-- exists is one level /in/, not one level out; it waits for the inner branches
-- only and has never heard of the outer's other branch. Anything reassuring
-- said about that would be a false reassurance, which is the one thing a
-- fidelity report must never produce.
enclosedJoinGraph :: StateGraph
enclosedJoinGraph =
  StateGraph
    { sgName = "inner join first"
    , sgDecide = Nothing
    , sgReaches = []
    , sgStates =
        [ node 1 "inner split" IntermediateState AllOf
        , node 0 "start" InitialState Linear
        , node 4 "outer split" IntermediateState AllOf
        , node 2 "left" IntermediateState Linear
        , node 3 "right" IntermediateState Linear
        , node 5 "third" IntermediateState Linear
        , node 6 "Fulfilled" TerminalFulfilled Linear
        ]
    , sgTransitions =
        [ edge 0 4 HenceTransition "begin"
        , edge 4 1 DefaultTransition "first branch"
        , edge 4 5 DefaultTransition "second branch"
        , edge 1 2 DefaultTransition "left"
        , edge 1 3 DefaultTransition "right"
        , edge 2 6 HenceTransition "do left"
        , edge 3 6 HenceTransition "do right"
        , edge 5 6 HenceTransition "do third"
        ]
    , sgInitialState = 0
    }

-- | An @n@-way fan out of one exclusive gateway and back into one terminal.
--
-- Every one of the @n@ flows leaving the gateway has to run vertically in the
-- same gutter, and so does every one of the @n@ flows arriving at the terminal.
-- That is the case the router's per-edge channel offsets exist for, and it is
-- the case no fixture reaches: @offering.l4@'s four-way @RAND@ needs about six
-- channels.
wideFanGraph :: Int -> StateGraph
wideFanGraph n =
  StateGraph
    { sgName = "wide fan"
    , sgDecide = Nothing
    , sgReaches = []
    , sgStates =
        node 0 "start" InitialState OneOf
          : [node i ("branch " <> Text.textShow i) IntermediateState Linear | i <- [1 .. n]]
            <> [node (n + 1) "Fulfilled" TerminalFulfilled Linear]
    , sgTransitions =
        [edge 0 i DefaultTransition ("choose " <> Text.textShow i) | i <- [1 .. n]]
          <> [edge i (n + 1) HenceTransition ("do " <> Text.textShow i) | i <- [1 .. n]]
    , sgInitialState = 0
    }

-- | A long chain whose obligations rotate through @lanes@ different parties.
--
-- Deliberately many-ranked and __five-laned__. The layout used to be cubic and
-- the third factor was the lane loop, so the cost appears only once there are
-- several lanes to sum over: at one lane @laneTop 0@ sums an empty list and
-- never calls @laneHeight@ at all. Measured on the old code, the same 400-node
-- graph took 10.95s at five lanes and 0.13s at one — which is exactly why the
-- three- and four-lane goldens sat there looking fine.
wideGraph :: Int -> Int -> StateGraph
wideGraph lanes len =
  StateGraph
    { sgName = "wide"
    , sgDecide = Nothing
    , sgReaches = []
    , sgStates =
        node 0 "start" InitialState Linear
          : [node i ("step " <> Text.textShow i) IntermediateState Linear | i <- [1 .. len - 1]]
            <> [node len "Fulfilled" TerminalFulfilled Linear]
    , sgTransitions =
        [ withParty ("Party " <> Text.textShow (i `mod` lanes)) (edge i (i + 1) HenceTransition "act")
        | i <- [0 .. len - 1]
        ]
    , sgInitialState = 0
    }
 where
  withParty p t = t {transLabel = t.transLabel {labelParty = Just p}}

-- | The control: the same four states, wired forwards only.
acyclicGraph :: StateGraph
acyclicGraph =
  byHand
    "straight through"
    [ node 0 "start" InitialState Linear
    , node 1 "review" IntermediateState Linear
    , node 2 "revise" IntermediateState Linear
    , node 3 "Breach" TerminalBreach Linear
    ]
    [ edge 0 1 HenceTransition "submit"
    , edge 1 2 HenceTransition "reject"
    , edge 1 3 LestTransition "timeout"
    ]

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

graphsFor :: [Text] -> [StateGraph]
graphsFor body = extractStateGraphs (checkedFixture (Text.unlines (preamble <> body))).tcdModule

graphNamed :: Text -> [Text] -> StateGraph
graphNamed nm body = case [g | g <- graphsFor body, g.sgName == nm] of
  (g : _) -> g
  [] -> error ("no state graph named " <> show nm)

exportOf :: BpmnOptions -> Text -> [Text] -> BpmnExport
exportOf opts nm body = stateGraphToBpmn opts (graphNamed nm body)

-- | 'exportOf' for a module that imports libraries, which go before the
-- preamble's declarations.
periodExportOf :: BpmnOptions -> [Text] -> Text -> [Text] -> BpmnExport
periodExportOf opts imports nm body =
  case [g | g <- extractStateGraphs (checkedFixture (Text.unlines (imports <> preamble <> body))).tcdModule, g.sgName == nm] of
    (g : _) -> stateGraphToBpmn opts g
    [] -> error ("no state graph named " <> show nm)

-- | Check a fixture, INSISTING that L4 accepts it, as 'DmnExport' does:
-- 'checkWithImports' is 'Left' only when a module does not parse or an import
-- is not found, and a module that does not type-check comes back 'Right',
-- with its errors in 'tcdErrors'. Reading only the 'Left' let a test assert on
-- the export of @WITHIN days OF 2@, which the checker refuses (2026-12-04).
checkedFixture :: Text -> TypeCheckWithDepsResult
checkedFixture src = case checkWithImports emptyVFS src of
  Left errs -> error ("fixture failed to parse: " <> show errs)
  Right r
    | errs@(_ : _) <- filter ((== SError) . TC.severity) r.tcdErrors ->
        error
          ( "fixture failed to typecheck: "
              <> Text.unpack (Text.unlines (concatMap TC.prettyCheckErrorWithContext errs))
          )
    | otherwise -> r

-- | What a module that writes a calendar period imports (Time Units U1).
periodImports :: [Text]
periodImports = ["IMPORT prelude", "IMPORT daydate", "IMPORT periods", ""]

xmlOf :: Text -> [Text] -> Text
xmlOf nm = renderBpmn . exportOf defaultBpmnOptions nm

nodesWhere :: (FlowNode -> Bool) -> BpmnExport -> [FlowNode]
nodesWhere p bx = filter p bx.bxProcess.procNodes

isKind :: (NodeKind -> Bool) -> FlowNode -> Bool
isKind p n = p n.nodeKind

-- | Ids of converging parallel gateways: the joins.
converging :: BpmnExport -> [Text]
converging bx =
  [n.nodeId | n <- bx.bxProcess.procNodes, Gateway ParallelGateway Converging <- [n.nodeKind]]

gateways :: BpmnExport -> [FlowNode]
gateways = nodesWhere (isKind \case Gateway _ _ -> True; _ -> False)

boundaries :: BpmnExport -> [FlowNode]
boundaries = nodesWhere (isKind \case Boundary _ _ -> True; _ -> False)

tasks :: BpmnExport -> [FlowNode]
tasks = nodesWhere (isKind (== Task))

nodeNamed :: BpmnExport -> Text -> Maybe FlowNode
nodeNamed bx nid = find (\n -> n.nodeId == nid) bx.bxProcess.procNodes

-- | Notes carrying a given code, in emission order. @F1@-@F5@ are losses of
-- the notation; @P-…@ are approximations this exporter made.
findingsFor :: Text -> BpmnExport -> [FidelityNote]
findingsFor c bx = [n | n <- bx.bxFidelity.notes, n.code == c]

------------------------------------------------------------------------
-- Reachability, so tests can assert MEANING rather than shape
------------------------------------------------------------------------

-- | Every node reachable from a starting node by following sequence flows.
--
-- This is what lets a test ask \"where does waiting get you?\" instead of \"is
-- there a boundary event?\". The distinction is not academic: the version of
-- this exporter that raced every prohibition backwards had exactly the right
-- /number/ of boundary events, every attribute well-formed, and passed
-- bpmn-moddle with zero warnings.
--
-- A boundary event is /attached/ to its task rather than flowed to, so walking
-- from the task never wanders onto the boundary's arm. That separation is what
-- makes 'raceOutcome' able to see the two arms independently.
reachableFrom :: BpmnExport -> Text -> Set Text
reachableFrom bx = go Set.empty . pure
 where
  go seen [] = seen
  go seen (n : rest)
    | Set.member n seen = go seen rest
    | otherwise =
        go
          (Set.insert n seen)
          ([f.flowTo | f <- bx.bxProcess.procFlows, f.flowFrom == n] <> rest)

-- | Which terminal a path ends at.
data Terminal = ToFulfilled | ToBreach | ToBoth | ToNeither
  deriving stock (Eq, Show)

terminalFrom :: BpmnExport -> Text -> Terminal
terminalFrom bx start =
  case (reachesEnd [PlainEnd], reachesEnd [ErrorEnd, EscalationEnd]) of
    (True, True) -> ToBoth
    (True, False) -> ToFulfilled
    (False, True) -> ToBreach
    (False, False) -> ToNeither
 where
  reached = Set.toList (reachableFrom bx start)
  -- An escalation end is a breach: inside a multi-instance scope a member's
  -- LEST arm ends by THROWING rather than by being an error end, because an
  -- error would cancel the other members. A test asking "does this path reach
  -- breach" is asking about the rule, not about which BPMN event shape carries
  -- it, so both count.
  reachesEnd kinds =
    any
      ( \nid ->
          maybe
            False
            (\n -> case n.nodeKind of EndEvent k -> k `elem` kinds; _ -> False)
            (nodeNamed bx nid)
      )
      reached

-- | The two arms of an obligation's race, as terminals:
-- @(where completing the activity gets you, where the deadline expiring gets
-- you)@.
--
-- For @MUST@ that should be @(ToFulfilled, ToBreach)@ and for @SHANT@ exactly
-- the reverse — which is the entire content of the bug this pins.
raceOutcome :: BpmnExport -> (Terminal, Terminal)
raceOutcome bx = (fromNode taskId, fromNode boundaryId)
 where
  fromNode = maybe ToNeither (terminalFrom bx)
  taskId = listToMaybe [n.nodeId | n <- bx.bxProcess.procNodes, n.nodeKind == Task]
  boundaryId =
    listToMaybe [n.nodeId | n <- bx.bxProcess.procNodes, Boundary _ _ <- [n.nodeKind]]

-- | Converging parallel gateways that cannot possibly receive a token on every
-- incoming flow — i.e. every join this exporter should have declined to draw.
--
-- Two ways a join is unsound, both of which the exporter once emitted happily:
-- an incoming flow that is conditional (it may never fire), and two incoming
-- flows whose sources are mutually exclusive (a boundary event and its own
-- host, since @cancelActivity@ makes them alternatives; or two arms of a common
-- exclusive gateway). This is a token argument, not a shape argument, which is
-- the entire point.
unsoundJoins :: BpmnExport -> [(Text, Text)]
unsoundJoins bx =
  [ (g.nodeId, why)
  | g <- bx.bxProcess.procNodes
  , Gateway ParallelGateway Converging <- [g.nodeKind]
  , let ins = [f | f <- bx.bxProcess.procFlows, f.flowTo == g.nodeId]
  , why <- conditionalIn ins <> exclusivePairs (map (.flowFrom) ins)
  ]
 where
  conditionalIn ins =
    ["conditional incoming flow" | any (isJust . (.flowCondition)) ins]

  exclusivePairs srcs =
    [ "mutually exclusive sources: " <> a <> " and " <> b
    | (a, b) <- distinctPairs srcs
    , exclusive a b
    ]

  distinctPairs xs = [(a, b) | (i, a) <- zip [0 :: Int ..] xs, (j, b) <- zip [0 ..] xs, i < j]

  hostOf nid = case nodeNamed bx nid of
    Just n | Boundary h _ <- n.nodeKind -> Just h
    _ -> Nothing

  -- An interrupting boundary and its host are alternatives, never both.
  attached a b = hostOf a == Just b || hostOf b == Just a

  -- Two arms of one exclusive gateway are alternatives too.
  splitApart a b =
    or
      [ any (Set.member a . reachableFrom bx) [f.flowTo | f <- outs, f.flowId == fi]
          && any (Set.member b . reachableFrom bx) [f.flowTo | f <- outs, f.flowId == fj]
      | x <- bx.bxProcess.procNodes
      , Gateway ExclusiveGateway _ <- [x.nodeKind]
      , let outs = [f | f <- bx.bxProcess.procFlows, f.flowFrom == x.nodeId]
      , (fi, fj) <- distinctPairs (map (.flowId) outs)
      ]

  exclusive a b = attached a b || splitApart a b

------------------------------------------------------------------------
-- Geometry, checked by arithmetic rather than by eye
------------------------------------------------------------------------

-- | Node shapes only: the pool and lane bands are containers and every edge is
-- expected to run through them.
flowNodeShapes :: BpmnExport -> [(Text, Bounds)]
flowNodeShapes bx =
  [(sh.shapeOf, sh.shapeBounds) | sh <- bx.bxDiagram.diagShapes, sh.shapeKind == PlainShape]

segments :: EdgeGeom -> [(Point, Point)]
segments e = zip e.edgeWaypoints (drop 1 e.edgeWaypoints)

-- | Edge segments that pass through a node shape that is not one of their own
-- endpoints. Any hit is a line drawn straight over a box.
--
-- The old router dropped a boundary event's outflow vertically at
-- @task.bx + 72@ — inside the column every task at that rank occupies — and ran
-- it the height of the pool: twelve hits in one exhibit. Nothing in the
-- structural tests could see it, and bpmn-moddle reported zero warnings.
crossings :: BpmnExport -> [(Text, Text)]
crossings bx =
  [ (e.edgeOf, nid)
  | e <- bx.bxDiagram.diagEdges
  , (p, q) <- segments e
  , (nid, b) <- flowNodeShapes bx
  , hits p q b
  , not (endpointInside b (p, q))
  ]
 where
  hits p q b
    | p.ptX == q.ptX =
        p.ptX > b.bx && p.ptX < b.bx + b.bw && overlaps (p.ptY, q.ptY) (b.by, b.by + b.bh)
    | p.ptY == q.ptY =
        p.ptY > b.by && p.ptY < b.by + b.bh && overlaps (p.ptX, q.ptX) (b.bx, b.bx + b.bw)
    | otherwise = False
  overlaps (a1, a2) (c1, c2) = max (min a1 a2) c1 < min (max a1 a2) c2
  endpointInside b (p, q) = any inside [p, q]
   where
    inside pt =
      pt.ptX >= b.bx && pt.ptX <= b.bx + b.bw && pt.ptY >= b.by && pt.ptY <= b.by + b.bh

-- | Pairs of edges whose VERTICAL runs lie on the same x and overlap: two flows
-- drawn as one line, which is a lie about how many there are.
--
-- Horizontal overlap is not checked, because several flows converging on one
-- end event genuinely do meet at its edge — that is what convergence looks
-- like in every BPMN tool. A shared vertical run is different: it is the router
-- putting two independent flows in the same channel.
verticalMerges :: BpmnExport -> [(Text, Text)]
verticalMerges bx =
  [ (a.edgeOf, b.edgeOf)
  | (i, a) <- zip [0 :: Int ..] bx.bxDiagram.diagEdges
  , (j, b) <- zip [0 ..] bx.bxDiagram.diagEdges
  , i < j
  , (p, q) <- segments a
  , (r, w) <- segments b
  , p.ptX == q.ptX
  , r.ptX == w.ptX
  , p.ptX == r.ptX
  , overlapLen (p.ptY, q.ptY) (r.ptY, w.ptY) > 5
  ]
 where
  overlapLen (a1, a2) (c1, c2) = min (max a1 a2) (max c1 c2) - max (min a1 a2) (min c1 c2)

-- | Flows whose target is drawn no further right than their source.
--
-- This is what a cycle costs, stated as arithmetic over the emitted DI rather
-- than as a claim about the layout's internals: the layout ranks a node by its
-- longest path from the start, so on an acyclic graph every flow advances and
-- \"further right\" reliably means \"later\". A back edge cannot advance, and
-- once one node's position is arbitrary so is every position it feeds.
nonAdvancingEdges :: BpmnExport -> [Text]
nonAdvancingEdges bx =
  [ f.flowId
  | f <- bx.bxProcess.procFlows
  , Just s <- [boundsFor f.flowFrom]
  , Just t <- [boundsFor f.flowTo]
  , t.bx <= s.bx
  ]
 where
  boundsFor nid = listToMaybe [b | (n, b) <- flowNodeShapes bx, n == nid]

-- | Ids of every timer boundary event from which a breach terminal is
-- reachable — every place the diagram says \"let the clock run out and you are
-- in breach\".
timersLeadingToBreach :: BpmnExport -> [Text]
timersLeadingToBreach bx =
  [ n.nodeId
  | n <- bx.bxProcess.procNodes
  , Boundary _ (TimerAfter _) <- [n.nodeKind]
  , terminalFrom bx n.nodeId `elem` [ToBreach, ToBoth]
  ]

mentions :: Text -> FidelityNote -> Bool
mentions needle n = Text.isInfixOf needle (n.message <> " " <> n.lost)

-- | A one-obligation graph carrying a given deadline text, built directly
-- rather than parsed. L4 cannot currently spell @WITHIN 30 days@ — the
-- deadline is an expression and comes out as a bare number — but the IR can
-- carry any text, and that is precisely where the duration parser's edge cases
-- live. Testing through a fixture would leave them unreachable.
graphWithDeadline :: Text -> StateGraph
graphWithDeadline due =
  StateGraph
    { sgName = "unit"
    , sgDecide = Nothing
    , sgReaches = []
    , sgStates =
        [ ContractState 0 "initial" InitialState Linear Nothing Nothing
        , ContractState 1 "Fulfilled" TerminalFulfilled Linear Nothing Nothing
        , ContractState 2 "Breach" TerminalBreach Linear Nothing Nothing
        ]
    , sgTransitions =
        [ Transition 0 1 (TransitionLabel (Just "Alice") (Just DMust) "pay" Nothing Nothing (Just due) Nothing Nothing Nothing Nothing Nothing) HenceTransition
        , Transition 0 2 (TransitionLabel Nothing Nothing "timeout" Nothing Nothing Nothing Nothing Nothing Nothing Nothing Nothing) LestTransition
        ]
    , sgInitialState = 0
    }

triggerFor :: Text -> [BoundaryTrigger]
triggerFor due =
  [ t
  | n <- (stateGraphToBpmn defaultBpmnOptions (graphWithDeadline due)).bxProcess.procNodes
  , Boundary _ t <- [n.nodeKind]
  ]

--------------------------------------------------------------------------------
-- Spec
--------------------------------------------------------------------------------

spec :: Spec
spec = do
  describe "a linear HENCE chain" $ do
    let bx = exportOf defaultBpmnOptions "chain" linearSrc
        xml = renderBpmn bx

    it "draws one task per obligation, one start event, and terminals" $ do
      map (.nodeName) (tasks bx) `shouldBe` ["MUST pay", "MUST deliver"]
      length (nodesWhere (isKind (== StartEvent)) bx) `shouldBe` 1
      length (nodesWhere (isKind \case EndEvent _ -> True; _ -> False) bx)
        `shouldSatisfy` (>= 1)

    it "invents no gateway, because the source has no junction" $ do
      gateways bx `shouldBe` []
      xml `shouldSatisfy` not . Text.isInfixOf "Gateway"

    it "wires the start event into the first task" $
      [f.flowTo | f <- bx.bxProcess.procFlows, f.flowFrom == "Start_0"]
        `shouldBe` ["Task_0"]

  describe "LEST is an interrupting boundary event (the one line that fits)" $ do
    let bx = exportOf defaultBpmnOptions "late" lestSrc
        xml = renderBpmn bx

    -- Two obligations, so two boundary events: the LEST reparation is itself a
    -- MUST and gets its own. Each must hang on ITS OWN task, which is the thing
    -- an off-by-one here would break.
    it "hangs each boundary event on the obligation's own task" $
      map (.nodeKind) (boundaries bx)
        `shouldBe` [ Boundary "Task_0" (TimerAfter "P3D")
                   , Boundary "Task_2" (TimerAfter "P1D")
                   ]

    it "is interrupting, and carries an ISO 8601 duration" $ do
      xml `shouldSatisfy` Text.isInfixOf "cancelActivity=\"true\""
      xml `shouldSatisfy` Text.isInfixOf "attachedToRef=\"Task_0\""
      xml `shouldSatisfy` Text.isInfixOf "<bpmn:timeDuration xsi:type=\"bpmn:tFormalExpression\">P3D</bpmn:timeDuration>"

    it "flows from the boundary event to the LEST continuation, not the HENCE one" $ do
      let outOfBoundary = [f.flowTo | f <- bx.bxProcess.procFlows, f.flowFrom == "Boundary_0"]
          outOfTask = [f.flowTo | f <- bx.bxProcess.procFlows, f.flowFrom == "Task_0"]
      outOfBoundary `shouldSatisfy` all (`notElem` outOfTask)
      -- the LEST continuation is itself an obligation, so it got a task
      map (fmap (.nodeName) . nodeNamed bx) outOfBoundary
        `shouldBe` [Just "MUST notify"]

    it "records the assumed unit for a deadline L4 leaves unit-less" $ do
      let assumed = findingsFor "P-DEADLINE-UNIT" bx
      map (.element) assumed `shouldBe` ["Boundary_0", "Boundary_2"]
      map (.severity) assumed `shouldBe` [Advisory, Advisory]
      -- the raw text and what it was read as both reach the reader
      zipWith mentions ["\8216" <> "3" <> "\8217", "\8216" <> "1" <> "\8217"] assumed
        `shouldBe` [True, True]
      map (mentions "P3D") assumed `shouldBe` [True, False]

    it "refuses the assumption under RefuseToGuess, and says so" $ do
      let strict = exportOf (defaultBpmnOptions {optDeadlineUnit = RefuseToGuess}) "late" lestSrc
      map (.nodeKind) (boundaries strict)
        `shouldBe` [ Boundary "Task_0" (WhenCondition "3")
                   , Boundary "Task_2" (WhenCondition "1")
                   ]
      renderBpmn strict `shouldSatisfy` not . Text.isInfixOf "timeDuration"
      map (.element) (findingsFor "P-DEADLINE" strict)
        `shouldBe` ["Boundary_0", "Boundary_2"]

  describe "a CONSIDER is an exclusive gateway whose flows carry the value they select on" $ do
    let bx = exportOf defaultBpmnOptions "after the direction" considerSrc
        flowConds = [c | f <- bx.bxProcess.procFlows, Just c <- [f.flowCondition]]

    it "is one exclusive gateway, and no parallel one" $ do
      map (.nodeKind) (gateways bx) `shouldBe` [Gateway ExclusiveGateway Diverging]
      renderBpmn bx `shouldSatisfy` not . Text.isInfixOf "parallelGateway"

    it "writes each arm's guard on its flow, as the IF does" $
      flowConds `shouldBe` ["d IS dismiss", "d IS `refer back`"]

    it "reports the loss, and names the construct the reader wrote" $
      case findingsFor "P-BRANCHGUARD" (exportOf defaultBpmnOptions "after the direction" considerOtherwiseSrc) of
        [n] -> do
          n.message `shouldSatisfy` Text.isInfixOf "the L4 CONSIDER they came from"
          n.message `shouldSatisfy` not . Text.isInfixOf "IF/ELSE"
        ns -> expectationFailure ("expected one P-BRANCHGUARD, got " <> show (length ns))

    -- An IF always ends in an ELSE, so its arms exhaust the cases; a CONSIDER
    -- does so with an OTHERWISE (or a catch-all variable). Without one the
    -- exporter cannot tell whether the arms cover the type, because the graph
    -- does not carry it: `considerSrc` lists both constructors of its type and
    -- `considerNonExhaustiveSrc` covers 1 and 2 of all the numbers. So it says
    -- what is true of both, and nothing is claimed either way (the second
    -- review, R1; the first wording said "may not cover every case" of both).
    it "claims exhaustiveness only when the arms end in an OTHERWISE" $ do
      let claims e = [Text.isInfixOf "exhaust the cases" n.message | n <- findingsFor "P-BRANCHGUARD" e]
      claims (exportOf defaultBpmnOptions "after the direction" considerOtherwiseSrc) `shouldBe` [True]
      claims (exportOf defaultBpmnOptions "two args" sameDecideTwoArgsSrc) `shouldBe` [True]
      claims bx `shouldBe` [False]
      claims (exportOf defaultBpmnOptions "by code" considerNonExhaustiveSrc) `shouldBe` [False]

    it "says only what is true of a CONSIDER without an OTHERWISE, covering its type or not" $
      sequence_
        [ case findingsFor "P-BRANCHGUARD" e of
            [n] -> do
              n.message `shouldSatisfy` Text.isInfixOf "whether its arms cover every case depends on the type it matches on"
              -- neither direction is asserted
              n.message `shouldSatisfy` not . Text.isInfixOf "may not cover every case"
              n.message `shouldSatisfy` not . Text.isInfixOf "exhaust the cases"
              n.lost `shouldSatisfy` Text.isInfixOf "exhaustiveness, where the arms have it"
            ns -> expectationFailure ("expected one P-BRANCHGUARD, got " <> show (length ns))
        | e <-
            [ bx
            , exportOf defaultBpmnOptions "by code" considerNonExhaustiveSrc
            ]
        ]

    -- N4, and R1 of the second review: the gateway's own <documentation> must
    -- agree with the note. "Exactly one arm applies" is true with an OTHERWISE
    -- and not otherwise (`by code` has no arm for 3).
    it "documents the gateway as a CONSIDER, and as exclusive only where the arms end in an OTHERWISE" $ do
      let docs e = [n.nodeDoc | n <- gateways e]
      docs (exportOf defaultBpmnOptions "after the direction" considerOtherwiseSrc)
        `shouldBe` [Just "CONSIDER: exactly one arm applies, the one the value matches"]
      docs bx
        `shouldBe` [Just "CONSIDER: the arm the value matches applies; the arms may or may not cover every value"]
      docs (exportOf defaultBpmnOptions "by code" considerNonExhaustiveSrc)
        `shouldBe` [Just "CONSIDER: the arm the value matches applies; the arms may or may not cover every value"]

    it "keeps the IF's wording for an IF" $
      case findingsFor "P-BRANCHGUARD" (exportOf defaultBpmnOptions "two args" sameDecideTwoArgsSrc) of
        [n] -> n.message `shouldSatisfy` Text.isInfixOf "the L4 IF/ELSE chain they came from"
        ns -> expectationFailure ("expected one P-BRANCHGUARD, got " <> show (length ns))

    -- A pattern match is not an application of a DECIDE, so the guard shape
    -- must refuse and the gateway must stay opaque, even handed a wiring.
    it "is never wired to a decision, because a pattern match is not one" $ do
      let none = MkDmnWiring {dwNamespace = "ns", dwModel = "m", dwDecisions = mempty}
          wired = exportOf defaultBpmnOptions {optWiring = Just none} "after the direction" considerSrc
      [c | fn <- wired.bxProcess.procNodes, BusinessRule c <- [fn.nodeKind]] `shouldBe` []
      case findingsFor "P-NODMN" wired of
        [n] -> n.message `shouldSatisfy` Text.isInfixOf "is not a bare application of a DECIDE"
        ns -> expectationFailure ("expected one P-NODMN, got " <> show (length ns))
      length (findingsFor "P-BRANCHGUARD" wired) `shouldBe` 1

  describe "RAND and ROR are different gateways (the P0 bug, at the surface)" $ do
    let randBx = exportOf defaultBpmnOptions "split" randSrc
        rorBx = exportOf defaultBpmnOptions "split" rorSrc
        randXml = renderBpmn randBx

    it "RAND is a parallel gateway" $ do
      map (.nodeKind) (gateways randBx)
        `shouldBe` [Gateway ParallelGateway Diverging]
      randXml `shouldSatisfy` Text.isInfixOf "<bpmn:parallelGateway"
      randXml `shouldSatisfy` not . Text.isInfixOf "exclusiveGateway"

    it "ROR is an exclusive gateway" $ do
      map (.nodeKind) (gateways rorBx)
        `shouldBe` [Gateway ExclusiveGateway Diverging]
      renderBpmn rorBx `shouldSatisfy` Text.isInfixOf "<bpmn:exclusiveGateway"
      renderBpmn rorBx `shouldSatisfy` not . Text.isInfixOf "parallelGateway"

    -- The whole point: a test that passed for both would be worthless.
    it "the two documents differ" $
      randXml `shouldNotBe` renderBpmn rorBx

    it "the sources differ in exactly one token" $
      length (filter id (zipWith (/=) randSrc rorSrc)) `shouldBe` 1

    it "does not invent a join when a branch can escape to BREACH" $ do
      map (.nodeKind) (gateways randBx) `shouldBe` [Gateway ParallelGateway Diverging]
      case findingsFor "P-NOJOIN" randBx of
        [f] -> do
          -- the stated reason must be the one that actually applied
          f `shouldSatisfy` mentions "BREACH"
          -- and it must not repeat the false consolation that the conjunction
          -- survives because all tokens get consumed: an error end abandons
          -- its siblings
          f.lost `shouldSatisfy` Text.isInfixOf "abandons"
        other -> expectationFailure ("expected one P-NOJOIN, got " <> show (length other))

    it "does join when every branch delivers exactly one token, one way" $ do
      let joined = exportOf defaultBpmnOptions "both" randJoinSrc
      map (.nodeKind) (gateways joined)
        `shouldBe` [ Gateway ParallelGateway Diverging
                   , Gateway ParallelGateway Converging
                   ]
      findingsFor "P-NOJOIN" joined `shouldBe` []
      -- and the join sits between the branches and the end event, waiting for
      -- one token from each
      [f.flowTo | f <- joined.bxProcess.procFlows, f.flowFrom == "Join_0"]
        `shouldSatisfy` all (Text.isPrefixOf "End_")
      length [f | f <- joined.bxProcess.procFlows, f.flowTo == "Join_0"] `shouldBe` 2

      -- The preconditions, asserted rather than assumed. This is the ONLY case
      -- in the suite where a join is drawn, so it is the only thing standing
      -- between us and a regression that made 'tokenProof' always fail: three
      -- decline reproductions would all still pass while the exporter quietly
      -- stopped drawing conjunctions altogether.
      --
      -- It is also fragile in a specific way. Add a WITHIN to either branch and
      -- it grows a lapse timer, every branch gains a second route, and this
      -- becomes a fourth decline case — which is exactly how handover.l4
      -- stopped being the join exhibit. So the absence of a boundary event and
      -- of any condition is checked here, loudly, rather than left to whoever
      -- next edits the fixture.
      boundaries joined `shouldBe` []
      map (.flowCondition) joined.bxProcess.procFlows `shouldSatisfy` all isNothing

    -- Reproductions of the three ways a reachability proof draws a deadlock.
    -- Each of these once emitted a converging parallel gateway waiting for more
    -- tokens than can ever arrive, and emitted no fidelity note about it.
    it "declines when a lapse timer gives a branch two exclusive routes" $ do
      let bx = exportOf defaultBpmnOptions "both" randDeadlockSrc
      converging bx `shouldBe` []
      map (.code) (findingsFor "P-NOJOIN" bx) `shouldBe` ["P-NOJOIN"]
      findingsFor "P-NOJOIN" bx `shouldSatisfy` all (mentions "routes")

    it "declines when a ROR inside a branch fires only one of two edges" $ do
      let bx = exportOf defaultBpmnOptions "mixed" rorInRandSrc
      converging bx `shouldBe` []
      findingsFor "P-NOJOIN" bx `shouldSatisfy` ((== 1) . length)

    it "declines when a branch reaches the join by a conditional flow" $ do
      let bx = exportOf defaultBpmnOptions "mixed" guardInRandSrc
      converging bx `shouldBe` []
      findingsFor "P-NOJOIN" bx `shouldSatisfy` all (mentions "conditional")

    it "nested RANDs: the inner one reports a folded join, not a failed one" $ do
      let nested = exportOf defaultBpmnOptions "nested" nestedJoinSrc
      -- whatever it decides, it must never leave an unsound join behind
      unsoundJoins nested `shouldBe` []

  describe "terminals" $ do
    let bx = exportOf defaultBpmnOptions "chain" linearSrc
        xml = renderBpmn bx

    it "a breach terminal is an error end event" $ do
      let breaches = [n | n <- bx.bxProcess.procNodes, n.nodeKind == EndEvent ErrorEnd]
      map (.nodeName) breaches `shouldBe` ["Breach"]
      xml `shouldSatisfy` Text.isInfixOf "<bpmn:errorEventDefinition"
      xml `shouldSatisfy` Text.isInfixOf "<bpmn:error id=\"Error_breach\""

    it "a fulfilled terminal is a plain end event" $
      [n.nodeName | n <- bx.bxProcess.procNodes, n.nodeKind == EndEvent PlainEnd]
        `shouldBe` ["Fulfilled"]

  describe "lanes" $ do
    let bx = exportOf defaultBpmnOptions "chain" linearSrc

    it "gives each party a lane, in source order, plus one for the unassigned" $
      map (.laneName) bx.bxProcess.procLanes
        `shouldBe` ["Alice", "Bob", "(unassigned)"]

    it "puts each obligation's task in its bearer's lane" $ do
      let laneOf nm = [l.laneNodes | l <- bx.bxProcess.procLanes, l.laneName == nm]
      laneOf "Alice" `shouldBe` [["Task_0", "Boundary_0"]]
      laneOf "Bob" `shouldBe` [["Task_1", "Boundary_1"]]

    it "drops nobody: events with no party land in the default lane" $ do
      let assigned = concatMap (.laneNodes) bx.bxProcess.procLanes
      sort assigned `shouldBe` sort (map (.nodeId) bx.bxProcess.procNodes)

    it "wraps the lanes in exactly one pool" $ do
      fmap (.participantId) bx.bxCollaboration `shouldBe` Just "Participant_chain"
      length (Text.breakOnAll "<bpmn:participant" (renderBpmn bx)) `shouldBe` 1

  describe "a deadline that is not a duration" $ do
    let bx = exportOf defaultBpmnOptions "deferred" opaqueDeadlineSrc
        xml = renderBpmn bx

    it "emits no timer and no invented duration" $ do
      xml `shouldSatisfy` not . Text.isInfixOf "timerEventDefinition"
      xml `shouldSatisfy` not . Text.isInfixOf "timeDuration"

    it "keeps the raw text as a condition instead" $
      map (.nodeKind) (boundaries bx)
        `shouldBe` [Boundary "Task_0" (WhenCondition "grace")]

    it "names the offending deadline in the fidelity report, loudly" $
      case findingsFor "P-DEADLINE" bx of
        [f] -> do
          f `shouldSatisfy` mentions "\8216grace\8217"
          f.severity `shouldBe` Blocking
          f.element `shouldBe` "Boundary_0"
        other -> expectationFailure ("expected one P-DEADLINE note, got " <> show (length other))

    -- The anchored form is not a missing unit, and the note used to say it
    -- was (adversarial pass of 2026-09-16, R1-2). It is carried as a condition
    -- all the same: the exporter resolves no anchor, even THE ARMING.
    describe "an anchored deadline is reported as anchored, not as unitless" $ do
      let anchored = exportOf defaultBpmnOptions "anchored" anchoredDeadlineSrc
          applied = exportOf defaultBpmnOptions "anchored" appliedDeadlineSrc
          appliedAnchored = exportOf defaultBpmnOptions "anchored" appliedAnchoredDeadlineSrc
          quoted = exportOf defaultBpmnOptions "anchored" quotedDeadlineSrc
          quotedAnchored = exportOf defaultBpmnOptions "anchored" quotedAnchoredDeadlineSrc
          theNote ex = case findingsFor "P-DEADLINE" ex of
            [f] -> pure f
            other -> do
              expectationFailure ("expected one P-DEADLINE note, got " <> show (length other))
              error "unreachable"

      it "carries the anchored text as a condition, no timer" $
        map (.nodeKind) (boundaries anchored)
          `shouldBe` [Boundary "Task_0" (WhenCondition "30 OF THE ARMING")]

      it "names the anchor, and does not call the unit unreadable" $ do
        f <- theNote anchored
        f.severity `shouldBe` Blocking
        f `shouldSatisfy` mentions "is anchored: the duration counts from THE ARMING"
        f `shouldSatisfy` not . mentions "no unit could be read"

      it "brackets an applied duration in the label, so the call's OF is not an anchor" $ do
        map (.nodeKind) (boundaries applied)
          `shouldBe` [Boundary "Task_0" (WhenCondition "(grace OF 2)")]
        f <- theNote applied
        f `shouldSatisfy` mentions "no unit could be read"
        f `shouldSatisfy` not . mentions "is anchored"
        map (.nodeDoc) (tasks applied)
          `shouldSatisfy` all (maybe False (\d -> Text.isInfixOf "WITHIN (grace OF 2)" d && not (Text.isInfixOf "OF THE" d)))

      it "and an applied duration under an anchor is anchored, at the outer OF only" $ do
        map (.nodeKind) (boundaries appliedAnchored)
          `shouldBe` [Boundary "Task_0" (WhenCondition "(grace OF 2) OF THE ARMING")]
        f <- theNote appliedAnchored
        f `shouldSatisfy` mentions "counts from THE ARMING"

      -- The OF inside a backticked name is part of the name (round 2,
      -- R2-SEM-2): it used to be read as the anchor, so an unanchored
      -- `days OF grace` was "anchored: the duration counts from grace`".
      it "reads a backticked name that spells OF as one word, not as an anchor" $ do
        map (.nodeKind) (boundaries quoted)
          `shouldBe` [Boundary "Task_0" (WhenCondition "`days OF grace`")]
        f <- theNote quoted
        f `shouldSatisfy` mentions "no unit could be read"
        f `shouldSatisfy` not . mentions "is anchored"

      it "and an anchor after a backticked name is the anchor, whatever the name spells" $ do
        map (.nodeKind) (boundaries quotedAnchored)
          `shouldBe` [Boundary "Task_0" (WhenCondition "`days OF grace` OF THE ARMING")]
        f <- theNote quotedAnchored
        f `shouldSatisfy` mentions "counts from THE ARMING,"
        f `shouldSatisfy` not . mentions "counts from grace"

      -- and the third shape parseDuration cannot read: a BEFORE date, which is
      -- an instant, not a duration with a unit
      it "a BEFORE date is reported as a date, not as unitless" $ do
        let dated = exportOf defaultBpmnOptions "dated" beforeDeadlineSrc
        map (.nodeKind) (boundaries dated)
          `shouldBe` [Boundary "Task_0" (WhenCondition "BEFORE closing")]
        f <- theNote dated
        f.severity `shouldBe` Blocking
        f `shouldSatisfy` mentions "is a date, an absolute instant"
        f `shouldSatisfy` not . mentions "no unit could be read"
        f `shouldSatisfy` not . mentions "is anchored"

  -- The opening edge is never drawn, and the note says so on every AFTER.
  -- What it says about the CLOSING edge must depend on that edge's shape:
  -- only a bare WITHIN re-anchors on the opening (§5.1.2.2), so only there
  -- is a timer drawn from the task's start measured from the wrong point.
  -- Before the adversarial pass of 2026-09-16 (R1-1) the re-anchor sentence
  -- and its "lost" line went out for every shape — including the demoted
  -- join-line WITHIN, whose P30D timer on the multi-instance task IS measured
  -- from the arming the evaluator uses (run-after.l4, `fork bounded as a
  -- whole`: [3, 30], not [3, 33]).
  describe "the window's opening edge (AFTER) says what shape of closing edge it met" $ do
    let noteOf nm src = case findingsFor "P-WINDOW-OPENING" (exportOf defaultBpmnOptions nm src) of
          [f] -> pure f
          other -> do
            expectationFailure ("expected one P-WINDOW-OPENING note, got " <> show (length other))
            error "unreachable"
        measuredWrong f = mentions "measured from the wrong point" f && mentions "the point the closing edge is measured from" f

    it "a bare WITHIN re-anchors, so the timer is measured from the wrong point" $ do
      f <- noteOf "window" afterBareSrc
      f.severity `shouldBe` Blocking
      f `shouldSatisfy` measuredWrong

    it "an anchored WITHIN does not, and the note names the anchor" $ do
      f <- noteOf "window" afterAnchoredSrc
      f `shouldSatisfy` mentions "anchored OF THE ARMING"
      f `shouldSatisfy` not . measuredWrong

    it "a bare WITHIN spelled with a backticked name that says OF is still bare" $ do
      f <- noteOf "window" afterQuotedSrc
      f `shouldSatisfy` measuredWrong
      f `shouldSatisfy` not . mentions "anchored OF"

    it "a BEFORE date is an instant the opening does not move" $ do
      f <- noteOf "window" afterBeforeSrc
      f `shouldSatisfy` mentions "BEFORE date"
      f `shouldSatisfy` not . measuredWrong

    it "no closing edge: the window never closes" $ do
      f <- noteOf "window" afterAloneSrc
      f `shouldSatisfy` mentions "no closing edge"
      f `shouldSatisfy` not . measuredWrong

    it "a join line's WITHIN demoted to the member is measured from the arming: the right point" $ do
      let bx = exportOf defaultBpmnOptions "group" afterDemotedSrc
      map (.nodeKind) (boundaries bx) `shouldBe` [Boundary "Task_0" (TimerAfter "P30D")]
      f <- noteOf "group" afterDemotedSrc
      f `shouldSatisfy` mentions "join line's WITHIN"
      f `shouldSatisfy` mentions "measured from the right point"
      f `shouldSatisfy` not . measuredWrong
      findingsFor "P-JOIN-DEADLINE" bx `shouldBe` []

    it "the control: no AFTER, no note" $
      findingsFor "P-WINDOW-OPENING" (exportOf defaultBpmnOptions "rule" mustSrc) `shouldBe` []

  -- An interrupting boundary event is a race between "the activity completed"
  -- and "the trigger fired". For a prohibition the L4 runtime races them the
  -- other way round from every other modal (Machine.hs: deadline expiry =>
  -- "Prohibition was RESPECTED" => HENCE; act performed => "Prohibition
  -- violated" => LEST), and this exporter originally wired it the obvious way,
  -- drawing "wait 30 days and you are in breach" for a rule that says the
  -- opposite.
  --
  -- Every assertion here is about where a path GOES, never about what shapes
  -- exist. The broken version had the right shapes.
  describe "a prohibition races its two arms the other way round" $ do
    let shant = exportOf defaultBpmnOptions "rule" shantSrc
        must = exportOf defaultBpmnOptions "rule" mustSrc

    it "SHANT: performing the act breaches; the deadline passing fulfils" $
      raceOutcome shant `shouldBe` (ToBreach, ToFulfilled)

    -- The control. Without it, an exporter that emitted no timers at all, or
    -- wired both arms to Fulfilled, would satisfy every SHANT assertion above.
    -- Do not delete this as redundant: it is the reason the others mean
    -- anything.
    it "MUST: the mirror image, and it must be the mirror image" $
      raceOutcome must `shouldBe` (ToFulfilled, ToBreach)

    it "no timer leads to breach under a prohibition; under MUST one does" $ do
      timersLeadingToBreach shant `shouldBe` []
      timersLeadingToBreach must `shouldSatisfy` ((== 1) . length)

    it "the sources differ in exactly one token" $
      length (filter id (zipWith (/=) shantSrc mustSrc)) `shouldBe` 1

    -- The WITHIN is drawn, not confessed: BPMN expresses this race natively,
    -- so there is nothing to lose and nothing to report.
    it "keeps the deadline as a real timer rather than dropping it" $ do
      map (.nodeKind) (boundaries shant)
        `shouldBe` [Boundary "Task_0" (TimerAfter "P30D")]
      renderBpmn shant `shouldSatisfy` Text.isInfixOf "<bpmn:timeDuration"

    it "files no fidelity note for a race the notation can express" $
      findingsFor "P-PROHIBITION" shant `shouldBe` []

    it "says on the elements which arm is which, since the shapes cannot" $ do
      map (.nodeDoc) (boundaries shant)
        `shouldSatisfy` all (maybe False (Text.isInfixOf "prohibition is respected"))
      map (.nodeDoc) (tasks shant)
        `shouldSatisfy` all (maybe False (Text.isInfixOf "LEST arm"))

    -- <documentation> is not what a reader sees. The boundary's NAME is drawn
    -- on the diagram, and if it simply took whatever the extractor put on the
    -- LEST edge it would read "violation" — which is the right word for that
    -- edge (L4.StateGraph.lestArmWording) and the wrong one for this node,
    -- because raceArms puts this node on the arm that means the prohibition was
    -- RESPECTED. No amount of correct wiring underneath fixes a label that says
    -- the opposite of what the arm means, which is why triggerName names a
    -- prohibition's boundary itself instead of borrowing.
    --
    -- The opaque-deadline pair is what pins this: with a parseable WITHIN the
    -- name is "after P30D" and the borrowing never shows.
    describe "and the label a reader actually sees says so too" $ do
      let shantO = exportOf defaultBpmnOptions "rule" shantOpaqueSrc
          mustO = exportOf defaultBpmnOptions "rule" mustOpaqueSrc

      it "never calls the compliance arm a timeout or a violation" $ do
        map (.nodeName) (boundaries shantO)
          `shouldSatisfy` all
            (\n -> not (Text.isInfixOf "timeout" n) && not (Text.isInfixOf "violation" n))
        map (.nodeName) (boundaries shantO)
          `shouldSatisfy` all (Text.isInfixOf "not performed")
        map (.nodeName) (boundaries shant)
          `shouldSatisfy` all (Text.isInfixOf "not performed")

      -- The control, and it is the whole of the evidence: MUST must KEEP the
      -- word. Suppressing "timeout" everywhere would pass the assertion above
      -- while destroying the one place the label is true.
      it "but an obligation keeps it, because for an obligation it is true" $
        map (.nodeName) (boundaries mustO) `shouldBe` ["timeout"]

      it "and the arms are still raced the right way round without a timer" $ do
        raceOutcome shantO `shouldBe` (ToBreach, ToFulfilled)
        raceOutcome mustO `shouldBe` (ToFulfilled, ToBreach)

      -- A prohibition with no WITHIN at all still gets a boundary event, since
      -- BPMN has no untriggered one. Naming that "deadline passes" would assert
      -- a deadline the rule does not have — the same class of mistake as the
      -- one above, in the opposite direction.
      --
      -- It went further than that. This node is the COMPLIANCE arm, reached
      -- only by the deadline passing, and with no WITHIN nothing reaches it at
      -- all: measured, `PARTY Alice SHANT notify LEST …` run to
      -- (WAITUNTIL 1000) leaves the prohibition standing as a residual. So
      -- both halves of the element have to say that, and they now do — where
      -- once the name said "the act is not performed" and the condition
      -- underneath it said "violation", one element asserting both arms.
      it "and claims no deadline where the rule set none" $ do
        let bare =
              exportOf
                defaultBpmnOptions
                "rule"
                ["`rule` MEANS", "  PARTY Alice", "  SHANT notify"]
        map (.nodeName) (boundaries bare) `shouldBe` [noTriggerWording]
        map (.nodeKind) (boundaries bare)
          `shouldBe` [Boundary "Task_0" (WhenCondition noTriggerWording)]
        raceOutcome bare `shouldBe` (ToBreach, ToFulfilled)

      it "does not let the LEST caption leak onto the compliance arm" $ do
        -- The SHANT's own LEST edge says "violation" (lestArmWording). That is
        -- the right word for the edge and the wrong one for this node.
        let bare =
              exportOf
                defaultBpmnOptions
                "rule"
                [ "`rule` MEANS"
                , "  PARTY Alice"
                , "  SHANT notify"
                , "  LEST (PARTY Bob MUST pay WITHIN 5)"
                ]
            firstBoundary = take 1 (boundaries bare)
        map (.nodeName) firstBoundary `shouldBe` [noTriggerWording]
        map (.nodeKind) firstBoundary
          `shouldBe` [Boundary "Task_0" (WhenCondition noTriggerWording)]
        renderBpmn bare
          `shouldNotSatisfy` Text.isInfixOf "<bpmn:condition xsi:type=\"bpmn:tFormalExpression\">violation<"

  -- The BPMN goldens do NOT pin these. Measured: replacing every case of
  -- lestArmWording with a distinct nonsense string and re-exporting the three
  -- committed examples moves exactly ONE line — handover.bpmn:41's
  -- name="timeout" — and leaves offering.bpmn and consultation.bpmn
  -- byte-identical. offering's prohibitions never reach the fallback
  -- (triggerName's DMustNot clause matches first) and consultation is all-MAY
  -- with no LEST. So the goldens would survive any wrong caption for SHANT, for
  -- MAY, and for every no-WITHIN shape; only these assertions catch those.
  describe "the LEST caption where BPMN actually consumes it" $ do
    -- An opaque WITHIN is the only path on which an obligation's boundary is
    -- named after the LEST caption; a parseable one becomes "after P30D".
    let named nm src = map (.nodeName) (boundaries (exportOf defaultBpmnOptions nm src))
        rule modal extra =
          ["`rule` MEANS", "  PARTY Alice", "  " <> modal <> " notify"] <> extra

    it "gives an obligation with an opaque deadline the word timeout" $
      named "rule" (["`grace` MEANS 30", ""] <> rule "MUST" ["  WITHIN grace", "  LEST BREACH"])
        `shouldBe` ["timeout"]

    it "gives a permission with an opaque deadline the word lapses" $
      named "rule" (["`grace` MEANS 30", ""] <> rule "MAY" ["  WITHIN grace", "  LEST BREACH"])
        `shouldBe` ["lapses"]

    -- The synthesised lapse timer takes its word from lestArmWording too,
    -- rather than spelling it a second time here.
    it "spells the synthesised MAY lapse timer the same way" $
      map (.nodeName) (boundaries (exportOf defaultBpmnOptions "optional" mayNoLestSrc))
        `shouldBe` ["after P30D"]

    it "names no trigger on an obligation the rule gave no deadline" $ do
      named "rule" (rule "MUST" ["  LEST BREACH"]) `shouldBe` [noTriggerWording]
      named "rule" (rule "MAY" ["  LEST BREACH"]) `shouldBe` [noTriggerWording]

    -- The default-LEST × no-WITHIN cell. Nothing asserted this before, and it
    -- is the shape that moved most of the checked-in state-graph diagrams.
    it "does the same when the LEST was defaulted rather than written" $
      named "rule" (rule "MUST" []) `shouldBe` [noTriggerWording]

  describe "a permission that lapses" $ do
    let bx = exportOf defaultBpmnOptions "optional" mayNoLestSrc

    -- Machine.hs routes expiry of an unexercised MAY to FULFILLED, so the
    -- timer has a knowable destination and the deadline can be DRAWN rather
    -- than confessed. This used to emit nothing at all: four real deadlines
    -- vanished from handover.bpmn without a word.
    it "draws the deadline as a timer instead of dropping it" $ do
      map (.nodeKind) (boundaries bx)
        `shouldBe` [Boundary "Task_0" (TimerAfter "P30D")]
      renderBpmn bx `shouldSatisfy` Text.isInfixOf "<bpmn:timeDuration"

    it "sends the lapse where HENCE goes, not to breach" $
      raceOutcome bx `shouldBe` (ToFulfilled, ToFulfilled)

    it "files no undrawn-deadline note, because nothing was undrawn" $
      findingsFor "P-DEADLINE-UNDRAWN" bx `shouldBe` []

    -- F5 used to say "every threshold and deadline drawn here", which asserts
    -- that they all were. When four of them were not, that made F5 itself a
    -- false statement.
    it "and F5 no longer implies every deadline made it into the diagram" $
      map (.message) (findingsFor "F5" bx)
        `shouldSatisfy` all (\m -> Text.isInfixOf "does appear" m && not (Text.isInfixOf "every threshold and deadline drawn" m))

  describe "a PROVIDED guard" $ do
    let bx = exportOf defaultBpmnOptions "guarded" guardSrc
        xml = renderBpmn bx
        conditions = [c | f <- bx.bxProcess.procFlows, Just c <- [f.flowCondition]]

    it "rides on the task's normal outgoing flow, and only that one" $ do
      [(f.flowFrom, f.flowCondition) | f <- bx.bxProcess.procFlows, isJust f.flowCondition]
        `shouldBe` [("Task_0", listToMaybe conditions)]
      length conditions `shouldBe` 1

    it "is emitted as a formal expression" $ do
      xml `shouldSatisfy` Text.isInfixOf "<bpmn:conditionExpression xsi:type=\"bpmn:tFormalExpression\">"
      -- whatever prettyLayout gave us, both operands survive into the XML
      xml `shouldSatisfy` Text.isInfixOf "amt"
      xml `shouldSatisfy` Text.isInfixOf "100"

    it "reports the guard body as opaque (F4) and the vacuity it creates (F3)" $ do
      map (.element) (findingsFor "F4" bx) `shouldBe` ["Task_0"]
      map (.element) (findingsFor "F3" bx) `shouldBe` ["Task_0"]
      map (.severity) (findingsFor "F4" bx) `shouldBe` [Lossy]
      map (.severity) (findingsFor "F3" bx) `shouldBe` [Blocking]

    it "reports neither for an unguarded obligation" $ do
      let plain = exportOf defaultBpmnOptions "chain" linearSrc
      findingsFor "F4" plain `shouldBe` []
      findingsFor "F3" plain `shouldBe` []

  describe "reading a deadline as an ISO 8601 duration" $ do
    let cases =
          [ ("30 days", TimerAfter "P30D")
          , ("1 day", TimerAfter "P1D")
          , ("2 weeks", TimerAfter "P2W")
          , ("6 months", TimerAfter "P6M")
          , ("1 year", TimerAfter "P1Y")
          , ("3 hours", TimerAfter "PT3H")
          , ("45 minutes", TimerAfter "PT45M")
          , -- already a duration: passed through untouched
            ("P30D", TimerAfter "P30D")
          , ("PT2H30M", TimerAfter "PT2H30M")
          , -- a bare number, under the default AssumeDays policy
            ("30", TimerAfter "P30D")
          , -- and everything we will not invent a duration for
            ("P30", WhenCondition "P30")
          , ("later", WhenCondition "later")
          , ("30 fortnights", WhenCondition "30 fortnights")
          , ("1.5 days", WhenCondition "1.5 days")
          , ("`grace period`", WhenCondition "`grace period`")
          ]
    forM_ cases \(due, expected) ->
      it (Text.unpack (due <> " → " <> Text.pack (show expected))) $
        triggerFor due `shouldBe` [expected]

  -- Time Units U1, condition 7 (EVERY-EACH-QUANTIFIER-SPEC, "U1, marked
  -- accept, option B"): a period of days or weeks from the periods library is
  -- a timer, as a bare number is; one of months or years is not. These
  -- fixtures go through the API's pipeline, which names the library
  -- project:/periods.l4, so they name that module as the library, as a caller
  -- that has judged it would; which modules the CLI takes for the library is
  -- tested in tests-cli (CliTest.DmnBpmn).
  describe "a calendar period from the periods library (Time Units U1)" $ do
    let api =
          defaultBpmnOptions
            { optLibraryModules =
                LibraryModulesAt (Map.singleton (toNormalizedUri (Uri "project:/periods.l4")) "periods.l4")
            }
        duty d =
          [ "`late` MEANS"
          , "  PARTY Alice"
          , "  MUST pay"
          , "  WITHIN " <> d
          , "  HENCE FULFILLED"
          , "  LEST BREACH"
          ]
        within opts d = periodExportOf opts periodImports "late" (duty d)
        severities c bx = map (.severity) (findingsFor c bx)

    it "draws a period of days as a timer of days, with an advisory note" $ do
      let bx = within api "2 days"
      map (.nodeKind) (boundaries bx) `shouldBe` [Boundary "Task_0" (TimerAfter "P2D")]
      severities "P-DEADLINE-PERIOD" bx `shouldBe` [Advisory]
      findingsFor "P-DEADLINE-UNIT" bx `shouldBe` []
      findingsFor "P-DEADLINE" bx `shouldBe` []

    -- Unbracketed, `WITHIN days OF 2` is the anchored form, which the
    -- checker refuses; the bracketed call is the period.
    it "reads the period written as a call with OF, in brackets" $
      map (.nodeKind) (boundaries (within api "(days OF 2)"))
        `shouldBe` [Boundary "Task_0" (TimerAfter "P2D")]

    it "draws a period of weeks as a timer of seven days a week" $
      map (.nodeKind) (boundaries (within api "3 weeks"))
        `shouldBe` [Boundary "Task_0" (TimerAfter "P21D")]

    it "gives a period of no days no timer, and a blocking note" $ do
      let bx = within api "0 days"
      map (.nodeKind) (boundaries bx) `shouldBe` [Boundary "Task_0" (WhenCondition "(days OF 0)")]
      severities "P-DEADLINE-PERIOD" bx `shouldBe` [Blocking]

    it "draws a period on the obligation a HENCE leads to" $ do
      let bx = periodExportOf api periodImports "late"
            [ "`late` MEANS"
            , "  PARTY Alice"
            , "  MUST pay"
            , "  WITHIN 30"
            , "  HENCE (PARTY Bob MUST deliver WITHIN 2 weeks LEST BREACH)"
            , "  LEST BREACH"
            ]
      [k | Boundary "Task_1" k <- map (.nodeKind) (boundaries bx)] `shouldBe` [TimerAfter "P14D"]
      severities "P-DEADLINE-PERIOD" bx `shouldBe` [Advisory]

    it "draws a period on each member of an EVERY" $ do
      let bx = periodExportOf api periodImports "group"
            [ "`group` MEANS"
            , "  EVERY p"
            , "    MUST pay"
            , "    WITHIN 2 days"
            , "    ONCE ALL HAVE"
            , "    HENCE FULFILLED"
            , "    LEST BREACH"
            ]
          kinds = [k | Boundary _ k <- map (.nodeKind) (boundaries bx)]
      kinds `shouldSatisfy` elem (TimerAfter "P2D")
      kinds `shouldSatisfy` notElem (WhenCondition "(days OF 2)")
      severities "P-DEADLINE-PERIOD" bx `shouldSatisfy` elem Advisory

    it "gives a period of months no timer, and a blocking note" $ do
      let bx = within api "2 months"
      map (.nodeKind) (boundaries bx) `shouldBe` [Boundary "Task_0" (WhenCondition "(months OF 2)")]
      severities "P-DEADLINE-PERIOD" bx `shouldBe` [Blocking]

    it "gives a period of years no timer, and a blocking note" $ do
      let bx = within api "1 years"
      map (.nodeKind) (boundaries bx) `shouldBe` [Boundary "Task_0" (WhenCondition "(years OF 1)")]
      severities "P-DEADLINE-PERIOD" bx `shouldBe` [Blocking]

    -- The singulars (card PW, 2026-12-04) are the library's aliases of the
    -- plurals, so a call resolves to the singular's own name, `_ day`, and
    -- the lowering must read it as the plural's unit, whatever the count.
    it "draws a singular day or week as its plural, with any count" $ do
      let one = within api "1 day"
      map (.nodeKind) (boundaries one) `shouldBe` [Boundary "Task_0" (TimerAfter "P1D")]
      severities "P-DEADLINE-PERIOD" one `shouldBe` [Advisory]
      map (.nodeKind) (boundaries (within api "3 day")) `shouldBe` [Boundary "Task_0" (TimerAfter "P3D")]
      map (.nodeKind) (boundaries (within api "1 week")) `shouldBe` [Boundary "Task_0" (TimerAfter "P7D")]
      map (.nodeKind) (boundaries (within api "2 week")) `shouldBe` [Boundary "Task_0" (TimerAfter "P14D")]

    -- `calendar days` and `calendar day` (card PW2, 2026-12-04) are aliases
    -- of `days`, each resolving to its own name.
    it "draws calendar days, plural or singular, as days" $ do
      let three = within api "3 `calendar days`"
      map (.nodeKind) (boundaries three) `shouldBe` [Boundary "Task_0" (TimerAfter "P3D")]
      severities "P-DEADLINE-PERIOD" three `shouldBe` [Advisory]
      map (.nodeKind) (boundaries (within api "1 `calendar day`")) `shouldBe` [Boundary "Task_0" (TimerAfter "P1D")]
      map (.nodeKind) (boundaries (within api "2 `calendar day`")) `shouldBe` [Boundary "Task_0" (TimerAfter "P2D")]

    it "gives a singular period of no days the note its plural gets" $ do
      let bx = within api "0 day"
      map (.nodeKind) (boundaries bx) `shouldBe` [Boundary "Task_0" (WhenCondition "(day OF 0)")]
      severities "P-DEADLINE-PERIOD" bx `shouldBe` [Blocking]

    it "gives a singular month or year no timer, and a blocking note, as its plural" $ do
      let m = within api "1 month"
          y = within api "2 year"
      map (.nodeKind) (boundaries m) `shouldBe` [Boundary "Task_0" (WhenCondition "(month OF 1)")]
      severities "P-DEADLINE-PERIOD" m `shouldBe` [Blocking]
      map (.nodeKind) (boundaries y) `shouldBe` [Boundary "Task_0" (WhenCondition "(year OF 2)")]
      severities "P-DEADLINE-PERIOD" y `shouldBe` [Blocking]

    it "gives a period of days whose count is not written out no timer" $ do
      let bx = periodExportOf api periodImports "late" (["`grace` MEANS 3", ""] <> duty "grace days")
      map (.nodeKind) (boundaries bx) `shouldBe` [Boundary "Task_0" (WhenCondition "(days OF grace)")]
      severities "P-DEADLINE-PERIOD" bx `shouldBe` [Blocking]

    -- The controls: the same spelling, where it is not the library's. Each one
    -- first draws the library's period, so that it cannot pass while every
    -- period is missed: measured 2026-12-04, when these three passed and the
    -- tests above them all failed.
    let drawsTheLibrarys =
          map (.nodeKind) (boundaries (within api "2 days"))
            `shouldBe` [Boundary "Task_0" (TimerAfter "P2D")]

    it "draws no timer when the pipeline's library is not read as the API's, and says why" $ do
      drawsTheLibrarys
      let bx = within defaultBpmnOptions "2 days"
      map (.nodeKind) (boundaries bx) `shouldBe` [Boundary "Task_0" (WhenCondition "(days OF 2)")]
      findingsFor "P-DEADLINE" bx `shouldBe` []
      case findingsFor "P-DEADLINE-PERIOD" bx of
        [f] -> do
          f.severity `shouldBe` Blocking
          f `shouldSatisfy` mentions "not taken for the periods library"
        other -> expectationFailure ("expected one P-DEADLINE-PERIOD note, got " <> show (length other))

    it "does not take a module's own days for the library's" $ do
      drawsTheLibrarys
      let bx = periodExportOf api ["IMPORT prelude", "IMPORT daydate", ""] "late" $
            [ "GIVEN n IS A NUMBER"
            , "GIVETH A PERIOD"
            , "n `days` MEANS PERIOD_COUNTED_BY (GIVEN d YIELD d PLUS n)"
            , ""
            ] <> duty "2 days"
      map (.nodeKind) (boundaries bx) `shouldBe` [Boundary "Task_0" (WhenCondition "(days OF 2)")]
      findingsFor "P-DEADLINE-PERIOD" bx `shouldBe` []
      severities "P-DEADLINE" bx `shouldBe` [Blocking]

    it "leaves an anchored period to the anchored note" $ do
      drawsTheLibrarys
      let bx = within api "(2 days) OF THE ARMING"
      map (.nodeKind) (boundaries bx) `shouldBe` [Boundary "Task_0" (WhenCondition "(days OF 2) OF THE ARMING")]
      findingsFor "P-DEADLINE-PERIOD" bx `shouldBe` []
      case findingsFor "P-DEADLINE" bx of
        [f] -> f `shouldSatisfy` mentions "anchored"
        other -> expectationFailure ("expected one P-DEADLINE note, got " <> show (length other))

  describe "the fidelity report" $ do
    let bx = exportOf defaultBpmnOptions "chain" linearSrc

    it "reports the modality loss once per task, as blocking" $ do
      map (.element) (findingsFor "F1" bx) `shouldBe` ["Task_0", "Task_1"]
      map (.severity) (findingsFor "F1" bx) `shouldBe` [Blocking, Blocking]

    it "is loud about a prohibition, which is not a task at all" $ do
      let shant =
            exportOf
              defaultBpmnOptions
              "quiet"
              [ "`quiet` MEANS"
              , "  PARTY Alice"
              , "  SHANT notify"
              , "  WITHIN 3"
              ]
      -- every F1 is Blocking, so severity cannot be what marks a prohibition
      -- out; the note has to say it in words
      findingsFor "F1" shant `shouldSatisfy` all (mentions "forbids")
      map (.nodeName) (tasks shant) `shouldBe` ["SHANT notify"]

    it "reports the notation-level losses that no amount of Haskell can fix" $ do
      map (.element) (findingsFor "F2" bx) `shouldBe` ["Process_chain"]
      map (.element) (findingsFor "F5" bx) `shouldBe` ["Process_chain"]
      map (.severity) (findingsFor "F2" bx) `shouldBe` [Lossy]
      map (.severity) (findingsFor "F5" bx) `shouldBe` [Advisory]

    it "renders to something a human can read" $ do
      let report = renderReport bx.bxFidelity
      report `shouldSatisfy` Text.isInfixOf "fidelity report — BPMN 2.0"
      report `shouldSatisfy` Text.isInfixOf "[F1] blocking — Task_0"
      report `shouldSatisfy` Text.isInfixOf "[F5] advisory — Process_chain"
      report `shouldSatisfy` Text.isInfixOf "      lost: "

  -- Three shapes the StateGraph types permit and today's extractor never
  -- builds. Each is detected and named, and none is drawn, because there is no
  -- honest shape to draw instead.
  --
  -- Every assertion below pairs the note with the DEFECT IN THE EMITTED
  -- DIAGRAM that motivates it, and pairs that with a control graph differing in
  -- one edge. Asserting only "the note is present" would pass for an exporter
  -- that filed all three notes unconditionally, which is a different way of
  -- being useless.
  describe "shapes the types permit but nothing can draw" $ do
    describe "several HENCE arms from one state" $ do
      let bx = stateGraphToBpmn defaultBpmnOptions multiHenceGraph
          control = stateGraphToBpmn defaultBpmnOptions oneHenceGraph
          outOfTask e = [f | f <- e.bxProcess.procFlows, f.flowFrom == "Task_0"]

      -- This is the AllOf/OneOf confusion the whole track exists to fix,
      -- one level down: BPMN's implicit AND-split is what you get by drawing
      -- nothing, so the choice reads as a conjunction with no gateway to blame.
      it "leaves the task with two unconditional outgoing flows, which BPMN reads as AND" $ do
        map (.flowCondition) (outOfTask bx) `shouldBe` [Nothing, Nothing]
        map (.flowTo) (outOfTask bx) `shouldSatisfy` ((== 2) . length)

      it "and says so, at blocking, naming the task" $ do
        map (.severity) (findingsFor "P-MULTI-HENCE" bx) `shouldBe` [Blocking]
        map (.element) (findingsFor "P-MULTI-HENCE" bx) `shouldBe` ["Task_0"]
        findingsFor "P-MULTI-HENCE" bx `shouldSatisfy` all (mentions "parallel split")

      it "the control: one HENCE, one flow, no note" $ do
        map (.flowCondition) (outOfTask control) `shouldBe` [Nothing]
        findingsFor "P-MULTI-HENCE" control `shouldBe` []

    describe "a junction that is also an obligation" $ do
      let bx = stateGraphToBpmn defaultBpmnOptions junctionObligationGraph
          control = stateGraphToBpmn defaultBpmnOptions plainJunctionGraph
          outOfSplit e = [f.flowTo | f <- e.bxProcess.procFlows, f.flowFrom == "Split_0"]

      -- The gateway ends up with one arm more than the junction has branches,
      -- and the extra one is the obligation: under "all of" the duty is drawn
      -- as a third concurrent branch rather than as the thing that governs the
      -- other two.
      it "hangs the task off the gateway as one more branch" $ do
        outOfSplit bx `shouldSatisfy` elem "Task_0"
        length (outOfSplit bx) `shouldBe` 3

      it "and says so, at blocking, naming the gateway" $ do
        map (.severity) (findingsFor "P-JUNCTION-OBLIGATION" bx) `shouldBe` [Blocking]
        map (.element) (findingsFor "P-JUNCTION-OBLIGATION" bx) `shouldBe` ["Split_0"]

      it "the control: the same junction with no duty on it has two arms, no note" $ do
        length (outOfSplit control) `shouldBe` 2
        outOfSplit control `shouldSatisfy` all (Text.isPrefixOf "Task_")
        findingsFor "P-JUNCTION-OBLIGATION" control `shouldBe` []

    describe "a cycle" $ do
      let bx = stateGraphToBpmn defaultBpmnOptions cyclicGraph
          control = stateGraphToBpmn defaultBpmnOptions acyclicGraph

      -- Not "a cycle exists" — what a cycle COSTS. The layout ranks by longest
      -- path from the start, which a node on a cycle does not have, so the
      -- horizontal axis stops ordering the diagram in time. Measured off the
      -- emitted DI, not off the layout's internals.
      it "breaks the left-to-right reading, which is what the note is about" $
        nonAdvancingEdges bx `shouldNotBe` []

      it "and says so, at lossy, naming the states in the loop" $ do
        map (.severity) (findingsFor "P-CYCLE" bx) `shouldBe` [Lossy]
        findingsFor "P-CYCLE" bx `shouldSatisfy` all (mentions "review")
        findingsFor "P-CYCLE" bx `shouldSatisfy` all (mentions "revise")

      it "the control: remove the back edge and every flow advances again" $ do
        nonAdvancingEdges control `shouldBe` []
        findingsFor "P-CYCLE" control `shouldBe` []

    -- And the fixtures a real L4 source produces must trip none of the three,
    -- or the notes would be noise that a reader learns to skip.
    it "no real fixture trips any of them" $
      [ (nm, n.code)
      | (nm, body) <- fixtures
      , n <- (exportOf defaultBpmnOptions nm body).bxFidelity.notes
      , n.code `elem` ["P-MULTI-HENCE", "P-JUNCTION-OBLIGATION", "P-CYCLE"]
      ]
        `shouldBe` []

  -- A failed token proof has exactly one honest outcome, and this pins it.
  --
  -- There was briefly a second: a note saying the join had been folded into an
  -- enclosing gateway and nothing was lost, at Advisory. This graph is the case
  -- that killed it. The gateway that claimed the outer junction's arrivals is
  -- one level IN, not one level out; it waits for the inner branches and has
  -- never heard of the outer's other branch. So the outer conjunction really is
  -- undrawn, really is a loss, and anything reassuring said about it is false.
  describe "a junction whose arrivals were claimed by a gateway inside it" $ do
    let bx = stateGraphToBpmn defaultBpmnOptions enclosedJoinGraph

    it "draws the inner join and declines the outer, which is correct" $
      converging bx `shouldBe` ["Join_1"]

    -- Lossy, not Advisory, and no note anywhere claiming nothing was lost.
    -- Severity is the assertion: a reader who finds a reassurance stops
    -- looking, so the one thing this must never be is comforting.
    it "and reports the loss rather than reassuring anyone about it" $ do
      map (.severity) (findingsFor "P-NOJOIN" bx) `shouldBe` [Lossy]
      [n.code | n <- bx.bxFidelity.notes, n.severity == Advisory, mentions "nothing" n]
        `shouldBe` []

    it "and leaves behind no join that can deadlock" $
      unsoundJoins bx `shouldBe` []

    -- This is now the only graph in the suite that HAS a converging gateway:
    -- fix 2's token proof left every L4 fixture without one. So without this
    -- pair, nothing anywhere checks that a Join_ node's own edges get routed
    -- like everyone else's — and the router's original second collision was at
    -- a Join_.
    it "and routes the join's own edges without crossing or merging" $ do
      crossings bx `shouldBe` []
      verticalMerges bx `shouldBe` []

  -- Boundary outflows used to drop straight down inside the column every task
  -- at that rank occupies, so the router now confines every vertical run to the
  -- gutter between two columns and gives each flow its own channel there.
  --
  -- A channel per flow is only a claim about collisions if the channels fit.
  -- The fixtures need about six and the gutter holds twelve, so nothing here
  -- exercises what happens past that — which is why this case is built by hand
  -- and is deliberately far past it.
  describe "a fan wider than the gutter" $ do
    let bx = stateGraphToBpmn defaultBpmnOptions (wideFanGraph 20)

    it "still gives every flow a channel of its own" $
      verticalMerges bx `shouldBe` []

    it "and still draws nothing through a node" $
      crossings bx `shouldBe` []

    -- The control: the numbers above are only interesting if the narrow case
    -- was never in doubt, and if the fan really is wide enough to matter.
    it "the same shape narrow enough to fit, which was never in doubt" $ do
      let narrow = stateGraphToBpmn defaultBpmnOptions (wideFanGraph 3)
      verticalMerges narrow `shouldBe` []
      crossings narrow `shouldBe` []
      length [f | f <- bx.bxProcess.procFlows, f.flowTo == "End_21"] `shouldBe` 20

  -- The layout was cubic, and invisibly so. 'laneTop' summed 'laneHeight' over
  -- every preceding lane, 'laneHeight' rescanned every placed node once per
  -- rank, and the bounds pass called 'laneTop' afresh for every node.
  --
  -- What made it invisible is that the lane loop is the third factor: 'laneTop
  -- 0' sums an empty list and never calls 'laneHeight' at all, so at one lane
  -- the cubic version was instant. Every golden here is a small three- or
  -- four-lane fixture, so the suite could stay green while the exporter was
  -- unusable on anything the size of a real contract.
  --
  -- Hence a test that is explicitly about size and explicitly about lanes.
  -- Measured here, on this graph, by putting the old definitions back:
  --
  -- >              400 nodes    600 nodes
  -- >  cubic          6.94s       18.31s
  -- >  memoised       0.15s        0.19s
  --
  -- 600 rather than 400 because the ratio is what the budget has to separate,
  -- and at 600 it is 96x rather than 45x.
  describe "layout scales" $
    -- The budget is loose on purpose. This is not a benchmark and must never
    -- become one: it separates linear from cubic, and everything between 0.19s
    -- and 5s is slack for a loaded machine. It is also not arbitrary — the
    -- cubic version misses it by 3.7x and the memoised one by 26x, so neither
    -- verdict is close.
    it "lays out 600 nodes across 5 lanes well inside a linear budget" $ do
      let budget = 5.0 :: Double
          bx = stateGraphToBpmn defaultBpmnOptions (wideGraph 5 600)
      t0 <- getMonotonicTime
      n <- evaluate (Text.length (renderBpmn bx))
      t1 <- getMonotonicTime
      -- the XML really was produced, so the timing is not of a thunk
      n `shouldSatisfy` (> 10000)
      -- and the graph really did span five lanes, or the test measures nothing:
      -- at one lane even the cubic version was instant
      length bx.bxProcess.procLanes `shouldSatisfy` (>= 5)
      when (t1 - t0 > budget) $
        expectationFailure
          ( "600 nodes across 5 lanes took "
              <> show (t1 - t0)
              <> "s, over the "
              <> show budget
              <> "s budget: the layout has gone superlinear again"
          )

  -- Which RANDs can be drawn with a join, and which cannot, established by
  -- experiment rather than by reasoning about 'tokenProof'.
  --
  -- This exists because the answer turned out to be much narrower than anyone
  -- writing PROCESS-TRACK.md §4.1 assumed, and the narrowness is a property of
  -- BPMN's converging parallel gateway rather than a shortcoming of the proof.
  -- Each case below says which of the two independent conditions it fails.
  describe "the boundary of what can be joined" $ do
    let joinsIn src = [n.nodeId | n <- (exportOf defaultBpmnOptions "r" src).bxProcess.procNodes, Gateway ParallelGateway Converging <- [n.nodeKind]]
        rule body = ["`r` MEANS"] <> body

    it "permissions with no deadline join" $
      joinsIn (rule ["      (PARTY Alice MAY pay)", "  RAND (PARTY Bob MAY deliver)"])
        `shouldBe` ["Join_0"]

    it "three of them still join" $
      joinsIn
        ( rule
            [ "      (PARTY Alice MAY pay)"
            , "  RAND (PARTY Bob MAY deliver)"
            , "  RAND (PARTY Carol MAY notify)"
            ]
        )
        `shouldBe` ["Join_0"]

    it "and a branch may be a chain, so long as the chain ends once" $
      joinsIn
        ( rule
            [ "      (PARTY Alice MAY pay HENCE (PARTY Bob MAY deliver))"
            , "  RAND (PARTY Carol MAY notify)"
            ]
        )
        `shouldBe` ["Join_0"]

    -- Fails the SINGLE COMMON EXIT condition, before the token proof is even
    -- reached. Every MUST gets a LEST to BREACH whether the drafter wrote one
    -- or not, so an obligation branch stops at two places and the other
    -- branches do not share the second.
    it "obligations do NOT join, even with no deadline anywhere" $
      joinsIn (rule ["      (PARTY Alice MUST pay)", "  RAND (PARTY Bob MUST deliver)"])
        `shouldBe` []

    -- Fails the ONE UNCONDITIONAL ARRIVAL condition. The deadline gives the
    -- branch a lapse timer, hence a second, mutually exclusive route in.
    it "one deadline anywhere is enough to stop it joining" $
      joinsIn (rule ["      (PARTY Alice MAY pay WITHIN 3)", "  RAND (PARTY Bob MAY deliver)"])
        `shouldBe` []

    -- Fails it too, by the other route: an explicit reparation that rejoins the
    -- happy path is a second way for the branch to arrive.
    it "nor does a reparation that leads back to the same terminal" $
      joinsIn
        ( rule
            [ "      (PARTY Alice MUST pay WITHIN 3 HENCE FULFILLED LEST FULFILLED)"
            , "  RAND (PARTY Bob MAY deliver)"
            ]
        )
        `shouldBe` []

  describe "well-formedness (structural, over every fixture)" $
    forM_ fixtures \(nm, body) -> describe (Text.unpack nm) do
      let bx = exportOf defaultBpmnOptions nm body
          nodeIds = Set.fromList (map (.nodeId) bx.bxProcess.procNodes)

      it "every sequence flow joins two nodes that exist" $
        [ (f.flowId, f.flowFrom, f.flowTo)
        | f <- bx.bxProcess.procFlows
        , not (Set.member f.flowFrom nodeIds && Set.member f.flowTo nodeIds)
        ]
          `shouldBe` []

      it "every boundary event is attached to a node that exists" $
        [ n.nodeId
        | n <- bx.bxProcess.procNodes
        , Boundary host _ <- [n.nodeKind]
        , not (Set.member host nodeIds)
        ]
          `shouldBe` []

      it "every flow node has diagram geometry" $ do
        let shaped = Set.fromList [s.shapeOf | s <- bx.bxDiagram.diagShapes]
        filter (not . (`Set.member` shaped)) (map (.nodeId) bx.bxProcess.procNodes)
          `shouldBe` []

      it "every sequence flow has an edge with at least two waypoints" $ do
        let routed = [(e.edgeOf, length e.edgeWaypoints) | e <- bx.bxDiagram.diagEdges]
        sort (map fst routed) `shouldBe` sort (map (.flowId) bx.bxProcess.procFlows)
        filter ((< 2) . snd) routed `shouldBe` []

      -- A gateway with no incoming flow is the shape a careless join insertion
      -- produces, and it is invisible to a "does it parse" check.
      it "every gateway has both an incoming and an outgoing flow" $ do
        let ins nid = [f | f <- bx.bxProcess.procFlows, f.flowTo == nid]
            outs nid = [f | f <- bx.bxProcess.procFlows, f.flowFrom == nid]
        [ n.nodeId
          | n <- bx.bxProcess.procNodes
          , Gateway _ _ <- [n.nodeKind]
          , null (ins n.nodeId) || null (outs n.nodeId)
          ]
          `shouldBe` []

      -- The property, not the shape: a converging parallel gateway must be
      -- able to receive a token on every incoming flow, or the instance hangs.
      -- Counting gateways would pass on every deadlock this ever emitted.
      it "no converging parallel gateway can deadlock" $
        unsoundJoins bx `shouldBe` []

      it "no edge is drawn through a node" $
        crossings bx `shouldBe` []

      it "no two edges share a vertical channel" $
        verticalMerges bx `shouldBe` []

      it "every id is unique" $ do
        let ids =
              map (.nodeId) bx.bxProcess.procNodes
                <> map (.flowId) bx.bxProcess.procFlows
                <> map (.laneId) bx.bxProcess.procLanes
        length (nubOrd ids) `shouldBe` length ids

      it "lowering twice is byte-identical" $
        xmlOf nm body `shouldBe` xmlOf nm body

  -- The XML and the report are separate files on purpose: the .bpmn has to
  -- stay a file you can hand to Camunda Modeler (and to
  -- `etc/validate-bpmn.mjs`) without editing anything out of it first.
  -- The goldens are byte-compared, which catches change but says nothing about
  -- correctness. For the join exhibit that is not enough: it is the only FILE
  -- in the repository that demonstrates a drawn conjunction, so what it
  -- demonstrates is asserted here rather than left implicit in 400 lines of
  -- XML nobody re-reads.
  -- The regression this pins is a silent one: the two sources below differ in
  -- one line, and for a week the exporter produced the same bytes for both and
  -- a report that did not mention it. Every assertion here is on meaning —
  -- which loss is reported, what the timer is armed with — not on shape.
  describe "a quantified obligation (EVERY)" $ do
    let barrier = exportOf defaultBpmnOptions "group" everyBarrierSrc
        fork = exportOf defaultBpmnOptions "group" everyForkSrc
        both = exportOf defaultBpmnOptions "group" everyBothDeadlinesSrc
        joinOnly = exportOf defaultBpmnOptions "group" everyJoinDeadlineSrc
        party = exportOf defaultBpmnOptions "rule" mustSrc
        scopesOf bx =
          [n | n <- bx.bxProcess.procNodes, n.nodeKind == MultiInstanceScope]
        theScope bx = case scopesOf bx of
          [sc] -> sc
          scs -> error ("expected one multi-instance scope, got " <> show (length scs))
        theTask bx = case tasks bx of
          [t] -> t
          ts -> error ("expected one task, got " <> show (length ts))

    it "the sources differ in exactly one line" $
      length (filter id (zipWith (/=) everyBarrierSrc everyForkSrc)) `shouldBe` 1

    it "the barrier and the fork produce different XML, and different reports" $ do
      xmlOf "group" everyBarrierSrc `shouldNotBe` xmlOf "group" everyForkSrc
      barrier.bxFidelity `shouldNotBe` fork.bxFidelity

    -- THE structural claim of the sub-process shape, and the one worth
    -- asserting on meaning rather than on bytes: a barrier marks the TASK
    -- multi-instance, a fork marks a SCOPE and leaves the task plain. Until
    -- 2026-09-19 both marked the task, and the two graphs were isomorphic
    -- automata with different labels — which is to say nothing reasoning over
    -- structure could tell them apart.
    it "a barrier marks the task; a fork marks a scope and the task inside is plain" $ do
      (theTask barrier).nodeMultiInstance `shouldBe` Just CompleteWhenAll
      (theTask fork).nodeMultiInstance `shouldBe` Nothing
      (theTask party).nodeMultiInstance `shouldBe` Nothing
      scopesOf barrier `shouldBe` []
      length (scopesOf fork) `shouldBe` 1
      -- and the member's act is INSIDE it, which is what makes the
      -- continuation and the deadline per-member
      (theTask fork).nodeParent `shouldBe` Just (theScope fork).nodeId
      -- The closing bracket is deliberately not pinned: these fixtures are a
      -- bare `EVERY p` with no IN roll, so there is no collection to name and
      -- the element closes itself. A rule WITH a roll opens it and carries a
      -- loopDataInputRef — asserted separately below.
      xmlOf "group" everyBarrierSrc
        `shouldSatisfy` Text.isInfixOf
          "<bpmn:multiInstanceLoopCharacteristics id=\"MultiInstance_Task_0\" isSequential=\"false\""
      xmlOf "group" everyForkSrc `shouldSatisfy` Text.isInfixOf "<bpmn:subProcess"
      xmlOf "group" everyBarrierSrc `shouldSatisfy` (not . Text.isInfixOf "<bpmn:subProcess")
      xmlOf "rule" mustSrc `shouldSatisfy` (not . Text.isInfixOf "multiInstance")

    -- A member's breach must not end the members who did not breach, and that
    -- takes TWO things: an escalation rather than an error INSIDE (an error end
    -- is fixed interrupting and would cancel the siblings), and a plain end
    -- rather than an error end OUTSIDE (an error end there ends every active
    -- thread in the process, including the instances still running). The second
    -- was missed on the first cut of this shape and found by review.
    it "a fork's breach leaves by escalation and lands on an end that terminates nothing" $ do
      let ends bx = [k | n <- bx.bxProcess.procNodes, EndEvent k <- [n.nodeKind]]
      ends fork `shouldSatisfy` elem EscalationEnd
      ends fork `shouldSatisfy` (not . elem ErrorEnd)
      -- the shared <error> goes with the last error end that needed it
      xmlOf "group" everyForkSrc `shouldSatisfy` (not . Text.isInfixOf "errorEventDefinition")
      xmlOf "group" everyForkSrc `shouldSatisfy` Text.isInfixOf "escalationEventDefinition"

    it "restates the join line in the task's documentation, and does not call an EVERY a PARTY" $ do
      (theTask barrier).nodeDoc `shouldSatisfy` maybe False (Text.isInfixOf "ONCE ALL HAVE")
      (theTask fork).nodeDoc `shouldSatisfy` maybe False (Text.isInfixOf "UPON EACH")
      (theTask barrier).nodeDoc `shouldSatisfy` maybe False (not . Text.isInfixOf "PARTY EVERY")

    -- A roll-less EVERY has no list for the file to point at, so no collection
    -- is emitted and P-CAST's `lost` may not claim an engine will run it — jBPM
    -- rejects such a file outright. The `message` had always gated the roll
    -- sentence; the `lost` field did not (found by review, 2026-09-19).
    it "emits a collection only where the rule gives a roll to name it after" $ do
      xmlOf "group" everyBarrierSrc `shouldSatisfy` (not . Text.isInfixOf "loopDataInputRef")
      map (.lost) (findingsFor "P-CAST" barrier)
        `shouldSatisfy` all (Text.isInfixOf "no IN roll")
      let withRoll = exportOf defaultBpmnOptions "group" everyRollSrc
      xmlOf "group" everyRollSrc `shouldSatisfy` Text.isInfixOf "<bpmn:loopDataInputRef>"
      xmlOf "group" everyRollSrc `shouldSatisfy` Text.isInfixOf "<bpmn:property id=\"group_p_cast\""
      map (.lost) (findingsFor "P-CAST" withRoll)
        `shouldSatisfy` all (not . Text.isInfixOf "no IN roll")

    it "reports P-CAST on both joins and on neither PARTY rule" $ do
      length (findingsFor "P-CAST" barrier) `shouldBe` 1
      length (findingsFor "P-CAST" fork) `shouldBe` 1
      findingsFor "P-CAST" party `shouldBe` []
      -- and names the element that actually carries the marker, which for a
      -- fork is the scope and not the task a reader would otherwise be sent to
      map (.element) (findingsFor "P-CAST" fork)
        `shouldBe` [(theScope fork).nodeId]

    -- P-FORK said the continuation is drawn once, for the group. The scope
    -- draws it per member, so the note is DISCHARGED and filing it would report
    -- a loss this file does not have. It survives only as a refusal, when
    -- 'addForkScope' declines a shape it cannot enclose.
    it "files no P-FORK and no P-FORK-CANCEL on a fork it actually drew" $ do
      findingsFor "P-FORK" fork `shouldBe` []
      findingsFor "P-FORK-CANCEL" fork `shouldBe` []
      findingsFor "P-FORK" barrier `shouldBe` []

    -- What the enclosure costs instead, filed on the fork alone.
    it "files P-FORK-JOIN, P-FORK-VERDICT and P-FORK-BREACH-UNMARKED on the fork alone" $ do
      length (findingsFor "P-FORK-JOIN" fork) `shouldBe` 1
      length (findingsFor "P-FORK-VERDICT" fork) `shouldBe` 1
      length (findingsFor "P-FORK-BREACH-UNMARKED" fork) `shouldBe` 1
      findingsFor "P-FORK-JOIN" barrier `shouldBe` []
      findingsFor "P-FORK-VERDICT" barrier `shouldBe` []
      findingsFor "P-FORK-BREACH-UNMARKED" barrier `shouldBe` []
      map (.severity) (findingsFor "P-FORK-VERDICT" fork) `shouldBe` [Lossy]
      map (.severity) (findingsFor "P-FORK-BREACH-UNMARKED" fork) `shouldBe` [Advisory]

    it "reports the join line's own deadline as undrawn only when the act has one too" $ do
      length (findingsFor "P-JOIN-DEADLINE" both) `shouldBe` 1
      map (.severity) (findingsFor "P-JOIN-DEADLINE" both) `shouldBe` [Lossy]
      findingsFor "P-JOIN-DEADLINE" joinOnly `shouldBe` []
      findingsFor "P-JOIN-DEADLINE" barrier `shouldBe` []

    -- The runtime does not enforce a join deadline on a fork (joinStateDue is
    -- Nothing for JoinUpon), so on a fork the note may not claim BPMN dropped
    -- something the source had. It says the clause is dead in both.
    it "on a fork, says the join deadline is dead in the runtime too, at Advisory" $ do
      let forkBoth = exportOf defaultBpmnOptions "group" (everySrc "UPON EACH WITHIN 30")
      map (.severity) (findingsFor "P-JOIN-DEADLINE" forkBoth) `shouldBe` [Advisory]
      map (.message) (findingsFor "P-JOIN-DEADLINE" forkBoth)
        `shouldSatisfy` all (Text.isInfixOf "does not enforce it on a fork either")

    -- P-FORK-CANCEL was the fork's largest loss: the interrupting timer
    -- cancelled every instance, so a continuation a member had already spawned
    -- was never drawn as arising. The timer now hangs on the member's own
    -- activity INSIDE the scope, so it cancels that member and nobody else —
    -- which is the loss removed rather than relocated, and this asserts the
    -- structural fact rather than the absence of a note.
    it "a fork's deadline is per member: its timer is inside the scope" $ do
      let timerBoundaries =
            [ n
            | n <- fork.bxProcess.procNodes
            , Boundary _ (TimerAfter _) <- [n.nodeKind]
            ]
      timerBoundaries `shouldSatisfy` (not . null)
      map (.nodeParent) timerBoundaries
        `shouldSatisfy` all (== Just (theScope fork).nodeId)
      findingsFor "P-FORK-CANCEL" (exportOf defaultBpmnOptions "group" mayForkSrc)
        `shouldBe` []

    -- The modal × join cells the marker inverted. Both assertions are on
    -- MEANING: where a token ends up, not which element is present.
    describe "a prohibition under EVERY" $ do
      let shantBarrier = exportOf defaultBpmnOptions "group" shantBarrierSrc
          shantFork = exportOf defaultBpmnOptions "group" shantForkSrc
          -- these fixtures continue into Bob's obligation, so they have two
          -- tasks; the quantified one is the first
          task0 bx = fromMaybe (error "no Task_0") (nodeNamed bx "Task_0")
      -- A BARRIER completes on the first act, because one act is the breach.
      -- A FORK does not: its activity is the scope, each member offends
      -- severally, and completing the box on the first act would cancel the
      -- rest. The note follows the file — it named a completionCondition the
      -- fork golden does not contain, and contradicted the task's own
      -- documentation two elements away (found by review, 2026-09-19).
      it "a barrier completes on the first act; a fork does not, and says neither" $ do
        (task0 shantBarrier).nodeMultiInstance `shouldBe` Just CompleteOnFirst
        (task0 shantFork).nodeMultiInstance `shouldBe` Nothing
        xmlOf "group" shantBarrierSrc
          `shouldSatisfy` Text.isInfixOf "<bpmn:completionCondition xsi:type=\"bpmn:tFormalExpression\">nrOfCompletedInstances &gt;= 1</bpmn:completionCondition>"
        xmlOf "group" shantForkSrc `shouldSatisfy` (not . Text.isInfixOf "completionCondition")
        length (findingsFor "P-PROHIBITION-FIRST" shantBarrier) `shouldBe` 1
        findingsFor "P-PROHIBITION-FIRST" shantFork `shouldBe` []
        findingsFor "P-PROHIBITION-FIRST" barrier `shouldBe` []

      -- The same condition inverts on an EMPTY cast: the activity completes at
      -- once and its completion IS the breach arm, so the diagram breaches
      -- where the rule fulfils. Reachable, not theoretical — jBPM runs the file
      -- that way when nobody supplies the collection.
      it "declares that its completion condition inverts on an empty cast" $ do
        length (findingsFor "P-PROHIBITION-EMPTY" shantBarrier) `shouldBe` 1
        map (.severity) (findingsFor "P-PROHIBITION-EMPTY" shantBarrier) `shouldBe` [Lossy]
        findingsFor "P-PROHIBITION-EMPTY" shantFork `shouldBe` []
        findingsFor "P-PROHIBITION-EMPTY" barrier `shouldBe` []
      it "still races the arms the prohibition's way round: completing is the breach" $
        raceOutcome shantBarrier `shouldBe` (ToBreach, ToFulfilled)
      it "reports neither cancellation nor P-FORK on a prohibition's fork" $ do
        findingsFor "P-FORK-CANCEL" shantFork `shouldBe` []
        findingsFor "P-FORK" shantFork `shouldBe` []
      -- and the <documentation> must not send the reader to a note the report
      -- does not contain (adversarial pass of 2026-09-16, R1-4; the MUST fork
      -- keeps the citation because it keeps the note)
      -- The <documentation> must not send a reader to a note the report does
      -- not contain. It used to cite P-FORK-CANCEL on a MUST fork and had to
      -- be suppressed on a SHANT fork; now the note is filed on NEITHER, so
      -- neither may cite it, and the general rule is asserted rather than the
      -- one exception.
      it "no fork's documentation cites a note its report does not carry" $ do
        (task0 shantFork).nodeDoc `shouldSatisfy` maybe False (not . Text.isInfixOf "P-FORK-CANCEL")
        (theTask fork).nodeDoc `shouldSatisfy` maybe False (not . Text.isInfixOf "P-FORK-CANCEL")
        (theTask fork).nodeDoc `shouldSatisfy` maybe False (not . Text.isInfixOf "(P-FORK)")
        (theTask fork).nodeDoc `shouldSatisfy` maybe False (Text.isInfixOf "P-FORK-JOIN")

    describe "a permission under EVERY" $ do
      let mayBarrier = exportOf defaultBpmnOptions "group" mayBarrierSrc
          mayFork = exportOf defaultBpmnOptions "group" mayForkSrc
          -- the timers hung on the quantified task, and where each one's
          -- outgoing flow lands. A boundary's arm is attached, not flowed to,
          -- so this is asked of the flows rather than of 'terminalFrom'.
          lapses bx =
            [ (b.nodeId, [f.flowTo | f <- bx.bxProcess.procFlows, f.flowFrom == b.nodeId])
            | b <- boundaries bx
            , Boundary "Task_0" _ <- [b.nodeKind]
            ]
      -- Under either join the state graph draws the lapse as a LEST arm to
      -- Fulfilled, so it is the exporter's ordinary boundary event — not its
      -- synthesised lapse timer — that carries it, and it lands on the
      -- Fulfilled end event, never on Bob's obligation. A first version of
      -- the fork case pinned the opposite ("routes where HENCE routes"),
      -- on the review's reading rather than a run; the run says FULFILLED.
      let lapseEndsFulfilled bx = case lapses bx of
            [("Boundary_0", [tgt])] ->
              maybe Nothing (\n -> Just n.nodeKind) (nodeNamed bx tgt) `shouldBe` Just (EndEvent PlainEnd)
            other -> expectationFailure ("expected one boundary on Task_0 with one flow, got " <> show other)
      it "under a barrier, a lapse ends the rule fulfilled with nothing following" $
        lapseEndsFulfilled mayBarrier
      it "under a fork too: the continuation arises only from an act, never from a lapse" $
        lapseEndsFulfilled mayFork

    -- The evaluator expires each member on a deadline written only on the
    -- join line, so the LEST arm is reachable; drawing it as untriggered
    -- (P-DEADLINE at Blocking) contradicted the runtime.
    it "a deadline written only on the join line still arms the boundary timer" $ do
      map (.nodeKind) (boundaries joinOnly) `shouldBe` [Boundary "Task_0" (TimerAfter "P30D")]
      findingsFor "P-DEADLINE" joinOnly `shouldBe` []

    it "and with both written, the act's is the one on the timer" $
      map (.nodeKind) (boundaries both) `shouldBe` [Boundary "Task_0" (TimerAfter "P3D")]

    -- F6 says what a barrier's breach end event cannot: WHICH members failed.
    -- Both of these are ways the note can be wrong about the element it names
    -- rather than about the loss, and both were found by review on 2026-09-21
    -- with no golden covering either shape.
    describe "F6, the blame set, on a breach end two things can reach" $ do
      let twoBarriers = exportOf defaultBpmnOptions "group" twoBarriersSrc
          besideParty = exportOf defaultBpmnOptions "group" barrierBesidePartySrc
          lone = exportOf defaultBpmnOptions "group" loneBarrierSrc
          nestedInFork = exportOf defaultBpmnOptions "group" barrierInsideForkSrc
          endEventsNamed nm bx =
            [ n.nodeId
            | n <- bx.bxProcess.procNodes
            , EndEvent _ <- [n.nodeKind]
            , n.nodeName == nm
            ]

      -- The note is keyed on the TERMINAL, and it is built once per state that
      -- reaches it, so two barriers filed it twice — byte for byte, against an
      -- element that exists once. A reader counting the notes was told there
      -- were two losses here.
      it "two barriers converging on one breach end file it ONCE, not twice" $ do
        length (endEventsNamed "Breach" twoBarriers) `shouldBe` 1
        case findingsFor "F6" twoBarriers of
          [f] -> f.element `shouldBe` "End_3"
          other ->
            expectationFailure
              ("expected one F6, got " <> show (length other) <> ": " <> show other)

      -- And the dedup is EXACT-REPEAT only, not one-note-per-code: this same
      -- file has two barriers and therefore two P-CAST notes, on two different
      -- elements, and both survive. A dedup keyed on the code would have eaten
      -- one of them and told the reader one activity was unseeded.
      it "and it does not collapse two notes that differ: P-CAST stays twice" $ do
        map (.element) (findingsFor "P-CAST" twoBarriers)
          `shouldBe` ["Task_1", "Task_4"]

      -- Under RAND one operand's breach is the whole contract's, so a barrier
      -- beside a PARTY duty sends both breaches to one end event. Measured: the
      -- group's boundary and the party's boundary both flow to it.
      --
      -- The note NAMES the other arm and whose lane it is in, in the message and
      -- in `lost` alike. Review of 2026-09-21: the first version of `lost` said
      -- the only thing hidden was which members breached, when in this shape it
      -- is also hidden whether a member breached AT ALL rather than the other
      -- party — the larger loss, and the one a reader of `lost` alone would have
      -- missed. Naming the element and the lane is what makes that checkable
      -- rather than a form of words.
      it "a barrier beside a PARTY duty shares the end event, and the note names it" $ do
        case findingsFor "F6" besideParty of
          [f] -> do
            f.element `shouldBe` "End_3"
            f `shouldSatisfy` mentions "Boundary_4 (Bob)"
            f `shouldSatisfy` mentions "cannot tell that it was the group at all"
            f.lost `shouldSatisfy` Text.isInfixOf "whether the group breached AT ALL"
            f.lost `shouldSatisfy` Text.isInfixOf "a shortfall of Bob"
          other -> expectationFailure ("expected one F6, got " <> show (length other))

      -- Every element the note names has to BE in the emitted file. It is read
      -- off the flow leaving the LEST arm's own source, so it cannot be a name
      -- the file does not have; the version before 2026-09-21 derived
      -- @End_\<state id\>@ instead, which is the terminal's name only outside a
      -- fork's scope.
      it "and every element F6 names exists in the diagram it describes" $
        let ids bx = [n.nodeId | n <- bx.bxProcess.procNodes]
         in sequence_
              [ map (.element) (findingsFor "F6" bx)
                `shouldSatisfy` all (`elem` ids bx)
              | bx <- [twoBarriers, besideParty, lone, nestedInFork]
              ]

      -- The shape that broke it: a barrier inside a fork's HENCE. 'addForkScope'
      -- absorbs the terminal — the arm is re-pointed at the scope's throwing end
      -- and the terminal is dropped as an orphan — so @End_\<state id\>@ named an
      -- element that is not in the file, the dangling-reference class
      -- @etc/check-bpmn-dmn-refs.mjs@ exists for. Measured on the binary at
      -- 0d79f3b40: the note said @End_3@ and @grep -c End_3@ on the XML was 0.
      it "a barrier nested inside a fork names the scope's own end, not a dropped terminal" $
        case findingsFor "F6" nestedInFork of
          [f] -> do
            f.element `shouldBe` "EscScope_0"
            [n.nodeId | n <- nestedInFork.bxProcess.procNodes]
              `shouldSatisfy` elem "EscScope_0"
            [n.nodeId | n <- nestedInFork.bxProcess.procNodes]
              `shouldSatisfy` (not . elem "End_3")
          other -> expectationFailure ("expected one F6, got " <> show (length other))

      -- `End_2`, not `End_3`: with no sibling operand this rule has one fewer
      -- state, and the terminal is numbered accordingly. Pinned rather than
      -- wildcarded, because "the note names the right element" is half of what
      -- F6 is for.
      it "the control: a lone barrier owns its breach end, and the note claims no more" $ do
        case findingsFor "F6" lone of
          [f] -> do
            f.element `shouldBe` "End_2"
            f `shouldSatisfy` (not . mentions "also ends at this very event")
            f.lost `shouldSatisfy` (not . Text.isInfixOf "whether the group breached AT ALL")
          other -> expectationFailure ("expected one F6, got " <> show (length other))

      -- Two barriers converging is its OWN overclaim, and one note per end event
      -- is what exposed it: an event two groups reach is not "the whole group's"
      -- either. The earlier version filed the note twice and said it of both
      -- copies; the version after that filed it once and still said it. So the
      -- two shapes must NOT agree — this one hides which GROUP, the one above
      -- hides whether a group breached at all.
      it "two barriers hide WHICH group, which is a different sentence" $ do
        case findingsFor "F6" twoBarriers of
          [f] -> do
            f `shouldSatisfy` mentions "It does not even say WHICH group"
            f `shouldSatisfy` mentions "Boundary_1 (EVERY p) and Boundary_4 (EVERY q)"
            f.lost `shouldSatisfy` Text.isInfixOf "Nor which GROUP"
            -- and NOT the other shape's sentence: no non-group arm ends here
            f `shouldSatisfy` (not . mentions "cannot tell that it was the group at all")
          other -> expectationFailure ("expected one F6, got " <> show (length other))
        map (.message) (findingsFor "F6" twoBarriers)
          `shouldNotBe` map (.message) (findingsFor "F6" besideParty)

      -- The control for both: a lone barrier's end event is reached by one arm,
      -- which is its own, so neither extra sentence appears.
      it "and a lone barrier says neither" $
        case findingsFor "F6" lone of
          [f] -> do
            f `shouldSatisfy` (not . mentions "It does not even say WHICH group")
            f `shouldSatisfy` (not . mentions "cannot tell that it was the group at all")
          other -> expectationFailure ("expected one F6, got " <> show (length other))

  -- The same rule for a permission that has no quantifier at all. Until
  -- 2026-09-17 L4.StateGraph drew no LEST arm for a single-party MAY, so this
  -- exporter synthesised a timer node of its own and routed it "wherever HENCE
  -- lands". Where HENCE is absent or is FULFILLED that guess is invisible,
  -- which is why every golden in this corpus survived it; where HENCE is an
  -- obligation it drew a duty the rule does not create. jl4/examples/bpmn/
  -- option.l4 is the golden witness for the same shape.
  describe "a single-party permission" $ do
    let permission = exportOf defaultBpmnOptions "rule" permissionHenceObligationSrc
        noDeadline = exportOf defaultBpmnOptions "rule" permissionNoDeadlineSrc
        -- Task_1 is the obligation HENCE creates and carries a timer of its
        -- own, so every assertion here is about the permission's task alone.
        onTask0 bx =
          [ (b.nodeId, [f.flowTo | f <- bx.bxProcess.procFlows, f.flowFrom == b.nodeId])
          | b <- boundaries bx
          , Boundary "Task_0" _ <- [b.nodeKind]
          ]
    it "hangs the lapse on the permission's own task, as an ordinary timer" $
      [k | b <- boundaries permission, let k = b.nodeKind, Boundary "Task_0" _ <- [k]]
        `shouldBe` [Boundary "Task_0" (TimerAfter "P5D")]
    it "ends the rule fulfilled when the permission lapses, not at the obligation HENCE creates" $
      case onTask0 permission of
        [(_, [tgt])] ->
          -- The destination is the Fulfilled end event, and NOT Bob's task,
          -- which is what the old synthesis drew. The name is asserted as well
          -- as the kind: "is an end event" would still pass if the graph grew
          -- a second one and the flow went to the wrong end.
          map (\n -> (n.nodeKind, n.nodeName)) (maybeToList (nodeNamed permission tgt))
            `shouldBe` [(EndEvent PlainEnd, "Fulfilled")]
        other -> expectationFailure ("expected one boundary on Task_0 with one flow, got " <> show other)
    it "draws no arm at all when the permission has no deadline to lapse at" $ do
      onTask0 noDeadline `shouldBe` []
      -- and the obligation its HENCE creates keeps its own timer, so this is
      -- the permission losing an arm it cannot use, not a timer going missing.
      map (.nodeKind) (boundaries noDeadline)
        `shouldBe` [Boundary "Task_1" (TimerAfter "P10D")]

  describe "the join exhibit (consultation.l4)" $ do
    it "really does draw a converging gateway, and reports no loss for it" $ do
      bx <- exportOfFile "consultation" "the consultation"
      converging bx `shouldBe` ["Join_0"]
      findingsFor "P-NOJOIN" bx `shouldBe` []

    it "and the gateway it draws cannot deadlock" $ do
      bx <- exportOfFile "consultation" "the consultation"
      unsoundJoins bx `shouldBe` []
      -- one token in from each branch, one out
      length [f | f <- bx.bxProcess.procFlows, f.flowTo == "Join_0"] `shouldBe` 2
      length [f | f <- bx.bxProcess.procFlows, f.flowFrom == "Join_0"] `shouldBe` 1

    -- The goldens get no structural pass of their own, and this is the only one
    -- with a Join_ node in it — which is where the router's second collision
    -- was.
    it "and is drawn without a crossing or a merged channel" $ do
      bx <- exportOfFile "consultation" "the consultation"
      crossings bx `shouldBe` []
      verticalMerges bx `shouldBe` []

  -- PROCESS-TRACK.md §8.3. The goldens byte-compare the wiring; these say what
  -- it is that they are comparing, and — the part that matters — they are the
  -- tests that would still fail if the exporter were wrong in the interesting
  -- ways: re-deriving a decision id it never looked up, wiring a gateway whose
  -- arms do not line up with the table's rows, or quietly wiring nothing while
  -- the fidelity report still claimed a loss it no longer has.
  describe "the DMN wiring (PROCESS-TRACK.md §8.3)" $ do
    let regcf = "canon" </> "us" </> "regcf" </> "regcf.l4"

        wiredExport ruleName wiring = do
          dataDir <- Paths_jl4.getDataDir
          src <- Text.readFile (dataDir </> "examples" </> regcf)
          case [g | g <- graphsOf src, g.sgName == ruleName] of
            [] -> error ("no state graph named " <> show ruleName)
            (g : _) ->
              pure (stateGraphToBpmn defaultBpmnOptions {optWiring = wiring} g)

        withDmn ruleName = do
          dataDir <- Paths_jl4.getDataDir
          src <- Text.readFile (dataDir </> "examples" </> regcf)
          wiredExport ruleName (Just (wiringFromDrg (drgAsCli regcf src)))

        callsOf bx = [c | n <- bx.bxProcess.procNodes, BusinessRule c <- [n.nodeKind]]
        condsFrom nid bx =
          [c | f <- bx.bxProcess.procFlows, f.flowFrom == nid, Just c <- [f.flowCondition]]

    -- WITHOUT a wiring nothing may change. This is what keeps the other three
    -- goldens byte-identical, and it is asserted rather than inferred from
    -- their diffs, because "no diff" is also what a wiring that silently did
    -- nothing would produce.
    it "no wiring supplied: no businessRuleTask, and P-BRANCHGUARD still reports" $ do
      bx <- wiredExport "advertising restriction" Nothing
      callsOf bx `shouldBe` []
      length (findingsFor "P-BRANCHGUARD" bx) `shouldBe` 1
      findingsFor "P-DMNWIRED" bx `shouldBe` []
      findingsFor "P-NODMN" bx `shouldBe` []

    it "an EMPTY wiring refuses, and says which decision it wanted" $ do
      let empty' = MkDmnWiring {dwNamespace = "ns", dwModel = "m", dwDecisions = mempty}
      bx <- wiredExport "advertising restriction" (Just empty')
      callsOf bx `shouldBe` []
      -- the loss is still reported AND the refusal is explained
      length (findingsFor "P-BRANCHGUARD" bx) `shouldBe` 1
      case findingsFor "P-NODMN" bx of
        [n] -> n.message `shouldSatisfy` Text.isInfixOf "not an emitted DMN decision"
        ns -> expectationFailure ("expected one P-NODMN, got " <> show (length ns))

    -- The anti-dangle property, stated as a property. Every field of the call
    -- has to be findable in the DRG it came from; nothing may be synthesised
    -- from the L4 name.
    it "every emitted call names something the DRG actually contains" $ do
      dataDir <- Paths_jl4.getDataDir
      src <- Text.readFile (dataDir </> "examples" </> regcf)
      let drg = drgAsCli regcf src
          names = [d.dcnFeelName | d <- drgDecisions drg]
          ids = [d.dcnId | d <- drgDecisions drg]
      forM_ ["ongoing reporting obligation", "advertising restriction", "resale restriction"] \r -> do
        bx <- withDmn r
        case callsOf bx of
          [c] -> do
            c.dmcNamespace `shouldBe` drg.drgNamespace
            c.dmcModel `shouldBe` drg.drgName
            c.dmcDecision `shouldSatisfy` (`elem` names)
            c.dmcElementId `shouldSatisfy` (`elem` ids)
          cs -> expectationFailure (Text.unpack r <> ": expected one call, got " <> show (length cs))

    it "the verdict shape: one arm per table row, each testing its own verdict" $ do
      bx <- withDmn "ongoing reporting obligation"
      [c] <- pure (callsOf bx)
      c.dmcDecision `shouldBe` "ongoing_reporting_obligation"
      -- Three arms, three DISTINCT verdicts. A positional zip that had drifted
      -- would still produce three conditions; three that are not distinct, or
      -- that do not name this decision, is what drift looks like.
      let conds = condsFrom "Split_0" bx
      length conds `shouldBe` 3
      length (nubOrd conds) `shouldBe` 3
      conds `shouldSatisfy` all (Text.isPrefixOf "ongoing_reporting_obligation = \"")
      findingsFor "P-BRANCHGUARD" bx `shouldBe` []
      length (findingsFor "P-DMNWIRED" bx) `shouldBe` 1

    -- One decide is not yet one question. See 'sameDecideTwoArgsSrc': the
    -- wiring is hand-built here because the CLI cannot currently reach this
    -- shape, and the reason it cannot is a rule in the OTHER backend.
    it "the guard shape refuses one decide applied to two different arguments" $ do
      let g = graphNamed "two args" sameDecideTwoArgsSrc
          guardDecides =
            nubOrd
              [ u
              | t <- g.sgTransitions
              , Just bg <- [t.transLabel.labelBranch]
              , (_, a) <- branchGuardAtoms bg
              , Just u <- [a.gaDecide]
              ]
          asBoolDecision u =
            ( u
            , MkWiredDecision
                { wdId = "decision_conforms"
                , wdName = "conforms"
                , wdFeelName = "conforms"
                , wdBoolean = True
                , wdVerdict = Nothing
                }
            )
          w =
            MkDmnWiring
              { dwNamespace = "ns"
              , dwModel = "m"
              , dwDecisions = Map.fromList (map asBoolDecision guardDecides)
              }
          bx = stateGraphToBpmn defaultBpmnOptions {optWiring = Just w} g
      -- The premise: ONE decide backs both arms, so the "different decisions"
      -- refusal cannot be what saves this — if this is ever 2, the test has
      -- stopped exercising what it was written for.
      -- Measured before the check existed, so the failure this pins is not
      -- hypothetical: the three arms lowered to "conforms",
      -- "not(conforms) and conforms" and "not(conforms) and not(conforms)" —
      -- the second a contradiction, so the diagram said Bob's obligation was
      -- unreachable, which the source does not say.
      length guardDecides `shouldBe` 1
      callsOf bx `shouldBe` []
      case findingsFor "P-NODMN" bx of
        [n] -> n.message `shouldSatisfy` Text.isInfixOf "different arguments"
        ns -> expectationFailure ("expected one P-NODMN, got " <> show (length ns))

    it "the guard shape: the arms are the decision, negated and not" $ do
      bx <- withDmn "advertising restriction"
      [c] <- pure (callsOf bx)
      c.dmcDecision `shouldBe` "notice_complies_with_Rule_204_b"
      sort (condsFrom "Split_0" bx)
        `shouldBe` sort
          [ "notice_complies_with_Rule_204_b"
          , "not(notice_complies_with_Rule_204_b)"
          ]

    -- The L4 guard is not deleted, it is demoted. A wiring that dropped it
    -- would pass every assertion above.
    it "the L4 guard survives as documentation on the flow it used to condition" $ do
      bx <- withDmn "ongoing reporting obligation"
      let docs = [d | f <- bx.bxProcess.procFlows, f.flowFrom == "Split_0", Just d <- [f.flowDoc]]
      length docs `shouldBe` 3
      docs `shouldSatisfy` any (Text.isInfixOf "`annual cycles` AT MOST 0")

    -- Every arrival, including the renewal loop. Drawing the task in front of
    -- only the first arrival would leave the loop re-entering the gateway with
    -- a stale answer, which no checker in the repo would notice.
    it "every flow into the gateway is rerouted through the task" $ do
      bx <- withDmn "ongoing reporting obligation"
      [c] <- pure (callsOf bx)
      c.dmcLabel `shouldBe` "ongoing reporting obligation"
      [f | f <- bx.bxProcess.procFlows, f.flowTo == "Split_0"] `shouldSatisfy` \fs ->
        map (.flowFrom) fs == ["Decide_0"]
      length [f | f <- bx.bxProcess.procFlows, f.flowTo == "Decide_0"] `shouldBe` 2

    -- gatewayDirection is a claim about the edges (see 'withGatewayDirections'),
    -- and the wiring moved the edges. If this is ever `Mixed` again, either the
    -- reroute stopped covering every arrival or the direction stopped being
    -- recomputed after it.
    it "the rerouted gateway is Diverging, not Mixed" $ do
      bx <- withDmn "ongoing reporting obligation"
      [ n.nodeKind
        | n <- bx.bxProcess.procNodes
        , n.nodeId == "Split_0"
        ]
        `shouldBe` [Gateway ExclusiveGateway Diverging]

  describe "golden" $ forM_ goldenCases \(stem, ruleName, out) -> do
    it (out <> " lowers to stable XML") $
      goldenCase stem ruleName out ".bpmn" \_ bx -> renderBpmn bx

    it (out <> " lowers to a stable fidelity report") $
      goldenCase stem ruleName out ".fidelity.txt" \_ bx ->
        renderReport bx.bxFidelity
 where
  -- (source path relative to examples\/, rule name, golden stem).
  --
  -- The third component exists because the Reg CF corpus holds THREE
  -- regulative rules and a BPMN document holds exactly one process, so one
  -- source yields three pairs of goldens.
  --
  -- The Reg CF rows read from @canon\/us\/regcf\/regcf.l4@ — the corpus itself
  -- (1,268 lines since the rule-version axis landed), not a fixture beside it. There used to be a hand-written
  -- @bpmn\/regcf.l4@ standing in for it, because the extractor could not see
  -- past an @IfThenElse@ to the deontic head and every corpus duty is written
  -- that way. That copy re-declared three deadline constants, renamed four
  -- predicates, dropped the statutory chapeau, invented two @LEST@ clauses the
  -- CFR does not contain, and — because a @ROR@ arm needs an obligation to
  -- hang a @PROVIDED@ on — silently dropped the annual cycle's base case, so
  -- the shipped diagram asserted a duty the corpus discharges. Cutting from
  -- the corpus is what makes all five of those unrepresentable rather than
  -- merely disclosed. See 'L4.StateGraph.guardedIfBranches'.
  goldenCases =
    [ ("bpmn" </> "offering.l4", "the offering", "offering")
    , ("bpmn" </> "handover.l4", "the handover", "handover")
    , ("bpmn" </> "consultation.l4", "the consultation", "consultation")
    , (regcfCorpus, "ongoing reporting obligation", "regcf-reporting")
    , (regcfCorpus, "advertising restriction", "regcf-advertising")
    , (regcfCorpus, "resale restriction", "regcf-resale")
    , ("bpmn" </> "tenancy.l4", "the tenancy", "tenancy-barrier")
    , ("bpmn" </> "tenancy.l4", "receipts", "tenancy-fork")
    , -- The witness for the terminal split: a fork beside a PARTY obligation
      -- that can also breach, so the shared breach terminal must stay an error
      -- end for the party while the fork gets a plain one of its own. Cut
      -- 2026-09-19 after a guard written as "only where the fork is the
      -- terminal's sole feeder" was found to hold on every other fixture here
      -- and to fail on this shape, leaving 409 markings that could complete
      -- only by terminating.
      ("bpmn" </> "tenancy.l4", "receipts and delivery", "tenancy-fork-beside-party")
    , ("bpmn" </> "modals.l4", "the resolution", "modals-may-barrier")
    , ("bpmn" </> "modals.l4", "no subletting", "modals-shant-barrier")
    , ("bpmn" </> "modals.l4", "each approval is published", "modals-may-fork")
    , ("bpmn" </> "modals.l4", "no subletting, severally", "modals-shant-fork")
    , ("bpmn" </> "modals.l4", "quorum by ten", "modals-must-barrier-both-deadlines")
    , ("bpmn" </> "modals.l4", "approve, or else", "modals-must-fork-join-deadline")
    , ("bpmn" </> "option.l4", "the option", "option")
    ]

  regcfCorpus = "canon" </> "us" </> "regcf" </> "regcf.l4"

  goldenCase srcPath ruleName out ext render = do
    dataDir <- Paths_jl4.getDataDir
    let examples = dataDir </> "examples"
        root = examples </> "bpmn"
    src <- Text.readFile (examples </> srcPath)
    let sg = case [g | g <- graphsOf src, g.sgName == ruleName] of
          (g : _) -> g
          [] -> error (srcPath <> ": no state graph named " <> show ruleName)
        -- The CLI lowers the module to DMN and hands the BPMN side the result
        -- (jl4/app/L4/Cli/Export.hs, 'dmnDrgFor'), so the goldens must too, or
        -- they would pin an exporter nobody runs. 'drgAsCli' is DmnExport's own
        -- helper, imported rather than copied — see its export list.
        bx =
          stateGraphToBpmn
            defaultBpmnOptions {optWiring = Just (wiringFromDrg (drgAsCli srcPath src))}
            sg
    pure
      Golden
        { output = render sg bx
        , encodePretty = Text.unpack
        , writeToFile = Text.writeFile
        , readFromFile = Text.readFile
        , goldenFile = root </> "expected" </> (out <> ext)
        , actualFile = Just (root </> "expected" </> (out <> ext <> ".actual"))
        , failFirstTime = True
        }

  graphsOf src = case checkWithImports emptyVFS src of
    Left errs -> error ("fixture failed to typecheck: " <> show errs)
    Right r -> extractStateGraphs r.tcdModule

  -- One of the .l4 files under examples/bpmn, lowered — so a golden fixture can
  -- be asserted about rather than only compared byte for byte.
  exportOfFile stem ruleName = do
    dataDir <- Paths_jl4.getDataDir
    src <- Text.readFile (dataDir </> "examples" </> "bpmn" </> (stem <> ".l4"))
    case [g | g <- graphsOf src, g.sgName == ruleName] of
      (g : _) -> pure (stateGraphToBpmn defaultBpmnOptions g)
      [] -> error (stem <> ".l4: no state graph named " <> show ruleName)

  fixtures =
    [ ("chain" :: Text, linearSrc)
    , ("late", lestSrc)
    , ("split", randSrc)
    , ("both", randJoinSrc)
    , ("nested", nestedJoinSrc)
    , ("guarded", guardSrc)
    , ("rule", shantSrc)
    , ("optional", mayNoLestSrc)
    , ("both", randDeadlockSrc)
    , ("mixed", rorInRandSrc)
    , ("deferred", opaqueDeadlineSrc)
    , ("rule", shantOpaqueSrc)
    , ("group", everyBarrierSrc)
    , ("group", everyForkSrc)
    , ("group", everyJoinDeadlineSrc)
    , ("group", shantBarrierSrc)
    , ("group", shantForkSrc)
    , ("group", mayBarrierSrc)
    , ("group", mayForkSrc)
    ]
