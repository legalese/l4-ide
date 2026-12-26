-- | Which definitions of a module always REFUSE (ruling R7,
-- @specs/todo/IMPLICIT-PROPS-DESIGN.md@ §11.9).
--
-- A refusal is a throw at force, never a value, and it cannot be caught. A
-- definition always refuses when evaluating it can only end in a refusal: its
-- body is a @REFUSE@, or names a definition that always refuses, perhaps under
-- a @WHERE@ or a @LET@. House style writes each refusal as such a definition,
-- one per reason (R7).
--
-- The query plan reads it: a reference to one is not a question a user can
-- answer, since evaluation never takes an answer for it, it forces the
-- definition and refuses ('L4.Decision.BooleanDecisionQuery.BRefuse').
--
-- A definition that refuses on only some paths (a @REFUSE@ on one arm of an
-- @IF@, a @BRANCH@ or a @CONSIDER@) is NOT one of them, and stays a question:
-- whether it refuses can turn on what the plan does not see, such as the date
-- the rules are read at. Reporting a refusal there would be a new wrong answer.
-- Names from other modules are not followed.
module L4.Refusal
  ( AlwaysRefusing
  , alwaysRefusing
  , refusalMessage
  , refusalReasons
  , Refusals (..)
  , refusalReasonsApart
  , placeholderDefinitions
  ) where

import Base (NormalizedUri)
import L4.Print (prettyLayout)
import L4.Syntax

import qualified Data.Map.Strict as Map
import Data.Foldable (toList)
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
alwaysRefusing m = go Map.empty
  where
    -- Every definition, local ones included, with its body.
    bodies :: Map.Map Unique (Expr Resolved)
    bodies =
      Map.fromList
        [ (getUnique n, body)
        | MkDecide _ _ (MkAppForm _ n _ _) body <- foldTopLevelDecides (foldDecides pure) m
        ]

    -- Grow the map until nothing changes: a definition joins it when its body
    -- refuses, or names one already in it. The least fixed point, so a cycle of
    -- definitions that only name each other never joins.
    go known =
      let known' = Map.mapMaybe (refusesWith known) bodies
       in if Map.size known' == Map.size known then known' else go known'

    refusesWith known = \ case
      Refuse _ msg -> Just (refusalMessage msg)
      App _ r []   -> Map.lookup (getUnique r) known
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
refusalReasonsApart :: Set Unique -> [Module Resolved] -> Decide Resolved -> Refusals
refusalReasonsApart setApart mods = reasonsOf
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

  reasonsOf :: Decide Resolved -> Refusals
  reasonsOf (MkDecide _ _ (MkAppForm _ h _ _) body)
    | getUnique h `Set.member` setApart = MkRefusals {reasons = Set.empty, apart = refusesIn body}
    | otherwise = go (Set.singleton (getUnique h)) (MkRefusals Set.empty Set.empty) [body]

  go :: Set Unique -> Refusals -> [Expr Resolved] -> Refusals
  go _ acc [] = acc
  go seen acc (e : es) =
    let named = Set.fromList [u | Ref _ u _ <- toList e] `Set.difference` seen
        namedApart = named `Set.intersection` setApart
        followed = named `Set.difference` setApart
        acc' =
          MkRefusals
            { reasons = acc.reasons <> refusesIn e
            , apart = acc.apart <> foldMap (foldMap refusesIn . (`Map.lookup` bodies)) namedApart
            }
    in go (seen <> named) acc' ([b | u <- Set.toList followed, Just b <- [Map.lookup u bodies]] <> es)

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
