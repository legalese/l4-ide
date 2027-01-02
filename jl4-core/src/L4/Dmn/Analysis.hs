-- | DMN export Phase 4: the population filter
-- (@specs\/todo\/DMN-EXPORT-PROGRAM-MODEL-SPEC.md@ §2.5.6, §2.5.7) — which
-- decisions are test fixtures (and their fixture-side helper closure), which are
-- uncalled regulative bodies, and which are inert prose carriers.
--
-- This is the part of the Phase 4 analysis that needs DMN's own vocabulary:
-- 'DropReason' is defined in "L4.Dmn.IR" and carried on the 'Drg'. The rest of
-- it — the call graph, tiering, the @DMN-SAFE@ safety analysis and call-site
-- strictness — has no DMN in it, is read by @l4 prove@ as well, and lives in
-- "L4.Safety". It is re-exported from here under the names "L4.Dmn.Lower" has
-- always imported, so that module reads as it did.
module L4.Dmn.Analysis
  ( -- * The call graph (re-exported from "L4.Safety")
    CallGraph (..)
  , CallSite (..)
  , Strictness (..)
  , buildCallGraph
    -- * Tiering (§2.1, re-exported from "L4.Safety")
  , Tier (..)
  , tierOf
    -- * DMN-SAFE (§2.4.1, re-exported from "L4.Safety")
  , SafetyInput (..)
  , SafetyIssue (..)
  , PatternExprs (..)
  , analyzeSafetyWith
    -- * The population filter (§2.5.6, §2.5.7)
  , PopulationInput (..)
  , PopulationVerdict (..)
  , DropReason (..)
  , classifyPopulation
    -- * Where a body can stop
  , StopFacts
  , noStopFacts
  , stopFactsOf
  , stopSites
    -- * Shared helpers (re-exported from "L4.Safety")
  , decideParams
  , nonexhaustiveDecides
  , refuseMessageText
  ) where

import Base
import qualified Data.Map.Strict as Map
import Data.Ratio (denominator)
import qualified Data.Set as Set
import Optics (gplate, toListOf)

import L4.Annotation (emptyAnno)
import L4.Dmn.IR (DropReason (..))
import L4.Safety
  ( CallGraph (..), CallSite (..), SafetyInput (..), SafetyIssue (..)
  , Strictness (..), Tier (..)
  , PatternExprs (..), analyzeSafetyWith, buildCallGraph, decideBodyA, decideNameA, decideParams
  , decideResolvedA, nonexhaustiveDecides, patternExprs, refuseMessageText, tierOf, universeExpr
  )
import L4.Syntax
import qualified L4.TypeCheck as TC

------------------------------------------------------------------------
-- The population filter (§2.5.6, §2.5.7)
------------------------------------------------------------------------

data PopulationInput = MkPopulationInput
  { piIncludeTests     :: !Bool
    -- ^ @--include-tests@: emit fixtures anyway, with no note.
  , piExternalRefNames :: !(Maybe (Set Text))
    -- ^ conjunct (d)'s importer view: the L4 names referenced by modules that
    -- import this one. 'Nothing' = the view is UNAVAILABLE, and the filter
    -- fails safe: nothing is dropped on an unverified conjunct — a
    -- report-only @D-FIXTURE@ advisory says what WOULD have been dropped.
    -- Dropping a decision on an unverified conjunct is how this rule deletes
    -- a statute (§2.5.7's @`relevant date`@, called from @ground-2ZA\/2ZB\/5F@
    -- while module-locally satisfying (a)+(b)+(c) exactly).
  , piForcedRef        :: !(Resolved -> Bool)
    -- ^ rule 4's notion of a reference that COUNTS: one that would become a
    -- decision edge or an @inputData@ — module-local, not a constructor, not
    -- a selector. Supplied by the caller because those sets live in
    -- "L4.Dmn.Lower".
  , piRuleDateRebind   :: !(Expr Resolved -> Bool)
    -- ^ R12 (§15.12): does this RAW body evaluate a sub-graph under its OWN
    -- rule date (@EVAL UNDER RULES EFFECTIVE AT@)? A DMN DRG has one global
    -- rule-date input and no scoped rebinding, so no faithful @\<decision\>@
    -- exists for such a decide and it is dropped here, before any element is
    -- minted. Supplied by the caller because the builtin's 'Unique' matching
    -- lives in "L4.Dmn.Lower", same as 'piForcedRef'. The gate is STRUCTURAL,
    -- deliberately independent of 'piIncludeTests': test-ness is a policy
    -- question, rebinding is a representability fact.
  }

