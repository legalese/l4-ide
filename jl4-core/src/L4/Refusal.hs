-- | Whether a definition may refuse to answer, and with which reasons, read
-- from what is written; the one answer a query planner gives for a rule that
-- may refuse; and which definitions of a module always REFUSE (ruling R7,
-- @specs/todo/IMPLICIT-PROPS-DESIGN.md@ §11.9).
--
-- A refusal is a throw at force, never a value, and it cannot be caught. A
-- definition always refuses when evaluating it can only end in a refusal: its
-- body is a @REFUSE@, or names a definition that always refuses, perhaps under
-- a @WHERE@ or a @LET@. House style writes each refusal as such a definition,
-- one per reason (R7).
--
-- Every query planner asks 'planDecline' before it builds a plan, and declines
-- a rule that may refuse ('refusalReasons' is not empty), with the reasons it
-- may refuse with. QUESTIONS, option A, accepted by Meng 2026-12-26 and
-- confirmed after the count: a rule that may refuse has no question list, and
-- the planner says why. The ladder is not declined: it is still drawn, and its
-- drawing computes 'alwaysRefusing' and marks the refusing leaves it finds. It
-- sends them with their reasons ('L4.Viz.VizExpr.refusals'), so that no viewer
-- asks about one.
--
-- So no planner builds a plan from 'alwaysRefusing' or the refusing leaves it
-- gives the ladder ('L4.Decision.BooleanDecisionQuery.BRefuse'): a leaf that
-- always refuses sits in a rule whose 'refusalReasons' holds its reason, and
-- that rule is declined. They are unreachable from every planner, and kept for
-- the tests that name them (@BooleanDecisionQuerySpec@, and the "a refusal"
-- example of @QueryPlanSpec@, which plans from a ladder of its own), for
-- @jl4/measure/M3Measure.hs@, and so that @l4 verify@, which matches
-- 'BRefuse' and never builds one, stays total.
--
-- A definition that refuses on only some paths (a @REFUSE@ on one arm of an
-- @IF@, a @BRANCH@ or a @CONSIDER@) is NOT one of those that 'alwaysRefusing'
-- keeps, but it may refuse, and 'refusalReasons' holds its reason.
-- 'alwaysRefusing' does not follow a name from another module.
-- 'alwaysRefusingGiven' does, for the names it is given: the ladder of the
-- service and of the language server gives it the imports', so that @TBD@ is
-- marked there too. @l4 coverage@ and the web editor draw without it.
module L4.Refusal
  ( AlwaysRefusing
  , alwaysRefusing
  , alwaysRefusingGiven
  , refusalMessage
  , refusalReasons
  , Refusals (..)
  , refusalReasonsApart
  , refusalReachApart
  , placeholderDefinitions
  , PlanDecline (..)
  , planDecline
  , declineMessage
  ) where

import Base (Generic, NFData, NormalizedUri)
import L4.Print (prettyLayout)
import L4.Syntax

import Control.Applicative ((<|>))
import qualified Data.Aeson as Aeson
import qualified Data.Map.Lazy as Lazy
import qualified Data.Map.Strict as Map
import Data.Foldable (toList)
import Data.Graph (flattenSCC, stronglyConnComp)
import qualified Data.List as List
import Data.Set (Set)
import qualified Data.Set as Set
import Data.Text (Text)
import Optics

-- | Each definition of the module, local ones included, that always refuses,
-- with the reason it refuses with. A definition absent from the map does not
-- always refuse.
type AlwaysRefusing = Map.Map Unique Text

-- | The definitions of the module that always refuse.
alwaysRefusing :: Module Resolved -> AlwaysRefusing
alwaysRefusing m = alwaysRefusingGiven Map.empty [m]

