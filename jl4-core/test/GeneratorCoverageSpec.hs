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
--   1. /A guard on the syntax./ One total @\\ case@ (no wildcard, so a new
--      constructor fails the build under @-Werror@) on each syntax type that
--      shapes a contract, answering what the generator writes for the
--      constructor or why it does not: 'DeonticModal', 'Subject', 'Join',
--      'Threshold', 'Deadline', 'Opening', 'Anchor', 'LifecyclePoint',
--      'Filter' and every constructor of 'Expr'. A second total match, on
--      'StepOutcome', says what each step of the deontic log does to the
--      state of the obligation that took it. The tests tie the guard to the
--      tree: a witness for every constructor (and no constructor without
--      one), and every constructor the guard says is written occurs in the
--      parsed and checked corpus.
--
--   2. /A generator./ A small ADT ('Node') of contracts rendered to L4 text,
--      and an enumeration of its kinds ('baseKinds', 'wrappedKinds',
--      'nestKinds'): every contract of one kind, and (as the environment
--      variable @L4_GEN_SCOPE@, @ci@ or @full@, says) every pair of some of
--      the kinds joined by @RAND@ and by @ROR@. Nothing is drawn at random: a
--      case is named by its kinds.
--
--   3. /A count of the state at the cut./ Each contract is run over each
--      prefix of a few event lists (the first call of a cut is
--      @EVALTRACE contract 0 (LIST e1, …, ek)@), with the deontic step log
--      on, and every occurrence of a construct is put in one of five states:
--      not started, awaiting, partly done, failed, done ('St'; 'classify').
--      The test fails when a construct × state is never reached, except for
--      the cells listed in 'impossible' with their reasons, or when a
--      construct is never seen nested in another, and it prints the table.
--
-- This is a COVERAGE COUNT, not an oracle: the state is read off what the
-- evaluator itself logged, so a wrong log cannot make any law pass. It is
-- also the first half of a run of C2 (BreachClocksSpec: a run cut into calls
-- is the run) over the same cases, where the two known exceptions are
-- counted apart and pinned ('c2Pins').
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
module GeneratorCoverageSpec (spec) where