-- 'DropReason' is defined in "L4.Dmn.IR", which carries it on the 'Drg'
-- ('drgOmitted'), and re-exported from here beside the filter that computes it.

data PopulationVerdict = MkPopulationVerdict
  { pvDropped           :: !(Map Unique DropReason)
  , pvFixtureUnverified :: !(Set Unique)
    -- ^ satisfied @FIXTURE(a)–(c)@ but (d) could not be checked (no importer
    -- view): KEPT, with a report-only advisory.
  , pvInert             :: !(Set Unique)
    -- ^ kept, uncalled, and the body forces no reference and no input.
  }

-- | The four buckets of §2.5.6, keyed off the one call graph. Rule 2's
-- closure is computed fixture-side and BEFORE rule 3 (re-seeding it live-side
-- after rule 3 measures 74.6%, which is not what is ruled — the ruled figure
-- is 46%).
--
-- __Honesty requirement (§2.5.8)__: rule 2's precision is 100% on the four
-- measured corpora, where every fixture happens to be reachable only from
-- directive arguments and every entry point happens to be tested — nothing in
-- L4 enforces either. It makes emission depend on @#ASSERT@ placement, so
-- adding a test can change the exported model. What overturns it: a
-- parameterised fixture builder also called from a decision body, or a
-- genuine statutory entry point with no directive reference and no callers
-- that is not inert prose. Either forces @--include-tests@ to default ON and
-- demotes the filter to a lint. (@\@export@ is the principled replacement and
-- cannot be the v1 criterion: three of the four corpora contain zero
-- @\@export@ decorations, so it would emit an empty model for them.)
classifyPopulation
  :: PopulationInput
  -> CallGraph
  -> [Decide Resolved]
  -> PopulationVerdict
