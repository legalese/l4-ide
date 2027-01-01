-- | What both ladder backends need to draw a CONSIDER as lanes: the cases the
-- checker found missing, the constructors of the scrutinee's type, and how a
-- pattern reads.
--
-- The missing cases are the checker's own ('L4.TypeCheck.checkConsider' and
-- its clause-matrix analysis): this module only reads its warnings.
module L4.Viz.Lanes
  ( -- * Missing cases
    MissingCases (..)
  , noMissingCases
  , missingCasesFrom
  , considerMissing
    -- * Constructors
  , Constructor (..)
  , constructorsOfType
  , constructorsOfPatterns
  , otherwiseCovers
    -- * Patterns
  , patternText
  , patternBinds
  , patternBinders
  , laneLabel
  , otherwiseLabel
    -- * Uniques
  , syntheticUnique
  ) where

import Base
import qualified Base.Text as Text
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import L4.Annotation (rangeOf)
import L4.Export.Shape (moduleDeclares)
import L4.Parser.SrcSpan (SrcRange)
import L4.Print (prettyLayout)
import L4.Syntax
import qualified L4.TypeCheck as TC

------------------------------------------------------
-- Missing cases
------------------------------------------------------

-- | The cases the checker reported missing, as the ladder reads them.
data MissingCases = MkMissingCases
  { byConsider :: Map SrcRange [Text]
    -- ^ a CONSIDER written by hand, by its range: each missing WHEN's pattern,
    -- or OTHERWISE
  , byClauseGroup :: Map Text [[Maybe Text]]
    -- ^ a group of DECIDE clauses, by its name: one row per missing clause,
    -- one cell per input, 'Nothing' where any value is missing
  }
  deriving stock (Eq, Show, Generic)
  deriving anyclass (NFData)

noMissingCases :: MissingCases
noMissingCases = MkMissingCases Map.empty Map.empty

-- | Read the checker's missing-case warnings.
missingCasesFrom :: [TC.CheckErrorWithContext] -> MissingCases
missingCasesFrom diags = MkMissingCases
  { byConsider = Map.fromListWith (\ new old -> List.nub (old <> new))
      [ (r, map lhsText lhss)
      | d@(TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternMatchesMissing _ lhss)) _) <- diags
      , Just r <- [rangeOf d]
      ]
  , byClauseGroup = Map.fromListWith (\ new old -> List.nub (old <> new))
      [ (nameToText headName, map (map cell) rows)
      | TC.MkCheckErrorWithContext (TC.CheckWarning (TC.PatternClausesMissing _ headName _ rows)) _ <- diags
      ]
  }
 where
  lhsText = \ case
    When _ p    -> TC.prettyMissingPattern False p
    Otherwise _ -> "OTHERWISE"
  -- A column the clauses leave open is named by the input's GIVEN name.
  cell = \ case
    PatVar {} -> Nothing
    p         -> Just (TC.prettyMissingPattern False p)

-- | The cases of this CONSIDER that no arm covers. One written by hand has
-- the checker's warning at its range. One the clause desugarer generated is
-- part of its group's missing clauses: the cells of its input's column, less
-- what its arms name; where the clauses leave the column open, the
-- constructors no arm covers, or OTHERWISE for a type whose values are not
-- listed.
considerMissing :: MissingCases -> Maybe [Constructor] -> Anno -> [Branch Resolved] -> [Text]
considerMissing cases ctors ann branches
  | any isCatchAll branches = []
  | Just (PmConsider g col _) <- view annPmSynthetic ann = generated g col
  | Just r <- rangeOf ann = Map.findWithDefault [] r cases.byConsider
  | otherwise = []
 where
  isCatchAll = \ case
    MkBranch _ (Otherwise _) _       -> True
    MkBranch _ (When _ PatVar {}) _  -> True
    _                                -> False
  pats = [ p | MkBranch _ (When _ p) _ <- branches ]
  generated g col = case Map.lookup (rawNameToText g.groupHead) cases.byClauseGroup of
    Nothing -> []
    Just rows ->
      let cells = [ c | row <- rows, c : _ <- [drop (col - 1) row] ]
          named = map (TC.prettyMissingPattern False) pats
          cands = List.nub [ t | Just t <- cells, t `notElem` named ]
          open' = any isNothing cells
          extra
            | not open' = []
            | Just cs <- ctors = [ t | t <- otherwiseCovers cs pats, t `notElem` cands ]
            | otherwise = ["OTHERWISE"]
      in cands <> extra

------------------------------------------------------
-- Constructors
------------------------------------------------------

data Constructor = MkConstructor
  { unique :: Unique
  , text   :: Text
  }
  deriving stock (Eq, Show)

