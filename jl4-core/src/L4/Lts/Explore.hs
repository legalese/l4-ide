{-# LANGUAGE PatternSynonyms #-}
-- | The explicit labelled transition system of a contract, by iterating the
-- what-if: @l4 explore@ (REGULATIVE-LOWERING-SPEC.md §4, work package WP1).
--
-- "L4.Lts.WhatIf" answers one question about one position: what each
-- candidate event would do, by replaying it on the evaluator. This module
-- asks that question again of every position the answers lead to, breadth
-- first, until no new position turns up or a bound stops it. Every edge is
-- a replay; nothing about the deontic machine is re-derived here (§2.4 of
-- LTS-VISUALISER, which the spec's §2 adopts as the reference semantics).
--
-- == What a state is (§4.1)
--
-- Two positions are one state when their canonical forms are equal. The
-- canonical form ('StateKey') is:
--
-- * the residual, printed after every LOCAL it closed over has been read
--   back through the heap ('reifyExpr', but sparing the module's top-level
--   names, which mean the same thing in every position and print by name
--   whether or not a run happened to force them). Printing erases source
--   ranges and spells every name as the rule wrote it, which is the
--   renaming-in-order-of-occurrence of §4.1 for residuals that come from one
--   source;
-- * beside the printed text, what each name left in it stands for
--   ('L4.Lts.Explore.Meaning'): a local the replay has not worked out, a
--   function local to the rule, or a section @GIVEN@ a @WITH@ has given
--   another value prints by its name only, and two positions that differ in
--   it are two states (legalese/l4-ide#1165). The same is kept for a ledger
--   value and a kept answer that have no literal form. So two states of a
--   graph can print alike;
-- * a projection of the ledgers: a cell some @RECALL ALL@ reads keeps its
--   whole history in recorded order; a cell read only by @RECALL@ keeps its
--   latest entry, which is all a last-write-wins read can see; a cell
--   nothing reads is dropped, and named in the coverage as write-only. When
--   the modules use @EVAL AS OF SYSTEM TIME@ or @EVAL UNDER VALID TIME@, a
--   read can see past the latest entry, so every read cell keeps its whole
--   history with its valid-from stamps. The second rule is narrower than
--   §4.1's text ("in recorded order" for every read cell) and was measured
--   on the dinner fixtures before it was adopted (their README, "What the
--   explorer must know", point 1);
-- * the answer each rule with no inputs that reads a ledger, of the module
--   or of one it imports, was forced to in this run, if it was (an imported
--   one in the replay's own copy of the imports' heap,
--   'L4.EvaluateLazy.freshImportsHeap'): the evaluator keeps a rule's first
--   answer, so such a rule's answer is part of where the run stands even
--   though the ledger has moved on (the fixtures' README, "Traps"). It is
--   read through the environment of an obligation in force, because the
--   evaluator gives each directive a fresh top-level heap and returns only
--   the first pass's, which no directive forces
--   (@forEachDirectiveFreshHeap@, measured 2026-10-26: read from the
--   returned heap, the answer was never there). A position with no
--   obligation in force has no future for a stale answer to change, so
--   there the answer is left out;
-- * the clock, DROPPED under the region scheme of §4.5: what is kept is,
--   for each live deadline whose instant is known, whether the clock has
--   already passed it. Positions that agree on all of that and differ only
--   in the clock are time-abstract bisimilar while no guard reads the
--   clock, which is the region scheme's own condition. Under @--grid@ the
--   clock is kept whole.
--
-- == What an edge is (§4.2, §4.5, §4.6)
--
-- An edge is a candidate the replay TOOK: it led to @FULFILLED@, to a
-- breach, or to another position. An act the contract passed over is no
-- edge; an act that leaves the state as it was is a self-loop, labelled with
-- the act. A state that ends up with no edge at all, with nothing at it
-- untried, refused or cut by a bound, gets one self-loop labelled
-- @terminal@, so that no checker reads it as a deadlock (§4.6).
--
-- A candidate whose action pattern binds a variable names a SET of acts.
-- The what-if replays one act from it; exploration cannot, so the set is
-- ENUMERATED when the variable's type is finite ('enumerateType'), and every
-- constructor whose fields are not refused LOUDLY, by name ('Refusal'), with
-- the finite constructors beside it still explored. No sample is ever
-- tried in a refused constructor's place (§4.2, ruled R-L4).
--
-- By default an act fires at a choice of WHOLE instants (§4.5, T2: contract
-- time is discrete): the instant of the last event, the earliest live deadline
-- exactly, the instants where a window opens, the instants at which a
-- deadline some chain of acts would start falls on one fixed in absolute
-- time (a /tie/), and one instant between each of those. The clock where the
-- position already stands is tried too, and it is a fraction after a start
-- such as @AT 0.5@ or after time passes a deadline that is one; @--grid N@
-- tries the multiples of N instead. See 'instantsFor'. An act is never fired
-- past a live deadline: the machine
-- would expire the deadline first and the edge would carry the act's name for
-- the deadline's effect, so a later instant is reached by the tick past the
-- deadline and then the act, which is the same position with honest labels.
-- A deadline that only the act's successor holds has no tick to take: in a
-- position that holds no deadline, with no @--until@, the act is also tried
-- once past the last instant at which anything can change. What a lapse
-- behind such a deadline arms can still be missed (legalese/l4-ide#1088).
module L4.Lts.Explore
  ( -- * Where an exploration starts
    Start (..)
  , TraceOrigin (..)
  , startsOf
  , startsFromTraces
  , startNamed
  , startText
    -- * Options
  , ExploreOptions (..)
  , TimeScheme (..)
  , defaultExploreOptions
    -- * What the modules read
  , ReadSites (..)
  , readSitesOf
  , readsNormLogRefusal
  , keepCells
    -- * The graph
  , Graph (..)
  , StateNode (..)
  , BreachVerdict (..)
  , breachVerdictOf
  , Transition (..)
  , EdgeKind (..)
  , EdgeInfo (..)
  , Lapse (..)
  , lapseOfKey
  , LedgerCell (..)
  , Keep (..)
  , Coverage (..)
  , InstantStats (..)
  , Stop (..)
  , Refusal (..)
  , UntriedNote (..)
  , explore
  , isSettleTickLabel
  , coverageComplete
  , openStates
  , replayPath
  , positionAlong
  , FromNote (..)
  , PassedEvent (..)
  , PassedKind (..)
  , passedOverText
  , historyPassedOver
  , passedOverUncheckedNote
    -- * What tests hold the scheme to
  , Explorer
  , newExplorer
  , rigFor
  , liveDeadlines
  , timeSignature
  , keyText
  , withoutDirectives
  , decidesOf
    -- * Rendering
  , renderGraph
  , coverageLine
  , refusalText
  , graphJson
  , graphDot
    -- * Finite types
  , Domain (..)
  , Refused (..)
  , enumerateType
  , contractActionType
  ) where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Base.Text as Text
import Base.Text (textShow)
import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))
import Data.Char (isDigit)
import Data.Ratio (denominator)
import qualified Data.Sequence as Seq
import Data.Sequence (Seq (..))
import qualified Optics
import Control.Exception (handle, throwIO)

import L4.Annotation (HasSrcRange (..), emptyAnno, getAnno)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..), prettySrcRange)
import L4.Evaluate.Ledger (LedgerEvent' (..), LedgerStore, LedgerStore' (..), Provenance (..), skipped)
import L4.Evaluate.NormLog (holdsAddress)
import L4.Evaluate.ValueLazy hiding (Blame)
import L4.EvaluateLazy.Machine (anchorInstant, eventsInRunOrder, joinCheckpointName, joinFailpointName, lifecycleActorUnique, lifecycleArmedUnique, lifecycleGroupDeadlineUnique, outOfDateOrderRefusal, pattern ValFulfilled)
import L4.EvaluateLazy
  ( EntityInfo
  , EvalConfig (..)
  , EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , execEvalModuleWithDeonticLog
  , prettyEvalException
  , prettyReductionOutcome
  )
import L4.EvaluateLazy.DeonticStep (BreachSummary (..), Branch (..), DeonticStep (..), EventKey (..), FailureSummary (..), MemberOf (..), NamedParty (..), NormKey (..), StepOutcome (..), isBarrier)
import L4.EvaluateLazy.Endings (canBeEnded)
import L4.EvaluateLazy.Exceptions (EvalException (..), LimitStopped (..), UserEvalException (..), isLimitStop)
import L4.Lts.Explore.Meaning (Root (..), Scope (..), depthLimit, meanings)
import L4.Lts.List (partyText)
import L4.Lts.Marking (Bearer (..), Blame (..), BlameEntry (..), Countdown (..), LiveNorm (..), Opens (..), RawObligation (..), blameOf, liveObligations, modalWord, renderLive)
import L4.Lts.WhatIf
import L4.Print (prettyLayout)
import L4.Syntax
import qualified L4.TypeCheck as TypeCheck
import L4.Instant (isDatedStart)
import L4.Utils.Ratio (prettyRatio)

----------------------------------------------------------------------------
-- Where an exploration starts
----------------------------------------------------------------------------

-- | A contract at its outset: what a @#TRACE contract AT at WITH@ with no
-- events would replay.
data Start = MkStart
  { stName     :: !Text
    -- ^ the contract as written, for the reader
  , stContract :: !(Expr Resolved)
  , stAt       :: !(Expr Resolved)
    -- ^ the @AT@ as written, for the reader
  , stClock    :: !(Maybe Rational)
    -- ^ the clock it is, once read ('explore' reads it): the replay is handed
    -- this as a literal, so a start below 0, or one that is an expression
    -- (@AT (10 + 5)@, @AT (DATE_SERIAL ...)@), is where the clock begins
  , stHistory  :: ![Expr Resolved]
    -- ^ events replayed before anything is explored, in order: none for the
    -- outset; with @--from-trace@, a @#TRACE@'s events, and a @WAITUNTIL@
    -- for @--now@. Every replay of the exploration is handed them first
    -- ('rigFor'), so a state's 'snPath' is the explorer's own moves after
    -- them. 'explore' writes each one's instant as a number, as it does the
    -- start's ('resolveStart')
  , stFrom     :: !(Maybe TraceOrigin)
    -- ^ where the history came from, for the reader; 'Nothing' at the outset
  }

-- | The @#TRACE@ a history was taken from.
data TraceOrigin = MkTraceOrigin
  { toLine   :: !(Maybe Int)
    -- ^ the line the @#TRACE@ is on
  , toEvents :: !Int
    -- ^ how many of its events the history replays
  , toOf     :: !Int
    -- ^ how many events it has
  , toNow    :: !(Maybe Rational)
    -- ^ @--now@: the instant a @WAITUNTIL@ after them takes the clock to
  }

-- | What the replay is told the start is: the clock when it is read, else the
-- @AT@ as written.
startExpr :: Start -> Expr Resolved
startExpr s = maybe s.stAt (Lit emptyAnno . NumericLit emptyAnno) s.stClock

-- | One start per distinct contract and @AT@ among the module's @#TRACE@s,
-- in source order. The traces' events are not replayed: from the outset
-- they are one path among those the exploration walks.
startsOf :: Module Resolved -> [Start]
startsOf m = nubOrdOn (\ s -> (s.stName, prettyLayout s.stAt))
  [ MkStart {stName = prettyLayout tr.trContract, stContract = tr.trContract, stAt = tr.trStart, stClock = Nothing, stHistory = [], stFrom = Nothing}
  | tr <- tracesOf m ]

-- | @--from-trace@: one start for EVERY @#TRACE@ of the module, in source
-- order, each at the position its events leave: the first @n@ of them when a
-- number is given (@--events@), all of them otherwise, then, with @--now T@, a
-- @WAITUNTIL T@. Two traces of one contract are two starts, since their
-- histories differ. A number larger than a trace's events is refused, naming
-- the trace, rather than read as all of them.
startsFromTraces :: Maybe Int -> Maybe Rational -> Module Resolved -> Either Text [Start]
startsFromTraces mEvents mNow m = for (tracesOf m) \ tr -> do
  let line = (.start.line) <$> rangeOf tr.trDirective
      total = length tr.trEvents
      n = fromMaybe total mEvents
      where_ = maybe "the #TRACE" (\ l -> "the #TRACE on line " <> textShow l) line
  when (n < 0) (Left "--events N: N must be 0 or more")
  when (n > total) (Left ("--events " <> textShow n <> ": " <> where_ <> " has " <> count total "event"))
  Right MkStart
    { stName = prettyLayout tr.trContract
    , stContract = tr.trContract
    , stAt = tr.trStart
    , stClock = Nothing
    , stHistory = take n tr.trEvents <> [ hypotheticalExpr (Tick t) | Just t <- [mNow] ]
    , stFrom = Just MkTraceOrigin {toLine = line, toEvents = n, toOf = total, toNow = mNow}
    }

-- | Where a graph starts, for a heading or a model's comment: @at T@ for the
-- outset, and with a history, which events of which @#TRACE@ it replays.
startText :: Start -> Text
startText s = case s.stFrom of
  Nothing -> "at " <> prettyLayout s.stAt
  Just o -> "at " <> prettyLayout s.stAt <> ", after "
    <> (if o.toEvents == o.toOf then "the " <> count o.toOf "event" else textShow o.toEvents <> " of the " <> count o.toOf "event")
    <> " of " <> maybe "its #TRACE" (\ l -> "the #TRACE on line " <> textShow l) o.toLine
    <> maybe "" (\ t -> ", then time passing to " <> prettyRatio t) o.toNow

-- | A rule with no inputs, at this @AT@: at the top level or under a @§@
-- heading, found as 'L4.Lts.List.freshTrace' finds it for @l4 lts@
-- ('ruleNamed'), since a contract that is explored is usually written in
-- sections.
startNamed :: EntityInfo -> Module Resolved -> Text -> Rational -> Either Text Start
startNamed info m wanted at = do
  contract <- ruleNamed info m wanted
  Right MkStart
    { stName = wanted
    , stContract = contract
    , stAt = Lit emptyAnno (NumericLit emptyAnno at)
    , stClock = Just at
    , stHistory = []
    , stFrom = Nothing
    }

----------------------------------------------------------------------------
-- Options
----------------------------------------------------------------------------

data ExploreOptions = MkExploreOptions
  { eoMaxDepth  :: !Int
    -- ^ events on a path; a state this deep is counted and not expanded
  , eoMaxStates :: !Int
    -- ^ states; a new state past this many is not added
  , eoUntil     :: !(Maybe Rational)
    -- ^ the clock bound: no event later than this instant. A tick past it
    -- is not taken, and is counted in the coverage
  , eoTime      :: !TimeScheme
  , eoMaxActs   :: !Int
    -- ^ the most acts one variable's type may enumerate to before the
    -- variable is refused as too large
  , eoMaxInstants :: !Int
    -- ^ the most instants one act is tried at in one state; more are not
    -- tried, and the coverage says so
  , eoChains    :: !Bool
    -- ^ under 'Regions', search the ties that need a CHAIN of acts too (an
    -- act starts a deadline, the next act's tie is in reach only if this one
    -- was early enough). Off, they are not searched, and the coverage says
    -- how many (state, act) pairs they would have added instants to
  }

-- | How the instant an act fires at is chosen (§4.5).
data TimeScheme
  = Regions
    -- ^ whole instants where something can change, and the clock where the
    -- position stands, chosen by 'instantsFor'; the clock is not in the state
  | Grid !Rational
    -- ^ the instant of the last event and every multiple of this step from
    -- the first instant the act's window is open to the earliest live
    -- deadline; the clock is in the state. For a guard that reads the clock
    -- arithmetically, on the condition that every event time, deadline and
    -- opening is a multiple of the step, which is checked ('offGrid')
  deriving stock (Eq, Show)

defaultExploreOptions :: ExploreOptions
defaultExploreOptions = MkExploreOptions
  { eoMaxDepth = 100
  , eoMaxStates = 10000
  , eoUntil = Nothing
  , eoTime = Regions
  , eoMaxActs = 4096
  , eoMaxInstants = 256
  , eoChains = False
  }

----------------------------------------------------------------------------
-- What the modules read
----------------------------------------------------------------------------

-- | What the state has to keep of the ledgers, decided statically from the
-- @RECALL@ sites of the modules (§4.1): so it is not a ruling.
data ReadSites = MkReadSites
  { rsCells      :: !(Map Text Bool)
    -- ^ every cell some @RECALL@ reads, and whether some @RECALL ALL@ does
  , rsReadsNormLog :: !Bool
    -- ^ a rule of the modules reads the norm log (@OUTSTANDING@, @EVER FAILED@, ...): the
    -- explorer does not support that, and 'explore' says so ('readsNormLogRefusal';
    -- STATES, condition 4, 2026-12-26, and the review of #893)
  , rsTimeScoped :: !Bool
    -- ^ the modules use @EVAL AS OF SYSTEM TIME@ or @EVAL UNDER VALID
    -- TIME@, through which a read can see past a cell's latest entry
  , rsLedgerCafs :: !(Map Unique Text)
    -- ^ the rules with no inputs that read a ledger and also record, directly
    -- or through another rule: the main module's, and those of the modules it
    -- imports that it reaches by name ('reachableRules'). The evaluator works
    -- a rule that records out once, because a force that writes is never read
    -- again (it would write twice), so its first answer is kept and two
    -- positions that differ only in it have different futures. A rule that
    -- only reads is read again once the ledger has changed (N12 option D,
    -- legalese/l4-ide#1237), so its answer is a function of the ledger the
    -- state holds, and of who is acting where it reads the acting party's own
    -- ledger, which the state holds too ('rsOwnLedger'), and it is not here.
  , rsOwnLedger  :: !Bool
    -- ^ the modules read the acting party's own ledger somewhere, with a bare
    -- @RECALL@, or write to it in a @PROVIDED@ or a deadline, with a @RECORD@
    -- that names no recipient. Whose ledger that is depends on the hand-off that
    -- armed the obligation asking, so the state then says who that was
    -- ('actorLines', legalese/l4-ide#1288). A @RECORD@ in a @HENCE@ or @LEST@ is
    -- made as the party of that hand-off, which the residual does say
  , rsBreachScan :: !(Map Unique BreachScan)
    -- ^ what each rule holds for 'alikeBreachesOf': the state's lost-side failures are
    -- their printed lines, so which of two @BREACH@ sites that print alike declared
    -- one is not in it (legalese/l4-ide#1377)
  , rsInputRules :: !(Set Unique)
    -- ^ the rules that take inputs: one mentioned without its inputs is passed as a value
  , rsConstructors :: !(Set Unique)
    -- ^ the constructors the modules declare
  , rsDatedDue   :: !(Set SrcRange)
    -- ^ the obligations (by their action's place in the source) whose deadline
    -- may be fixed in absolute time: @BEFORE date@, or @WITHIN d OF …@
  , rsDatedOpen  :: !(Set SrcRange)
    -- ^ and those whose opening is: @AFTER d OF …@, or an @AFTER@ whose
    -- operand is not a literal number, which may be a date
  , rsAmbiguous  :: !(Set Unique)
    -- ^ the top-level terms (rules, constants, constructors, fields: not
    -- types, not inputs or locals) of the module and of the modules it imports
    -- that another is spelled like (two sections each with a rule of one
    -- name): the printed residual cannot tell them apart, so the state key says
    -- which (legalese/l4-ide#1167)
  , rsReads      :: !ModuleReads
    -- ^ what a deadline is not worked out through ('Closed'), read off the
    -- module and the modules it imports ('moduleReadsAtDefaults')
  , rsRorOperands :: !(Set SrcRange)
    -- ^ where each operand of an @ROR@ is written, so that the key says which side of a
    -- compound a duty is on only where an @ROR@ is among them ('sideLines')
  , rsMentionsArming :: !Bool
    -- ^ the modules write @THE ARMING@ somewhere, as an anchor or on its own. Only then does
    -- 'stateKey' look for an obligation whose continuation counts from the instant it was armed
    -- at (legalese/l4-ide#1489)
  , rsArmingRules :: !(Set Unique)
    -- ^ the rules among those the modules reach that write @THE ARMING@, directly or by naming
    -- a rule that does ('armingContinuation')
  , rsInstantReads :: !(Map Unique InstantReads)
    -- ^ what each rule the modules reach does with an instant as a value ('instantReadsOf',
    -- legalese/l4-ide#1645)
  , rsAskedCells :: !(Set Text)
    -- ^ the cells kept for a property or by request ('keepCells')
  }

-- | What an expression does with an instant as a value: @THE JOIN@, @THE DEADLINE@, @THE ARMING@
-- and @THE TIME OF THE ACTION@, where they do not say what a deadline or an opening counts from.
data InstantReads = MkInstantReads
  { irWords :: !(Set LifecyclePoint)
    -- ^ the ones it reads, other than to record them
  , irCells :: !(Set Text)
    -- ^ the cells it records one in, or a value worked out from one
  , irRecalls :: !(Set Text)
    -- ^ the cells it reads
  }

instance Semigroup InstantReads where
  MkInstantReads a b c <> MkInstantReads a' b' c' = MkInstantReads (a <> a') (b <> b') (c <> c')

instance Monoid InstantReads where
  mempty = MkInstantReads Set.empty Set.empty Set.empty

-- | What a module defines at its top level that a residual can print in place
-- of another: rules with their @AKA@ names, constants, constructors and fields,
-- in every section. The inputs and locals of a rule are not among them (a local
-- in a residual is bound by the run and the key holds what it is bound to), and
-- neither are the names of types, which a residual does not print as a term: a
-- record type and its constructor are spelled alike without being confused
-- (legalese/l4-ide#1167).
topTermNames :: Module Resolved -> [Resolved]
topTermNames (MkModule _ _ section) = inSection section
  where
    inSection (MkSection _ _ _ _ decls) = concatMap inDecl decls
    inDecl = \ case
      Decide _ (MkDecide _ _ (MkAppForm _ name _ aka) _) -> name : aliases aka
      Assume _ (MkAssume _ _ (MkAppForm _ name _ aka) _ _) -> name : aliases aka
      Declare _ (MkDeclare _ _ _ typeDecl) -> inType typeDecl
      Section _ s -> inSection s
      _ -> []
    -- a rule's @AKA@ names are names of it too, and a residual prints the one
    -- the call was written with
    aliases = maybe [] \ (MkAka _ names) -> names
    inType = \ case
      RecordDecl _ con fields -> maybeToList con <> [ n | MkTypedName _ n _ _ _ <- fields ]
      EnumDecl _ cons -> concat [ n : [ f | MkTypedName _ f _ _ _ <- fields ] | MkConDecl _ n fields <- cons ]
      _ -> []

-- | The constructors a module declares: those of its enumerations and its records.
constructorNames :: Module Resolved -> [Resolved]
constructorNames (MkModule _ _ section) = inSection section
  where
    inSection (MkSection _ _ _ _ decls) = concatMap inDecl decls
    inDecl = \ case
      Declare _ (MkDeclare _ _ _ typeDecl) -> inType typeDecl
      Section _ sub -> inSection sub
      _ -> []
    inType = \ case
      RecordDecl _ con _ -> maybeToList con
      EnumDecl _ cons -> [ n | MkConDecl _ n _ <- cons ]
      _ -> []

-- | What an expression holds that matters to 'alikeBreachesOf'.
data BreachScan = MkBreachScan
  { bsSites :: [(Maybe (Expr Resolved), Maybe (Expr Resolved))]
    -- ^ its @BREACH@ sites: the party and the reason, as written
  , bsReusable :: Bool
    -- ^ a @BREACH@ sits in a lambda or a local rule, which can run as often as it is called
  , bsRefs :: [Unique]
    -- ^ the names it mentions, once for each mention, and once more for a mention that
    -- can run more than once (in a lambda or a local rule, or a rule that takes inputs
    -- passed as a value): such a mention counts as two
  }

scanBody :: Set Unique -> Expr Resolved -> BreachScan
scanBody inputRules body = MkBreachScan
  { bsSites = [ (p, r) | Breach _ p r <- subs ]
  , bsReusable = or [ True | e <- under, Breach {} <- subExprsOf e ]
  , bsRefs = map getUnique (namesIn body)
      <> map getUnique (concatMap namesIn under)
      <> [ getUnique n | App _ n [] <- subs, Set.member (getUnique n) inputRules ]
  }
  where
    subs = subExprsOf body
    under = [ b | Lam _ _ b <- subs ]
      <> [ d | Where _ _ ds <- subs, LocalDecide _ (MkDecide _ _ _ d) <- ds ]
      <> [ d | LetIn _ ds _ <- subs, LocalDecide _ (MkDecide _ _ _ d) <- ds ]

-- | Can the lost-side failures of this contract be confused with one another? The
-- state keys them by the line each prints, sorted, so two @BREACH@ sites that print
-- the same party and reason, or one site that runs twice (a rule called from two
-- places, a lambda or a local rule, a rule passed as a value), are one line whichever of
-- them declared a failure, and two histories that lost different sides can be one state
-- that names the wrong parties or lists them in another order than a run
-- (legalese/l4-ide#1377). Only the sites the contract reaches count, the contract's own
-- among them, and two are taken for alike unless their party or reason must differ: a
-- @BY@ or a @BECAUSE@ that one has and the other has not, two different constructors or
-- two constructor applications with different literals, two different texts written out;
-- a name or a rule input can hold the same party or the same text as another.
-- A rule counts as run twice when a name is mentioned twice on the way to it (counted
-- once for each edge of the graph, and one more for a mention that can run more than
-- once), or when what reaches it does.
alikeBreachesOf :: ReadSites -> Expr Resolved -> Bool
alikeBreachesOf sites contract = own.bsReusable || any reused withSites || or [ not (differ x y) | (i, x) <- zip [0 :: Int ..] allSites, (j, y) <- zip [0 ..] allSites, i < j ]
  where
    own = scanBody sites.rsInputRules contract
    scanOf u = Map.lookup u sites.rsBreachScan
    refsOf u = maybe [] (\ sc -> sc.bsRefs) (scanOf u)
    reachable = visit Set.empty own.bsRefs
    visit seen = \ case
      []                         -> seen
      u : rest
        | Set.member u seen -> visit seen rest
        | otherwise         -> visit (Set.insert u seen) (refsOf u <> rest)
    withSites = [ u | u <- Set.toList reachable, Just sc <- [scanOf u], not (null sc.bsSites) ]
    allSites = own.bsSites <> concat [ sc.bsSites | u <- withSites, Just sc <- [scanOf u] ]
    reused u = Set.member u twice || maybe False (\ sc -> sc.bsReusable) (scanOf u)
    -- the rules mentioned at least twice, and the rules they reach
    mentions = Map.fromListWith (+) [ (t, 1 :: Int) | t <- own.bsRefs <> concatMap refsOf (Set.toList reachable) ]
    twice = grow seed (Set.toList seed)
      where seed = Set.fromList [ u | (u, n) <- Map.toList mentions, n >= 2 ]
    grow seen = \ case
      []       -> seen
      u : rest ->
        let new = [ t | t <- refsOf u, not (Set.member t seen) ]
        in grow (foldr Set.insert seen new) (new <> rest)
    isCon c = Set.member (getUnique c) sites.rsConstructors
    presence a b = case (a, b) of
      (Nothing, Just _) -> True
      (Just _, Nothing) -> True
      _                 -> False
    literalDiffers a b = case (a, b) of
      (Lit _ (StringLit _ x), Lit _ (StringLit _ y)) -> x /= y
      (Lit _ (NumericLit _ x), Lit _ (NumericLit _ y)) -> x /= y
      _ -> False
    partyDiffers a b = presence a b || case (a, b) of
      (Just (Lit _ (StringLit _ x)), Just (Lit _ (StringLit _ y))) -> x /= y
      (Just (App _ c as), Just (App _ d bs))
        | isCon c, isCon d -> getUnique c /= getUnique d || or (zipWith literalDiffers as bs)
      _ -> False
    reasonDiffers a b = presence a b || case (a, b) of
      (Just (Lit _ (StringLit _ x)), Just (Lit _ (StringLit _ y))) -> x /= y
      _ -> False
    differ (p1, r1) (p2, r2) = partyDiffers p1 p2 || reasonDiffers r1 r2

-- | The read sites of the module explored and of the modules it imports.
-- A constant that reads a ledger and also records is keyed by its kept answer
-- wherever it is defined: in the module, or in a module it imports and
-- reaches by name, however many imports away. Since review of
-- smucclaw/l4-ide#1107 the imported rules count when 'readers' follows a
-- call. Until legalese/l4-ide#1237 every constant that reads a ledger was
-- keyed: the evaluator kept the first answer of all of them. It now reads
-- one that only reads again once the ledger has changed, so only one that
-- records too is kept ('recorders'). That each replay forces its own copy of
-- an imported constant is the evaluator's own since smucclaw/l4-ide#1116
-- ('L4.EvaluateLazy.freshImportsHeap'), and not this module's.
readSitesOf :: Module Resolved -> [Module Resolved] -> ReadSites
readSitesOf main imported = MkReadSites
  { rsCells = Map.fromListWith (||)
      [ (s, mode == RecallAll) | ReadCell _ _ _ mode (Lit _ (StringLit _ s)) <- everyExpr ]
  , rsReadsNormLog = any moduleReadsNormLog (main : imported)
  , rsTimeScoped = any scoped (concatMap (Optics.toListOf (Optics.gplate @Resolved)) (main : imported))
  , rsLedgerCafs = Map.fromList
      [ (u, nameToText n)
      | (Def u n, [], _) <- rules
      , Set.member u readers, Set.member u recorders ]
  , rsOwnLedger = not (null [ () | ReadCell _ Nothing False _ _ <- everyExpr ]) || any writesOwn askedOfActs
  , rsBreachScan = Map.fromListWith (\ a b -> MkBreachScan (a.bsSites <> b.bsSites) (a.bsReusable || b.bsReusable) (a.bsRefs <> b.bsRefs))
      [ (getUnique name, scanBody inputRules body) | (name, _, body) <- rules ]
  , rsInputRules = inputRules
  , rsConstructors = Set.fromList [ getUnique n | m <- main : imported, n <- constructorNames m ]
  , rsDatedDue = Set.fromList
      [ r | Regulative _ d <- everyExpr, any datedDue (maybeToList d.due <> onceDue d.join), Just r <- [rangeOf d.action] ]
  , rsDatedOpen = Set.fromList
      [ r | Regulative _ d <- everyExpr, maybe False datedOpen d.opens, Just r <- [rangeOf d.action] ]
  , rsAmbiguous = Set.unions [ us | us <- Map.elems spelt, Set.size us > 1 ]
  , rsReads = moduleReadsAtDefaults main imported
  , rsRorOperands = Set.fromList [ r | ROr _ a b <- concatMap subExprsOf everyExpr, e <- [a, b], Just r <- [rangeOf e] ]
  , rsMentionsArming = any writesArming everyExpr -- every expression is a root, so one nested in a @HENCE@ counts
  , rsArmingRules = armers
  , rsInstantReads = Map.fromListWith (<>) [ (getUnique name, instantReadsOf body) | (name, _, body) <- rules ]
  , rsAskedCells = Set.empty
  }
  where
    inputRules = Set.fromList [ getUnique n | (n, ps, _) <- rules, not (null ps) ]
    spelt = Map.fromListWith Set.union
      [ (unqualifiedNameToText n, Set.singleton u) | m <- main : imported, Def u n <- topTermNames m ]
    -- a group's own deadline is its members' too ('deadlineOf'). OF THE ARMING
    -- there is the EVERY's own arming, which is what no anchor means
    onceDue = \ case
      Just (JoinOnce _ _ (Just (MkDeadline _ _ (Just (AnchorArming _))))) -> []
      Just (JoinOnce _ _ (Just d))                                        -> [d]
      _                                                                   -> []
    datedDue = \ case
      MkBefore _ _ -> True
      MkDeadline _ _ anchor -> isJust anchor
    -- every anchor counts, the three lifecycle ones too: @OF THE ARMING@
    -- counts from when the ENCLOSING obligation was armed, which at the outset
    -- is a fixed day (a review found the miss when it was left out)
    datedOpen (MkOpening _ offset anchor) = isJust anchor || case offset of
      Lit _ (NumericLit _ _) -> False
      _ -> True
    everyExpr = concatMap exprsOf (main : imported)
    -- every name in the modules, however it is spelt, as 'readers' below
    scoped r = getUnique r `elem` [TypeCheck.evalAsOfSystemTimeUnique, TypeCheck.evalUnderValidTimeUnique]
    -- the rules 'readers' follows a call into: the module's, and those of
    -- its imports that it reaches by name, each with the names it mentions
    rules = reachableRules main imported
    allDecides = [ (name, body, refsOf body) | (name, _, body) <- rules ]
    -- the least set of the module's rules that read a ledger, directly or
    -- by naming one that does, however it is spelt ('namesIn', every name
    -- at every node). Until review of smucclaw/l4-ide#1107 only variables
    -- and positional calls counted, on unstable too, so a constant that
    -- reached a ledger reader through WITH, as a genitive, or through a
    -- wrapper of either was not keyed, and two positions that differed only
    -- in its kept answer were one state.
    readers = fixpoint (Set.fromList [ getUnique name | (name, body, _) <- allDecides, readsDirectly body ])
    readsDirectly body = not (null [ () | ReadCell {} <- subExprsOf body ])
    -- the same for the rules that record (@RECORD@, @COMMIT@, @ATTEST@,
    -- @ADVISE@): a force that does is cached as it first was
    recorders = fixpoint (Set.fromList [ getUnique name | (name, body, _) <- allDecides, recordsDirectly body ])
    recordsDirectly body = not (null [ () | Record {} <- subExprsOf body ])
    -- the rules that write @THE ARMING@, directly or by naming one that does
    armers = fixpoint (Set.fromList [ getUnique name | (name, body, _) <- allDecides, writesArming body ])
    -- the rules that record in the acting party's own ledger, and what an
    -- obligation works out before its own hand-off
    ownWriters = fixpoint (Set.fromList [ getUnique name | (name, body, _) <- allDecides, recordsOwn body ])
    recordsOwn body = not (null [ () | Record _ Nothing _ _ False _ <- subExprsOf body ])
    writesOwn e = recordsOwn e || not (Set.disjoint (refsOf e) ownWriters)
    askedOfActs = concat [ maybeToList d.action.provided <> edge d.due <> edge d.opens | Regulative _ d <- everyExpr ]
    edge :: Optics.GPlate (Expr Resolved) x => x -> [Expr Resolved]
    edge = Optics.toListOf (Optics.gplate @(Expr Resolved))
    refsOf body = Set.fromList (map getUnique (namesIn body))
    fixpoint s =
      let s' = s <> Set.fromList [ getUnique name | (name, _, refs) <- allDecides, not (Set.disjoint refs s) ]
      in if s' == s then s else fixpoint s'

-- | Keep these cells although no @RECALL@ in the modules reads them: the
-- cells a property reads (§4.1: "every ledger that some rule or property
-- @RECALL@s"). A property here is a boolean decision whose inputs the
-- caller fills from the ledger, so it has no @RECALL@ of its own for
-- 'readSitesOf' to find, and whoever evaluates the properties says which
-- cells they read and how: 'True' for the whole history (an input filled by
-- @RECALL ALL@), 'False' for the latest entry (one filled by @RECALL@). A
-- cell some @RECALL ALL@ in the modules reads stays whole either way.
-- Keeping a cell never merges two positions, it can only split them, so a
-- cell kept that no property needed costs states, not soundness.
keepCells :: [(Text, Bool)] -> ReadSites -> ReadSites
keepCells cells sites = sites
  { rsCells = Map.unionWith (||) (Map.fromListWith (||) cells) sites.rsCells
  , rsAskedCells = Set.fromList (map fst cells) <> sites.rsAskedCells }

-- | Whether an expression, or a part of it, writes @THE ARMING@ of the duty it is the continuation of:
-- as a value, or as the anchor of a deadline, an opening or the deadline of a join. The @HENCE@ and
-- the @LEST@ of a duty written inside it are not looked into: @THE ARMING@ there is that duty's own.
writesArming :: Expr Resolved -> Bool
writesArming = \ case
  Lifecycle _ LifecycleArming -> True
  Regulative _ d ->
    any isArming (anchorsOf d)
      || any writesArming (concat [ children d.subject, children d.action, children d.opens, children d.due, children d.until, children d.join ])
  e -> any writesArming (children e)
  where
    anchorsOf d =
      [ a | Just (MkDeadline _ _ (Just a)) <- [d.due] ]
        <> [ a | Just (MkOpening _ _ (Just a)) <- [d.opens] ]
        <> [ a | Just (JoinOnce _ _ (Just (MkDeadline _ _ (Just a)))) <- [d.join] ]

-- | 'InstantReads' of an expression, with what is written inside it. In a deadline or an opening the
-- bare word that it counts from (@OF THE JOIN@) does not count: the deadline moves with the act,
-- which the explorer reads from the replays ('shiftOrStay'). Any other does, a sum included:
-- @WITHIN (THE DEADLINE PLUS 1)@ falls two days later for each day the act is later, and after a
-- lapse the lapsing event has measured it, so nothing else would say that it moves. A value
-- recorded in a cell that is worked out in the run counts as read.
instantReadsOf :: Expr Resolved -> InstantReads
instantReadsOf = \ case
  Lifecycle _ p -> mempty {irWords = Set.singleton p}
  ReadCell _ who _ _ cell -> foldMap instantReadsOf (maybeToList who) <> case cell of
    Lit _ (StringLit _ c) -> mempty {irRecalls = Set.singleton c}
    _ -> instantReadsOf cell
  Record _ who cell value _ next ->
    let recorded = instantReadsOf value
        others = foldMap instantReadsOf (maybeToList who <> [cell] <> maybeToList next)
    in others <> case cell of
         Lit _ (StringLit _ c) -> recorded {irWords = Set.empty, irCells = recorded.irCells <> Set.fromList [ c | not (Set.null recorded.irWords) ]}
         _ -> recorded
  Regulative _ d ->
    foldMap instantReadsOf (concat [ children d.subject, children d.action, children d.until, maybeToList d.hence, maybeToList d.lest ])
      <> foldMap closing d.due <> foldMap opening d.opens <> foldMap joining d.join
  e -> foldMap instantReadsOf (children e)
  where
    closing = \ case
      MkDeadline _ len from -> instantReadsOf len <> foldMap anchor from
      MkBefore _ day        -> instantReadsOf day
    opening (MkOpening _ len from) = instantReadsOf len <> foldMap anchor from
    joining = \ case
      JoinOnce _ threshold due -> foldMap instantReadsOf (children threshold) <> foldMap closing due
      JoinUpon _ _ due         -> foldMap closing due
    anchor a
      | isJust (lifecyclePointOfAnchor a) = mempty
      | otherwise = foldMap instantReadsOf (children a)

-- | 'InstantReads' of a contract, with those of the rules it reaches.
contractInstantReads :: ReadSites -> Expr Resolved -> InstantReads
contractInstantReads sites contract = instantReadsOf contract <> foldMap (\ u -> Map.findWithDefault mempty u sites.rsInstantReads) (Set.toList reachable)
  where
    reachable = visit Set.empty (scanBody sites.rsInputRules contract).bsRefs
    visit seen = \ case
      [] -> seen
      u : rest
        | Set.member u seen -> visit seen rest
        | otherwise -> visit (Set.insert u seen) (maybe [] (.bsRefs) (Map.lookup u sites.rsBreachScan) <> rest)

-- | The expressions directly inside a syntax node.
children :: Optics.GPlate (Expr Resolved) x => x -> [Expr Resolved]
children = Optics.toListOf (Optics.gplate @(Expr Resolved))

-- | An anchor that counts from the arming of the duty it is written in.
isArming :: Anchor Resolved -> Bool
isArming = \ case
  AnchorArming _ -> True
  AnchorAt _ (Lifecycle _ LifecycleArming) -> True
  _ -> False

exprsOf :: Module Resolved -> [Expr Resolved]
exprsOf = Optics.toListOf (Optics.gplate @(Expr Resolved) Optics.% Optics.cosmosOf (Optics.gplate @(Expr Resolved)))

subExprsOf :: Expr Resolved -> [Expr Resolved]
subExprsOf = Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved)))

----------------------------------------------------------------------------
-- The graph
----------------------------------------------------------------------------

data Graph = MkGraph
  { gStart       :: !Start
  , gStates      :: ![StateNode]
  , gTransitions :: ![Transition]
  , gEdgeEvents  :: !(Map (Int, Text, Int) (Expr Resolved))
    -- ^ the event each act or tick edge was first taken by, with its
    -- instant, keyed as the edge is: a step's counterexample is the path to
    -- its source and then this event ("L4.Lts.Explore.Check")
  , gEdgeInfo    :: !(Map (Int, Text, Int) EdgeInfo)
    -- ^ whose move each act or tick edge is, keyed as the edge is; the
    -- terminal self-loops have none ('graphJson')
  , gKept        :: !(Map Text Bool)
    -- ^ every cell the state keeps, in every ledger: 'True' for its whole
    -- history, 'False' for its latest entry. A cell not here was dropped
    -- wherever it was written, so positions that differ in it may be one
    -- state ("L4.Lts.Explore.Check" labels nothing by such a cell)
  , gCoverage    :: !Coverage
  , gOpenAt      :: !(Map Int Text)
    -- ^ the states with moves the explorer did not draw, and why, apart from
    -- what the untried notes place ('openStates'): a state at the depth bound
    -- left unexpanded, one whose successor the state bound kept out, one with
    -- ticks past the clock bound, one with a refusal
  }

data StateNode = MkStateNode
  { snId       :: !Int
  , snDepth    :: !Int
  , snEvents   :: ![Text]
    -- ^ the path that first reached it, as the events of a @#TRACE@
  , snPath     :: ![Expr Resolved]
    -- ^ the same path, as the events the replay appended
  , snStore    :: !LedgerStore
    -- ^ the ledgers of the position that first reached it, whole: what a
    -- property is evaluated on ("L4.Lts.Explore.Check"). Only the cells the
    -- state keeps ('snLedger') are the same in every position merged into
    -- it, so a property may read only those
  , snResidual :: !Text
    -- ^ the canonical residual ('StateKey')
  , snLedger   :: ![LedgerCell]
    -- ^ the ledger as the state keeps it
  , snClock    :: !Rational
    -- ^ the clock of the position that first reached it; under the region
    -- scheme not part of the state
  , snTerminal :: !Bool
  , snBlame    :: !(Maybe [Text])
    -- ^ 'Nothing' unless the residual is breached; then the parties its breach
    -- names, in the order it lists them (none, for a bare @LEST BREACH@). The
    -- key holds the residual's text, which prints the same entries, so the
    -- merged positions agree on it
  , snUnread   :: ![Text]
    -- ^ the norms the log shows waiting in this state that the explorer holds
    -- no obligation for, one line each ('unreadLine'): what is running there
    -- and cannot be drawn, so what is said of the state is not settled
    -- (legalese/l4-ide#1225)
  , snVerdict  :: !(Maybe BreachVerdict)
    -- ^ 'Nothing' unless the residual is breached; then which of its failures
    -- decide it. The residual's text does not always say it (a declared
    -- @BREACH BY@ prints the same whichever failure came first; a missed
    -- deadline prints its anchor first), so it is part of the key
  }

-- | Which failures of a breach decide it: CSL's verdict, "the earliest breach
-- decides, and a tie blames everyone in it", which the evaluator works out
-- (SEESAW, spec §6.1.2; @decisiveIndices@) for @RAND@, @ROR@ and a barrier.
-- Two positions that name the same failures in the same order can differ in
-- it: carol's act arms alice's duty and dave's arms bob's, and which of the
-- two lapses first depends on which act came first, while the printed breach
-- (each a declared @BREACH BY@) is @BY alice BY bob@ either way.
data BreachVerdict = MkBreachVerdict
  { bvFailures    :: ![BlameEntry]
    -- ^ every failure the breach names, in the evaluator's order
  , bvDecisive    :: ![Int]
    -- ^ the positions in 'bvFailures' of the decisive ones: the ones that fix
    -- the breach's effective instant (the earliest for @RAND@ and a barrier,
    -- the latest for @ROR@, all of them when they took effect together)
  , bvProvisional :: !Bool
    -- ^ the breach comes from a compound with an operand still open, so its
    -- decisive failures may still grow at that instant; the verdict is not
    -- final
  }
  deriving stock (Eq, Show)

data Transition = MkTransition
  { tnFrom  :: !Int
  , tnLabel :: !Text
  , tnTo    :: !Int
  , tnKind  :: !EdgeKind
  }
  deriving stock (Eq, Ord, Show)

data EdgeKind = EdgeAct | EdgeTick | EdgeTerminal
  deriving stock (Eq, Ord, Show)

-- | What an act or a tick edge is, beside its label (which stays the edge's
-- identity). Read from the machine's own record of the event the edge is (the
-- steps the hypothetical caused, 'ocSteps'), never from the label's text and
-- never from the source state's obligations: a tick lapses what the machine
-- expires at its stamp, which includes a cure that a lapse arms and that then
-- lapses within the same tick. No instant is here but a tick's deadline,
-- which the label also prints: the clock is not part of a state, so an
-- instant of an edge is the one of the position that first took it.
data EdgeInfo
  = ActInfo
      { eiParty  :: !Text
      , eiAct    :: !Text
        -- ^ spelled as the label spells it, so the label is @PARTY party DOES act@
      , eiModals :: ![DeonticModal]
        -- ^ the obligations the act matched, once each: the machine logs a
        -- 'Matched' step for each, and an act before a window opens is not
        -- one. One act can be a @MUST@'s and a @SHANT@'s at once. An edge
        -- reached at several instants says the union
      , eiLapsed :: ![Lapse]
        -- ^ what the act's own event expired, when it came after a deadline
        -- and so revealed the lapse; empty for an act in time
      }
  | TickInfo
      { eiDeadline :: !Rational
        -- ^ the deadline the tick is named for, as its label prints it
      , eiFirst    :: !Bool
        -- ^ the earliest deadline among the ticks the explorer took from the
        -- state, in the visit that took this one
      , eiWhose    :: ![Lapse]
        -- ^ every obligation the machine expired at the tick, earliest
        -- deadline first
      }
  deriving stock (Eq, Show)

-- | One obligation that lapses at an event.
data Lapse = MkLapse
  { lpParty     :: !(Maybe Text)
    -- ^ the party as the machine had it at the expiry, as @l4 lts --json@
    -- writes it: its rendered name, else its ledger key with heap references
    -- elided; 'Nothing' when the machine had not looked at it
  , lpAsWritten :: !(Maybe Text)
    -- ^ only when 'lpParty' is 'Nothing': the party as the contract writes it,
    -- which is not a resolved party
  , lpKnown     :: !Bool
    -- ^ the machine had the party's name: 'False' for a ledger key with
    -- elisions, for a party only as written, and for none
  , lpModal     :: !DeonticModal
  , lpAction    :: !Text
    -- ^ the action pattern as written (a variable an @EVERY@ binds stays a
    -- variable)
  , lpRank      :: !Int
    -- ^ 0 for the earliest deadline among the duties this event lapses, 1 for
    -- the next distinct one, and so on; duties with one deadline share a
    -- rank. Which deadline comes first is in the state's key, an instant is
    -- not, so this is the order of the lapses without an instant
  }
  deriving stock (Eq, Ord, Show)

-- | A lapse, from the norm the machine logged expiring and its rank.
lapseOfKey :: Int -> NormKey -> Lapse
lapseOfKey rank k = MkLapse
  { lpParty = party
  , lpAsWritten = if isNothing party then k.nkBearerSource else Nothing
  , lpKnown = isJust k.nkBearerName
  , lpModal = k.nkModal
  , lpAction = fromMaybe "" k.nkAction
  , lpRank = rank
  }
  where party = partyText k.nkBearerName k.nkBearer

-- | The duties a tick lapses: the norms the machine logged an 'Expired' step
-- for, each once, ranked by the deadline it missed.
lapsesOf :: [DeonticStep] -> [Lapse]
lapsesOf steps = [ lapseOfKey (Map.findWithDefault 0 dl ranks) k | (dl, k) <- sortOn fst expired ]
  where
    expired = foldl' (\ acc x -> if x `elem` acc then acc else acc <> [x]) []
      [ (dl, k) | s <- steps, Expired _ dl <- [s.dsOutcome], Just k <- [s.dsNorm] ]
    ranks = Map.fromList (zip (nubOrd (sort (map fst expired))) [0 :: Int ..])

-- | The same edge tried twice says what both said, once: an act's modals are
-- the union and its lapses are those of the first try that lapsed anything, a
-- tick keeps the first visit's.
mergeInfo :: EdgeInfo -> EdgeInfo -> EdgeInfo
mergeInfo (ActInfo p a ms ls) (ActInfo _ _ ms' ls') = ActInfo p a (sort (nubOrd (ms <> ms'))) (if null ls then ls' else ls)
mergeInfo old _                              = old

-- | The edge a candidate's try is, when it is an act or a tick of the shape
-- the explorer builds ('Nothing' otherwise, and 'graphJson' then says nothing
-- of the edge). @firstDeadline@ is the earliest deadline the visit offered a
-- tick for.
edgeInfoOf :: Maybe Rational -> Candidate -> Hypothetical -> [DeonticStep] -> Maybe EdgeInfo
edgeInfoOf firstDeadline cand = \ hyp steps -> case hyp of
  Act p a _ | ActBy _ <- cand.cdKind ->
    Just (ActInfo (prettyLayout p) (prettyLayout a)
      (sort (nubOrd [ k.nkModal | s <- steps, Matched _ <- [s.dsOutcome], Just k <- [s.dsNorm] ]))
      (lapsesOf steps))
  Tick _ | TickPast d _ <- cand.cdKind -> Just (TickInfo d (Just d == firstDeadline) (lapsesOf steps))
  _ -> Nothing

-- | The parties a breached position's breach names; 'Nothing' for a position
-- that is not breached.
blamedBy :: Position -> Maybe [Text]
blamedBy pos = case pos.posResidual of
  Just (ValBreached r) -> Just [ p | e <- (blameOf r).blNamed, Just p <- [e.beParty] ]
  _                    -> Nothing

-- | Which failures of a breached position decide its breach; 'Nothing' for a
-- position that is not breached.
breachVerdictOf :: Position -> Maybe BreachVerdict
breachVerdictOf pos = case pos.posResidual of
  Just (ValBreached r) ->
    let b = blameOf r
    in Just MkBreachVerdict {bvFailures = b.blNamed, bvDecisive = b.blDecisive, bvProvisional = b.blProvisional}
  _ -> Nothing

-- | The verdict as the key holds it: the positions that decide, and whether
-- the verdict can still grow. Compared and never shown.
verdictKeyText :: BreachVerdict -> Text
verdictKeyText v =
  "breach decided by " <> Text.intercalate "," (map textShow v.bvDecisive) <> (if v.bvProvisional then " (provisional)" else "")

-- | What a breached state says about who decides it, beyond the parties it
-- names, as the text output and the dot picture write it: the deciders, when
-- they are not all of the failures (a failure that names nobody is written
-- @(nobody named)@, as the evaluator writes it), and that the verdict may
-- still grow. Nothing for the plainest breach, where every failure decides and
-- nothing is open.
verdictNotes :: BreachVerdict -> [Text]
verdictNotes v =
  [ "decided by " <> Text.intercalate ", " deciders | not everyone ]
    <> [ "may still grow" | v.bvProvisional ]
  where
    everyone = length v.bvDecisive == length v.bvFailures
    deciders = [ maybe "(nobody named)" oneLine e.beParty | (i, e) <- zip [0 :: Int ..] v.bvFailures, i `elem` v.bvDecisive ]

-- | The failures the log records that the residual does not show and that can
-- still matter, one line each, in no order, with their multiplicity
-- (legalese/l4-ide#1217).
-- When one side of an @ROR@ is lost the evaluator drops it from the value, with
-- the failures that lost it, and keeps them outside, to name them if the
-- @ROR@'s own breach turns out to be decided at the same instant: after dave's
-- act and carol's, in @(carol RAND dave) ROR erin@, what is left is erin's duty
-- either way, and who lost the other side is in the log and nowhere else.
-- Only a failure at the clock can matter. An @ROR@ is breached at the latest of
-- its sides' deciding instants, and a side's deciding instant is its earliest
-- failure; every failure still to come is at or after the clock, so a side
-- lost before it is passed by the open side and never named, and one at the
-- clock can tie. A failure whose instant is not known is kept.
-- Each line says the whole failure (who, what and why), because the breach that
-- names it later prints those: two failures of one party for different reasons
-- are not one.
-- A breached residual prints every failure it names, and a fulfilled one has
-- nothing left to decide, so neither has any.
lostFailures :: [PathAct] -> Position -> [Text]
lostFailures acts = sort . map (.lfLine) . lostFailureEntries acts

-- | An act that the path's events carry, as the explorer wrote it: the instant, the party and the act.
type PathAct = (Rational, Text, Text)

-- | The acts of a path's events (the start's history included) that have a literal instant.
pathActs :: [Expr Resolved] -> [PathAct]
pathActs evs = [ (t, prettyLayout p, prettyLayout a) | e@(Event _ (MkEvent _ p a _ _)) <- evs, Just t <- [literalStamp e] ]

-- | One failure of a lost side at the clock, as 'lostFailureEntries' reads it.
data LostFailure = MkLostFailure
  { lfLine :: !Text
    -- ^ the line the state is keyed by
  , lfUnread :: !Bool
    -- ^ a declared breach whose @BECAUSE@ was given and not read by the log
  , lfActLeftOut :: !Bool
    -- ^ the act that violated a prohibition or an obligation, which the breach prints, has a
    -- field and prints with a heap address, or was never read by the machine, and the path has no
    -- act at that instant to write it from, so the line does not say which act it was
    -- (legalese/l4-ide#1436, #1528)
  }

-- | 'lostFailures' with the line unsorted, and whether the failure is a declared
-- breach whose @BECAUSE@ was given and not read by the log: its reason is not in
-- the line, so two histories that differ only in it are one state
-- (legalese/l4-ide#1225, case 3).
--
-- Each line says where the failure was written, with its module: the @BREACH@
-- of a declared one ('bsSite'), the action of a missed one ('nkSite'). Two
-- failures that print alike but were written in two places are two lines, as the
-- breach printed after them is a different one (legalese/l4-ide#1377). A failure
-- of a prohibition or an obligation says as well which act revealed it, which
-- that breach prints: the same action written once and handed two acts is two
-- failures too.
lostFailureEntries :: [PathAct] -> Position -> [LostFailure]
lostFailureEntries acts pos = case pos.posResidual of
  Just (ValBreached _) -> []
  Just ValFulfilled    -> []
  _ -> [ MkLostFailure line unread leftOut | (line, unread, leftOut, mInstant) <- go Nothing Nothing pos.posSteps, maybe True (== pos.posClock) mInstant ]
  where
    -- the instant of a declared breach is the stamp of the event that reached
    -- it, which is the last step before it that has one. A declared breach is
    -- reached by the continuation of the obligation whose step routed to it, which
    -- is the last step before it that routed to a @HENCE@ or a @LEST@
    go _ _ [] = []
    go lastClock route (st : rest) =
      let clock' = maybe lastClock Just st.dsClock
          route' = case (st.dsOutcome, st.dsNorm) of
            -- a barrier member's step reports to the join, which is not where a breach is
            -- declared; a breach consumes the step that led to it
            (Matched b, Just k)   | b /= ToBreach, not (ofBarrier k) -> Just st
            (Expired b _, Just k) | b /= ToBreach, not (ofBarrier k) -> Just st
            (Breached _, _)       -> Nothing
            _ -> route
          here = case (st.dsOutcome, st.dsNorm) of
            (Breached summary, _)        -> [ (summaryLine summary.bsSite f <> viaText, unreadReason f, viaLeftOut, lastClock) | f <- summary.bsFailures, let (viaText, viaLeftOut) = via route ]
            (Matched ToBreach, Just k)   -> [ ("missed by " <> bearer k <> place k <> said, False, leftOut, st.dsClock) | let (said, leftOut) = revealed st ]
            (Expired ToBreach d, Just k) -> [ ("missed by " <> bearer k <> place k <> said, False, leftOut, maybe (Just d) Just st.dsEffective) | let (said, leftOut) = revealed st ]
            _ -> []
      in here <> go clock' route' rest
    summaryLine written = \ case
      MissedSummary mParty action _ -> "missed " <> action <> " by " <> fromMaybe "an unforced party" mParty
      DeclaredSummary NobodyNamed reason unread -> "declared, naming nobody" <> because reason unread <> writtenAt written
      DeclaredSummary (PartyNamed mParty) reason unread -> "declared by " <> textShow (fromMaybe "an unforced party" mParty) <> because reason unread <> writtenAt written
    unreadReason = \ case
      DeclaredSummary _ _ unread -> unread
      MissedSummary{}            -> False
    -- the parts are quoted, so that a party named `carol because went` is not the party
    -- carol with the reason "went"; a reason that was given and not read is not no reason
    because reason unread = maybe "" ((" because " <>) . textShow) reason <> (if unread then " (reason not read)" else "")
    bearer k = fromMaybe (fromMaybe "an unforced party" k.nkBearer) k.nkBearerName
    -- which obligation: its place, with the module. One rule used on two sides of an @ROR@ is
    -- told apart by the act that reached it, not by the count of entries into its place, which
    -- a recurring contract makes grow without end
    place k = writtenAt k.nkSite <> sides k
    -- which side of each compound it was armed inside, by where that operand is written: two
    -- calls of one rule on the two sides of an @ROR@ are one site and one bearer, and one act can
    -- reveal the failure on either, so the line cannot tell them apart without it. By the source
    -- and not the index, which a side that is lost changes for the others
    sides k = mconcat [ " within the operand" <> writtenAt (Just r) | Just r <- k.nkSides ]
    ofBarrier k = maybe False (isBarrier . (.moJoin)) k.nkMember
    via = maybe ("", False) \ r -> case r.dsNorm of
      -- the declared breach that follows prints a party and a reason and not the act that led to it,
      -- so an act left out of this line cannot make the breach read wrong: it is not noted (the side
      -- is in the line, by 'place'). The act is the machine's text where the machine has one, as
      -- it was before legalese/l4-ide#1528, and not the one the path gave: that would make two
      -- states of two histories that no run tells apart, because nothing prints it
      Just k  -> (" after " <> bearer k <> place k <> fst (revealedBy False r), False)
      Nothing -> ("", False)
    -- the module as well as the line and column: one in another file is another place
    writtenAt = maybe "" (\ r -> " at " <> textShow r.moduleUri <> " " <> textShow r.start.line <> ":" <> textShow r.start.column)
    -- the act that showed the failure, as the breach prints it. An act whose values the machine had
    -- forced is written by them ('ekActionNF'). One it had not forced, because a bare variable
    -- matched it and never read it, or because a field is still a thunk and prints with a heap
    -- address (new in each replay, and no help across two positions), is written as the explorer
    -- wrote it into the path (legalese/l4-ide#1528). Where the path has no act at that instant to go
    -- by, which no input tried here reaches (a history's instants are made numbers first, and a
    -- tick has no address), and the machine's text holds a heap address, the act is left out, the
    -- failure is noted ('lfActLeftOut') and two failures that only that act tells apart are one line;
    -- where the machine never read the act its text is @an unforced act@, which holds no address,
    -- and the failure is noted the same way, with the text kept in the line. 'revealedBy' @False@ is the machine's text alone, for a line that
    -- does not print the act
    revealed = revealedBy True
    revealedBy usePath st = case st.dsEvent of
      Nothing -> ("", False)
      Just e ->
        let mParty = maybe e.ekParty Just e.ekPartyName
            party = fromMaybe "an unforced party" mParty
            said p act = " revealed by " <> p <> " " <> act
            -- the machine's own text: the act written by its values when the machine had them ('ekActionNF'),
            -- else what it printed, which holds a heap address where a field was still a thunk
            machine = said party (fromMaybe "an unforced act" (maybe e.ekAction Just e.ekActionNF))
            -- Otherwise the act as the explorer wrote it into the path: the machine never reads an act
            -- that a bare variable matches, and prints one whose fields are still thunks with a heap
            -- address, so neither can say which act it was (legalese/l4-ide#1528). The explorer can,
            -- where the path gave that party (or, when no party's text agrees, anyone) exactly one act at
            -- that instant. Where it gave several, nothing says which of them showed the failure (the
            -- log does not carry the place of an event among those at one instant), so the line holds
            -- all the acts of that instant in the order they came: two histories with the same acts in
            -- the same order show the same failure by the same act, and others are two states
            atInstant = [ (p, a) | (t, p, a) <- acts, t == e.ekStamp ]
            sameParty = nubOrd [ pa | pa@(p, _) <- atInstant, Just p == mParty ]
            written = case sameParty of
              [] -> nubOrd atInstant
              _  -> sameParty
            among = " revealed by " <> party <> " among " <> Text.intercalate "; " [ p <> " " <> a | (p, a) <- atInstant ]
        in case (e.ekActionNF, if usePath then written else []) of
          (Nothing, [(p, a)]) -> (said p a, False)
          (Nothing, _ : _ : _) -> (among, False)
          _ | holdsAddress machine -> ("", True)
            | usePath, Nothing <- e.ekActionNF, Nothing <- e.ekAction -> (machine, True)
            | otherwise -> (machine, False)

-- | One cell of one ledger, as the state keeps it.
data LedgerCell = MkLedgerCell
  { lcLedger :: !Text
    -- ^ @OFFICIAL@, or the party whose own ledger it is
  , lcCell   :: !Text
  , lcKeep   :: !Keep
  , lcValues :: ![Text]
  }
  deriving stock (Eq, Ord, Show)

data Keep = KeptAll | KeptLatest
  deriving stock (Eq, Ord, Show)

-- | §4.4's coverage line, as data.
data Coverage = MkCoverage
  { cvStates       :: !Int
  , cvTransitions  :: !Int
  , cvStops        :: ![Stop]
    -- ^ empty: the frontier was exhausted
  , cvRefused      :: ![Refusal]
  , cvUntried      :: ![UntriedNote]
  , cvPassedOver   :: !Int
    -- ^ (state, act) pairs the contract passed over at every instant tried
  , cvDropped      :: ![(Text, Text)]
    -- ^ write-only cells, dropped from the state: (ledger, cell)
  , cvTime         :: !Text
  , cvBeyondClock  :: !Int
    -- ^ ticks not taken because they fall past the clock bound
  , cvMergedByName :: ![Text]
    -- ^ what a state's key could not write in full, compared by name only
    -- ('depthLimit'): the graph is incomplete
  , cvUnspellable  :: !Int
    -- ^ ledger values with no literal form, compared by their printed form
  , cvAnswersByForm :: ![Text]
    -- ^ the rules of 'rsLedgerCafs' whose answer has no literal form,
    -- compared by its printed form
  , cvInstants     :: !InstantStats
    -- ^ how many acts were tried at how many instants, and why those
  , cvFrom         :: !(Maybe FromNote)
    -- ^ with a history ('stHistory'): where it left the clock, which of its
    -- events the contract passed over, and the deadlines at that clock,
    -- which have not yet passed
  }

-- | What replaying a start's history showed, for the coverage line.
data FromNote = MkFromNote
  { fnClock  :: !Rational
    -- ^ the clock after the history: the graph is "as at" this instant
  , fnPassed :: ![PassedEvent]
    -- ^ history events that no obligation took
  , fnDue    :: ![(Rational, Text)]
    -- ^ deadlines in force at or before the clock: not yet passed, because a
    -- deadline passes only at an instant strictly after it, and the history
    -- stops at the clock. A MUST's has not lapsed; a SHANT's or a MAY's has not
    -- ended. Each with the obligation, as the residual prints it
  }

-- | A history event that no obligation took: it changed nothing but the
-- clock. A party's act passed over by every obligation, or one that came
-- before its window opened (a nullity), or one whose only effect was to
-- move the clock past a deadline. A @WAITUNTIL@ is never one: moving the
-- clock is all it is for.
data PassedEvent = MkPassedEvent
  { peIndex :: !Int
    -- ^ its place in the history, from 1
  , peEvent :: !Text
  , peWhy   :: !Text
  , peKind  :: !PassedKind
  , peLooks :: ![Text]
    -- ^ what each obligation that looked at the event made of it, where the
    -- evaluator says: it was for another party, wanted another action, or had
    -- a guard that was false, each with how many. Empty when none looked
  }

-- | Why a history event was passed over, as a kind, for a reader that says
-- more of some than of others (legalese/l4-ide#1232: @l4 run@ notes only
-- 'PassedPlain').
data PassedKind
  = PassedPlain
    -- ^ no obligation took it, and it did not end one: the case worth a note
  | PassedLate
    -- ^ its only effect was to move the clock past a deadline: how a breach is
    -- tested
  | PassedEarly
    -- ^ it came before its window opened (a nullity; @l4 run@ says so by its
    -- own note)
  | PassedEnded
    -- ^ the contract had ended before it
  deriving stock (Eq, Show)

data Stop
  = StopDepth !Int !Int
    -- ^ the depth bound, and how many states at it were not expanded
  | StopStates !Int !Int
    -- ^ the state bound, and how many new states were not added
  deriving stock (Eq, Show)

-- | A variable whose set of acts was not explored, or not all of it.
data Refusal = MkRefusal
  { rfVariable    :: !Text
  , rfType        :: !Text
  , rfWhole       :: !Bool
    -- ^ the variable is the whole action, not an operand of it
  , rfObligation  :: !Text
  , rfConstructor :: !(Maybe Text)
    -- ^ the constructor refused, when the refusal is of one constructor
  , rfReason      :: !Text
  , rfStates      :: !Int
    -- ^ in how many states
  }
  deriving stock (Eq, Show)

data UntriedNote = MkUntriedNote
  { unWhat   :: !Text
  , unWhy    :: !Text
  , unStates :: !Int
  , unAt     :: !(Maybe [Int])
    -- ^ the states it is about; 'Nothing' where it cannot be placed in one
    -- (the offsets were too many to list), which leaves every state open
  }
  deriving stock (Eq, Show)

-- | The states whose moves are not all drawn, each with why, and the reasons
-- that leave every state open. A claim about what a party can bring about may
-- rely on a state only if it is not here, since a move that was not drawn can
-- be the others' (and spoil the claim) or the party's (and make one).
openStates :: Graph -> (Map Int [Text], [Text])
openStates g =
  ( Map.fromListWith (flip (<>)) $
      [ (i, [why]) | (i, why) <- Map.toList g.gOpenAt ]
      <> [ (i, [u.unWhat]) | u <- g.gCoverage.cvUntried, Just is <- [u.unAt], i <- is ]
  , [ u.unWhat | u <- g.gCoverage.cvUntried, isNothing u.unAt ] )

-- | Nothing refused, nothing untried, the frontier exhausted. What a CI job
-- may read as a complete exploration; anything else exits non-zero.
coverageComplete :: Coverage -> Bool
coverageComplete cv = null cv.cvRefused && null cv.cvUntried && null cv.cvStops

----------------------------------------------------------------------------
-- Finite types
----------------------------------------------------------------------------

-- | The acts a finite type names, and the constructors it could not list.
data Domain = MkDomain
  { dmValues  :: ![Expr Resolved]
  , dmRefused :: ![Refused]
  }

instance Semigroup Domain where
  MkDomain a b <> MkDomain c d = MkDomain (a <> c) (b <> d)

instance Monoid Domain where
  mempty = MkDomain [] []

-- | A constructor whose acts were not listed, and why: the field that
-- offends, its type, and, when the constructor sits inside a field of
-- another one, where.
data Refused = MkRefused
  { rdConstructor :: !Text
    -- ^ the constructor refused: the innermost one with the offending field
  , rdField       :: !Text
  , rdFieldType   :: !Text
  , rdWhy         :: !Text
  , rdWithin      :: ![(Text, Text)]
    -- ^ the constructors and fields it sits in, outermost first: a
    -- refused @custom@ inside the @size@ of an @Order@ is @[(Order, size)]@,
    -- and the @Order@s whose size is not @custom@ are still listed
  }
  deriving stock (Eq, Show)

-- | Every value of a type, when the type is finite by §4.2's rule:
-- @BOOLEAN@, or a declared type each of whose constructors has only fields
-- that are finite by the same rule. A constructor with a @NUMBER@,
-- @STRING@ or @LIST@ field (or one of a type this cannot read) is refused,
-- by name, and its siblings are still listed. 'Left' when the type itself
-- has no finite set of values to list at all.
--
-- The values are built as the what-if builds a witness: a constructor
-- applied to its fields' values, in the order the type checker allocated
-- the constructors, which within a @DECLARE@ is the order they are written.
-- A type with parameters (@MAYBE OF Status@) is not enumerated; it is
-- refused, which over-refuses a finite set and never under-refuses one.
enumerateType :: EntityInfo -> Type' Resolved -> Either Text Domain
enumerateType info = go Set.empty
  where
    go seen = \ case
      TyApp _ r []
        | u == getUnique TypeCheck.booleanRef ->
            Right (MkDomain [App emptyAnno TypeCheck.trueRef [], App emptyAnno TypeCheck.falseRef []] [])
        | u == TypeCheck.numberUnique -> Left "a NUMBER has no finite set of values"
        | u == TypeCheck.stringUnique -> Left "a STRING has no finite set of values"
        | Set.member u seen -> Left (quoted r <> " is recursive, so its values are not a finite set")
        | otherwise -> case constructorsOf info u of
            [] -> Left (quoted r <> " declares no constructors this explorer can list")
            cs -> Right (foldMap (constructorDomain (Set.insert u seen)) cs)
        where u = getUnique r
      TyApp _ r (_ : _)
        | getUnique r == TypeCheck.listUnique -> Left "a LIST has no finite set of values"
        | otherwise -> Left (quoted r <> " takes type arguments, which this explorer does not enumerate")
      _ -> Left "it is not a type whose values can be listed"

    constructorDomain seen (con, fields) = case fields of
      [] -> MkDomain [App emptyAnno con []] []
      _  ->
        let perField = [ (fname, fty, go seen fty) | (fname, fty) <- fields ]
        in case [ (fname, fty, why) | (fname, fty, Left why) <- perField ] of
          ((fname, fty, why) : _) ->
            MkDomain [] [MkRefused {rdConstructor = nameText con, rdField = fname, rdFieldType = prettyLayout fty, rdWhy = why, rdWithin = []}]
          [] ->
            let doms = [ (fname, d) | (fname, _, Right d) <- perField ]
                nested =
                  [ r {rdWithin = (nameText con, fname) : r.rdWithin}
                  | (fname, d) <- doms, r <- d.dmRefused ]
            in MkDomain [ App emptyAnno con args | args <- traverse ((.dmValues) . snd) doms ] nested

    quoted r = "`" <> nameText r <> "`"

-- | The constructors of a declared type, with their fields, from the type
-- checker's own record of them.
constructorsOf :: EntityInfo -> Unique -> [(Resolved, [(Text, Type' Resolved)])]
constructorsOf info ty =
  [ (Def u n, fieldsOf cty)
  | (u, (n, TypeCheck.KnownTerm cty Constructor)) <- Map.toList info
  , resultHead cty == Just ty
  ]
  where
    resultHead = \ case
      Fun _ _ res  -> resultHead res
      TyApp _ r [] -> Just (getUnique r)
      _            -> Nothing
    fieldsOf = \ case
      Fun _ args _ ->
        [ (maybe ("field " <> Text.pack (show i)) nameText mn, t)
        | (i, MkOptionallyNamedType _ mn t) <- zip [1 :: Int ..] args ]
      _ -> []

-- | The type of the actions of the contract a start names: the second
-- argument of its @DEONTIC@. Every obligation in a contract has that action
-- type, which is how a variable that is the WHOLE action, and so has no
-- type recorded of its own (WhatIf's 'binderTypes'), gets one.
contractActionType :: EntityInfo -> Expr Resolved -> Either Text (Type' Resolved)
contractActionType info e = case headName e of
  Just r | Just (_, TypeCheck.KnownTerm ty _) <- Map.lookup (getUnique r) info -> deonticAction (resultOf ty)
  _ -> case view annInfo (getAnno e) of
    Just (TypeInfo ty _) -> deonticAction ty
    _ -> Left "the contract's type is not recorded, so its action type cannot be read"
  where
    headName = \ case
      Var _ r   -> Just r
      App _ r _ -> Just r
      _         -> Nothing
    resultOf = \ case
      Forall _ _ t -> resultOf t
      Fun _ _ t    -> t
      t            -> t
    deonticAction = \ case
      TyApp _ c [_, a] | getUnique c == TypeCheck.contractUnique -> Right a
      t -> Left ("the contract's type is " <> prettyLayout t <> ", not a DEONTIC")

nameText :: Resolved -> Text
nameText = unqualifiedNameToText . getOriginal

----------------------------------------------------------------------------
-- The state
----------------------------------------------------------------------------

data StateKey = MkStateKey
  { skResidual :: !Text
    -- ^ the residual as printed, which is what a graph shows
  , skMeaning  :: ![Text]
    -- ^ what the names in it stand for, and in the ledger values and kept
    -- answers with no literal form ('meanings'); compared and never shown
  , skLedger   :: ![LedgerCell]
  , skCafs     :: ![(Text, Text)]
  , skClock    :: !ClockKey
  }
  deriving stock (Eq, Ord, Show)

data ClockKey
  = ClockDropped ![Bool] ![Maybe Int] ![Maybe Int]
    -- ^ for each live deadline whose instant is known: has the clock passed it;
    -- and the rank of each live deadline and each window opening among one
    -- another ('ranksOf'), ties equal. The clock itself is not kept, and a
    -- clock AT a deadline is the same state as one before it (the contract
    -- does not say them apart, and a deadline that is not in the residual's
    -- text, being anchored (@WITHIN 3 OF THE DEADLINE@), prints the same at
    -- every clock). But which of two deadlines comes first is part of where
    -- the position stands, and the printed residual does not say it for an
    -- anchored one: two positions that differ only in that were one state
    -- (smucclaw/l4-ide, the explorer's X1)
  | ClockKept !Rational ![Maybe Rational] ![Maybe Rational] ![Maybe Rational]
    -- ^ the clock; the instant of each live deadline and of each window opening
    -- where it is known; and, where the modules write @THE ARMING@, the instant
    -- each live obligation was armed at whose continuation can count from it
    -- ('armedAt'; the others have none). By grid the clock is the state's own,
    -- but two histories that reach the same clock can leave a duty with other
    -- deadlines: a deadline written @WITHIN 5 OF THE ARMING@ counts from the
    -- instant the duty it continues was entered, which the printed residual does
    -- not say. It is in the deadline of a duty that is live, and in the
    -- arming of the duty whose continuation holds it, while that duty waits
    -- (legalese/l4-ide#1489). An instant that a guard reads is in neither, and is said
    -- with what the names stand for ('skMeaning', "L4.Lts.Explore.Meaning")
  deriving stock (Eq, Ord, Show)

-- | What the state key leaves out, for the coverage.
data KeyNotes = MkKeyNotes
  { knMergedByName  :: ![Text]
    -- ^ what the key could not write in full, and so compared by name only
    -- ('depthLimit')
  , knDropped       :: ![(Text, Text)]
  , knUnspellable   :: !Int
  , knAnswersByForm :: ![Text]
    -- ^ the rules of 'rsLedgerCafs' whose answer has no literal form (a
    -- function, say), compared by its printed form
  , knHeld          :: ![Maybe Rational]
    -- ^ the instants of the live deadlines, then of the openings, obligation by
    -- obligation in the residual's order, so that two positions with one key
    -- line up. By regions the key keeps their order and which have passed, not the instants;
    -- by grid it keeps the instants ('ClockKept')
  , knPassed        :: !Bool
    -- ^ the clock has passed a live deadline
  , knDated         :: ![Rational]
    -- ^ the instants of the live deadlines and openings the source writes
    -- against something ('rsDatedDue', 'rsDatedOpen'): the ones that may be
    -- fixed in absolute time, however the obligation came into force
  }

-- | Everything one exploration shares.
data Explorer = MkExplorer
  { exOptions    :: !ExploreOptions
  , exSites      :: !ReadSites
  , exAlikeBreaches :: Bool
    -- ^ 'alikeBreachesOf' the contract explored
  , exRig        :: !Rig
    -- ^ the module with every directive taken out; each position puts its
    -- own @#TRACE@ back ('rigFor')
  , exStart      :: !Start
  , exActionType :: !(Either Text (Type' Resolved))
  , exClosed     :: !Closed
    -- ^ how a deadline written as a name or an expression is worked out
    -- ('exploreClosed'): WhatIf's reader, cached for the exploration
  , exHint       :: !(Map Text (Set Rational, Set Rational))
    -- ^ per act (as its edge is labelled), what the acts that can FOLLOW it
    -- were found to do in an earlier pass over the same contract: the sums of
    -- the offsets by which they start deadlines along the paths of acts that
    -- follow it ('pathPools'), and the instants fixed in absolute time that
    -- their positions held. With 'eoChains', ties are searched over all of
    -- them ('regionInstants'); without, they are only counted
    -- ('chainsLeftOut')
  , exLapses     :: !(Map Text (Set Rational))
    -- ^ per act (as its edge is labelled), the instants that an earlier pass found would tie
    -- with a deadline that lapses arm, and did not try ('lapseTies'): tried with and
    -- without 'eoChains'
  , exRecords    :: !(IORef [ActRecord])
    -- ^ every act whose instants were chosen, newest first
  , exHeld       :: !(IORef (Map Int [Maybe Rational]))
    -- ^ per state, 'knHeld' of the earliest visit queued ('acBest')
  , exLate       :: !(IORef (Map Int Rational))
    -- ^ the states reached again at a later clock, and dropped, where the two
    -- visits may differ ('lateClockNotes'), each with the clock explored
  , exDated      :: !(IORef (Map Int (Set Rational)))
    -- ^ per state, 'knDated' of every visit
  , exArmed      :: !(IORef (Set Rational))
    -- ^ the instants a lapse of a dated deadline armed: fixed too, though the
    -- source writes them as a bare @WITHIN@
  }

-- | One act in one state, as its instants were chosen, and what its probes
-- showed about time.
data ActRecord = MkActRecord
  { arState   :: !Int
  , arLabel   :: !Text
  , arClock   :: !Rational
  , arLimit   :: !(Maybe Rational)
  , arTried   :: !(Set Rational)
  , arFixed   :: ![Rational]
    -- ^ the instants the position held when the act was tried
  , arOffsets :: ![Rational]
    -- ^ the offsets by which the act started deadlines
  , arLearnedFixed :: ![Rational]
    -- ^ the instants fixed in absolute time that its successors held
  , arArms    :: ![(Rational, Rational)]
    -- ^ of a tick: the deadline that lapsed, with each deadline its lapse armed
    -- ('lapseTies')
  , arOpen    :: !Rational
    -- ^ the first instant at which the act can count: the clock, or its window's opening
  }

-- | The rig and trace that replay this path: the start's history, then the
-- path's own events.
rigFor :: Explorer -> [Expr Resolved] -> (Rig, Trace)
rigFor ex path = rigForEvents ex (ex.exStart.stHistory <> path)

-- | 'rigFor' for every event from the start, the history's included.
rigForEvents :: Explorer -> [Expr Resolved] -> (Rig, Trace)
rigForEvents ex events =
  let directive = Contract emptyAnno ex.exStart.stContract (startExpr ex.exStart) events
      MkModule a uri (MkSection sa sn saka sg decls) = ex.exRig.rigModule
      m' = MkModule a uri (MkSection sa sn saka sg (decls <> [Directive emptyAnno directive]))
  in ( ex.exRig {rigModule = m'}
     , MkTrace {trDirective = directive, trContract = ex.exStart.stContract, trStart = startExpr ex.exStart, trEvents = events} )

stateKey :: Explorer -> [Expr Resolved] -> Position -> IO (StateKey, KeyNotes)
stateKey ex events pos = do
  (residual, parts) <- case pos.posResidual of
    Just v  -> canonResidual pos.posReplayScope v
    Nothing -> pure (standingText pos.posResult, [])
  (cells, dropped, unspellable, ledgerParts) <- projectLedger ex.exSites pos.posResult.ledger
  -- the heap this directive forced, as the obligations in force closed over it
  let heaps = [ raw.roEnv | raw <- maybe [] liveObligations pos.posResidual ]
  -- an obligation of an imported rule that reads no ledger closes over the
  -- imports' heap as the directive copied it ('L4.EvaluateLazy.freshImportsHeap'),
  -- which is where the replay forced its ledger readers: a forced answer is
  -- read first
  cafs <- for (Map.toList ex.exSites.rsLedgerCafs) \ (u, name) -> (name,) <$> do
    thunks <- traverse (readIORef . (.pointer)) (mapMaybe (Map.lookup u) heaps)
    let forced = \ case
          WHNF v           -> Just v
          WHNFWhen _ v _ _ -> Just v
          Unevaluated{}    -> Nothing
    case (mapMaybe forced thunks, thunks) of
      (v : _, _)  -> answerText v
      ([], _ : _) -> pure ("not yet asked", True, [])
      ([], [])    -> pure ("no obligation in force reads it", True, [])
  deadlines <- liveDeadlines ex pos
  openings <- for (obligationsOf pos) (openingOf ex.exClosed pos)
  armings <- case ex.exOptions.eoTime of
    Grid _ | ex.exSites.rsMentionsArming -> for (obligationsOf pos) (armedAt ex pos)
    _ -> pure []
  let (dueRanks, openRanks) = ranksOf [ d | (_, d) <- deadlines ] openings
      clock = case ex.exOptions.eoTime of
        Regions -> ClockDropped [ pos.posClock > d | (_, Just (Right d)) <- deadlines ] dueRanks openRanks
        Grid _  -> ClockKept pos.posClock (map instantOf [ d | (_, d) <- deadlines ]) (map instantOf openings) armings
      instantOf = \ case
        Just (Right t) -> Just t
        _ -> Nothing
      -- a breached position holds on to what it still waits on: two that blame
      -- the same party are not one state when one has a sibling pending
      waiting = waitingLines True pos [ d | (_, d) <- deadlines ] openings
  -- a breached position still holds what it waits on, and what those obligations
  -- go on to do
  pendingParts <- fmap concat $ for pos.posPending \ p -> case p.pdRaw of
    raw -> do
      (_, parts') <- reifyResidual pos.posReplayScope
        (ValObligation raw.roEnv raw.roParty raw.roAction raw.roOpens raw.roDue raw.roHence raw.roLest)
      -- the waiting line prints who, the action's pattern and when, and nothing
      -- of what the obligation goes on to do, nor of the guard its action is
      -- provided on (legalese/l4-ide#1168). They are printed as written: what
      -- the names in them stand for is in 'parts'', and a local the replay
      -- worked out in one position and not in the other would otherwise make
      -- two states of two positions that mean the same
      let continuation =
            [ RootText (prettyLayout raw.roAction <> " HENCE " <> prettyLayout raw.roHence <> maybe "" (\ l -> " LEST " <> prettyLayout l) raw.roLest) ]
      pure (parts' <> continuation)
  let verdictParts = [ RootText (verdictKeyText v) | Just v <- [breachVerdictOf pos] ]
                     <> [ RootText ("failure outside the residual, at the clock: " <> l) | l <- lostFailures (pathActs events) pos ]
  let onGrid = case ex.exOptions.eoTime of
        Grid _  -> True
        Regions -> False
  (held, cut) <- keyMeanings onGrid ex pos (parts <> verdictParts <> pendingParts <> ledgerParts <> concat [ ps | (_, (_, _, ps)) <- cafs ])
  groups <- groupLines ex pos
  actors <- if ex.exSites.rsOwnLedger then actorLines pos else pure ""
  let addressed = any holdsAddress ([residual, waitingText waiting, groups, actors] <> held)
  pure ( MkStateKey { skResidual = residual <> waitingText waiting <> groups <> actors, skMeaning = held <> sideLines ex.exSites True pos [ d | (_, d) <- deadlines ] openings <> unwrittenParties (pathActs events) pos, skLedger = cells
                    , skCafs = [ (name, t) | (name, (t, _, _)) <- cafs ], skClock = clock }
       , MkKeyNotes
           { knHeld = [ either (const Nothing) Just =<< x | x <- map snd deadlines <> openings ]
           , knPassed = or [ pos.posClock > d | (_, Just (Right d)) <- deadlines ]
           , knDated =
               -- a deadline counts from its window's opening, so a fixed
               -- opening fixes it too, although its own text is a bare WITHIN
               -- (@AFTER 20 OF 0 WITHIN 10@ is due on day 30)
               [ d | (raw, Just (Right d)) <- deadlines
                   , dated ex.exSites.rsDatedDue raw || dated ex.exSites.rsDatedOpen raw ]
                 <> [ o | (raw, Just (Right o)) <- zip (obligationsOf pos) openings, dated ex.exSites.rsDatedOpen raw ]
                 -- one that was already past when its duty began is in no position: the duty
                 -- failed as it began, and only the log says so (legalese/l4-ide#1650)
                 <> [ d | st <- pos.posSteps, Expired _ d <- [st.dsOutcome], Just k <- [st.dsNorm], Just site <- [k.nkSite], Set.member site ex.exSites.rsDatedDue ]
           , knMergedByName = cut <> [ addressNote | addressed ]
           , knDropped = dropped
           , knUnspellable = unspellable
           , knAnswersByForm = [ name | (name, (_, False, _)) <- cafs ] } )
  where
    -- A heap address is new in each replay and says nothing across two positions: two
    -- replays that allocate alike give one address to two different values, so a key that
    -- holds one cannot tell the positions apart that differ only there, and the graph
    -- says so (legalese/l4-ide#1375). The texts looked at are those that are written
    -- from the heap: the residual and the waiting, group and acting-party lines, and the
    -- breach and failure lines. The ledger values and the kept answers are also written
    -- by what they hold ('keyMeanings'), which tells them apart whatever their text says
    addressNote = "a party written by its heap address"
    dated sites raw = maybe False (`Set.member` sites) (rangeOf raw.roAction)
    -- A rule whose answer is a contract is keyed by the contract's printed
    -- source form: its own RECALLs run under events, not when it is forced,
    -- and a rule that chose one contract or another by a RECALL prints
    -- whichever it chose. Any other answer is read back as a value.
    answerText v = case v of
      ValObligation{} -> contract
      ValROp{}        -> contract
      ValQuantified{} -> contract
      _               -> do
        (t, literal) <- valueText v
        pure (t, literal, [ RootValue v ])
      where
        contract = pure (prettyLayout v, True, [RootValue v])

-- | What the names in the parts of a position stand for ('meanings'), and
-- what was too deep to write; with the instants they read when asked for ('scInstants').
keyMeanings :: Bool -> Explorer -> Position -> [Root] -> IO ([Text], [Text])
keyMeanings withInstants ex pos = meanings scope
  where
    scope = MkScope
      { scTopLevel = pos.posReplayScope
      , scAmbiguous = ex.exSites.rsAmbiguous
      , scRebound = Map.keysSet ex.exSites.rsReads.mrSectionGivens
      , scInstants = withInstants }

-- | The state key as text, without the acts of a path: two positions with the same text are one state, except that
-- two that lost a side by acts only the path tells apart (an act no rule reads, or one with a field) print alike here
-- and are two states in the graph (legalese/l4-ide#1528). What the oracle of 'LtsExploreSpec' compares through it
-- cannot see that line.
keyText :: Explorer -> Position -> IO Text
keyText ex pos = textShow . fst <$> stateKey ex [] pos

-- | A position up to time: what it IS, with the countdowns taken out and
-- the ORDER of its instants kept. It is what a graph built on a sample of
-- instants is held to, against every instant (the key itself holds the
-- remaining @WITHIN@ numbers, which a sample cannot reproduce for an
-- instant it did not try). It is NOT a bisimulation: two positions with the
-- same signature but different gaps between their deadlines have different
-- futures (an act that starts a deadline of 2 puts it on one and not the
-- other), which is why 'instantsFor' chooses instants by the chains of acts
-- that can follow and not only by the order of what is live now. A test that
-- finds every signature at depth @d@ tells nothing about depth @d + 1@.
--
-- Its parts: the standing, or the residual with each live obligation's
-- remaining due and opening taken out; the ledgers as the state keeps them;
-- whether the clock has passed each deadline, and the rank of every known
-- deadline and of every known opening among one another, ties equal.
timeSignature :: Explorer -> Position -> IO Text
timeSignature ex pos = do
  (residual, parts) <- case pos.posResidual of
    Just v  -> canonResidual pos.posReplayScope (withoutTimes v)
    Nothing -> pure (standingText pos.posResult, [])
  (cells, _, _, ledgerParts) <- projectLedger ex.exSites pos.posResult.ledger
  (held, _) <- keyMeanings False ex pos (parts <> ledgerParts)
  deadlines <- liveDeadlines ex pos
  openings <- for (obligationsOf pos) (openingOf ex.exClosed pos)
  let (dueRanks, openRanks) = ranksOf [ d | (_, d) <- deadlines ] openings
  pure (Text.unlines
    [ residual <> waitingText (waitingLines False pos [ d | (_, d) <- deadlines ] openings)
    , textShow (held <> sideLines ex.exSites False pos [ d | (_, d) <- deadlines ] openings)
    , textShow cells
    , "passed " <> textShow [ pos.posClock > d | (_, Just (Right d)) <- deadlines ]
    , "opening ranks " <> textShow openRanks
    , "deadline ranks " <> textShow dueRanks
    ])
  where
    withoutTimes = \ case
      ValObligation env p a _ _ f l -> ValObligation env p a (Left Nothing) (Left Nothing) f l
      ValROp env op l r -> ValROp env op (side l) (side r)
      other -> other
    side = \ case
      Left e  -> Left e
      Right x -> Right (withoutTimes x)

-- | The rank of every known deadline and of every known opening among one
-- another (dense, ties equal); 'Nothing' for one whose instant is not known.
-- The clock is not among them.
ranksOf :: [Maybe (Either Text Rational)] -> [Maybe (Either Text Rational)] -> ([Maybe Int], [Maybe Int])
ranksOf dues opens = (map (>>= rank) dueOf, map (>>= rank) openOf)
  where
    known x = either (const Nothing) Just =<< x
    dueOf = map known dues
    openOf = map known opens
    instants = sort (nubOrd (catMaybes dueOf <> catMaybes openOf))
    rank x = fmap fst (find ((== x) . snd) (zip [0 :: Int ..] instants))

-- | What a BREACHED position still waits on, one line each, in a fixed order:
-- who, what, and (when the key is to keep it) how long is left. The line has to
-- say which obligations are still standing and nothing about the ones that are
-- gone; the explorer does not know what the right side's continuation, armed
-- after the breach, holds, and says that too ('posUnread'), so that a state
-- with one waiting is not taken for a state with none.
waitingLines :: Bool -> Position -> [Maybe (Either Text Rational)] -> [Maybe (Either Text Rational)] -> [Text]
waitingLines withTimes pos dues opens = sort (carried <> unread)
  where
    own = length (maybe [] liveObligations pos.posResidual)
    carried =
      [ dutyLine withTimes pos p.pdRaw due open
      | (p, due, open) <- zip3 pos.posPending (drop own dues <> repeat Nothing) (drop own opens <> repeat Nothing) ]
    unread = [ unreadLine k | k <- pos.posUnread ]

-- | What one duty that still waits says of itself: who, what and, with times, until when.
dutyLine :: Bool -> Position -> RawObligation NF -> Maybe (Either Text Rational) -> Maybe (Either Text Rational) -> Text
dutyLine withTimes pos raw due open = Text.unwords (catMaybes
  [ Just (bearerWord live.lnBearer), Just (modalWord live.lnModal), Just live.lnAction
  , if withTimes then within else Nothing
  , if withTimes then opening else Nothing ])
  where
    live = renderLive pos.posContext raw
    within = case due of
      Just (Right d) -> Just ("WITHIN " <> prettyRatio (d - pos.posClock))
      Just (Left _)  -> Just "WITHIN (not known here)"
      Nothing        -> Nothing
    opening = case open of
      Just (Right o) | o > pos.posClock -> Just ("AFTER " <> prettyRatio (o - pos.posClock))
      _                                 -> Nothing

-- | Which side of each compound every duty that still waits is on: the duties in force,
-- those that wait behind a breach or on a lost side, and those only the log knows of
-- ('posUnread'). The waiting lines say who, what and until when, and not which side or how
-- they are joined (legalese/l4-ide#1457). A side is told by where its operand is written
-- ('nkSides'), and the places of all waiting duties, taken together, say how they are
-- joined: the places they all share, then the duties that are inside no other, then the
-- rest, grouped by the next place and written the same way. One duty's places do not say it
-- alone, as one rule used twice writes two operands in one place.
--
-- A place already written in a shared run is not written again, so that a rule that calls
-- itself inside a compound does not give a new state for every round: the text is bounded
-- by the number of duties that wait. Written when a duty is inside an @ROR@, and, when the
-- position holds duties apart from the residual, when a duty is inside any compound, as
-- the residual's tree no longer says where those are, or when one is a member of an
-- @EVERY@. Compared and never shown.
--
-- A duty's name is its key's, with the member's number in the roll of an @EVERY@, as a
-- breach names the members in that order, and, where 'stepRefs' pairs the key with a duty the position
-- holds, that duty's waiting line too, so that two uses of one rule for two parties are told
-- apart, and, among the duties held apart from the residual, two with two deadlines.
sideLines :: ReadSites -> Bool -> Position -> [Maybe (Either Text Rational)] -> [Maybe (Either Text Rational)] -> [Text]
sideLines sites withTimes pos dues opens
  | any (any (`Set.member` sites.rsRorOperands) . snd) waiting
      || (holdsApart && (not (all (null . snd) waiting) || any (isJust . (.nkMember)) keys)) = [ joined waiting ]
  | otherwise = []
  where
    holdsApart = not (null pos.posPending && null pos.posUnread)
    keys = waitingNorms pos.posSteps <> [ p.pdKey | p <- pos.posPending ] <> pos.posUnread
    -- each waiting duty once, with its places outermost first ('nkSides' has the innermost first)
    waiting =
      [ ( textShow ( unreadLine k {nkBearer = mfilter (not . holdsAddress) k.nkBearer}, (.moIndex) <$> k.nkMember
                   , sort (Map.findWithDefault [] (stepRefOf k) held) )
        , reverse (catMaybes k.nkSides) )
      | k <- nubOrdOn (\ k -> (stepRefOf k, unreadLine k)) keys ]
    duties = obligationsOf pos
    own = length (maybe [] liveObligations pos.posResidual)
    held = Map.fromListWith (<>)
      [ (r, [ if holdsAddress shown then "" else shown ])
      | (ix, raw, ref, due, open) <- zip5 [0 :: Int ..] duties (stepRefs pos (map (renderLive pos.posContext) duties)) (dues <> repeat Nothing) (opens <> repeat Nothing)
      , Just r <- [ ref ]
      -- until when only for a duty that the position holds apart, as the waiting lines say it: the
      -- time left to a duty of the residual is not part of its state when the clock is not
      , let shown = dutyLine (withTimes && ix >= own) pos raw due open ]
    joined :: [(Text, [SrcRange])] -> Text
    joined = \ case
      [] -> ""
      ds@((_, first') : more) ->
        let shared = foldl' (\ pre (_, places) -> map fst (takeWhile (uncurry (==)) (zip pre places))) first' more
            rest = [ (name, drop (length shared) places) | (name, places) <- ds ]
            groups = Map.fromListWith (<>) [ (place, [ d ]) | d@(_, place : _) <- rest ]
        in "(" <> textShow (nubOrd shared, sort [ name | (name, []) <- rest ]) <> foldMap joined (Map.elems groups) <> ")"

-- | For each duty that only the log knows of ('posUnread') and whose party the log can write by
-- its heap address alone, the acts of the path at the instant the duty began, and who did the ones
-- that were taken. An act can choose
-- the party (@EVERY Person t IN LIST (chosen w)@ after @pick w@, where a person is a record), and
-- 'unreadLine' then says @member 1 of 1@ whoever it is, so two positions where a different person
-- still owes something were one state (legalese/l4-ide#1663). As in 'lostFailureEntries', the act
-- is the one the path gave; who did it is as the run named them when the act was taken, because a
-- path can spell one party in two ways. A party that an earlier act chose is still not told apart; the graph
-- says that the duty was not read either way. Compared and never shown.
unwrittenParties :: [PathAct] -> Position -> [Text]
unwrittenParties acts pos = sort
  [ "a party not written, of the duty " <> unreadLine k <> ", which began with " <> textShow ([ a | (t, _, a) <- acts, Just t == began k ], takenAt (began k))
  | k <- pos.posUnread, isNothing k.nkBearerName, isNothing k.nkBearerSource, maybe False holdsAddress k.nkBearer ]
  where
    takenAt t = nubOrd [ who | st <- pos.posSteps, Matched _ <- [st.dsOutcome], Just e <- [st.dsEvent], Just e.ekStamp == t, Just who <- [e.ekPartyName] ]
    began k = listToMaybe [ c | st <- pos.posSteps, Waiting <- [st.dsOutcome], Just n <- [st.dsNorm], (n.nkSite, n.nkActivation) == (k.nkSite, k.nkActivation), Just c <- [st.dsClock] ]

-- | What the members that still wait know of their group and do not print: what
-- @THE DEADLINE@ names so far in what follows the join. Two positions that differ
-- in it go on to different duties. And which of its prohibitions are not over at the
-- group's deadline, by which they are all shown as due ('outlastsGroup').
groupLines :: Explorer -> Position -> IO Text
groupLines ex pos = do
  let live = maybe [] liveObligations pos.posResidual
  outlast <- filterM (outlastsGroup ex.exClosed pos) live
  known <- for live \ raw -> carriedInstant raw.roEnv lifecycleGroupDeadlineUnique
  let running = case outlast of
        [] -> ""
        _  -> "\n  [not over at the group's deadline: " <> Text.intercalate "; " [ bearerWord n.lnBearer <> " " <> modalWord n.lnModal <> " " <> n.lnAction | raw <- outlast, let n = renderLive pos.posContext raw ] <> "]"
  pure $ (<> running) case nubOrd (catMaybes known) of
    [] -> ""
    ds -> "\n  [THE DEADLINE so far, for what follows the join: in " <> Text.intercalate "; in " [ prettyRatio (d - pos.posClock) | d <- ds ] <> "]"

-- | Whose ledger a @RECALL@ or a @RECORD@ that names no owner means in each
-- obligation that waits: that of the party whose act, or whose missed deadline,
-- led to it. The residual does not print it, and two positions that differ in
-- nothing else can go on differently (legalese/l4-ide#1288).
actorLines :: Position -> IO Text
actorLines pos = do
  carried <- for (maybe [] liveObligations pos.posResidual <> [ p.pdRaw | p <- pos.posPending ]) \ raw ->
    carriedParty raw.roEnv lifecycleActorUnique
  -- A party all of whose fields are evaluated or written out is written by them. One with a
  -- part that is neither is printed as it was before, with the heap address of each field:
  -- such a part can be a recorded part that is worked out as of the moment it was recorded
  -- ('L4.EvaluateLazy.Machine.laterPart'), which no text of its expression stands for.
  -- Addresses are new each time round, so a contract that comes round again with such a
  -- party gives a state for every round (legalese/l4-ide#1358)
  let actors = [ case c of
                   Nothing               -> "nobody"
                   Just (WholeParty t)   -> t
                   Just (PartialParty v) -> prettyLayout v
               | c <- carried ]
  pure case actors of
    [] -> ""
    _  -> "\n  [RECALL and RECORD with no owner mean the record of " <> Text.intercalate "; " (if length (nubOrd actors) == 1 then take 1 actors else actors) <> "]"

waitingText :: [Text] -> Text
waitingText [] = ""
waitingText ls = "\n  [still waiting on: " <> Text.intercalate "; " ls <> "]"

bearerWord :: Bearer -> Text
bearerWord = \ case
  KnownParty t    -> t
  UnforcedParty t -> t

firstJust :: [Maybe a] -> Maybe a
firstJust = listToMaybe . catMaybes

-- | A norm the log shows waiting behind a breach that the explorer holds no
-- obligation for: who, what kind, and where in the source it is written
-- (the file's name and the range, not its path).
unreadLine :: NormKey -> Text
unreadLine k = Text.unwords
  [ "(unread)"
  , fromMaybe "(party not yet known)" (firstJust [k.nkBearerName, bearer, fmap (<> " (as written)") k.nkBearerSource])
  , modalWord k.nkModal
  , case k.nkSite of
      Just r  -> "(at " <> prettySrcRange r <> ")"
      Nothing -> "(no location)"
  ]
  where
    -- a party with fields nothing has evaluated prints the heap address of each,
    -- which is new each time round (legalese/l4-ide#1358): it is written as it is
    -- in the source, as a party nothing has evaluated is, where the source is known
    -- a member of an @EVERY@ has no source text of its own and is named by its place in
    -- the roll
    bearer = case k.nkBearer of
      Just t | holdsAddress t -> case (k.nkBearerSource, k.nkMember) of
        (Just _, _)  -> Nothing
        (_, Just m)  -> Just ("member " <> textShow m.moIndex <> " of " <> textShow m.moTotal)
        _            -> Just t
      other -> other

-- | What a result that is not a residual says, for a state key.
standingText :: EvalDirectiveResult -> Text
standingText res = case res.result of
  Reduction o -> prettyReductionOutcome o
  Assertion _ -> "not a #TRACE"

-- | The residual, printed with its locals read back (see the module
-- header), and its expressions with what each closed over, for 'meanings'.
canonResidual :: Set Unique -> Value NF -> IO (Text, [Root])
canonResidual scope v = do
  (v', parts) <- reifyResidual scope v
  pure (prettyLayout v', parts)

reifyResidual :: Set Unique -> Value NF -> IO (Value NF, [Root])
reifyResidual scope = \ case
  ValObligation env p a o t f l -> do
    (p', m1) <- case p of
      Left e  -> first Left <$> expr env e
      Right x -> pure (Right x, [])
    (a', m2) <- inside env a
    (o', m3) <- case o of
      Left mo -> first Left <$> inside env mo
      Right x -> pure (Right x, [])
    (t', m4) <- case t of
      Left mt -> first Left <$> inside env mt
      Right x -> pure (Right x, [])
    (f', m5) <- next env f
    (l', m6) <- case l of
      Nothing -> pure (Nothing, [])
      Just e  -> first Just <$> next env e
    -- a member waiting on a join: what comes after it is not written here
    let waits = any ((== 's') . (.sort) . getUnique) (concatMap (Optics.toListOf (Optics.gplate @Resolved)) (f : maybeToList l))
    pure (ValObligation env p' a' o' t' f' l', concat [m1, m2, m3, m4, m5, m6, [ RootEnv env (maybe "" prettySrcRange (rangeOf a)) | waits ]])
  ValROp env op l r -> do
    (l', m1) <- side env l
    (r', m2) <- side env r
    pure (ValROp env op l' r', m1 <> m2)
  ValQuantified env d -> first (ValQuantified env) <$> inside env d
  other -> pure (other, [])
  where
    -- the names of the expression as written, not as read back: a number a
    -- name stands for is read back through a Double (legalese/l4-ide#1169)
    expr env e = do
      e' <- reifyLocals scope env e
      pure (e', [RootExpr env e])
    next env e = second (const [RootNext env e]) <$> expr env e
    inside :: Optics.GPlate (Expr Resolved) x => Environment -> x -> IO (x, [Root])
    inside env x = do
      x' <- Optics.traverseOf (Optics.gplate @(Expr Resolved)) (reifyLocals scope env) x
      pure (x', map (RootExpr env) (Optics.toListOf (Optics.gplate @(Expr Resolved)) x))
    side env = \ case
      Left e  -> first Left <$> expr env e
      Right x -> first Right <$> reifyResidual scope x

-- | 'reifyExpr', but only for the locals an expression closed over: a name
-- the replay resolves at the top level means the same in every position,
-- and is left as written whether or not this run forced it.
reifyLocals :: Set Unique -> Environment -> Expr Resolved -> IO (Expr Resolved)
reifyLocals scope env = Optics.transformMOf (Optics.gplate @(Expr Resolved)) \ case
  Var a r
    | not (Set.member (getUnique r) scope)
    , Just rf <- Map.lookup (getUnique r) env -> fromMaybe (Var a r) <$> reifyRef rf
  other -> pure other

-- | A ledger value as text, and whether it had a literal form.
valueText :: WHNF -> IO (Text, Bool)
valueText v = reifyValue reifyRef v >>= pure . \ case
  Just e  -> (prettyLayout e, True)
  Nothing -> (prettyLayout v, False)

-- | The ledgers as the state keeps them (see the module header), the
-- write-only cells dropped, and how many kept values had no literal form.
projectLedger :: ReadSites -> LedgerStore -> IO ([LedgerCell], [(Text, Text)], Int, [Root])
projectLedger sites store = do
  let ledgers = ("OFFICIAL", store.officialLedger) : Map.toList store.ownLedgers
      byCell =
        Map.fromListWith (flip (<>))
          [ ((name, Text.intercalate "'s " path), [(v, prov)])
          | (name, led) <- ledgers
          , Assign path v prov <- toList led ]
  kept <- for (Map.toList byCell) \ ((name, cell), entries) -> case Map.lookup cell sites.rsCells of
    Nothing -> pure (Left (name, cell))
    Just readsAll -> do
      let keepAll = readsAll || sites.rsTimeScoped
          -- N18: what is kept as the latest is what a plain RECALL answers.
          -- A dropped entry that is still kept is marked, so that two states
          -- a RECALL tells apart are two states
          latest = case lastOf (filter (not . skipped store . snd) entries) of
            [] -> lastOf entries
            es -> es
          chosen = if keepAll then entries else latest
      texts <- for chosen \ (v, prov) -> do
        (t, ok) <- valueText v
        let stamped = if sites.rsTimeScoped then t <> maybe "" (\ d -> " (valid from " <> Text.pack (show d) <> ")") prov.vtFrom else t
            marked = if skipped store prov then stamped <> " (dropped)" else stamped
        -- every value is held as the evaluator holds it, and not only as it
        -- prints: a number with no finite decimal prints through a Double
        pure (marked, ok, [ RootValue v ])
      pure (Right ( MkLedgerCell {lcLedger = name, lcCell = cell, lcKeep = if keepAll then KeptAll else KeptLatest, lcValues = [ t | (t, _, _) <- texts ]}
                  , (length [ () | (_, False, _) <- texts ], concat [ ps | (_, _, ps) <- texts ]) ))
  pure ( [ c | Right (c, _) <- kept ]
       , [ d | Left d <- kept ]
       , sum [ n | Right (_, (n, _)) <- kept ]
       , concat [ ps | Right (_, (_, ps)) <- kept ] )
  where
    lastOf xs = case reverse xs of
      (x : _) -> [x]
      []      -> []

----------------------------------------------------------------------------
-- Deadlines
----------------------------------------------------------------------------

-- | Each obligation in force, with its absolute deadline: 'Nothing' when it
-- has none, 'Left' with the reason when it has one that is not known here.
-- Read by WhatIf's 'deadlineOf', through the exploration's 'Closed' reader,
-- which is the one 'candidatesWith' is given too, so a deadline known here is
-- one a tick is offered for, and the other way round.
liveDeadlines :: Explorer -> Position -> IO [(RawObligation NF, Maybe (Either Text Rational))]
liveDeadlines ex pos = for (obligationsOf pos) \ raw -> case raw.roDue of
  Left Nothing -> pure (raw, Nothing)
  _ -> (raw,) . Just <$> deadlineOf ex.exClosed pos raw

-- | The instant an obligation still waiting was armed at, as the machine left it in
-- the obligation's environment ('lifecycleArmedUnique'), when its continuation can count
-- @THE ARMING@ from it: nothing the residual prints says it, and it is not the deadline
-- of anything that is live yet (legalese/l4-ide#1489).
-- 'Nothing' for an obligation whose continuation cannot, and for an instant not worked out yet. That one is
-- always the start of the trace: the machine works the start out when the first event is compared with it, and
-- writes every later arming as a value already worked out ('allocateValue'). So it is met in the state before any
-- event, and in a duty that a breach carried over from that state ('posPending'). One graph has one start, so two
-- histories that both answer 'Nothing' for a duty that counts were armed at one instant, and merging them loses
-- nothing. (Read off the machine, and measured on 2026-12-29: of 94,469 readings over the examples and the test
-- contracts that write @THE ARMING@, 128 were not worked out, each of them the start.)
armedAt :: Explorer -> Position -> RawObligation NF -> IO (Maybe Rational)
armedAt ex pos raw = do
  counts <- armingContinuation ex.exSites sameEverywhere raw
  case Map.lookup lifecycleArmedUnique raw.roEnv of
    Just rf | counts -> (\ case
      WHNF v           -> either (const Nothing) Just (anchorInstant v)
      WHNFWhen _ v _ _ -> either (const Nothing) Just (anchorInstant v)
      Unevaluated{}    -> Nothing) <$> readIORef rf.pointer
    _ -> pure Nothing
  where
    -- a top-level rule, which 'rsArmingRules' answers for; a section @GIVEN@ is one by name, and holds what a
    -- @WITH@ gave it
    sameEverywhere u = Set.member u pos.posReplayScope && Map.notMember u ex.exSites.rsReads.mrSectionGivens

-- | Whether what an obligation hands on can read @THE ARMING@: its @HENCE@ or @LEST@ writes it,
-- or names a rule that does ('rsArmingRules'), or names a value the residual binds that does
-- (an argument passed in: @after k@ hands on @k@). It answers yes where it cannot tell, which costs
-- states and merges none.
--
-- A name is followed once, whatever the rules name each other (a rent that comes round is a rule that
-- names itself), and is looked up where the text that names it was written: in the environment of the
-- obligation for its own @HENCE@, in the thunk's for what the thunk names. A value already worked out is
-- read for every contract in it: an obligation, the operands of an @RAND@ or @ROR@, an @EVERY@, the cells
-- of a list or a record, the body of a function. One that is worked out again when a @RECALL@ answers
-- otherwise is read as written too, since what it was is not what it will be. The hand-on of a barrier
-- member is taken to read it, because the barrier holds its @HENCE@ and @LEST@ and not the member.
armingContinuation :: ReadSites -> (Unique -> Bool) -> RawObligation NF -> IO Bool
armingContinuation sites sameEverywhere raw = do
  seen <- newIORef Set.empty
  anyM (mayRead seen raw.roEnv) (raw.roHence : maybeToList raw.roLest)
  where
    mayRead seen env e
      | writesArming e || not (Set.disjoint (Set.fromList (map getUnique names)) sites.rsArmingRules) = pure True
      | otherwise = anyM (follow seen) (mapMaybe bound names)
      where
        names = Optics.toListOf (Optics.gplate @Resolved) e
        bound n = if sameEverywhere (getUnique n) then Nothing else Map.lookup (getUnique n) env
    follow seen rf = do
      followed <- Set.member rf.address <$> readIORef seen
      if followed then pure False else do
        modifyIORef' seen (Set.insert rf.address)
        readIORef rf.pointer >>= \ case
          Unevaluated _ e env -> mayRead seen env e
          WHNF v              -> worked seen v
          WHNFWhen _ v e env  -> anyM id [worked seen v, mayRead seen env e]
    worked :: IORef (Set Address) -> WHNF -> IO Bool
    worked seen = \ case
      -- the sentinel a member of an @ONCE ALL HAVE@ barrier hands on in place of the barrier's own @HENCE@
      -- and @LEST@, which are not in its environment
      ValUnappliedConstructor n -> pure (rawName (getOriginal n) `elem` [NormalName joinCheckpointName, NormalName joinFailpointName])
      -- its own @HENCE@ and @LEST@ are armed by it, and not by the obligation that hands it on
      ValObligation env party act opens due _ _ -> anyM id $
        [ mayRead seen env e | e <- concat [ either pure (const []) party, children act, either children (const []) opens, either children (const []) due ] ]
          <> [ pure (either (maybe False openingArms) (const False) opens || either (maybe False deadlineArms) (const False) due) ]
      ValROp env _ l r    -> anyM (either (mayRead seen env) (worked seen)) [l, r]
      ValQuantified env d -> mayRead seen env (Regulative emptyAnno d)
      ValHeld answer v    -> anyM (worked seen) [answer, v]
      ValGroup shown grp  -> anyM id [worked seen shown, mayRead seen grp.env (Regulative emptyAnno grp.rule)]
      ValClosure _ body env -> mayRead seen env body
      ValCons x xs          -> anyM (follow seen) [x, xs]
      ValConstructor _ args -> anyM (follow seen) args
      ValPartialTernary _ a    -> follow seen a
      ValPartialTernary2 _ a b -> anyM (follow seen) [a, b]
      ValEnvironment _      -> pure True
      _                     -> pure False
    deadlineArms = \ case
      MkDeadline _ _ (Just a) -> isArming a
      _                       -> False
    openingArms = \ case
      MkOpening _ _ (Just a) -> isArming a
      _                      -> False
    anyM f = foldr (\ x rest -> f x >>= \ b -> if b then pure True else rest) (pure False)

-- | What an expression is cached under: its text, the numbers it holds as they are
-- (the text writes one with no terminating decimal through a 'Double', so two
-- numbers can print alike), and the names it uses, by identity.
type ExprKey = (Text, [Rational], [Unique])

exprKey :: Expr Resolved -> ExprKey
exprKey e = (prettyLayout e, [ r | Lit _ (NumericLit _ r) <- subExprs e ], map getUnique (namesIn e))

-- | WhatIf's 'Closed' reader for one exploration: a deadline written as a name
-- or an expression, and closed (@WITHIN `ten days`@, @WITHIN 5 PLUS 5@, an
-- @OF@ anchor the residual has not forced), is worked out by one @#EVAL@ in
-- the module ('evalInModule'), and the answer is kept for the rest of the
-- exploration under the expression's printed form and the names it refers
-- to. An evaluation stopped at a limit raises 'LimitStopped' rather than
-- answer: a deadline read as unknown would leave its tick out, and the graph
-- would be missing positions with nothing to say so. The 2026-11-21 budget
-- ruling had that for an anchor; that a stop working out a @WITHIN@ refuses
-- the exploration too is decided by Claude 2026-11-25, pending Meng's review
-- (@l4 lts@ lists the same stop as the reason, and exits 0). Any other
-- failure (a division by zero) is the reason the deadline is not known, and
-- the tick is listed as untried with it.
exploreClosed :: Rig -> ReadSites -> IORef (Map ExprKey (Either Text (Value NF))) -> IORef (Map ExprKey (Maybe Rational)) -> IORef (Map ExprKey Operand) -> Closed
exploreClosed rig sites cache placed operands = (closedIn rig) {clEval = Just evalCached, clOperand = Just operandCached, clReads = sites.rsReads, clPlace = Just placeCached}
  where
    -- an operand of an act that failed, a stop at a limit included, fails again from here, and
    -- is not run again at each state
    operandCached e = do
      let key = exprKey e
      known <- Map.lookup key <$> readIORef operands
      case known of
        Just v -> pure v
        Nothing -> do
          v <- operandOf <$> evalInModule rig e
          modifyIORef' operands (Map.insert key v)
          pure v
    evalCached e = do
      let key = exprKey e
      known <- Map.lookup key <$> readIORef cache
      case known of
        Just v -> pure v
        Nothing -> do
          r <- evalInModule rig e
          case r of
            Just (ReducedErrored exc) | isLimitStop exc ->
              throwIO (LimitStopped ("working out a deadline: " <> Text.unwords (prettyEvalException exc)))
            _ -> do
              let v = outcomeValue r
              modifyIORef' cache (Map.insert key v)
              pure v
    -- what the run places a time by, once for each time: the history of a trace
    -- is replayed again for every event that is tried out of it, and the answer
    -- does not change
    placeCached at = do
      let key = exprKey at
      known <- Map.lookup key <$> readIORef placed
      case known of
        Just v -> pure v
        Nothing -> do
          v <- placeOne rig at
          -- a limit that stops the run, passed in working the time out, ends
          -- the replay that asked for it, as one passed in working a deadline
          -- out does. Only the replay under @l4 run@'s note reaches this: @l4
          -- explore@ turns every time of the history into a number first
          -- ('resolveHistory'). (legalese/l4-ide#1349; decided by Claude
          -- 2026-12-25, pending Meng's review)
          stopped <- maybe (pure Nothing) readIORef rig.rigConfig.runStop
          for_ stopped \ (b, _) ->
            throwIO (LimitStopped ("working out a time: " <> Text.unwords (prettyEvalException (UserEvalException (OverBudget b)))))
          modifyIORef' placed (Map.insert key v)
          pure v

-- | One @#EVAL@ of a closed expression in the module, read as an instant: a
-- NUMBER as it is, a DATE by its serial (as the machine lowers an anchor).
-- Worked out under the counted budgets of a directive and no tighter bound:
-- the clock a replay starts from and the instants of a history have to be
-- numbers, and a time that is over the bound the run puts on a time before its
-- events, which the run leaves where it is written, would otherwise have none
-- (legalese/l4-ide#1349; decided by Claude 2026-12-25, pending Meng's review).
-- 'Left' says why there is no instant, as the words that follow "which" in the
-- refusal (a value that is not an instant, or a program's own error, or an
-- evaluation that went over a limit), and, for a limit, the evaluator's own
-- words for it.
evalInstantIn :: Rig -> Expr Resolved -> IO (Either (Text, Maybe Text) Rational)
evalInstantIn rig e = do
  let MkModule a uri (MkSection sa sn saka sg decls) = withoutDirectives rig.rigModule
      m' = MkModule a uri (MkSection sa sn saka sg (decls <> [Directive emptyAnno (LazyEval emptyAnno e)]))
      neither = Left ("is neither a number nor a date the explorer can read", Nothing)
  (_, results) <- execEvalModuleWithDeonticLog rig.rigConfig rig.rigEntityInfo rig.rigEnv m'
  pure case results of
    ((res, _) : _) | Reduction o <- res.result -> case o of
      Reduced (MkNF (ValNumber r)) -> Right r
      Reduced (MkNF (ValDate d)) -> either (const neither) Right (anchorInstant (ValDate d))
      ReducedErrored exc | isLimitStop exc -> Left ("could not be worked out", Just (Text.unwords (prettyEvalException exc)))
      _ -> neither
    _ -> neither

-- | A refusal, then the evaluator's own words for the limit it stopped at, as
-- a sentence of their own.
withTheEvaluatorsWords :: Text -> Maybe Text -> Text
withTheEvaluatorsWords refusal = maybe refusal (\ said -> refusal <> ". " <> said)

-- | The start with its clock read. A literal @AT@ is its own clock; any
-- other is evaluated once, here, so that the replay is handed a number. A start
-- that is neither a number nor a date is refused: the explorer would otherwise
-- take it for 0 and explore a contract that had not begun where it says it did.
--
-- A trace that starts at a date has its events refused here when they are not
-- written in date order, in the words @l4 run@ and @l4 lts@ refuse them in
-- ('outOfDateOrderRefusal'): from here on its events are numbers, and the
-- replay would put them in time order, which a dated trace does not do.
resolveStart :: Rig -> Start -> IO (Either Text Start)
resolveStart rig start0 = resolveHistory rig start0 >>= \ case
  Left e -> pure (Left e)
  Right start -> fmap (>>= inDateOrder) $ case start.stClock of
    Just _ -> pure (Right start)
    Nothing -> case start.stAt of
      Lit _ (NumericLit _ r) -> pure (Right start {stClock = Just r})
      e -> evalInstantIn rig e >>= \ case
        Right r  -> pure (Right start {stClock = Just r})
        Left (why, said) -> pure (Left (withTheEvaluatorsWords ("the start of the trace, `AT " <> prettyLayout e <> "`, " <> why <> ", so it cannot say where the clock begins") said))
  where
    -- the trace's own events, not the @WAITUNTIL@ that @--now@ adds
    inDateOrder start = case start.stClock of
      Just c | isDatedStart start.stAt ->
        case refusal c (map literalStamp (take (maybe (length start.stHistory) (.toEvents) start.stFrom) start.stHistory)) of
          Just why -> Left why
          Nothing -> Right start
      _ -> Right start
    refusal clockAt = \ case
      Just stamp : rest -> case outOfDateOrderRefusal stamp clockAt of
        Just why -> Just why
        Nothing -> refusal stamp rest
      Nothing : rest -> refusal clockAt rest
      [] -> Nothing

-- | The history's instants, each read once and written as a number, as the
-- start's is: the replay is handed the start as a number, and a dated
-- trace's events are stamped with dates, which a trace that starts at a
-- number refuses. The explorer's own events are stamped with numbers too, so
-- the history and the moves after it are on one scale ('traceText' writes
-- them back as dates). A stamp that is neither a number nor a date is refused.
--
-- So is an event written as an expression (an @IF@, a @WHERE@, a rule that
-- names an event): its instant is not written where the explorer can read it,
-- so on a dated trace its date would reach a replay that starts at a number,
-- and nothing could say when it happened or whether an obligation took it
-- (decided by Claude 2026-12-09, pending Meng's review).
resolveHistory :: Rig -> Start -> IO (Either Text Start)
resolveHistory rig start = fmap (\ h -> start {stHistory = h}) . sequence <$> traverse literal start.stHistory
  where
    literal e = case e of
      Event a (MkEvent b p act t atFirst) -> fmap (\ r -> Event a (MkEvent b p act (number r) atFirst)) <$> instant e t
      App a f [t] | getUnique f == TypeCheck.waitUntilUnique -> fmap (\ r -> App a f [number r]) <$> instant e t
      _ -> pure (Left ("the history's event " <> quoted (oneLine (prettyLayout e)) <> " is written as an expression, not as `PARTY p DOES a AT t` or `WAITUNTIL t`,"
             <> " so the explorer cannot read when it happened or say whether an obligation took it; write it out in the #TRACE to explore from it"))
    instant e = \ case
      Lit _ (NumericLit _ r) -> pure (Right r)
      t -> evalInstantIn rig t >>= \ case
        Right r  -> pure (Right r)
        Left (why, said) -> pure (Left (withTheEvaluatorsWords ("the history's event `" <> oneLine (prettyLayout e) <> "` is at `" <> prettyLayout t
          <> "`, which " <> why <> ", so it cannot say when it happened") said))
    number = Lit emptyAnno . NumericLit emptyAnno
    -- a name already printed in backticks is not quoted again
    quoted t = if "`" `Text.isPrefixOf` t && "`" `Text.isSuffixOf` t then t else "`" <> t <> "`"

----------------------------------------------------------------------------
-- The instants an act is tried at
----------------------------------------------------------------------------

-- | What an act's instants are chosen from, at one position.
data Window = MkWindow
  { wnState      :: !Int
    -- ^ the state the act is tried in
  , wnLabel      :: !Text
    -- ^ the act, as its edge is labelled
  , wnClock      :: !Rational
    -- ^ the instant of the last event: an act is never tried before it
  , wnLimit      :: !(Maybe Rational)
    -- ^ the earliest live deadline, or the clock bound if that is sooner: an
    -- act is never tried past it, because the machine would expire the
    -- deadline first and the edge would carry the act's name for the
    -- deadline's effect. 'Nothing': no live deadline and no bound
  , wnDue        :: !Bool
    -- ^ the position holds a deadline, live, passed or unreadable, so no
    -- instant past the last boundary is added here: what lies past it is left
    -- to the tick, where there is one (legalese/l4-ide#1088 has what that
    -- misses)
  , wnOpen       :: !(Maybe Rational)
    -- ^ the instant the act's own window opens, when the obligation has an
    -- opening edge and its instant is known: before it the act is a nullity
  , wnFixed      :: ![Rational]
    -- ^ the instants OTHER live obligations hold in absolute time: their
    -- deadlines and openings. An act that starts a deadline of its own ties
    -- with one of these at one instant
  , wnOtherOpens :: ![Rational]
    -- ^ the others' openings: an act that two obligations would take is
    -- taken by one of them or both according to which side of its opening it
    -- falls on
  , wnHeld       :: ![Held]
    -- ^ what the position holds now, by obligation: an obligation the act
    -- leaves with the instant it had is fixed, which is not to be told from
    -- one that moved by matching values across probes
  }

-- | What choosing the instants of one act came to.
data Instants = MkInstants
  { inRuns   :: ![(Rational, Tried)]
    -- ^ every instant tried, in order, with what came of it
  , inCuts   :: ![(Text, Text)]
    -- ^ what could not be tried, as an untried candidate's (what, why)
  , inStats  :: !InstantStats
  }

-- | How many acts were tried, at how many instants, and why those: the
-- coverage's account of the scheme (an information clause: what was left out
-- is in the untried ones).
data InstantStats = MkInstantStats
  { isActs     :: !Int
  , isInstants :: !Int
  , isTies     :: !Int
    -- ^ instants chosen because a deadline the act starts meets another
  , isGaps     :: !Int
    -- ^ instants chosen to stand for the whole numbers between two others
  }
  deriving stock (Eq, Show)

instance Semigroup InstantStats where
  MkInstantStats a b c d <> MkInstantStats a' b' c' d' = MkInstantStats (a + a') (b + b') (c + c') (d + d')

instance Monoid InstantStats where
  mempty = MkInstantStats 0 0 0 0

-- | The instants of one act, by the scheme the run was asked for. @probe@
-- tries the act at one instant.
--
-- 'Regions' (§4.5): an act is tried at the instants where something can
-- change, and at one whole instant in each gap between them. After an act at
-- @t@ the live deadlines are of two kinds: instants fixed in absolute time
-- (those already live, and those anchored to one) and those the act starts,
-- which move with @t@. How @t@ orders against the fixed instants decides
-- what happens next, and the tie @t + w = d@ is a case of its own: it is where
-- two deadlines fall together, and a breach names both parties. So the
-- instants are the clock; the limit; the act's own opening; every other
-- opening between the clock and the limit; every tie; one whole instant
-- inside each gap between two of those that has one; and, when the position
-- holds no deadline and there is no --until, one whole instant past the last
-- of them. Only whole instants
-- are tried, and the clock where the position stands (contract time is
-- discrete, T2; the clock is a fraction after a fractional start or after
-- time passes a fractional deadline).
--
-- The offsets @w@ and the fixed instants are READ from the replays, not from
-- the text of the @HENCE@: the act is tried at the clock and at the limit,
-- and the known deadlines and openings of the positions that come back are
-- compared: a value that is found again, shifted by the difference of the
-- two instants, moved with @t@ (an offset), and one that is found again as it
-- was did not (a fixed instant). A value that matches both ways, or neither
-- (the contract answered differently at the two instants), counts as both,
-- which costs an instant and never a tie. The set is closed under what later
-- replays show, within 'eoMaxInstants'.
--
-- 'Grid' n: the clock, and every multiple of n from the first instant the
-- act's window is open to the limit. With no limit, only up to one step past
-- that instant, which is said.
instantsFor :: Explorer -> Window -> (Rational -> IO Tried) -> IO Instants
instantsFor ex w probe = case ex.exOptions.eoTime of
  Regions -> regionInstants ex w probe
  Grid n  -> gridInstants ex n w probe

isWhole :: Rational -> Bool
isWhole x = denominator x == 1

-- | The first instant the window is open: the opening, if it is after the clock.
openFrom :: Window -> Rational
openFrom w = maybe w.wnClock (max w.wnClock) w.wnOpen

gridInstants :: Explorer -> Rational -> Window -> (Rational -> IO Tried) -> IO Instants
gridInstants ex n w probe = do
  let cap = ex.exOptions.eoMaxInstants
      c = w.wnClock
      firstMultiple = fromInteger (ceiling (openFrom w / n)) * n
      multiples = case w.wnLimit of
        Just l  -> takeWhile (<= l) (iterate (+ n) firstMultiple)
        Nothing -> [firstMultiple, firstMultiple + n]
      wanted = nubOrd (c : multiples)
      (kept, cutOff) = splitAt cap wanted
      noLimit = isNothing w.wnLimit
  runs <- for kept \ t -> (t,) <$> probe t
  pure MkInstants
    { inRuns = runs
    , inCuts =
        [ ("at the grid points past the instant cap", "it needs more instants than the instant cap of " <> textShow cap <> "; the rest were not tried (--max-instants raises the bound)")
        | not (null cutOff) ]
        <> [ ("at the grid points past one step after its window opens", "there is no deadline and no --until, so the clock has no end to try up to (--until bounds it)")
           | noLimit ]
    , inStats = MkInstantStats {isActs = 1, isInstants = length runs, isTies = 0, isGaps = 0}
    }

regionInstants :: Explorer -> Window -> (Rational -> IO Tried) -> IO Instants
regionInstants ex w probe = go Map.empty
  where
    c = w.wnClock
    cap = ex.exOptions.eoMaxInstants
    inRange t = t >= c && maybe True (t <=) w.wnLimit
    lo = openFrom w
    (hintSums, hintFixed) = Map.findWithDefault (Set.empty, Set.empty) w.wnLabel ex.exHint
    -- the instants the position itself names
    base = nubOrd (filter inRange ([c, lo] <> maybeToList w.wnLimit <> w.wnOtherOpens)
                   <> [ lo + 1 | isNothing w.wnLimit ])

    -- @tried@: each instant tried, what came of it, and what the position it
    -- led to holds in absolute time
    go :: Map Rational (Tried, [Held]) -> IO Instants
    go tried = do
      let seen = [ (t, th) | (t, (TriedEdge {}, th)) <- Map.toList tried ]
          (learnedOffsets, learnedFixed) = shiftOrStay w.wnHeld seen
      let -- the clock itself is an offset of 0: a deadline fixed in absolute
          -- time that only the successor holds is a boundary at its own instant
          own = nubOrd (0 : learnedOffsets)
          offsets = chainOffsets own (if ex.exOptions.eoChains then Set.toList hintSums else [0])
          fixedAll = nubOrd (learnedFixed <> w.wnFixed <> (if ex.exOptions.eoChains then Set.toList hintFixed else []) <> maybeToList w.wnLimit)
          early = [ o | (TriedPassed _ (Just o), _) <- Map.elems tried ]
          ties = nubOrd (tiesOf inRange fixedAll offsets <> filter inRange (Set.toList (Map.findWithDefault Set.empty w.wnLabel ex.exLapses)))
          sumsTruncated = False
          named = nubOrd (base <> filter inRange early <> ties)
          (wholeNamed, notWhole) = partition (\ t -> t == c || isWhole t) named
          critical = sort wholeNamed
          gapReps =
            [ rep
            | (x, y) <- zip critical (drop 1 critical)
            , y - x >= 2
            , let rep = fromInteger (floor x + 1)
            , rep < y
            , not (any (\ t -> t > x && t < y) (Map.keys tried)) ]
          -- With no deadline held and no --until there is no tick to carry
          -- the act past the last instant at which anything can change, so
          -- the act is tried there itself. That instant can be a deadline
          -- only the successor holds (legalese/l4-ide#1085): done after it,
          -- the act arms an obligation that is already past its deadline.
          -- A position that holds a deadline gets no such extra instant. A
          -- tick takes a live or passed one (an unreadable one is named
          -- untried), and the act is tried again from the state the tick leads
          -- to; trying it past the last boundary here as well would add edges
          -- that carry the effect of the lapse under the act's name. (An act
          -- is still tried at the clock of a position whose deadline has
          -- already passed, as before.) The tick does not reach everything
          -- (legalese/l4-ide#1088).
          -- The boundaries are the named instants, not the instants tried, or
          -- the search would chase its own last one up to the cap.
          lastChange = maximum (c : lo : w.wnOtherOpens <> filter inRange early <> ties)
          beyond =
            [ fromInteger (floor lastChange + 1)
            | isNothing w.wnLimit
            , not w.wnDue
            , not (any (> lastChange) critical)
            , not (any (> lastChange) (Map.keys tried)) ]
          wanted = filter (`Map.notMember` tried) (critical <> gapReps <> beyond)
          room = max 0 (cap - Map.size tried)
          (now, cutOff) = splitAt room wanted
      if null now
        then settle tried learnedOffsets learnedFixed (Set.fromList critical) (Set.fromList ties) notWhole (length (take 100001 cutOff)) sumsTruncated
        else do
          ran <- for now \ t -> do
            r <- probe t
            th <- case r of
              TriedEdge _ _ _ p _ -> thresholdsOf ex p
              _                 -> pure []
            pure (t, (r, th))
          go (foldl' (\ m (t, r) -> Map.insert t r m) tried ran)

    settle tried learnedOffsets learnedFixed critical ties notWhole cutN sumsTruncated = do
      modifyIORef' ex.exRecords (MkActRecord
        { arState = w.wnState, arLabel = w.wnLabel, arClock = c, arLimit = w.wnLimit
        , arTried = Set.fromList (Map.keys tried), arFixed = nubOrd (w.wnFixed <> maybeToList w.wnLimit)
        , arOffsets = learnedOffsets, arLearnedFixed = learnedFixed, arArms = [], arOpen = lo } :)
      let runs = [ (t, r) | (t, (r, _)) <- Map.toList tried ]
          ts = map fst runs
          tieHits = length [ () | t <- ts, Set.member t ties, t `notElem` base ]
          gapHits = length [ () | t <- ts, Set.notMember t critical ]
      pure MkInstants
        { inRuns = runs
        , inCuts =
            [ ("at instants that are not whole numbers"
              , "an instant it needs (" <> prettyRatio (minimum notWhole) <> ") is not a whole number, and by default only whole instants, and the clock where it stands, are tried; --grid N tries the multiples of N")
            | not (null notWhole) ]
            <> [ ("at the instants past the instant cap"
                 , "it needs " <> (if cutN > 100000 then "more than 100000" else textShow cutN) <> " more instants than the instant cap of "
                     <> textShow cap <> " allows; they were not tried (--max-instants raises the bound)")
               | cutN > 0 ]
            <> [ ("at the ties that chains of acts make"
                 , "the chains of offsets it would add up are too many to list, so ties through them were not searched")
               | sumsTruncated ]
        , inStats = MkInstantStats {isActs = 1, isInstants = length runs, isTies = tieHits, isGaps = gapHits}
        }

-- | The sums by which a deadline can fall from the instant an act is done:
-- the act's own offsets (and none) plus what follows it, one sum from each
-- path of later acts ('pathPools'). A chain matters because an act is never
-- tried past the earliest live deadline, and the deadline the first act
-- starts is that one: a later act's tie is in reach only if the first act was
-- done early enough, so the sum of both offsets is a boundary of the first
-- act's instants. An act that starts no deadline adds no such sum. What tells
-- its instants apart is the fixed instants themselves (the offset 0 stays bare,
-- for a deadline fixed in absolute time that only its successor holds) and,
-- with no deadline and no --until, the region past the last of them
-- ('regionInstants').
chainOffsets :: [Rational] -> [Rational] -> [Rational]
chainOffsets own following = nubOrd (own <> [ o + x | o <- own, o > 0, x <- following ])

-- | The instants at which a deadline falls on a fixed one: @f - y@ for a
-- fixed instant @f@ and a sum @y@, inside the window.
tiesOf :: (Rational -> Bool) -> [Rational] -> [Rational] -> [Rational]
tiesOf inRange fixeds sums = nubOrd [ x | f <- fixeds, y <- sums, let x = f - y, inRange x ]

-- | An obligation in force at some position, by what identifies it across
-- positions (its place in the contract, its bearer, its modal, its action,
-- and which of several such it is), with an instant it holds.
data Held = MkHeld
  { heldNorm :: !LiveNorm
  , heldIx   :: !Int
    -- ^ the obligation's place among the position's live obligations
    -- ('obligationsOf'): what tells the act's own obligation from a second
    -- use of its rule, which 'sameNorm' does not
  , heldNth  :: !Int
  , heldKind :: !HeldKind
  , heldAt   :: !Rational
  }

data HeldKind = HeldDeadline | HeldOpening
  deriving stock (Eq)

-- | The thresholds a position holds without one obligation's, at its place
-- @ix@: the act discharges it. 'shiftOrStay' pairs what is left with what the
-- successors hold, each held threshold accounting for at most one, so a second
-- use of the act's rule that the act arms at the same place and instant is
-- found to be new (legalese/l4-ide#1194).
withoutObligation :: Int -> [Held] -> [Held]
withoutObligation ix held = [ h | h <- held, h.heldIx /= ix ]

sameHeld :: Held -> Held -> Bool
sameHeld a b = a.heldKind == b.heldKind && a.heldNth == b.heldNth && sameNorm a.heldNorm b.heldNorm

-- | The same obligation, wherever it is met: its place in the contract, its
-- modal and its action, and its bearer. The bearer is printed as the party's
-- value once it has been forced and as the expression before, so a party
-- forced between two positions is the same bearer; two printed alike in one
-- form are the same, and one in each form is not told apart.
sameNorm :: LiveNorm -> LiveNorm -> Bool
sameNorm x y = (x.lnSite, x.lnModal, x.lnAction) == (y.lnSite, y.lnModal, y.lnAction) && sameBearer x.lnBearer y.lnBearer
  where
    sameBearer (KnownParty p) (KnownParty q) = p == q
    sameBearer (UnforcedParty p) (UnforcedParty q) = p == q
    sameBearer _ _ = True

-- | The instants a position holds in absolute time, as far as they are
-- known: its live deadlines and the openings of its windows, each with the
-- obligation it belongs to.
thresholdsOf :: Explorer -> Position -> IO [Held]
thresholdsOf ex pos = do
  deadlines <- liveDeadlines ex pos
  openings <- for (obligationsOf pos) (openingOf ex.exClosed pos)
  let norms = [ renderLive pos.posContext raw | (raw, _) <- deadlines ]
      nth i n = length [ () | n' <- take i norms, sameNorm n' n ]
  pure
    [ MkHeld {heldNorm = n, heldIx = i, heldNth = nth i n, heldKind = kind, heldAt = at}
    | (i, n, (_, due), open) <- zip4' [0 :: Int ..] norms deadlines (openings <> repeat Nothing)
    , (kind, Just (Right at)) <- [(HeldDeadline, due), (HeldOpening, open)] ]
  where
    zip4' (a : as) (b : bs) (c' : cs) (d : ds) = (a, b, c', d) : zip4' as bs cs ds
    zip4' _ _ _ _ = []

-- | What a deadline that no event has measured yet says of itself: that it counts from
-- when its duty began, so that it moves with the act that began it ('True'), or that it is
-- a date or counts from something named ('False'). 'Nothing' where it does not say: it was
-- measured already, or it counts from its window's opening, which may be a date.
dueMoves :: LiveNorm -> Maybe Bool
dueMoves norm = case norm.lnDue of
  UnforcedDeadline _ Nothing
    | norm.lnOpens == NoOpening -> Just True
    | otherwise -> Nothing
  UnforcedDeadline _ (Just _) -> Just False
  UnforcedBefore _ -> Just False
  _ -> Nothing

-- | The thresholds of the second list that none of the first accounts for: each
-- of the first matches at most one, by place, bearer, kind and instant.
unaccountedFor :: [Held] -> [Held] -> [Held]
unaccountedFor = go
  where
    go _ [] = []
    go bs (h : hs) = case break (matches h) bs of
      (pre, _ : post) -> go (pre <> post) hs
      (_, []) -> h : go bs hs
    matches h b = b.heldKind == h.heldKind && b.heldAt == h.heldAt && sameNorm b.heldNorm h.heldNorm

-- | From the instants an act was tried at and what each position it led to
-- holds: the offsets by which it starts deadlines (they moved with the
-- instant) and the instants that were fixed (they did not), told apart FOR
-- EACH OBLIGATION across the probes. An obligation seen at one probe only, or
-- one whose instant did neither, may be either, and counts as both: that
-- costs an instant and never a tie. Matching by obligation and not by value
-- matters: two fixed deadlines a distance apart, seen at two probes that far
-- apart, look like one deadline that moved.
--
-- A deadline the position already held is found again by its kind, its place,
-- modal, action and bearer ('sameNorm'), and its instant, and each held one
-- accounts for at most one deadline of the successors. It is not found by
-- 'heldNth': that numbers the obligations of a position by what they print as,
-- which changes without the deadline moving when the parties of two uses of one
-- rule are worked out (they print alike and then apart), and when an obligation
-- before it is taken away by something other than the act itself
-- (legalese/l4-ide#1205). 'heldNth' still tells apart the obligations of one
-- successor across the probes.
shiftOrStay :: [Held] -> [(Rational, [Held])] -> ([Rational], [Rational])
shiftOrStay existing seen = (nubOrd (concat offs), nubOrd (concat fixs))
  where
    firsts = dedupe [ th | (_, ths) <- seen, th <- ths ]
    dedupe = foldr (\ x acc -> x : filter (not . sameHeld x) acc) []
    (offs, fixs) = unzip (snd (mapAccumL one existing firsts))
    one pool th0 =
      let obs = [ (t, th.heldAt) | (t, ths) <- seen, th <- ths, sameHeld th th0 ]
          values = nubOrd (map snd obs)
          shifts = nubOrd [ v - t | (t, v) <- obs ]
          -- the held threshold this one is, taken out of the pool so that no
          -- other deadline of the successors is accounted for by it too
          (unchanged, pool') = case break (\ e -> e.heldKind == th0.heldKind && sameNorm e.heldNorm th0.heldNorm && [e.heldAt] == values) pool of
            (before, _ : after) -> (True, before <> after)
            (_, [])             -> (False, pool)
          -- what the residual itself says of a deadline seen at one probe only:
          -- one counting from now moves with the act, one anchored does not
          written = dueMoves th0.heldNorm
      in (,) pool' $ case (unchanged, length obs >= 2, values, shifts) of
           -- the act left it where it was. The position already held it (it is in
           -- 'wnFixed' for this act's own ties), and it is not new with the act, so
           -- it is not carried upstream: a deadline an EARLIER act started is held
           -- by every later position and moves with that earlier act, which is not
           -- to be told from a fixed one by looking at the later act's probes alone
           (True, _, _, _)     -> ([], [])
           (_, True, [_], _)   -> ([], values)
           (_, True, _, [_])   -> (shifts, [])
           _ | th0.heldKind == HeldDeadline, written == Just True  -> (shifts, [])
             | th0.heldKind == HeldDeadline, written == Just False -> ([], values)
           _                   -> (shifts, values)

----------------------------------------------------------------------------
-- Exploring
----------------------------------------------------------------------------

data Node = MkNode
  { ndId     :: !Int
  , ndDepth  :: !Int
  , ndEvents :: ![Expr Resolved]
  , ndPos    :: !Position
  , ndRe     :: !Bool
    -- ^ this position reached a state that was already known, at an EARLIER
    -- clock than the one explored from: it is explored again, for the acts
    -- and instants the later clock no longer allows. A key says nothing of
    -- how far the clock is from a deadline that is anchored in absolute time,
    -- so two positions with one key can differ in what is still possible, in
    -- either direction. Only an earlier clock is explored again; what a later
    -- one may have had is named ('lateClockNotes')
  }

-- | What one try of one candidate came to.
data Tried
  = TriedEdge !Text !EdgeKind !(Expr Resolved) !Position !(Maybe EdgeInfo)
    -- ^ taken: the label, the event appended, the position it led to, what the
    -- edge is
  | TriedPassed !Text !(Maybe Rational)
    -- ^ passed over; when the act came before its window opened, the
    -- instant it opens
  | TriedStats !InstantStats
    -- ^ how many instants one act was tried at, and why those
  | TriedUntried !Text !Text
  | TriedBeyond !Text
    -- ^ a tick past the clock bound, not taken
  | TriedRefused !Refusal

data Accum = MkAccum
  { acSeen       :: !(Map StateKey Int)
  , acNodes      :: ![StateNode]
    -- ^ newest first
  , acNext       :: !Int
  , acEdges      :: !(Set (Int, Text, Int))
  , acEdgeList   :: ![Transition]
    -- ^ newest first
  , acEdgeEvents :: !(Map (Int, Text, Int) (Expr Resolved))
  , acEdgeInfo   :: !(Map (Int, Text, Int) EdgeInfo)
  , acQueue      :: !(Seq Node)
  , acPassedAt   :: !(Map Int (Set Text))
    -- ^ per state, the acts some visit passed over; a state is visited again
    -- when it is reached at an earlier clock ('ndRe'), and each tally below is
    -- kept per STATE so that a second visit adds only what the first did not
    -- find
  , acFiredAt    :: !(Map Int (Set Text))
    -- ^ per state, the acts some instant took: an act that was passed over at
    -- one clock and taken at another is not passed over
  , acBeyondAt   :: !(Map Int Int)
    -- ^ per state, how many of its ticks fall past the clock bound: the most
    -- any visit found (the same ticks are there at every clock, and the bound
    -- takes some of them according to where the clock is)
  , acDepthCutIds :: !(Set Int)
    -- ^ the states at the depth bound with something left to try
  , acCutFrom    :: !(Set Int)
    -- ^ the states a successor of which the state bound kept out
  , acCutKeys    :: !(Set StateKey)
    -- ^ the states the state bound kept out, each once: what the line says is a
    -- number of states, and a state reached by ten moves is one state
  , acUntriedAt  :: !(Map (Int, Text) [Text])
    -- ^ per state and label, the reasons its visits left ('mergeReasons'). Two
    -- reasons for one label in one visit (the label may name the action and
    -- not the party) are both kept; reasons that differ only in their numbers
    -- (a cap's shortfall, the fraction a window holds) are one, the larger
  , acRefused    :: ![Refusal]
  , acRefusedSeen :: !(Set (Int, (Text, Text, Maybe Text, Text)))
  , acDropped    :: !(Set (Text, Text))
  , acMerged     :: !(Set Text)
    -- ^ what a key could not write in full ('knMergedByName')
  , acMergedKeys :: !(Set StateKey)
    -- ^ the states whose key could not
  , acUnspell    :: !Int
  , acByForm     :: !(Set Text)
  , acInstants   :: !InstantStats
  , acBest       :: !(Map Int Rational)
    -- ^ per state, the earliest clock any position of it was queued at
  }

-- | What one exploration shares, ready to explore or, for a test, to look at
-- single positions through ('timeSignature', 'keyText', 'rigFor').
newExplorer :: ExploreOptions -> ReadSites -> Rig -> Start -> IO Explorer
newExplorer opts sites rig0 start = newExplorerWith Map.empty Map.empty opts sites rig0 start

newExplorerWith :: Map Text (Set Rational, Set Rational) -> Map Text (Set Rational) -> ExploreOptions -> ReadSites -> Rig -> Start -> IO Explorer
newExplorerWith hint lapses opts sites rig0 start = do
  cache <- newIORef Map.empty
  placedTimes <- newIORef Map.empty
  operandCache <- newIORef Map.empty
  records <- newIORef []
  held <- newIORef Map.empty
  late <- newIORef Map.empty
  datedAt <- newIORef Map.empty
  armed <- newIORef Set.empty
  let rig = rig0 {rigModule = withoutDirectives rig0.rigModule}
  pure MkExplorer
    { exOptions = opts
    , exSites = sites
    , exAlikeBreaches = alikeBreachesOf sites start.stContract
    , exRig = rig
    , exStart = start
    , exActionType = contractActionType rig0.rigEntityInfo start.stContract
    , exClosed = exploreClosed rig sites cache placedTimes operandCache
    , exHint = hint
    , exLapses = lapses
    , exRecords = records
    , exHeld = held
    , exLate = late
    , exDated = datedAt
    , exArmed = armed
    }

-- | Explore a contract from its outset. 'Left' when the outset itself
-- cannot be run, or when an evaluation the graph's instants depend on was
-- stopped at a limit ('LimitStopped'): a graph built without it could be
-- missing positions and still read as complete.
explore :: ExploreOptions -> ReadSites -> Rig -> Start -> IO (Either Text Graph)
explore opts sites rig0 start0
  | sites.rsReadsNormLog = pure (Left (readsNormLogRefusal "l4 explore"))
  | otherwise =
  handle (\ (LimitStopped why) -> pure (Left ("the evaluator stopped at a limit " <> why))) $
    resolveStart rig0 start0 >>= \ case
      Left e      -> pure (Left e)
      Right start -> exploreFrom opts sites rig0 start

-- | Why a module that reads the norm log is not explored (and its what-if,
-- @l4 lts@, which replays the same way, is not listed). A read is answered
-- inside a run of the contract, which the explorer's replay does not start, so
-- each move whose guard reads it was dropped, with a reason that was not the
-- true one, and the graph looked as complete as one with no read could (review
-- of 2026-12-26, F4). A state does not keep the log either, so two positions
-- that differ only in what became of a norm would have been one state.
readsNormLogRefusal :: Text -> Text
readsNormLogRefusal command = Text.unwords
  [ "This module reads the norm log (OUTSTANDING, PERFORMED, EVER FAILED, UNCURED, REPAIRED, EXERCISED, LAPSED, VIOLATED or KEPT),"
  , "and " <> command <> " does not support that yet:"
  , "a read is answered inside a run of the contract, which the explorer's replay does not start,"
  , "so each move whose guard reads it would be dropped and the graph would look more complete than it is,"
  , "and a state does not keep the log, so two positions that differ only in what became of a norm would be one state."
  , "Run the contract with l4 run and a #TRACE instead."
  ]

-- | 'explore' from a start whose clock is read.
exploreFrom :: ExploreOptions -> ReadSites -> Rig -> Start -> IO (Either Text Graph)
exploreFrom opts sites rig0 start = case opts.eoTime of
  Grid n | n <= 0 -> pure (Left "a grid needs a positive step")
  Grid _ -> fmap (\ (g, _, _) -> g) <$> once Map.empty Map.empty
  Regions -> passes Map.empty Map.empty (if opts.eoChains then 3 else 4 :: Int)
  where
    instantReads = contractInstantReads sites start.stContract
    once hint lapses = do
      ex <- newExplorerWith hint lapses opts sites rig0 start
      r <- exploreWith ex
      case r of
        Left e -> pure (Left e)
        Right g -> do
          records <- readIORef ex.exRecords
          late <- readIORef ex.exLate
          datedAt <- readIORef ex.exDated
          armed <- readIORef ex.exArmed
          let (pools, cut) = pathPools g records
              after = actPools g records pools
              missing = (if opts.eoChains then [] else chainsLeftOut after)
                <> [ MkUntriedNote "ties through chains of acts"
                       "the sums of offsets along the paths of acts were too many to list (20000 for one state), so the ties through the ones left out were not searched" 1 Nothing
                   | cut ]
                <> lateClockNotes g datedAt armed late
                <> instantReadNotes opts sites instantReads records late
          pure (Right (g {gCoverage = g.gCoverage {cvUntried = g.gCoverage.cvUntried <> missing}}, hintsOf after, lapseTies records after))
    -- The ties an act is tried at depend on the deadlines that a chain of lapses arms
    -- ('lapseTies'), and with 'eoChains' on the offsets of the acts that can
    -- follow it, which a state only learns by exploring them. So the contract is
    -- explored again with what the last pass
    -- learned, until a pass learns nothing new; a contract whose offsets keep
    -- growing says so.
    passes hint lapses left = do
      r <- once hint lapses
      case r of
        Left e -> pure (Left e)
        Right (g, learned, learnedLapses)
          | Map.null learnedLapses, not opts.eoChains || known -> pure (Right g)
          | left <= 1 -> pure (Right g
              { gCoverage = g.gCoverage
                  { cvUntried = g.gCoverage.cvUntried <>
                      [ if Map.null learnedLapses
                          then MkUntriedNote "ties through chains of acts"
                            "the offsets by which acts start deadlines were still growing after three passes, so the last pass searched ties with what the one before had learned" 1 Nothing
                          else MkUntriedNote "ties with a deadline that lapses in a row arm"
                            "each pass over the contract found more of them, and the last one still left some out; --grid 1 tries every whole instant up to a deadline or --until" 1 Nothing ] } })
          | otherwise -> passes
              (if opts.eoChains then Map.unionWith (\ (a, b) (c, d) -> (a <> c, b <> d)) hint learned else hint)
              (Map.unionWith (<>) lapses learnedLapses) (left - 1)
          where
            known = all (\ (l, (o, f)) -> maybe False (\ (o', f') -> o `Set.isSubsetOf` o' && f `Set.isSubsetOf` f') (Map.lookup l hint)) (Map.toList learned)

-- | Per act label, the whole instants of an act's window that were not tried and at which it
-- would have brought a deadline onto one that a lapse arms, or a lapse of that, and so on: a
-- @LEST@ whose own @LEST@ arms a third deadline. The first of them is a fact about the state the
-- act is tried in, read at that state's tick ('tickRecord'); the ones behind it show only in
-- states the tick leads to, where the act may be too late to tie with them
-- (legalese/l4-ide#1651). The deadline the act brings there is its own or that of what follows
-- it, as in 'chainOffsets'. The lapses are taken from anywhere in the graph, so one from
-- another branch can cost an instant and never a tie.
lapseTies :: [ActRecord] -> [(ActRecord, (Set Rational, Set Rational))] -> Map Text (Set Rational)
lapseTies records after
  | Map.null arms = Map.empty
  | otherwise = Map.fromListWith (<>)
      [ (r.arLabel, Set.fromList missed)
      | (r, (sums, fixed)) <- after
      , let inRange t = t >= r.arClock && maybe True (t <=) r.arLimit
            armed = Set.toList (armedFrom (Set.fromList (r.arFixed <> r.arLearnedFixed) <> fixed))
            missed = [ t | t <- tiesOf inRange armed (chainOffsets (0 : r.arOffsets) (Set.toList sums)), isWhole t, Set.notMember t r.arTried ]
      , not (null missed) ]
  where
    arms = Map.fromListWith (<>) [ (d, Set.singleton h) | r <- records, (d, h) <- r.arArms, h > d ]
    armedFrom from = grow Set.empty from
    grow seen new
      | Set.null new = seen
      | otherwise =
          let next = foldMap (\ d -> Map.findWithDefault Set.empty d arms) (Set.toList new) `Set.difference` seen
          in grow (seen <> next) next

-- | By regions an act is tried where a deadline or an opening changes something, so a contract
-- that reads an instant as a value can do something else at an instant nothing tried, and the
-- graph would look complete without it (legalese/l4-ide#1645). An instant that is recorded
-- counts where a rule or a property reads the cell. Nothing is said where every whole instant
-- of every window was tried and no arrival at a later clock was dropped.
instantReadNotes :: ExploreOptions -> ReadSites -> InstantReads -> [ActRecord] -> Map Int Rational -> [UntriedNote]
instantReadNotes opts sites found records late =
  [ MkUntriedNote "the instants a rule reads"
      ("the contract " <> Text.intercalate ", and " (
          [ "reads " <> Text.intercalate ", " (map lifecyclePointWords (Set.toList found.irWords)) <> " as a value" | not (Set.null found.irWords) ]
          <> [ "records an instant in " <> Text.intercalate ", " [ "`" <> c <> "`" | c <- cells ] <> ", which a rule or a property reads" | not (null cells) ])
        <> ", and " <> tried <> ", so what happens at another instant may be missing; --grid 1 tries every whole instant up to a deadline or --until")
      (maybe 1 length places) places
  | not (Set.null found.irWords && null cells), maybe True (not . null) places ]
  where
    -- read by a rule that the contract reaches, or kept for a property ('keepCells')
    cells = Set.toList (found.irCells `Set.intersection` (found.irRecalls <> sites.rsAskedCells))
    (tried, places) = case opts.eoTime of
      Regions -> ( "an act is tried only at the instants where a deadline or an opening changes something"
                 , Just (Set.toList (Set.fromList [ r.arState | r <- records, skips r ] <> Map.keysSet late)) )
      Grid n | n > 1     -> ("an act is tried only at the multiples of " <> prettyRatio n, Nothing)
             | otherwise -> ("", Just [])
    skips r = case r.arLimit of
      Nothing -> True
      Just l  ->
        let from = ceiling r.arOpen :: Integer
            wanted = floor l - from + 1
        in wanted > fromIntegral (length [ () | t <- Set.toList r.arTried, isWhole t, t >= r.arOpen, t <= l ])

-- | For each state, what the acts that start there and after it were found to
-- do: the sums of the offsets by which they start deadlines along each path of
-- acts (every act on the path contributing its offset or nothing, and the
-- empty path 0), and the instants fixed in absolute time their positions
-- held. These are paths in the graph that was explored, not every sum of
-- every offset: an offset repeats only where the graph loops. The sums are
-- kept up to the furthest fixed instant and to 20000 values a state; the
-- second component says that more were left out.
pathPools :: Graph -> [ActRecord] -> (Map Int (Set Rational, Set Rational), Bool)
pathPools g records = go start (0 :: Int) False
  where
    bound = maximum (0 : [ f - r.arClock | r <- records, f <- r.arFixed <> r.arLearnedFixed ])
    leads = Map.fromListWith (<>) [ ((t.tnFrom, t.tnLabel), [t.tnTo]) | t <- g.gTransitions, t.tnFrom /= t.tnTo ]
    recordsAt = Map.fromListWith (<>) [ (r.arState, [r]) | r <- records ]
    start = Map.fromList [ (st.snId, (Set.singleton 0, Set.empty)) | st <- g.gStates ]
    after pools r = followPool pools (Map.findWithDefault [] (r.arState, r.arLabel) leads)
    step pools = Map.mapWithKey (\ st _ -> contribution pools st) pools
    contribution pools st =
      let rs = Map.findWithDefault [] st recordsAt
          parts = [ (Set.fromList [ y | o <- 0 : r.arOffsets, x <- Set.toList xs, let y = o + x, y <= bound ]
                    , Set.fromList r.arLearnedFixed <> fs)
                  | r <- rs, let (xs, fs) = after pools r ]
      in (Set.insert 0 (foldMap fst parts), foldMap snd parts)
    go pools n cut
      | pools' == pools = (pools, cut)
      | n > 200 = (pools, True)
      | otherwise = go capped (n + 1) (cut || trimmed)
      where
        pools' = step pools
        trimmed = any ((> 20000) . Set.size . fst) (Map.elems pools')
        capped = Map.map (\ (xs, fs) -> (Set.fromList (take 20000 (Set.toAscList xs)), fs)) pools'

-- | For each act in each state, what the acts that can FOLLOW it were found to
-- do: the paths and fixed instants of every state its edges lead to. Not the
-- other acts of the same state, which are not after it.
actPools :: Graph -> [ActRecord] -> Map Int (Set Rational, Set Rational) -> [(ActRecord, (Set Rational, Set Rational))]
actPools g records pools = [ (r, pool r) | r <- records ]
  where
    leads = Map.fromListWith (<>) [ ((t.tnFrom, t.tnLabel), [t.tnTo]) | t <- g.gTransitions, t.tnFrom /= t.tnTo ]
    pool r = followPool pools (Map.findWithDefault [] (r.arState, r.arLabel) leads)

-- | What the states an act leads to hold, taken together.
followPool :: Map Int (Set Rational, Set Rational) -> [Int] -> (Set Rational, Set Rational)
followPool pools succs = foldMap (\ st -> Map.findWithDefault (Set.empty, Set.empty) st pools) (nubOrd succs)

-- | What the acts that can follow each act were found to do, per act label.
hintsOf :: [(ActRecord, (Set Rational, Set Rational))] -> Map Text (Set Rational, Set Rational)
hintsOf after = Map.fromListWith (\ (a, b) (c, d) -> (a <> c, b <> d)) [ (r.arLabel, p) | (r, p) <- after ]

-- | The acts whose instants a tie through a chain of acts would have added to,
-- as an untried entry (none when 'eoChains' searched them), judged with what
-- the acts that can follow each one do.
chainsLeftOut :: [(ActRecord, (Set Rational, Set Rational))] -> [UntriedNote]
chainsLeftOut after =
  [ MkUntriedNote
      ("ties through chains of acts, for " <> Text.intercalate ", " (take 3 acts) <> (if length acts > 3 then ", …" else ""))
      ("an act that starts a deadline sets the limit the next act's tie must be inside, so the instants "
         <> Text.intercalate ", " (map prettyRatio (take 4 instants))
         <> (if length instants > 4 then ", …" else "")
         <> " could put a tie in reach and were not tried; --chains tries them, at the cost of a larger graph."
         <> " It does not reach a tie with an instant fixed in absolute time that the state does not count down"
         <> " (an OF anchor, running or not, or the cure a lapse will arm): --grid 1 tries every whole instant up to a deadline or --until")
      (Set.size (Set.fromList [ st | (st, _, _) <- short ]))
      (Just (nubOrd [ st | (st, _, _) <- short ]))
  | not (null short) ]
  where
    perRecord =
      [ (r.arState, r.arLabel, [ t | t <- ties, isWhole t, Set.notMember t r.arTried ])
      | (r, (sums, fixed)) <- after
      , let inRange t' = t' >= r.arClock && maybe True (t' <=) r.arLimit
            fixeds = nubOrd (r.arFixed <> r.arLearnedFixed <> Set.toList fixed <> maybeToList r.arLimit)
            ties = tiesOf inRange fixeds (chainOffsets (0 : r.arOffsets) (Set.toList sums)) ]
    short = [ r | r@(_, _, ts) <- perRecord, not (null ts) ]
    acts = nubOrd [ l | (_, l, _) <- short ]
    instants = nubOrd (sort (concatMap (\ (_, _, ts) -> ts) short))

-- | The positions the graph cannot tell apart although they may differ
-- (legalese/l4-ide#1088). A state is explored from the earliest clock it was
-- reached at, and an arrival at a later clock is taken for the same position.
-- That can lose something when a day fixed in absolute time is still ahead:
-- the two visits have different time left to it, and the later one is then a
-- different position. Named here: the states with a dropped later arrival
-- whose live deadlines had moved or already passed, where such a day, held in
-- that state or in one reachable from it, is not before the explored clock.
--
-- A day counts as one that may be fixed when the source writes the deadline or
-- opening against something, @OF …@ or @BEFORE@ ('knDated'), or when the lapse
-- of such a deadline armed it ('exArmed', counted wherever it is in the graph).
-- It errs towards naming: what an anchor names may itself move with the clock,
-- and nothing checks that anything was lost. What it does not see: a day that no
-- position of the graph holds, and an instant that was never tried.
lateClockNotes :: Graph -> Map Int (Set Rational) -> Set Rational -> Map Int Rational -> [UntriedNote]
lateClockNotes g datedAt armed late =
  [ MkUntriedNote "positions that differ only in the clock"
      ("the graph may be missing positions here, and nothing has checked whether it is: an arrival at a later clock than the one explored was taken for the same position, while a deadline or opening that may be fixed at "
         <> Text.intercalate ", " (map prettyRatio (take 4 instants)) <> (if length instants > 4 then ", …" else "")
         <> " was still ahead at the clock explored; --grid 1 with --until keeps them apart")
      (length ahead)
      (Just [ j | (j, _) <- aheadAt ])
  | not (null ahead) ]
  where
    aheadAt = [ (j, fs) | (j, c) <- Map.toList late
                        , let fs = Set.filter (>= c) (armed <> Map.findWithDefault Set.empty j reachable)
                        , not (Set.null fs) ]
    ahead = map snd aheadAt
    instants = Set.toAscList (Set.unions ahead)
    -- per state, the dated instants held there or anywhere after it
    reachable = close datedAt
    close m =
      let m' = foldl' (\ acc t -> Map.insertWith Set.union t.tnFrom (Map.findWithDefault Set.empty t.tnTo acc) acc) m g.gTransitions
      in if m' == m then m else close m'

noteDated :: Explorer -> Int -> KeyNotes -> IO ()
noteDated ex j notes = modifyIORef' ex.exDated (Map.insertWith Set.union j (Set.fromList notes.knDated))

-- | Two positions of a part that can be ended may read the same and still differ in
-- what an ending keeps, and what an ending drops is not told from what goes on
-- ('carryBreach'). So such a position is not explored, and that is said.
endingNotFollowed :: Text
endingNotFollowed = "an UNTIL or EXPIRES can end a part of the contract here, and l4 explore does not follow that yet; l4 run and l4 lts do"

-- | One exploration, with the hint its 'Explorer' carries.
exploreWith :: Explorer -> IO (Either Text Graph)
exploreWith ex = do
  let opts = ex.exOptions
      outset = if null ex.exStart.stHistory then "at its outset" else "after its history"
  mpos <- historyPosition ex
  case mpos of
    Nothing -> pure (Left ("the contract produced no result " <> outset))
    Just (pos0, passed) -> case pos0.posResidual of
      Nothing -> pure (Left ("the contract could not be run " <> outset <> ": " <> standingText pos0.posResult))
      Just v | canBeEnded v -> pure (Left endingNotFollowed)
      Just _
        | Just o <- ex.exStart.stFrom, Just t <- o.toNow, Just c <- historyClock passed, t < c ->
            pure (Left ("--now " <> prettyRatio t <> " is before the history's last instant, " <> prettyRatio c
              <> ", and time does not run backwards"))
      Just _
        | Just u <- opts.eoUntil, pos0.posClock > u ->
            pure (Left ("--until " <> prettyRatio u <> " is before " <> (if null ex.exStart.stHistory then "the outset" else "the end of the history") <> " at " <> prettyRatio pos0.posClock
              <> ", so no act could fire and every property would hold of the one state"))
      Just _ -> do
        (key0, notes0) <- stateKey ex ex.exStart.stHistory pos0
        modifyIORef' ex.exHeld (Map.insert 0 notes0.knHeld)
        noteDated ex 0 notes0
        let node0 = MkNode {ndId = 0, ndDepth = 0, ndEvents = [], ndPos = pos0, ndRe = False}
            acc0 = noteKey key0 notes0 MkAccum
              { acSeen = Map.singleton key0 0
              , acNodes = [stateNode 0 0 [] key0 pos0]
              , acNext = 1
              , acEdges = Set.empty
              , acEdgeList = []
              , acEdgeEvents = Map.empty
              , acEdgeInfo = Map.empty
              , acQueue = Seq.singleton node0
              , acPassedAt = Map.empty
              , acFiredAt = Map.empty
              , acBeyondAt = Map.empty
              , acDepthCutIds = Set.empty
              , acCutFrom = Set.empty
              , acCutKeys = Set.empty
              , acUntriedAt = Map.empty
              , acRefused = []
              , acRefusedSeen = Set.empty
              , acDropped = Set.empty
              , acMerged = Set.empty
              , acMergedKeys = Set.empty
              , acUnspell = 0
              , acByForm = Set.empty
              , acInstants = mempty
              , acBest = Map.singleton 0 pos0.posClock
              }
        acc <- loop ex acc0
        from <- for ex.exStart.stFrom \ _ -> fromNote ex pos0 passed
        let g = finish ex acc
        pure (Right g {gCoverage = g.gCoverage {cvFrom = from}})

-- | Replay a path of events from a start, afresh, with nothing the
-- exploration computed: what a counterexample is held to before it is
-- printed ("L4.Lts.Explore.Check"; spec §6.3, "replay every counterexample
-- on the evaluator before printing it"). The events are those of a
-- 'StateNode''s 'snPath', or that path and one edge's event after it. Afresh
-- includes the imports: each replay is one directive, which the evaluator
-- runs over its own copy of the imports' heap
-- ('L4.EvaluateLazy.freshImportsHeap'), as it does the exploration's replays.
replayPath :: Rig -> Start -> [Expr Resolved] -> IO (Maybe Position)
replayPath rig start path = do
  let events = start.stHistory <> path
      directive = Contract emptyAnno start.stContract (startExpr start) events
      MkModule a uri (MkSection sa sn saka sg decls) = withoutDirectives rig.rigModule
      rig' = rig {rigModule = MkModule a uri (MkSection sa sn saka sg (decls <> [Directive emptyAnno directive]))}
  position rig' MkTrace {trDirective = directive, trContract = start.stContract, trStart = startExpr start, trEvents = events}

-- | The position a path of events leads to, as the exploration holds it: each
-- event replayed from the start, and what a breach on the way left standing
-- carried from one position to the next ('carryBreach'). Unlike 'replayPath',
-- which is the evaluator's own answer for the whole path and nothing more, this
-- is what a state's key is made of, so it is what a test that recomputes a
-- state's key from its path must use.
positionAlong :: Explorer -> [Expr Resolved] -> IO (Maybe Position)
positionAlong ex events = do
  start <- fmap fst <$> historyPosition ex
  go [] events start
  where
    go _ _ Nothing = pure Nothing
    go _ [] mpos = pure mpos
    go done (e : es) (Just parent) = do
      let done' = done <> [e]
          (rig, tr) = rigFor ex done'
      position rig tr >>= \ case
        Nothing    -> pure Nothing
        Just child -> carryBreach ex.exClosed parent child >>= go done' es . Just

-- | The position the start's history leaves, as the exploration holds it: the
-- outset, then each event of the history replayed in turn with what a breach
-- on the way left standing carried ('carryBreach'), as 'positionAlong' carries
-- it along a path. With no history it is the outset. Beside it, what each
-- event did, for 'fromNote'.
--
-- The events are replayed in the order the run takes them ('historyInRunOrder'):
-- the run puts a @#TRACE@'s events in time order before it looks at any, so an
-- event written after one it is earlier than is looked at first, and its place
-- in the replay is its place in the run. Each step carries its event's place as
-- written (legalese/l4-ide#1348).
historyPosition :: Explorer -> IO (Maybe (Position, [HistoryStep]))
historyPosition ex = do
  let (rig0, tr0) = rigForEvents ex []
  position rig0 tr0 >>= \ case
    Nothing -> pure Nothing
    Just p0 -> do
      outset <- outsetPosition ex.exClosed p0
      go [] [] outset =<< historyInRunOrder ex
  where
    go _ steps pos [] = pure (Just (pos, reverse steps))
    go done steps parent ((i, e) : es) = do
      let (rig, tr) = rigForEvents ex done
      (taken, mchild) <- stepEvent ex.exClosed rig tr parent e
      case mchild of
        Nothing -> pure Nothing
        Just child -> do
          carried <- carryBreach ex.exClosed parent child
          go (done <> [e]) (MkHistoryStep i e parent.posClock carried.posClock taken (endedAt parent) : steps) carried es
    -- a contract that has ended before the event takes nothing more, whatever
    -- the steps say: the evaluator can still log a match by the alternative an
    -- ROR has already decided against (a breach with a part still waiting,
    -- carried or unread, has not ended: 'carryBreach')
    endedAt pos = case pos.posResidual of
      Just ValFulfilled -> Just "the contract was already fulfilled"
      Just (ValBreached _) | null pos.posPending, null pos.posUnread -> Just "the contract was already in breach, with nothing still owed"
      _ -> Nothing

-- | The events of the history with the place each is written at, in the order
-- the run takes them: 'eventsInRunOrder', the order the evaluator puts a
-- @#TRACE@'s events in, placed by what each time is as the run places it
-- ('placementsOf'). A dated trace's events are numbers by now, and
-- 'resolveStart' has refused them unless they are in date order, which this order
-- leaves as it is.
historyInRunOrder :: Explorer -> IO [(Int, Expr Resolved)]
historyInRunOrder ex = do
  let written = zip [1 ..] ex.exStart.stHistory
  placed <- placementsOf ex.exClosed (startExpr ex.exStart) ex.exStart.stHistory
  pure (eventsInRunOrder (zip placed written))

-- | One event of a history, replayed: its place, the event, the clock before
-- and after, and the steps it caused.
data HistoryStep = MkHistoryStep !Int !(Expr Resolved) !Rational !Rational ![DeonticStep] !(Maybe Text)

-- | The clock the history's last event left, before a @--now@: what @--now@
-- may not be earlier than.
historyClock :: [HistoryStep] -> Maybe Rational
historyClock steps = case reverse steps of
  [] -> Nothing
  MkHistoryStep _ (App _ f [_]) before _ _ _ : _ | getUnique f == TypeCheck.waitUntilUnique -> Just before
  MkHistoryStep _ _ _ after _ _ : _ -> Just after

-- | What the coverage line says about a history: the clock it left, its
-- events that no obligation took, and the deadlines due at that clock.
fromNote :: Explorer -> Position -> [HistoryStep] -> IO FromNote
fromNote ex pos0 steps = do
  deadlines <- liveDeadlines ex pos0
  passed <- eventsNotTaken ex steps
  pure MkFromNote
    { fnClock = pos0.posClock
    , fnPassed = passed
    , fnDue = [ (d, Text.unwords [bearerWord live.lnBearer, modalWord live.lnModal, live.lnAction])
              | (raw, Just (Right d)) <- deadlines, d <= pos0.posClock
              , let live = renderLive pos0.posContext raw ]
    }

-- | The coverage line's words for the events of a history that no obligation
-- took: @HISTORY EVENTS PASSED OVER 1: event 3, `…` (why)@. @l4 run@'s note
-- says them in the same words (legalese/l4-ide#1232).
passedOverText :: [PassedEvent] -> Text
passedOverText ps = "HISTORY EVENTS PASSED OVER " <> textShow (length ps) <> ": "
  <> Text.intercalate "; " [ "event " <> textShow p.peIndex <> ", `" <> p.peEvent <> "` (" <> p.peWhy <> ")" | p <- ps ]

-- | The events of a history that no obligation took, as each event's own replay
-- judges them: the candidates. A replay that ends at an event cannot see an
-- event that a later one hands on (legalese/l4-ide#1206), so 'eventsNotTaken'
-- checks them against the whole history.
passedEvents :: [HistoryStep] -> [PassedEvent]
passedEvents = mapMaybe passed
  where
    passed (MkHistoryStep i e _ _ taken ended) = case e of
      Event {}
        | Just why <- ended -> Just (MkPassedEvent i (oneLine (prettyLayout e)) why PassedEnded [])
        | any matched taken -> Nothing
        | otherwise ->
            let (why, kind) = whyPassed taken
            in Just (MkPassedEvent i (oneLine (prettyLayout e)) why kind (looksOf taken))
      _ -> Nothing
    matched s = case s.dsOutcome of
      Matched _ -> True
      _         -> False
    whyPassed taken
      | o : _ <- [ o | EarlyAct o <- map (.dsOutcome) taken ] =
          ("it came before its window opened, at " <> prettyRatio o <> ", so it counts for nothing", PassedEarly)
      | any lapse taken = ("no obligation took it; it only moved the clock past a deadline", PassedLate)
      | otherwise = ("no obligation took it", PassedPlain)
    lapse s = case s.dsOutcome of
      Expired _ _     -> True
      JoinExpired _ _ -> True
      _               -> False
    -- each obligation that looked at the event, once, and what it made of it
    looksOf taken =
      let looks = foldl' (\ acc x -> if x `elem` acc then acc else acc <> [x]) []
            [ (s.dsNorm, w) | s <- taken, Just w <- [lookWord s.dsOutcome] ]
          howMany w = length [ () | (_, w') <- looks, w' == w ]
      in [ textShow n <> (if n == 1 then " obligation " else " obligations ") <> w
         | w <- nubOrd (map snd looks), let n = howMany w ]
    lookWord = \ case
      PartyMismatch  -> Just "for another party"
      ActionMismatch -> Just "wanting another action"
      GuardFailed    -> Just "whose guard was false"
      _              -> Nothing

-- | The events of a history that no obligation took, judged on the whole
-- history (legalese/l4-ide#1206), and the one function both @l4 explore
-- --from-trace@ and @l4 run@'s note read them from.
--
-- An event is judged by the steps it caused when it was replayed, which is
-- the candidate list 'passedEvents' makes, and no replay that ends at an
-- event holds a later hand-off: a barrier's @LEST@ is handed an event past
-- the barrier's deadline when a later member's event arms it, and the matched
-- step is logged with the later event's. So each candidate that is named for
-- no obligation having taken it, or for a late act that another obligation
-- turned away, is checked by replaying the whole history without it: it was
-- taken if the matches of the history (the place of the norm, how it was
-- routed, the instant) are not the same. An event after the end took nothing
-- and comes out of the history first; then the later candidates
-- go first and each one that was not taken is left out of the history the
-- next is checked against, so that of two identical submissions, one of which
-- took, the later is the one named. A history that cannot be replayed
-- without the event leaves it named: the note says no more than it knows.
eventsNotTaken :: Explorer -> [HistoryStep] -> IO [PassedEvent]
eventsNotTaken ex steps = case passedEvents steps of
  [] -> pure []
  candidates -> do
    -- an event after the end took nothing: they come out of the history first,
    -- so that they cannot stand in for the event that did take. An early act is
    -- not one of them: a later hand-off can take it
    let inert = [ p.peIndex | p <- candidates, p.peKind == PassedEnded ]
    start <- if null inert then pure Nothing else historyPosition (leaving inert)
    let (left0, base0) = case start of
          Just (_, hs) -> (inert, matchesOf hs)
          Nothing      -> ([], matchesOf steps)
    (_, _, notTaken) <- foldM check (left0, base0, []) (reverse candidates)
    pure (sortOn (.peIndex) [ p | p <- candidates, not (checkable p) || p.peIndex `elem` notTaken ])
  where
    checkable p = p.peKind `elem` [PassedPlain, PassedLate]
    history = zip [1 :: Int ..] ex.exStart.stHistory
    leaving idxs = ex {exStart = ex.exStart {stHistory = [ e | (i, e) <- history, i `notElem` idxs ]}}
    -- the indices left out so far, what the history without them took, and the
    -- candidates found not taken
    check (left, base, notTaken) p
      | not (checkable p) = pure (left, base, notTaken)
      | otherwise = historyPosition (leaving (p.peIndex : left)) >>= \ case
          Just (_, alone)
            | matchesOf alone == base -> pure (p.peIndex : left, base, p.peIndex : notTaken)
            | otherwise               -> pure (left, base, notTaken)
          -- cannot be replayed without it: named, as before
          Nothing -> pure (left, base, p.peIndex : notTaken)
    -- what the history's events took: the place of the norm in the source, how
    -- it was routed, and the instant of the event. Not the activation: a late
    -- act that takes nothing can still change which use of a rule is entered first
    matchesOf hs =
      [ (k.nkSite, b, fmap (.ekStamp) s.dsEvent)
      | MkHistoryStep _ _ _ _ taken _ <- hs, s <- taken, Matched b <- [s.dsOutcome], Just k <- [s.dsNorm] ]

-- | The events of a @#TRACE@'s history that no obligation took, as
-- @l4 explore --from-trace@ lists them on its coverage line ('fromNote'), and
-- nothing else of the exploration: the history is replayed, one event at a
-- time, and no state beyond it is searched (legalese/l4-ide#1232). 'Nothing'
-- when the history cannot be replayed, and for a module that reads the norm
-- log: the replay cannot answer a read, so it takes nothing, and every event
-- would be named as one that no obligation took, with a pointer to
-- @l4 explore@, which refuses such a module ('readsNormLogRefusal'; found by
-- another session's use of #893, 2026-12-27). The caller says so instead
-- ('passedOverUncheckedNote').
historyPassedOver :: ExploreOptions -> ReadSites -> Rig -> Start -> IO (Maybe [PassedEvent])
historyPassedOver opts sites rig start
  | sites.rsReadsNormLog = pure Nothing
  | otherwise = do
      ex <- newExplorer opts sites rig start
      historyPosition ex >>= \ case
        Nothing         -> pure Nothing
        Just (_, steps) -> Just <$> eventsNotTaken ex steps

-- | What @l4 run@ says under a @FULFILLED@ trace that has an event, in place of
-- the note on events passed over, when the module reads the norm log: that the
-- check was not made. Without it a contract that reads would be silent about an
-- event that nothing took, as one that reads nothing is not.
passedOverUncheckedNote :: Text
passedOverUncheckedNote = Text.unwords
  [ "Events passed over are not checked for a contract that reads the norm log:"
  , "the replay that finds them cannot answer a read."
  , "This note changes neither the result nor the exit status."
  ]

loop :: Explorer -> Accum -> IO Accum
loop ex acc = case acc.acQueue of
  Empty -> pure acc
  node :<| rest
    | node.ndDepth >= ex.exOptions.eoMaxDepth -> do
        -- a state at the bound with no candidate at all (FULFILLED, say)
        -- has nothing the bound kept from it: it is terminal, not cut.
        -- Listing the candidates replays nothing, so asking costs nothing.
        let (rig, tr) = rigFor ex node.ndEvents
        cands <- candidatesWith ex.exClosed rig tr node.ndPos
        loop ex if null cands && null node.ndPos.posUnread
          then terminal node acc {acQueue = rest}
          else acc {acQueue = rest, acDepthCutIds = Set.insert node.ndId acc.acDepthCutIds}
    | otherwise -> do
        tried <- expand ex node
        acc' <- foldM (record ex node) acc {acQueue = rest} tried
        let fired = not (null [ () | TriedEdge {} <- tried ])
            blocked = not (null [ () | t <- tried, isBlocked t ])
            -- what this visit found, merged into what the state's earlier
            -- visits found: a pass-over counts once per state and act, and
            -- only if no instant of any visit took the act; an untried
            -- candidate and a refusal once per state and reason
            firedHere = Set.fromList [ l | TriedEdge l _ _ _ _ <- tried ]
            passedHere = Set.fromList [ l | TriedPassed l _ <- tried ]
            -- once per state and label, whatever the clock of the visit
            untriedHere = Map.map nubOrd (Map.fromListWith (flip (<>)) [ ((node.ndId, l), [why]) | TriedUntried l why <- tried ])
            newRefused = [ r | r <- nubOrdOn refusalKey [ r | TriedRefused r <- tried ], not (Set.member (node.ndId, refusalKey r) acc'.acRefusedSeen) ]
            beyondHere = length (nubOrd [ l | TriedBeyond l <- tried ])
            acc'' = acc'
              { acBeyondAt = Map.insertWith max node.ndId beyondHere acc'.acBeyondAt
              , acFiredAt = Map.insertWith Set.union node.ndId firedHere acc'.acFiredAt
              , acPassedAt = Map.insertWith Set.union node.ndId passedHere acc'.acPassedAt
              , acUntriedAt = Map.unionWith mergeReasons untriedHere acc'.acUntriedAt
              , acRefused = foldl' mergeRefusal acc'.acRefused newRefused
              , acRefusedSeen = acc'.acRefusedSeen <> Set.fromList [ (node.ndId, refusalKey r) | r <- newRefused ]
              }
        -- a state is terminal by its first visit; a second one, at an earlier
        -- clock, adds edges and states and leaves that standing
        loop ex if node.ndRe || fired || blocked then acc'' else terminal node acc''
  where
    isBlocked = \ case
      TriedUntried {} -> True
      TriedBeyond {}  -> True
      TriedRefused {} -> True
      _               -> False
    -- the one self-loop of §4.6, and the mark on the state
    terminal node a = (addEdge a Nothing Nothing (MkTransition node.ndId "terminal" node.ndId EdgeTerminal))
      { acNodes = map (\ s -> if s.snId == node.ndId then s {snTerminal = True} else s) a.acNodes }

refusalKey :: Refusal -> (Text, Text, Maybe Text, Text)
refusalKey r = (r.rfVariable, r.rfObligation, r.rfConstructor, r.rfReason)

mergeRefusal :: [Refusal] -> Refusal -> [Refusal]
mergeRefusal rs r = case break ((== refusalKey r) . refusalKey) rs of
  (before, hit : after) -> before <> [hit {rfStates = hit.rfStates + 1}] <> after
  (_, [])               -> rs <> [r {rfStates = 1}]

-- | Fold one try into the graph.
record :: Explorer -> Node -> Accum -> Tried -> IO Accum
record ex node acc = \ case
  TriedEdge label kind event pos' info -> do
    (key, notes) <- stateKey ex (ex.exStart.stHistory <> node.ndEvents <> [event]) pos'
    case Map.lookup key acc.acSeen of
      Just j -> do
        let acc1 = addEdge (noteKey key notes acc) (Just event) info (MkTransition node.ndId label j kind)
            earlier = maybe False (pos'.posClock <) (Map.lookup j acc.acBest)
        -- an arrival at a later clock is dropped here. Where a deadline has
        -- moved since the visit explored, or has passed, the two can differ
        -- ('lateClockNotes')
        noteDated ex j notes
        held <- Map.findWithDefault [] j <$> readIORef ex.exHeld
        case Map.lookup j acc.acBest of
          Just c | pos'.posClock > c, notes.knHeld /= held || notes.knPassed ->
            modifyIORef' ex.exLate (Map.insert j c)
          _ -> pure ()
        when earlier $ modifyIORef' ex.exHeld (Map.insert j notes.knHeld)
        pure if not earlier then acc1
          else if node.ndDepth + 1 < ex.exOptions.eoMaxDepth
            then acc1
              { acBest = Map.insert j pos'.posClock acc.acBest
              , acQueue = acc.acQueue :|> MkNode {ndId = j, ndDepth = node.ndDepth + 1, ndEvents = node.ndEvents <> [event], ndPos = pos', ndRe = True} }
            -- the earlier clock allows more than the later one did, and the bound
            -- keeps it from being explored: a state at the bound with something
            -- left to try ('finish' leaves out the ones that were terminal)
            else acc1 {acDepthCutIds = Set.insert j acc1.acDepthCutIds}
      Nothing
        | Map.size acc.acSeen >= ex.exOptions.eoMaxStates ->
            pure acc {acCutKeys = Set.insert key acc.acCutKeys, acCutFrom = Set.insert node.ndId acc.acCutFrom}
        | otherwise -> do
            let j = acc.acNext
                events = node.ndEvents <> [event]
                new = MkNode {ndId = j, ndDepth = node.ndDepth + 1, ndEvents = events, ndPos = pos', ndRe = False}
            modifyIORef' ex.exHeld (Map.insert j notes.knHeld)
            noteDated ex j notes
            pure $ addEdge (noteKey key notes acc
              { acSeen = Map.insert key j acc.acSeen
              , acBest = Map.insert j pos'.posClock acc.acBest
              , acNodes = stateNode j (node.ndDepth + 1) events key pos' : acc.acNodes
              , acNext = j + 1
              , acQueue = acc.acQueue :|> new
              }) (Just event) info (MkTransition node.ndId label j kind)
  TriedStats st -> pure acc {acInstants = acc.acInstants <> st}
  _ -> pure acc

-- | An edge, once; the event it was first taken by is kept beside it.
addEdge :: Accum -> Maybe (Expr Resolved) -> Maybe EdgeInfo -> Transition -> Accum
addEdge acc mevent minfo t
  | Set.member k acc.acEdges = acc {acEdgeInfo = info}
  | otherwise = acc
      { acEdges = Set.insert k acc.acEdges
      , acEdgeList = t : acc.acEdgeList
      , acEdgeEvents = maybe acc.acEdgeEvents (\ e -> Map.insert k e acc.acEdgeEvents) mevent
      , acEdgeInfo = info
      }
  where
    k = (t.tnFrom, t.tnLabel, t.tnTo)
    info = maybe acc.acEdgeInfo (\ i -> Map.insertWith (\ new old -> mergeInfo old new) k i acc.acEdgeInfo) minfo

noteKey :: StateKey -> KeyNotes -> Accum -> Accum
noteKey key n acc = acc
  { acDropped = acc.acDropped <> Set.fromList n.knDropped
  , acMerged = acc.acMerged <> Set.fromList n.knMergedByName
  , acMergedKeys = if null n.knMergedByName then acc.acMergedKeys else Set.insert key acc.acMergedKeys
  , acUnspell = acc.acUnspell + n.knUnspellable
  , acByForm = acc.acByForm <> Set.fromList n.knAnswersByForm
  }

stateNode :: Int -> Int -> [Expr Resolved] -> StateKey -> Position -> StateNode
stateNode i depth events key pos = MkStateNode
  { snId = i
  , snDepth = depth
  , snEvents = map (oneLine . prettyLayout) events
  , snPath = events
  , snStore = pos.posResult.ledger
  , snResidual = key.skResidual
  , snLedger = key.skLedger
  , snClock = pos.posClock
  , snTerminal = False
  , snBlame = blamedBy pos
  , snUnread = map unreadLine pos.posUnread
  , snVerdict = breachVerdictOf pos
  }

finish :: Explorer -> Accum -> Graph
finish ex acc = MkGraph
  { gStart = ex.exStart
  , gStates = reverse acc.acNodes
  , gTransitions = reverse acc.acEdgeList
  , gEdgeEvents = acc.acEdgeEvents
  , gEdgeInfo = acc.acEdgeInfo
  , gKept = Map.map (|| ex.exSites.rsTimeScoped) ex.exSites.rsCells
  , gCoverage = MkCoverage
      { cvStates = Map.size acc.acSeen
      , cvTransitions = Set.size acc.acEdges
      , cvStops = [ StopDepth ex.exOptions.eoMaxDepth depthCut | depthCut > 0 ]
               <> [ StopStates ex.exOptions.eoMaxStates (Set.size acc.acCutKeys) | not (Set.null acc.acCutKeys) ]
      , cvRefused = acc.acRefused
      , cvUntried = [ MkUntriedNote what why n (Just (nubOrd ids))
                    | ((what, why), (n, ids)) <- Map.toList (Map.fromListWith (\ (a, as) (b, bs) -> (a + b, as <> bs)) [ ((l, why'), (1 :: Int, [i])) | ((i, l), whys) <- Map.toList acc.acUntriedAt, why' <- whys ]) ]
                 <> [ MkUntriedNote "positions that differ only in what a name stands for"
                        ("what " <> Text.intercalate ", " [ "`" <> n <> "`" | n <- Set.toList acc.acMerged ]
                           <> " holds could not be compared in full (it is handed on or built up more than " <> textShow depthLimit <> " links deep, or it is a breach, an environment, a recorded part that is worked out later, or a heap address, which have no text that two runs agree on), so positions that differ in it were taken for one state and the graph may be missing positions")
                        (Set.size acc.acMergedKeys)
                        (Just [ i | k <- Set.toList acc.acMergedKeys, Just i <- [Map.lookup k acc.acSeen] ])
                    | not (Set.null acc.acMerged) ]
      , cvPassedOver = sum [ Set.size (ps `Set.difference` Map.findWithDefault Set.empty i acc.acFiredAt) | (i, ps) <- Map.toList acc.acPassedAt ]
      , cvDropped = Set.toList acc.acDropped
      , cvTime = timeText ex.exOptions
      , cvBeyondClock = sum (Map.elems acc.acBeyondAt)
      , cvMergedByName = Set.toList acc.acMerged
      , cvUnspellable = acc.acUnspell
      , cvAnswersByForm = Set.toList acc.acByForm
      , cvInstants = acc.acInstants
      , cvFrom = Nothing
      }
  , gOpenAt = Map.fromListWith (\ a b -> a <> "; " <> b) $
      [ (i, "the depth bound left it unexpanded") | i <- Set.toList (acc.acDepthCutIds `Set.difference` terminals) ]
      <> [ (i, "the state bound kept a successor out") | i <- Set.toList acc.acCutFrom ]
      <> [ (i, "a tick past the clock bound was not taken") | (i, n) <- Map.toList acc.acBeyondAt, n > 0 ]
      <> [ (i, "an act was refused") | (i, _) <- Set.toList acc.acRefusedSeen ]
  }
  where
    terminals = Set.fromList [ st.snId | st <- acc.acNodes, st.snTerminal ]
    -- a state that was cut and then found to be terminal had nothing left to try
    depthCut = Set.size (acc.acDepthCutIds `Set.difference` Set.fromList [ st.snId | st <- acc.acNodes, st.snTerminal ])

-- | The reasons two visits of one state left under one label. A reason that
-- differs only in its numbers from another (the shortfall of the instant cap,
-- the fraction a window holds) is the same reason, and the one with the larger
-- numbers is kept: whichever visit was first, the advice is then the one that
-- clears the state wherever it was reached. The earlier clock's window is not
-- always the wider (a relative deadline shifts it), so "the latest visit" is not
-- the one that says the most.
mergeReasons :: [Text] -> [Text] -> [Text]
mergeReasons new old = Map.elems (Map.fromListWith larger [ (shape r, r) | r <- new <> old ])
  where
    -- a number is its digits and a minus sign directly before them: below 0 an
    -- instant is negative, and (-3.5) is the same reason as (1.5)
    shape r = Text.pack (squash (Text.unpack r))
    squash ('-' : c : rest) | isDigit c = '#' : squash (dropWhile isDigit rest)
    squash (c : rest)
      | isDigit c = '#' : squash (dropWhile isDigit rest)
      | otherwise = c : squash rest
    squash [] = []
    numbers r = [ read n :: Integer | n <- words (map (\ c -> if isDigit c then c else ' ') (Text.unpack r)) ]
    larger a b = if numbers a >= numbers b then a else b

timeText :: ExploreOptions -> Text
timeText opts = Text.concat
  [ case opts.eoTime of
      Regions -> "time by regions (whole instants: the last event, the deadline, window openings, the ties between a deadline an act starts and one already live, and one between each; the clock is not in the state)"
      Grid n  -> "time on a grid of " <> prettyRatio n <> " (the clock is in the state)"
  , maybe "" (\ u -> ", clock bounded at " <> prettyRatio u) opts.eoUntil
  ]

-- | Every try at one position: each candidate the what-if lists, with the
-- set of a variable's acts enumerated and each act fired at each instant.
expand :: Explorer -> Node -> IO [Tried]
expand ex node = do
  let (rig, tr) = rigFor ex node.ndEvents
      whole = node.ndPos
  (lasting, brief) <- pendingFor rig tr whole
  -- what the acts and the ticks of later instants are chosen from: a duty that
  -- is over by then has no part in it
  let pos = whole {posPending = lasting}
  cands <- candidatesWith ex.exClosed rig tr pos
  deadlines <- liveDeadlines ex pos
  -- every live obligation, in the order the what-if made its candidates from
  -- them ('candidatesWith'): an act's candidate carries its obligation's place
  -- in this list, and the 'LiveNorm' is only a check on it
  let lives :: [(LiveNorm, (RawObligation NF, Maybe (Either Text Rational)))]
      lives = [ (renderLive pos.posContext raw, (raw, due)) | (raw, due) <- deadlines ]
      known = nubOrd [ d | (_, Just (Right d)) <- deadlines ]
      -- Two uses of one rule render to one LiveNorm (one place in the source, one
      -- bearer as written), so an obligation is not found again by its LiveNorm:
      -- a lookup by it gave the second party the first party's acts
      -- (legalese/l4-ide#1170). The candidate carries the place of its obligation
      -- among the live ones, which is the place in 'lives'; the rendering is only
      -- checked, so that a mismatch is named, and never pairs the wrong
      -- obligation. The place is returned with the obligation: what is left out
      -- of the act's own "others" is that obligation, and not every one that
      -- renders as it does
      rawFor cand live = case cand.cdObligation of
        Just ix | ((l, r) : _) <- drop ix lives, l == live -> Just (ix, r)
        _ -> Nothing
      -- every deadline this visit offers a tick for, for the tick that is first
      -- (a deadline the exploration could not read has none: 'NoTick')
      offeredTicks = [ d | MkCandidate {cdKind = TickPast d _} <- cands ]
      -- the stamp that reveals deadline d: one unit past it, or, on a grid,
      -- the next point of the grid past it
      -- (never earlier than the clock: a deadline the clock has already passed
      -- is revealed by an event at the clock, and a tick that ran time
      -- backwards reached positions no run of the contract reaches)
      tickTime d = max pos.posClock case ex.exOptions.eoTime of
        Regions -> tickPast known d
        Grid n  -> (fromInteger (floor (d / n)) + 1) * n
      retimed d cand = cand {cdHypothetical = Right (Tick (tickTime d))}
      run label kind cand = runWith (\ hyp steps -> edgeInfoOf (listToMaybe (sort offeredTicks)) cand hyp steps) label kind cand
      runWith info label kind cand = do
        (outcome, mpos) <- tryCandidateFrom rig tr pos cand
        case outcome.ocVerdict of
          Untried why  -> pure (TriedUntried label why)
          PassedOver r -> pure (TriedPassed label (case r of TooEarly open -> Just open; _ -> Nothing))
          _ -> case (cand.cdHypothetical, mpos) of
            -- what a breach leaves standing is carried to the position it leads to
            (Right _, Just pos') | maybe False canBeEnded pos'.posResidual -> pure (TriedUntried label endingNotFollowed)
            (Right hyp, Just pos') | isJust pos'.posResidual -> do
              carried <- carryBreach ex.exClosed whole pos'
              pure (TriedEdge label kind (hypotheticalExpr hyp) carried (info hyp outcome.ocSteps))
            _ -> pure (TriedUntried label "the replay produced no position")
      -- a tick, and the instants a lapse it reveals arms (see 'tickRecord')
      tick label d cand = case cand.cdHypothetical of
        Right (Tick t) | Just u <- ex.exOptions.eoUntil, t > u -> pure ([TriedBeyond label], [])
        Right (Tick t) -> do
          r <- run label EdgeTick cand
          armed <- case r of
            TriedEdge _ _ _ pos' _ | Regions <- ex.exOptions.eoTime -> tickRecord label d t pos'
            _ -> pure []
          pure ([r], armed)
        _ -> (\ r -> ([r], [])) <$> run label EdgeTick cand
      -- A deadline started by a LAPSE (a LEST that arms a cure) is not started
      -- by an act, so the act that led here never saw it move; it is read here,
      -- at the tick that revealed the lapse, as an act's successor is read, and
      -- kept as the offsets (relative to the deadline that lapsed, which the
      -- act's own offset already reaches) and fixed instants that the paths
      -- through this state carry ('pathPools'). The instants a lapse arms are
      -- also returned, because they are a fact about THIS state that the acts
      -- tried in it have to be tied with, whichever way the lapsed deadline
      -- came to be: to them it is a deadline already running, and so fixed. An
      -- act that starts a deadline of 3 at 5 puts it on a cure armed at 8 by a
      -- deadline fixed at 6, and only the tick (6 and the cure's 2) says 8 is
      -- there. The acts before this state learn it from their own state's tick,
      -- where the same deadline is running, or, if the lapsed deadline is one
      -- they started, as an offset from it.
      tickRecord label d t pos' = do
        before <- thresholdsOf ex pos
        after <- thresholdsOf ex pos'
        -- a deadline that was running before the tick keeps its instant across it, so
        -- one at the same place at ANOTHER instant is a use armed by the lapse (a rule
        -- that comes back on a miss, or a second use of a rule), not the one that
        -- lapsed. Each deadline before the tick accounts for at most one after it, by
        -- place, bearer, kind and instant; 'heldNth' is not looked at, because a later
        -- use that ran across the tick is numbered from 0 once an earlier use lapses
        -- (legalese/l4-ide#1194)
        let new = unaccountedFor before [ h | h <- after, h.heldKind == HeldDeadline ]
            -- one that a lapse armed and that the lapsing event measured already counts from the lapse
            fixedHere n = case (dueMoves n, n.lnDue) of
              (Nothing, UnforcedDeadline _ _) -> True
              (moves', _)                     -> moves' == Just False
        modifyIORef' ex.exRecords (MkActRecord
          { arState = node.ndId, arLabel = label, arClock = t, arLimit = Just t
          , arTried = Set.singleton t, arFixed = []
          , arOffsets = [ h.heldAt - d | h <- new, dueMoves h.heldNorm /= Just False ]
          , arLearnedFixed = [ h.heldAt | h <- new, fixedHere h.heldNorm ]
          , arArms = [ (d, h.heldAt) | h <- new ], arOpen = t } :)
        -- what the lapse of a fixed deadline arms is fixed too ('lateClockNotes')
        datedHere <- Map.findWithDefault Set.empty node.ndId <$> readIORef ex.exDated
        armedSoFar <- readIORef ex.exArmed
        when (Set.member d datedHere || Set.member d armedSoFar) $
          modifyIORef' ex.exArmed (<> Set.fromList [ h.heldAt | h <- new ])
        pure [ h.heldAt | h <- new ]
      tickMove cand = case cand.cdKind of
        TickPast d _ -> let cand' = retimed d cand in tick (tickLabel cand' d) d cand'
        -- the what-if read the deadline with the exploration's own reader
        -- ('candidatesWith', 'liveDeadlines'), so one it could not read is not
        -- known here either; before smucclaw/l4-ide#1107 the two read differently, and a
        -- NoTick whose anchor this module could work out was turned into a
        -- tick here
        NoTick live -> pure ([TriedUntried ("time runs out on " <> live.lnAction) (either id (const "") cand.cdHypothetical)], [])
        ActBy _ -> pure ([], [])
      -- the acts of one obligation, each tried at the instants 'fire' says
      actsBy cand live raw mkFire = do
        eparty <- candidateParty ex.exClosed ex.exClosed.clReads pos.posReplayScope raw
        acts <- actsOf ex pos raw cand
        case (eparty, acts) of
          (Left why, _) -> pure [TriedUntried live.lnAction why]
          (Right party, Left why) -> pure [TriedUntried (obligationText party raw) why]
          (Right party, Right (actions, refusals)) -> do
            fire <- mkFire
            ran <- for actions \ a -> do
              let label = actLabel party a
              fire label \ t -> run label EdgeAct cand
                { cdHypothetical = Right Act {hyParty = party, hyAction = a, hyAt = t}
                , cdBound = Nothing }
            pure (concat ran <> map (TriedRefused . refusalFor party raw) refusals)
  -- the ticks first, and each in its own place in the result: what a lapse
  -- arms is a fact about this state that the acts tried in it are tied with
  ticked <- for (zip [0 :: Int ..] cands) \ (i, cand) -> (i,) <$> tickMove cand
  let lapseFixed = nubOrd (concatMap (snd . snd) ticked)
  moves <- fmap concat $ for (zip [0 :: Int ..] cands) \ (i, cand) -> case cand.cdKind of
    TickPast {} -> pure (maybe [] fst (lookup i ticked))
    NoTick {} -> pure (maybe [] fst (lookup i ticked))
    ActBy live -> case rawFor cand live of
      Nothing -> pure [TriedUntried live.lnAction "the obligation could not be found in the residual again"]
      Just (ownIx, (raw, _)) -> actsBy cand live raw do
            win0 <- windowOf ex node pos "" ownIx lives raw
            -- the instants a lapse arms are tied with by every act of the state,
            -- the act whose own deadline lapses included. An instant tried on
            -- account of the cure of its own lapse is a real run whatever the
            -- cure's fate (the act's successor may arm the same deadline and the
            -- same cure, and then the cure stands: a position that exists), and
            -- the chain note keeps the cure too, for the same reason: a tie
            -- through a chain of acts with it is real when the act's
            -- continuation re-arms the lapse (a position `--chains` reaches),
            -- and a note that is not needed when it is not (`--chains` clears
            -- it) is a loud false alarm, which is chosen over a silent miss
            let win = win0 {wnFixed = nubOrd (win0.wnFixed <> lapseFixed)}
            pure \ label probe -> do
              ins <- instantsFor ex win {wnLabel = label} probe
              pure (map snd ins.inRuns <> [TriedStats ins.inStats]
                      <> [ TriedUntried (label <> " " <> what) why | (what, why) <- ins.inCuts ])
  -- a duty that the next instant ends is tried at the clock, and nowhere else
  atClock <- if null brief then pure [] else do
    let place = length (maybe [] liveObligations whole.posResidual)
        briefAt = [ (ix, p.pdRaw) | (ix, p) <- zip [place ..] whole.posPending, p.pdKey `elem` map (.pdKey) brief ]
    every <- candidatesWith ex.exClosed rig tr whole
    fmap concat $ for [ (cand, live, raw) | cand@MkCandidate {cdKind = ActBy live, cdObligation = Just ix} <- every, Just raw <- [lookup ix briefAt] ]
      \ (cand, live, raw) -> actsBy cand live raw (pure \ _ probe -> pure <$> probe whole.posClock)
  grid <- offGrid ex pos
  -- A breach that stands but can still grow while the clock is at its instant (a part of the contract is
  -- open, so another failure may turn out to have happened then): the clock leaving that instant settles it
  -- (legalese/l4-ide#1503). Where no deadline's tick above goes to that instant, nothing else draws it, and
  -- the state would say "provisional" at a later clock too, where a run says the breach is final. Where one
  -- does (a deadline at the clock, or under --grid before the next point), no settle edge is drawn: that tick
  -- settles the breach, and a second edge to the same state would name no lapse. A deadline that could not be
  -- read offers no tick, so the settle tick may lapse it and say nothing of it (the graph is incomplete there).
  settled <- case breachVerdictOf pos of
    Just v | v.bvProvisional ->
      let t = case ex.exOptions.eoTime of
            Regions -> tickPast known pos.posClock
            Grid n  -> (fromInteger (floor (pos.posClock / n)) + 1) * n
          label = settleTickWords <> " (WAITUNTIL " <> prettyRatio t <> ")"
          -- the tick is no deadline's, so the try carries no deadline: it takes the kind of a candidate whose
          -- deadline is not read ('NoTick'), which asks nothing of the replay but that it gives a position, and
          -- a position that is only breached (a lost side, an unread norm) has no live norm to name there
          settle = MkCandidate
            { cdKind = NoTick settlingNorm, cdHypothetical = Right (Tick t), cdShape = Nothing, cdBound = Nothing
            , cdRefused = Nothing, cdStep = Nothing, cdObligation = Nothing, cdTickOf = [] }
      in if any ((== t) . tickTime) offeredTicks
        then pure []
        else case ex.exOptions.eoUntil of
          Just u | t > u -> pure [TriedBeyond label]
          _ -> (: []) <$> runWith (\ _ _ -> Nothing) label EdgeTick settle
    _ -> pure []
  -- an act is a nullity before its window opens, so where the opening is not known neither is
  -- what the instants before and after it do
  unknownOpenings <- fmap concat $ for lives \ (live, (raw, _)) -> openingOf ex.exClosed pos raw >>= pure . \ case
    Just (Left why) -> [TriedUntried ("the opening of the window for " <> live.lnAction) why]
    _ -> []
  pure (moves <> atClock <> grid <> settled <> unreadTried <> reasonsNotKept <> lostKey <> unknownOpenings)
  where
    -- the reason of a declared breach on a lost side is in the key only where the log
    -- read it ('L4.EvaluateLazy.Machine.peekReason'); a lost side that declared a breach
    -- with a BECAUSE that has to be worked out has none, and two histories that differ
    -- only in it are one state
    reasonsNotKept =
      [ TriedUntried "the BECAUSE of a declared breach on a lost side"
          "it has to be worked out and was not read when the breach was logged, so the state does not keep it: two histories that differ only in it are one state, and a breach can show the other's BECAUSE, or name parties that a run does not (legalese/l4-ide#1377)"
      | any (.lfUnread) (lostFailureEntries (pathActs (ex.exStart.stHistory <> node.ndEvents)) node.ndPos) ]
      <>
      -- the act that revealed a failure of a lost side has a field and prints with a heap address,
      -- and the path has no act at that instant to write it from, so it is not in the line
      -- ('lostFailureEntries'): where one site is reached from two sides and the acts differ only
      -- in the field, the two histories are one state. Said wherever it is left out, whether or
      -- not a second side would have told it apart: the state cannot say. No input tried here
      -- reaches it since legalese/l4-ide#1528 (the review found none), and it stays for one that
      -- does, when the act prints with a heap address
      [ TriedUntried "a failure of a lost side that an act with a field revealed"
          "the state does not keep which act it was: the machine could not write it (an act with a field prints with a heap address that is new in each replay, and an act that no rule reads is not read at all) and the path had no act at that instant to take it from. Two histories that lost different sides by two acts of one rule that differ only in the field are one state, and a breach can name the other's act, or list the failures in another order than a run does (legalese/l4-ide#1436, #1528)"
      | any (.lfActLeftOut) (lostFailureEntries (pathActs (ex.exStart.stHistory <> node.ndEvents)) node.ndPos) ]
    -- the lost failures are in the key as lines that now say where each was written and which
    -- side it was on, but not everything: a side that lost with a failure that is still pending
    -- behind a breach, a barrier's breach, the connective of what still waits are not in them
    -- (legalese/l4-ide#1377), so the note #1407 gave stays where two BREACH sites print alike or
    -- one site runs twice, as it was: a reader found contracts of that kind that the lines do not
    -- tell apart, and the graph says so
    lostKey =
      [ TriedUntried "lost-side failures whose BREACH sites print alike"
          "the contract reaches two BREACH sites that may print the same party and reason, or one site that runs twice (a rule called from two places, a lambda or a local rule, a rule passed as a value), so the state cannot always tell which of them declared a failure of a side that was lost, and two histories that lost different sides can be one state that names the wrong parties or lists them in another order than a run does; write each breach out where it is used, with its own BECAUSE text or its own party (a name or a rule input may hold the same text), to tell them apart (legalese/l4-ide#1377)"
      | any (\ f -> "declared" `Text.isPrefixOf` f.lfLine) (lostFailureEntries (pathActs (ex.exStart.stHistory <> node.ndEvents)) node.ndPos)
      , ex.exAlikeBreaches ]
    -- a norm waiting behind a breach that no obligation held before it
    -- accounts for (usually one armed by the continuation of a sibling that was
    -- taken; an EVERY member whose obligation the parent did not hold is
    -- another) is in no residual the explorer can read; naming it is the least
    -- it owes, because the breached position looks finished and is not
    unreadTried = [ TriedUntried (unreadLine k)
                      "it is still running and is not one the explorer held before it: usually armed after the breach, by the continuation of a part that was then taken, or on a side of an ROR that was lost or dropped, or left running by an earlier call whose answer is the contract explored here, so what it asks and when cannot be read back"
                  | k <- node.ndPos.posUnread ]
    tickLabel cand d = case cand.cdHypothetical of
      Right (Tick t) -> "time passes the deadline " <> prettyRatio d <> " (WAITUNTIL " <> prettyRatio t <> ")"
      _              -> "time passes the deadline " <> prettyRatio d
    refusalFor party raw (variable, ty, whole, constructor, why) = MkRefusal
      { rfVariable = variable
      , rfType = ty
      , rfWhole = whole
      , rfObligation = obligationText party raw
      , rfConstructor = constructor
      , rfReason = why
      , rfStates = 1
      }

-- | The duties a position carries ('posPending'), in two lists: those that go on
-- when time does, and those that are over at the next instant.
--
-- The second are on a side of an @ROR@ that is lost while the other is open. The
-- @ROR@ is lost, if it is, when its last side is, and names the failures of that
-- instant ('L4.EvaluateLazy.Machine', card S4). So once an event is later than
-- the instant the first side was lost at, that side's duties can change nothing,
-- and the machine lets them go before they see the event (legalese/l4-ide#1200).
-- An @ROR@ that is not run in step still runs them. Which it is is asked of the
-- machine, with an event that nobody acts on, a little later than the clock: a
-- duty that it says nothing of is over.
pendingFor :: Rig -> Trace -> Position -> IO ([Pending], [Pending])
pendingFor rig tr pos = case pos.posResidual of
  Just (ValBreached _) -> pure (pos.posPending, [])
  _ | null pos.posPending -> pure ([], [])
    | otherwise -> do
        (_, steps) <- whatIf rig tr pos (Tick (pos.posClock + 1))
        let heard = [ (k.nkSite, k.nkActivation) | s <- steps, Just k <- [s.dsNorm] ]
        pure (partition (\ p -> (p.pdKey.nkSite, p.pdKey.nkActivation) `elem` heard) pos.posPending)

-- | What the instants of one act are chosen from, at one position. The act's
-- own obligation is the one at the given place in the list of every live
-- obligation; the others are every other place, and not every obligation that
-- renders as this one, because a second use of one rule renders as it does
-- and its deadline is a fixed instant for this act's ties (#1170).
windowOf
  :: Explorer -> Node -> Position -> Text -> Int
  -> [(LiveNorm, (RawObligation NF, Maybe (Either Text Rational)))]
  -> RawObligation NF -> IO Window
windowOf ex node pos label ownIx lives own = do
  let c = pos.posClock
      ahead = [ d | (_, (_, Just (Right d))) <- lives, d >= c ]
      limit = case (ahead, ex.exOptions.eoUntil) of
        ([], Nothing) -> Nothing
        ([], Just u)  -> Just u
        (ds, Nothing) -> Just (minimum ds)
        (ds, Just u)  -> Just (min u (minimum ds))
      others = [ (raw, due) | (ix, (_, (raw, due))) <- zip [0 :: Int ..] lives, ix /= ownIx ]
  held <- thresholdsOf ex pos
  ownOpen <- openingOf ex.exClosed pos own
  otherOpens <- for others \ (raw, _) -> openingOf ex.exClosed pos raw
  let opens = [ o | Just (Right o) <- otherOpens ]
  pure MkWindow
    { wnState = node.ndId
    , wnLabel = label
    , wnClock = c
    , wnLimit = limit
    , wnDue = any (isJust . snd . snd) lives
    , wnOpen = case ownOpen of
        Just (Right o) -> Just o
        _              -> Nothing
    , wnFixed = [ d | (_, Just (Right d)) <- others ] <> opens
    , wnOtherOpens = filter (> c) opens
    -- what the position holds, without the act's own obligation: the act
    -- discharges it, and a second use of its rule that the act arms at the same
    -- place and instant is not the same deadline left where it was
    -- (legalese/l4-ide#1194)
    , wnHeld = withoutObligation ownIx held
    }

-- | What the edge that settles a breach is called, before the instant it goes to (legalese/l4-ide#1503).
settleTickWords :: Text
settleTickWords = "the breach becomes final"

-- | Is this the label of the edge that settles a breach? Its 'EdgeKind' is 'EdgeTick', as a deadline's is.
isSettleTickLabel :: Text -> Bool
isSettleTickLabel = Text.isPrefixOf settleTickWords

-- | The norm that the tick settling a breach is filed under: none. A 'Candidate' of kind 'NoTick' names an
-- obligation, and the replay reads nothing of it but the kind; the label of the edge and its meaning are the
-- explorer's own ('expand').
settlingNorm :: LiveNorm
settlingNorm = MkLiveNorm
  { lnSite = Nothing, lnBearer = KnownParty "", lnModal = DMust, lnAction = "", lnDue = NoDeadline, lnOpens = NoOpening
  , lnHence = "", lnLest = Nothing, lnMember = Nothing, lnEnding = Nothing, lnToLastDay = False }

-- | On a grid, a position whose clock, deadline or window opening is not a
-- multiple of the step cannot be explored by acts at the grid's points alone:
-- the soundness condition of @--grid@ is checked here, not assumed.
offGrid :: Explorer -> Position -> IO [Tried]
offGrid ex pos = case ex.exOptions.eoTime of
  Regions -> pure []
  Grid n -> do
    held <- map (.heldAt) <$> thresholdsOf ex pos
    let off = [ x | x <- pos.posClock : held, denominator (x / n) /= 1 ]
    pure [ TriedUntried ("acts between the points of the grid of " <> prettyRatio n)
             ("the clock, a deadline or a window opening (" <> prettyRatio (minimum off) <> ") is off the grid of " <> prettyRatio n)
         | not (null off) ]

-- | @PARTY World MAY act@, for naming an obligation in the coverage.
obligationText :: Expr Resolved -> RawObligation NF -> Text
obligationText party raw = "PARTY " <> prettyLayout party <> " " <> prettyLayout unguarded
  where
    MkAction a modal pat _ = raw.roAction
    unguarded = MkAction a modal pat Nothing

-- | @PARTY World DOES `Alice buys dinner` OF TRUE@: the act, as the label of
-- its edge. The instant is not in the label: it is not in the state.
actLabel :: Expr Resolved -> Expr Resolved -> Text
actLabel party action = "PARTY " <> prettyLayout party <> " DOES " <> prettyLayout action

-- | The acts of one obligation: its own act, or every act of the set its
-- pattern names, with the constructors that were refused. 'Left' when the
-- obligation's act could not be built at all.
actsOf
  :: Explorer -> Position -> RawObligation NF -> Candidate
  -> IO (Either Text ([Expr Resolved], [(Text, Text, Bool, Maybe Text, Text)]))
actsOf _ _ _ cand | Just why <- cand.cdRefused = pure (Left why)
actsOf ex pos raw cand = case cand.cdBound of
  Nothing -> pure case cand.cdHypothetical of
    Right (Act _ a _) -> Right ([a], [])
    Right (Tick _)    -> Left "a tick where an act was expected"
    Left why          -> Left why
  Just _ -> pure case patternBinders raw.roAction.action of
    [(BoundWholeAction, v)] -> case ex.exActionType of
      Left why -> Right ([], [(nameText v, "(not known)", True, Nothing, why)])
      Right ty -> case enumerateType info ty of
        Left why -> Right ([], [(nameText v, prettyLayout ty, True, Nothing, why)])
        Right dom -> capped v ty True (dom.dmValues, [ (nameText v, prettyLayout ty, True, Just r.rdConstructor, refusedText r) | r <- dom.dmRefused ])
    binders -> do
      let types = binderTypes info raw.roAction.action
          perBinder =
            [ (v, case Map.lookup (getUnique v) types of
                    Nothing -> Left ("(not known)", "no declared type was recorded for it")
                    Just ty -> first (prettyLayout ty,) (enumerateType info ty)
                  )
            | (_, v) <- binders ]
          refusedWhole = [ (nameText v, t, False, actionConstructor, why) | (v, Left (t, why)) <- perBinder ]
          refusedNested =
            [ (nameText v, ty, False, Just r.rdConstructor, refusedText r)
            | (v, Right dom) <- perBinder
            , let ty = maybe "(not known)" prettyLayout (Map.lookup (getUnique v) types)
            , r <- dom.dmRefused ]
      shape <- maybe (Left "the action has no expression form") Right cand.cdShape
      if not (null refusedWhole)
        then Right ([], refusedWhole <> refusedNested)
        else do
          let domains = [ (v, either (const []) (.dmValues) d) | (v, d) <- perBinder ]
              size = product (map (length . snd) domains)
          if size > ex.exOptions.eoMaxActs
            then Right ([], refusedNested <>
              [ (Text.intercalate " and " (map (nameText . fst) domains), Text.intercalate ", " [ t | (v, _) <- domains, Just ty <- [Map.lookup (getUnique v) types], let t = prettyLayout ty ], False, actionConstructor
                , "they name " <> Text.pack (show size) <> " acts, more than the bound of " <> Text.pack (show ex.exOptions.eoMaxActs)) ])
            else do
              let choices = traverse (\ (v, vals) -> map (v,) vals) domains
              actions <- traverse (closedAction ex.exClosed.clReads pos.posReplayScope raw.roEnv . (`fillBinders` shape)) choices
              Right (actions, refusedNested)
  where
    info = ex.exRig.rigEntityInfo
    actionConstructor = case raw.roAction.action of
      PatApp _ con _ -> Just (nameText con)
      _              -> Nothing
    capped v ty whole (values, refusals)
      | length values > ex.exOptions.eoMaxActs =
          Right ([], refusals <> [(nameText v, prettyLayout ty, whole, Nothing,
            "it names " <> Text.pack (show (length values)) <> " acts, more than the bound of " <> Text.pack (show ex.exOptions.eoMaxActs))])
      | otherwise = Right (values, refusals)

-- | @its field `recorded at` is a NUMBER, and a NUMBER has no finite set of
-- values@, with where the constructor sits when it is inside another.
refusedText :: Refused -> Text
refusedText r = Text.concat
  [ case r.rdWithin of
      [] -> ""
      w  -> "it sits in " <> Text.intercalate " in " [ "`" <> f <> "` of `" <> c <> "`" | (c, f) <- reverse w ] <> ", and "
  , "its field `", r.rdField, "` is ", article r.rdFieldType, " ", r.rdFieldType, ", and ", r.rdWhy
  ]
  where
    article t = if maybe False (`elem` ("AEIOU" :: String)) (fst <$> Text.uncons t) then "an" else "a"

----------------------------------------------------------------------------
-- Rendering
----------------------------------------------------------------------------

-- | The graph as text: the states, the transitions, the residuals they
-- share, what was refused or untried, and the coverage line last (§4.4).
renderGraph :: Graph -> Text
renderGraph g = Text.unlines $
  [ heading, "" ]
  <> concatMap stateLines g.gStates
  <> [ "", "Transitions (" <> textShow (length g.gTransitions) <> "):" ]
  <> map transitionLine g.gTransitions
  <> [ "", "Residuals (" <> textShow (length residuals) <> "):" ]
  <> concat [ residualLines i r | (i, r) <- zip [0 :: Int ..] residuals ]
  <> detailLines g.gCoverage
  <> [ "", coverageLine g.gCoverage ]
  where
    heading = g.gStart.stName <> (if isJust g.gStart.stFrom then ", explored from the position " else ", explored from its outset ") <> startText g.gStart
      <> ": " <> count g.gCoverage.cvStates "state" <> ", " <> count g.gCoverage.cvTransitions "transition"
    residuals = nubOrd' (map (.snResidual) g.gStates)
    residualIndex r = maybe "?" (\ i -> "r" <> textShow i) (elemIndex r residuals)
    stateLines s =
      [ "s" <> textShow s.snId <> "  depth " <> textShow s.snDepth <> ", residual " <> residualIndex s.snResidual
          <> (if s.snTerminal then ", terminal" else "") ]
      <> [ "    breach " <> n | Just v <- [s.snVerdict], n <- verdictNotes v ]
      <> (case s.snEvents of
            [] -> [if not (null g.gStart.stHistory) then "    after the history" else "    at the outset"]
            es -> "    first reached by:" : map ("      " <>) es)
      <> (case s.snLedger of
            [] -> ["    ledgers: nothing kept"]
            cs -> map (("    " <>) . cellText) cs)
    transitionLine t = "  s" <> textShow t.tnFrom <> " -> s" <> textShow t.tnTo <> "  " <> t.tnLabel
    residualLines i r = case Text.lines r of
      [] -> ["  r" <> textShow i]
      (l : ls) -> ("  r" <> textShow i <> "  " <> l) : map ("      " <>) ls

-- | One kept cell: @OFFICIAL's `dinner status record`: opened, taken@.
cellText :: LedgerCell -> Text
cellText c = c.lcLedger <> "'s `" <> c.lcCell <> "`"
  <> (case c.lcKeep of KeptAll -> ""; KeptLatest -> " (latest)")
  <> ": " <> Text.intercalate ", " c.lcValues

-- | The refusals and untried candidates, each with its reason, before the
-- coverage line that counts them.
detailLines :: Coverage -> [Text]
detailLines cv =
  (if null cv.cvRefused then [] else "" : "Refused (not explored, no sample tried in their place):" : map refusalLine cv.cvRefused)
  <> (if null cv.cvUntried then [] else "" : "Untried:" : map untriedLine cv.cvUntried)
  where
    untriedLine u = "  - " <> u.unWhat <> ", in " <> count u.unStates "state" <> ": " <> u.unWhy

refusalLine :: Refusal -> Text
refusalLine r = "  - " <> refusalText r <> ", in " <> count r.rfStates "state"

-- | @the rule binds `act` (the whole action of PARTY World MAY act), of
-- type Act: constructor `x` is refused: its field `y` is a NUMBER, …@
refusalText :: Refusal -> Text
refusalText r = Text.concat
  [ "the rule binds `", r.rfVariable, "` ("
  , if r.rfWhole then "the whole action" else "an operand of the action"
  , " of ", r.rfObligation, "), of type ", r.rfType
  , case r.rfConstructor of
      Just c  -> ": constructor `" <> c <> "` is refused: " <> r.rfReason
      Nothing -> ": refused: " <> r.rfReason
  ]

-- | §4.4's coverage line: what was explored, whether the frontier was
-- exhausted or which bound stopped it, what was refused and untried, and
-- which time scheme was used.
coverageLine :: Coverage -> Text
coverageLine cv = "Coverage: " <> Text.intercalate "; " (filter (not . Text.null)
  [ count cv.cvStates "state" <> ", " <> count cv.cvTransitions "transition"
  , case cv.cvStops of
      [] -> "frontier exhausted"
      ss -> "frontier NOT exhausted: " <> Text.intercalate ", " (map stopText ss)
  , maybe "" fromClause cv.cvFrom
  , case cv.cvRefused of
      [] -> "nothing refused"
      rs -> "REFUSED " <> textShow (length rs) <> ": " <> Text.intercalate "; " (map refusalShort rs)
  , case cv.cvUntried of
      [] -> "nothing untried"
      us -> "UNTRIED " <> textShow (length us) <> ": " <> Text.intercalate "; " [ u.unWhat <> " (" <> u.unWhy <> ")" | u <- us ]
  , count cv.cvPassedOver "act" <> " passed over"
  , if cv.cvBeyondClock > 0 then count cv.cvBeyondClock "tick" <> " past the clock bound not taken" else ""
  , case cv.cvDropped of
      [] -> "no write-only cell dropped"
      ds -> "write-only cells dropped: " <> Text.intercalate ", " [ l <> "'s `" <> c <> "`" | (l, c) <- ds ]
  , if null cv.cvMergedByName then "" else "compared by name only: " <> Text.intercalate ", " (map (\ n -> "`" <> n <> "`") cv.cvMergedByName)
  , if cv.cvUnspellable > 0 then count cv.cvUnspellable "ledger value" <> " compared by printed form" else ""
  , if null cv.cvAnswersByForm then "" else "answers compared by printed form: " <> Text.intercalate ", " (map (\ n -> "`" <> n <> "`") cv.cvAnswersByForm)
  , cv.cvTime
  , instantsClause cv.cvInstants
  ])
  where
    -- what the scheme tried, after everything else: an account, not a
    -- verdict (what it could not try is among the untried above)
    instantsClause st
      | st.isActs == 0 = ""
      | otherwise = "instants: " <> count st.isActs "act" <> " tried at " <> count st.isInstants "instant"
          <> (if st.isTies + st.isGaps > 0 then " (" <> count st.isTies "tie" <> ", " <> count st.isGaps "gap" <> ")" else "")
    -- where the history left the clock, and what it leaves unseen there: a
    -- deadline at the clock has not lapsed, and an event no obligation took
    -- changed nothing but the clock
    fromClause n = Text.intercalate "; " (filter (not . Text.null)
      [ "as at " <> prettyRatio n.fnClock <> ", after the history"
      , case n.fnDue of
          [] -> ""
          ds -> "deadlines at or before " <> prettyRatio n.fnClock <> " not yet passed, because a deadline passes only at a later instant (--now past it): "
            <> Text.intercalate ", " [ t <> " (deadline " <> prettyRatio d <> ")" | (d, t) <- ds ]
      , case n.fnPassed of
          [] -> "no history event passed over"
          ps -> passedOverText ps
      ])
    stopText = \ case
      StopDepth b n  -> count n "state" <> " with a visit at the depth bound " <> textShow b <> " not expanded"
      StopStates b n -> count n "new state" <> " past the state bound " <> textShow b <> " not added"
    refusalShort r = "`" <> r.rfVariable <> "` of type " <> r.rfType
      <> maybe "" (\ c -> ", constructor `" <> c <> "`") r.rfConstructor
      <> " (" <> r.rfReason <> ")"

-- | The graph as JSON: every state with its path and kept ledger, every
-- transition, and the coverage.
graphJson :: Graph -> Aeson.Value
graphJson g = Aeson.object
  ( [ "contract" .= g.gStart.stName
  , "at" .= prettyLayout g.gStart.stAt ]
  <> [ "from" .= fromJson o note | Just o <- [g.gStart.stFrom], Just note <- [g.gCoverage.cvFrom] ] <>
  [ "states" .= map stateJson g.gStates
  , "transitions" .= map transitionJson g.gTransitions
  , "coverage" .= coverageJson g.gCoverage
  ] )
  where
    -- the history: its events, as the start's replay is handed them, are
    -- what comes before every state's path; with them, a path replays
    fromJson o note = Aeson.object
      [ "traceLine" .= o.toLine
      , "events" .= map (oneLine . prettyLayout) g.gStart.stHistory
      , "eventsOfTrace" .= o.toEvents
      , "traceEvents" .= o.toOf
      , "now" .= fmap (fromRational :: Rational -> Double) o.toNow
      , "asAt" .= (fromRational note.fnClock :: Double)
      , "passedOver" .= [ Aeson.object ["event" .= p.peIndex, "text" .= p.peEvent, "why" .= p.peWhy] | p <- note.fnPassed ]
      , "deadlinesNotPassed" .= [ Aeson.object ["deadline" .= (fromRational d :: Double), "obligation" .= t] | (d, t) <- note.fnDue ]
      ]
    stateJson s = Aeson.object $
      [ "id" .= s.snId
      , "depth" .= s.snDepth
      , "path" .= s.snEvents
      , "residual" .= s.snResidual
      , "ledger" .= map cellJson s.snLedger
      , "terminal" .= s.snTerminal
      , "breached" .= isJust s.snBlame
      , "breach" .= fromMaybe [] s.snBlame
      ]
      <> maybe [] verdictJson s.snVerdict
    -- the names @l4 batch@ (and the decision service) use for a breach:
    -- @failures@, @decisive@ (positions in @failures@) and @provisional@, only
    -- when true. A failure here carries less than theirs: its @type@, its
    -- @party@ as the residual prints it, the @action@ it missed and its @deadline@
    -- for a missed deadline, and the @reason@ of a declared breach
    verdictJson v =
      [ "failures" .= map failureJson v.bvFailures
      , "decisive" .= v.bvDecisive
      ] <> [ "provisional" .= True | v.bvProvisional ]
    failureJson e = Aeson.object $
      [ "type" .= (if isJust e.beDeadline || isJust e.beObliged then "deadline_missed" else "explicit_breach" :: Text)
      , "party" .= e.beParty
      ] <> [ "action" .= a | Just a <- [e.beObliged] ]
        <> [ "deadline" .= (fromRational d :: Double) | Just d <- [e.beDeadline] ]
        <> [ "reason" .= r | Just r <- [e.beReason] ]
    cellJson c = Aeson.object
      [ "ledger" .= c.lcLedger
      , "cell" .= c.lcCell
      , "kept" .= (case c.lcKeep of KeptAll -> "all" :: Text; KeptLatest -> "latest")
      , "values" .= c.lcValues
      ]
    transitionJson t = Aeson.object $
      [ "from" .= t.tnFrom
      , "to" .= t.tnTo
      , "label" .= t.tnLabel
      , "kind" .= (case t.tnKind of EdgeAct -> "act" :: Text; EdgeTick -> "tick"; EdgeTerminal -> "terminal")
      ] <> infoFields t
    infoFields t = case Map.lookup (t.tnFrom, t.tnLabel, t.tnTo) g.gEdgeInfo of
      Just (ActInfo p a ms ls) -> [ "party" .= p, "act" .= a, "modals" .= map modalWord ms ] <> [ "whose" .= map lapseJson ls | not (null ls) ]
      Just (TickInfo d f ws) ->
        [ "deadline" .= (fromRational d :: Double)
        , "first" .= f
        , "whose" .= map lapseJson ws
        ]
      Nothing -> []
    lapseJson w = Aeson.object $
      [ "party" .= w.lpParty, "modal" .= modalWord w.lpModal, "action" .= w.lpAction, "known" .= w.lpKnown, "rank" .= w.lpRank ]
      <> [ "partyAsWritten" .= a | Just a <- [w.lpAsWritten] ]

coverageJson :: Coverage -> Aeson.Value
coverageJson cv = Aeson.object
  [ "states" .= cv.cvStates
  , "transitions" .= cv.cvTransitions
  , "complete" .= coverageComplete cv
  , "frontierExhausted" .= null cv.cvStops
  , "stops" .= map stopJson cv.cvStops
  , "refused" .= map refusalJson cv.cvRefused
  , "untried" .= [ Aeson.object ["what" .= u.unWhat, "why" .= u.unWhy, "states" .= u.unStates] | u <- cv.cvUntried ]
  , "passedOver" .= cv.cvPassedOver
  , "ticksPastClockBound" .= cv.cvBeyondClock
  , "writeOnlyCellsDropped" .= [ Aeson.object ["ledger" .= l, "cell" .= c] | (l, c) <- cv.cvDropped ]
  , "comparedByNameOnly" .= cv.cvMergedByName
  , "ledgerValuesComparedByPrintedForm" .= cv.cvUnspellable
  , "answersComparedByPrintedForm" .= cv.cvAnswersByForm
  , "time" .= cv.cvTime
  , "instants" .= Aeson.object
      [ "acts" .= cv.cvInstants.isActs
      , "instants" .= cv.cvInstants.isInstants
      , "ties" .= cv.cvInstants.isTies
      , "gaps" .= cv.cvInstants.isGaps
      ]
  , "line" .= coverageLine cv
  ]
  where
    stopJson = \ case
      StopDepth b n  -> Aeson.object ["bound" .= ("depth" :: Text), "limit" .= b, "cut" .= n]
      StopStates b n -> Aeson.object ["bound" .= ("states" :: Text), "limit" .= b, "cut" .= n]
    refusalJson r = Aeson.object
      [ "variable" .= r.rfVariable
      , "type" .= r.rfType
      , "wholeAction" .= r.rfWhole
      , "obligation" .= r.rfObligation
      , "constructor" .= r.rfConstructor
      , "reason" .= r.rfReason
      , "states" .= r.rfStates
      , "text" .= refusalText r
      ]

-- | The graph in GraphViz's DOT language: one node per state, a double
-- circle for a terminal one, one edge per transition, labelled.
graphDot :: Graph -> Text
graphDot g = Text.unlines $
  [ "digraph explore {"
  , "  label=" <> quote (g.gStart.stName <> " " <> startText g.gStart) <> ";"
  , "  node [shape=circle];"
  ]
  <> [ "  s" <> textShow s.snId <> " [label=" <> quote ("s" <> textShow s.snId <> maybe "" breachText s.snBlame <> maybe "" verdictText s.snVerdict) <> (if s.snTerminal then ", shape=doublecircle" else "") <> "];"
     | s <- g.gStates ]
  <> [ "  s" <> textShow t.tnFrom <> " -> s" <> textShow t.tnTo <> " [label=" <> quote t.tnLabel <> "];"
     | t <- g.gTransitions ]
  <> [ "  // " <> coverageLine g.gCoverage, "}" ]
  where
    -- a state in breach says so under its number, and whom the breach names
    breachText parties = "\nbreached" <> (if null parties then "" else " by " <> Text.intercalate ", " (map oneLine parties))
    -- who decides it, when that is not everyone it names (CSL: the earliest breach decides)
    verdictText v = Text.concat [ "\n" <> n | n <- verdictNotes v ]
    quote t = "\"" <> Text.concatMap escape t <> "\""
    escape = \ case
      '"'  -> "\\\""
      '\\' -> "\\\\"
      '\n' -> "\\n"
      c    -> Text.singleton c

-- | Printed source on one line, as an event in a @#TRACE@ is written.
oneLine :: Text -> Text
oneLine = Text.unwords . Text.words

count :: Int -> Text -> Text
count n w = textShow n <> " " <> w <> (if n == 1 then "" else "s")

-- | 'nubOrd', keeping first occurrences in order.
nubOrd' :: Ord a => [a] -> [a]
nubOrd' = nubOrd