classifyPopulation inp cg decides =
  MkPopulationVerdict
    { pvDropped = dropped
    , pvFixtureUnverified =
        if inp.piIncludeTests then Set.empty else unverified
    , pvInert = inertSet (Map.keysSet dropped)
    }
 where
  -- R12 (§15.12): computed FIRST and unconditionally — the rebind gate is a
  -- structural fact about the body, not a test-ness policy, so it applies on
  -- @--include-tests@ too. Rebind members are excluded from every fixture
  -- bucket below (seeds, helpers, AND the unverified keep), so a decide never
  -- carries two drop reasons and never gets a report-only D-FIXTURE besides
  -- its rebind drop. The fixture criterion is NOT re-seeded over the reduced
  -- graph: a helper whose only callers are rebind-dropped keeps those callers
  -- for classification purposes and stays emitted.
  rebindSet :: Set Unique
  rebindSet = Set.fromList
    [ u
    | (u, d) <- Map.toList byUnique
    , inp.piRuleDateRebind (decideBodyA d)
    ]

  dropped :: Map Unique DropReason
  dropped
    | inp.piIncludeTests =
        Map.fromList
          ( [(u, DroppedRuleDateRebind) | u <- Set.toList rebindSet]
              <> [(u, DroppedRegulative) | u <- regulativeDrops rebindSet]
          )
    | otherwise =
        Map.fromList
          ( [(u, DroppedRuleDateRebind) | u <- Set.toList rebindSet]
              <> [(u, DroppedFixture) | u <- Set.toList fixtureSeeds]
              <> [ (u, DroppedFixtureHelper)
                 | u <- Set.toList fixtureDropSet
                 , not (Set.member u fixtureSeeds)
                 ]
              <> [ (u, DroppedRegulative)
                 | u <- regulativeDrops (Set.union fixtureDropSet rebindSet)
                 ]
          )

  byUnique = Map.fromList [(getUnique (decideResolvedA d), d) | d <- decides]

  bodyCallers :: Unique -> [Unique]
  bodyCallers u =
    nubOrd [c | s <- Map.findWithDefault [] u cg.cgCalls, Just c <- [s.csCaller]]

  -- references from non-Decide top-level declarations
  hasOtherRefs u =
    any (\s -> isNothing s.csCaller) (Map.findWithDefault [] u cg.cgCalls)

  directiveSites u = Map.findWithDefault [] u cg.cgDirective

  -- FIXTURE(a)–(c), module-local: no body or non-Decide reference; at least
  -- one directive reference ((b) is what keeps the unreferenced inert-prose
  -- carriers alive); never the tested subject of a directive.
  fixtureABC u =
    null (bodyCallers u)
      && not (hasOtherRefs u)
      && not (null (directiveSites u))
      && not (Set.member u cg.cgDirectiveHeads)

  -- conjunct (d): no caller in any module that imports this one.
  externallyClear :: Unique -> Maybe Bool
  externallyClear u = case inp.piExternalRefNames of
    Nothing    -> Nothing            -- view unavailable: fail safe
    Just names -> Just (not (Set.member (decideNameU u) names))

  decideNameU u = maybe "" decideNameA (Map.lookup u byUnique)

  fixtureSeeds :: Set Unique
  fixtureSeeds = Set.fromList
    [ u
    | u <- Map.keys byUnique
    , not (Set.member u rebindSet)
    , fixtureABC u
    , externallyClear u == Just True
    ]

  -- A rebind decide that also satisfies FIXTURE(a)–(c) module-locally is
  -- excluded HERE too, not only from the seeds: it is already dropped (and
  -- Lossy-noted) as a rebind, and a report-only "kept, unverified" advisory
  -- beside a drop would be two contradictory claims about one decision.
  unverified :: Set Unique
  unverified = Set.fromList
    [ u
    | u <- Map.keys byUnique
    , not (Set.member u rebindSet)
    , fixtureABC u
    , isNothing (externallyClear u)
    ]

  -- The fixture-side transitive closure: a decide whose every body-caller is
  -- already fixture-side (and which HAS at least one — without that, every
  -- uncalled root joins vacuously and the rule deletes a statute), with no
  -- non-Decide references, not directly under test, and externally clear.
  fixtureDropSet :: Set Unique
  fixtureDropSet = grow fixtureSeeds
   where
    grow s =
      let s' = Set.union s (Set.fromList (helpers s))
      in if Set.size s' == Set.size s then s else grow s'
    helpers s =
      [ u
      | u <- Map.keys byUnique
      , not (Set.member u s)
      , not (Set.member u rebindSet)
      , let callers = bodyCallers u
      , not (null callers)
      , all (`Set.member` s) callers
      , not (hasOtherRefs u)
      , not (Set.member u cg.cgDirectiveHeads)
      , externallyClear u == Just True
      ]

  -- Rule 3, applied AFTER the fixture closure: an uncalled regulative body is
  -- routed to BPMN rather than emitted as a fake decision. Module-called
  -- regulatives stay in the DRG, still emitting raw L4 — they are §2.4.2's
  -- and §6.3-1's problem, and this rule must not be read as closing them.
  regulativeDrops :: Set Unique -> [Unique]
  regulativeDrops alreadyDropped =
    [ u
    | (u, d) <- Map.toList byUnique
    , not (Set.member u alreadyDropped)
    , exprIsRegulative (decideBodyA d)
    , null [c | c <- bodyCallers u, not (Set.member c alreadyDropped)]
    , not (hasOtherRefs u)
    ]

  -- Rule 4 (§2.5.6-4): kept, uncalled, and the body forces no reference and
  -- no input — NOT "the body is a literal". The corpus's dominant inert idiom
  -- is @"statutory text" ... TRUE@, which parses as 'And' over an 'Inert'
  -- node plus a constructor reference; a literal-shaped detector finds 19
  -- where the true population is ≥58, which is the point of the ruled
  -- predicate.
  inertSet :: Set Unique -> Set Unique
  inertSet droppedSet = Set.fromList
    [ u
    | (u, d) <- Map.toList byUnique
    , not (Set.member u droppedSet)
    , null [c | c <- bodyCallers u, not (Set.member c droppedSet)]
    , not (any inp.piForcedRef [r | r@Ref {} <- toList (decideBodyA d)])
    ]

