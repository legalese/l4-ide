-- | Whether a definition may refuse to answer, and with which reasons, read
-- from what is written; and the one answer a query planner gives for a rule
-- that may refuse.
module L4.Refusal (
  refusalReasons,
  Refusals (..),
  refusalReasonsApart,
  placeholderDefinitions,
  PlanDecline (..),
  planDecline,
  declineMessage,
) where

import Base

import qualified Data.Aeson as Aeson
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import L4.Print (prettyLayout)
import L4.Syntax
import Optics

-- | The reason of every @REFUSE@ that evaluating the definition may reach. It
-- holds each one written in the definition's body, every clause of it and
-- every WHERE or LET definition in it included, and each one written in a
-- top-level definition the body names, or one that names, and so on through
-- the given modules. Pass the module and every module it imports, directly or
-- not: a name defined in a module that is not passed is not followed.
--
-- It reads what is written and evaluates nothing, so it holds the reason of a
-- @REFUSE@ that no input reaches, and an empty set means that no @REFUSE@ can
-- be reached through what is written. It follows each name once, so it ends on
-- recursion, and a module passed twice changes nothing.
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

-- | 'refusalReasons' with some definitions set apart, for a reader that names
-- the refusal of a placeholder separately from the rest (@l4 verify@ does, for
-- the prelude's @TBD@): a name in the given set is not followed, its own reason
-- goes to 'apart' and not to 'reasons', and a definition that is itself in the
-- set has its own reason in 'apart' and nothing in 'reasons'. With an empty
-- set, 'reasons' is exactly 'refusalReasons' and 'apart' is empty.
-- 'placeholderDefinitions' says what to set apart for a placeholder.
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
  bodies :: Map Unique (Expr Resolved)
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

-- | The definitions that stand for a rule not yet written, to set apart in
-- 'refusalReasonsApart': the top-level definition named @TBD@ in a module that
-- @library@ says is the library file @prelude.l4@.
--
-- The test is a definition's name and the library its module is loaded from,
-- not its body. So a @TBD@ of a project's own, and a @REFUSE@ written with the
-- same words as the prelude's, are refusals like any other. A prelude that
-- @library@ does not recognise has no placeholders, so its @TBD@ is an ordinary
-- refusal, as any other @REFUSE@ is to a reader of 'refusalReasonsApart'. A
-- module that @library@ does recognise is trusted as the prelude by its path,
-- whatever its body says.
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
-- ('refusalReasons'); 'Nothing' if it cannot.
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