import Control.Exception (evaluate)
import Control.Monad (forM_, when)
import Data.Foldable (for_, toList)
import Data.IORef (atomicModifyIORef', newIORef, readIORef)
import Data.List (isPrefixOf, nub, sort)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import Data.Proxy (Proxy (..))
import qualified Data.Set as Set
import Data.Text (Text)
import qualified Data.Text as Text
import qualified Data.Text.IO as Text
import qualified Data.Text.Lazy as LText
import qualified Data.Text.Lazy.Encoding as LText
import Data.Time (UTCTime (..), diffUTCTime, fromGregorian, getCurrentTime, secondsToDiffTime)
import qualified Data.TreeDiff as TD
import qualified Data.TreeDiff.OMap as OMap
import GHC.Generics (C1, D1, Generic, Meta (..), Rep, (:+:))
import GHC.TypeLits (KnownSymbol, symbolVal)
import System.CPUTime (getCPUTime)
import System.Environment (lookupEnv)
import Test.Hspec
import qualified Data.Aeson as Aeson

import L4.API.VirtualFS (checkWithImports, vfsFromList)
import L4.Annotation (emptyAnno)
import L4.Evaluate.ValueLazy (NF (..), RBinOp (..), Value (ValBreached))
import L4.EvaluateLazy
  ( EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , execEvalModuleWithDeonticLog
  , prettyEvalException
  , resolveEvalConfig
  )
import L4.EvaluateLazy.DeonticStep
  ( DeonticStep (..)
  , MemberOf (..)
  , NormKey (..)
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
  = Writes Text [String]
    -- ^ writes it: the text written, and the constructors of the checked
    -- tree (as tree-diff names them) the corpus must contain because of it
  | Skips Text
    -- ^ builds a contract and is not written: why
  | NotContract Text
    -- ^ is not a contract-valued form: why

coverModal :: DeonticModal -> Cover
coverModal = \ case
  DMust    -> Writes "MUST" ["DMust"]
  DMay     -> Writes "MAY" ["DMay"]
  DMustNot -> Writes "SHANT" ["DMustNot"]
  DDo      -> Writes "DO" ["DDo"]

coverSubject :: Subject n -> Cover
coverSubject = \ case
  Party {} -> Writes "PARTY P<i>" ["Party"]
  Every {} -> Writes "EVERY p IN (LIST P<i>, …), a roll of 1 to 3" ["Every"]

coverJoin :: Join n -> Cover
coverJoin = \ case
  JoinOnce {} -> Writes "ONCE ALL HAVE [WITHIN w]" ["JoinOnce"]
  JoinUpon {} -> Writes "UPON EACH [WITHIN w]" ["JoinUpon"]

coverThreshold :: Threshold n -> Cover
coverThreshold = \ case
  AllHave {} -> Writes "ALL HAVE" ["AllHave"]

coverDeadline :: Deadline n -> Cover
coverDeadline = \ case
  MkDeadline {} -> Writes "WITHIN d [OF anchor]" ["MkDeadline"]
  MkBefore {}   -> Skips "BEFORE date is a DATE, lowered with DATE_SERIAL, which refuses a run whose clock starts at a number (every case here starts at 0); a dated run is not written"

coverOpening :: Opening n -> Cover
coverOpening = \ case
  MkOpening {} -> Writes "AFTER o [OF anchor]" ["MkOpening"]

coverAnchor :: Anchor n -> Cover
coverAnchor = \ case
  AnchorJoin {}     -> Writes "OF THE JOIN" ["AnchorJoin"]
  AnchorDeadline {} -> Writes "OF THE DEADLINE" ["AnchorDeadline"]
  AnchorArming {}   -> Writes "OF THE ARMING" ["AnchorArming"]
  AnchorAt {}       -> Writes "OF 6 (an instant) and OF (THE JOIN) (a lifecycle value)" ["AnchorAt"]

coverLifecycle :: LifecyclePoint -> Cover
coverLifecycle = \ case
  LifecycleJoin     -> Writes "OF (THE JOIN)" ["LifecycleJoin"]
  LifecycleDeadline -> Writes "OF (THE DEADLINE)" ["LifecycleDeadline"]
  LifecycleArming   -> Writes "OF (THE ARMING)" ["LifecycleArming"]
  LifecycleInstant  -> Writes "PROVIDED THE INSTANT GREATER THAN 2 (a guard; it is no anchor)" ["LifecycleInstant"]

coverFilter :: Filter n -> Cover
coverFilter = \ case
  Who {}   -> Skips "WHO narrows a roll to some of its members, and the generator writes the rolls it wants: a filter adds no contract shape"
  Whose {} -> Skips "WHOSE is WHO with a field name filled in: the same, and no contract shape"

-- | Every constructor of 'Expr', with no wildcard: a new combinator that can
-- return a contract is a compile error here until somebody decides what to
-- generate for it.
coverExpr :: Expr n -> Cover
coverExpr = \ case
  And {}         -> NotContract "a BOOLEAN"
  Or {}          -> NotContract "a BOOLEAN"
  RAnd {}        -> Writes "(l RAND r)" ["RAnd"]
  ROr {}         -> Writes "(l ROR r)" ["ROr"]
  Implies {}     -> NotContract "a BOOLEAN"
  Equals {}      -> NotContract "a BOOLEAN"
  Not {}         -> NotContract "a BOOLEAN"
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
  Proj {}        -> NotContract "a field of a record, whatever its type; a contract held in a field is not written"
  Lam {}         -> NotContract "a function, not a contract"
  App {}         -> Skips "a call returns whatever its definition returns; the generator inlines each part and writes no named rule, so a contract reached through a name is not written"
  AppNamed {}    -> Skips "the same as App, with named arguments"
  Update {}      -> NotContract "a record; a contract held in a record is not written"
  Phrase {}      -> NotContract "an unchecked phrase: the type checker resolves it into another form before anything runs"
  IfThenElse {}  -> Writes "(IF 1 EQUALS 1 THEN c ELSE c'), the condition fixed at check time" ["IfThenElse"]
  MultiWayIf {}  -> Skips "chooses a contract by guards over givens, which no trace changes; the contract it yields is one of the shapes written"
  Regulative {}  -> Writes "a duty (PARTY …) or a group (EVERY …)" ["Regulative"]
  Consider {}    -> Skips "chooses a contract by pattern over givens, which no trace changes; the contract it yields is one of the shapes written"
  Lit {}         -> NotContract "a literal"
  Percent {}     -> NotContract "a NUMBER"
  List {}        -> NotContract "a LIST"
  Where {}       -> Skips "binds a name over a contract, which is the contract; the shape inside is one of those written"
  LetIn {}       -> Skips "binds a name over a contract, which is the contract; the shape inside is one of those written"
  Event {}       -> NotContract "an event, not a contract; the events are the trace's, written as (EVENT P a t) and (WAITUNTIL t)"
  Fetch {}       -> NotContract "a value read from outside the program"
  Env {}         -> NotContract "a value read from outside the program"
  Post {}        -> NotContract "a request sent outside the program"
  Record {}      -> Writes "(RECORD `r<i>` IS <i> HENCE c), an event-free step" ["Record"]
  ReadCell {}    -> NotContract "a value read from the ledger"
  Concat {}      -> NotContract "a STRING"
  AsString {}    -> NotContract "a STRING"
  Breach {}      -> Writes "(BREACH BY P<i>), a terminal" ["Breach"]
  Refuse {}      -> Writes "(REFUSE \"r<i>\"), a terminal" ["Refuse"]
  Inert {}       -> NotContract "grammatical scaffolding that evaluates to a boolean identity"
  Lifecycle {}   -> NotContract "a NUMBER, an instant: written inside anchors (OF (THE JOIN)), where it is a value and not a contract"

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
data Guarded = forall a. (Show a, Generic a, ConNames (Rep a)) => Guarded Text [a] (a -> Cover)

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
  ]
  where
    a = emptyAnno
    e = Lit emptyAnno (NumericLit emptyAnno 0) :: Expr ()

exprWitnesses :: [Expr ()]
exprWitnesses =
  [ And a e e, Or a e e, RAnd a e e, ROr a e e, Implies a e e, Equals a e e, Not a e
  , Plus a e e, Minus a e e, Times a e e, DividedBy a e e, Modulo a e e, Cons a e e
  , Leq a e e, Geq a e e, Lt a e e, Gt a e e
  , Proj a e (), Lam a (MkGivenSig a []) e, App a () [], AppNamed a () [] Nothing
  , Update a e [] Nothing, Phrase a [], IfThenElse a e e e, MultiWayIf a [] e
  , Regulative a deonton, Consider a e [], e, Percent a e, List a [], Where a e [], LetIn a [] e
  , Event a (MkEvent a e e e False), Fetch a e, Env a e, Post a e e e
  , Record a Nothing e e False Nothing, ReadCell a Nothing False RecallLast e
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
      , join = Nothing
      , hence = Nothing
      , lest = Nothing
      }

-- | Every constructor name the checked tree of a module holds.
treeNames :: TD.Expr -> Set.Set String
treeNames = \ case
  TD.App c xs -> Set.insert c (foldMap treeNames xs)
  TD.Rec c m  -> Set.insert c (foldMap (treeNames . snd) (OMap.toList m))
  TD.Lst xs   -> foldMap treeNames xs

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
  | After Anch
  | AfterWithin Anch Anch
  deriving stock (Eq, Show)

data Guard = NoGuard | InstantGuard
  deriving stock (Eq, Show)

-- | The join line of a group: none (a distributive group), @ONCE ALL HAVE@
-- and @UPON EACH@, each with or without its own @WITHIN@.
data GJoin = NoJoin | Once | OnceWithin | Upon | UponWithin
  deriving stock (Eq, Show)

data Terminal' = Fulfilled | BreachBy | RefuseT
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
  | FGroup GModal GJoin Int Bool (Maybe Node) (Maybe Node)
    -- ^ modal, join line, members, whether each member's deadline is its own, HENCE, LEST
  | FAnd Node Node
  | FOr Node Node
  | FTerm Terminal'
  | FRecord Node
  | FIf Bool Node Node
  deriving stock (Eq, Show)

-- | The rows of the table: the construct, and for the obligations the modal.
data Row
  = RDuty GModal | RBarrier GModal | RFork GModal | RDistrib GModal
  | RRand | RRor | RFulfilled | RBreach | RRefuse | RRecord | RIf
  deriving stock (Eq, Ord, Show)

allRows :: [Row]
allRows =
  [ f m | f <- [RDuty, RBarrier, RFork, RDistrib], m <- [minBound .. maxBound] ]
    <> [RRand, RRor, RFulfilled, RBreach, RRefuse, RRecord, RIf]

-- | The row of a node, a total match on the generator's own form.
rowOf :: Form -> Row
rowOf = \ case
  FDuty m _ _ _ _ -> RDuty m
  FGroup m j _ _ _ _ -> case j of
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
    RefuseT   -> RRefuse
  FRecord _ -> RRecord
  FIf {}    -> RIf

-- | The classes nested pairs are counted in: a parent and a child, with the
-- modal and the length of the roll forgotten.
data Class = CDuty | CBarrier | CFork | CDistrib | CAnd | COr | CFulfilled | CBreach | CRefuse | CRecord | CIf
  deriving stock (Eq, Ord, Show, Enum, Bounded)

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

-- | Which classes can have a child: a duty and a group through HENCE and LEST
-- (a distributive group has neither), a compound through its operands, a
-- record through its HENCE, an IF through its branches.
parentClasses :: [Class]
parentClasses = [CDuty, CBarrier, CFork, CAnd, COr, CRecord, CIf]

-- | The direct children of a node.
children :: Node -> [Node]
children (Node _ f) = case f of
  FDuty _ _ _ h l  -> toList h <> toList l
  FGroup _ _ _ _ h l -> toList h <> toList l
  FAnd a b         -> [a, b]
  FOr a b          -> [a, b]
  FTerm _          -> []
  FRecord k        -> [k]
  FIf _ t e        -> [t, e]

descendants :: Node -> [Node]
descendants n = n : concatMap descendants (children n)

-- | Number the nodes of a contract from the given number, in source order.
number :: Int -> Node -> (Node, Int)
number i (Node _ f) = case f of
  FDuty m w g h l ->
    let (h', i1) = numMaybe (i + 1) h
        (l', i2) = numMaybe i1 l
    in (Node i (FDuty m w g h' l'), i2)
  FGroup m j n v h l ->
    let (h', i1) = numMaybe (i + n) h
        (l', i2) = numMaybe i1 l
    in (Node i (FGroup m j n v h' l'), i2)
  FAnd a b ->
    let (a', i1) = number (i + 1) a
        (b', i2) = number i1 b
    in (Node i (FAnd a' b'), i2)
  FOr a b ->
    let (a', i1) = number (i + 1) a
        (b', i2) = number i1 b
    in (Node i (FOr a' b'), i2)
  FTerm t -> (Node i (FTerm t), i + 1)
  FRecord k ->
    let (k', i1) = number (i + 1) k
    in (Node i (FRecord k'), i1)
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
      <> guardText g <> windowText i w <> clause "HENCE" h <> clause "LEST" l <> ")"
  FGroup m j n v h l ->
    "(EVERY p IN (LIST " <> Text.intercalate ", " [ party (i + k) | k <- [0 .. n - 1] ] <> ") "
      <> modalText m <> " " <> action i <> " WITHIN " <> memberDeadline i n v <> joinText i j
      <> clause "HENCE" h <> clause "LEST" l <> ")"
  FAnd a b -> "(" <> render a <> " RAND " <> render b <> ")"
  FOr a b  -> "(" <> render a <> " ROR " <> render b <> ")"
  FTerm t -> case t of
    Fulfilled -> "FULFILLED"
    BreachBy  -> "(BREACH BY " <> party i <> ")"
    RefuseT   -> "(REFUSE \"r" <> tshow i <> "\")"
  FRecord k -> "(RECORD `r" <> tshow i <> "` IS " <> tshow i <> " HENCE " <> render k <> ")"
  FIf b t e -> "(IF " <> (if b then "1 EQUALS 1" else "1 EQUALS 2") <> " THEN " <> render t <> " ELSE " <> render e <> ")"
  where
    clause kw = maybe "" (\ c -> " " <> kw <> " " <> render c)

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

guardText :: Guard -> Text
guardText = \ case
  NoGuard      -> ""
  InstantGuard -> " PROVIDED THE INSTANT GREATER THAN 2"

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
group m j n h l = mk (FGroup m j n False h l)

-- | A group whose members have a deadline each, so that one can lapse while
-- another is still open.
groupEach :: GModal -> GJoin -> Int -> Maybe Node -> Maybe Node -> Node
groupEach m j n h l = mk (FGroup m j n True h l)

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
  , ("MUST PROVIDED THE INSTANT", mk (FDuty Must w InstantGuard Nothing Nothing))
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
  , ("MUST HENCE RECORD", thenHence (mk (FRecord (duty Must w))))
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
  , ("RECORD HENCE MUST", mk (FRecord (duty Must w)))
  , ("IF true THEN MUST ELSE FULFILLED", mk (FIf True (duty Must w) (term Fulfilled)))
  , ("MUST RAND SHANT", mk (FAnd (duty Must w) (duty Shant w)))
  , ("MUST ROR MAY", mk (FOr (duty Must w) (duty May w)))
  ]
  where
    w = Within Plain

-- | Each duty modal and each group beside a duty's HENCE, so that a group of
-- any modal is also seen before it has started.
wrappedKinds :: [(Text, Node)]
wrappedKinds =
  [ ("MUST HENCE " <> n, thenHence c) | (n, c) <- inner ]
  where
    inner =
      [ ("MAY", duty May (Within Plain))
      , ("SHANT", duty Shant (Within Plain))
      , ("DO", duty Do (Within Plain))
      , ("EVERY MUST ONCE ALL HAVE (2)", group Must Once 2 (Just (term Fulfilled)) Nothing)
      , ("EVERY MAY ONCE ALL HAVE (2)", group May Once 2 (Just (term Fulfilled)) Nothing)
      , ("EVERY SHANT ONCE ALL HAVE (2)", group Shant Once 2 (Just (term Fulfilled)) (Just (term BreachBy)))
      , ("EVERY DO ONCE ALL HAVE (2)", group Do Once 2 (Just (term Fulfilled)) Nothing)
      , ("EVERY MUST UPON EACH (2)", group Must Upon 2 (Just (term Fulfilled)) Nothing)
      , ("EVERY MAY UPON EACH (2)", group May Upon 2 (Just (term Fulfilled)) Nothing)
      , ("EVERY SHANT UPON EACH (2)", group Shant Upon 2 (Just (term Fulfilled)) Nothing)
      , ("EVERY DO UPON EACH (2)", group Do Upon 2 (Just (term Fulfilled)) Nothing)
      , ("EVERY MUST (2), no join line", group Must NoJoin 2 Nothing Nothing)
      , ("EVERY MAY (2), no join line", group May NoJoin 2 Nothing Nothing)
      , ("EVERY SHANT (2), no join line", group Shant NoJoin 2 Nothing Nothing)
      , ("EVERY DO (2), no join line", group Do NoJoin 2 Nothing Nothing)
      ]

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
      , ("RECORD HENCE", mk . FRecord)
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
      , ("RECORD", mk (FRecord (duty Must w)))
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
  , "MUST", "MAY", "SHANT", "DO", "MUST AFTER..WITHIN", "MUST PROVIDED THE INSTANT"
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
  [ "FULFILLED", "BREACH BY", "REFUSE", "MUST", "SHANT", "MUST HENCE MUST"
  , "EVERY MUST ONCE ALL HAVE (2) LEST BREACH BY"
  , "EVERY MUST UPON EACH (2) HENCE MUST OF THE ARMING LEST BREACH BY"
  , "EVERY MUST (2), no join line"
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
      FGroup _ _ k _ _ _ -> [ (i + j, i) | j <- [0 .. k - 1] ]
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
-- given nothing), and with a call for every event (BreachClocksSpec's @cuts@).
cutEnds :: Int -> [[Int]]
cutEnds n = [ [j, n] | j <- [1 .. n] ] <> [ [1 .. n] | n > 2 ]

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

-- | The text of a nested @EVALTRACE@: the contract over the slices of a
-- script's events, each a call that starts at the last event of the calls
-- before it (BreachClocksSpec's @inCalls@).
callsOver :: Int -> [Ev] -> [(Int, Int)] -> Text
callsOver k evs = foldl' call ("`" <> ruleName k <> "`")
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
  , ""
  ]

-- | One module for a batch of cases: a rule for each, and a directive for
-- each cut of each script. The first call of a cut is its own directive.
moduleOf :: [Case] -> (Text, [(Int, What)])
moduleOf cs = (Text.unlines (header <> rules <> map fst directives), map snd directives)
  where
    rules = concat [ ["GIVETH A DEONTIC Actor Action", "`" <> ruleName k <> "` MEANS " <> render c.root, ""] | (k, c) <- zip [0 ..] cs ]
    directives =
      [ ("#EVAL " <> call, (k, what))
      | (k, c) <- zip [0 ..] cs
      , (s, (_, evs)) <- zip [0 ..] (scripts c.root)
      , (what, call) <- coverage k s evs <> cutRuns k s evs
      ]
    coverage k s evs =
      [ (Cov s j, callsOver k evs [(0, j)]) | j <- [0 .. length evs] ]
    cutRuns k s evs =
      [ (Cut s ends, callsOver k evs (zip (0 : ends) ends)) | ends <- cutEnds (length evs) ]

-- ---------------------------------------------------------------------------
-- 3. The state at the cut

-- | The state of an occurrence of a construct at a cut. Ordered so that a
-- table reads left to right.
--
-- How the log's steps ('effectOf') become a state, for an obligation (a
-- @PARTY@ duty, or one member of a group) by the steps whose 'nkAction' is
-- its action and whose activation is its own:
--
--   * no step of its own: 'NotStarted'. An obligation its parent handed on to
--     logs a step, if only a 'Waiting' one at the end of the stream (a test
--     checks it, 'anomalies', outside compounds: an operand of an @ROR@ whose
--     other side is fulfilled is never run, and logs nothing).
--   * steps that only looked ('Waiting', 'PartyMismatch', 'ActionMismatch',
--     'GuardFailed', 'EarlyAct'): 'Awaiting'.
--   * a 'Matched' or an 'Expired' step, by the branch it took: to HENCE,
--     'Done'; to LEST or to a breach, 'Failed'. So a @MUST@ or @DO@ is done
--     when it matched and failed when it expired; a @SHANT@ is done when its
--     deadline passed (kept) and failed when it was broken; a @MAY@ is done
--     when it was used and failed when it lapsed (its lapse takes its LEST,
--     and with none that is @FULFILLED@: "failed" means "took the LEST
--     route", and for a @MAY@ no blame goes with it).
--
-- A group is read from its members and, for a barrier (@ONCE ALL HAVE@), from
-- its own join steps, found by the join line's site: 'Done' when the join
-- released; 'Failed' when it was lost ('JoinFailed', 'JoinExpired'), stalled
-- ('JoinStalled') or a member failed; 'PartlyDone' when some members are done
-- and no join step is logged; 'Awaiting' when members are armed and none is
-- done. A group with no barrier is 'Done' when all of its members are,
-- 'Failed' when one failed, 'PartlyDone' when some are done and none failed.
--
-- A @RAND@ or an @ROR@ is read from its operands: 'NotStarted' when neither
-- has started; when exactly one operand is settled ('Done' or 'Failed') and
-- the other is not, 'PartlyDone'; when both are, a @RAND@ is 'Failed' if
-- either failed and an @ROR@ is 'Done' if either is; otherwise 'Awaiting'.
--
-- A terminal, a @RECORD@ and an @IF@ take no event and log no step of their
-- own: they are 'NotStarted' until their parent hands on to them, and then
-- 'Done' (@FULFILLED@, @RECORD@, @IF@) or 'Failed' (@BREACH BY@, @REFUSE@).
data St = NotStarted | Awaiting | PartlyDone | Failed | Done
  deriving stock (Eq, Ord, Show, Enum, Bounded)

stText :: St -> Text
stText = \ case
  NotStarted -> "not started"
  Awaiting   -> "awaiting"
  PartlyDone -> "partly done"
  Failed     -> "failed"
  Done       -> "done"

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

-- | The states of a contract's nodes at a cut, read off the first call's log:
-- from the steps taken by an obligation's norm for a duty or a group; from
-- its operands for a @RAND@ or an @ROR@; and from whether its parent handed
-- on to it for a terminal, a record and an IF.
classify :: [DeonticStep] -> Node -> [Occ]
classify steps root = fst (walk True True root)
  where
    walk :: Bool -> Bool -> Node -> ([Occ], Routes)
    walk strict reached n@(Node i f) = case f of
      FDuty _ _ _ h l ->
        let insts = map settledBy (instancesOf i steps)
            st | null insts = NotStarted
               | any (== Nothing) insts = Awaiting
               | any (== Just False) insts = Failed
               | otherwise = Done
            routes = Routes (any (== Just True) insts) (any (== Just False) insts)
        in below strict n st (anomalyOf strict reached st) routes [h, l]
      FGroup _ j k _ h l ->
        let own = [ s | s <- steps, actionOf s == Just (action i) ]
            insts = map settledBy (instancesOf i steps)
            sites = nub [ m.moJoinSite | s <- own, Just nk <- [s.dsNorm], Just m <- [nk.nkMember] ]
            joinEnds = [ e | s <- steps, Just nk <- [s.dsNorm], nk.nkSite `elem` sites, nk.nkAction == Nothing, JoinEnds e <- [effectOf s.dsOutcome] ]
            barrier = j `elem` [Once, OnceWithin]
            -- a barrier whose join logged a stall (a MAY member lapsed, and
            -- there is no LEST to run) can never release: it counts as failed
            (st, routes)
              | null insts = (NotStarted, Routes False False)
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
        in below strict n st (anomalyOf strict reached st) routes [h, l]
      FAnd a b -> compound reached n a b (\ sa sb -> if Failed `elem` [sa, sb] then Failed else Done)
      FOr a b  -> compound reached n a b (\ sa sb -> if Done `elem` [sa, sb] then Done else Failed)
      FTerm t ->
        let st | not reached = NotStarted
               | otherwise = case t of
                   Fulfilled -> Done
                   BreachBy  -> Failed
                   RefuseT   -> Failed
        in ([Occ n st Nothing], Routes False False)
      FRecord k ->
        let (os, _) = walk strict reached k
        in (Occ n (if reached then Done else NotStarted) Nothing : os, Routes False False)
      FIf b t e ->
        let (ots, _) = walk strict (reached && b) t
            (oes, _) = walk strict (reached && not b) e
        in (Occ n (if reached then Done else NotStarted) Nothing : ots <> oes, Routes False False)
      where
        anomalyOf strictly r st
          | not strictly = Nothing
          | r && st == NotStarted = Just "reached by its parent's route, and no step of its own was logged"
          | not r && st /= NotStarted = Just "not reached by its parent's route, and steps of its own were logged"
          | otherwise = Nothing

    -- an obligation and what it hands on to: HENCE only when the obligation
    -- went to its HENCE, LEST only when it went to its LEST or breached
    below strict n st anomaly routes [h, l] =
      let hs = maybe ([], Routes False False) (walk strict (routes.viaHence)) h
          ls = maybe ([], Routes False False) (walk strict (routes.viaLest)) l
      in (Occ n st anomaly : fst hs <> fst ls, routes)
    below _ n st anomaly routes _ = ([Occ n st anomaly], routes)

    compound reached n a b combine =
      -- a compound may run one operand only (an @ROR@ whose left side is
      -- fulfilled never runs the right; a refusal or a fulfilment beside an
      -- operand decides before it is armed), so nothing below it is checked
      -- against its parent's route
      let (oa, _) = walk False reached a
          (ob, _) = walk False reached b
          sa = stateOfRoot oa
          sb = stateOfRoot ob
          settled s = s `elem` [Done, Failed]
          st | sa == NotStarted && sb == NotStarted = NotStarted
             | settled sa && settled sb = combine sa sb
             | settled sa || settled sb = PartlyDone
             | otherwise = Awaiting
      in (Occ n st Nothing : oa <> ob, Routes False False)
    stateOfRoot = \ case
      (o : _) -> o.occState
      []      -> NotStarted

-- ---------------------------------------------------------------------------
-- The table, and what cannot occur

-- | A cell of the table that cannot be reached, and why.
impossible :: Row -> St -> Maybe Text
impossible row st = case (row, st) of
  (RDuty _, PartlyDone) -> Just "a single obligation has no parts"
  (RFulfilled, s) | s `elem` [Awaiting, PartlyDone, Failed] -> Just "FULFILLED is instant: it is reached, or not"
  (RBreach, s) | s `elem` [Awaiting, PartlyDone, Done] -> Just "a declared breach is instant, and a breach is a failure"
  (RRefuse, s) | s `elem` [Awaiting, PartlyDone, Done] -> Just "a refusal is instant, and counted as a failure of the run"
  (RRecord, s) | s `elem` [Awaiting, PartlyDone, Failed] -> Just "a RECORD step takes no event: it is reached and done in the same instant"
  (RIf, s) | s `elem` [Awaiting, PartlyDone, Failed] -> Just "an IF is decided when it is reached, by a condition no trace changes"
  _ -> Nothing

-- ---------------------------------------------------------------------------
-- Results

-- | What one run of a batch is reduced to.
data Tally = Tally
  { cells     :: Map.Map (Row, St) Int
  , nested    :: Map.Map (Class, Class) Int
  , outcomes  :: Map.Map String Int
  , anomalies :: Map.Map (Row, Text) Int
  , runs      :: Int
  , c2        :: C2
  , examples  :: Map.Map (Text, Int) Text  -- ^ one anomaly of each contract and node, in full
  }

-- | The count of C2's cuts, by what they came to.
data C2 = C2
  { cuts'       :: Int                -- ^ cuts compared
  , same        :: Int
  , groupWait   :: [Other]            -- ^ differ, a barrier waiting at an end of a call (#1266)
  , groupWaitOK :: Int                -- ^ a barrier waiting at an end of a call, and the answers agree
  , lostSide    :: [Other]            -- ^ differ, only by an open ROR's printed lost side
  , refuseInOr  :: [Other]            -- ^ differ, a refusal where one run answers: a REFUSE beside an open side of an ROR (a finding)
  , other       :: [Other]            -- ^ differ, for any other reason: findings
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
  C2 a b c d e f g h i <> C2 a' b' c' d' e' f' g' h' i' = C2 (a + a') (b + b') (c <> c') (d + d') (e <> e') (f <> f') (g <> g') (h + h') (i + i')

instance Monoid C2 where
  mempty = C2 0 0 [] 0 [] [] [] 0 0

instance Semigroup Tally where
  Tally a b c d e f g <> Tally a' b' c' d' e' f' g' =
    Tally (Map.unionWith (+) a a') (Map.unionWith (+) b b') (Map.unionWith (+) c c') (Map.unionWith (+) d d') (e + e') (f <> f') (Map.union g g')

instance Monoid Tally where
  mempty = Tally Map.empty Map.empty Map.empty Map.empty 0 mempty Map.empty

-- | A tally with nothing left unevaluated in it.
forceTally :: Tally -> Tally
forceTally t = Map.size t.cells `seq` Map.size t.nested `seq` Map.size t.outcomes `seq` Map.size t.anomalies
  `seq` Map.size t.examples `seq` foldr seq () (t.c2.groupWait <> t.c2.lostSide <> t.c2.refuseInOr <> t.c2.other) `seq` t

fixedNow :: UTCTime
fixedNow = UTCTime (fromGregorian 2026 1 1) (secondsToDiffTime 0)

-- | The whole answer of a run, printed and serialised, as C2 compares it
-- (BreachClocksSpec's @report@).
report :: EvalDirectiveResult -> Text
report res = case res.result of
  Reduction (Reduced nf@(MkNF v@(ValBreached _))) -> prettyLayout nf <> "\n" <> LText.toStrict (LText.decodeUtf8 (Aeson.encode v))
  Reduction (Reduced nf) -> prettyLayout nf
  Reduction (ReducedErrored e) -> "error: " <> Text.unlines (prettyEvalException e)
  other' -> tshow other'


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
          classified = Map.fromList [ ((s, j), (classify steps c.root, steps)) | (Cov s j, (_, steps)) <- mine ]
          waitingAt = Map.map (any waiting . fst) classified
          waiting o = case o.occNode.form of
            FGroup _ j _ _ _ _ | j `elem` [Once, OnceWithin] -> o.occState `elem` [Awaiting, PartlyDone]
            _ -> False
          wholes = Map.fromList [ (s, report res) | (Cov s j, (res, _)) <- mine, j == length (evsOf s) ]
          covTally = flip foldMap (Map.toList classified) \ ((sc, j), (occs, steps)) -> mempty
            { cells = Map.fromListWith (+) [ ((rowOf o.occNode.form, o.occState), 1) | o <- occs ]
            , nested = Map.fromListWith (+)
                [ ((classOf (rowOf p.form), classOf (rowOf o.occNode.form)), 1)
                | o <- occs, o.occState /= NotStarted, Just p <- [parentOf c.root o.occNode] ]
            , outcomes = Map.fromListWith (+) [ (shownName s.dsOutcome, 1) | s <- steps ]
            , anomalies = Map.fromListWith (+) [ ((rowOf o.occNode.form, a), 1) | o <- occs, Just a <- [o.occAnomaly] ]
            , runs = 1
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
            Just one ->
              let cutText = report res
                  boundaries = nub (take (length ends - 1) ends)
                  waits = or [ Map.findWithDefault False (s, b) waitingAt | b <- boundaries ]
                  evs = evsOf s
                  detail = Other c.label (render c.root) (map evText evs) (map (map evText) (partsOf evs ends)) one cutText
                  refused t = "Reduction (ReducedRefused" `Text.isPrefixOf` t
                  -- the log of a cut holds the first call's steps first, or it does not
                  logs = case ends of
                    (j : _ : _) | Just (_, first) <- Map.lookup (s, j) classified ->
                      if first `isPrefixOf` steps then mempty {logPrefix = 1} else mempty {logOther = 1}
                    _ -> mempty
              in logs <> if cutText == one
                   then mempty {cuts' = 1, same = 1, groupWaitOK = if waits then 1 else 0}
                   else if waits then mempty {cuts' = 1, groupWait = [detail]}
                   else if " ROR " `Text.isInfixOf` one && cutText `Text.isInfixOf` one then mempty {cuts' = 1, lostSide = [detail]}
                   else if refused cutText && not (refused one) then mempty {cuts' = 1, refuseInOr = [detail]}
                   else mempty {cuts' = 1, other = [detail]}
      in covTally <> mempty {c2 = c2Tally}
    listToMaybe' = \ case
      (x : _) -> Just x
      []      -> Nothing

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
corpus scope = singles <> pairs
  where
    singles = [ mkCase n t | (n, t) <- baseKinds <> wrappedKinds <> nestKinds ]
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

pad :: Int -> Text -> Text
pad n t = t <> Text.replicate (n - Text.length t) " "

padL :: Int -> Text -> Text
padL n t = Text.replicate (n - Text.length t) " " <> t

tableText :: Result -> [Text]
tableText r =
  [ pad 34 "construct" <> Text.concat [ padL 13 (stText s) | s <- [minBound .. maxBound] ] ]
    <> [ pad 34 (rowName row) <> Text.concat [ padL 13 (cell row s) | s <- [minBound .. maxBound] ] | row <- allRows ]
    <> ["", "  - cannot occur:"]
    <> [ "    " <> rowName row <> " / " <> stText s <> ": " <> why | row <- allRows, s <- [minBound .. maxBound], Just why <- [impossible row s] ]
  where
    cell row s = case impossible row s of
      Just _  -> "-"
      Nothing -> tshow (Map.findWithDefault 0 (row, s) r.tally.cells)

nestedText :: Result -> [Text]
nestedText r =
  [ pad 12 "parent \\ child" <> Text.concat [ padL 6 (Text.take 5 (Text.drop 1 (tshow c))) | c <- [minBound .. maxBound :: Class] ] ]
    <> [ pad 12 (Text.drop 1 (tshow p)) <> Text.concat [ padL 6 (tshow (Map.findWithDefault 0 (p, c) r.tally.nested)) | c <- [minBound .. maxBound :: Class] ] | p <- parentClasses ]

-- ---------------------------------------------------------------------------
-- The specification

spec :: Spec
spec = describe "the generators' coverage (phase A)" do
  describe "the guard on the syntax" do
    for_ guarded \ (Guarded name ws cover) ->
      it ("has a witness for every constructor of " <> Text.unpack name <> ", and no other") do
        sort (map shownName ws) `shouldBe` sort (conNames (proxyOf ws))
        -- and every answer is one of the three
        forM_ ws \ w -> case cover w of
          Writes _ names -> names `shouldNotBe` []
          Skips why -> Text.null why `shouldBe` False
          NotContract why -> Text.null why `shouldBe` False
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
                  Text.putStrLn ("-- script " <> tshow s <> " first " <> tshow j <> " events: " <> report res)
                  forM_ steps \ st -> Text.putStrLn ("   " <> tshow (st.dsNorm >>= (.nkAction), st.dsNorm >>= (.nkBearer), st.dsOutcome, st.dsScrutiny))
                  Text.putStrLn ("   classified: " <> tshow [ (o.occNode.nid, o.occState) | o <- classify steps c.root ])
                _ -> pure ()
    -- how large a module can be: L4_GEN_SIZES=1 times modules of N directives
    sizes <- runIO (lookupEnv "L4_GEN_SIZES")
    for_ sizes \ _ ->
      it "times modules of a few directives and of many" moduleSizes
    it "has a witness for every outcome of the step log" do
      sort (map shownName outcomeWitnesses) `shouldBe` sort (conNames (Proxy :: Proxy StepOutcome))
    it "writes every constructor the guard says it writes" do
      names <- corpusNames
      let claimed = [ (t, n) | Guarded t ws cover <- guarded, w <- ws, Writes _ ns <- [cover w], n <- ns ]
      [ c | c@(_, n) <- claimed, n `Set.notMember` names ] `shouldBe` []
  beforeAll (scopeFromEnv >>= runAll) do
    it "prints the table" \ r -> do
      Text.putStrLn ""
      Text.putStrLn ("generators' coverage: " <> tshow r.cases <> " contracts in " <> tshow r.modules <> " modules, " <> tshow r.tally.runs <> " first calls at a cut, scope " <> tshow r.scope)
      Text.putStrLn ("kinds: " <> tshow (length baseKinds) <> " base (" <> tshow (length pairKindNames) <> " of them parts of a pair at full, " <> tshow (length coreKindNames) <> " at ci), "
        <> tshow (length wrappedKinds) <> " beside a HENCE, " <> tshow (length nestKinds) <> " nesting a class in a class; " <> tshow (length (corpus Full) - length (corpus Ci)) <> " more contracts at full than at ci")
      for_ (tableText r) Text.putStrLn
      Text.putStrLn ""
      for_ (nestedText r) Text.putStrLn
      Text.putStrLn ""
      Text.putStrLn ("steps by outcome: " <> tshow (Map.toList r.tally.outcomes))
      Text.putStrLn ("anomalies (the log and the parent's route disagree): " <> tshow (Map.toList r.tally.anomalies))
      for_ (take 60 (Map.elems r.tally.examples)) \ e -> Text.putStrLn ("  " <> e)
      Text.putStrLn ("C2: " <> tshow (c2Summary r.tally.c2))
      -- the findings, whole; every one with L4_GEN_FINDINGS=all, else three of each
      every <- (== Just "all") <$> lookupEnv "L4_GEN_FINDINGS"
      let some = if every then id else take 3
      for_ [ ("a barrier waiting at an end of a call (#1266)", r.tally.c2.groupWait), ("an open ROR prints a lost side", r.tally.c2.lostSide)
           , ("a refusal beside an open side of an ROR (FINDING)", r.tally.c2.refuseInOr), ("any other (FINDING)", r.tally.c2.other) ] \ (what, os) -> do
        Text.putStrLn ("C2 differs by " <> what <> ": " <> tshow (length os) <> (if null os then "" else ", the first " <> tshow (length (some os))))
        for_ (some os) \ o -> for_ (otherText o) Text.putStrLn
      let directives = r.tally.runs + r.tally.c2.cuts'
      Text.putStrLn ("rate: " <> tshow directives <> " directives (the first calls, and C2's whole runs and cuts) in " <> tshow r.cpu <> " CPU s, of which "
        <> tshow r.checking <> " type-checking: " <> tshow (fromIntegral directives / r.cpu :: Double) <> " directives per CPU second; " <> tshow r.wall <> " s wall")
    it "reaches every cell of construct × state, except those that cannot occur" \ r ->
      [ (rowName row, stText s) | row <- allRows, s <- [minBound .. maxBound], not (isJust (impossible row s)), Map.findWithDefault 0 (row, s) r.tally.cells == 0 ] `shouldBe` []
    it "does not list as impossible a cell it reaches" \ r ->
      [ (rowName row, stText s) | row <- allRows, s <- [minBound .. maxBound], isJust (impossible row s), Map.findWithDefault 0 (row, s) r.tally.cells > 0 ] `shouldBe` []
    -- no pair is listed as impossible: a parent that can have a child holds
    -- a child of every class
    it "reaches every construct nested in every other" \ r ->
      [ (p, c) | p <- parentClasses, c <- [minBound .. maxBound], Map.findWithDefault 0 (p, c) r.tally.nested == 0 ] `shouldBe` []
    it "reaches every outcome of the step log" \ r ->
      [ o | o <- conNames (Proxy :: Proxy StepOutcome), Map.findWithDefault 0 o r.tally.outcomes == 0 ] `shouldBe` []
    it "finds the log and the parent's route in agreement about what was reached" \ r ->
      Map.toList r.tally.anomalies `shouldBe` []
    it "pins C2's two known exceptions, and the finding beside them, each apart, and no other cut differs" \ r -> do
      let c = r.tally.c2
      c.cuts' `shouldSatisfy` (> 0)
      (length c.groupWait, length (filter silent c.groupWait), length c.lostSide, length c.refuseInOr, length c.other) `shouldBe` c2Pins r.scope
  where
    proxyOf :: [a] -> Proxy a
    proxyOf _ = Proxy

-- | A cut whose calls answer without an error: the run went on, and what it
-- lost it lost without saying so. (A cut that stops with the error of
-- legalese/l4-ide#1266 is loud.)
silent :: Other -> Bool
silent o = not ("error: " `Text.isPrefixOf` o.otherCalls)

-- | C2's cuts that differ, by cause, in the order (a barrier waiting at an end
-- of a call, how many of those answer without an error, an open ROR that
-- prints a lost side, a refusal beside an open side of an ROR, any other):
--
--   * a barrier waiting at an end of a call: its join is lost
--     (legalese/l4-ide#1266), a known exception;
--   * an open ROR that prints a lost side, a known exception, as
--     BreachClocksSpec's C2 test of an ROR with a barrier in it leaves
--     standing;
--   * a refusal beside an open side of an ROR: a call that ends while the
--     other side is open answers with the refusal, and one run over all the
--     events, which settles that side first, does not. NOT a known exception:
--     a finding of this module, pinned so that it stays counted, and to be
--     taken out when it is fixed;
--   * any other: none.
--
-- PR 3b must bring the first two to zero. When it does, these pins fail,
-- which is the signal to delete them (the counts depend on the scope).
c2Pins :: Scope -> (Int, Int, Int, Int, Int)
c2Pins = \ case
  Ci   -> (324, 56, 4, 10, 0)
  Full -> (3142, 562, 79, 23, 0)

c2Summary :: C2 -> [(Text, Int)]
c2Summary c =
  [ ("cuts compared", c.cuts'), ("same", c.same), ("barrier waiting at an end of a call, and the same answer", c.groupWaitOK)
  , ("differ: barrier waiting at an end of a call (#1266)", length c.groupWait), ("  of which answer without an error", length (filter silent c.groupWait))
  , ("differ: open ROR prints a lost side", length c.lostSide)
  , ("differ: a refusal beside an open side of an ROR (a finding)", length c.refuseInOr), ("differ: any other", length c.other)
  , ("cut logs that begin with the first call's own log", c.logPrefix), ("cut logs that do not", c.logOther) ]

outcomeWitnesses :: [StepOutcome]
outcomeWitnesses =
  [ Waiting, PartyMismatch, ActionMismatch, GuardFailed, EarlyAct 0, Matched DS.ToHence, Expired DS.ToHence 0
  , Breached (DS.MkBreachSummary Nothing Nothing Nothing Nothing [] 0)
  , Joined ValRAnd (DS.MkJoinNote DS.JoinPending Nothing Nothing [] Nothing Nothing Nothing False)
  , JoinReleased, JoinExpired DS.ToHence 0, JoinFailed DS.ToHence, JoinStalled ]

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

-- | The constructor names of the checked tree of the base kinds, for the guard's
-- test.
corpusNames :: IO (Set.Set String)
corpusNames = do
  let cs = [ mkCase n t | (n, t) <- baseKinds ]
      (src, _) = moduleOf cs
  case checkWithImports (vfsFromList []) src of
    Left errs -> do
      expectationFailure ("the corpus does not type-check: " <> show (take 3 errs))
      pure Set.empty
    Right r -> pure (treeNames (TD.toExpr r.tcdModule))