exprIsRegulative :: Expr Resolved -> Bool
exprIsRegulative e =
  not $ null
    [ ()
    | c <- universeExpr e
    -- A refusal is not deontic, and it is deliberately NOT added here: this
    -- predicate routes a body to the BPMN leg, and a refusal belongs on
    -- neither leg. It is blocked in 'L4.Dmn.Lower' instead, by name.
    , case c of Regulative {} -> True; Ended {} -> True; Event {} -> True; Breach {} -> True; _ -> False
    ]

------------------------------------------------------------------------
-- Where a body can stop
------------------------------------------------------------------------

-- | What 'stopSites' knows of the other decides of the module.
data StopFacts = MkStopFacts
  { sfConstants :: !(Map Unique Rational)   -- ^ the decides that are one number
  , sfStopping  :: !(Set Unique)            -- ^ the decides that can stop
  , sfPartial   :: !(Expr Resolved -> Bool) -- ^ a CONSIDER that lacks a case
  }

noStopFacts :: StopFacts
noStopFacts = MkStopFacts {sfConstants = Map.empty, sfStopping = Set.empty, sfPartial = const False}

-- | From the bodies, each with its locals inlined. A decide that calls one that
-- can stop can stop too, and of the decides of one @together@ set, all can if
-- one can.
stopFactsOf :: (Expr Resolved -> Bool) -> [Set Unique] -> [(Unique, Expr Resolved)] -> StopFacts
stopFactsOf partial together bodies =
  grow noStopFacts
    { sfConstants = Map.fromList [(u, r) | (u, Lit _ (NumericLit _ r)) <- bodies]
    , sfPartial = partial
    }
 where
  grow facts =
    let alone = Set.fromList [u | (u, b) <- bodies, not (null (stopSites facts b))]
        found = Set.unions (alone : [s | s <- together, not (Set.disjoint s alone)])
    in if found == facts.sfStopping then facts else grow facts {sfStopping = found}

