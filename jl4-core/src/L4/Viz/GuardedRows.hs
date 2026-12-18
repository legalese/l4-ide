{-# LANGUAGE LambdaCase #-}

-- | Guarded chains — @IF-THEN-ELSE@, @BRANCH@, @CONSIDER@ — read as rows.
--
-- A first-match guarded chain over boolean bodies has an exact And\/Or reading
-- (row @i@ fires iff its guard holds and no earlier guard did), so a consumer
-- that reads a rule's boolean structure can expand it instead of treating the
-- whole chain as one opaque condition.
--
-- This is the pure recogniser from @unstable@'s module of the same name. There
-- the ladder diagrams consume it too; on @main@ only @l4 verify@ and
-- @l4 coverage@ do ("L4.Analysis.Skeleton"), and the diagrams are unchanged.
module L4.Viz.GuardedRows
  ( GuardedRows(..)
  , normaliseGuarded
  , hasEffectfulNode
  , literalBool
  ) where

import Base
import qualified Data.List as List
import Optics

import L4.Annotation (emptyAnno)
import L4.Syntax
import qualified L4.TypeCheck as TC

------------------------------------------------------
-- The normalised form
------------------------------------------------------

-- | A first-match guarded chain, normalised.
data GuardedRows = MkGuardedRows
  { grRows      :: [(Expr Resolved, Expr Resolved)]
    -- ^ @(guard, body)@ in SOURCE order. The order is load-bearing: first match wins.
  , grOtherwise :: Maybe (Expr Resolved)
  , grDisjoint  :: Bool
    -- ^ Are the guards provably pairwise exclusive? When they are, a row need not
    -- restate that no earlier guard fired. Conservative: 'False' is always sound,
    -- merely verbose.
  }

-- | Recognise the three guarded-chain constructs. Pure and total; every 'Nothing'
-- means "leave the caller's existing leaf behaviour alone".
normaliseGuarded :: Expr Resolved -> Maybe GuardedRows
normaliseGuarded = \case
  IfThenElse _ c t e ->
    Just (MkGuardedRows [(c, t)] (Just e) True)   -- one row: vacuously disjoint
  MultiWayIf _ guardeds fallback ->
    let rows = [(g, b) | MkGuardedExpr _ g b <- guardeds]
    in Just (MkGuardedRows rows (Just fallback) (guardsDisjoint (map fst rows)))
  Consider _ scrutinee branches -> considerRows scrutinee branches
  _ -> Nothing

-- | @CONSIDER@ rows. Each @WHEN@ pattern becomes an equality guard against the
-- scrutinee.
--
-- A pattern that BINDS (@PatVar@, @PatApp@ with arguments, @PatCons@) has no such
-- guard: the body may reference the bound name, so the branch is not a closed boolean
-- expression. Such a row is __unexpressible__, and there are two dispositions.
--
-- Normally it forces the whole chain back to a leaf. But an unexpressible row whose
-- body is literally @FALSE@ contributes nothing to the disjunction, and can simply be
-- __dropped__ — provided nothing else needed its guard. Two things could:
--
--   * a LATER row's negated prefix, which is absent exactly when the guards are
--     disjoint; and
--   * the @OTHERWISE@ branch's @⋀ ¬gⱼ@, which is absent exactly when there is no
--     @OTHERWISE@ or its body is itself @FALSE@.
--
-- This is not a corner case: an enum match whose only offending row is a
-- @WHEN \`other purpose\` description THEN FALSE@ catch-all is common, and bailing on
-- it would leave the whole chain one opaque leaf for a row that contributes nothing.
--
-- Note that a constructor pattern is exclusive by its CONSTRUCTOR, whatever its arity,
-- so an unexpressible row still contributes its disjointness witness.
--
-- Also bails if @OTHERWISE@ is not last.
considerRows :: Expr Resolved -> [Branch Resolved] -> Maybe GuardedRows
considerRows scrutinee branches = do
  (infos, oth) <- walk branches
  let disjoint      = allDistinctJust (map (.biKey) infos)
      unexpressible = [i | i <- infos, isNothing i.biRow]
      -- Could the fallback have needed the dropped guards?
      fallbackHarmless = case oth of
        Nothing -> True
        Just b0 -> literalBool b0 == Just False
  -- Every dropped row must be inert, and nothing may have needed its guard.
  guard (all (\i -> literalBool i.biBody == Just False) unexpressible)
  guard (null unexpressible || (disjoint && fallbackHarmless))
  pure MkGuardedRows
    { grRows      = mapMaybe (.biRow) infos
    , grOtherwise = oth
      -- Distinct constructors / literals against ONE scrutinee cannot both hold.
      -- This is exact and free: the pattern match already says so.
    , grDisjoint  = disjoint
    }
  where
    walk :: [Branch Resolved] -> Maybe ([BranchInfo], Maybe (Expr Resolved))
    walk [] = Just ([], Nothing)
    walk (MkBranch _ (Otherwise _) body : rest)
      | null rest = Just ([], Just body)
      | otherwise = Nothing
    walk (MkBranch _ (When _ pat) body : rest) = do
      let (mguard, mkey) = patternGuard scrutinee pat
      (infos, oth) <- walk rest
      pure (MkBranchInfo mkey ((,body) <$> mguard) body : infos, oth)

-- | One @WHEN@ row, as far as it can be understood.
data BranchInfo = MkBranchInfo
  { biKey  :: Maybe PatKey
    -- ^ its exclusivity witness, if it has one
  , biRow  :: Maybe (Expr Resolved, Expr Resolved)
    -- ^ 'Nothing' when the pattern binds, so no guard can be written
  , biBody :: Expr Resolved
  }

-- | What makes two @CONSIDER@ patterns mutually exclusive: a distinct constructor, or
-- a distinct literal. Anything else contributes no witness.
data PatKey = KeyCtor !Int | KeyNum !Rational | KeyStr !Text
  deriving stock (Eq)

-- | The equality guard a pattern denotes (when it binds nothing), and its exclusivity
-- witness (which survives binding, since exclusivity is a property of the constructor
-- and not of its arguments).
patternGuard :: Expr Resolved -> Pattern Resolved -> (Maybe (Expr Resolved), Maybe PatKey)
patternGuard scrutinee = \case
  PatApp _ ctor []   -> (Just (eqTo (App emptyAnno ctor [])), Just (ctorKey ctor))
  PatApp _ ctor _    -> (Nothing, Just (ctorKey ctor))   -- binds, but still exclusive
  PatLit _ lit       -> (Just (eqTo (Lit emptyAnno lit)), litKey lit)
  PatExpr _ ex       -> (Just (eqTo ex), exprKey ex)
  _                  -> (Nothing, Nothing)               -- PatVar / PatCons
  where
    eqTo = Equals emptyAnno scrutinee

    ctorKey r = KeyCtor (getUnique r).unique

    litKey = \case
      NumericLit _ r -> Just (KeyNum r)
      StringLit _ t  -> Just (KeyStr t)

    -- ONLY literals. It is tempting to add @App _ r [] -> Just (ctorKey r)@ here on
    -- the grounds that a nullary application is a nullary constructor. It is not:
    -- 'L4.Syntax.Var' is a pattern synonym for @App ann n []@, so that case also
    -- matches every reference to a GIVEN parameter, a local binding, and every
    -- zero-argument DECIDE. @WHEN EXACTLY lo@ / @WHEN EXACTLY hi@ over two NUMBER
    -- parameters would then be declared mutually exclusive, the negated prefixes
    -- would be dropped, and the diagram would answer TRUE where the rule answers
    -- FALSE whenever @lo == hi@. Unlike 'PatApp', which the typechecker only produces
    -- once 'resolveConstructor' has succeeded, a 'PatExpr' carries no such guarantee:
    -- @inferPattern@ types it with a plain @inferExpr@.
    exprKey = \case
      Lit _ lit -> litKey lit
      _         -> Nothing

allDistinctJust :: Eq a => [Maybe a] -> Bool
allDistinctJust ms = case sequence ms of
  Nothing -> False
  Just xs -> and [x /= y | (x : rest) <- List.tails xs, y <- rest]

------------------------------------------------------
-- Disjointness
------------------------------------------------------

-- | Disjointness for @BRANCH@: pairwise syntactic exclusivity.
guardsDisjoint :: [Expr Resolved] -> Bool
guardsDisjoint gs = and [exclusive a b | (a : rest) <- List.tails gs, b <- rest]

-- | Two guards that cannot both hold, by syntax alone. Conservative by design — a
-- 'False' here costs verbosity, never correctness. Interval\/SMT reasoning is
-- deliberately out of scope.
exclusive :: Expr Resolved -> Expr Resolved -> Bool
exclusive a b = case (a, b) of
  (Not _ x,   y)         -> same x y
  (x,         Not _ y)   -> same x y
  (Lt  _ p q, Geq _ r s) -> same p r && same q s
  (Geq _ p q, Lt  _ r s) -> same p r && same q s
  (Gt  _ p q, Leq _ r s) -> same p r && same q s
  (Leq _ p q, Gt  _ r s) -> same p r && same q s
  _                      -> False
  where
    same x y = clearAnno x == clearAnno y

------------------------------------------------------
-- Bail-outs
------------------------------------------------------

-- | @BRANCH@ short-circuits; the And\/Or expansion does not. Expanding a chain whose
-- guards perform I\/O would therefore change how often the effect runs, so bail.
-- The type checker turns @FETCH e@ into a call of the @fetch@ builtin, so a
-- checked expression has that call where the parser had a 'Fetch' node.
hasEffectfulNode :: Expr Resolved -> Bool
hasEffectfulNode = anyOf cosmosExpr $ \case
  Fetch {} -> True
  Post {}  -> True
  App _ r _ -> getUnique r `elem` [TC.fetchUnique, TC.postUnique]
  Var _ r -> getUnique r `elem` [TC.fetchUnique, TC.postUnique]
  _        -> False

-- | Is this body a literal @TRUE@ \/ @FALSE@? Drives the two collapses that make the
-- common case small: a @TRUE@ body drops out of its conjunction, and a @FALSE@ body
-- deletes its whole disjunct, because that row can never conduct.
literalBool :: Expr Resolved -> Maybe Bool
literalBool = \case
  App _ resolved [] ->
    let u = getUnique resolved
    in if u == TC.trueUnique then Just True
       else if u == TC.falseUnique then Just False
       else Nothing
  _ -> Nothing

