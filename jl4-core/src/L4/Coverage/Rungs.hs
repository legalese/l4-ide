-- | The rungs of a decision: the conditions it branches on, in the order the
-- rest of the system reads them.
--
-- Conditions under a @WHERE@ or @LET@ are rungs too, each kept with the local
-- definitions it may read.
--
-- A decision written as a proviso chain (@c AND NOT d1 AND NOT d2@) has the
-- rungs @c@, @d1@, @d2@; a @BRANCH@, an @IF@ or a literal @CONSIDER@ has the
-- condition of each arm, and any other @CONSIDER@ whether each pattern
-- matches; any other BOOLEAN decision is one rung, its body.
-- "LSP.L4.Analysis.Coverage" counts the leaves of these rungs.
module L4.Coverage.Rungs
  ( Rung (..)
  , rungsOf
  , inScope
  , ladderAtoms
  , peelProvisos
  , cascadeArms
  , litConsiderArms
  , asAnd
  , asNot
  , isBuiltinNamed
  , plainName
  ) where

import Base
import qualified Data.Set as Set
import L4.Annotation (emptyAnno)
import L4.Syntax
import qualified L4.TypeCheck.Environment as TC
import qualified L4.Viz.GuardedRows as GR

-- | A condition a decision branches on.
data Rung = Rung
  { scope     :: [[LocalDecl Resolved]]
    -- ^ the WHERE and LET definitions around it, outermost first
  , condition :: Expr Resolved
  , matches   :: Maybe (Expr Resolved, Pattern Resolved)
    -- ^ for an arm of a CONSIDER, what is looked at and the arm's pattern
  }

-- | A part of a rung as an expression that means the same outside the rule's
-- WHERE and LET.
inScope :: Rung -> Expr Resolved -> Expr Resolved
inScope r e = foldr (LetIn emptyAnno) e r.scope