-- | The constructors of a type whose values are listed: BOOLEAN, MAYBE, and
-- an enumeration declared in this module.
constructorsOfType :: Module Resolved -> Type' Resolved -> Maybe [Constructor]
constructorsOfType m = \ case
  TyApp _ tyRef _
    | u == TC.booleanUnique -> Just [ctor TC.trueUnique TC.trueName, ctor TC.falseUnique TC.falseName]
    | u == TC.maybeUnique -> Just [ctor TC.nothingUnique TC.nothingName, ctor TC.justUnique TC.justName]
    | otherwise -> listToMaybe
        [ [ MkConstructor (getUnique c) (prettyLayout (getOriginal c)) | MkConDecl _ c _ <- cons ]
        | MkDeclare _ _ (MkAppForm _ tyName _ _) (EnumDecl _ cons) <- moduleDeclares m
        , getUnique tyName == u
        ]
    where u = getUnique tyRef
  _ -> Nothing
 where
  ctor u n = MkConstructor u (prettyLayout n)

-- | The constructors of the type of the first constructor these patterns name,
-- for a scrutinee whose type is not recorded (one the clause desugarer made).
constructorsOfPatterns :: Module Resolved -> [Pattern Resolved] -> Maybe [Constructor]
constructorsOfPatterns m pats = listToMaybe (mapMaybe typeOf (concatMap named pats))
 where
  named = \ case
    PatApp _ c _ -> [getUnique c]
    PatExpr _ (App _ r []) -> [getUnique r]
    _ -> []
  typeOf u
    | u `elem` [TC.trueUnique, TC.falseUnique] = Just [ctor TC.trueUnique TC.trueName, ctor TC.falseUnique TC.falseName]
    | u `elem` [TC.nothingUnique, TC.justUnique] = Just [ctor TC.nothingUnique TC.nothingName, ctor TC.justUnique TC.justName]
    | otherwise = listToMaybe
        [ [ MkConstructor (getUnique c) (prettyLayout (getOriginal c)) | MkConDecl _ c _ <- cons ]
        | MkDeclare _ _ _ (EnumDecl _ cons) <- moduleDeclares m
        , u `elem` [ getUnique c | MkConDecl _ c _ <- cons ]
        ]
  ctor u n = MkConstructor u (prettyLayout n)

-- | The constructors an OTHERWISE after these patterns stands for: those that
-- no earlier pattern covers whole. A constructor with arguments is covered by
-- a pattern that names each argument; @JUST TRUE@ leaves the rest of @JUST@ to
-- the OTHERWISE.
otherwiseCovers :: [Constructor] -> [Pattern Resolved] -> [Text]
otherwiseCovers ctors pats
  | any isVar pats = []
  | otherwise = [ c.text | c <- ctors, c.unique `Set.notMember` covered ]
 where
  covered = Set.fromList (mapMaybe wholly pats)
  wholly = \ case
    PatApp _ c args | all isVar args -> Just (getUnique c)
    PatExpr _ (App _ r []) -> Just (getUnique r)
    _ -> Nothing
  isVar = \ case
    PatVar {} -> True
    _         -> False

------------------------------------------------------
-- Patterns
------------------------------------------------------

-- | A pattern as written.
patternText :: Pattern Resolved -> Text
patternText = prettyLayout

-- | The names a pattern introduces, as written.
patternBinds :: Pattern Resolved -> [Text]
patternBinds p = [ t | (_, t) <- binders p ]

-- | The uniques of the names a pattern introduces.
patternBinders :: Pattern Resolved -> [Unique]
patternBinders p = [ u | (u, _) <- binders p ]

binders :: Pattern Resolved -> [(Unique, Text)]
binders = \ case
  PatVar _ n
    | t <- prettyLayout (getActual n), t /= "_" -> [(getUnique n, t)]
    | otherwise -> []
  PatApp _ _ ps -> concatMap binders ps
  PatCons _ a b -> binders a <> binders b
  PatExpr {} -> []
  PatLit {} -> []

-- | The label of a WHEN's lane: the scrutinee is the pattern.
laneLabel :: Text -> Text -> Text
laneLabel scrutinee pat = scrutinee <> " is " <> pat

-- | The label of an OTHERWISE's lane.
otherwiseLabel :: Text -> [Text] -> Text
otherwiseLabel scrutinee = \ case
  [] -> scrutinee <> " is none of the above"
  cs -> scrutinee <> " is " <> Text.intercalate " or " cs

------------------------------------------------------
-- Uniques
------------------------------------------------------

-- | The unique of an atom the ladder makes up (a lane, or a leaf that is no
-- name), from its fresh id: counted from a billion, above any unique the type
-- checker hands out, so that it is never taken for an input's.
syntheticUnique :: Int -> Int
syntheticUnique n = 1000000000 + n