-- | The definitions of these modules that always refuse, where a name of one of
-- the given definitions does too. The given ones are not in the result.
--
-- The names of a module's imports come from the imports themselves, all of them,
-- directly imported or not: @alwaysRefusingGiven Map.empty imports@. Given those,
-- a rule of the module that only names one of them (@fee MEANS TBD@) is found:
-- @alwaysRefusingGiven theirs [m]@.
alwaysRefusingGiven :: AlwaysRefusing -> [Module Resolved] -> AlwaysRefusing
alwaysRefusingGiven given ms = go Map.empty
  where
    -- Every definition, local ones included, with its body.
    bodies :: Map.Map Unique (Expr Resolved)
    bodies =
      Map.fromList
        [ (getUnique n, body)
        | m <- ms
        , MkDecide _ _ (MkAppForm _ n _ _) body <- foldTopLevelDecides (foldDecides pure) m
        ]

    -- Grow the map until nothing changes: a definition joins it when its body
    -- refuses, or names one already in it. The least fixed point, so a cycle of
    -- definitions that only name each other never joins.
    go known =
      let known' = Map.mapMaybe (refusesWith known) bodies
       in if Map.size known' == Map.size known then known' else go known'

    refusesWith known = \ case
      Refuse _ msg -> Just (refusalMessage msg)
      App _ r []   -> Map.lookup (getUnique r) known <|> Map.lookup (getUnique r) given
      Where _ e _  -> refusesWith known e
      LetIn _ _ e  -> refusesWith known e
      _            -> Nothing

-- | The message of a @REFUSE@, as evaluation reports it.
--
-- The type checker requires a STRING literal, so the second arm is unreachable
-- from a module that type-checks; it degrades to a placeholder rather than to a
-- partial function. Mirrors 'L4.Safety.refuseMessageText'.
refusalMessage :: Expr Resolved -> Text
refusalMessage = \ case
  Lit _ (StringLit _ t) -> t
  _                     -> "(a refusal message this analysis could not read)"