-- | The rungs of a decision's body: the ladder shapes' conditions, else the
-- arms of a CONSIDER (unless the decision is BOOLEAN and the arms can be read
-- as conditions of their own), else the whole body when it is BOOLEAN, else
-- those of the local definitions the body reads. It looks through WHERE and LET,
-- and a body that only names a local definition is that definition. A decision
-- that branches on nothing has none.
rungsOf :: Bool -> Expr Resolved -> [Rung]
rungsOf isCondition = go Set.empty []
 where
  go seen sc body = case body of
    Where _ e ds -> go seen (sc <> [ds]) e
    LetIn _ ds e -> go seen (sc <> [ds]) e
    App _ r [] | Just e <- definition r -> go (Set.insert (getUnique r) seen) sc e
    _ | Just cs <- ladderAtoms isCondition body -> [ Rung sc c Nothing | c <- cs ]
      | Just arms <- matchArms body, not (isCondition && isJust (GR.normaliseGuarded body)) -> [ Rung sc c (Just m) | (c, m) <- arms ]
      | isCondition -> [ Rung sc body Nothing | not (isConstant body) ]
      | otherwise -> snd (foldl' next (seen, []) (toList body))
   where
    next (seen', acc) r = case definition r of
      Just e | not (Set.member (getUnique r) seen') ->
        let seen'' = Set.insert (getUnique r) seen' in (seen'', acc <> go seen'' sc e)
      _ -> (seen', acc)
    definition r = listToMaybe
      [ e | not (Set.member (getUnique r) seen), ds <- sc
          , LocalDecide _ (MkDecide _ _ (MkAppForm _ r' [] _) e) <- ds, getUnique r' == getUnique r ]
  isConstant = \case
    App _ r [] -> getUnique r `elem` [TC.trueUnique, TC.falseUnique]
    _ -> False

-- | The arms of a @CONSIDER@ as conditions: whether what is looked at matches
-- the arm's pattern, whatever the arms before it. An @OTHERWISE@, or a pattern
-- that matches everything, is what is left when no condition holds, and what
-- comes after it is never read.
matchArms :: Expr Resolved -> Maybe [(Expr Resolved, (Expr Resolved, Pattern Resolved))]
matchArms = \case
  Consider _ scrut branches | whens@(_ : _) <- patterns branches -> Just [ (isMatch scrut p, (scrut, p)) | p <- whens ]
  _ -> Nothing
 where
  patterns = \case
    MkBranch _ (When _ p) _ : more | not (matchesAll p) -> p : patterns more
    _ -> []
  matchesAll = \case
    PatVar _ _ -> True
    _ -> False
  isMatch scrut p = Consider emptyAnno scrut
    [ MkBranch emptyAnno (When emptyAnno p) (App emptyAnno TC.trueRef [])
    , MkBranch emptyAnno (Otherwise emptyAnno) (App emptyAnno TC.falseRef []) ]

-- | The defining name with any section qualification dropped: this is what the
-- builtin, prelude-combinator and date recognisers match against, because a
-- prelude function reaches us as @Prelude.Numeric Aggregates.sum@.
plainName :: Resolved -> Text
plainName = unqualifiedRawNameToText . rawName . getOriginal

-- | The L4 atoms of a body's ladder (a proviso chain's base and provisos, or a
-- cascade's guards), in order.
ladderAtoms :: Bool -> Expr Resolved -> Maybe [Expr Resolved]
ladderAtoms isCondition body
  | isCondition, Just (base, provisos) <- peelProvisos body = Just (base : provisos)
  | Just (arms, _) <- cascadeArms body = Just (map fst arms)
  | otherwise = Nothing


-- | @c AND NOT d1 AND NOT d2 …@ → @(c, [d1, d2, …])@, or 'Nothing' when there is
-- no trailing negated conjunct to make a proviso out of.
peelProvisos :: Expr Resolved -> Maybe (Expr Resolved, [Expr Resolved])
peelProvisos e0 = case go e0 of
  (_, []) -> Nothing
  r       -> Just r
 where
  go x = case asAnd x of
    Just (a, b) | Just d <- asNot b -> let (base, ds) = go a in (base, ds <> [d])
    _ -> (x, [])

asAnd :: Expr Resolved -> Maybe (Expr Resolved, Expr Resolved)
asAnd = \case
  And _ a b                              -> Just (a, b)
  App _ r [a, b] | isBuiltinNamed r "__AND__" -> Just (a, b)
  _                                      -> Nothing

asNot :: Expr Resolved -> Maybe (Expr Resolved)
asNot = \case
  Not _ a                             -> Just a
  App _ r [a] | isBuiltinNamed r "__NOT__" -> Just a
  _                                   -> Nothing

isBuiltinNamed :: Resolved -> Text -> Bool
isBuiltinNamed r nm = plainName r == nm || unqualifiedRawNameToText (rawName (getActual r)) == nm

-- | The first-match arms of a @BRANCH@, an @IF@, or a literal @CONSIDER@.
cascadeArms :: Expr Resolved -> Maybe ([(Expr Resolved, Expr Resolved)], Expr Resolved)
cascadeArms = \case
  MultiWayIf _ guards oth -> Just ([ (c, b) | MkGuardedExpr _ c b <- guards ], oth)
  IfThenElse _ c t e      -> Just ([(c, t)], e)
  e@(Consider {})         -> litConsiderArms e
  _                       -> Nothing

-- | A @CONSIDER@ whose patterns are all literals is an equality cascade: an
-- if\/else chain of equality tests.
--
-- The @OTHERWISE@ must be the /last/ branch. L4's @CONSIDER@ is first-match, so
-- an @OTHERWISE@ written before a @WHEN@ shadows it and the whole cascade
-- collapses to that one value; an if\/else chain assembled arms-then-default
-- would answer with the shadowed arm instead. That is a change of denotation
-- rather than of shape, so this returns 'Nothing' and the @CONSIDER@ is not
-- read as a cascade. (Nothing else catches it: @l4 check@ reports the
-- literal case as clean.)
litConsiderArms :: Expr Resolved -> Maybe ([(Expr Resolved, Expr Resolved)], Expr Resolved)
litConsiderArms (Consider ann scrut branches)
  | (initial, [MkBranch _ (Otherwise _) oth]) <- splitAt (length branches - 1) branches
  , not (null initial)
  , Just whens <- traverse litBranch initial =
      Just ([ (Equals ann scrut (Lit ann l), b) | (l, b) <- whens ], oth)
 where
  litBranch = \case
    MkBranch _ (When _ (PatLit _ l)) b -> Just (l, b)
    _                                  -> Nothing
litConsiderArms _ = Nothing
