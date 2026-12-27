-- | Event-sourced ledger substrate (MILESTONE 0 of STATE-AS-LEDGER-SPEC,
-- bitemporally stamped per smucclaw/l4-ide#914 Phase 1).
--
-- This is the /substrate only/: a pure data model plus the helpers needed
-- to fold it. The surface syntax (@RECORD@/@COMMIT@/@RECALL@) lives in the
-- parser and the machine; this module stays pure.
--
-- The load-bearing decision (D2 / Rung-3): a ledger write APPENDS an event;
-- it is not a mutable store. The current projection of a cell is recovered by
-- folding the event log ('snapshot' / 'readCell'), exactly as a System of
-- Record reconstructs state from its journal.
--
-- Every entry carries a bitemporal stamp ('Provenance'): a /transaction/
-- time ('txTime', when the entry was appended — the root eval clock, immune
-- to @EVAL AS OF SYSTEM TIME@) and a /valid-from/ time ('vtFrom', when the
-- recorded fact is asserted to hold — the ambient fact-time axis, or the
-- transaction day by default). 'readCellBitemporal' reads the log through
-- both lenses; 'readCell' is its unbounded instantiation.
--
-- We deliberately reuse the evaluator's own 'WHNF' value type (from
-- "L4.Evaluate.ValueLazy") so that @RECORD \<cell\> IS \<expr\>@ can store
-- the value the evaluator actually produces, with no lossy wrapper. This
-- does not create an import cycle: 'L4.Evaluate.ValueLazy' does not depend
-- on this module (and 'Data.Time' is an external package).
--
-- The event, ledger and store types are parametrised over the value they
-- hold ('LedgerEvent'', 'Ledger'', 'LedgerStore''), with the machine's own
-- 'WHNF' instantiation under the plain names. The machine only ever uses the
-- plain names; the parameter exists so that a directive can hand its event
-- store to a printer with every value forced to normal form ('traverse'),
-- since a 'WHNF' constructor's fields are heap references and print as such.
module L4.Evaluate.Ledger
  ( Path
  , Provenance (..)
  , effectiveVt
  , LedgerEvent' (..)
  , LedgerEvent
  , Ledger'
  , Ledger
  , emptyLedger
  , snapshot
  , readCell
  , readCellAll
    -- * Bitemporal projections (#914 §2B)
  , readCellBitemporal
  , readCellAllBitemporal
    -- * Per-party store (M4)
  , LedgerStore' (..)
  , LedgerStore
  , emptyStore
  , anonymousParty
  , EventRoute (..)
  , storeAppendOwn
  , storeAppendOfficial
  , storeAppendNorm
  , storeTakeSerial
  , storeVersion
  , storeReach
  , storeDrop
  , storeDropSeen
  , skipped
  , skippedAt
  , pathsOf
  , plainView
  , plainViewStore
  , droppedMark
  , passesThrough
  , storeEntries
  , Settle (..)
  , storeOwnLedger
  ) where

import Base
import qualified Base.DList as DList
import qualified Base.Map as Map
import qualified Data.IntMap.Strict as IntMap
import qualified Data.IntSet as IntSet
import Data.IntMap.Strict (IntMap)
import Data.IntSet (IntSet)

import Data.Time (Day, UTCTime, utctDay)

import L4.Evaluate.NormLog (NormEntry)
import L4.Evaluate.ValueLazy (WHNF)
import L4.TemporalContext (TemporalContext)

-- | The address of a cell in the ledger. A list of path segments, e.g.
-- @["account", "balance"]@. Kept structural (rather than a single 'Text')
-- so that later milestones can address nested cells.
type Path = [Text]

-- | Where an event came from, and when. The party\/source fields are simple
-- 'Text' — richer provenance (resolved parties, source ranges) remains a
-- later-milestone concern — but the timestamps are now real: every append is
-- bitemporally stamped (smucclaw/l4-ide#914 §2A).
data Provenance =
  MkProvenance
    { party  :: !Text  -- ^ the acting party that caused the write
    , source :: !Text  -- ^ where the write originated (e.g. RECORD\/COMMIT\/ADVISE)
    , txTime :: !UTCTime
      -- ^ /transaction time/: when this entry was appended. Stamped from the
      -- ROOT eval clock ('getEvalTime'), which @EVAL AS OF SYSTEM TIME@
      -- never touches — that clause scopes reads, never writes (the audit
      -- invariant). NOTE the root clock is resolved once per run, so all
      -- entries within one run share one 'txTime'; transaction ORDER within
      -- a run is the log position (the 'Ledger' is append-only, newest-last).
    , vtFrom :: !(Maybe Day)
      -- ^ /valid-from/: when the recorded fact is asserted to hold. @Just d@
      -- when a fact time was explicitly in scope at the write (an enclosing
      -- @EVAL UNDER VALID TIME@) — a backdated\/dated assertion; 'Nothing'
      -- for a contemporaneous write, whose effective valid-from defaults to
      -- the 'txTime' day (see 'effectiveVt').
    , writeCtx :: !TemporalContext
      -- ^ the whole temporal context in force at the write: every axis an
      -- enclosing @EVAL UNDER \/ AS OF@ clause had pinned, 'vtFrom' among
      -- them. A stored value is a 'WHNF' whose parts were worked out at the
      -- write or are worked out later as of then
      -- ('L4.EvaluateLazy.Machine.wholeRecord'); the body of a function is not.
      -- It must be forced under the context the write was made in to mean what
      -- the writer's @#EVAL@ meant; the display pass in
      -- 'L4.EvaluateLazy.nfDirectiveWith' forces each row under this.
    , operand :: ![(Int, Int)]
      -- ^ NORM-LOG-SPEC N18: the operand path of the write, a list of
      -- (compound scope, operand index), innermost first; empty outside
      -- every compound. A @RECORD@ reached through a shared name is written
      -- once, by whichever operand reaches it first, so this names that one;
      -- for a write inside an @ROR@'s alternative, the store's 'reachedBy'
      -- names the paths it was later served to
    , serial :: !Int
      -- ^ which write of the directive this is, from 0 in the order they
      -- were made; -1 for the test writer's ('tellFate')
    }
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | The effective valid-from day of an entry: the explicitly asserted fact
-- time when present, otherwise the (UTC) day of the transaction stamp — a
-- contemporaneous write is valid from when it was written.
effectiveVt :: Provenance -> Day
effectiveVt prov = fromMaybe (utctDay prov.txTime) prov.vtFrom

-- | A single entry in the event log.
--
-- 'Assign' is the drafter's: a @RECORD@, @COMMIT@, @ATTEST@ or @ADVISE@. The
-- type is intentionally a sum so that later milestones can add @Obliged@,
-- @Breach@, etc. without disturbing callers; 'Fate' is the first (NORM-LOG-SPEC
-- N5): a fate the MACHINE decided, kept apart from what a party asserted. A
-- 'Fate' lives only in 'normLedger', which no read of a cell ever consults.
-- A 'Fate' holds no recorded value, so it is the same at every @v@.
data LedgerEvent' v =
    Assign !Path !v !Provenance
  | Fate !NormEntry
  deriving stock (Show, Generic, Functor, Foldable, Traversable)

deriving anyclass instance NFData v => NFData (LedgerEvent' v)

-- | The event log's own entries: the value as the machine stored it.
type LedgerEvent = LedgerEvent' WHNF

-- | The event log itself.
--
-- We mirror the representation used by 'L4.EvaluateLazy.evalTrace', namely a
-- 'DList' appended to with 'snoc' so that the log is /newest-last/. 'DList'
-- gives O(1) append, which matters because every ledger write happens on the
-- hot evaluation path; reconstructing a snapshot is comparatively rare.
type Ledger' v = DList (LedgerEvent' v)

type Ledger = Ledger' WHNF

-- | The empty ledger.
emptyLedger :: Ledger
emptyLedger = mempty

-- | Project the event log to the current value of every cell.
--
-- LAST write wins. Because the log is newest-last, we fold from oldest to
-- newest ('toList' on a 'DList' yields oldest-first) and 'Map.insert' each
-- 'Assign'; later inserts overwrite earlier ones, so the newest 'Assign' for
-- a 'Path' is what remains. Getting this fold order right is the whole point:
-- folding the other way would give first-write-wins.
snapshot :: Ledger -> Map Path WHNF
snapshot =
  foldl' (\acc ev -> case ev of { Assign p v _ -> Map.insert p v acc; Fate _ -> acc }) Map.empty . toList

-- | Read the current (latest) value of a single cell, or 'Nothing' if the
-- cell has never been assigned.
--
-- Defined as the unbounded instantiation of 'readCellBitemporal' — no
-- system-time cutoff, no valid-time point — so the bare-@RECALL@
-- last-write-wins semantics and the bitemporal fold can never drift apart.
readCell :: Path -> Ledger -> Maybe WHNF
readCell = readCellBitemporal Nothing Nothing

-- | STATE-AS-LEDGER approach B: read /every/ value ever assigned to a single
-- cell, oldest-first, as a list (empty if the cell has never been assigned).
--
-- This is the collect-all dual of 'readCell'. Where 'readCell' collapses the
-- append log to last-write-wins (the latest 'Assign' for the 'Path'),
-- 'readCellAll' exposes the full accumulation the append-only log already
-- retains: it filters every 'Assign' to this 'Path' and keeps them ALL. No
-- write-side change is needed — each write is already its own event — so this
-- is a pure read-time projection over the same 'Ledger'.
--
-- Order: append/evaluation order ('toList' on a 'DList' yields oldest-first).
-- This equals @AT@ order for the events a @#TRACE@ writes with @AT@, whether a
-- time is a literal or a name (they are stably sorted, a literal by
-- 'sortByStablePinned'/'eventAtKey' at build time and a name by what it is when
-- the directive runs, 'L4.EvaluateLazy.inTimeOrder'); a @WAITUNTIL@ stays
-- pinned in authored order, and so does an event whose time does not come to a
-- number.
readCellAll :: Path -> Ledger -> [WHNF]
readCellAll = readCellAllBitemporal Nothing

-----------------------------------------------------------------------------
-- Bitemporal projections (smucclaw/l4-ide#914 §2B)
-----------------------------------------------------------------------------

-- | Read one cell through a bitemporal lens.
--
-- @'readCellBitemporal' txBound vtBound path ledger@:
--
--   * @txBound@ — the @EVAL AS OF SYSTEM TIME@ cutoff: entries appended
--     after the bound ('txTime' > bound) are INVISIBLE (\"what did we know
--     at /t/?\"). 'Nothing' = no cutoff.
--   * @vtBound@ — the @EVAL UNDER VALID TIME@ point: among visible entries,
--     select the one whose valid interval covers the point (\"what held at
--     /t/?\"). 'Nothing' = plain last-write-wins over the visible entries.
--
-- Valid intervals are POSITIONAL, as in a bitemporal table: an entry's
-- interval starts at its 'effectiveVt' and is closed by the next visible
-- entry for the same cell with a later 'effectiveVt'. Concretely the winner
-- is the visible entry with the lexicographically greatest
-- ('effectiveVt', log position) among those with @'effectiveVt' <= vtBound@.
-- Two entries at the SAME valid time are a correction: the later append
-- (the later transaction) wins. Note transaction order within one run IS
-- log order — 'txTime' is a per-run constant (see 'Provenance') — so the
-- tie-break must be positional, never a 'txTime' comparison.
--
-- A @vtBound@ earlier than every visible entry's 'effectiveVt' yields
-- 'Nothing': an \"as of before the facts\" read is a principled miss.
--
-- With both bounds 'Nothing' this is exactly the historical last-write-wins
-- projection; 'readCell' is defined as that instantiation.
readCellBitemporal :: Maybe UTCTime -> Maybe Day -> Path -> Ledger -> Maybe WHNF
readCellBitemporal txBound vtBound p l =
  case vtBound of
    Nothing -> foldl' (\_ (_, v) -> Just v) Nothing visible  -- last visible write wins
    Just vt -> snd <$> foldl' (step vt) Nothing visible
  where
    -- log order (oldest-first), tx-filtered; each entry paired with its
    -- effective valid-from day
    visible =
      [ (effectiveVt prov, v)
      | Assign c v prov <- toList l
      , c == p
      , maybe True (prov.txTime <=) txBound
      ]

    -- keep the entry with the greatest effectiveVt <= vt; on EQUAL
    -- effectiveVt the later log position wins (we fold oldest->newest and
    -- replace on >=) — the same-vt correction rule.
    step vt acc (eVt, v)
      | eVt > vt  = acc
      | otherwise = case acc of
          Just (bestVt, _) | bestVt > eVt -> acc
          _                               -> Just (eVt, v)

-- | Read EVERY visible assignment to a cell, oldest-first — 'readCellAll'
-- through the transaction-time lens only. An @EVAL AS OF SYSTEM TIME@ bound
-- hides later appends exactly as in 'readCellBitemporal'. A valid-time bound
-- is deliberately NOT applied: @RECALL ALL@ is a whole-history projection,
-- and filtering history by a valid-time /point/ is a category error
-- (smucclaw/l4-ide#914 §2B). 'Nothing' = no cutoff = the historical
-- 'readCellAll'.
readCellAllBitemporal :: Maybe UTCTime -> Path -> Ledger -> [WHNF]
readCellAllBitemporal txBound p l =
  [ v
  | Assign c v prov <- toList l
  , c == p
  , maybe True (prov.txTime <=) txBound
  ]

-----------------------------------------------------------------------------
-- M4: per-party store + a shared official record (R1)
-----------------------------------------------------------------------------

-- | The whole event-sourced state for one directive (STATE-AS-LEDGER M4, R1).
--
-- R1 ratified the per-party model: each acting party accumulates its /own/
-- private append-only ledger (keyed by the party's rendered text), and a single
-- distinguished /official/ ledger holds the shared record that @COMMIT@/@ATTEST@
-- promote values into. This is what keeps the deontic-race-becomes-data-race
-- surface small and named: two parties' @RECORD@s touch different own ledgers
-- and cannot race; the only shared write is the official @COMMIT@.
--
-- A @RECORD@ fired with no enclosing party (a top-level @#EVAL RECORD@) routes
-- to the own ledger keyed by 'anonymousParty' (the empty string).
data LedgerStore' v =
  MkLedgerStore
    { ownLedgers     :: !(Map Text (Ledger' v))
      -- ^ per-party private ledgers, keyed by the rendered acting party
    , officialLedger :: !(Ledger' v)
      -- ^ the single shared record (COMMIT/ATTEST target)
    , normLedger     :: !(Ledger' v)
      -- ^ the machine's own record of each norm's fates (NORM-LOG-SPEC N5):
      -- neither a party's nor the official record. 'Fate' entries only, and
      -- empty unless the norm log writer is on. @RECALL@ reads the two
      -- ledgers above and never this one.
    , nextSerial     :: !Int
      -- ^ the serial the next write takes
    , reachedBy      :: !(IntMap (Map [(Int, Int)] Int))
      -- ^ NORM-LOG-SPEC N18: for a write made inside an @ROR@'s alternative and
      -- later served to another evaluation through a shared name, the operand
      -- paths that evaluation was on, by the write's serial, each with the
      -- log position at which it first did: the number of writes made by
      -- then. A shared name writes once, so these are the only record that
      -- others reached it
    , dropped        :: !(Map (Int, Int) Settle)
      -- ^ N18: the @ROR@ alternatives, as (scope, operand index), that a
      -- settled choice dropped, and when. An @ROR@ run one side after the
      -- other records none
    , hidden         :: !(IntMap (Maybe Text, Path))
      -- ^ N18: the writes a plain @RECALL@ skips now ('skipped'), by serial,
      -- each with its cell: a party's ledger, or ('Nothing') the official
      -- record, and the path. Kept so that a use of a shared name finds the
      -- records it brings back without a pass over the ledgers
    }
  deriving stock (Show, Generic, Functor, Foldable, Traversable)

deriving anyclass instance NFData v => NFData (LedgerStore' v)

-- | The store as the machine keeps it: every value a 'WHNF'.
type LedgerStore = LedgerStore' WHNF

-- | The empty store: no party has recorded anything, and the official record
-- is empty.
emptyStore :: LedgerStore
emptyStore = MkLedgerStore Map.empty emptyLedger emptyLedger 0 IntMap.empty Map.empty IntMap.empty

-- | When a choice dropped an alternative (N18).
data Settle = MkSettle
  { stPosition :: !Int
    -- ^ the log position: the number of write serials taken by then
  , stStamp    :: !(Maybe Rational)
    -- ^ when it settled: the deadline that lapsed, if one settled it, or the
    -- stamp of the act, if that is a number already; 'Nothing' at the end of a
    -- stream, before the first event, and for an act on a dated trace
  , stSeen     :: !(Maybe Rational)
    -- ^ the instant of the event that showed the settle: the act's own stamp, or, where a
    -- deadline that lapsed settled it, the stamp of the event that passed it. What a read of
    -- the norm log as at an instant counts from (#1450, remedy 4); 'Nothing' where there was
    -- no event to show it, or its stamp is not a number yet
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | Take the next write serial.
storeTakeSerial :: LedgerStore' v -> (LedgerStore' v, Int)
storeTakeSerial store = (store {nextSerial = store.nextSerial + 1}, store.nextSerial)

-- | A number that changes whenever what a @RECALL@ can see changes (NORM-LOG-SPEC
-- N12, option D: a ledger read's cache entry is keyed on the ledger's version).
-- It is the sum of three counts that only ever grow: the writes made, the
-- @ROR@ alternatives a settle dropped, and the (write, operand path) pairs
-- that a shared name served (a plain @RECALL@ sees those change, 'storeReach'
-- and 'storeDrop'). A change to any of the three raises the sum, so equal
-- numbers mean an unchanged ledger as every read sees it.
storeVersion :: LedgerStore' v -> Int
storeVersion store =
  store.nextSerial + Map.size store.dropped + sum (map Map.size (IntMap.elems store.reachedBy))

-- | Note that an evaluation on this operand path was served these writes
-- through a shared name (N18). The first time a path reaches a write is the
-- one kept.
storeReach :: [(Int, Int)] -> IntSet -> LedgerStore' v -> LedgerStore' v
storeReach path writes store =
  store {reachedBy = IntSet.foldl' add store.reachedBy writes, hidden = stillHidden}
  where
    -- a reach from a path no settle has dropped brings a record back
    stillHidden
      | IntMap.null store.hidden || any (`Map.member` store.dropped) path = store.hidden
      | otherwise = IntMap.withoutKeys store.hidden writes
    add m n = IntMap.insertWith (\ _ old -> Map.insertWith (\ _ kept -> kept) path store.nextSerial old) n (Map.singleton path store.nextSerial) m

-- | Note the @ROR@ alternatives a settled choice dropped (N18), and when.
storeDrop :: Maybe Rational -> [(Int, Int)] -> LedgerStore' v -> LedgerStore' v
storeDrop stamp = storeDropSeen stamp Nothing

-- | 'storeDrop', with the instant of the event that showed the settle ('stSeen').
storeDropSeen :: Maybe Rational -> Maybe Rational -> [(Int, Int)] -> LedgerStore' v -> LedgerStore' v
storeDropSeen stamp seen alternatives store =
  settled {hidden = IntMap.union settled.hidden newlyHidden}
  where
    here = MkSettle {stPosition = store.nextSerial, stStamp = stamp, stSeen = seen}
    settled = store {dropped = foldr (\ a -> Map.insertWith (\ _ kept -> kept) a here) store.dropped alternatives}
    -- only a write that goes through one of these alternatives can be skipped
    -- now and not before
    newlyHidden = IntMap.fromList
      [ (prov.serial, (party, path))
      | (party, path, prov) <- storeEntries store
      , any (passesThrough alternatives) (pathsOf store prov)
      , skipped settled prov ]

-- | Does an operand path go through one of these (scope, operand) pairs? A
-- compound opened inside another has the higher scope number, so a path's
-- numbers fall from the innermost out, and the walk stops at the pair's own.
passesThrough :: [(Int, Int)] -> [(Int, Int)] -> Bool
passesThrough pairs path = any through pairs
  where
    through (scope, side) = case dropWhile ((> scope) . fst) path of
      (s, i) : _ -> s == scope && i == side
      []         -> False

-- | Does a plain @RECALL@ skip this entry, given every settle so far (N18
-- follow-up, TIMESHARE)? Only when every operand that reached the write lost:
-- the path it was made on and each path it was served to passes through a
-- dropped alternative. A write made outside every @ROR@ passes through none.
-- So a path from outside every @ROR@ keeps an entry which every alternative
-- lost (ruled, CURTAINCALL, NORM-LOG-SPEC §6.1).
skipped :: LedgerStore' v -> Provenance -> Bool
skipped store prov = skippedAt store prov.serial prov.operand

-- | 'skipped', for a write known by its serial and the path it was made on.
skippedAt :: LedgerStore' v -> Int -> [(Int, Int)] -> Bool
skippedAt store serial operand =
  not (Map.null store.dropped)
    && all lost (operand : reachPaths store serial)
  where
    lost = any (`Map.member` store.dropped)

reachPaths :: LedgerStore' v -> Int -> [[(Int, Int)]]
reachPaths store serial = Map.keys (IntMap.findWithDefault Map.empty serial store.reachedBy)

-- | The operand paths that hold a write: the one it was made on, and each it
-- was served to through a shared name.
pathsOf :: LedgerStore' v -> Provenance -> [[(Int, Int)]]
pathsOf store prov = prov.operand : reachPaths store prov.serial

-- | A ledger as a plain @RECALL@ sees it (N18): without the entries
-- 'skipped'. A run that has dropped nothing gets its ledger back untouched.
-- @RECALL ALL@ does not use this: it shows every entry.
plainView :: LedgerStore' v -> Ledger' v -> Ledger' v
plainView store led
  | Map.null store.dropped = led
  | otherwise = DList.fromList (filter visible (DList.toList led))
  where
    visible = \ case
      Assign _ _ prov -> not (skipped store prov)
      Fate _          -> True

-- | The whole store as a plain @RECALL@ sees it ('plainView').
plainViewStore :: LedgerStore' v -> LedgerStore' v
plainViewStore store =
  store
    { ownLedgers     = Map.map (plainView store) store.ownLedgers
    , officialLedger = plainView store store.officialLedger
    }

-- | What a listing of the ledgers puts after an entry that a plain @RECALL@
-- skips (N18).
droppedMark :: Text
droppedMark = "   (its ROR side was dropped, so RECALL skips it)"

-- | Every write in the store, with the ledger it is in: a party's own, or
-- ('Nothing') the official record.
storeEntries :: LedgerStore' v -> [(Maybe Text, Path, Provenance)]
storeEntries store =
  [ (Just party, path, prov)
  | (party, led) <- Map.toList store.ownLedgers, Assign path _ prov <- DList.toList led ]
  <> [ (Nothing, path, prov) | Assign path _ prov <- DList.toList store.officialLedger ]

-- | The key used for an own write that has no enclosing acting party (a
-- top-level @#EVAL RECORD@). Kept as the empty string so it is visually
-- distinct from any real party name and renders as the anonymous block.
anonymousParty :: Text
anonymousParty = ""

-- | M4: how a ledger write is routed. 'RouteOwn' appends to the acting party's
-- own ledger (a bare @RECORD@); 'RouteOfficial' appends to the shared official
-- record (a @COMMIT@/@ATTEST@); 'RouteNotify' (an @ADVISE@, first called NOTIFY v1) appends to a NAMED
-- /recipient/ party's own ledger — the acting party performs the write but it
-- lands in @ownLedgers[recipientKey]@, the exact map @RECALL <party>'s@ reads.
-- The 'Text' is the recipient key, computed via the SAME @keyParty@ that a
-- cross-party @RECALL@ uses, so write-key ≡ read-key by construction.
data EventRoute = RouteOwn | RouteOfficial | RouteNotify !Text
  deriving stock (Eq, Show, Generic)
  deriving anyclass NFData

-- | Append an 'Assign' (or any 'LedgerEvent') to a party's own ledger, keyed by
-- the (already rendered) acting party. Creates the party's ledger on first use.
storeAppendOwn :: Text -> LedgerEvent -> LedgerStore -> LedgerStore
storeAppendOwn party ev store =
  store { ownLedgers = Map.insertWith (\new old -> old <> new) party (DList.singleton ev) store.ownLedgers }

-- | Append an event to the shared official ledger.
storeAppendOfficial :: LedgerEvent -> LedgerStore -> LedgerStore
storeAppendOfficial ev store =
  store { officialLedger = store.officialLedger `DList.snoc` ev }

-- | Append a norm entry to the norm ledger.
storeAppendNorm :: NormEntry -> LedgerStore -> LedgerStore
storeAppendNorm e store =
  store { normLedger = store.normLedger `DList.snoc` Fate e }

-- | Read one party's own ledger (empty if that party has recorded nothing).
storeOwnLedger :: Text -> LedgerStore -> Ledger
storeOwnLedger party store = Map.findWithDefault emptyLedger party store.ownLedgers