-- | The reason of every @REFUSE@ that evaluating the definition may reach,
-- unlike 'alwaysRefusing', which keeps only a definition that can do nothing
-- else (main, legalese/l4-ide#762). It holds each one written in the
-- definition's body, every clause of it and every WHERE or LET definition in
-- it included, and each one written in a top-level definition the body names,
-- or one that names, and so on through the given modules. Pass the module and
-- every module it imports, directly or not: a name defined in a module that is
-- not passed is not followed.
--
-- It reads what is written and evaluates nothing, so it holds the reason of a
-- @REFUSE@ that no input reaches, and an empty set means that no @REFUSE@ can
-- be reached through what is written. It follows each name once, so it ends on
-- recursion, and a module passed twice changes nothing.
--
-- jl4-mlir reads it to mark an export that may refuse unsupported, so that the
-- evaluator answers it.
refusalReasons :: [Module Resolved] -> Decide Resolved -> Set Text
refusalReasons mods = (.reasons) . refusalReasonsApart Set.empty mods

-- | What a definition may refuse with, in two sets: the reasons of the
-- definitions it reaches that are not set apart, and the reasons of those that
-- are.
data Refusals = MkRefusals
  { reasons :: !(Set Text)
  , apart :: !(Set Text)
  }
  deriving stock (Eq, Show)

-- | 'refusalReasons' with some definitions set apart (ruling R7, "with the
-- prelude's @TBD@ excluded and warned separately",
-- @specs/todo/IMPLICIT-PROPS-DESIGN.md@ §11.9): a name in the given set is not
-- followed, its own reason goes to 'apart' and not to 'reasons', and a
-- definition that is itself in the set has its own reason in 'apart' and
-- nothing in 'reasons'. With an empty set, 'reasons' is exactly
-- 'refusalReasons' and 'apart' is empty. 'placeholderDefinitions' says what to
-- set apart for R7.
--
-- Pass the module and every module it imports, as for 'refusalReasons'. A
-- definition set apart that is not reached adds nothing, and one that is
-- reached adds its reason once.
--
-- Apply it to the set and the modules once, and ask the function it gives
-- about each definition. Which definitions name which is read from every body
-- the first time any is asked, and what a body writes is read the first time
-- some definition that reaches it is asked, once, however many reach it; each
-- cycle of definitions that call one another is answered once. A definition
-- that is not one of the modules' own is read from its body, and what that
-- body names from the same answers. A definition that is one of the modules'
-- own is looked up by the Unique of its name, and the body of the 'Decide'
-- given is then not read: pass a 'Decide' taken from the modules given.
refusalReasonsApart :: Set Unique -> [Module Resolved] -> Decide Resolved -> Refusals
refusalReasonsApart setApart mods = fst (refusalReachApart setApart mods)

-- | 'refusalReasonsApart', and beside it the same answer for an expression
-- that is no definition's whole body, such as one condition of a rule. The two
-- read the modules once between them.
refusalReachApart
  :: Set Unique -> [Module Resolved]
  -> (Decide Resolved -> Refusals, Expr Resolved -> Refusals)
refusalReachApart setApart mods = (reasonsOf, expressionOf)
 where
  -- Every top-level definition, under the Unique of its name, which each of
  -- its AKA names shares, with its body; a clause group is one definition,
  -- its clauses one CONSIDER. A WHERE or LET definition needs no entry: a
  -- name that calls it sits in the expression that defines it, which
  -- 'refusesIn' reads whole.
  bodies :: Map.Map Unique (Expr Resolved)
  bodies = Map.fromList
    [ (getUnique h, body)
    | m <- mods
    , MkDecide _ _ (MkAppForm _ h _ _) body <- foldTopLevelDecides (: []) m
    ]

  -- Which of these definitions each body names.
  named :: Map.Map Unique (Set Unique)
  named = Map.map (namedIn (`Map.member` bodies)) bodies

  -- Of those, the definitions a name is followed to, and those that are set apart.
  followed, namedApart :: Unique -> Set Unique
  followed u = Map.findWithDefault Set.empty u named `Set.difference` setApart
  namedApart u = Map.findWithDefault Set.empty u named `Set.intersection` setApart

  -- What each body writes, read when it is first needed and then kept.
  own :: Map.Map Unique (Set Text)
  own = Lazy.map refusesIn bodies

  ownOf :: Unique -> Set Text
  ownOf u = Map.findWithDefault Set.empty u own

  -- What the definitions set apart that the given ones name write.
  apartOf :: [Unique] -> Set Text
  apartOf us = Set.unions [ownOf a | u <- us, a <- Set.toList (namedApart u)]

  -- The answer for each definition: its own reasons, those of every definition
  -- it follows names to, and so on, and what it reaches that is set apart. A
  -- definition set apart is not followed, and has its own reason in 'apart' and
  -- nothing in 'reasons'. A definition that follows no name is its own answer;
  -- the others are grouped by 'stronglyConnComp', definitions that call one
  -- another, directly or not, together, each group after the definitions it
  -- follows names to, so each group reads the answers of those and adds its
  -- own, and shares one answer among its members. The values are left unread
  -- until asked for, so that a definition nothing asked about reaches is not
  -- read at all.
  table :: Map.Map Unique Refusals
  table = List.foldl' answer start groups
   where
    (leaves, inner) = List.partition (Set.null . followed) [u | u <- Map.keys bodies, u `Set.notMember` setApart]
    start =
      Lazy.fromList
        ( [(u, MkRefusals Set.empty (ownOf u)) | u <- Map.keys (Map.restrictKeys bodies setApart)]
            <> [(u, MkRefusals (ownOf u) (apartOf [u])) | u <- leaves]
        )
    groups = stronglyConnComp [(u, u, Set.toList (followed u)) | u <- inner]
    answer acc group =
      let members = flattenSCC group
          reached = [x | u <- members, w <- Set.toList (followed u), Just x <- [Map.lookup w acc]]
          r = MkRefusals
            { reasons = Set.unions (map ownOf members <> map (.reasons) reached)
            , apart = Set.unions (apartOf members : map (.apart) reached)
            }
       in List.foldl' (\m u -> Lazy.insert u r m) acc members

  reasonsOf :: Decide Resolved -> Refusals
  reasonsOf (MkDecide _ _ (MkAppForm _ h _ _) body) =
    case Map.lookup (getUnique h) table of
      Just r -> r
      Nothing
        | getUnique h `Set.member` setApart -> MkRefusals {reasons = Set.empty, apart = refusesIn body}
        | otherwise -> expressionOf body

  expressionOf :: Expr Resolved -> Refusals
  expressionOf body =
    let names = namedIn (const True) body
        reached = [x | w <- Set.toList (names `Set.difference` setApart), Just x <- [Map.lookup w table]]
     in MkRefusals
          { reasons = Set.unions (refusesIn body : map (.reasons) reached)
          , apart = Set.unions ([ownOf a | a <- Set.toList (names `Set.intersection` setApart)] <> map (.apart) reached)
          }

-- | The names, of any kind, that the expression names a definition by, of
-- those the predicate holds for.
namedIn :: (Unique -> Bool) -> Expr Resolved -> Set Unique
namedIn keep e = Set.fromList [u | Ref _ u _ <- toList e, keep u]

-- | The definitions that stand for a rule not yet written, to set apart for R7
-- ('refusalReasonsApart'): the top-level definition named @TBD@ in a module
-- that @library@ says is the library file @prelude.l4@ (@L4.Cycles.libraryFile@,
-- or @apiLibraryFile@ for the API's pipeline).
--
-- The test is a definition's name and the library its module is loaded from,
-- not its body. So a @TBD@ of a project's own, and a @REFUSE@ written with the
-- same words as the prelude's, are refusals like any other. A prelude that
-- @library@ does not recognise has no placeholders, so its @TBD@ is an ordinary
-- refusal, as any other @REFUSE@ is to a reader of 'refusalReasonsApart'.
-- @libraryFile@ recognises only the copy compiled into the binary and a path
-- under @/jl4-core/libraries/@, so a copy of the libraries that
-- @JL4_LIBRARY_PATH@ names elsewhere, or the data directory's, is not one. A module that @library@
-- does recognise is trusted as the prelude by its path, whatever its body says.
placeholderDefinitions :: (NormalizedUri -> Maybe Text) -> [Module Resolved] -> Set Unique
placeholderDefinitions library mods =
  Set.fromList
    [ getUnique h
    | m@(MkModule _ uri _) <- mods
    , library uri == Just "prelude.l4"
    , MkDecide _ _ (MkAppForm _ h _ _) _ <- foldTopLevelDecides (: []) m
    , nameToText (getActual h) == "TBD"
    ]

-- | The reason of every @REFUSE@ written in the expression.
refusesIn :: Expr Resolved -> Set Text
refusesIn =
  foldMapOf (cosmosOf (gplate @(Expr Resolved))) \case
    Refuse _ (Lit _ (StringLit _ reason)) -> Set.singleton reason
    -- The parser admits only a string literal here; any other message is
    -- still a refusal, so it is kept, printed as its reason.
    Refuse _ message -> Set.singleton (prettyLayout message)
    _ -> Set.empty

-- | A query planner's answer for a rule that may refuse to answer: no plan,
-- because a plan would say which inputs settle an answer the rule may not
-- give. It names the rule as L4 writes it, and every reason the rule may
-- refuse with, in order.
data PlanDecline = MkPlanDecline
  { rule :: !Text
  , reasons :: ![Text]
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (NFData)

-- | The decline for the definition, if it may refuse to answer
-- ('refusalReasons'); 'Nothing' if it cannot. The reasons are every one
-- 'refusalReasons' holds, the prelude's @TBD@ among them: only @l4 verify@ sets
-- that apart ('refusalReasonsApart').
--
-- Pass the module and every module it imports, directly or not, as for
-- 'refusalReasons'. Apply it to them once and ask the function it gives about
-- each definition: they share what 'refusalReasonsApart' keeps.
planDecline :: [Module Resolved] -> Decide Resolved -> Maybe PlanDecline
planDecline mods = decline
 where
  reasonsOf = refusalReasons mods
  decline d@(MkDecide _ _ (MkAppForm _ h _ _) _) =
    let reasons = reasonsOf d
    in if Set.null reasons
        then Nothing
        else Just MkPlanDecline {rule = prettyLayout (getActual h), reasons = Set.toList reasons}

-- | The sentence that says why there is no plan, naming the rule and every
-- reason.
declineMessage :: PlanDecline -> Text
declineMessage d =
  "No query plan for " <> d.rule <> ": it may refuse to answer, with the reason " <> orList (map quoted d.reasons) <> "."
 where
  quoted r = "\"" <> r <> "\""
  orList = \case
    [] -> ""
    [r] -> r
    [r1, r2] -> r1 <> " or " <> r2
    r : rs -> r <> ", " <> orList rs

-- | The sentence under @error@, so that a client that reads only @error@ shows
-- it, beside @kind@ (always @declined@), the rule and its reasons.
instance Aeson.ToJSON PlanDecline where
  toJSON d =
    Aeson.object
      [ "error" Aeson..= declineMessage d
      , "kind" Aeson..= ("declined" :: Text)
      , "rule" Aeson..= d.rule
      , "reasons" Aeson..= d.reasons
      ]
