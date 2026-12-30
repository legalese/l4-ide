{-# LANGUAGE DataKinds #-}
{-# LANGUAGE MultiWayIf #-}
{-# LANGUAGE StrictData #-}
-- | PHASE A of the exhaustive small run (legalese/l4-ide#1273's law, and the
-- fault it missed): what the generators cover, counted, before anything is
-- run exhaustively.
--
-- The plan this implements (l4-in-lean/docs/PLAN-generators-and-small-scope.md,
-- 2026-12-24) records that the generators of the law in
-- BreachClocksSpec wrote no @EVERY … ONCE ALL HAVE@ and cut a run in two
-- only, and so missed a wrong @FULFILLED@ that needs such a group still
-- waiting at a cut and three calls. This module makes that kind of hole
-- loud. It does three things.
--
--   1. /A guard on the syntax and on the values./ One total @\\ case@ (no
--      wildcard, so a new constructor fails the build under @-Werror@) on each
--      syntax type that shapes a contract, answering what the generator writes
--      for the constructor or why it does not: 'DeonticModal', 'Subject',
--      'Join', 'Threshold', 'Deadline', 'Opening', 'Anchor', 'LifecyclePoint',
--      'Filter', 'Pattern', every constructor of 'Expr', and the forms a
--      value can take (@coverValue@: a form born in evaluation, as @ValHeld@
--      was, fails the build there). The fields a constructor hides behind
--      @{}@ are guarded by shape (@BREACH@'s @BY@ and @BECAUSE@, @RECORD@'s
--      recipient, official flag and @HENCE@, @EVERY@'s cast and roll, a duty's
--      @PROVIDED@), each a line that says what is written. A second total
--      match, on 'StepOutcome', says what each step of the deontic log does to
--      the obligation that took it. The tests tie the guard to the tree: a
--      witness for every constructor (and none without one), every
--      constructor or spelling the guard says is written occurs in the
--      checked corpus or its source, and every value form it says a run
--      answers with is one a run answered with (and none it says no run
--      answers with is).
--
--   2. /A generator./ A small ADT ('Node') of contracts rendered to L4 text,
--      and an enumeration of its kinds ('baseKinds', 'groupGrid',
--      'repeatKinds', 'wrappedKinds', 'nestKinds', 'droppedKinds'): every
--      contract of one kind, and (as the environment variable
--      @L4_GEN_SCOPE@, @ci@ or @full@, says) every pair of some of the kinds
--      joined by @RAND@ and by @ROR@. Nothing is drawn at random: a case is
--      named by its kinds.
--
--   3. /A count of the state at the cut./ Each contract is run over each
--      prefix of a few event lists (the first call of a cut is
--      @EVALTRACE contract 0 (LIST e1, …, ek)@), with the deontic step log
--      on, and every occurrence of a construct is put in one of six states:
--      not started, awaiting, partly done, failed, done, dropped ('St';
--      'classify'; what is read from the log and what is inferred is said
--      there). The test fails when a construct × state is never reached,
--      except for the cells listed in 'impossible' with their reasons, when a
--      construct is never seen nested in another, or when a cell is reached
--      by fewer than three contracts, and it prints the table.
--
-- This is a COVERAGE COUNT, not an oracle: the state is read off the log of
-- the evaluator itself (for duties, groups and compounds) and the parent's
-- route (for terminals, @RECORD@ and @IF@), so a wrong log cannot make any law
-- pass. It is also the first half of a run of C2 (BreachClocksSpec: a run cut
-- into calls is the run) over the same cases. C2's cuts are counted by WHAT
-- differs ('C2Class'), the cases of each class at the @ci@ scope are in a
-- golden file ('goldenFile') so that a change in what a class holds is a
-- visible diff, and the counts are pinned ('c2Pins').
--
-- What is not here, and why that is still so:
--
--   * A provisional breach (@DEONTIC BREACHED, PROVISIONALLY@, 'ValBreached'
--     with the mark) has no column of its own: it is an attribute of the
--     answer of a compound that still has a side open, and the construct that
--     is 'Failed' in it is the one whose failure it reports. The answers are
--     counted by form, the provisional ones apart ('answerKey').
--   * 'ValHeld' is never the answer of a run: its normal form keeps the
--     answer alone ('SkipsUnseen'), and the test fails if one is ever seen.
--   * @App@ and @AppNamed@ were skips ("a contract reached through a name is
--     not written") and are not any more: a contract that names itself in its
--     @HENCE@ (a repeating duty), and one whose rule takes a number and calls
--     itself with the next, positionally and by name, carry state across a
--     call by name. A call of a contract defined beside it, with arguments
--     that are not the rule's own, is still not written.
--
-- == How the log is read (the three unknowns of the plan)
--
--   * The log is per directive, so a nested @EVALTRACE@ puts the first call's
--     steps and the later calls' steps in one log. In every cut counted the
--     cut's log begins with the log of its first call run alone ('logPrefix'
--     and 'logOther' count both), so the first call's state could be read
--     from the nested run; this module runs the first call as a directive of
--     its own, because the later calls' steps that follow it say nothing
--     about the state at the cut.
--   * "Partly done" is told from the log alone: a barrier's members each log
--     a 'Matched' or 'Expired' step, and its join logs a 'JoinReleased',
--     'JoinExpired', 'JoinFailed' or 'JoinStalled' step on the join line's
--     site (the member's 'moJoinSite'); a group with some members settled
--     the happy way and no join step is partly done; a group with no join
--     line (@UPON EACH@, or none) is partly done when some members are
--     settled the happy way and none the other. A @RAND@ or @ROR@ has no
--     step of its own that can be told from another's (its 'Joined' step
--     carries no site), so its state is derived from its operands' states.
--   * A module of a few hundred directives is the size the batches use
--     ('batchDirectives'); 'moduleSizes' (L4_GEN_SIZES=1) times larger ones.
--     On nye on 2026-12-24 the time grew in step with the number of
--     directives up to 3,000 of them, most of it the type checker.
module GeneratorCoverageSpec
  ( spec
    -- * What the exhaustive small run (SmallScopeSpec, phase B) reuses
    --
    -- The generator's contracts and how they are written, the events, how the
    -- log is read into a state, and how C2's cuts are put in a class. Phase B
    -- classifies its cuts with 'c2ClassOf', so that a known exception has one
    -- name in both modules.
  , Node (..), Form (..), GModal (..), GJoin (..), Win (..), Anch (..), Guard (..), Recur (..), Terminal' (..)
  , Case (..), mkCase, mk, render, selfMark, takesNumber, ruleName, header, nameCount
  , baseKinds, groupGrid, repeatKinds, wrappedKinds, nestKinds, droppedKinds, pairKindNames, coreKindNames
  , Ev (..), evText, evTime, actors, descendants
  , party, action, tshow, dur, openAt, joinDur, instantAt
  , St (..), Occ (..), classify, barrierWaits, groupDeadlines, refusalOf
  , C2Class (..), c2ClassOf, c2ClassNote
  , answerOf, sidesOf, isRefusal, fixedNow
  ) where

import Control.Exception (evaluate)
import Control.Monad (forM_, unless, when)
import Data.Foldable (asum, for_, toList)
import Data.IORef (atomicModifyIORef', newIORef, readIORef)
import Data.Char (isAlphaNum, isUpper)
import Data.List (isPrefixOf, nub, sort, (\\))
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, isJust)
import Text.Read (readMaybe)
import Data.Proxy (Proxy (..))
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.IO as Text
import qualified Data.Text.Lazy as LText
import qualified Data.Text.Lazy.Encoding as LText
import Data.Time (UTCTime (..), diffUTCTime, fromGregorian, getCurrentTime, midnight, secondsToDiffTime)
import GHC.Generics (C1, D1, Generic, Meta (..), Rep, (:+:))
import GHC.TypeLits (KnownSymbol, symbolVal)
import System.CPUTime (getCPUTime)
import System.Directory (createDirectoryIfMissing, doesDirectoryExist, doesFileExist)
import System.FilePath (takeDirectory)
import System.Environment (lookupEnv)
import Test.Hspec
import qualified Data.Aeson as Aeson

import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.Annotation (emptyAnno)
import L4.Evaluate.ValueLazy (Blame (..), Connective (..), NF (..), RBinOp (..), Value (..), breachBlame)
import L4.EvaluateLazy
  ( EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , Refusal (..)
  , execEvalModuleWithDeonticLog
  , prettyEvalException
  , prettyLedger
  , prettyNotes
  , resolveEvalConfig
  )
import L4.EvaluateLazy.DeonticStep
  ( BreachSummary (..)
  , DeonticStep (..)
  , JoinNote (..)
  , JoinResult (..)
  , MemberOf (..)
  , NormKey (..)
  , Side (..)
  , StepOutcome (..)
  )
import qualified L4.EvaluateLazy.DeonticStep as DS
import L4.EvaluateLazy.Machine (emptyEnvironment)
import L4.Import.Resolution (TypeCheckWithDepsResult (..))
import L4.Print (prettyLayout)
import L4.Syntax
import L4.TracePolicy (apiDefaultPolicy)

-- ---------------------------------------------------------------------------
-- 1. The guard on the syntax

-- | What the generator does for a constructor.
data Cover
  = Writes Text Evidence
    -- ^ writes it: the text written, and what in the corpus must bear it out
  | Skips Text
    -- ^ builds a contract and is not written: why, and what is not covered
  | SkipsUnseen Text [String]
    -- ^ builds a contract and is not written, because no run ever answers with
    -- it: why, and the values of the answers that must never be seen
  | NotContract Text
    -- ^ is not a contract-valued form: why

-- | What bears out a 'Writes': constructors of the checked tree of the corpus
-- (as the derived Show of the checked module spells them), fragments of the corpus's source, or the
-- constructors of the values the runs answered with.
data Evidence = InTree [String] | InText [Text] | InAnswers [String]

writes :: Text -> [String] -> Cover
writes t = Writes t . InTree

-- | Written, and borne out by the source and not by a constructor of the tree: a
-- field of it, or a spelling.
writesText :: Text -> [Text] -> Cover
writesText t = Writes t . InText

coverModal :: DeonticModal -> Cover
coverModal = \ case
  DMust    -> writes "MUST" ["DMust"]
  DMay     -> writes "MAY" ["DMay"]
  DMustNot -> writes "SHANT" ["DMustNot"]
  DDo      -> writes "DO" ["DDo"]

coverSubject :: Subject n -> Cover
coverSubject = \ case
  Party {} -> writes "PARTY P<i>" ["Party"]
  Every {} -> writes "EVERY p IN (LIST P<i>, …), a roll of 1 to 3; the fields are guarded below" ["Every"]

coverJoin :: Join n -> Cover
coverJoin = \ case
  JoinOnce {} -> writes "ONCE ALL HAVE [WITHIN w]" ["JoinOnce"]
  JoinUpon {} -> writes "UPON EACH [WITHIN w]" ["JoinUpon"]

coverThreshold :: Threshold n -> Cover
coverThreshold = \ case
  AllHave {} -> writes "ALL HAVE" ["AllHave"]

coverDeadline :: Deadline n -> Cover
coverDeadline = \ case
  MkDeadline {} -> writes "WITHIN d [OF anchor]" ["MkDeadline"]
  MkBefore {}   -> Skips "BEFORE date is a DATE, lowered with DATE_SERIAL, which refuses a run whose clock starts at a number (every case here starts at 0); a dated run is not written"

coverOpening :: Opening n -> Cover
coverOpening = \ case
  -- AFTER date is not written, for BEFORE's reason: a DATE offset is lowered
  -- with DATE_SERIAL, which refuses a run whose clock starts at a number
  MkOpening {} -> writes "AFTER o [OF anchor], o a NUMBER (AFTER date is not written: see MkBefore)" ["MkOpening"]

coverAnchor :: Anchor n -> Cover
coverAnchor = \ case
  AnchorJoin {}     -> writes "OF THE JOIN" ["AnchorJoin"]
  AnchorDeadline {} -> writes "OF THE DEADLINE" ["AnchorDeadline"]
  AnchorArming {}   -> writes "OF THE ARMING" ["AnchorArming"]
  AnchorAt {}       -> writes "OF 6 (an instant) and OF (THE JOIN) (a lifecycle value)" ["AnchorAt"]

coverLifecycle :: LifecyclePoint -> Cover
coverLifecycle = \ case
  LifecycleJoin     -> writes "OF (THE JOIN)" ["LifecycleJoin"]
  LifecycleDeadline -> writes "OF (THE DEADLINE)" ["LifecycleDeadline"]
  LifecycleArming   -> writes "OF (THE ARMING)" ["LifecycleArming"]
  LifecycleInstant  -> writes "PROVIDED THE TIME OF THE ACTION GREATER THAN 2 (a guard; it is no anchor)" ["LifecycleInstant"]

coverFilter :: Filter n -> Cover
coverFilter = \ case
  Who {}   -> writes "WHO elem p (LIST …), the filter that names the roll and keeps every member; NOT covered: a filter that keeps nobody (an empty cast has its own path, the HENCE fires at once: Machine.hs, BarrierEmpty), or only some" ["Who"]
  Whose {} -> Skips "NOT covered: WHOSE is WHO with the first word of each operand read as a field of the cast, the same filter"

-- | The fields of an @EVERY@ that a match on @Every {}@ leaves unguarded: its
-- cast word, its @IN@ roll and its filter.
coverCast :: Maybe n -> Cover
coverCast = \ case
  Nothing -> writesText "EVERY p IN (LIST …): no cast word" ["EVERY p IN (LIST"]
  Just _  -> writesText "EVERY P<i> p …: a cast word, the constructor of the party type the members are built by" ["EVERY P"]

coverRoll :: Maybe (Expr n) -> Cover
coverRoll = \ case
  Nothing -> writesText "EVERY p WHO elem p (LIST …): no IN, the roll read from the filter's elem (a function spelled so; the module defines its own); EVERY P<i> p with neither is refused when it runs, and a bare EVERY p, which ranges over all 40 parties of the party type, is not written" ["WHO elem p (LIST"]
  Just _  -> writesText "EVERY p IN (LIST …)" ["IN (LIST"]

coverEveryFilter :: Maybe (Filter n) -> Cover
coverEveryFilter = \ case
  Nothing -> writesText "no filter" ["IN (LIST"]
  Just f  -> coverFilter f

-- | The fields of a @BREACH@: whom it names, and why.
coverBreachBy :: Maybe (Expr n) -> Cover
coverBreachBy = \ case
  Nothing -> writesText "BREACH, with no BY (nobody named)" ["HENCE BREACH", "LEST BREACH"]
  Just e  -> case e of
    List {} -> writesText "BREACH BY LIST a, b (one failure for each)" ["BREACH BY LIST"]
    _       -> writesText "BREACH BY p" ["(BREACH BY P"]

coverBreachBecause :: Maybe (Expr n) -> Cover
coverBreachBecause = \ case
  Nothing -> writesText "no BECAUSE" ["(BREACH BY P"]
  Just _  -> writesText "BECAUSE \"b<i>\"" [" BECAUSE \""]

-- | The fields of a @RECORD@: the recipient, the official flag and the HENCE.
coverRecordRecipient :: Maybe (Expr n) -> Cover
coverRecordRecipient = \ case
  Nothing -> writesText "RECORD `r<i>`: the acting party's own ledger" ["RECORD `r"]
  Just _  -> writesText "RECORD P<i>'s `r<i>`: another party's ledger" ["'s `r"]

coverRecordOfficial :: Bool -> Cover
coverRecordOfficial = \ case
  False -> writesText "RECORD" ["RECORD `r"]
  True  -> writesText "COMMIT and ATTEST: the official record" ["COMMIT `r", "ATTEST `r"]

coverRecordHence :: Maybe (Expr n) -> Cover
coverRecordHence = \ case
  Nothing -> NotContract "RECORD with no HENCE is the expression-position write: it evaluates to its value, which is no contract"
  Just _  -> writesText "RECORD … HENCE c: the event-free step that hands on" [" HENCE (", " HENCE FULFILLED"]

-- | A duty's @PROVIDED@.
coverProvided :: Maybe (Expr n) -> Cover
coverProvided = \ case
  Nothing -> writesText "no PROVIDED" ["MUST a"]
  Just _  -> writesText "PROVIDED THE TIME OF THE ACTION GREATER THAN 2, and PROVIDED (RECALL OFFICIAL's `r<i>`) EQUALS JUST <i>, which reads what a COMMIT wrote" ["PROVIDED THE TIME OF THE ACTION", "RECALL OFFICIAL's `r"]

-- | The action of a duty: a constructor of the @Action@ type with no arguments.
coverPattern :: Pattern n -> Cover
coverPattern = \ case
  PatVar {}  -> Skips "NOT covered: an action given by a variable"
  PatApp {}  -> writes "a1, an action that is a constructor with no arguments; one with arguments (pay 5) is not written, since the Action type is an enumeration and no value crosses a call through a bound pattern variable" ["PatApp"]
  PatCons {} -> Skips "NOT covered: a list pattern, which no action is"
  PatExpr {} -> Skips "NOT covered: an action given by an expression"
  PatLit {}  -> Skips "NOT covered: an action given by a literal"

-- | Every constructor of 'Expr', with no wildcard: a new combinator that can
-- return a contract is a compile error here until somebody decides what to
-- generate for it.
coverExpr :: Expr n -> Cover
coverExpr = \ case
  And {}         -> NotContract "a BOOLEAN"
  Or {}          -> NotContract "a BOOLEAN"
  RAnd {}        -> writes "(l RAND r)" ["RAnd"]
  ROr {}         -> writes "(l ROR r)" ["ROr"]
  Implies {}     -> NotContract "a BOOLEAN"
  Equals {}      -> NotContract "a BOOLEAN"
  Not {}         -> NotContract "a BOOLEAN"
  ReadNorm {}    -> NotContract "a BOOLEAN"
  Plus {}        -> NotContract "a NUMBER"
  Minus {}       -> NotContract "a NUMBER"
  Times {}       -> NotContract "a NUMBER"
  DividedBy {}   -> NotContract "a NUMBER"
  Modulo {}      -> NotContract "a NUMBER"
  Cons {}        -> NotContract "a LIST"
  Leq {}         -> NotContract "a BOOLEAN"
  Geq {}         -> NotContract "a BOOLEAN"
  Lt {}          -> NotContract "a BOOLEAN"
  Gt {}          -> NotContract "a BOOLEAN"
  Proj {}        -> Skips "a field read: a contract held in a record is not written"
  Lam {}         -> NotContract "a function, not a contract"
  App {}         -> writes "a contract that calls its own rule: HENCE c, and HENCE (c (n PLUS 1)) in a rule that takes a number; every other part is written inline" ["App"]
  AppNamed {}    -> writes "a rule that takes a number, called by name: HENCE (c WITH n IS (n PLUS 1))" ["AppNamed"]
  Update {}      -> NotContract "a record; a contract held in a record is not written"
  Phrase {}      -> NotContract "an unchecked phrase: the type checker resolves it into another form before anything runs"
  IfThenElse {}  -> writes "(IF 1 EQUALS 1 THEN c ELSE c'), the condition fixed at check time" ["IfThenElse"]
  MultiWayIf {}  -> Skips "NOT covered: a guard that reads the ledger (RECALL) can depend on the trace; the generator's IF has a condition that is constant at check time (its one RECALL is in a duty's PROVIDED), and a guard over givens only picks one of the shapes written"
  Regulative {}  -> writes "a duty (PARTY …) or a group (EVERY …)" ["Regulative"]
  Ended {}       -> Skips "NOT covered here: EndingsSpec holds UNTIL and EXPIRES to the answers of a second program (golden/endings-cases.l4)"
  Consider {}    -> Skips "NOT covered: a pattern over the ledger (RECALL) can depend on the trace, as for MultiWayIf; one over givens only picks one of the shapes written"
  Lit {}         -> NotContract "a literal"
  Percent {}     -> NotContract "a NUMBER"
  List {}        -> NotContract "a LIST"
  Where {}       -> Skips "NOT covered: a WHERE alias over a lifecycle noun captures the hand-off's instant (the Lifecycle comment in Syntax.hs), which changes what the contract means; the generator writes the nouns bare (OF THE JOIN) or in brackets (OF (THE JOIN)), never through an alias; an alias over anything else is the contract it binds"
  LetIn {}       -> Skips "NOT covered: a LET alias over a lifecycle noun, as for Where"
  Event {}       -> NotContract "an event, not a contract; the events are the trace's, written as (EVENT P a t) and (WAITUNTIL t)"
  Fetch {}       -> NotContract "a value read from outside the program"
  Env {}         -> NotContract "a value read from outside the program"
  Post {}        -> NotContract "a request sent outside the program"
  Record {}      -> writes "(RECORD|COMMIT|ATTEST `r<i>` IS <i> HENCE c), an event-free step; the fields are guarded below" ["Record"]
  ReadCell {}    -> NotContract "a value read from the ledger"
  Concat {}      -> NotContract "a STRING"
  AsString {}    -> NotContract "a STRING"
  Breach {}      -> writes "BREACH, BREACH BY P<i>, BREACH BY LIST, a terminal; the fields are guarded below" ["Breach"]
  Refuse {}      -> writes "(REFUSE \"r<i>\"), a terminal" ["Refuse"]
  Inert {}       -> NotContract "grammatical scaffolding that evaluates to a boolean identity"
  Lifecycle {}   -> NotContract "a NUMBER, an instant: written inside anchors (OF (THE JOIN)), where it is a value and not a contract"

-- | The two compounds.
coverRBinOp :: RBinOp -> Cover
coverRBinOp = \ case
  ValRUntil -> Skips "NOT covered here: EndingsSpec holds UNTIL and EXPIRES to the answers of a second program (golden/endings-cases.l4)"
  ValRAnd -> writes "RAND" ["RAnd"]
  ValROr  -> writes "ROR" ["ROr"]

-- | Every form a value can take, with no wildcard: a form born in the
-- evaluation and not in the syntax (@ValHeld@ was one) fails the build here
-- until somebody says whether a run can answer with it. 'Value' has no Generic
-- instance, so the witnesses are the forms a run can answer with and the ones
-- the guard names, and the compile-time match is the guard.
coverValue :: Value a -> Cover
coverValue = \ case
  ValNumber {}              -> NotContract "a NUMBER"
  ValString {}              -> NotContract "a STRING"
  ValDate {}                -> NotContract "a DATE"
  ValTime {}                -> NotContract "a TIME"
  ValDateTime {}            -> NotContract "a DATETIME"
  ValNil {}                 -> NotContract "a LIST"
  ValCons {}                -> NotContract "a LIST"
  ValClosure {}             -> NotContract "a function"
  ValObligation {}          -> Writes "a duty, open: the residual of a PARTY duty" (InAnswers ["ValObligation"])
  ValROp {}                 -> Writes "a compound, open: the residual of a RAND or an ROR, and of a group, which is its members' RAND" (InAnswers ["ValROp"])
  ValQuantified {}          -> SkipsUnseen "a group armed and not yet run: the machine runs every group, even over no events, so a residual holds its members" ["ValQuantified"]
  ValNullaryBuiltinFun {}   -> NotContract "a built-in function"
  ValUnaryBuiltinFun {}     -> NotContract "a built-in function"
  ValBinaryBuiltinFun {}    -> NotContract "a built-in function"
  ValConnective {}          -> NotContract "a built-in connective"
  ValTernaryBuiltinFun {}   -> NotContract "a built-in function"
  ValPartialTernary {}      -> NotContract "a built-in function, partly applied"
  ValPartialTernary2 {}     -> NotContract "a built-in function, partly applied"
  ValUnappliedConstructor {} -> NotContract "a constructor, not applied"
  ValConstructor {}         -> Writes "FULFILLED, a constructor of the prelude's own" (InAnswers ["ValConstructor"])
  ValAssumed {}             -> NotContract "an input nobody supplied"
  ValTerm {}                -> NotContract "a value that waits on an input nobody supplied"
  ValEnvironment {}         -> NotContract "an environment"
  ValBreached {}            -> Writes "a breach, settled or provisional (DEONTIC BREACHED, PROVISIONALLY, the mark card S2 added): counted apart in the answers" (InAnswers ["ValBreached", "ValBreached, provisional"])
  ValHeld {}                -> SkipsUnseen "a compound's answer with what it holds beside it (card S2, #1260): the normal form keeps the answer alone, so no run's answer is one; what it makes visible is the provisional mark on a breach, which the answers count" ["ValHeld"]
  ValGroup {}               -> SkipsUnseen "an EVERY … ONCE ALL HAVE still waiting for a member when its events ended, kept so that the next call can still fire its join (legalese/l4-ide#1266): the normal form keeps what it is shown as, so no run's answer is one; what it makes visible is the join across a call, which law C2 measures" ["ValGroup"]

-- | What a step of the deontic log does to the obligation that took it. A
-- total match, as 'coverExpr' is: a new outcome is a compile error until it
-- is classified.
data Effect
  = Looks            -- ^ the obligation stands, and looked at an event or at the end of the stream
  | Settles Bool     -- ^ the obligation is settled; 'True' when it went to its HENCE, 'False' to its LEST or a breach
  | JoinEnds JoinEnd -- ^ a barrier's own step
  | Terminal         -- ^ a BREACH expression was evaluated: no norm took it
  | Compound         -- ^ an AND or OR reduced: it has no site

data JoinEnd = Released | Lost | Stalled
  deriving stock (Eq, Show)

effectOf :: StepOutcome -> Effect
effectOf = \ case
  Waiting         -> Looks
  DS.DroppedByEnd -> Looks
  PartyMismatch   -> Looks
  ActionMismatch  -> Looks
  GuardFailed     -> Looks
  EarlyAct _      -> Looks
  Matched b       -> Settles (hence b)
  Expired b _     -> Settles (hence b)
  Breached _      -> Terminal
  Joined _ _      -> Compound
  JoinReleased    -> JoinEnds Released
  JoinExpired _ _ -> JoinEnds Lost
  JoinFailed _    -> JoinEnds Lost
  JoinStalled     -> JoinEnds Stalled
  where
    hence = \ case
      DS.ToHence  -> True
      DS.ToLest   -> False
      DS.ToBreach -> False

-- | The constructors of a type, by name, from its Generic representation.
class ConNames f where
  conNames' :: Proxy f -> [String]

instance ConNames f => ConNames (D1 c f) where
  conNames' _ = conNames' (Proxy :: Proxy f)

instance (ConNames f, ConNames g) => ConNames (f :+: g) where
  conNames' _ = conNames' (Proxy :: Proxy f) <> conNames' (Proxy :: Proxy g)

instance KnownSymbol name => ConNames (C1 ('MetaCons name fx s) f) where
  conNames' _ = [symbolVal (Proxy :: Proxy name)]

conNames :: forall a. (Generic a, ConNames (Rep a)) => Proxy a -> [String]
conNames _ = conNames' (Proxy :: Proxy (Rep a))

-- | The constructor a value is built with, from its derived 'Show'.
shownName :: Show a => a -> String
shownName = takeWhile (`notElem` (" {(" :: String)) . show

-- | One guarded type: its name, a witness for each constructor, and the
-- guard's answer for a witness. The witnesses are built here because a
-- total match cannot be enumerated; the test checks that they are exactly
-- the constructors of the type, so a constructor added to 'Expr' fails the
-- guard's match at compile time, and a witness list that was not extended
-- fails at run time.
data Guarded
  = forall a. (Show a, Generic a, ConNames (Rep a)) => Guarded Text [a] (a -> Cover)
  | forall a. Show a => Shapes Text [a] (a -> Cover)
    -- ^ the shapes of a field, or a type with no Generic instance: the
    -- witnesses are not checked against a list of constructors

guarded :: [Guarded]
guarded =
  [ Guarded "DeonticModal" [DMust, DMay, DMustNot, DDo] coverModal
  , Guarded "Subject" [Party a e, Every a Nothing () Nothing Nothing] (coverSubject :: Subject () -> Cover)
  , Guarded "Join" [JoinOnce a (AllHave a) Nothing, JoinUpon a (MkUponEach a) Nothing] (coverJoin :: Join () -> Cover)
  , Guarded "Threshold" [AllHave a] (coverThreshold :: Threshold () -> Cover)
  , Guarded "Deadline" [MkDeadline a e Nothing, MkBefore a e] (coverDeadline :: Deadline () -> Cover)
  , Guarded "Opening" [MkOpening {anno = a, offset = e, anchor = Nothing}] (coverOpening :: Opening () -> Cover)
  , Guarded "Anchor" [AnchorJoin a, AnchorDeadline a, AnchorArming a, AnchorAt a e] (coverAnchor :: Anchor () -> Cover)
  , Guarded "LifecyclePoint" [minBound .. maxBound :: LifecyclePoint] coverLifecycle
  , Guarded "Filter" [Who a e, Whose a e] (coverFilter :: Filter () -> Cover)
  , Guarded "Expr" exprWitnesses (coverExpr :: Expr () -> Cover)
  , Guarded "Pattern" [PatVar a (), PatApp a () [], PatCons a (PatVar a ()) (PatVar a ()), PatExpr a e, PatLit a (NumericLit a 0)] (coverPattern :: Pattern () -> Cover)
  , Shapes "RBinOp" [ValRAnd, ValROr] coverRBinOp
  , Shapes "Value" valueWitnesses (coverValue :: Value () -> Cover)
  , Shapes "Every's cast" [Nothing, Just ()] (coverCast :: Maybe () -> Cover)
  , Shapes "Every's IN roll" [Nothing, Just e] (coverRoll :: Maybe (Expr ()) -> Cover)
  , Shapes "Every's filter" [Nothing, Just (Who a e), Just (Whose a e)] (coverEveryFilter :: Maybe (Filter ()) -> Cover)
  , Shapes "BREACH's BY" [Nothing, Just (List a []), Just e] (coverBreachBy :: Maybe (Expr ()) -> Cover)
  , Shapes "BREACH's BECAUSE" [Nothing, Just e] (coverBreachBecause :: Maybe (Expr ()) -> Cover)
  , Shapes "RECORD's recipient" [Nothing, Just e] (coverRecordRecipient :: Maybe (Expr ()) -> Cover)
  , Shapes "RECORD's official flag" [False, True] coverRecordOfficial
  , Shapes "RECORD's HENCE" [Nothing, Just e] (coverRecordHence :: Maybe (Expr ()) -> Cover)
  , Shapes "PROVIDED" [Nothing, Just e] (coverProvided :: Maybe (Expr ()) -> Cover)
  ]
  where
    a = emptyAnno
    e = Lit emptyAnno (NumericLit emptyAnno 0) :: Expr ()

-- | One of each form of 'Value' the guard answers for.
valueWitnesses :: [Value ()]
valueWitnesses =
  [ ValNumber 0, ValString "", ValDate (fromGregorian 2026 1 1), ValTime midnight, ValDateTime fixedNow "UTC"
  , ValNil, ValCons () (), ValClosure unforced unforced unforced
  , ValObligation unforced unforced unforced unforced unforced unforced unforced
  , ValROp unforced ValRAnd unforced unforced, ValQuantified unforced unforced
  , ValNullaryBuiltinFun unforced, ValUnaryBuiltinFun unforced, ValBinaryBuiltinFun unforced
  , ValConnective ConnAnd, ValTernaryBuiltinFun unforced, ValPartialTernary unforced (), ValPartialTernary2 unforced () ()
  , ValUnappliedConstructor unforced, ValConstructor unforced [], ValAssumed unforced Nothing, ValTerm unforced
  , ValEnvironment Map.empty, ValBreached unforced, ValHeld ValNil ValNil
  ]
  where
    -- no field is read: only which constructor it is
    unforced :: x
    unforced = error "a witness's field, which nothing reads"

exprWitnesses :: [Expr ()]
exprWitnesses =
  [ And a e e, Or a e e, RAnd a e e, ROr a e e, Implies a e e, Equals a e e, Not a e
  , Plus a e e, Minus a e e, Times a e e, DividedBy a e e, Modulo a e e, Cons a e e
  , Leq a e e, Geq a e e, Lt a e e, Gt a e e
  , Proj a e (), Lam a (MkGivenSig a []) e, App a () [], AppNamed a () [] Nothing
  , Update a e [] Nothing, Phrase a [], IfThenElse a e e e, MultiWayIf a [] e
  , Regulative a deonton, Ended a [] e Nothing, Consider a e [], e, Percent a e, List a [], Where a e [], LetIn a [] e
  , Event a (MkEvent a e e e False), Fetch a e, Env a e, Post a e e e
  , Record a Nothing e e False Nothing, ReadCell a Nothing False RecallLast e
  , ReadNorm a ReadOutstanding () Nothing DMust () 0 ReadAnyBranch Nothing
  , Concat a [], AsString a e, Breach a Nothing Nothing, Refuse a e
  , Inert a "" InertCtxNone, Lifecycle a LifecycleJoin
  ]
  where
    a = emptyAnno
    e = Lit emptyAnno (NumericLit emptyAnno 0) :: Expr ()
    deonton = MkDeonton
      { anno = a
      , subject = Party a e
      , action = MkAction {anno = a, modal = DMust, action = PatVar a (), provided = Nothing}
      , opens = Nothing
      , due = Nothing
      , until = Nothing
      , join = Nothing
      , hence = Nothing
      , lest = Nothing
      }

-- | Every constructor name the checked tree of a module holds: the capitalised
-- words of its derived 'Show' (the syntax types no longer derive tree-diff's
-- @ToExpr@). A word in the text of a string literal could be taken for one, so
-- the corpus's own strings (parties @P0@…, actions @a0@…, rules @c<k>@) must not
-- be spelled like a constructor; the test that uses it reads only names the
-- guard says the generator writes.
treeNames :: String -> Set.Set String
treeNames = Set.fromList . filter startsUpper . words . map blankOther
  where
    blankOther c = if isAlphaNum c || c == '_' || c == '\'' then c else ' '
    startsUpper w = case w of
      (c : _) -> isUpper c
      []      -> False

-- ---------------------------------------------------------------------------
-- 2. The generator

data GModal = Must | May | Shant | Do
  deriving stock (Eq, Ord, Show, Enum, Bounded)

-- | What a window edge counts from: not at all, one of the three lifecycle
-- nouns as @OF THE …@ or as the value @OF (THE …)@, or an instant.
data Anch = Plain | OfArming | OfDeadline | OfJoin | OfValArming | OfValDeadline | OfValJoin | OfInstant
  deriving stock (Eq, Show)

data Win
  = NoWin
  | Within Anch
  | WithinParam Anch
    -- ^ @WITHIN (n PLUS d)@, in a rule that takes the number @n@ (a contract that calls itself with another)
  | After Anch
  | AfterWithin Anch Anch
  deriving stock (Eq, Show)

-- | A duty's @PROVIDED@: none, a guard on the clock (@THE TIME OF THE ACTION@), or one that
-- reads the cell its parent @COMMIT@ or @ATTEST@ wrote (@RECALL OFFICIAL's@; the
-- parent is numbered just before it).
data Guard = NoGuard | InstantGuard | RecallGuard
  deriving stock (Eq, Show)

-- | The join line of a group: none (a distributive group), @ONCE ALL HAVE@
-- and @UPON EACH@, each with or without its own @WITHIN@.
data GJoin = NoJoin | Once | OnceWithin | Upon | UponWithin
  deriving stock (Eq, Show)

-- | The terminals: FULFILLED, and the forms of BREACH (@BY p@, bare, @BY LIST a, b@,
-- @BY p BECAUSE "…"@), and REFUSE.
data Terminal' = Fulfilled | BreachBy | BreachBare | BreachByList | BreachBecause | RefuseT
  deriving stock (Eq, Show)

-- | The write of a RECORD: to the acting party's own ledger, to the official
-- record (@COMMIT@, and @ATTEST@, which is stored as one), or to another
-- party's ledger (@RECORD q's@, the recipient-qualified write).
data RecKind = RecPlain | RecCommit | RecAttest | RecAdvise
  deriving stock (Eq, Show)

-- | How a group's cast is written: @EVERY p IN (LIST …)@; with a cast word,
-- @EVERY P5 p IN (LIST P5)@ (a group of one); and with no @IN@, the roll read
-- from the filter's @elem@, @EVERY p WHO elem p (LIST …)@. (@EVERY P5 p@, with
-- neither an @IN@ nor an @elem@, is refused when it runs: "EVERY has nothing to
-- draw its cast from".)
data Roll = RollIn | RollCast | RollWho
  deriving stock (Eq, Show)

-- | A contract that calls itself: in its HENCE, as it is (@HENCE c@), or with
-- the next number (@HENCE c (n PLUS 1)@, positionally or by name).
data Recur = RepSelf | RepCounted | RepNamed
  deriving stock (Eq, Show)

-- | A contract, numbered. A duty and a terminal take one number; a group
-- takes one per member (its members are the parties numbered from its own
-- number up); so the party of a duty and the action of a node are the
-- node's number.
data Node = Node {nid :: Int, form :: Form}
  deriving stock (Eq, Show)

data Form
  = FDuty GModal Win Guard (Maybe Node) (Maybe Node)
    -- ^ modal, window, guard, HENCE, LEST
  | FGroup GModal GJoin Int Bool Roll (Maybe Node) (Maybe Node)
    -- ^ modal, join line, members, whether each member's deadline is its own, how the cast is written, HENCE, LEST
  | FAnd Node Node
  | FOr Node Node
  | FTerm Terminal'
  | FRecord RecKind Node
  | FIf Bool Node Node
  | FSelf Recur
    -- ^ the contract's own rule, called: not an occurrence of its own (it is
    -- the duty that holds it, armed again)
  deriving stock (Eq, Show)

-- | The rows of the table: the construct, and for the obligations the modal.
data Row
  = RDuty GModal | RBarrier GModal | RFork GModal | RDistrib GModal
  | RRand | RRor | RFulfilled | RBreach | RRefuse | RRecord | RIf
  | RSelf  -- ^ not in the table: a call of the contract's own rule is no occurrence
  deriving stock (Eq, Ord, Show)

allRows :: [Row]
allRows =
  [ f m | f <- [RDuty, RBarrier, RFork, RDistrib], m <- [minBound .. maxBound] ]
    <> [RRand, RRor, RFulfilled, RBreach, RRefuse, RRecord, RIf]

-- | The row of a node, a total match on the generator's own form.
rowOf :: Form -> Row
rowOf = \ case
  FDuty m _ _ _ _ -> RDuty m
  FGroup m j _ _ _ _ _ -> case j of
    NoJoin     -> RDistrib m
    Once       -> RBarrier m
    OnceWithin -> RBarrier m
    Upon       -> RFork m
    UponWithin -> RFork m
  FAnd {}  -> RRand
  FOr {}   -> RRor
  FTerm t  -> case t of
    Fulfilled -> RFulfilled
    BreachBy  -> RBreach
    BreachBare -> RBreach
    BreachByList -> RBreach
    BreachBecause -> RBreach
    RefuseT   -> RRefuse
  FRecord _ _ -> RRecord
  FIf {}    -> RIf
  FSelf _   -> RSelf

-- | The classes nested pairs are counted in: a parent and a child, with the
-- modal and the length of the roll forgotten.
data Class = CDuty | CBarrier | CFork | CDistrib | CAnd | COr | CFulfilled | CBreach | CRefuse | CRecord | CIf | CSelf
  deriving stock (Eq, Ord, Show, Enum, Bounded)

-- | The classes of the table: every class but a contract's call of itself.
tableClasses :: [Class]
tableClasses = [ c | c <- [minBound .. maxBound], c /= CSelf ]

classOf :: Row -> Class
classOf = \ case
  RDuty _    -> CDuty
  RBarrier _ -> CBarrier
  RFork _    -> CFork
  RDistrib _ -> CDistrib
  RRand      -> CAnd
  RRor       -> COr
  RFulfilled -> CFulfilled
  RBreach    -> CBreach
  RRefuse    -> CRefuse
  RRecord    -> CRecord
  RIf        -> CIf
  RSelf      -> CSelf

-- | Which classes can have a child: a duty and a group through HENCE and LEST
-- (a distributive group has neither), a compound through its operands, a
-- record through its HENCE, an IF through its branches.
parentClasses :: [Class]
parentClasses = [CDuty, CBarrier, CFork, CAnd, COr, CRecord, CIf]

-- | The direct children of a node.
children :: Node -> [Node]
children (Node _ f) = case f of
  FDuty _ _ _ h l  -> toList h <> toList l
  FGroup _ _ _ _ _ h l -> toList h <> toList l
  FAnd a b         -> [a, b]
  FOr a b          -> [a, b]
  FTerm _          -> []
  FRecord _ k      -> [k]
  FIf _ t e        -> [t, e]
  FSelf _          -> []

descendants :: Node -> [Node]
descendants n = n : concatMap descendants (children n)

-- | Number the nodes of a contract from the given number, in source order.
number :: Int -> Node -> (Node, Int)
number i (Node _ f) = case f of
  FDuty m w g h l ->
    let (h', i1) = numMaybe (i + 1) h
        (l', i2) = numMaybe i1 l
    in (Node i (FDuty m w g h' l'), i2)
  FGroup m j n v r h l ->
    let (h', i1) = numMaybe (i + n) h
        (l', i2) = numMaybe i1 l
    in (Node i (FGroup m j n v r h' l'), i2)
  FAnd a b ->
    let (a', i1) = number (i + 1) a
        (b', i2) = number i1 b
    in (Node i (FAnd a' b'), i2)
  FOr a b ->
    let (a', i1) = number (i + 1) a
        (b', i2) = number i1 b
    in (Node i (FOr a' b'), i2)
  FTerm t -> (Node i (FTerm t), i + 1)
  FRecord rk k ->
    let (k', i1) = number (i + 1) k
    in (Node i (FRecord rk k'), i1)
  FSelf r -> (Node i (FSelf r), i + 1)
  FIf b t e ->
    let (t', i1) = number (i + 1) t
        (e', i2) = number i1 e
    in (Node i (FIf b t' e'), i2)
  where
    numMaybe j = \ case
      Nothing -> (Nothing, j)
      Just c  -> let (c', j') = number j c in (Just c', j')

tshow :: Show a => a -> Text
tshow = Text.pack . show

party, action :: Int -> Text
party i = "P" <> tshow i
action i = "a" <> tshow i

-- | A deadline, an opening and a join deadline, a function of the node's
-- number, so that two nodes of a contract often differ and sometimes tie.
dur, openAt, joinDur, instantAt :: Int -> Text
dur i = tshow (2 + (3 * i) `mod` 7)
openAt i = tshow (2 + i `mod` 2)
joinDur i = tshow (1 + i `mod` 3)
instantAt i = tshow (4 + i `mod` 5)

-- | The L4 source of a contract, a total function of the ADT.
render :: Node -> Text
render (Node i f) = case f of
  FDuty m w g h l ->
    "(PARTY " <> party i <> " " <> modalText m <> " " <> action i
      <> guardText i g <> windowText i w <> clause "HENCE" h <> clause "LEST" l <> ")"
  FGroup m j n v r h l ->
    "(EVERY " <> rollText i n r <> modalText m <> " " <> action i <> " WITHIN " <> memberDeadline i n v <> joinText i j
      <> clause "HENCE" h <> clause "LEST" l <> ")"
  FAnd a b -> "(" <> render a <> " RAND " <> render b <> ")"
  FOr a b  -> "(" <> render a <> " ROR " <> render b <> ")"
  FTerm t -> case t of
    Fulfilled -> "FULFILLED"
    BreachBy  -> "(BREACH BY " <> party i <> ")"
    BreachBare -> "BREACH"
    BreachByList -> "(BREACH BY LIST " <> party i <> ", " <> party (i + 1) <> ")"
    BreachBecause -> "(BREACH BY " <> party i <> " BECAUSE \"b" <> tshow i <> "\")"
    RefuseT   -> "(REFUSE \"r" <> tshow i <> "\")"
  FRecord rk k -> "(" <> recordText i rk <> " HENCE " <> render k <> ")"
  FIf b t e -> "(IF " <> (if b then "1 EQUALS 1" else "1 EQUALS 2") <> " THEN " <> render t <> " ELSE " <> render e <> ")"
  FSelf r -> case r of
    RepSelf    -> selfMark
    RepCounted -> "(" <> selfMark <> " (n PLUS 1))"
    RepNamed   -> "(" <> selfMark <> " WITH n IS (n PLUS 1))"
  where
    clause kw = maybe "" (\ c -> " " <> kw <> " " <> render c)

-- | Where a contract's own rule is named: filled in with the rule's name when
-- the module is written, which is when the contract learns its name.
selfMark :: Text
selfMark = "\167SELF\167"

-- | The cast of a group: see 'Roll'.
rollText :: Int -> Int -> Roll -> Text
rollText i n = \ case
  RollIn   -> "p IN (LIST " <> Text.intercalate ", " [ party (i + k) | k <- [0 .. n - 1] ] <> ") "
  RollCast -> party i <> " p IN (LIST " <> party i <> ") "
  RollWho  -> "p WHO elem p (LIST " <> Text.intercalate ", " [ party (i + k) | k <- [0 .. n - 1] ] <> ") "

-- | The write of a record: see 'RecKind'.
recordText :: Int -> RecKind -> Text
recordText i = \ case
  RecPlain  -> "RECORD `r" <> tshow i <> "` IS " <> tshow i
  RecCommit -> "COMMIT `r" <> tshow i <> "` IS " <> tshow i
  RecAttest -> "ATTEST `r" <> tshow i <> "` IS " <> tshow i
  RecAdvise -> "RECORD " <> party i <> "'s `r" <> tshow i <> "` IS " <> tshow i

-- | The deadline of an act of a group: one for all, or one for each member,
-- by an @IF@ on the member.
memberDeadline :: Int -> Int -> Bool -> Text
memberDeadline i n each
  | not each || n < 2 = dur i
  | otherwise = "(" <> chain 0 <> ")"
  where
    chain k
      | k >= n - 1 = dur (i + k)
      | otherwise = "IF p EQUALS " <> party (i + k) <> " THEN " <> dur (i + k) <> " ELSE " <> chain (k + 1)

modalText :: GModal -> Text
modalText = \ case
  Must  -> "MUST"
  May   -> "MAY"
  Shant -> "SHANT"
  Do    -> "DO"

guardText :: Int -> Guard -> Text
guardText i = \ case
  NoGuard      -> ""
  InstantGuard -> " PROVIDED THE TIME OF THE ACTION GREATER THAN 2"
  RecallGuard  -> " PROVIDED (RECALL OFFICIAL's `r" <> tshow (i - 1) <> "`) EQUALS JUST " <> tshow (i - 1)

anchorText :: Int -> Anch -> Text
anchorText i = \ case
  Plain         -> ""
  OfArming      -> " OF THE ARMING"
  OfDeadline    -> " OF THE DEADLINE"
  OfJoin        -> " OF THE JOIN"
  OfValArming   -> " OF (THE ARMING)"
  OfValDeadline -> " OF (THE DEADLINE)"
  OfValJoin     -> " OF (THE JOIN)"
  OfInstant     -> " OF " <> instantAt i

windowText :: Int -> Win -> Text
windowText i = \ case
  NoWin             -> ""
  Within a          -> " WITHIN " <> dur i <> anchorText i a
  WithinParam a     -> " WITHIN (n PLUS " <> dur i <> ")" <> anchorText i a
  After a           -> " AFTER " <> openAt i <> anchorText i a
  AfterWithin a1 a2 -> " AFTER " <> openAt i <> anchorText i a1 <> " WITHIN " <> dur i <> anchorText i a2

joinText :: Int -> GJoin -> Text
joinText i = \ case
  NoJoin     -> ""
  Once       -> " ONCE ALL HAVE"
  OnceWithin -> " ONCE ALL HAVE WITHIN " <> joinDur i
  Upon       -> " UPON EACH"
  UponWithin -> " UPON EACH WITHIN " <> joinDur i

-- Builders for the kinds; the numbers are filled in by 'number'.

mk :: Form -> Node
mk = Node 0

term :: Terminal' -> Node
term = mk . FTerm

duty :: GModal -> Win -> Node
duty m w = mk (FDuty m w NoGuard Nothing Nothing)

dutyWith :: GModal -> Win -> Maybe Node -> Maybe Node -> Node
dutyWith m w h l = mk (FDuty m w NoGuard h l)

group :: GModal -> GJoin -> Int -> Maybe Node -> Maybe Node -> Node
group m j n h l = mk (FGroup m j n False RollIn h l)

-- | A group whose members have a deadline each, so that one can lapse while
-- another is still open.
groupEach :: GModal -> GJoin -> Int -> Maybe Node -> Maybe Node -> Node
groupEach m j n h l = mk (FGroup m j n True RollIn h l)

-- | A chain of one: a MUST whose HENCE is the node.
thenHence :: Node -> Node
thenHence c = dutyWith Must (Within Plain) (Just c) Nothing

thenLest :: Node -> Node
thenLest c = dutyWith Must (Within Plain) Nothing (Just c)

-- | The kinds a contract of one part is made of, and that pairs are made of.
-- A kind is a shape, not a draw: each is a distinct combination of a
-- construct, its modal, its window and what it hands on to.
baseKinds :: [(Text, Node)]
baseKinds =
  [ ("FULFILLED", term Fulfilled)
  , ("BREACH BY", term BreachBy)
  , ("REFUSE", term RefuseT)
  , ("MUST", duty Must w)
  , ("MAY", duty May w)
  , ("SHANT", duty Shant w)
  , ("DO", duty Do w)
  , ("MUST AFTER..WITHIN", duty Must (AfterWithin Plain Plain))
  , ("MUST AFTER (no closing edge)", duty Must (After Plain))
  , ("MUST (no window)", duty Must NoWin)
  , ("MUST PROVIDED THE TIME OF THE ACTION", mk (FDuty Must w InstantGuard Nothing Nothing))
  , ("MUST HENCE FULFILLED", dutyWith Must w (Just (term Fulfilled)) Nothing)
  , ("MUST LEST BREACH BY", dutyWith Must w Nothing (Just (term BreachBy)))
  , ("MUST HENCE REFUSE", dutyWith Must w (Just (term RefuseT)) Nothing)
  , ("MUST HENCE MUST", thenHence (duty Must w))
  , ("MUST LEST MUST", thenLest (duty Must w))
  , ("MUST HENCE MUST OF THE ARMING", thenHence (duty Must (Within OfArming)))
  , ("MUST HENCE MUST OF THE DEADLINE", thenHence (duty Must (Within OfDeadline)))
  , ("MUST HENCE MUST OF THE JOIN", thenHence (duty Must (Within OfJoin)))
  , ("MUST LEST MUST OF THE DEADLINE", thenLest (duty Must (Within OfDeadline)))
  , ("MUST HENCE MUST OF (THE JOIN)", thenHence (duty Must (Within OfValJoin)))
  , ("MUST HENCE MUST OF instant", thenHence (duty Must (Within OfInstant)))
  , ("MUST LEST MUST AFTER OF (THE DEADLINE) WITHIN OF (THE ARMING)", thenLest (duty Must (AfterWithin OfValDeadline OfValArming)))
  , ("SHANT HENCE MUST (kept)", dutyWith Shant w (Just (duty Must w)) Nothing)
  , ("SHANT LEST MUST OF THE JOIN (the violating act)", dutyWith Shant w Nothing (Just (duty Must (Within OfJoin))))
  , ("MAY HENCE MUST", dutyWith May w (Just (duty Must w)) Nothing)
  , ("MAY LEST MUST OF THE ARMING", dutyWith May w Nothing (Just (duty Must (Within OfArming))))
  , ("DO HENCE MUST LEST MUST", dutyWith Do w (Just (duty Must w)) (Just (duty Must w)))
  , ("MUST HENCE (RAND)", thenHence (mk (FAnd (duty Must w) (duty Shant w))))
  , ("MUST LEST (ROR)", thenLest (mk (FOr (duty Must w) (duty May w))))
  , ("MUST HENCE RECORD", thenHence (mk (FRecord RecPlain (duty Must w))))
  , ("MUST HENCE IF true", thenHence (mk (FIf True (duty Must w) (term Fulfilled))))
  , ("MUST LEST IF false", thenLest (mk (FIf False (term Fulfilled) (duty Must w))))
  , ("EVERY MUST ONCE ALL HAVE (1)", group Must Once 1 (Just (term Fulfilled)) Nothing)
  , ("EVERY MUST ONCE ALL HAVE (2) LEST BREACH BY", group Must Once 2 (Just (term Fulfilled)) (Just (term BreachBy)))
  , ("EVERY MUST ONCE ALL HAVE (3) HENCE MUST", group Must Once 3 (Just (duty Must w)) Nothing)
  , ("EVERY MAY ONCE ALL HAVE (2)", group May Once 2 (Just (term Fulfilled)) Nothing)
  , ("EVERY SHANT ONCE ALL HAVE (2) LEST BREACH BY", group Shant Once 2 (Just (term Fulfilled)) (Just (term BreachBy)))
  , ("EVERY DO ONCE ALL HAVE (2)", group Do Once 2 (Just (term Fulfilled)) Nothing)
  , ("EVERY MUST ONCE ALL HAVE WITHIN (2) LEST MUST", group Must OnceWithin 2 (Just (term Fulfilled)) (Just (duty Must w)))
  , ("EVERY MUST UPON EACH (2) HENCE MUST OF THE ARMING LEST BREACH BY", group Must Upon 2 (Just (duty Must (Within OfArming))) (Just (term BreachBy)))
  , ("EVERY MAY UPON EACH (2)", group May Upon 2 (Just (term Fulfilled)) Nothing)
  , ("EVERY SHANT UPON EACH (2) LEST BREACH BY", group Shant Upon 2 (Just (term Fulfilled)) (Just (term BreachBy)))
  , ("EVERY DO UPON EACH WITHIN (3)", group Do UponWithin 3 (Just (term Fulfilled)) Nothing)
  , ("EVERY MUST (2), no join line", group Must NoJoin 2 Nothing Nothing)
  , ("EVERY SHANT (3), no join line", group Shant NoJoin 3 Nothing Nothing)
  , ("EVERY MAY (2), no join line", group May NoJoin 2 Nothing Nothing)
  , ("EVERY DO (2), no join line", group Do NoJoin 2 Nothing Nothing)
  , ("EVERY MUST ONCE ALL HAVE (3), a deadline each, LEST BREACH BY", groupEach Must Once 3 (Just (term Fulfilled)) (Just (term BreachBy)))
  , ("EVERY SHANT ONCE ALL HAVE (3), a deadline each, LEST BREACH BY", groupEach Shant Once 3 (Just (term Fulfilled)) (Just (term BreachBy)))
  , ("EVERY MUST UPON EACH (3), a deadline each, LEST BREACH BY", groupEach Must Upon 3 (Just (term Fulfilled)) (Just (term BreachBy)))
  , ("EVERY SHANT UPON EACH (3), a deadline each, LEST BREACH BY", groupEach Shant Upon 3 (Just (term Fulfilled)) (Just (term BreachBy)))
  , ("EVERY MUST (3), no join line, a deadline each", groupEach Must NoJoin 3 Nothing Nothing)
  , ("EVERY SHANT (3), no join line, a deadline each", groupEach Shant NoJoin 3 Nothing Nothing)
  , ("BREACH (bare)", term BreachBare)
  , ("BREACH BY LIST", term BreachByList)
  , ("BREACH BY .. BECAUSE", term BreachBecause)
  , ("MUST HENCE BREACH (bare)", dutyWith Must w (Just (term BreachBare)) Nothing)
  , ("MAY LEST BREACH (bare, kept)", dutyWith May w Nothing (Just (term BreachBare)))
  , ("MUST LEST BREACH BY LIST", dutyWith Must w Nothing (Just (term BreachByList)))
  , ("MUST LEST BREACH BY .. BECAUSE", dutyWith Must w Nothing (Just (term BreachBecause)))
  , ("COMMIT HENCE MUST", mk (FRecord RecCommit (duty Must w)))
  , ("ATTEST HENCE MUST", mk (FRecord RecAttest (duty Must w)))
  , ("RECORD recipient's HENCE MUST", mk (FRecord RecAdvise (duty Must w)))
  , ("COMMIT HENCE MUST PROVIDED RECALL", mk (FRecord RecCommit (mk (FDuty Must w RecallGuard Nothing Nothing))))
  , ("EVERY cast MUST ONCE ALL HAVE (1)", mk (FGroup Must Once 1 False RollCast (Just (term Fulfilled)) Nothing))
  , ("EVERY WHO elem, no IN, MUST ONCE ALL HAVE (2)", mk (FGroup Must Once 2 False RollWho (Just (term Fulfilled)) Nothing))
  , ("MUST repeats, counted", dutyWith Must (WithinParam Plain) (Just (mk (FSelf RepCounted))) Nothing)
  , ("MUST repeats, counted, by name", dutyWith Must (WithinParam Plain) (Just (mk (FSelf RepNamed))) Nothing)
  , ("RECORD HENCE MUST", mk (FRecord RecPlain (duty Must w)))
  , ("IF true THEN MUST ELSE FULFILLED", mk (FIf True (duty Must w) (term Fulfilled)))
  , ("MUST RAND SHANT", mk (FAnd (duty Must w) (duty Shant w)))
  , ("MUST ROR MAY", mk (FOr (duty Must w) (duty May w)))
  ]
  where
    w = Within Plain

-- | A group of each modal that is not a MUST, of each join line and of 1 to 3
-- members, so that every cell of a group row is reached by more than one
-- contract: a MAY, SHANT or DO group is otherwise seen in one or two.
groupGrid :: [(Text, Node)]
groupGrid =
  [ ("EVERY " <> m <> " " <> j <> " (" <> tshow n <> ")", group md jn n (Just (term Fulfilled)) Nothing)
  | (m, md) <- [("MAY", May), ("SHANT", Shant), ("DO", Do)], (j, jn) <- [("ONCE ALL HAVE", Once), ("UPON EACH", Upon)], n <- [1, 2, 3 :: Int] ]
  <>
  [ ("EVERY " <> m <> " (" <> tshow n <> "), no join line", group md NoJoin n Nothing Nothing)
  | (m, md) <- [("MAY", May), ("SHANT", Shant), ("DO", Do)], n <- [1, 2, 3 :: Int] ]
  <>
  -- a prohibition is kept when its deadline passes, which is all at once unless
  -- each member has a deadline of its own: only then is one partly done
  [ ("EVERY SHANT " <> j <> " (" <> tshow n <> "), a deadline each", groupEach Shant jn n (if jn == NoJoin then Nothing else Just (term Fulfilled)) Nothing)
  | (j, jn) <- [("ONCE ALL HAVE", Once), ("UPON EACH", Upon), ("no join line", NoJoin)], n <- [2, 3 :: Int] ]
  <>
  -- and with the roll named by the filter's elem
  [ ("EVERY SHANT (" <> tshow n <> "), no join line, a deadline each, WHO elem", mk (FGroup Shant NoJoin n True RollWho Nothing Nothing))
  | n <- [2, 3 :: Int] ]

-- | A duty of each modal that is not a MUST, for the contexts below.
modalDuties :: [(Text, Node)]
modalDuties = [ (m, duty md (Within Plain)) | (m, md) <- [("MAY", May), ("SHANT", Shant), ("DO", Do)] ]

-- | Each duty modal and each group beside a duty's HENCE and LEST, so that a
-- duty or a group of any modal is also seen not started.
wrappedKinds :: [(Text, Node)]
wrappedKinds =
  [ ("MUST HENCE " <> n, thenHence c) | (n, c) <- modalDuties <> groupGrid <> mustGroups ]
    <> [ ("MUST LEST " <> n, thenLest c) | (n, c) <- modalDuties ]
    <> [ ("SHANT HENCE " <> n, dutyWith Shant (Within Plain) (Just c) Nothing) | (n, c) <- modalDuties ]
  where
    mustGroups =
      [ ("EVERY MUST ONCE ALL HAVE (2)", group Must Once 2 (Just (term Fulfilled)) Nothing)
      , ("EVERY MUST UPON EACH (2)", group Must Upon 2 (Just (term Fulfilled)) Nothing)
      , ("EVERY MUST (2), no join line", group Must NoJoin 2 Nothing Nothing)
      ]

-- | A duty that calls itself, of each modal, with each shape of window: armed
-- once more after each act, so one instance done and one open, which is a duty
-- partly done.
repeatKinds :: [(Text, Node)]
repeatKinds =
  [ (m <> " repeats" <> wn, dutyWith md win (Just (mk (FSelf RepSelf))) Nothing)
  | (m, md) <- [("MUST", Must), ("MAY", May), ("SHANT", Shant), ("DO", Do)]
  , (wn, win) <- [("", Within Plain), (", AFTER..WITHIN", AfterWithin Plain Plain), (", no window", NoWin), (", OF THE ARMING", Within OfArming)] ]

-- | A choice a side of which a MAY wins (it acts first in the @prompt@ script),
-- so that each group and each modal, and what a duty would have handed on to, is
-- also seen dropped.
droppedKinds :: [(Text, Node)]
droppedKinds =
  [ ("MAY ROR " <> n, mk (FOr (duty May w) c)) | (n, c) <- inner ]
  where
    w = Within Plain
    inner =
      modalDuties
        <> [ ("MUST HENCE " <> n, thenHence c) | (n, c) <- modalDuties ]
        <> [ ("MUST LEST " <> n, thenLest c) | (n, c) <- modalDuties ]
        <> [ ("MUST HENCE " <> rn <> " HENCE MUST", thenHence (mk (FRecord rk (duty Must w))))
           | (rn, rk) <- [("RECORD", RecPlain), ("COMMIT", RecCommit), ("ATTEST", RecAttest), ("RECORD recipient's", RecAdvise)] ]
        <> [ ("MUST HENCE IF true", thenHence (mk (FIf True (duty Must w) (term Fulfilled))))
           , ("MUST HENCE IF false", thenHence (mk (FIf False (term Fulfilled) (duty Must w))))
           , ("MUST LEST IF true", thenLest (mk (FIf True (duty Must w) (term Fulfilled)))) ]
        <> groupGrid
        <> [ ("EVERY MUST " <> j <> " (" <> tshow n <> ")", group Must jn n (if jn == NoJoin then Nothing else Just (term Fulfilled)) Nothing)
           | (j, jn) <- [("ONCE ALL HAVE", Once), ("UPON EACH", Upon), ("no join line", NoJoin)], n <- [1, 2, 3 :: Int] ]

-- | A contract for every parent class that can have a child, holding every
-- class of child: so that "every construct nested in every other" is a
-- property of the enumeration and not a hope of the pairs.
nestKinds :: [(Text, Node)]
nestKinds =
  [ (p <> " > " <> c, wrap child) | (p, wrap) <- parents, (c, child) <- childShapes ]
  where
    parents =
      [ ("MUST HENCE", thenHence)
      , ("MUST LEST", thenLest)
      , ("EVERY MUST ONCE ALL HAVE (2) HENCE", \ c -> group Must Once 2 (Just c) Nothing)
      , ("EVERY MUST UPON EACH (2) HENCE", \ c -> group Must Upon 2 (Just c) Nothing)
      , ("RECORD HENCE", mk . FRecord RecPlain)
      , ("IF true THEN", \ c -> mk (FIf True c (term Fulfilled)))
      , ("IF false ELSE", \ c -> mk (FIf False (term Fulfilled) c))
      ]
    w = Within Plain
    childShapes =
      [ ("MUST", duty Must w)
      , ("EVERY MUST ONCE ALL HAVE (2)", group Must Once 2 (Just (term Fulfilled)) Nothing)
      , ("EVERY MUST UPON EACH (2)", group Must Upon 2 (Just (term Fulfilled)) Nothing)
      , ("EVERY MUST (2), no join line", group Must NoJoin 2 Nothing Nothing)
      , ("RAND", mk (FAnd (duty Must w) (duty Shant w)))
      , ("ROR", mk (FOr (duty Must w) (duty May w)))
      , ("FULFILLED", term Fulfilled)
      , ("BREACH BY", term BreachBy)
      , ("REFUSE", term RefuseT)
      , ("RECORD", mk (FRecord RecPlain (duty Must w)))
      , ("IF", mk (FIf True (duty Must w) (term Fulfilled)))
      ]

-- | The parts of a pair in the @full@ scope: one of each shape of
-- continuation and of group, each terminal, and each modal. The anchor
-- spellings that are only variants of one another stay in the contracts of
-- one kind: an anchor's meaning is within a chain, and a pair of chains
-- adds none.
pairKindNames :: [Text]
pairKindNames =
  [ "FULFILLED", "BREACH BY", "REFUSE"
  , "MUST", "MAY", "SHANT", "DO", "MUST AFTER..WITHIN", "MUST PROVIDED THE TIME OF THE ACTION"
  , "MUST HENCE FULFILLED", "MUST LEST BREACH BY", "MUST HENCE MUST", "MUST LEST MUST"
  , "MUST HENCE MUST OF THE ARMING", "MUST HENCE MUST OF THE JOIN", "MUST LEST MUST OF THE DEADLINE"
  , "SHANT HENCE MUST (kept)", "MAY HENCE MUST", "DO HENCE MUST LEST MUST"
  , "MUST HENCE (RAND)", "MUST LEST (ROR)", "MUST HENCE RECORD", "MUST HENCE IF true"
  , "EVERY MUST ONCE ALL HAVE (1)", "EVERY MUST ONCE ALL HAVE (2) LEST BREACH BY"
  , "EVERY MUST ONCE ALL HAVE (3) HENCE MUST", "EVERY MAY ONCE ALL HAVE (2)"
  , "EVERY SHANT ONCE ALL HAVE (3), a deadline each, LEST BREACH BY"
  , "EVERY MUST ONCE ALL HAVE WITHIN (2) LEST MUST"
  , "EVERY MUST UPON EACH (2) HENCE MUST OF THE ARMING LEST BREACH BY"
  , "EVERY SHANT UPON EACH (2) LEST BREACH BY"
  , "EVERY MUST (2), no join line", "EVERY SHANT (3), no join line, a deadline each"
  , "RECORD HENCE MUST", "IF true THEN MUST ELSE FULFILLED", "MUST RAND SHANT", "MUST ROR MAY"
  ]

-- | The parts of a pair in the default scope: the terminals and one of each
-- construct and of each class of child, enough to nest every class in a
-- @RAND@ and in an @ROR@ with every other.
coreKindNames :: [Text]
coreKindNames =
  [ "FULFILLED", "BREACH BY", "REFUSE", "MUST"
  , "EVERY MUST ONCE ALL HAVE (2) LEST BREACH BY"
  , "EVERY MUST UPON EACH (2) HENCE MUST OF THE ARMING LEST BREACH BY"
  , "EVERY MAY ONCE ALL HAVE (2)", "EVERY SHANT UPON EACH (2) LEST BREACH BY", "EVERY DO (2), no join line"
  , "RECORD HENCE MUST", "IF true THEN MUST ELSE FULFILLED", "MUST RAND SHANT", "MUST ROR MAY"
  ]

-- ---------------------------------------------------------------------------
-- The events, the scripts and the cuts

-- | One event of a trace: an idle tick, or party @p@ doing action @a@ (an
-- action no node owns is 'wrongAct') at a time.
data Ev = Tick Int | Act Int Int Int | Wrong Int Int
  deriving stock (Eq, Show)

evTime :: Ev -> Int
evTime = \ case
  Tick t    -> t
  Act _ _ t -> t
  Wrong _ t -> t

evText :: Ev -> Text
evText = \ case
  Tick t    -> "(WAITUNTIL " <> tshow t <> ")"
  Act p a t -> "(EVENT " <> party p <> " " <> action a <> " " <> tshow t <> ")"
  Wrong p t -> "(EVENT " <> party p <> " awrong " <> tshow t <> ")"

-- | The (party, action) pairs of a contract, in source order; a group's
-- members in roll order.
actors :: Node -> [(Int, Int)]
actors root = concat [ go n | n <- descendants root ]
  where
    go (Node i f) = case f of
      FDuty {}        -> [(i, i)]
      FGroup _ _ k _ _ _ _ -> [ (i + j, i) | j <- [0 .. k - 1] ]
      _               -> []

-- | The event lists a contract is cut over.
--
--   * @prompt@: every party does its action, in source order, one a tick
--     apart: acts that are on time, chains that advance, prohibitions broken.
--   * @early@: nobody acts, and the ticks stop while some deadlines are
--     past and others not: one side of a choice lost and the other open.
--   * @idle@: nobody acts; ticks past every deadline: obligations that
--     expire, prohibitions that are kept, permissions that lapse.
--   * @half@: every second party does its action and the others do an action
--     that is not theirs, and then the ticks: groups left partly done, one
--     side of a compound settled and the other not, a mismatch of action.
scripts :: Node -> [(Text, [Ev])]
scripts root = nubOn snd [("prompt", prompt), ("early", early), ("idle", idle), ("half", half)]
  where
    as = actors root
    prompt = [ Act p a t | ((p, a), t) <- zip as [1 ..] ]
    early = [Tick 3, Tick 6]
    idle = [Tick 10, Tick 20, Tick 30, Tick 40]
    half = [ if even k then Act p a t else Wrong p t | (k, ((p, a), t)) <- zip [0 :: Int ..] (zip as [1 ..]) ]
      <> [Tick 10, Tick 20, Tick 30]
    nubOn f = go []
      where
        go _ [] = []
        go seen (x : xs) | f x `elem` seen = go seen xs
                         | otherwise = x : go (f x : seen) xs

-- | Where C2 cuts a trace of @n@ events, as the lengths at which the calls
-- end: in two at every place, the end included (so that the second call is
-- given nothing), with a call for every event (BreachClocksSpec's @cuts@), and,
-- for a trace of two events, which a call for every event does not make three
-- calls of, in three with an empty call in the middle and with an empty call at
-- the end.
cutEnds :: Int -> [[Int]]
cutEnds n = [ [j, n] | j <- [1 .. n] ] <> [ [1 .. n] | n > 2 ] <> [ ends | n == 2, ends <- [[1, 1, 2], [1, 2, 2]] ]

-- | The events @a + 1@ to @b@ of a script, as an L4 list: written out in the
-- directive, so that a directive that fails reads whole. (Given by name, each
-- slice defined once beside the rule, they cost the type checker as much:
-- 1,000 directives of eight events checked in 1.8 CPU s with the lists written
-- out and 1.8 with a definition for every slice, on nye on 2026-12-24 with
-- @l4 check@. One list per script with @take@ and @drop@ from the prelude
-- checked in 0.9, of which 0.2 is importing the prelude.)
listOf :: [Ev] -> (Int, Int) -> Text
listOf evs (a, b)
  | a >= b    = "EMPTY"
  | otherwise = "(LIST " <> Text.intercalate ", " (map evText (take (b - a) (drop a evs))) <> ")"

-- | The text of a nested @EVALTRACE@: the contract (given as the expression that
-- runs it) over the slices of a
-- script's events, each a call that starts at the last event of the calls
-- before it (BreachClocksSpec's @inCalls@).
callsOver :: Text -> [Ev] -> [(Int, Int)] -> Text
callsOver base evs = foldl' call base
  where
    call c sl@(a, _) = "(EVALTRACE " <> c <> " " <> tshow (startOf a) <> " " <> listOf evs sl <> ")"
    startOf a = case drop (a - 1) evs of
      (e : _) | a > 0 -> evTime e
      _ -> 0

-- ---------------------------------------------------------------------------
-- Cases and modules

-- | A contract, its label, and its numbered tree.
data Case = Case {label :: Text, root :: Node}

mkCase :: Text -> Node -> Case
mkCase l n = Case l (fst (number 0 n))

ruleName :: Int -> Text
ruleName k = "c" <> tshow k

-- | What a directive of a module is for.
data What
  = Cov Int Int       -- ^ script, k: the first k events, one call (the state at the cut)
  | Cut Int [Int]     -- ^ script, the prefix lengths at which the calls end: C2's cut
  deriving stock (Eq, Show)

-- | The number of party and action names a module declares.
nameCount :: Int
nameCount = 40

header :: [Text]
header =
  [ "DECLARE Actor IS ONE OF " <> Text.intercalate ", " [ party i | i <- [0 .. nameCount - 1] ]
  , "DECLARE Action IS ONE OF awrong, " <> Text.intercalate ", " [ action i | i <- [0 .. nameCount - 1] ]
  -- the filter's roll is read from a function spelled elem (Machine.hs, quantifierRoll)
  , "GIVEN w IS AN Actor"
  , "      ws IS A LIST OF Actor"
  , "GIVETH A BOOLEAN"
  , "elem w ws MEANS"
  , "  CONSIDER ws"
  , "    WHEN EMPTY THEN FALSE"
  , "    WHEN hd FOLLOWED BY tl THEN w EQUALS hd OR elem w tl"
  , ""
  ]

-- | One module for a batch of cases: a rule for each, and a directive for
-- each cut of each script. The first call of a cut is its own directive.
moduleOf :: [Case] -> (Text, [(Int, What)])
moduleOf cs = (Text.unlines (header <> rules <> map fst directives), map snd directives)
  where
    rules = concat
      [ if takesNumber c.root
          then ["GIVEN n IS A NUMBER", "GIVETH A DEONTIC Actor Action", "`" <> ruleName k <> "` n MEANS " <> named k c, ""]
          else ["GIVETH A DEONTIC Actor Action", "`" <> ruleName k <> "` MEANS " <> named k c, ""]
      | (k, c) <- zip [0 ..] cs ]
    -- a contract that calls itself learns its rule's name here
    named k c = Text.replace selfMark ("`" <> ruleName k <> "`") (render c.root)
    -- what the directives run: the rule, applied to 1 if it takes a number
    base k c = if takesNumber c.root then "(`" <> ruleName k <> "` 1)" else "`" <> ruleName k <> "`"
    directives =
      [ ("#EVAL " <> call, (k, what))
      | (k, c) <- zip [0 ..] cs
      , (s, (_, evs)) <- zip [0 ..] (scripts c.root)
      , (what, call) <- coverage (base k c) s evs <> cutRuns (base k c) s evs
      ]
    coverage b s evs =
      [ (Cov s j, callsOver b evs [(0, j)]) | j <- [0 .. length evs] ]
    cutRuns b s evs =
      [ (Cut s ends, callsOver b evs (zip (0 : ends) ends)) | ends <- cutEnds (length evs) ]

-- | Whether a contract's rule takes a number: it calls itself with the next.
takesNumber :: Node -> Bool
takesNumber root = or [ r `elem` [RepCounted, RepNamed] | n <- descendants root, FSelf r <- [n.form] ]

-- ---------------------------------------------------------------------------
-- 3. The state at the cut

-- | The state of an occurrence of a construct at a cut. Ordered so that a
-- table reads left to right.
--
-- What is read from the log, and what is inferred:
--
--   * /Read from the log/: an obligation (a @PARTY@ duty, or one member of a
--     group), by the steps whose 'nkAction' is its action, by activation; a
--     barrier by its members' steps and its own join steps, found by the join
--     line's site; a @RAND@ or an @ROR@ by its 'Joined' step, which carries its
--     verdict and its winner ('JoinNote'); a @BREACH BY@ by the 'Breached' step
--     that names its party; a @REFUSE@ by the refusal the run answered with,
--     whose message is the node's own.
--   * /Inferred from the parent's route/: @FULFILLED@, @RECORD@, and the branches
--     of an @IF@. They take no event and log no step of their own: they are
--     'NotStarted' until the parent hands on to them, then 'Done'.
--
-- How the steps become a state, for an obligation:
--
--   * no step of its own: 'NotStarted'. An obligation its parent handed on to
--     logs a step, if only a 'Waiting' one at the end of the stream (a test
--     checks it, 'anomalies', along HENCE and LEST outside compounds).
--   * steps that only looked ('Waiting', 'PartyMismatch', 'ActionMismatch',
--     'GuardFailed', 'EarlyAct'): 'Awaiting'.
--   * a 'Matched' or an 'Expired' step, by the branch it took: to HENCE,
--     'Done'; to LEST or to a breach, 'Failed'. So a @MUST@ or @DO@ is done
--     when it matched and failed when it expired; a @SHANT@ is done when its
--     deadline passed (kept) and failed when it was broken; a @MAY@ is done
--     when it was used and failed when it lapsed (its lapse takes its LEST,
--     and with none that is @FULFILLED@: "failed" means "took the LEST
--     route", and for a @MAY@ no blame goes with it).
--   * an obligation armed more than once (a HENCE under an @UPON EACH@ is
--     armed once per completion, and a contract that names itself in its HENCE
--     once per round) has an instance each: all settled the happy way is 'Done',
--     any settled the other way and none open is 'Failed', some settled and some
--     open is 'PartlyDone'.
--
-- A group is read from its members and, for a barrier (@ONCE ALL HAVE@), from
-- its own join steps: 'Done' when the join released; 'Failed' when it was lost
-- ('JoinFailed', 'JoinExpired'), stalled ('JoinStalled') or a member failed;
-- 'PartlyDone' when some members are done and no join step is logged;
-- 'Awaiting' when members are armed and none is done. One whose own deadline
-- passes first has no member's step at all, only its join step, and is
-- 'Failed'. A group with no barrier
-- is 'Done' when all of its members are, 'Failed' when one failed, 'PartlyDone'
-- when some are done and none failed.
--
-- A @RAND@ or an @ROR@ with a verdict in its last 'Joined' step takes it: a
-- fulfilled one is 'Done' (an @ROR@ won by one side, the other side 'Dropped'
-- unless it had settled), a breached one 'Failed'. A compound whose run was
-- refused by one of its own @REFUSE@s is 'Failed', and its other side
-- 'Dropped'. Otherwise (no verdict yet) it is read from its operands:
-- 'NotStarted' when neither has started; when exactly one operand is settled
-- ('Done' or 'Failed') and the other is not, 'PartlyDone'; when both are, a
-- @RAND@ is 'Failed' if either failed and an @ROR@ is 'Done' if either is;
-- otherwise 'Awaiting'. Only one compound can be told apart in the log: its
-- 'Joined' step carries no site. In a contract with several compounds, the
-- last 'Joined' step of an operator is the root's (when the root is of that
-- operator) or the only compound's of that operator; the others are read from
-- their operands, as the verdict-less ones are.
--
-- 'Dropped' is the state of what never ran to a result because something else
-- decided: the other side of an @ROR@ a side has won, the sides of a compound a
-- refusal ended, the branch an @IF@ did not take. A node in a dropped part of a
-- contract that settled before it was dropped keeps its state.
data St = NotStarted | Awaiting | PartlyDone | Failed | Done | Dropped
  deriving stock (Eq, Ord, Show, Enum, Bounded)

stText :: St -> Text
stText = \ case
  NotStarted -> "not started"
  Awaiting   -> "awaiting"
  PartlyDone -> "partly done"
  Failed     -> "failed"
  Done       -> "done"
  Dropped    -> "dropped"

-- | Whether a state is one the node ran to: not started, and dropped, are not.
ran :: St -> Bool
ran s = s `notElem` [NotStarted, Dropped]

-- | How a node was classified: its state, and whether the log and the
-- derivation from the parent disagree about whether it was reached.
data Occ = Occ {occNode :: Node, occState :: St, occAnomaly :: Maybe Text}

-- | What an obligation did, with the route it took: the nodes a classified
-- node hands on to.
data Routes = Routes {viaHence :: Bool, viaLest :: Bool}

actionOf :: DeonticStep -> Maybe Text
actionOf s = (.nkAction) =<< s.dsNorm

-- | The steps of one obligation (an action number), by activation: an
-- obligation armed more than once (a HENCE under an @UPON EACH@, a group
-- under one) has an entry for each.
instancesOf :: Int -> [DeonticStep] -> [[DeonticStep]]
instancesOf a steps =
  map snd (Map.toAscList (Map.fromListWith (flip (<>)) [ (nk.nkActivation, [s]) | s <- steps, Just nk <- [s.dsNorm], nk.nkAction == Just (action a) ]))

-- | Whether an obligation's steps settled it: @Just True@ to its HENCE,
-- @Just False@ to its LEST or a breach, @Nothing@ while it is open.
settledBy :: [DeonticStep] -> Maybe Bool
settledBy ss = case [ b | s <- ss, Settles b <- [effectOf s.dsOutcome] ] of
  (b : _) -> Just b
  []      -> Nothing

isCompound :: Node -> Bool
isCompound n = case n.form of
  FAnd {} -> True
  FOr {}  -> True
  _       -> False

-- | The verdict step of each compound the log can tell apart, by node.
joinedOf :: [DeonticStep] -> Node -> Map.Map Int JoinNote
joinedOf steps root = Map.fromList
  [ (c.nid, note) | c <- compounds, eligible c, Just note <- [lastOf (opOf c)] ]
  where
    compounds = filter isCompound (descendants root)
    opOf c = case c.form of
      FOr {} -> ValROr
      _      -> ValRAnd
    eligible c = c.nid == root.nid || (length [ d | d <- compounds, opOf d == opOf c ] == 1 && (opOf c == ValROr || not hasGroup))
    -- a group's members are joined by RANDs of their own, which log too
    hasGroup = any (\ n -> case n.form of FGroup {} -> True; _ -> False) (descendants root)
    lastOf op = case [ n | s <- steps, Joined o n <- [s.dsOutcome], o == op ] of
      [] -> Nothing
      ns -> Just (last ns)

-- | The states of a contract's nodes at a cut, read off the first call's log
-- and its answer: see 'St'. The refusal is the message of the refusal the run
-- answered with, if it did.
classify :: Maybe Text -> [DeonticStep] -> Node -> [Occ]
classify refusal steps root = fst (walk True True False root)
  where
    joined = joinedOf steps root
    refusedId = refusal >>= \ m -> case Text.uncons m of
      Just ('r', ds) | not (Text.null ds), Text.all (`elem` ['0' .. '9']) ds -> Just (read (Text.unpack ds) :: Int)
      _ -> Nothing
    breached = [ b | s <- steps, Breached b <- [s.dsOutcome] ]
    contains n i = any ((== i) . (.nid)) (descendants n)

    -- strict: nothing above is a compound, so the parent's route is the whole
    -- story; reached: the parent handed on to it; dropped: something above
    -- decided without it
    walk :: Bool -> Bool -> Bool -> Node -> ([Occ], Routes)
    walk strict reached dropped n@(Node i f) = case f of
      FDuty _ _ _ h l ->
        let insts = map settledBy (instancesOf i steps)
            st | null insts = NotStarted
               | all isJust insts = if any (== Just False) insts then Failed else Done
               | any isJust insts = PartlyDone
               | otherwise = Awaiting
            routes = Routes (any (== Just True) insts) (any (== Just False) insts)
        in below strict dropped n st (anomalyOf strict reached st) routes [h, l]
      FGroup _ j k _ _ h l ->
        let own = [ s | s <- steps, actionOf s == Just (action i) ]
            insts = map settledBy (instancesOf i steps)
            sites = nub [ m.moJoinSite | s <- own, Just nk <- [s.dsNorm], Just m <- [nk.nkMember] ]
            joinEnds = joinsAt sites <> (if ownDeadline then joinsAt nameless else [])
            joinsAt ss = [ e | s <- steps, Just nk <- [s.dsNorm], nk.nkSite `elem` ss, nk.nkAction == Nothing, JoinEnds e <- [effectOf s.dsOutcome] ]
            -- a group whose own deadline passes before any of its members' does is
            -- over before a member has looked at the event (legalese/l4-ide#1200):
            -- its join step is then its only one, at a place that no member's step
            -- names. It is this group's when no other could have left it
            ownDeadline = null insts && j == OnceWithin && reached && not (any lostAlone others)
            others = [ d | d <- descendants root, d.nid /= i ]
            lostAlone d = case d.form of
              FGroup _ OnceWithin _ _ _ _ _ -> null (instancesOf d.nid steps)
              _                             -> False
            nameless = nub [ nk.nkSite | s <- steps, Just nk <- [s.dsNorm], nk.nkAction == Nothing, nk.nkSite `notElem` memberSites ]
            memberSites = [ m.moJoinSite | s <- steps, Just nk <- [s.dsNorm], Just m <- [nk.nkMember] ]
            barrier = j `elem` [Once, OnceWithin]
            -- a barrier whose join logged a stall (a MAY member lapsed, and
            -- there is no LEST to run) can never release: it counts as failed
            (st, routes)
              | null insts && null joinEnds = (NotStarted, Routes False False)
              | barrier =
                  ( if | Released `elem` joinEnds -> Done
                       | any (`elem` [Lost, Stalled]) joinEnds || any (== Just False) insts -> Failed
                       | any (== Just True) insts -> PartlyDone
                       | otherwise -> Awaiting
                  , Routes (Released `elem` joinEnds) (Lost `elem` joinEnds || any (== Just False) insts) )
              | otherwise =
                  ( if | any (== Just False) insts -> Failed
                       | all (== Just True) insts && length insts >= k -> Done
                       | any (== Just True) insts -> PartlyDone
                       | otherwise -> Awaiting
                  , Routes (any (== Just True) insts) (any (== Just False) insts) )
        in below strict dropped n st (anomalyOf strict reached st) routes [h, l]
      FAnd a b -> compound strict reached dropped n a b (\ sa sb -> if Failed `elem` [sa, sb] then Failed else Done)
      FOr a b  -> compound strict reached dropped n a b (\ sa sb -> if Done `elem` [sa, sb] then Done else Failed)
      FTerm t ->
        let st = case t of
              Fulfilled -> if reached then Done else NotStarted
              BreachBy      -> byBlame
              BreachByList  -> byBlame
              BreachBecause -> byBlame
              BreachBare
                | Nothing `elem` map (.bsBlame) breached -> Failed
                | otherwise -> NotStarted
              RefuseT
                | refusedId == Just i -> Failed
                | reached -> Dropped
                | otherwise -> NotStarted
        in ([Occ n (inDropped dropped st) Nothing], Routes False False)
      FSelf _ -> ([], Routes False False)
      FRecord _ k ->
        let (os, _) = walk strict reached dropped k
        in (Occ n (inDropped dropped (if reached then Done else NotStarted)) Nothing : os, Routes False False)
      FIf b t e ->
        let (ots, _) = walk strict (reached && b) (dropped || (reached && not b)) t
            (oes, _) = walk strict (reached && not b) (dropped || (reached && b)) e
        in (Occ n (inDropped dropped (if reached then Done else NotStarted)) Nothing : ots <> oes, Routes False False)
      where
        anomalyOf strictly r st
          | not strictly = Nothing
          | r && st == NotStarted = Just "reached by its parent's route, and no step of its own was logged"
          | not r && st /= NotStarted = Just "not reached by its parent's route, and steps of its own were logged"
          | otherwise = Nothing
        -- a BREACH that names a party is the one whose step names it
        byBlame
          | Just (party i) `elem` map (.bsBlame) breached = Failed
          | otherwise = NotStarted

    -- what is unsettled in a part that something decided without is dropped
    inDropped dropped st
      | dropped && st `elem` [NotStarted, Awaiting, PartlyDone] = Dropped
      | otherwise = st

    -- an obligation and what it hands on to: HENCE only when the obligation
    -- went to its HENCE, LEST only when it went to its LEST or breached
    below strict dropped n st anomaly routes [h, l] =
      let hs = maybe ([], Routes False False) (walk strict (routes.viaHence) dropped) h
          ls = maybe ([], Routes False False) (walk strict (routes.viaLest) dropped) l
      in (Occ n (inDropped dropped st) anomaly : fst hs <> fst ls, routes)
    below _ dropped n st anomaly routes _ = ([Occ n (inDropped dropped st) anomaly], routes)

    -- a compound may run one operand only (an @ROR@ whose left side is
    -- fulfilled never runs the right), so nothing below it is checked against
    -- its parent's route
    compound _ reached dropped n a b combine =
      let side d x = fst (walk False reached d x)
          (oa0, ob0) = (side dropped a, side dropped b)
          derive xs ys =
            let sa = stateOfRoot xs
                sb = stateOfRoot ys
                settled s = s `elem` [Done, Failed]
            in if | sa == NotStarted && sb == NotStarted -> NotStarted
                  | settled sa && settled sb -> combine sa sb
                  | settled sa || settled sb -> PartlyDone
                  | otherwise -> Awaiting
          refusedHere = maybe False (contains n) refusedId
          -- the side that did not win is dropped, unless it settled
          loser w = case w of
            Just LeftSide  -> Just (False, True)
            Just RightSide -> Just (True, False)
            _              -> Nothing
          (st, (oa, ob))
            | refusedHere =
                ( Failed
                , ( if maybe False (contains a) refusedId then oa0 else side True a
                  , if maybe False (contains b) refusedId then ob0 else side True b ) )
            | Just note <- Map.lookup n.nid joined = case note.jnResult of
                JoinFulfilled -> case (n.form, loser note.jnWinner) of
                  (FOr {}, Just (dropA, dropB)) ->
                    (Done, (if dropA then side True a else oa0, if dropB then side True b else ob0))
                  _ -> (Done, (oa0, ob0))
                JoinBreached _ -> (Failed, (oa0, ob0))
                JoinPending -> (derive oa0 ob0, (oa0, ob0))
            | otherwise = (derive oa0 ob0, (oa0, ob0))
      in (Occ n (inDropped dropped st) Nothing : oa <> ob, Routes False False)
    stateOfRoot = \ case
      (o : _) -> o.occState
      []      -> NotStarted

-- ---------------------------------------------------------------------------
-- The table, and what cannot occur

-- | A cell of the table that cannot be reached, and why. These cells are all
-- of rows whose state 'classify' infers (from the parent's route, or from
-- whether the step that names the node, or the answer, was seen), so a cell is
-- empty by how the classifier reads the node, and the reason says what in the
-- semantics makes that right; no run can show the reason false. Where a run
-- can (an obligation settled twice), it is a test, not a cell: 'resettled'.
-- A duty is partly done only when it is armed more than once (a @HENCE@ that
-- names its own rule, or a fork's continuation), and is reached.
impossible :: Row -> St -> Maybe Text
impossible row st = case (row, st) of
  (RFulfilled, s) | s `elem` [Awaiting, PartlyDone, Failed] -> Just "inferred: FULFILLED takes no event, so it is done when reached, and otherwise not started or dropped"
  (RBreach, s) | s `elem` [Awaiting, PartlyDone, Done] -> Just "inferred from the Breached steps that name its party: a BREACH is a terminal and a failure, so it is failed when logged and otherwise not started or dropped"
  (RRefuse, s) | s `elem` [Awaiting, PartlyDone, Done] -> Just "inferred from the run's answer: a REFUSE is raised when it is reached, and then it is the answer and failed; otherwise it is not started, or dropped (reached and made moot)"
  (RRecord, s) | s `elem` [Awaiting, PartlyDone, Failed] -> Just "inferred: a RECORD step takes no event, so it is done when reached, and otherwise not started or dropped"
  (RIf, s) | s `elem` [Awaiting, PartlyDone, Failed] -> Just "inferred: an IF is decided when it is reached, by a condition no trace changes"
  _ -> Nothing

-- ---------------------------------------------------------------------------
-- Results

-- | What one run of a batch is reduced to.
data Tally = Tally
  { cells     :: Map.Map (Row, St) Int
  , cellCases :: Map.Map (Row, St) (Set.Set Text)  -- ^ the contracts that reach each cell
  , nested    :: Map.Map (Class, Class) Int
  , outcomes  :: Map.Map String Int
  , anomalies :: Map.Map (Row, Text) Int
  , runs      :: Int
  , c2        :: C2
  , examples  :: Map.Map (Text, Int) Text  -- ^ one anomaly of each contract and node, in full
  , answers   :: Map.Map String Int
    -- ^ the forms the runs answered with: the constructor of the value, "ValBreached,
    -- provisional" for a breach that is, and refused, error
  , resettled :: Int
    -- ^ obligations (an action at an activation) settled by more than one step
    -- of a log: none, which is why an obligation has no parts of its own
  }

-- | What a cut that C2 compares came to, by what differs (not by what is in
-- the contract). Every cut is in one class, and the golden file lists the
-- cases of each at the @ci@ scope, so that what a class holds is a visible
-- diff.
data C2Class
  = SameWaiting
    -- ^ not a difference: a barrier waited at an end of a call, and the answers are the same
  | Loud
    -- ^ the calls stop with an error where one run does not. Until legalese/l4-ide#1315 (merged
    -- 2026-12-24) it was the error of #1266, which a group still waiting when a call ended
    -- raised, and which named the issue; #1315 removed that error, and the pin of none holds
    -- the class for whatever error comes next
  | LostSide
    -- ^ the calls' answer is the one run's with the lost side an open ROR prints removed, and no
    -- barrier waited at the cut. Strategy's ruling (2026-12-24): the answer of a call that ends
    -- with an open ROR has to show the lost side while the other side can still fail at that
    -- instant, so this is a listed exception. Before legalese/l4-ide#1315 every case at the ci scope
    -- held a barrier on a side of the ROR, armed and not waiting; since it none is left (the call now
    -- keeps the group), and the pin of none names the next one. A lost side across a call where a
    -- group waited (something happened to it after the cut) is a Silent class
  | RefuseInOr
    -- ^ the calls refuse with the message of a REFUSE that is an ROR's operand, where one run does not:
    -- a known gap, NORM-LOG-SPEC §6.1 card S1 condition (3), not built
  | SilentNoRor
    -- ^ a barrier waited at an end of a call (something happened to it after the cut), no error, and
    -- the answers differ, with no ROR in the contract
  | SilentWithRor
    -- ^ the same, with an ROR in the contract (a lost side across a call where a group waited is one)
  | LedgerDiffers
    -- ^ the answers are the same and the ledger or the notes differ, in a contract with a RECORD,
    -- COMMIT or ATTEST on a side of an ROR: legalese/l4-ide#1260 case 3 (which side of an open ROR made a
    -- record: until #1342 the second call took a new number for the ROR, so when a side won the dropped
    -- side's record was not marked, and a RECALL in the second call read it)
  | NoteOnly
    -- ^ the answers are the same, and the notes differ only by the note that an obligation was
    -- entered after its own deadline, in a contract with an ROR with a REFUSE operand: harmless,
    -- counted apart (Strategy's ruling, 2026-12-24)
  | Unexplained
    -- ^ none of those: must stay empty. The same answers with other notes or another ledger than
    -- the two classes above name are here, and so is a difference with a barrier armed at the cut
    -- that nothing happened to afterwards
  deriving stock (Eq, Ord, Show, Enum, Bounded)

-- | The count of C2's cuts, by what they came to.
data C2 = C2
  { cuts'       :: Int                -- ^ cuts compared
  , same        :: Int                -- ^ the same answer, ledger and notes
  , byClass     :: Map.Map C2Class [Other]
  , logPrefix   :: Int                -- ^ a cut's log begins with the log of its first call run alone
  , logOther    :: Int                -- ^ a cut's log does not
  }

data Other = Other
  { otherLabel    :: Text
  , otherContract :: Text
  , otherEvents   :: [Text]
  , otherCut      :: [[Text]]
  , otherOne      :: Text
  , otherCalls    :: Text
  }

-- | A difference written whole, so that it can be pasted into a file.
otherText :: Other -> [Text]
otherText o =
  [ "  contract (" <> o.otherLabel <> "): " <> o.otherContract
  , "  events: " <> Text.intercalate ", " o.otherEvents
  , "  calls: " <> Text.intercalate " | " (map (Text.intercalate ", ") o.otherCut)
  , "  one call answers: " <> Text.replace "\n" " / " o.otherOne
  , "  the calls answer: " <> Text.replace "\n" " / " o.otherCalls
  ]

instance Semigroup C2 where
  C2 a b c d e <> C2 a' b' c' d' e' = C2 (a + a') (b + b') (Map.unionWith (<>) c c') (d + d') (e + e')

instance Monoid C2 where
  mempty = C2 0 0 Map.empty 0 0

-- | The cases of a class.
inClass :: C2Class -> C2 -> [Other]
inClass k c = Map.findWithDefault [] k c.byClass

instance Semigroup Tally where
  Tally a a2 b c d e f g i h <> Tally a' a2' b' c' d' e' f' g' i' h' =
    Tally (Map.unionWith (+) a a') (Map.unionWith Set.union a2 a2') (Map.unionWith (+) b b') (Map.unionWith (+) c c') (Map.unionWith (+) d d') (e + e') (f <> f') (Map.union g g') (Map.unionWith (+) i i') (h + h')

instance Monoid Tally where
  mempty = Tally Map.empty Map.empty Map.empty Map.empty Map.empty 0 mempty Map.empty Map.empty 0

-- | A tally with nothing left unevaluated in it.
forceTally :: Tally -> Tally
forceTally t = Map.size t.cells `seq` foldr (\ x r -> Set.size x `seq` r) () t.cellCases `seq` Map.size t.nested `seq` Map.size t.outcomes `seq` Map.size t.anomalies
  `seq` Map.size t.examples `seq` foldr seq () (concat (Map.elems t.c2.byClass)) `seq` t

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

-- | The form of a run's answer: the constructor of the value, "ValBreached,
-- provisional" besides it for a breach that is, or refused, or error.
answerKey :: EvalDirectiveResult -> [String]
answerKey res = case res.result of
  Reduction (Reduced (MkNF v)) -> shownName v : [ "ValBreached, provisional" | ValBreached r <- [v], (breachBlame r).provisional ]
  Reduction (Reduced Omitted)  -> ["omitted"]
  Reduction (ReducedRefused _) -> ["refused"]
  Reduction (ReducedErrored _) -> ["error"]
  _                            -> ["other"]

-- | The message of the refusal a run answered with, if it did.
refusalOf :: EvalDirectiveResult -> Maybe Text
refusalOf res = case res.result of
  Reduction (ReducedRefused r)     -> Just r.message
  Reduction (Reduced (MkNF v))     -> heldRefusalIn v
  _                                -> Nothing

-- | The reason of a refusal that an @ROR@ holds in the residual it answers
-- (card S1, condition (3)): an operand that is the expression @REFUSE "reason"@.
heldRefusalIn :: Value a -> Maybe Text
heldRefusalIn = \ case
  ValROp _ _ l r -> asum [ side l, side r ]
  _              -> Nothing
  where
    side = \ case
      Left (Refuse _ (Lit _ (StringLit _ t))) -> Just t
      Left _                                  -> Nothing
      Right v                                 -> heldRefusalIn v

-- | The whole answer of a run, printed and serialised, as C2 compares it
-- (BreachClocksSpec's @report@).
answerOf :: EvalDirectiveResult -> Text
answerOf res = case res.result of
  Reduction (Reduced nf@(MkNF v@(ValBreached _))) -> prettyLayout nf <> "\n" <> LText.toStrict (LText.decodeUtf8 (Aeson.encode v))
  Reduction (Reduced nf) -> prettyLayout nf
  Reduction (ReducedErrored e) -> "error: " <> Text.unlines (prettyEvalException e)
  other' -> tshow other'

-- | What else a run reports and C2 compares: the ledger its RECORDs wrote, and
-- the notes it raised (an act before its window opened, say).
--
-- Without the note that says what an @ROR@ fulfilled by a side that lapsed unused took with
-- it ('L4.EvaluateLazy.Machine.rorExitNote'): it is made from the lapses that one call
-- saw, and a call that resumes from a residual did not see those of the call before it, so
-- a run in two calls may not say what the run in one call says. It is a note, not an
-- answer; it is pinned where it is made (RorExitNoteSpec), and the cuts are compared
-- without it (assumed, not ruled).
sidesOf :: EvalDirectiveResult -> Text
sidesOf res = prettyNotes (filter (not . isRorExitNote) res.notes) <> foldMap prettyLedger res.shownLedger
  where
    -- a call resumed from a residual does not know where the @ROR@ was written, and says
    -- "The ROR was fulfilled at", not "The ROR at line 7 was fulfilled at"
    isRorExitNote n = "The ROR " `Text.isPrefixOf` n && " was fulfilled at " `Text.isInfixOf` n

-- | The answer is an error. Until legalese/l4-ide#1315 the error of #1266 named the issue, and this
-- looked for the name; #1315 removed that error, so the name is gone and any error counts.
isLoud :: Text -> Bool
isLoud t = "error: " `Text.isPrefixOf` t

isRefusal :: Text -> Bool
isRefusal = ("Reduction (ReducedRefused" `Text.isPrefixOf`)

-- | An answer without the lost side an open @ROR@ prints beside the open one
-- (@DEONTIC BREACHED: …@, as one run over every event prints it, and the calls do
-- not). The lost side is the block of indented lines after its header, on
-- either side of the @ROR@; 'Nothing' when the answer prints none. A breach that
-- is still provisional (@DEONTIC BREACHED, PROVISIONALLY: …@) beside an open
-- @ROR@ is the same lost side, so its header counts as the other one.
stripLostSide :: Text -> Maybe Text
stripLostSide t0 = case Text.breakOn "DEONTIC BREACHED:" t of
  (_, rest) | Text.null rest -> Nothing
  (pre, rest) -> case Text.lines rest of
    [] -> Nothing
    top : ls ->
      let (block, rest') = span ("  " `Text.isPrefixOf`) ls
          afterText = Text.intercalate "\n" rest'
          rejoin xs = Text.intercalate "\n" (filter (not . Text.null) xs)
      in if " ROR " `Text.isSuffixOf` pre
           then
             -- on the right: the open side is before it
             Just (rejoin [Text.dropEnd 5 pre, afterText])
           else case break (" ROR " `Text.isInfixOf`) (top : block) of
             -- on the left: the open side follows the last line of the block
             (_, line : more) ->
               let (_, openSide) = Text.breakOn " ROR " line
               in Just (rejoin [Text.drop 5 openSide, Text.intercalate "\n" more, afterText])
             _ -> Nothing
  where
    t = Text.replace "DEONTIC BREACHED, PROVISIONALLY:" "DEONTIC BREACHED:" t0

-- | Equal, or equal but for one pair of brackets round the whole.
sameModuloParens :: Text -> Text -> Bool
sameModuloParens a b = unwrap (Text.strip a) == unwrap (Text.strip b)
  where
    unwrap x = case (Text.uncons x, Text.unsnoc x) of
      (Just ('(', _), Just (inner, ')')) | balanced (Text.drop 1 inner) -> Text.drop 1 inner
      _ -> x
    balanced = go (0 :: Int) . Text.unpack
      where
        go d = \ case
          []         -> d == 0
          ('(' : cs) -> go (d + 1) cs
          (')' : cs) -> d > 0 && go (d - 1) cs
          (_ : cs)   -> go d cs

-- | The parent of a node in a contract, if it has one.
parentOf :: Node -> Node -> Maybe Node
parentOf r n = case [ p | p <- descendants r, any ((== n.nid) . (.nid)) (children p) ] of
  (p : _) -> Just p
  []      -> Nothing

-- | The events of a script cut into calls ending at the given lengths.
partsOf :: [a] -> [Int] -> [[a]]
partsOf evs ends = zipWith (\ a b -> take (b - a) (drop a evs)) (0 : ends) ends

-- | Run a batch of cases and reduce it, with the CPU seconds the module took
-- to check.
runBatch :: [Case] -> IO (Tally, Double)
runBatch cs = do
  let (src, whats) = moduleOf cs
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  c0 <- getCPUTime
  case checkWithImports (vfsFromList []) src of
    Left errs -> do
      expectationFailure ("a generated module does not type-check: " <> show (take 3 errs) <> "\n" <> Text.unpack (Text.unlines (take 12 (drop (length header) (Text.lines src)))))
      pure (mempty, 0)
    Right r -> do
      c1 <- r.tcdModule `seq` getCPUTime
      (_, results) <- execEvalModuleWithDeonticLog cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
      when (length results /= length whats) $
        expectationFailure ("expected " <> show (length whats) <> " answers, got " <> show (length results))
      -- reduced here and now: a batch's answers hold its whole logs, and a
      -- tally of thunks would keep every batch's alive (5 GB at @full@)
      t <- evaluate (forceTally (reduce cs (zip whats results)))
      pure (t, fromIntegral (c1 - c0) / 1e12)

-- | What a batch's answers come to: the table's cells, the nested pairs, the
-- outcomes of the log, and C2's cuts.
reduce :: [Case] -> [((Int, What), (EvalDirectiveResult, [DeonticStep]))] -> Tally
reduce cs rs = foldMap perCase (zip [0 ..] cs)
  where
    perCase (k, c) =
      let mine = [ (w, r) | ((k', w), r) <- rs, k' == k ]
          scs = scripts c.root
          evsOf s = maybe [] snd (listToMaybe' (drop s scs))
          classified = Map.fromList [ ((s, j), (classify (refusalOf res) steps c.root, steps)) | (Cov s j, (res, steps)) <- mine ]
          rawResults = Map.fromList [ ((s, j), (res, steps)) | (Cov s j, (res, steps)) <- mine ]
          -- a barrier waits at a boundary b if something happens to it in the events after b
          waitingAt = Map.mapWithKey (\ (sc, b) (occs, _) -> barrierWaits occs (drop b (evsOf sc))) classified
          wholes = Map.fromList [ (s, (answerOf res, sidesOf res)) | (Cov s j, (res, _)) <- mine, j == length (evsOf s) ]
          covTally = flip foldMap (Map.toList classified) \ ((sc, j), (occs, steps)) -> mempty
            { cells = Map.fromListWith (+) [ ((rowOf o.occNode.form, o.occState), 1) | o <- occs ]
            , cellCases = Map.fromList [ ((rowOf o.occNode.form, o.occState), Set.singleton c.label) | o <- occs ]
            , nested = Map.fromListWith (+)
                [ ((classOf (rowOf p.form), classOf (rowOf o.occNode.form)), 1)
                | o <- occs, ran o.occState, Just p <- [parentOf c.root o.occNode] ]
            , outcomes = Map.fromListWith (+) [ (shownName s.dsOutcome, 1) | s <- steps ]
            , anomalies = Map.fromListWith (+) [ ((rowOf o.occNode.form, a), 1) | o <- occs, Just a <- [o.occAnomaly] ]
            , runs = 1
            , answers = Map.fromListWith (+) [ (a', 1) | Just (res', _) <- [Map.lookup (sc, j) rawResults], a' <- answerKey res' ]
            , resettled = length [ () | ss <- Map.elems (Map.fromListWith (<>) [ ((nk.nkAction, nk.nkActivation), [st]) | st <- steps, Just nk <- [st.dsNorm], Settles _ <- [effectOf st.dsOutcome] ]), length ss > 1 ]
            , examples = Map.fromList
                [ ((c.label, o.occNode.nid), "[" <> tshow sc <> "," <> tshow j <> "] node " <> tshow o.occNode.nid <> ": " <> a <> " :: " <> render c.root
                    <> " events " <> Text.intercalate ", " (map evText (take j (evsOf sc))))
                | o <- occs, Just a <- [o.occAnomaly] ]
            }
          c2Tally = mconcat
            [ c2One s ends res steps
            | (Cut s ends, (res, steps)) <- mine ]
          c2One s ends res steps = case Map.lookup s wholes of
            Nothing  -> mempty
            Just (one, oneSides) ->
              let cutText = answerOf res
                  cutSides = sidesOf res
                  boundaries = nub (take (length ends - 1) ends)
                  waits = or [ Map.findWithDefault False (s, b) waitingAt | b <- boundaries ]
                  evs = evsOf s
                  detail a b = Other c.label (render c.root) (map evText evs) (map (map evText) (partsOf evs ends)) a b
                  -- the log of a cut holds the first call's steps first, or it does not
                  logs = case ends of
                    (j : _ : _) | Just (_, first) <- Map.lookup (s, j) classified ->
                      if first `isPrefixOf` steps then mempty {logPrefix = 1} else mempty {logOther = 1}
                    _ -> mempty
                  put cl d = mempty {cuts' = 1, byClass = Map.singleton cl [d]}
                  klass = (\ cl -> (cl, if cl `elem` [LedgerDiffers, NoteOnly] then detail oneSides cutSides else detail one cutText))
                    <$> c2ClassOf c.root waits (one, oneSides) (cutText, cutSides)
              in logs <> case klass of
                   Nothing -> mempty {cuts' = 1, same = 1}
                   Just (cl, d) -> put cl d <> (if cl == SameWaiting then mempty {same = 1} else mempty)
      in covTally <> mempty {c2 = c2Tally}
    listToMaybe' = \ case
      (x : _) -> Just x
      []      -> Nothing

-- | The deadlines the text of a group gives its members, as numbers: one for all,
-- or one for each member. (A deadline counts from when the group is armed; a
-- group armed by a @HENCE@ is armed later than the clock's 0, so these are the
-- least its deadlines can be.)
groupDeadlines :: Int -> Int -> Bool -> [Int]
groupDeadlines i k each
  | each && k >= 2 = [ numOf (dur (i + m)) | m <- [0 .. k - 1] ]
  | otherwise = [numOf (dur i)]
  where
    numOf t = fromMaybe 0 (readMaybe (Text.unpack t))

-- | Whether a barrier (@ONCE ALL HAVE@) of the contract is waiting at a cut: it
-- is armed or has some members done and its join is not logged, AND something
-- happens to it after the cut. Something happens to it when a later call holds
-- an event of its members' action, or an event stamped past one of its members'
-- deadlines (a failure shown, by an act, an idle @WAITUNTIL@ or any other event).
-- A barrier that is armed and that the later calls leave alone is not waiting for
-- anything: a difference there is not legalese/l4-ide#1266, which needs a member
-- to act or fail after the cut, and the class of such a difference says so
-- (it is 'Unexplained'). The events are those after the cut.
barrierWaits :: [Occ] -> [Ev] -> Bool
barrierWaits occs later = any waiting occs
  where
    waiting o = case o.occNode of
      Node i (FGroup _ j k each _ _ _)
        | j `elem` [Once, OnceWithin], o.occState `elem` [Awaiting, PartlyDone] -> any (touches i (minimum (groupDeadlines i k each))) later
      _ -> False
    touches i firstDeadline = \ case
      Act _ a t   -> a == i || t > firstDeadline
      Tick t      -> t > firstDeadline
      Wrong _ t   -> t > firstDeadline

-- | A run's notes and ledger without the notes that an obligation was entered
-- after its own deadline ('armedAfterDeadlineNote': a line that begins @NOTE: @,
-- holds @after its own deadline of@ and ends with the section it cites).
dropDeadlineNotes :: Text -> Text
dropDeadlineNotes = Text.intercalate "\n" . filter (not . isDeadlineNote) . Text.splitOn "\n"
  where
    isDeadlineNote l = "NOTE: " `Text.isPrefixOf` l && " after its own deadline of " `Text.isInfixOf` l
      && "(EVERY-EACH-QUANTIFIER-SPEC section 6.1.2.)" `Text.isSuffixOf` l

-- | The class of a cut C2 compares: the answer and the notes and ledger of the
-- one run, those of the calls, and whether a barrier waited at an end of a call
-- ('barrierWaits'). 'Nothing' when they are the same and no barrier waited. The
-- order of the tests is the order of the classes' meaning, the most specific
-- first, with these conditions on the contract (a class holds only what it names):
--
--   * 'NoteOnly' needs an @ROR@ with a @REFUSE@ operand, 'LedgerDiffers' a
--     @RECORD@, @COMMIT@ or @ATTEST@ on a side of an @ROR@ (legalese/l4-ide#1260
--     case 3), and
--     'RefuseInOr' an @ROR@ with a @REFUSE@ operand whose message is the refusal.
--     The same answers with other notes or another ledger are 'Unexplained'.
--   * A waiting barrier comes before 'LostSide' and 'RefuseInOr': a difference
--     across a call where a group waited is a #1266 class ('SilentNoRor',
--     'SilentWithRor'), none since legalese/l4-ide#1315 (their pins guard it).
--     'LostSide' is a lost side with no group waiting.
c2ClassOf :: Node -> Bool -> (Text, Text) -> (Text, Text) -> Maybe C2Class
c2ClassOf root waits (one, oneSides) (cutText, cutSides)
  | cutText == one && cutSides == oneSides = if waits then Just SameWaiting else Nothing
  | cutText == one, hasRorRefuse, dropDeadlineNotes oneSides == dropDeadlineNotes cutSides = Just NoteOnly
  | cutText == one, recordOnRorSide = Just LedgerDiffers
  | cutText == one = Just Unexplained
  | isLoud cutText, not (isLoud one) = Just Loud
  | waits = Just (if hasRor then SilentWithRor else SilentNoRor)
  | hasRor, Just stripped <- stripLostSide one, sameModuloParens stripped cutText = Just LostSide
  | refusesOwnOr cutText, not (isRefusal one) = Just RefuseInOr
  | otherwise = Just Unexplained
  where
    hasRor = any (\ n -> case n.form of FOr {} -> True; _ -> False) (descendants root)
    -- a RECORD, COMMIT or ATTEST on a side of an ROR (below one of its two operands)
    recordOnRorSide = or
      [ True | n <- descendants root, FOr x y <- [n.form], side <- [x, y], m <- descendants side, FRecord {} <- [m.form] ]
    -- an ROR with a REFUSE for an operand
    hasRorRefuse = not (null refuses)
    refuses = [ o | n <- descendants root, FOr x y <- [n.form], o <- [x, y], FTerm RefuseT <- [o.form] ]
    -- the refusal is the message of a REFUSE that is an operand of an ROR
    refusesOwnOr t = isRefusal t && or [ ("\"r" <> tshow o.nid <> "\"") `Text.isInfixOf` t | o <- refuses ]

-- ---------------------------------------------------------------------------
-- The scope, the corpus, the run

data Scope = Ci | Full
  deriving stock (Eq, Show)

scopeFromEnv :: IO Scope
scopeFromEnv = lookupEnv "L4_GEN_SCOPE" >>= \ case
  Nothing     -> pure Ci
  Just "ci"   -> pure Ci
  Just "full" -> pure Full
  Just other' -> fail ("L4_GEN_SCOPE is ci or full, not " <> other')

-- | Every contract of one kind (the base kinds, the modals and groups beside
-- a HENCE, and each class of child in each class of parent), and every pair
-- of the pair kinds, or in the default scope of the core ones, joined by
-- @RAND@ and by @ROR@.
corpus :: Scope -> [Case]
corpus scope = dedupe (singles <> pairs)
  where
    -- a pair of two kinds can be a kind of its own (@MUST RAND SHANT@)
    dedupe = go Set.empty
      where
        go _ [] = []
        go seen (c : cs)
          | render c.root `Set.member` seen = go seen cs
          | otherwise = c : go (Set.insert (render c.root) seen) cs
    singles = [ mkCase n t | (n, t) <- baseKinds <> groupGrid <> repeatKinds <> wrappedKinds <> nestKinds <> droppedKinds ]
    parts = [ k | k@(n, _) <- baseKinds, n `elem` names ]
    names = case scope of
      Ci   -> coreKindNames
      Full -> pairKindNames
    pairs =
      [ mkCase (a <> op <> b) (mk (con ta tb))
      | (a, ta) <- parts, (b, tb) <- parts, (op, con) <- [(" RAND ", FAnd), (" ROR ", FOr)] ]

-- | How many directives a case contributes to its module.
directivesOf :: Case -> Int
directivesOf c = sum [ (length evs + 1) + length (cutEnds (length evs)) | (_, evs) <- scripts c.root ]

-- | The most directives a module holds. The type checker is not asked for a
-- module of 100,000 lines; see 'moduleSizes' for what larger ones cost.
batchDirectives :: Int
batchDirectives = 300

batches :: [Case] -> [[Case]]
batches = go [] 0
  where
    go acc _ [] = [ reverse acc | not (null acc) ]
    go acc n (c : cs)
      | not (null acc) && n + d > batchDirectives = reverse acc : go [c] d cs
      | otherwise = go (c : acc) (n + d) cs
      where d = directivesOf c

data Result = Result
  { scope   :: Scope
  , tally   :: Tally
  , cases   :: Int
  , modules :: Int
  , wall    :: Double
  , cpu     :: Double
  , checking :: Double  -- ^ of the CPU seconds, those the type checker took
  }

runAll :: Scope -> IO Result
runAll scope = do
  let cs = corpus scope
      bs = batches cs
  t0 <- getCurrentTime
  c0 <- getCPUTime
  ref <- newIORef (mempty, 0)
  for_ bs \ b -> do
    (t, ck) <- runBatch b
    atomicModifyIORef' ref \ (acc, cks) -> let acc' = forceTally (acc <> t) in acc' `seq` ((acc', cks + ck), ())
  (tally, checking) <- readIORef ref
  t1 <- getCurrentTime
  c1 <- getCPUTime
  pure Result
    { scope
    , tally
    , cases = length cs
    , modules = length bs
    , wall = realToFrac (diffUTCTime t1 t0)
    , cpu = fromIntegral (c1 - c0) / 1e12
    , checking
    }

-- ---------------------------------------------------------------------------
-- The table

rowName :: Row -> Text
rowName = \ case
  RDuty m    -> "PARTY " <> modalText m
  RBarrier m -> "EVERY " <> modalText m <> " ONCE ALL HAVE"
  RFork m    -> "EVERY " <> modalText m <> " UPON EACH"
  RDistrib m -> "EVERY " <> modalText m <> " (no join line)"
  RRand      -> "RAND"
  RRor       -> "ROR"
  RFulfilled -> "FULFILLED"
  RBreach    -> "BREACH BY"
  RRefuse    -> "REFUSE"
  RRecord    -> "RECORD"
  RIf        -> "IF"
  RSelf      -> "(its own rule)"

pad :: Int -> Text -> Text
pad n t = t <> Text.replicate (n - Text.length t) " "

padL :: Int -> Text -> Text
padL n t = Text.replicate (n - Text.length t) " " <> t

-- | A cell that fewer than 3 contracts reach is thin: it rests on one or two.
thin :: Result -> (Row, St) -> Bool
thin r k = Set.size (Map.findWithDefault Set.empty k r.tally.cellCases) < 3

thinCells :: Result -> [(Text, Text, Int)]
thinCells r =
  [ (rowName row, stText s, Set.size (Map.findWithDefault Set.empty (row, s) r.tally.cellCases))
  | row <- allRows, s <- [minBound .. maxBound], not (isJust (impossible row s)), thin r (row, s) ]

tableText :: Result -> [Text]
tableText r =
  [ pad 34 "construct" <> Text.concat [ padL 13 (stText s) | s <- [minBound .. maxBound] ] ]
    <> [ pad 34 (rowName row) <> Text.concat [ padL 13 (cell row s) | s <- [minBound .. maxBound] ] | row <- allRows ]
    <> ["", "  * a thin cell: fewer than 3 contracts reach it"]
    <> [ "    " <> rn <> " / " <> st' <> ": " <> tshow n <> " contract" <> (if n == 1 then "" else "s") | (rn, st', n) <- thinCells r ]
    <> ["", "  - cannot occur:"]
    <> [ "    " <> rowName row <> " / " <> stText s <> ": " <> why | row <- allRows, s <- [minBound .. maxBound], Just why <- [impossible row s] ]
  where
    cell row s = case impossible row s of
      Just _  -> "-"
      Nothing -> tshow (Map.findWithDefault 0 (row, s) r.tally.cells) <> (if thin r (row, s) then "*" else "")

nestedText :: Result -> [Text]
nestedText r =
  [ pad 12 "parent \\ child" <> Text.concat [ padL 6 (Text.take 5 (Text.drop 1 (tshow c))) | c <- tableClasses ] ]
    <> [ pad 12 (Text.drop 1 (tshow p)) <> Text.concat [ padL 6 (tshow (Map.findWithDefault 0 (p, c) r.tally.nested)) | c <- tableClasses ] | p <- parentClasses ]

-- ---------------------------------------------------------------------------
-- The specification

spec :: Spec
spec = describe "the generators' coverage (phase A)" do
  describe "the guard on the syntax" do
    for_ guarded \ g -> case g of
      Guarded name ws cover ->
        it ("has a witness for every constructor of " <> Text.unpack name <> ", and no other") do
          sort (map shownName ws) `shouldBe` sort (conNames (proxyOf ws))
          forM_ ws (checkAnswered . cover)
      Shapes name ws cover ->
        it ("answers for each shape of " <> Text.unpack name) do
          ws `shouldSatisfy` (not . null)
          forM_ ws (checkAnswered . cover)
    -- a way to read the log by eye: L4_GEN_DUMP=<kind label> prints each cut's steps
    dump <- runIO (lookupEnv "L4_GEN_DUMP")
    for_ dump \ lab ->
      it "dumps the log of the kind named by L4_GEN_DUMP" do
        let cs = [ c | c <- corpus Ci, c.label == Text.pack lab ]
        forM_ (take 1 cs) \ c -> do
          let (src, whats) = moduleOf [c]
          cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
          case checkWithImports (vfsFromList []) src of
            Left errs -> expectationFailure (show (take 3 errs))
            Right r -> do
              (_, results) <- execEvalModuleWithDeonticLog cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
              Text.putStrLn (render c.root)
              forM_ (zip whats results) \ ((_, w), (res, steps)) -> case w of
                Cov s j -> do
                  Text.putStrLn ("-- script " <> tshow s <> " first " <> tshow j <> " events: " <> answerOf res)
                  forM_ steps \ st -> Text.putStrLn ("   " <> tshow (st.dsNorm >>= (.nkAction), st.dsNorm >>= (.nkBearer), st.dsOutcome, st.dsScrutiny))
                  Text.putStrLn ("   classified: " <> tshow [ (o.occNode.nid, o.occState) | o <- classify (refusalOf res) steps c.root ])
                _ -> pure ()
    -- how large a module can be: L4_GEN_SIZES=1 times modules of N directives
    sizes <- runIO (lookupEnv "L4_GEN_SIZES")
    for_ sizes \ _ ->
      it "times modules of a few directives and of many" moduleSizes
    describe "classify reads the states of the review's three cases" do
      -- an ROR won by its left side is done, and the side it did not need is
      -- dropped, however far it had got
      it "MUST ROR MAY: the MAY is dropped once the MUST has been done" do
        statesAt "MUST ROR MAY" "prompt" 0 `shouldReturn` [(0, Awaiting), (1, Awaiting), (2, Awaiting)]
        statesAt "MUST ROR MAY" "prompt" 1 `shouldReturn` [(0, Done), (1, Done), (2, Dropped)]
      -- the barrier was armed, and is not "not started" once the choice is made
      it "MUST ROR EVERY ... ONCE ALL HAVE: the barrier, armed, is dropped, with what it would have handed on to" do
        let lab = "MUST ROR EVERY MUST ONCE ALL HAVE (2) LEST BREACH BY"
        statesAt lab "prompt" 0 `shouldReturn` [(0, Awaiting), (1, Awaiting), (2, Awaiting), (4, NotStarted), (5, NotStarted)]
        statesAt lab "prompt" 1 `shouldReturn` [(0, Done), (1, Done), (2, Dropped), (4, Dropped), (5, Dropped)]
      -- the refusal ends the run while the SHANT is open, and never happens once the SHANT is kept
      it "SHANT ROR REFUSE: refused while the SHANT is open, and a REFUSE that was never raised once it is kept" do
        statesAt "SHANT ROR REFUSE" "early" 0 `shouldReturn` [(0, Failed), (1, Dropped), (2, Failed)]
        statesAt "SHANT ROR REFUSE" "early" 1 `shouldReturn` [(0, Failed), (1, Dropped), (2, Failed)]
        statesAt "SHANT ROR REFUSE" "early" 2 `shouldReturn` [(0, Done), (1, Done), (2, Dropped)]
    it "has a witness for every outcome of the step log" do
      sort (map shownName outcomeWitnesses) `shouldBe` sort (conNames (Proxy :: Proxy StepOutcome))
    it "writes everything the guard says it writes: its constructors are in the checked tree, its spellings in the source" do
      (names, source) <- corpusNames
      let claims = [ (t, ev) | g <- guarded, (t, c) <- namedCovers g, Writes _ ev <- [c] ]
      [ (t, n) | (t, InTree ns) <- claims, n <- ns, n `Set.notMember` names ] `shouldBe` []
      [ (t, f) | (t, InText fs) <- claims, f <- fs, not (f `Text.isInfixOf` source) ] `shouldBe` []
  beforeAll (scopeFromEnv >>= runAll) do
    it "prints the table" \ r -> do
      Text.putStrLn ""
      Text.putStrLn ("generators' coverage: " <> tshow r.cases <> " contracts in " <> tshow r.modules <> " modules, " <> tshow r.tally.runs <> " first calls at a cut, scope " <> tshow r.scope)
      Text.putStrLn ("kinds: " <> tshow (length baseKinds) <> " base (" <> tshow (length pairKindNames) <> " of them parts of a pair at full, " <> tshow (length coreKindNames) <> " at ci), "
        <> tshow (length groupGrid) <> " groups of each modal, join line and size, " <> tshow (length repeatKinds) <> " that call themselves, "
        <> tshow (length wrappedKinds) <> " beside a HENCE or a LEST, " <> tshow (length nestKinds) <> " nesting a class in a class, " <> tshow (length droppedKinds) <> " that a MAY's choice drops; "
        <> tshow (length (corpus Full) - length (corpus Ci)) <> " more contracts at full than at ci")
      for_ (tableText r) Text.putStrLn
      Text.putStrLn ""
      for_ (nestedText r) Text.putStrLn
      Text.putStrLn ""
      Text.putStrLn ("steps by outcome: " <> tshow (Map.toList r.tally.outcomes))
      Text.putStrLn ("answers by form: " <> tshow (Map.toList r.tally.answers))
      Text.putStrLn ("anomalies (the log and the parent's route disagree): " <> tshow (Map.toList r.tally.anomalies))
      for_ (take 60 (Map.elems r.tally.examples)) \ e -> Text.putStrLn ("  " <> e)
      Text.putStrLn ("C2: cuts compared " <> tshow r.tally.c2.cuts' <> ", the same answer, ledger and notes " <> tshow r.tally.c2.same
        <> "; cut logs that begin with the first call's own log " <> tshow r.tally.c2.logPrefix <> ", that do not " <> tshow r.tally.c2.logOther)
      for_ (classCounts r.tally.c2) \ (k, n) -> Text.putStrLn ("  " <> pad 14 (tshow k) <> padL 6 (tshow n) <> "  " <> c2ClassNote k)
      -- the cases, whole; every one with L4_GEN_FINDINGS=all, else three of each class
      every <- (== Just "all") <$> lookupEnv "L4_GEN_FINDINGS"
      let some = if every then id else take 3
      for_ [ k | k <- [minBound .. maxBound], k /= SameWaiting ] \ k -> do
        let os = inClass k r.tally.c2
        unless (null os) $ Text.putStrLn ("C2 " <> tshow k <> ": " <> tshow (length os) <> ", the first " <> tshow (length (some os)))
        for_ (some os) \ o -> for_ (otherText o) Text.putStrLn
      let directives = r.tally.runs + r.tally.c2.cuts'
      Text.putStrLn ("rate: " <> tshow directives <> " directives (the first calls, and C2's whole runs and cuts) in " <> tshow r.cpu <> " CPU s, of which "
        <> tshow r.checking <> " type-checking: " <> tshow (fromIntegral directives / r.cpu :: Double) <> " directives per CPU second; " <> tshow r.wall <> " s wall")
    it "reaches every cell of construct × state, except those that cannot occur" \ r ->
      [ (rowName row, stText s) | row <- allRows, s <- [minBound .. maxBound], not (isJust (impossible row s)), Map.findWithDefault 0 (row, s) r.tally.cells == 0 ] `shouldBe` []
    it "reaches every cell by at least three contracts, so that none rests on one or two" \ r ->
      thinCells r `shouldBe` []
    it "does not list as impossible a cell it reaches" \ r ->
      [ (rowName row, stText s) | row <- allRows, s <- [minBound .. maxBound], isJust (impossible row s), Map.findWithDefault 0 (row, s) r.tally.cells > 0 ] `shouldBe` []
    -- no pair is listed as impossible: a parent that can have a child holds
    -- a child of every class
    it "reaches every construct nested in every other" \ r ->
      [ (p, c) | p <- parentClasses, c <- tableClasses, Map.findWithDefault 0 (p, c) r.tally.nested == 0 ] `shouldBe` []
    it "answers with every value the guard says a run answers with, and never with one it says none does" \ r -> do
      let claims = [ ev | g <- guarded, (_, c) <- namedCovers g, ev <- case c of { Writes _ e -> [e]; SkipsUnseen _ ns -> [InAnswers ns]; _ -> [] } ]
          seen k = Map.findWithDefault 0 k r.tally.answers > 0
          unseen = [ n | g <- guarded, (_, SkipsUnseen _ ns) <- namedCovers g, n <- ns ]
      [ n | InAnswers ns <- claims, n <- ns, n `notElem` unseen, not (seen n) ] `shouldBe` []
      [ n | n <- unseen, seen n ] `shouldBe` []
    it "reaches every outcome of the step log" \ r ->
      -- only the part of an UNTIL or EXPIRES drops a duty, and those are EndingsSpec's
      [ o | o <- conNames (Proxy :: Proxy StepOutcome), Map.findWithDefault 0 o r.tally.outcomes == 0 ] `shouldBe` ["DroppedByEnd"]
    it "finds the log and the parent's route in agreement about what was reached" \ r ->
      Map.toList r.tally.anomalies `shouldBe` []
    it "settles no obligation twice (which is why a duty is partly done only when it is armed more than once)" \ r ->
      r.tally.resettled `shouldBe` 0
    it "counts C2's cuts by what differs, each class apart, and none unexplained" \ r -> do
      r.tally.c2.cuts' `shouldSatisfy` (> 0)
      classCounts r.tally.c2 `shouldBe` c2Pins r.scope
    it "lists the cases of each class, as the golden file does" \ r -> case r.scope of
      Ci   -> checkGolden (goldenLines r.tally.c2)
      Full -> pendingWith "the golden file is of the ci scope; the counts above are pinned for full"
  where
    proxyOf :: [a] -> Proxy a
    proxyOf _ = Proxy

classCounts :: C2 -> [(C2Class, Int)]
classCounts c = [ (k, length (inClass k c)) | k <- [minBound .. maxBound] ]

c2ClassNote :: C2Class -> Text
c2ClassNote = \ case
  SameWaiting   -> "a barrier waited at an end of a call (something happened to it after the cut), and the answers are the same (not a difference)"
  Loud          -> "the calls stop with an error where one run does not (until #1315 the error of #1266: must be 0)"
  LostSide      -> "the calls' answer is the one run's without the lost side an open ROR prints, and no barrier waited (Strategy's ruling: the answer of a call that ends with an open ROR has to show the lost side while the other side can still fail at that instant; every case before #1315, at the ci scope, held a barrier on a side of the ROR that was armed and that nothing happened to after the cut, and a lost side across a call where a group waited is a Silent class; none at all since #1315, which keeps the group across the call)"
  RefuseInOr    -> "NORM-LOG-SPEC §6.1 card S1 condition 3 (built, so 0 at the ci scope): the calls refuse with the message of a REFUSE beside an open ROR side, one run does not"
  SilentNoRor   -> "a barrier waited at an end of a call, the calls answer without an error, and differ; no ROR in the contract (#1266, silent, fixed by #1315: must be 0)"
  SilentWithRor -> "the same, with an ROR in the contract (#1266, silent, and holds a lost side across a call where a group waited: fixed by #1315, must be 0)"
  LedgerDiffers -> "known, legalese/l4-ide#1260 case 3, in a contract with a RECORD, COMMIT or ATTEST on a side of an ROR: the answers are the same, the ledger or the notes differ (which side of an open ROR made a record: until #1342 the dropped side's record was not marked in the second call, and a RECALL there read it: must be 0)"
  NoteOnly      -> "harmless, counted apart: the answers are the same and only the note that an obligation was entered after its own deadline differs, in a contract with an ROR with a REFUSE operand (Strategy's ruling)"
  Unexplained   -> "none of the above: must be 0 (the same answers with other notes or ledger, or a difference with a barrier armed at the cut that nothing happened to, are here)"

-- | C2's cuts by class, pinned by scope. The cases of each class at @ci@ are
-- in the golden file ('goldenFile'). 'Loud', 'SilentNoRor' and 'SilentWithRor'
-- (legalese/l4-ide#1266) are pinned at zero since legalese/l4-ide#1315 (merged
-- 2026-12-24), and so is 'LostSide': a listed exception (Strategy's ruling,
-- 2026-12-24: the answer of a call that ends with an open ROR has to show the lost
-- side while the other side can still fail at that instant), which nothing reaches
-- at the @ci@ or the @full@ scope now that the call keeps the group. A pin that
-- fails is a fault that has come back, or a case of the listed exception.
-- 'LedgerDiffers' is legalese/l4-ide#1260 case 3, at zero since
-- legalese/l4-ide#1342, and 'NoteOnly' is harmless.
-- 'RefuseInOr' is not #1315's: it is NORM-LOG-SPEC
-- §6.1 card S1 condition (3), "if the trace ends with the refusal held and
-- another alternative still owed, the answer is the residual, which keeps the
-- held refusal as an alternative", answered 2026-12-15. Until it was built
-- (step C of S1's build, 2026-12-26) the pin was 27, and 45 between its step A
-- and step C, where more RORs held a refusal; it is at zero at the @ci@ scope
-- now, so a pin that fails is a fault that has come back. The @full@ pin was
-- not measured again when it was built.
-- The counts are from a run on the head of unstable at bf4c95cf1b (the merge of
-- #1315) with this module's commits, on 2026-12-24, and for 'SameWaiting' and
-- 'LedgerDiffers' from #1342, on 2026-12-25.
c2Pins :: Scope -> [(C2Class, Int)]
c2Pins = \ case
  Ci   -> zip [minBound .. maxBound] [953, 0, 0, 0, 0, 0, 0, 0, 0]
  Full -> zip [minBound .. maxBound] [6100, 0, 0, 67, 0, 0, 0, 0, 0]

-- | The golden file of C2's cases at the @ci@ scope: one case a line, sorted,
-- with its class: @class TAB contract TAB events TAB calls@. When it is missing
-- the first run writes it and fails; to regenerate it after a change that is
-- meant, delete it, run the suite at the @ci@ scope, read the diff in git, and
-- commit it. A run that finds it different fails and lists the cases that
-- moved.
goldenFile :: FilePath
goldenFile = "test/golden/generator-coverage-c2.txt"

goldenLines :: C2 -> [Text]
goldenLines c = sort
  [ Text.intercalate "\t" [tshow k, o.otherContract, Text.intercalate ", " o.otherEvents, Text.intercalate " | " (map (Text.intercalate ", ") o.otherCut)]
  | (k, os) <- Map.toList c.byClass, o <- os ]

checkGolden :: [Text] -> IO ()
checkGolden actual = do
  -- cabal runs the suite in the package's directory; a run from the repository's root finds it too
  inPackage <- doesDirectoryExist "test"
  let path = if inPackage then goldenFile else "jl4-core/" <> goldenFile
  exists <- doesFileExist path
  if not exists
    then do
      createDirectoryIfMissing True (takeDirectory path)
      Text.writeFile path (Text.unlines actual)
      expectationFailure ("wrote " <> path <> " (" <> show (length actual) <> " cases): read it, commit it, and run again")
    else do
      expected <- Text.lines <$> Text.readFile path
      let lost = take 5 (expected \\ actual)
          gained = take 5 (actual \\ expected)
      when (expected /= actual) $
        expectationFailure $ unlines $
          [ path <> " differs: " <> show (length expected) <> " cases there, " <> show (length actual) <> " now"
          , "in the file and not now (first 5):" ] <> map Text.unpack lost
          <> ["now and not in the file (first 5):"] <> map Text.unpack gained
          <> ["to take the new cases as meant: delete the file, run the suite at the ci scope, and commit what it writes"]

outcomeWitnesses :: [StepOutcome]
outcomeWitnesses =
  [ Waiting, PartyMismatch, ActionMismatch, GuardFailed, EarlyAct 0, Matched DS.ToHence, Expired DS.ToHence 0
  , Breached (DS.MkBreachSummary Nothing Nothing Nothing Nothing [] 0 Nothing)
  , Joined ValRAnd (DS.MkJoinNote DS.JoinPending Nothing Nothing [] Nothing Nothing Nothing False)
  , JoinReleased, JoinExpired DS.ToHence 0, JoinFailed DS.ToHence, JoinStalled, DS.DroppedByEnd ]

-- | Time modules of N directives of one contract: what the type checker and
-- the evaluator cost, in CPU seconds, to choose a batch size
-- ('batchDirectives') from numbers.
moduleSizes :: IO ()
moduleSizes = do
  cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
  let c = head' [ mkCase n t | (n, t) <- baseKinds, n == "EVERY MUST UPON EACH (2) HENCE MUST OF THE ARMING LEST BREACH BY" ]
      (src, _) = moduleOf [c]
      ls = Text.lines src
      prefix = takeWhile (not . ("#EVAL" `Text.isPrefixOf`)) ls
      ds = filter ("#EVAL" `Text.isPrefixOf`) ls
  forM_ [10, 100, 300, 1000, 3000 :: Int] \ n -> do
    let m = Text.unlines (prefix <> take n (cycle ds))
    c0 <- getCPUTime
    case checkWithImports (vfsFromList []) m of
      Left errs -> expectationFailure (show (take 2 errs))
      Right r -> do
        c1 <- r.tcdModule `seq` getCPUTime
        (_, results) <- execEvalModuleWithDeonticLog cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
        c2' <- length results `seq` getCPUTime
        let secs a b = fromIntegral (b - a) / 1e12 :: Double
        Text.putStrLn ("module of " <> tshow n <> " directives: check " <> tshow (secs c0 c1) <> " CPU s, run " <> tshow (secs c1 c2') <> " CPU s, " <> tshow (fromIntegral n / secs c0 c2') <> " directives per CPU s")
  where
    head' = \ case
      (x : _) -> x
      []      -> error "moduleSizes: no such kind"

-- | Every cover a guarded type gives, with the type's name.
namedCovers :: Guarded -> [(Text, Cover)]
namedCovers = \ case
  Guarded name ws cover -> [ (name, cover w) | w <- ws ]
  Shapes name ws cover  -> [ (name, cover w) | w <- ws ]

-- | A cover says something: a reason is not empty, and a spelling is named.
checkAnswered :: Cover -> Expectation
checkAnswered = \ case
  Writes why ev -> do
    Text.null why `shouldBe` False
    case ev of
      InTree ns -> ns `shouldNotBe` []
      InText fs -> fs `shouldNotBe` []
      InAnswers ns -> ns `shouldNotBe` []
  Skips why -> Text.null why `shouldBe` False
  SkipsUnseen why ns -> (Text.null why, null ns) `shouldBe` (False, False)
  NotContract why -> Text.null why `shouldBe` False

-- | The states of a kind's nodes after the first @k@ events of a script, by node
-- number, for a unit test of 'classify'.
statesAt :: Text -> Text -> Int -> IO [(Int, St)]
statesAt lab script k = case [ c | c <- corpus Full, c.label == lab ] of
  [] -> [] <$ expectationFailure ("no kind " <> Text.unpack lab)
  (c : _) -> do
    let (src, whats) = moduleOf [c]
        wanted = [ s | (s, (nm, _)) <- zip [0 ..] (scripts c.root), nm == script ]
    cfg <- resolveEvalConfig (Just fixedNow) apiDefaultPolicy
    case (checkWithImports (vfsFromList []) src, wanted) of
      (Left errs, _) -> [] <$ expectationFailure (show (take 3 errs))
      (_, []) -> [] <$ expectationFailure ("no script " <> Text.unpack script)
      (Right r, s : _) -> do
        (_, results) <- execEvalModuleWithDeonticLog cfg r.tcdEntityInfo emptyEnvironment r.tcdModule
        case [ (res, steps) | ((_, Cov s' j), (res, steps)) <- zip whats results, s' == s, j == k ] of
          ((res, steps) : _) -> pure [ (o.occNode.nid, o.occState) | o <- classify (refusalOf res) steps c.root ]
          [] -> [] <$ expectationFailure "no such cut"

-- | The constructor names of the checked tree of the base kinds, and their
-- source, for the guard's test.
corpusNames :: IO (Set.Set String, Text)
corpusNames = do
  let cs = [ mkCase n t | (n, t) <- baseKinds ]
      (src, _) = moduleOf cs
  case checkWithImports (vfsFromList []) src of
    Left errs -> do
      expectationFailure ("the corpus does not type-check: " <> show (take 3 errs))
      pure (Set.empty, src)
    Right r -> pure (treeNames (show r.tcdModule), src)