-- | The places where evaluating an expression can stop although DMN has a form
-- for it: a division whose divisor may be zero, a MODULO (which L4 refuses for
-- a number that is not whole), a CONSIDER that lacks a case where the facts say
-- so, and a call of a decide that holds one of these. What stands inside an
-- obligation is not asked: the model has only its name.
-- A place is left out where the conditions on the way to it rule the stop out,
-- as in @IF n EQUALS 0 THEN 0 ELSE total DIVIDED BY n@.
--
-- "L4.Safety" asks a stricter question, whether a decide can be certified
-- total, and asks it in strict positions only; that one decides what may become
-- a function. This one decides what the report must say.
stopSites :: StopFacts -> Expr Resolved -> [Expr Resolved]
stopSites facts = go []
 where
  -- @known@: the conditions on the way here, each with whether it holds.
  go :: [(Expr Resolved, Bool)] -> Expr Resolved -> [Expr Resolved]
  go known e = case e of
    DividedBy _ a b -> [e | not (nonzero known b)] <> go known a <> go known b
    Modulo _ a b    -> [e | not (nonzero known b && whole a && whole b)] <> go known a <> go known b
    And _ a b       -> go known a <> go ((a, True) : known) b
    Or _ a b        -> go known a <> go ((a, False) : known) b
    Implies _ a b   -> go known a <> go ((a, True) : known) b
    IfThenElse _ c t f ->
      go known c <> go ((c, True) : known) t <> go ((c, False) : known) f
    MultiWayIf _ arms oth -> arm known arms
     where
      arm k []                         = go k oth
      arm k (MkGuardedExpr _ g b : as) = go k g <> go ((g, True) : k) b <> arm ((g, False) : k) as
    Regulative {} -> []
    Consider _ scrut brs -> [e | facts.sfPartial e] <> go known scrut <> branch known brs
     where
      branch _ [] = []
      branch k (MkBranch _ lhs b : bs) = inPattern k lhs <> case lhs of
        When _ p | Just v <- patValue p ->
          go ((Equals emptyAnno scrut v, True) : k) b <> branch ((Equals emptyAnno scrut v, False) : k) bs
        _ -> go k b <> branch k bs
      -- what an EXACTLY pattern compares with is worked out like a condition
      inPattern k = \case
        When _ p    -> concatMap (go k) (patternExprs p)
        Otherwise _ -> []
    App _ f as -> [e | Set.member (getUnique f) facts.sfStopping] <> concatMap (go known) as
    Proj _ x f -> [e | Set.member (getUnique f) facts.sfStopping] <> go known x
    _ -> concatMap (go known) (toListOf (gplate @(Expr Resolved)) e)

  patValue = \case
    PatLit _ l  -> Just (Lit emptyAnno l)
    PatExpr _ x -> Just x
    _           -> Nothing

  number = \case
    Lit _ (NumericLit _ r) -> Just r
    App _ f []             -> Map.lookup (getUnique f) facts.sfConstants
    _                      -> Nothing

  nonzero known b = case number b of
    Just r  -> r /= 0
    Nothing -> any (uncurry (rulesOutZero b)) known || case b of
      Times _ x y     -> nonzero known x && nonzero known y
      DividedBy _ x y -> nonzero known x && nonzero known y
      _               -> False

  -- Does this condition, holding or failing, say that @b@ is not zero?
  rulesOutZero b c holds = case c of
    Not _ x              -> rulesOutZero b x (not holds)
    And _ x y | holds    -> rulesOutZero b x True || rulesOutZero b y True
              | otherwise -> rulesOutZero b x False && rulesOutZero b y False
    Or _ x y | holds     -> rulesOutZero b x True && rulesOutZero b y True
             | otherwise -> rulesOutZero b x False || rulesOutZero b y False
    Equals _ x y         -> sides x y \k _ -> if holds then k /= 0 else k == 0
    Gt  _ x y            -> compared x y (if holds then over0 else upTo)
    Geq _ x y            -> compared x y (if holds then atLeast else under)
    Lt  _ x y            -> compared x y (if holds then under else atLeast)
    Leq _ x y            -> compared x y (if holds then upTo else over0)
    _                    -> False
   where
    same x = clearAnno x == clearAnno b
    sides x y f
      | same x, Just k <- number y = f k False
      | same y, Just k <- number x = f k True
      | otherwise                  = False
    -- the same comparison read from the other side when @b@ is on the right
    compared x y (f, mirrored) = sides x y \k swapped -> (if swapped then mirrored else f) k
    over0   = ((>= 0), (<= 0))   -- b > k    | k > b
    atLeast = ((> 0),  (< 0))    -- b >= k   | k >= b
    under   = ((<= 0), (>= 0))   -- b < k    | k < b
    upTo    = ((< 0),  (> 0))    -- b <= k   | k <= b

  whole = \case
    Lit _ (NumericLit _ r) -> denominator r == 1
    App _ f []  -> maybe False ((== 1) . denominator) (Map.lookup (getUnique f) facts.sfConstants)
    App _ f [_] -> getUnique f `elem` [TC.floorUnique, TC.ceilingUnique, TC.roundUnique]
    Plus _ a b  -> whole a && whole b
    Minus _ a b -> whole a && whole b
    Times _ a b -> whole a && whole b
    _           -> False
