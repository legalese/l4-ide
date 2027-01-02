{-# LANGUAGE ViewPatterns, PatternSynonyms #-}
-- | Ladder diagram visualization for WASM.
--
-- This module provides a simplified version of the ladder visualization
-- for use in WASM builds. It converts L4 DECIDE rules into a format
-- suitable for rendering as ladder diagrams.
--
-- @since 0.1
module L4.Viz.Ladder
  ( -- * Main entry points
    visualize
  , visualizeByName
  , visualizeByNameWithState
  , visualizeByNameWithCases
  , visualizeByNameWithStateAndCases
  , findDecideByName
  , findAllVisualizableDecides
  , VisualizableDecide(..)
  , VizError(..)
  , prettyPrintVizError
    -- * Viz state (for query planning)
  , VizState(..)
  , InputRef(..)
  , getAtomDeps
  , getAtomInputRefs
  , getLeafKeys
  , getRefusingAtoms
    -- * Utilities (shared with LSP)
  , collectTypicallyDefaults
  , seamLabel
  , memberPhrase
  , decideHead
  ) where

import Base
import qualified Base.Text as Text
import Data.IntMap.Lazy (IntMap)
import qualified Data.IntMap.Lazy as Map
import Data.IntSet (IntSet)
import qualified Data.IntSet as IntSet

import qualified Data.Set as Set
import qualified Data.Map as DMap
import qualified Data.List.NonEmpty as NE
import qualified Data.List as List
import Optics.State.Operators ((<%=), (%=))
import Optics
import Control.Monad.Extra (unlessM)

import qualified L4.TypeCheck as TC
import L4.Annotation
import L4.Parser.SrcSpan (SrcRange(..), SrcPos(..))
import L4.Syntax
import L4.Print (prettyLayout)
import L4.ExactPrint (exactprint)
import L4.Lexer (PosToken (..), TokenType (TIdentifiers))
import qualified L4.Transform as Transform (simplify, positionalCall, inlineLetsForViz, writtenAsClauses, holdsGeneratedNodes, clauseGroupLadderBudget, letInliningNodeBudget)
import L4.Desugar
import qualified L4.Export as Export
import qualified L4.Refusal as Refusal
import L4.Viz.VizExpr (RenderAsLadderInfo(..), VersionedDocId(..), FunDecl(..), IRExpr, InertContext(..), ID(..), UBoolValue(..))
import qualified L4.Viz.VizExpr as VizExpr
import L4.Viz.GuardedRows (guardedToLadder, hasEffectfulNode, GuardedRows (..))
import L4.Viz.MissingCases (MissingCases, guardedRows, labelled, noMissingCases)
import L4.Viz.AtomKey (KeyEnv, mkKeyEnv, termKey, atomIdOfKey, withTypeExpander, withLocalsInScope, isEffectful, fieldReads)

------------------------------------------------------
-- Errors
------------------------------------------------------

data VizError
  = InvalidProgramNoDecidesFound
  | InvalidDecideMustHaveBoolRetType
  | ClauseGroupTooLarge Int
    -- ^ a rule written as DECIDE clauses whose ladder has more nodes than this
  | ClauseGroupTooLong Int
    -- ^ a rule written as DECIDE clauses that, written out as the CONSIDER it
    -- stands for, has more expression nodes than this
    -- ('L4.Transform.letInliningNodeBudget')
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

prettyPrintVizError :: VizError -> Text
prettyPrintVizError = \case
  InvalidProgramNoDecidesFound ->
    "The program isn't the right sort for visualization: there are no DECIDE rules that can be visualized."
  InvalidDecideMustHaveBoolRetType ->
    "Can only visualize, as a ladder diagram, a DECIDE that returns a boolean."
  ClauseGroupTooLarge budget ->
    "These clauses would draw a ladder of more than " <> Text.pack (show budget) <> " boxes, too many to show. Split the rule into smaller groups of clauses, or into named sub-rules."
  ClauseGroupTooLong budget ->
    "These clauses are too long to draw: written out as the CONSIDER they stand for, they come to more than " <> Text.pack (show budget) <> " parts. Split the rule into smaller groups of clauses, or into named sub-rules."

------------------------------------------------------
-- Monad
------------------------------------------------------

newtype Viz a = MkViz { getViz :: VizEnv -> VizState -> (Either VizError a, VizState) }
  deriving
    (Functor, Applicative, Monad, MonadState VizState, MonadError VizError, MonadReader VizEnv)
    via ReaderT VizEnv (ExceptT VizError (State VizState))

newtype VizEnv = MkVizEnv { localDecls :: [LocalDecl Resolved] }

data VizState = MkVizState
  { moduleUri      :: !NormalizedUri
  , module'        :: !(Module Resolved)
  , substitution   :: !TC.Substitution
  , shouldSimplify :: !Bool
  , maxId          :: !ID
  , functionName   :: !Text
  , defsForInlining :: IntMap (Expr Resolved)
  , atomDeps       :: IntMap IntSet
  , atomInputRefs  :: IntMap (Set InputRef)
  , typicallyDefaults :: IntMap Bool
    -- ^ Unique.unique -> the binder's BOOLEAN @TYPICALLY@ default, for the atoms
    -- that refer to a GIVEN param or module ASSUME. Numeric/string defaults are
    -- deliberately excluded (a numeric default is not a probability over a
    -- derived comparison). Consumed as a per-atom prior for question ordering
    -- and as tentative-render provenance.
  , keyEnv :: KeyEnv
    -- ^ What names a leaf's term (R3, "L4.Viz.AtomKey"). Lazy: a pass that never
    -- forces an atomId never walks the module.
  , leafKeys :: IntMap Text
    -- ^ Leaf id -> the C1 key of its term. The query plan names its atoms from
    -- these, so the diagram and the plan cannot disagree (smucclaw/l4-ide#935).
  , freshLeaves :: !Int
    -- ^ How many leaves keyed apart per occurrence ('keyLeaf') so far.
  , refusingDefs :: Refusal.AlwaysRefusing
    -- ^ The module's definitions that always refuse ("L4.Refusal"). Lazy: a
    -- pass that names no definition never computes it.
  , refusingAtoms :: IntMap Text
    -- ^ Leaf id -> the reason it refuses with, for a leaf evaluation can only
    -- ever refuse at: a @REFUSE@, or a bare reference to a definition that
    -- always refuses. The query plan never asks one (R7).
  , missingCases :: MissingCases
    -- ^ The cases the checker found missing from the module's CONSIDERs, each drawn
    -- as a leaf that refuses ("L4.Viz.MissingCases"). Empty unless the caller gave
    -- them ('visualizeByNameWithCases').
  }
  deriving stock (Generic)

data InputRef = MkInputRef
  { rootUnique :: !Int
  , path       :: ![Text]
  }
  deriving stock (Eq, Ord, Show, Generic)

mkInitialState :: MissingCases -> NormalizedUri -> Module Resolved -> TC.Substitution -> Bool -> VizState
mkInitialState cases uri mod' subst simp = MkVizState
  { moduleUri = uri
  , module' = mod'
  , substitution = subst
  , shouldSimplify = simp
  , maxId = MkID 0
  , functionName = ""
  , defsForInlining = Map.empty
  , atomDeps = Map.empty
  , atomInputRefs = Map.empty
  , typicallyDefaults = Map.empty
  , keyEnv = withTypeExpander (TC.applyFinalSubstitution subst uri) (mkKeyEnv mod')
  , leafKeys = Map.empty
  , freshLeaves = 0
  , refusingDefs = Refusal.alwaysRefusing mod'
  , refusingAtoms = Map.empty
  , missingCases = cases
  }

------------------------------------------------------
-- Monad operations
------------------------------------------------------

getFresh :: Viz ID
getFresh = #maxId <%= \(MkID n) -> MkID (n + 1)

getShouldSimplify :: Viz Bool
getShouldSimplify = use #shouldSimplify

getSubstitution :: Viz TC.Substitution
getSubstitution = use #substitution

getModuleUri :: Viz NormalizedUri
getModuleUri = use #moduleUri

getLocalDecls :: Viz [LocalDecl Resolved]
getLocalDecls = asks (.localDecls)

withLocalDecls :: [LocalDecl Resolved] -> Viz a -> Viz a
withLocalDecls newDecls = local (\env -> env { localDecls = newDecls <> env.localDecls })

getExpandedType :: Type' Resolved -> Viz (Type' Resolved)
getExpandedType ty = do
  subst <- getSubstitution
  uri <- getModuleUri
  pure $ TC.applyFinalSubstitution subst uri ty

recordAtomInputRefs :: Int -> Set InputRef -> Viz ()
recordAtomInputRefs uniq refs = do
  #atomDeps %= Map.insertWith (<>) uniq (IntSet.fromList (map (.rootUnique) (Set.toList refs)))
  #atomInputRefs %= Map.insertWith (<>) uniq refs

lookupLocalDecideBody :: Int -> Viz (Maybe (Expr Resolved))
lookupLocalDecideBody target = do
  localDecls <- getLocalDecls
  pure $ listToMaybe $ flip mapMaybe localDecls $ \case
    LocalDecide _ (MkDecide _ _ (MkAppForm _ n _ _) body) ->
      if (getUnique n).unique == target then Just body else Nothing
    _ -> Nothing

collectDefsForInlining :: Viz (IntMap (Expr Resolved))
collectDefsForInlining = do
  mod' <- use #module'
  uri <- getModuleUri
  pure $ toMap (foldTopLevelDecides (tryExtractDef uri) mod')
  where
    tryExtractDef :: NormalizedUri -> Decide Resolved -> [(L4.Syntax.Unique, Expr Resolved)]
    tryExtractDef uri = foldDecides $ \case
      DefForInlining uri' uniq' definiens | uri == uri' -> [(uniq', definiens)]
      _ -> []

    toMap :: [(L4.Syntax.Unique, Expr Resolved)] -> IntMap (Expr Resolved)
    toMap = Map.fromList . map (\(MkUnique _ k _, v) -> (k, v))

hasDefForInlining :: L4.Syntax.Unique -> Viz Bool
hasDefForInlining (MkUnique _ uniq uniqUri) = do
  uri <- getModuleUri
  defsForInlining <- use #defsForInlining
  pure $ uniqUri == uri && Map.member uniq defsForInlining

------------------------------------------------------
-- Main entry point
------------------------------------------------------

-- | Information about a visualizable DECIDE rule.
data VisualizableDecide = MkVisualizableDecide
  { vdName     :: !Text       -- ^ The function name
  , vdStartLine :: !Int       -- ^ 1-indexed start line
  , vdStartCol  :: !Int       -- ^ 1-indexed start column
  }
  deriving stock (Eq, Show, Generic)

-- | Visualize a module by finding the first visualizable DECIDE.
-- Returns the RenderAsLadderInfo or an error.
visualize :: NormalizedUri -> Text -> Int -> Module Resolved -> TC.Substitution -> Bool -> Either VizError RenderAsLadderInfo
visualize uri uriText version mod' subst simplify =
  case findVisualizableDecide mod' of
    Nothing -> Left InvalidProgramNoDecidesFound
    Just decide -> fmap fst $ visualizeDecideWithState noMissingCases uri uriText version mod' subst simplify decide

-- | Visualize a specific DECIDE by function name.
-- Returns Nothing if the function is not found or not visualizable.
visualizeByName :: NormalizedUri -> Text -> Int -> Module Resolved -> TC.Substitution -> Bool -> Text -> Either VizError RenderAsLadderInfo
visualizeByName uri uriText version mod' subst simplify targetName =
  fmap fst $ visualizeByNameWithState uri uriText version mod' subst simplify targetName

-- | Like 'visualizeByName' but also returns the 'VizState'
-- (needed for query plan computation).
visualizeByNameWithState :: NormalizedUri -> Text -> Int -> Module Resolved -> TC.Substitution -> Bool -> Text -> Either VizError (RenderAsLadderInfo, VizState)
visualizeByNameWithState = visualizeByNameWithStateAndCases noMissingCases

-- | 'visualizeByName' with the cases the checker found missing from the module's
-- CONSIDERs ('L4.Viz.MissingCases.missingCasesFrom' of its findings): each is a box
-- that refuses. Without them such a rule is FALSE in the drawing where evaluation
-- stops. The web editor draws and plans with them.
visualizeByNameWithCases :: MissingCases -> NormalizedUri -> Text -> Int -> Module Resolved -> TC.Substitution -> Bool -> Text -> Either VizError RenderAsLadderInfo
visualizeByNameWithCases cases uri uriText version mod' subst simplify targetName =
  fmap fst $ visualizeByNameWithStateAndCases cases uri uriText version mod' subst simplify targetName

-- | Like 'visualizeByNameWithCases' but also returns the 'VizState'.
visualizeByNameWithStateAndCases :: MissingCases -> NormalizedUri -> Text -> Int -> Module Resolved -> TC.Substitution -> Bool -> Text -> Either VizError (RenderAsLadderInfo, VizState)
visualizeByNameWithStateAndCases cases uri uriText version mod' subst simplify targetName =
  case findDecideByName mod' targetName of
    Nothing -> Left InvalidProgramNoDecidesFound
    Just decide -> visualizeDecideWithState cases uri uriText version mod' subst simplify decide

-- | Internal: visualize a specific Decide, returning both the info and state.
visualizeDecideWithState :: MissingCases -> NormalizedUri -> Text -> Int -> Module Resolved -> TC.Substitution -> Bool -> Decide Resolved -> Either VizError (RenderAsLadderInfo, VizState)
visualizeDecideWithState cases uri uriText version mod' subst simplify decide =
  let initialEnv = MkVizEnv { localDecls = [] }
      initialState = mkInitialState cases uri mod' subst simplify
      verDocId = MkVersionedDocId uriText version
      (result, finalState) = (vizProgram verDocId decide).getViz initialEnv initialState
  in fmap (, finalState) result

-- | Get atom dependency map from VizState.
getAtomDeps :: VizState -> IntMap IntSet
getAtomDeps = (.atomDeps)

-- | Get atom input references from VizState.
getAtomInputRefs :: VizState -> IntMap (Set InputRef)
getAtomInputRefs = (.atomInputRefs)

-- | The C1 key of every leaf's term, by leaf id ('L4.Viz.AtomKey').
getLeafKeys :: VizState -> IntMap Text
getLeafKeys = (.leafKeys)

-- | The leaves evaluation can only refuse at, by leaf id, with the reason each
-- refuses with (see 'refusingAtoms').
getRefusingAtoms :: VizState -> IntMap Text
getRefusingAtoms = (.refusingAtoms)

-- | Find all DECIDE rules that can be visualized.
-- Rather than just checking types, we try to visualize each DECIDE
-- and only include those that succeed. This matches the native LSP behavior
-- and is more robust for edge cases.
findAllVisualizableDecides :: NormalizedUri -> Module Resolved -> TC.Substitution -> [VisualizableDecide]
findAllVisualizableDecides uri mod' subst =
  foldTopLevelDecides (tryVisualize uri subst) mod'
  where
    tryVisualize :: NormalizedUri -> TC.Substitution -> Decide Resolved -> [VisualizableDecide]
    tryVisualize nuri sub d@(MkDecide _ _ (MkAppForm _ funResolved _ _) _body) =
      -- Try to actually visualize the decide - if it succeeds, it's visualizable
      let initialEnv = MkVizEnv { localDecls = [] }
          initialState = mkInitialState noMissingCases nuri mod' sub False  -- simplify=False for checking
          dummyVerDocId = MkVersionedDocId "" 0  -- Doesn't matter for checking
          (result, _) = (vizProgram dummyVerDocId d).getViz initialEnv initialState
      in case result of
        Right _ ->
          -- Visualization succeeded - include this decide
          case rangeOf d of
            Just (MkSrcRange (MkSrcPos startLine startCol) _ _ _) ->
              [MkVisualizableDecide
                { vdName = prettyLayout (getActual funResolved)
                , vdStartLine = startLine
                , vdStartCol = startCol
                }]
            Nothing -> []
        Left _ ->
          -- Visualization failed (e.g., non-boolean type) - skip
          []

-- | Find the first DECIDE with a boolean return type.
findVisualizableDecide :: Module Resolved -> Maybe (Decide Resolved)
findVisualizableDecide mod' =
  listToMaybe $ foldTopLevelDecides selectBoolDecide mod'
  where
    selectBoolDecide :: Decide Resolved -> [Decide Resolved]
    selectBoolDecide d@(MkDecide anno _ _ _body) =
      case anno.extra.resolvedInfo of
        Just (TypeInfo ty _) | isBoolTypeSimple ty -> [d]
        _ -> []

    isBoolTypeSimple :: Type' Resolved -> Bool
    isBoolTypeSimple (TyApp _ (Ref _ uniq _) []) = uniq == TC.booleanUnique
    isBoolTypeSimple _ = False

-- | Find a DECIDE by its function name.
-- Note: Does not filter by type - the visualization will validate
-- that the return type is boolean and fail with an appropriate error if not.
findDecideByName :: Module Resolved -> Text -> Maybe (Decide Resolved)
findDecideByName mod' targetName =
  listToMaybe $ foldTopLevelDecides matchByName mod'
  where
    matchByName :: Decide Resolved -> [Decide Resolved]
    matchByName d@(MkDecide _ _ (MkAppForm _ funResolved _ _) _body) =
      let funName = prettyLayout (getActual funResolved)
      in [d | funName == targetName]

------------------------------------------------------
-- Visualization
------------------------------------------------------

vizProgram :: VersionedDocId -> Decide Resolved -> Viz RenderAsLadderInfo
vizProgram verDocId decide = MkRenderAsLadderInfo verDocId <$> translateDecide decide

translateDecide :: Decide Resolved -> Viz FunDecl
translateDecide asWritten@(MkDecide _ (MkTypeSig _ givenSig _) (MkAppForm _ funResolved appArgs _) body0) = do
  -- Asked before anything is read through: a rule that returns a number is not
  -- too large to draw, it is not a ladder at all.
  unlessM (hasBooleanType (getAnno body0)) $
    throwError InvalidDecideMustHaveBoolRetType
  -- A rule written as DECIDE clauses is drawn as the CONSIDER it stands for.
  -- Whether it was is read off the rule as written, not off its body: a rule
  -- written by hand that has a call to a clause group unfolded into it (the
  -- IDE's l4/inlineExprs) is still a rule written by hand.
  let isClauseGroup = Transform.writtenAsClauses asWritten
      -- The limits below guard the reading through, so they apply to a group
      -- that has something to read through. One whose first clause names each
      -- input as the GIVEN does (or is @_@) has nothing: its body is that
      -- clause's result, and it is drawn as a rule written without clauses is,
      -- whatever its size. A first clause that gives an input a new name is a
      -- test the desugarer generates, so that group is read through.
      readsThrough = isClauseGroup && Transform.holdsGeneratedNodes body0
  body <- case Transform.inlineLetsForViz body0 of
    Right inlined -> pure inlined
    -- Too big to read through. Clauses are refused, for a plan of any size
    -- they would be drawn as one leaf that asks nothing. Anything else is
    -- drawn as written: a LET the drafter wrote is never read through.
    Left _ | readsThrough -> throwError (ClauseGroupTooLong Transform.letInliningNodeBudget)
           | otherwise    -> pure body0

  let funName = mkPrettyVizName funResolved
  assign #functionName funName.label
  assign #defsForInlining =<< collectDefsForInlining
  mod' <- use #module'
  -- A bare reference to a name is keyed by the name's unique; every other leaf
  -- by a fresh id from 'getFresh'. Starting the fresh ids above every unique in
  -- the rule keeps the two ranges apart, so a fresh id cannot equal a name's
  -- unique and merge two different propositions into one variable
  -- (smucclaw/l4-ide#991). Mirrors 'LSP.L4.Viz.Ladder.translateDecide'.
  assign #maxId (MkID (maximum (0 : [u.unique | u <- toListOf (gplate @Unique) body])))
  assign #typicallyDefaults (collectTypicallyDefaults givenSig mod')
  shouldSimplify <- getShouldSimplify
  vid <- getFresh
  vizBody <- translateExpr shouldSimplify (carameliseExpr body)
  -- The ladder of a rule written as clauses can be far larger than the clauses
  -- (see 'Transform.clauseGroupLadderBudget'), and the plan far larger still.
  -- A rule that was not written as clauses, or whose first clause names each
  -- input as the GIVEN does (or is @_@), is drawn as it always was.
  when (readsThrough && VizExpr.irExceeds Transform.clauseGroupLadderBudget vizBody) $
    throwError (ClauseGroupTooLarge Transform.clauseGroupLadderBudget)
  refusing <- use #refusingAtoms
  pure $ MkFunDecl vid funName (paramNamesFromGivens givenSig appArgs) vizBody (VizExpr.refusalsIn vizBody refusing)
  where
    paramNamesFromGivens :: GivenSig Resolved -> [Resolved] -> [VizExpr.Name]
    paramNamesFromGivens (MkGivenSig _ optionallyTypedNames) args =
      let fromGivens = mkPrettyVizName . getResolved <$> optionallyTypedNames
          fromAppArgs = mkPrettyVizName <$> args
      in Map.elems $ Map.fromList [(p.unique, p) | p <- fromGivens <> fromAppArgs]

    getResolved :: OptionallyTypedName Resolved -> Resolved
    getResolved (MkOptionallyTypedName _ paramName _ _) = paramName

-- | Collect BOOLEAN @TYPICALLY@ defaults from a DECIDE's GIVEN params and the
-- module's ASSUME declarations, keyed by @Unique.unique@. Only boolean binders
-- contribute: a numeric/string default says nothing about the probability of a
-- derived comparison, so it is intentionally dropped here (question-ordering
-- spec §4 wrinkle).
collectTypicallyDefaults :: GivenSig Resolved -> Module Resolved -> IntMap Bool
collectTypicallyDefaults (MkGivenSig _ names) mod' =
  Map.fromList $
    [ ((getUnique r).unique, b)
    | MkOptionallyTypedName _ r _ (Just tExpr) <- names
    , Just b <- [typicallyToBool tExpr]
    ]
    <>
    [ (u.unique, b)
    | (u, MkAssume _ _ _ _ (Just tExpr)) <- DMap.toList (Export.assumesFromModule mod')
    , Just b <- [typicallyToBool tExpr]
    ]

-- | Interpret a @TYPICALLY@ default expression as a boolean, iff it is exactly
-- @TRUE@ or @FALSE@. Anything else (numbers, strings, computed expressions)
-- yields 'Nothing'. Mirrors the boolean case of 'L4.FunctionSchema.typicallyToJson'.
typicallyToBool :: Expr Resolved -> Maybe Bool
typicallyToBool = \case
  App _ r []
    | getUnique r == TC.trueUnique  -> Just True
    | getUnique r == TC.falseUnique -> Just False
  _ -> Nothing

-- | The seam SURVIVES simplification (ladder DESIGN §25a).
--
-- 'Transform.simplify' is classical: its job is to reach CNF, and the very first
-- thing CNF does is rewrite @P IMPLIES Q@ into @NOT P OR Q@. That is
-- truth-functionally perfect and shape-destroying — it discards the scope /
-- requirement split, which is the first thing a lawyer asks of a rule ("does this
-- bite me?", then "so what must be true?"), and it leaves the picture unable to
-- tell a window the rule never reached (N/A) from one that complies. Both satisfy
-- @NOT P OR Q@.
--
-- So we peel the top-level implication off FIRST, simplify each side ON ITS OWN
-- (inside a panel, NNF/CNF is a genuine readability win), and keep the connective
-- between them.
translateExpr :: Bool -> Expr Resolved -> Viz IRExpr
translateExpr shouldSimplify = top
  where
    top :: Expr Resolved -> Viz IRExpr
    top = \case
      -- A DECIDE's WHERE block wraps the implication, so peel it before looking.
      Where _ e ds -> withLocalDecls ds (top e)
      Implies ann p q -> do
        vid <- getFresh
        VizExpr.Implies vid <$> side p <*> side q <*> pure (seamLabel ann)
      e -> side e

    side :: Expr Resolved -> Viz IRExpr
    side e = go (if shouldSimplify then Transform.simplify e else e)

    go :: Expr Resolved -> Viz IRExpr
    go e = case e of
      Not _ negand -> do
        vid <- getFresh
        VizExpr.Not vid <$> go negand

      -- A NESTED implication. The two-sink form is top-level only (v1): an
      -- implication buried inside a conjunction has nowhere to hang its lamps.
      -- Fall back to the classical reading — which is still far better than the
      -- old behaviour, where this fell through to 'leafFromExpr' and the entire
      -- implication was swallowed into a single opaque box.
      Implies _ p q -> do
        orId <- getFresh
        notId <- getFresh
        p' <- go p
        q' <- go q
        pure $ VizExpr.Or orId [VizExpr.negateIR notId p', q']

      And {} -> do
        vid <- getFresh
        VizExpr.And vid <$> traverse go (scanAnd e)

      Or {} -> do
        vid <- getFresh
        VizExpr.Or vid <$> traverse go (scanOr e)

      Where _ e' ds ->
        withLocalDecls ds $ go e'

      Inert _ txt coreCtx -> do
        vid <- getFresh
        let inertCtx = case coreCtx of
              InertCtxAnd  -> InertAnd
              InertCtxOr   -> InertOr
              InertCtxNone -> InertAnd
        pure $ VizExpr.InertE vid txt inertCtx

      -- A refusal is drawn as an ordinary leaf, labelled with its own source
      -- (@REFUSE "…"@) so the picture says what it is. Explicit above the
      -- wildcard because the wildcard would first try 'guardedRows' on
      -- it, and a refusal is not ladder STRUCTURE — it is a terminal. The answer
      -- put in for a missing case is one too, labelled with its sentence.
      Refuse _ msg -> leafFromExpr e >>= refusingLeaf (Just (Refusal.refusalMessage msg)) . labelled e

      App _ resolved [] -> do
        vid <- getFresh
        thisModule <- use (#module' % to (\(MkModule _ uri _) -> uri))
        let vname = mkPrettyVizName resolved
        case getUnique resolved of
          u | u == TC.trueUnique  -> pure $ VizExpr.TrueE vid vname
            | u == TC.falseUnique -> pure $ VizExpr.FalseE vid vname
            -- A name from ANOTHER module cannot be keyed by its unique's Int:
            -- every module numbers its own names from the same start, so an
            -- imported name can share an Int with one of this module's, and the
            -- planner would read the two as ONE variable. Such a leaf gets a fresh
            -- id like any compound leaf. Mirrors 'LSP.L4.Viz.Ladder', but for one
            -- thing: this drawing is given its own module only, so an imported
            -- name that always refuses (@TBD@) is not marked as one here.
            | u.moduleUri /= thisModule -> leafFromExpr e
          _ -> varLeaf vid vname resolved

      App appAnno _fnResolved args -> call e appAnno args

      -- A call with named arguments that 'Transform.positionalCall' reads is
      -- drawn as that call, its arguments in the order written. Mirrors
      -- 'LSP.L4.Viz.Ladder' (smucclaw/l4-ide#1033).
      AppNamed appAnno _fnResolved nes _
        | isJust (Transform.positionalCall e) -> call e appAnno [x | MkNamedExpr _ _ x <- nes]

      -- A first-match guarded chain over BOOLEAN bodies -- @IF-THEN-ELSE@, @BRANCH@,
      -- @CONSIDER@ -- is ladder structure, not a leaf. See "L4.Viz.GuardedRows".
      -- Every bail-out lands on 'leafFromExpr', i.e. the pre-existing behaviour.
      -- A case that a CONSIDER misses is a row of its own, if the caller gave them
      -- ('missingCases').
      _ -> do
        isBool <- hasBooleanType (getAnno e)
        cases <- use #missingCases
        case guardedRows cases e of
          Just rows
            | isBool
            , not (any (hasEffectfulNode . fst) rows.grRows) ->
                guardedToLadder getFresh go rows
          _ -> leafFromExpr e

    -- A call @e@, whose arguments in the order they are drawn are @args@: a box
    -- over its arguments when the call and every argument are BOOLEAN, otherwise
    -- a leaf.
    call :: Expr Resolved -> Anno -> [Expr Resolved] -> Viz IRExpr
    call e appAnno args = do
        fnOfAppIsFnFromBooleansToBoolean <- and <$> traverse hasBooleanType (appAnno : map getAnno args)
        if fnOfAppIsFnFromBooleansToBoolean
          then do
            vid <- getFresh
            let uniq = vid.id
                label = prettyLayout e
                vname = VizExpr.MkName uniq label
            refs <- freeInputRefsExpanded Set.empty e
            recordAtomInputRefs uniq refs
            atomId <- keyLeaf uniq e
            VizExpr.App vid vname <$> traverse go args <*> pure atomId <*> pure Nothing
          else
            leafFromExpr e

-- | How the seam is labelled in the picture (DESIGN §25e).
--
-- The ambition was §17's argument applied to the operator: keep the connective as the
-- DRAFTER wrote it, since L4 spells the constitutive conditional two ways — the
-- keyword @IMPLIES@ and the symbol @=>@. That turns out to be unrecoverable here, and
-- the reason is worth recording rather than rediscovering.
--
-- The typechecker DESUGARS every binary operator into a function application
-- ('L4.TypeCheck.desugarBinOpToFunction' at the @Implies@ case), and its
-- @annoNoFunName@ rebuilds the annotation as two bare holes — dropping the concrete
-- syntax node that held the operator token. The desugared @App@ is later RESUGARED
-- back into an 'Implies', so the visualiser does get a real implication node; but its
-- annotation carries no tokens at all, and the original spelling is simply gone by
-- then. Recovering it would mean preserving concrete syntax across binop desugaring —
-- a change to every operator in the language, for a purely cosmetic difference between
-- two spellings of ONE operator. Not worth it: printing @=>@ as @IMPLIES@ is of a kind
-- with printing @>=@ as @≥@, and says nothing the source did not.
--
-- Note what is NOT here, and could not be: @MUST@. There is no constitutive @MUST@ in
-- L4 — @MUST@ is the regulative deontic keyword (@PARTY p MUST …@), and a regulative
-- rule's consequent is a whole transition system, not a coil (§25.5). The ladder does
-- not draw those, so a @MUST@ on this seam would be a register the source never used.
--
-- The wire field stays free-form, so a hand-authored scene (or a future NLG annotation
-- carrying the statute's own words) can still override it.
seamLabel :: Anno -> Text
seamLabel _ann = "IMPLIES"

scanAnd :: Expr Resolved -> [Expr Resolved]
scanAnd (And _ e1 e2) = scanAnd e1 <> scanAnd e2
scanAnd e = [e]

scanOr :: Expr Resolved -> [Expr Resolved]
scanOr (Or _ e1 e2) = scanOr e1 <> scanOr e2
scanOr e = [e]

------------------------------------------------------
-- Leaf makers
------------------------------------------------------

varLeaf :: ID -> VizExpr.Name -> Resolved -> Viz IRExpr
varLeaf vid vname resolved = do
  canInline <- case resolved of
    Ref _ uniq _ -> hasDefForInlining uniq
    Def uniq _ -> hasDefForInlining uniq
    _ -> pure False
  let target = (getUnique resolved).unique
  refs <- lookupLocalDecideBody target >>= \case
    Nothing -> pure (Set.singleton (MkInputRef vname.unique []))
    Just body -> freeInputRefsExpanded (Set.singleton vname.unique) body
  recordAtomInputRefs vname.unique refs
  atomId <- keyLeaf vname.unique (App emptyAnno resolved [])
  defaults <- use #typicallyDefaults
  let mTypically = Map.lookup (getUnique resolved).unique defaults
  -- A rule of no inputs that always refuses is not a question: evaluation takes
  -- no answer for it, it forces the rule (R7). One that refuses on only some
  -- paths stays a question. Mirrors 'LSP.L4.Viz.Ladder.varLeaf'.
  refusing <- use #refusingDefs
  refusingLeaf (DMap.lookup (getUnique resolved) refusing) $
    VizExpr.UBoolVar vid vname UnknownV canInline atomId mTypically Nothing Nothing

-- | Record a leaf as one evaluation can only refuse at, with the reason, if it
-- has one.
refusingLeaf :: Maybe Text -> IRExpr -> Viz IRExpr
refusingLeaf reason leaf = do
  case (reason, leaf) of
    (Just r, VizExpr.UBoolVar _ nm _ _ _ _ _ _) -> #refusingAtoms %= Map.insert nm.unique r
    _ -> pure ()
  pure leaf

-- | A DECIDE's head as written, its arguments in place (@a `is before` b@),
-- on one line; 'Nothing' when it cannot be read back.
--
-- The type checker puts a mixfix head's name first and its arguments after
-- it, so the head is printed word by word, each word where the source has it.
-- An input the head does not write (only the GIVEN names it) follows the
-- name as a call would give it: @`is eligible` OF applicant@.
decideHead :: AppForm Resolved -> Maybe Text
decideHead form@(MkAppForm _ _ ns _) =
  headWith form [maybe (mkPrettyVizName r).label snd (writtenAt r) | r <- ns]

-- | The head of the rule, as 'decideHead' reads it back, with these texts in
-- its parameters' places. A head that writes its inputs after OF
-- (@`may borrow` OF member@) keeps the OF.
headWith :: AppForm Resolved -> [Text] -> Maybe Text
headWith form@(MkAppForm _ n ns _) texts = do
  guard (length texts == length ns)
  nameWords <- writtenWords n
  let name = Text.unwords (map snd nameWords)
      args = zip (map writtenAt ns) texts
      inPlace = nameWords <> [(pos, t) | (Just (pos, _), t) <- args]
      written = [t | (Just _, t) <- args]
      unwritten = [t | (Nothing, t) <- args]
      shown = Text.unwords (map snd (List.sortOn fst inPlace))
      withOf = maybe False ((Text.isPrefixOf (name <> " OF ")) . snd) (writtenAt form)
  pure $ case () of
    _ | withOf -> name <> " OF " <> Text.intercalate ", " (written <> unwritten)
      | null unwritten -> shown
      | otherwise -> shown <> " OF " <> Text.intercalate ", " unwritten

-- | Each word of a name where the source has it, and its text. A mixfix
-- rule's name is all its keywords, the first visible and the others hidden
-- ('L4.TypeCheck.namedByKeywordNames'), so that a head reads back with its
-- inputs between them: @a `scaled` b `shifted` c@.
writtenWords :: Resolved -> Maybe [(SrcPos, Text)]
writtenWords r = case wordGroups (getAnno n).payload of
  [_] -> pure <$> writtenAt r
  groups -> traverse (\ g -> writtenAt (overAnno (set #payload (map visible g)) n)) groups
  where
    n = getActual r
    -- A new word at each cluster of a name's token; anything else (an
    -- annotation of the word) goes with the word before it.
    wordGroups = List.groupBy (\ _ el -> not (isWord el))
    isWord = \ case
      AnnoCsn _ c -> not (null c.payload.tokens) && all (isName . (.payload)) c.payload.tokens
      AnnoHole _ -> False
    isName = \ case
      TIdentifiers _ -> True
      _ -> False
    visible = \ case
      AnnoCsn rng c -> AnnoCsn rng (set (#payload % #visibility) Visible c)
      el -> el

-- | Where the source has this, and its text on one line; 'Nothing' when it
-- cannot be read back, or has a comment in it ('commentOpeners'): the text of
-- a node of two lines with a comment in it, put on one line, would read as
-- half commented out. A string with one of the openers in it (@"http://x"@)
-- is declined too, and its callers say it as the printer prints it, which is
-- the same words.
writtenAt :: (HasSrcRange a, ToConcreteNodes PosToken a) => a -> Maybe (SrcPos, Text)
writtenAt x = do
  range <- rangeOf x
  t <- either (const Nothing) Just (exactprint x)
  guard (not (any (`Text.isInfixOf` t) commentOpeners))
  let ws = Text.words t
  guard (not (null ws))
  pure (range.start, Text.unwords ws)

-- | What opens a comment, as the lexer reads one ('L4.Lexer.lineComment',
-- 'L4.Lexer.blockComment'): a line comment of either form, and a block comment
-- of either, which nest.
commentOpeners :: [Text]
commentOpeners = ["--", "//", "{-", "/*"]

-- | A call of the prelude's @elem@ (or @is in@, for a set: its list is then
-- the set as written, never items) as the phrase it reads, for the box that
-- stands for the call ('VizExpr.MemberPhrase'): its first argument as
-- written, the prelude's words for it, and its second argument as written: a
-- list written out in the call, or in the definition of the name it is given,
-- as its items; anything else (an input, a field, a list worked out) as it is
-- written. The lookup gives the body of a rule of no parameters, which is where a
-- name is defined as a list. 'Nothing' for any other call. The prelude's @elem@ is the rule
-- named @elem@ whose unique is in a module whose file is called @prelude.l4@
-- (as 'L4.Nlg.daydateLiteral' knows daydate's): a rule called @elem@ in
-- another file is not it. A file of the user's own called @prelude.l4@ passes
-- the same test, so an @elem@ in one is read as the prelude's (the same
-- limit as daydate's and as @fromPrelude@ in "L4.Export.Document").
memberPhrase :: (L4.Syntax.Unique -> Maybe (Expr Resolved)) -> Expr Resolved -> Maybe VizExpr.MemberPhrase
memberPhrase definition = \case
  App _ f [x, l] | preludeElem f ->
    let (list, items) = case l of
          List _ es@(_ : _) -> (Nothing, Just (map asWritten es))
          App _ (Ref _ u _) []
            | Just body <- definition u
            , List _ es@(_ : _) <- body -> (Just (asWritten l), Just (map asWritten es))
          _ -> (Just (asWritten l), Nothing)
    in Just (VizExpr.MkMemberPhrase {member = asWritten x, words = elemWords, list, items})
  _ -> Nothing
  where
    -- @elem@ and the prelude's @is in@ (set membership) carry the same @\@nlg@,
    -- @%x% is one of %list%@ (prelude.l4, the lines of @elem@ and @is in@).
    preludeElem f =
      "/prelude.l4" `Text.isSuffixOf` (fromNormalizedUri (getUnique f).moduleUri).getUri
        && unqualifiedRawNameToText (rawName (getActual f)) `elem` ["elem", "_ is in _"]
    -- On one line: as the source has it, or, where it cannot be read back (a
    -- comment in it), as it prints. Without the brackets that enclose all of
    -- it, and without the comma that follows an item of a list.
    asWritten a = unbracketed (Text.dropWhileEnd (== ' ') (dropComma (fromMaybe (Text.unwords (Text.words (prettyLayout a))) (source a))))
    -- The source's text, unless part of it stands in another place (an
    -- argument put for a parameter: its rule's operators and brackets hang on
    -- the name that is gone), or it has a comment ('writtenAt'), an annotation
    -- or a ditto.
    source a = do
      (_, t) <- writtenAt a
      whole <- rangeOf a
      let inside r = r.moduleUri == whole.moduleUri && r.start >= whole.start && r.end <= whole.end
      guard (all (maybe False inside . rangeOf) (toListOf (cosmosOf (gplate @(Expr Resolved))) a))
      guard (not (any (`Text.isInfixOf` t) ["@", "^"]))
      pure t
    dropComma t = fromMaybe t (Text.stripSuffix "," t)

-- | A phrase without the brackets that enclose the whole of it: @(a's b)@ is
-- @a's b@, @(a) AND (b)@ is as it is. Names and strings are not looked into.
unbracketed :: Text -> Text
unbracketed t = case Text.stripPrefix "(" t >>= Text.stripSuffix ")" of
  Just inner | balanced inner -> unbracketed (Text.strip inner)
  _ -> t
  where
    balanced :: Text -> Bool
    balanced = go (0 :: Int) Nothing . Text.unpack
    go d quote cs = case (quote, cs) of
      (Nothing, []) -> d == 0
      (Just _, []) -> False
      (Just q, c : rest) -> go d (if c == q then Nothing else quote) rest
      (Nothing, c : rest)
        | c == '"' || c == '`' -> go d (Just c) rest
        | c == '(' -> go (d + 1) Nothing rest
        | c == ')' -> d > 0 && go (d - 1) Nothing rest
        | otherwise -> go d Nothing rest

-- | The words the prelude gives a call of @elem@: its @\@nlg@, on the line
-- @elem x list \@nlg %x% is one of %list%@ of @jl4-core/libraries/prelude.l4@.
-- The annotation is not reachable from a call, the libraries' rules not being
-- among the module's own definitions.
elemWords :: Text
elemWords = "is one of"

leafFromExpr :: Expr Resolved -> Viz IRExpr
leafFromExpr expr = do
  vid <- getFresh
  tempUniqueTODO <- getFresh
  let uniq = tempUniqueTODO.id
  refs <- freeInputRefsExpanded Set.empty expr
  recordAtomInputRefs uniq refs
  atomId <- keyLeaf uniq expr
  let label = prettyLayout expr
  -- A compound leaf is not a bare boolean binder, so it carries no TYPICALLY
  -- prior (question-ordering spec §4: priors come only from boolean binders
  -- whose atom is the binder itself). Bare-var leaves go through 'varLeaf'.
  defs <- use #defsForInlining
  uri <- getModuleUri
  let definition (MkUnique _ k uriOf) = if uriOf == uri then Map.lookup k defs else Nothing
  pure $ VizExpr.UBoolVar vid (VizExpr.MkName uniq label) UnknownV False atomId Nothing Nothing (memberPhrase definition expr)

------------------------------------------------------
-- Name helpers
------------------------------------------------------

mkPrettyVizName :: Resolved -> VizExpr.Name
mkPrettyVizName = mkVizNameWith prettyLayout

mkVizNameWith :: (L4.Syntax.Name -> Text) -> Resolved -> VizExpr.Name
mkVizNameWith printer (getUniqueName -> (MkUnique {unique}, name)) =
  VizExpr.MkName unique (printer name)

------------------------------------------------------
-- Free variable tracking
------------------------------------------------------

freeInputRefsExpanded :: Set Int -> Expr Resolved -> Viz (Set InputRef)
freeInputRefsExpanded visited expr = do
  expanded <- traverse expandOne (Set.toList (freeInputRefs expr))
  pure (Set.unions expanded)
  where
    expandOne :: InputRef -> Viz (Set InputRef)
    expandOne r =
      case r.path of
        _ : _ -> pure (Set.singleton r)
        [] ->
          if Set.member r.rootUnique visited
            then pure (Set.singleton r)
            else do
              lookupLocalDecideBody r.rootUnique >>= \case
                Nothing -> pure (Set.singleton r)
                Just body -> freeInputRefsExpanded (Set.insert r.rootUnique visited) body

-- | The inputs a leaf reads. A field read written as its selector applied
-- (@adult p@, @age p > 18@) is read as the projection it stands for first
-- ('L4.Viz.AtomKey.fieldReads'), so it names the same input as @p's adult@ does, as it
-- is keyed alike (smucclaw/l4-ide#1033, gap 3).
freeInputRefs :: Expr Resolved -> Set InputRef
freeInputRefs expr0 =
  refsFromVars expr <> refsFromProjections expr
  where
    expr = fieldReads expr0

    refsFromVars :: Expr Resolved -> Set InputRef
    refsFromVars =
      foldMapOf (Optics.gplate @(Expr Resolved)) $ \case
        App _ (Ref _ uniq _) [] -> Set.singleton (MkInputRef uniq.unique [])
        _ -> Set.empty

    refsFromProjections :: Expr Resolved -> Set InputRef
    refsFromProjections =
      foldMapOf (Optics.gplate @(Expr Resolved)) $ \case
        p@(Proj _ _ _) ->
          case projChain [] p of
            Nothing -> Set.empty
            Just r -> Set.singleton r
        _ -> Set.empty

    projChain :: [Text] -> Expr Resolved -> Maybe InputRef
    projChain acc = \case
      Proj _ base fieldResolved ->
        projChain (projectionSegments fieldResolved <> acc) base
      App _ (Ref _ uniq _) [] ->
        Just (MkInputRef uniq.unique acc)
      _ -> Nothing

    projectionSegments :: Resolved -> [Text]
    projectionSegments resolved =
      case rawName (getActual resolved) of
        QualifiedName qs n -> NE.toList qs <> [n]
        NormalName n -> [n]
        PreDef n -> [n]

------------------------------------------------------
-- AtomId generation
------------------------------------------------------

-- | Key a leaf's term (R3, "L4.Viz.AtomKey"), remember the key under the leaf's
-- id for the query plan, and name its atom in this decision's diagram.
keyLeaf :: Int -> Expr Resolved -> Viz Text
keyLeaf uniq expr = do
  env <- use #keyEnv
  locals <- getLocalDecls
  let term = withLocalsInScope locals expr
      bareReference = case expr of
        App _ _ [] -> True
        _ -> False
  -- A leaf whose value depends on when it is evaluated (a ledger read, or a call
  -- to a rule that makes one) is C1's @fresh@: each occurrence is its own atom,
  -- numbered in drawing order so the number survives an edit elsewhere.
  key <-
    if not bareReference && isEffectful env term
      then do
        n <- #freshLeaves <%= (+ 1)
        pure (termKey env term <> "|occurrence " <> Text.pack (show n))
      else pure (termKey env term)
  #leafKeys %= Map.insert uniq key
  functionName <- use #functionName
  pure (atomIdOfKey functionName key)

------------------------------------------------------
-- Boolean type checking
------------------------------------------------------

hasBooleanType :: Anno_ t Extension -> Viz Bool
hasBooleanType (Anno {extra = Extension {resolvedInfo = Just (TypeInfo ty _)}}) =
  isBooleanType ty
hasBooleanType _ = pure False

isBooleanType :: Type' Resolved -> Viz Bool
isBooleanType ty = do
  type' <- getExpandedType ty
  pure $ case type' of
    TyApp _ (Ref _ uniq _) [] -> uniq == TC.booleanUnique
    _ -> False

------------------------------------------------------
-- Patterns
------------------------------------------------------

pattern DefForInlining :: NormalizedUri -> L4.Syntax.Unique -> Expr Resolved -> Decide Resolved
pattern DefForInlining uri unique definiens <-
  MkDecide _ _ (MkAppForm _ (Def unique@(MkUnique _ _ uri) _) _ _) definiens
