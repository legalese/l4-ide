{-# LANGUAGE ViewPatterns, PatternSynonyms #-}

module LSP.L4.Viz.Ladder (
  -- * Viz Decide entrypoint
  doVisualize,
  doVisualizeTellingSimplifies,

  -- * Inline Exprs (currently only inlines simple 'App of no args' exprs)
  inlineExprs,

  -- * VizConfig, VizState
  VizConfig (..),
  mkVizConfig,
  withMissingCases,
  withOpenCalls,
  withImports,
  VizState,

  -- * Viz State helpers
  lookupAppExprMaker,
  calledRule,
  getLeafExprs,
  getAtomDeps,
  InputRef (..),
  getAtomInputRefs,
  getVizConfig,

  -- * Conversion
  V.fromLspVerDocId,

  -- * Other helpers
  VizError (..),
  prettyPrintVizError
  ) where

import Base
import qualified Base.Text as Text
import Data.IntMap.Lazy (IntMap)
import qualified Data.IntMap.Lazy as Map
import Data.IntSet (IntSet)
import qualified Data.IntSet as IntSet
import qualified Data.Set as Set
import qualified Data.Map.Strict as StrictMap
import qualified Data.List.NonEmpty as NE
import Optics.State.Operators ((<%=), (%=))
import Optics
import Control.Monad.Extra (unlessM)
import qualified Language.LSP.Protocol.Types as LSP

import qualified L4.TypeCheck as TC
import L4.Viz.Ladder (InputRef(..), generateAtomId, rebindInputRefs, decideHead, decideLine, Callee(..), calleesOf, importedCallees, calleeBody, callAsWritten, memberPhrase, callExpansionBudget, readThroughRecords, unfoldConsider)
import L4.Viz.Lanes (MissingCases, noMissingCases)
import qualified L4.Viz.Lanes as Lanes
import L4.Annotation
import L4.Syntax
import L4.Print (prettyLayout)
import qualified L4.Transform as Transform (simplify, simplifiedSize, simplifiedLadderBudget, inlineLetsForViz, letInliningNodeBudget, clauseGroupLadderBudget, holdsGeneratedNodes, writtenAsClauses)
import LSP.L4.Viz.VizExpr
  ( ID (..), IRExpr,
    RenderAsLadderInfo (..),
    ArmGuard (..),
  )
import qualified LSP.L4.Viz.VizExpr as V
import qualified LSP.L4.Viz.CustomProtocol as V (EvalAppRequestParams (..))
import LSP.L4.Viz.VizExpr (InertContext(..))
import L4.Desugar

------------------------------------------------------
-- Monad
------------------------------------------------------

newtype Viz a = MkViz {getViz :: VizEnv -> VizState -> (Either VizError a, VizState)}
  deriving
    (Functor, Applicative, Monad, MonadState VizState, MonadError VizError, MonadReader VizEnv)
    via ReaderT VizEnv (ExceptT VizError (State VizState))

-- | A 'local' env
data VizEnv = MkVizEnv
  { localDecls :: [LocalDecl Resolved]
  , boundTo    :: IntMap (Set InputRef)
    -- ^ a name a CONSIDER's pattern binds, and the inputs of the scrutinee it
    -- stands for
  , drawLanes  :: Bool
    -- ^ whether a BOOLEAN CONSIDER, IF or BRANCH is drawn as lanes, or as one
    -- box
  , expanding  :: Set Unique
    -- ^ the rules whose calls are being drawn open here: a call of one of
    -- them is drawn as one box
  , opening    :: Bool
    -- ^ whether a call may be drawn open here: not in a call's arguments,
    -- which are evaluated, not drawn
  , counted    :: Bool
    -- ^ inside a call drawn open, where each box counts against
    -- 'expansionRoom'
  }

mkVizConfig :: LSP.VersionedTextDocumentIdentifier -> Module Resolved -> TC.Substitution -> Bool -> VizConfig
mkVizConfig lspVerDocId module' substitution shouldSimplify =
  let moduleUri = toNormalizedUri lspVerDocId._uri
  in MkVizConfig
    { moduleUri
    , module'
    , verDocId = V.fromLspVerDocId lspVerDocId
    , substitution
    , shouldSimplify
    , missingCases = noMissingCases
    , simplifiedBudget = Nothing
    , openCalls = False
    , imported = MkImported StrictMap.empty
    }

-- | The editor's drawing: a call of a boolean rule of this module is drawn
-- open, and a call is labelled as written ('openCalls').
withOpenCalls :: VizConfig -> VizConfig
withOpenCalls cfg = cfg { openCalls = True }

-- | The modules this one imports, by name ('importedCallees'): in the editor's
-- drawing, a call of one of their rules is drawn open too.
withImports :: [(Text, NormalizedUri, TC.Substitution, Module Resolved)] -> VizConfig -> VizConfig
withImports mods cfg = cfg { imported = MkImported (importedCallees mods) }

-- | The rules of the modules a module imports. Shown and compared by name.
newtype Imported = MkImported (StrictMap.Map Unique Callee)

instance Show Imported where
  show (MkImported m) = "MkImported " <> show (StrictMap.keys m)

instance Eq Imported where
  MkImported a == MkImported b = StrictMap.keysSet a == StrictMap.keysSet b

-- | The cases the checker found missing from the module's CONSIDERs
-- ('Lanes.missingCasesFrom' of its warnings). Without them every CONSIDER is
-- drawn as if it covered every case.
withMissingCases :: MissingCases -> VizConfig -> VizConfig
withMissingCases cases cfg = cfg { missingCases = cases }

data VizConfig = MkVizConfig
  { moduleUri      :: !NormalizedUri
  , module'        :: Module Resolved
  , verDocId       :: !V.VersionedDocId
  , substitution   :: !TC.Substitution
  , shouldSimplify :: !Bool
  , missingCases   :: !MissingCases
  , simplifiedBudget :: !(Maybe Int)
    -- ^ the most boxes a simplified drawing may have ('Transform.simplifiedSize'):
    -- set by the editor, which would rather say so than wait. The service
    -- plans from the simplified rule however large it grows.
  , openCalls :: !Bool
    -- ^ the editor's drawing: a call of a boolean rule of this module carries
    -- the rule's body with its arguments in place ('V.withExpansion'), which
    -- the editor draws open, a call is labelled as written
    -- ('callAsWritten'), and a call of @elem@ says its phrase
    -- ('callPhrase'). The service's query plan is drawn without.
  , imported :: Imported
    -- ^ the rules of the modules this one imports ('withImports')
  }
  deriving stock (Show, Generic, Eq)


data VizState = MkVizState
  { cfg            :: !VizConfig
  , maxId          :: !ID
  , functionName   :: !Text
  -- ^ Name of the function being visualized (for atomId generation)
  , appExprMakers  :: IntMap (V.EvalAppRequestParams -> Expr Resolved)
  -- ^ Map from Unique of V.ID to eval-app-directive maker
  , defsForInlining :: IntMap (Expr Resolved)
  , atomDeps       :: IntMap IntSet
  , atomInputRefs  :: IntMap (Set InputRef)
  , callees        :: StrictMap.Map Unique Callee
  , expansionRoom  :: !Int
    -- ^ how many more boxes the calls drawn open may add
  , openedCalls    :: IntMap Unique
    -- ^ each call drawn open, by its box's id: the rule it calls, which a
    -- tab of its own can draw ('calledRule')
  , leafExprs      :: IntMap (Expr Resolved)
    -- ^ what each box that is asked as a whole stands for, by its id, so that
    -- it can be evaluated ('getLeafExprs')
  }
  deriving stock (Generic)

instance Show VizState where
  show MkVizState{cfg, maxId, functionName, appExprMakers, defsForInlining, atomDeps, atomInputRefs, openedCalls} =
    "MkVizState { cfg = " <> show cfg <>
    ", maxId = " <> show maxId <>
    ", functionName = " <> show functionName <>
    ", (keys of) appExprMakers =   " <> show (Map.keys appExprMakers) <>
    ", defsForInlining =  " <> show defsForInlining <>
    ", (keys of) atomDeps = " <> show (Map.keys atomDeps) <>
    ", (keys of) atomInputRefs = " <> show (Map.keys atomInputRefs) <>
    ", openedCalls = " <> show openedCalls <> " }"

mkInitialVizState :: VizConfig -> VizState
mkInitialVizState cfg =
  MkVizState
    { cfg
    , maxId = MkID 0
    , functionName = ""
    , appExprMakers = Map.empty
    , defsForInlining = Map.empty
    , atomDeps = Map.empty
    , atomInputRefs = Map.empty
    , callees = StrictMap.empty
    , expansionRoom = callExpansionBudget
    , openedCalls = Map.empty
    , leafExprs = Map.empty
    }

------------------------------------------------------
-- Monad ops
------------------------------------------------------

-- | 'Internal' helper: This should only be used by other Viz monad ops
getVizCfg :: Viz VizConfig
getVizCfg = use #cfg

getVerDocId :: Viz V.VersionedDocId
getVerDocId = do
  cfg <- getVizCfg
  pure cfg.verDocId

getExpandedType :: Type' Resolved -> Viz (Type' Resolved)
getExpandedType ty = do
  cfg <- getVizCfg
  pure $ TC.applyFinalSubstitution cfg.substitution cfg.moduleUri ty

-- | A new node. Inside a call drawn open it counts against 'expansionRoom',
-- and when that runs out the call stops being drawn ('expansionOf').
getFresh :: Viz ID
getFresh = do
  counted <- asks (.counted)
  when counted do
    room <- #expansionRoom <%= subtract 1
    when (room < 0) $ throwError (CallsTooLarge callExpansionBudget)
  #maxId <%= \(MkID n) -> MkID (n + 1)

getShouldSimplify :: Viz Bool
getShouldSimplify = do
  cfg <- getVizCfg
  pure cfg.shouldSimplify

{-# ANN prepEvalAppMaker ("HLINT: ignore Redundant lambda" :: String) #-}
{- | Assumes that the program is well-scoped and well-typed -}
prepEvalAppMaker :: V.ID -> Expr Resolved -> Viz ()
prepEvalAppMaker vid = \ case
  App appAnno appResolved _ -> do
    localDecls <- getLocalDecls
    let maker =
          \V.EvalAppRequestParams{args} ->
            Where emptyAnno
              (App appAnno appResolved $ map toBoolExpr args)
              localDecls
    #appExprMakers %= Map.insert vid.id maker
  _ -> pure ()

getLocalDecls :: Viz [LocalDecl Resolved]
getLocalDecls = do
  env <- ask
  pure env.localDecls

withLocalDecls :: [LocalDecl Resolved] -> Viz a -> Viz a
withLocalDecls newLocalDecls = local (\env -> env { localDecls = newLocalDecls <> env.localDecls })

-- | Read these names, bound by a CONSIDER's pattern, as the scrutinee's inputs
-- ('rebindInputRefs').
withBound :: [Unique] -> Set InputRef -> Viz a -> Viz a
withBound us refs = local (\env -> env { boundTo = foldr (\u -> Map.insert u.unique refs) env.boundTo us })

rebound :: Set InputRef -> Viz (Set InputRef)
rebound refs = asks (\env -> rebindInputRefs env.boundTo refs)

recordAtomDeps :: V.Unique -> IntSet -> Viz ()
recordAtomDeps uniq deps =
  #atomDeps %= Map.insertWith (<>) uniq deps


recordLeafExpr :: V.ID -> Expr Resolved -> Viz ()
recordLeafExpr vid e = #leafExprs %= Map.insert vid.id e

recordAtomInputRefs :: V.Unique -> Set InputRef -> Viz ()
recordAtomInputRefs uniq refs = do
  recordAtomDeps uniq (IntSet.fromList (map (.rootUnique) (Set.toList refs)))
  #atomInputRefs %= Map.insertWith (<>) uniq refs

lookupLocalDecideBody :: Int -> Viz (Maybe (Expr Resolved))
lookupLocalDecideBody target = do
  localDecls <- getLocalDecls
  pure $
    listToMaybe $
      flip mapMaybe localDecls $ \case
        LocalDecide _ (MkDecide _ _ (MkAppForm _ n _ _) body) ->
          if (getUnique n).unique == target then Just body else Nothing
        _ -> Nothing

-- | The inputs a CONSIDER's scrutinee reads. 'freeInputRefs' looks inside an
-- expression, not at the expression itself, and a scrutinee is often a bare
-- name or a projection of one: it is read as the operand of a NOT too.
scrutineeInputRefs :: Expr Resolved -> Viz (Set InputRef)
scrutineeInputRefs s =
  (<>) <$> freeInputRefsExpanded Set.empty s <*> freeInputRefsExpanded Set.empty (Not emptyAnno s)

freeInputRefsExpanded :: Set Int -> Expr Resolved -> Viz (Set InputRef)
freeInputRefsExpanded visited expr = do
  expanded <- traverse expandOne (Set.toList (freeInputRefs expr))
  rebound (Set.unions expanded)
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

collectDefsForInlining :: Viz (IntMap (Expr Resolved))
collectDefsForInlining = do
  cfg <- getVizCfg
  pure $ toMap (foldTopLevelDecides tryExtractDef cfg.module')
    where
      tryExtractDef :: Decide Resolved -> [(Unique, Expr Resolved)]
      tryExtractDef = foldDecides $ \ case
        DefForInlining uniq' definiens -> [(uniq', definiens)]
        _ -> []

      toMap :: [(Unique, Expr Resolved)] -> IntMap (Expr Resolved)
      toMap = Map.fromList . map (\(MkUnique _ k _, v) -> (k, v))

hasDefForInlining :: Unique -> Viz Bool
hasDefForInlining (MkUnique _ uniq uniqUri) = do
  cfg             <- getVizCfg
  defsForInlining <- use #defsForInlining
  -- We don't want, e.g., to pick up on builtin Uniques, which can have the same Int unique as a user-defined Unique
  pure $ uniqUri == cfg.moduleUri && Map.member uniq defsForInlining

------------------------------------------------------
-- Viz state helpers
------------------------------------------------------

{- Consumers should use the following helpers to work with VizState.
I.e., I'm trying to hide the implementational details of VizState
(e.g. how VizConfig is related to VizState). -}

lookupAppExprMaker :: VizState -> V.ID -> Maybe (V.EvalAppRequestParams -> Expr Resolved)
lookupAppExprMaker vs vid = Map.lookup vid.id vs.appExprMakers

-- | The rule a call drawn open calls, by the id of the call's box.
calledRule :: VizState -> Int -> Maybe Unique
calledRule vs i = Map.lookup i vs.openedCalls

-- | The expression each box of a drawing stands for, by the box's id.
getLeafExprs :: VizState -> IntMap (Expr Resolved)
getLeafExprs = (.leafExprs)

getAtomDeps :: VizState -> IntMap IntSet
getAtomDeps vs = vs.atomDeps

getAtomInputRefs :: VizState -> IntMap (Set InputRef)
getAtomInputRefs vs = vs.atomInputRefs

getVizConfig :: VizState -> VizConfig
getVizConfig vs = vs.cfg

------------------------------------------------------
-- VizError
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
  | SimplifiedTooLarge Int
    -- ^ a rule that, simplified, would draw more boxes than this
    -- ('L4.Transform.simplifiedSize')
  | CallsTooLarge Int
    -- ^ the calls drawn open would add more boxes than this
    -- ('callExpansionBudget'); the call being drawn open stays one box, so
    -- this never leaves the drawing
  deriving stock (Eq, Generic, Show)
  deriving anyclass (NFData)

-- TODO: Incorporate context like the specific erroring rule and the src range too
prettyPrintVizError :: VizError -> Text
prettyPrintVizError = \ case
  InvalidProgramNoDecidesFound ->
    "The program isn't the right sort for visualization: there are no DECIDE rules that can be visualized."
  InvalidDecideMustHaveBoolRetType ->
    "Can only visualize, as a ladder diagram, a DECIDE that returns a boolean."
  ClauseGroupTooLarge budget ->
    "These clauses would draw a ladder of more than " <> Text.pack (show budget) <> " boxes, too many to show. Split the rule into smaller groups of clauses, or into named sub-rules."
  ClauseGroupTooLong budget ->
    "These clauses are too long to draw: written out as the CONSIDER they stand for, they come to more than " <> Text.pack (show budget) <> " parts. Split the rule into smaller groups of clauses, or into named sub-rules."
  SimplifiedTooLarge budget ->
    "Simplified, this rule would draw more than " <> Text.pack (show budget) <> " boxes, too many to show. Turn Simplified off to see it as written."
  CallsTooLarge budget ->
    "The calls of other rules would add more than " <> Text.pack (show budget) <> " boxes to this drawing."

------------------------------------------------------
-- Entrypoint: Visualise
------------------------------------------------------

-- | Entrypoint: Generate boolean circuits of the given 'Decide'.
doVisualize :: Decide Resolved -> VizConfig -> Either VizError (RenderAsLadderInfo, VizState)
doVisualize decide cfg =
  let (result, vizState) = (vizProgram decide).getViz initialEnv initialVizState
  in case result of
    Left err         -> Left err
    Right ladderInfo -> Right (ladderInfo, vizState)
  where
    initialEnv = MkVizEnv { localDecls = [], boundTo = Map.empty, drawLanes = True, expanding = Set.empty, opening = True, counted = False }
    initialVizState = mkInitialVizState cfg

-- | The editor's drawing: 'doVisualize' within the editor's budget for a
-- simplified drawing, and whether the other "Simplified" setting would draw
-- the rule differently ('simplifies'). Only the drawings can tell: an IMPLIES,
-- for one, is a single box until it is simplified. A drawing that fails the
-- other way, too large for one, does not count.
doVisualizeTellingSimplifies :: Decide Resolved -> VizConfig -> Either VizError (RenderAsLadderInfo, VizState)
doVisualizeTellingSimplifies decide cfg0 = do
  (info, st) <- doVisualize decide cfg
  let other = doVisualize decide cfg {shouldSimplify = not cfg.shouldSimplify}
      differs = either (const False) (\(o, _) -> o.funDecl.body /= info.funDecl.body) other
  pure (info {simplifies = Just differs}, st)
  where
    cfg = cfg0 {simplifiedBudget = Just Transform.simplifiedLadderBudget}

vizProgram :: Decide Resolved -> Viz RenderAsLadderInfo
vizProgram decide = MkRenderAsLadderInfo <$> getVerDocId <*> translateDecide decide <*> pure Nothing

------------------------------------------------------
-- translateDecide, translateExpr
------------------------------------------------------

-- | Turn a single clause into a boolean circuit.
-- We support only a tiny subset of possible representations, in particular
-- only statements of the form:
--
-- @
--  GIVEN <variable>
--  DECIDE <variable> IF <boolean expression>
-- @
--
-- Moreover, only 'AND', 'OR' and variables are allowed in the '<boolean expression>'.
--
-- These limitations are arbitrary, mostly to make sure we have something to show rather
-- than being complete. So, feel free to lift these limitations at your convenience :)
--
-- Simple implementation: Translate Decide iff <= 1 Given
translateDecide :: Decide Resolved -> Viz V.FunDecl
translateDecide asWritten@(MkDecide _ (MkTypeSig _ givenSig _) appForm@(MkAppForm _ funResolved appArgs _) body0) =
  do
    -- Asked before anything is read through: a rule that returns a number is
    -- not too large to draw, it is not a ladder at all.
    unlessM (hasBooleanType (getAnno body0)) $
      throwError InvalidDecideMustHaveBoolRetType
    -- A rule written as DECIDE clauses is drawn as the CONSIDER it stands for.
    -- Mirrors 'L4.Viz.Ladder.translateDecide'.
    let isClauseGroup = Transform.writtenAsClauses asWritten
        -- The limits apply to a group that has something to read through; one
        -- whose first clause names each input as the GIVEN does (or is @_@) has
        -- nothing, and is drawn as a rule written without clauses is.
        readsThrough = isClauseGroup && Transform.holdsGeneratedNodes body0
    body <- case Transform.inlineLetsForViz body0 of
      Right inlined -> pure inlined
      Left _ | readsThrough -> throwError (ClauseGroupTooLong Transform.letInliningNodeBudget)
             | otherwise    -> pure body0

    let funName = mkPrettyVizName funResolved
    assign #functionName funName.label
    assign #defsForInlining =<< collectDefsForInlining
    cfg <- getVizCfg
    let MkImported imported = cfg.imported
        callees = calleesOf cfg.moduleUri cfg.substitution cfg.module' <> imported
        readThrough = if cfg.openCalls then readThroughRecords callees else id
    assign #callees callees
    shouldSimplify <- getShouldSimplify
    vid            <- getFresh
    -- A call of the rule itself, in its own body, is a box: the rule is
    -- already drawn.
    vizBody        <- local (\env -> env {expanding = Set.insert (getUnique funResolved) env.expanding}) $
      withinClauseBudget readsThrough (translateExpr shouldSimplify (readThrough (carameliseExpr body)))
    when (readsThrough && V.irExceeds Transform.clauseGroupLadderBudget vizBody) $
      throwError (ClauseGroupTooLarge Transform.clauseGroupLadderBudget)
    pure $ V.MkFunDecl
      vid
      -- didn't want a backtick'd name in the header
      funName
      (paramNamesFromGivens givenSig appArgs)
      vizBody
      (decideHead appForm)
      (decideLine asWritten)
      where
        paramNamesFromGivens :: GivenSig Resolved -> [Resolved] -> [V.Name]
        paramNamesFromGivens (MkGivenSig _ optionallyTypedNames) args =
          let
            fromGivens = mkPrettyVizName . getResolved <$> optionallyTypedNames
            fromAppArgs = mkPrettyVizName <$> args
           in
            Map.elems $ Map.fromList [(p.unique, p) | p <- fromGivens <> fromAppArgs]

        -- TODO: I imagine there will be functionality for this kind of thing in a more central place soon;
        -- this can be replaced with that when that happens.
        getResolved :: OptionallyTypedName Resolved -> Resolved
        getResolved (MkOptionallyTypedName _ paramName _) = paramName

-- | Context for translating expressions - tracks whether we're inside And or Or
data TranslateContext = CtxAnd | CtxOr | CtxNone
  deriving (Eq, Show)

-- | Simplified, the expression is simplified first, and so is each arm of a
-- CONSIDER, IF or BRANCH in it, which the simplifier does not look into.
-- Mirrors 'L4.Viz.Ladder.translateExpr'.
translateExpr :: Bool -> Expr Resolved -> Viz IRExpr
translateExpr simp = go CtxNone <=< prep
  where
    -- Simplifying can grow a rule exponentially: within the editor's budget
    -- ('simplifiedBudget'), one that would draw too much is refused before it
    -- is written out. The core translator has no budget.
    prep :: Expr Resolved -> Viz (Expr Resolved)
    prep e
      | not simp = pure e
      | otherwise = do
          budget <- (.simplifiedBudget) <$> getVizCfg
          case budget of
            Just b | Transform.simplifiedSize e > toInteger b -> throwError (SimplifiedTooLarge b)
            _ -> pure (Transform.simplify e)

    go :: TranslateContext -> Expr Resolved -> Viz IRExpr
    go _ctx e =
      case e of
        Not _ negand -> do
          vid <- getFresh
          V.Not vid <$> go CtxNone negand
        And {} -> do
          vid <- getFresh
          V.And vid <$> traverse (go CtxAnd) (scanAnd e)
        Or {} -> do
          vid <- getFresh
          V.Or vid <$> traverse (go CtxOr) (scanOr e)
        Where _ e' ds ->
          withLocalDecls ds $
            go _ctx e' -- TODO: lossy

        -- Inert elements: grammatical scaffolding that evaluates to the identity
        -- for the containing operator (True for AND, False for OR)
        -- The context is already determined by desugaring; we just map to VizExpr's InertContext
        Inert _ txt coreCtx -> do
          vid <- getFresh
          let inertCtx = case coreCtx of
                InertCtxAnd  -> InertAnd   -- evaluates to True (AND identity)
                InertCtxOr   -> InertOr    -- evaluates to False (OR identity)
                InertCtxNone -> InertAnd   -- default to AND context (evaluates to True)
          pure $ V.InertE vid txt inertCtx

        -- 'var'
        App _ resolved [] -> do
          vid <- getFresh
          let vname = mkPrettyVizName resolved
          case getUnique resolved of
            u | u == TC.trueUnique  -> pure $ V.TrueE vid vname
              | u == TC.falseUnique -> pure $ V.FalseE vid vname
            _ -> do
              recordLeafExpr vid e
              openCall e =<< varLeaf vid vname resolved
            -- TODO: Check how exactly a function of no args, as opposed to a var, would be represented?
            -- There was some discussion of this at a meeting, but can't remember exactly what was said

        App appAnno _fnResolved args -> do
          fnOfAppIsFnFromBooleansToBoolean <- and <$> traverse hasBooleanType (appAnno : map getAnno args)
          -- for now, only translating App of boolean functions to V.App
          if fnOfAppIsFnFromBooleansToBoolean
            then do
              vid <- getFresh
              prepEvalAppMaker vid e
              recordLeafExpr vid e
              label <- callLabel e
              let uniq = Lanes.syntheticUnique vid.id
                  vname = V.MkName uniq label
              refs <- freeInputRefsExpanded Set.empty e
              recordAtomInputRefs uniq refs
              functionName <- use #functionName
              let atomId = generateAtomId functionName (prettyLayout e) refs
              -- A call drawn open shows its rule's body, its arguments in
              -- place. One that is not is one box: its arguments are
              -- evaluated, not drawn, so no call in them is drawn open.
              expansion <- expansionOf e
              for_ expansion \ _ -> recordOpened vid.id e
              args' <- case expansion of
                Just _ -> pure []
                Nothing -> local (\env -> env {opening = False}) (traverse (go CtxNone) args)
              pure (V.App vid vname args' atomId expansion)
            else
              openCall e =<< leafWithLabel (callLabel e) e

        -- A CONSIDER, IF or BRANCH whose arms are BOOLEAN is drawn as lanes,
        -- the first that matches taken. Any other is one leaf, as before. In
        -- the editor's drawing, a CONSIDER of a value a WHERE or a rule works
        -- out is drawn as the choices that value is made of ('unfoldConsider').
        Consider ann scrutinee branches -> do
          readThrough <- unfoldedConsider ann scrutinee branches
          case readThrough of
            Just drawn -> pure drawn
            Nothing -> do
              lanes <- armsAreBoolean e [ b | MkBranch _ _ b <- branches ]
              if lanes then translateConsider ann scrutinee branches else leafFromExpr e

        IfThenElse _ c t f -> do
          lanes <- armsAreBoolean e [t, f]
          if lanes then translateConditions "ELSE" [(c, t)] f else leafFromExpr e

        MultiWayIf _ guardeds f -> do
          let rows = [ (c, b) | MkGuardedExpr _ c b <- guardeds ]
          lanes <- armsAreBoolean e (f : map snd rows)
          if lanes then translateConditions "OTHERWISE" rows f else leafFromExpr e

        _ -> do
          leafFromExpr e

    -- | 'unfoldConsider', drawn, where calls are drawn open. Mirrors
    -- 'L4.Viz.Ladder': its boxes count as a call's do, and past
    -- 'callExpansionBudget' the CONSIDER is drawn as written.
    unfoldedConsider :: Anno -> Expr Resolved -> [Branch Resolved] -> Viz (Maybe IRExpr)
    unfoldedConsider ann scrutinee branches = do
      cfg <- getVizCfg
      env <- ask
      boolean <- hasBooleanType ann
      if not (cfg.openCalls && env.opening && env.drawLanes && boolean) then pure Nothing else do
        callees <- use #callees
        case unfoldConsider callees env.localDecls env.expanding cfg.module' ann scrutinee branches of
          Nothing -> pure Nothing
          Just (e', read') -> do
            before <- get
            let inside env' = env' {expanding = read' <> env'.expanding, counted = True}
            (Just <$> local inside (go CtxNone e'))
              `catchError` \_ -> Nothing <$ put before

    -- | A call drawn open: 'expansionOf' on a leaf.
    openCall :: Expr Resolved -> IRExpr -> Viz IRExpr
    openCall e leaf = do
      expansion <- expansionOf e
      case (expansion, leaf) of
        (Just _, V.UBoolVar vid _ _ _ _ _ _) -> recordOpened vid.id e
        (Just _, V.App vid _ _ _ _) -> recordOpened vid.id e
        _ -> pure ()
      pure (V.withExpansion expansion leaf)

    -- | The rule a call drawn open calls, by its box's id ('calledRule').
    recordOpened :: Int -> Expr Resolved -> Viz ()
    recordOpened i = \ case
      App _ (Ref _ u _) _ -> #openedCalls %= Map.insert i u
      _ -> pure ()

    -- | In the editor's drawing ('openCalls'), a call of a boolean rule of the
    -- module carries the rule's body with the call's arguments in place,
    -- drawn here, in the caller's drawing: the editor draws the call open.
    -- Mirrors 'L4.Viz.Ladder': a call of a rule it is already inside is not
    -- drawn open, nor one in a call's arguments, nor one that, simplified,
    -- would grow past 'Transform.simplifiedLadderBudget'. Every box drawn
    -- inside a call counts, and once the calls of one drawing come to
    -- 'callExpansionBudget' boxes, the call being drawn is dropped and the
    -- rest are one box each.
    expansionOf :: Expr Resolved -> Viz (Maybe IRExpr)
    expansionOf e = do
      cfg <- getVizCfg
      callees <- use #callees
      room <- use #expansionRoom
      env <- ask
      case e of
        App _ (Ref _ u _) args
          | cfg.openCalls
          , env.opening
          , room > 0
          , not (Set.member u env.expanding)
          , Just callee <- StrictMap.lookup u callees
          , Just body <- calleeBody callees callee args
          , not (simp && Transform.simplifiedSize body > toInteger Transform.simplifiedLadderBudget) -> do
              boolean <- hasBooleanType (getAnno callee.body)
              if not boolean then pure Nothing else do
                before <- get
                let inside env' = env' {expanding = Set.insert u env'.expanding, counted = True}
                (Just <$> local inside (go CtxNone =<< prep body))
                  `catchError` \_ -> Nothing <$ put before
        _ -> pure Nothing

    -- Each WHEN and the OTHERWISE is a lane with an atom of its own, "the
    -- scrutinee is the pattern", whose inputs are the scrutinee's, so that
    -- the lanes of one CONSIDER are asked about together.
    translateConsider :: Anno -> Expr Resolved -> [Branch Resolved] -> Viz IRExpr
    translateConsider ann scrutinee branches = do
      vid <- getFresh
      let scr = prettyLayout scrutinee
      refs <- scrutineeInputRefs scrutinee
      functionName <- use #functionName
      cfg <- getVizCfg
      ctors <- maybe (Lanes.constructorsOfPatterns cfg.module' [ p | MkBranch _ (When _ p) _ <- branches ]) Just
        <$> scrutineeConstructors scrutinee
      arms <- for (zip [0 :: Int ..] branches) \ (i, MkBranch _ lhs body) -> do
        armId <- getFresh
        lane <- Lanes.syntheticUnique . (.id) <$> getFresh
        let earlier = [ p | MkBranch _ (When _ p) _ <- take i branches ]
            (armGuard, label, binders, binds, covers) = case lhs of
              When _ p ->
                let pat = Lanes.patternText p
                in (PatternGuard pat, Lanes.laneLabel scr pat, Lanes.patternBinders p, Lanes.patternBinds p, [])
              Otherwise _ ->
                let cs = maybe [] (\ c -> Lanes.otherwiseCovers c earlier) ctors
                in (OtherwiseGuard "OTHERWISE", Lanes.otherwiseLabel scr cs, [], [], cs)
        recordAtomInputRefs lane refs
        body' <- withBound binders refs (go CtxNone =<< prep body)
        pure $ V.MkConsiderArm armId (Just (V.MkName lane label))
          (Just (generateAtomId functionName label refs)) armGuard binds covers body'
      pure $ V.Consider vid scr arms (Lanes.considerMissing cfg.missingCases ctors ann branches)

    -- IF and BRANCH: each condition decides its lane; the ELSE or OTHERWISE
    -- is taken when none holds.
    translateConditions :: Text -> [(Expr Resolved, Expr Resolved)] -> Expr Resolved -> Viz IRExpr
    translateConditions keyword rows fallback = do
      vid <- getFresh
      arms <- for rows \ (c, b) -> do
        armId <- getFresh
        c' <- go CtxNone =<< prep c
        b' <- go CtxNone =<< prep b
        pure (V.MkConsiderArm armId Nothing Nothing (ConditionGuard c') [] [] b')
      elseId <- getFresh
      f' <- go CtxNone =<< prep fallback
      pure $ V.Consider vid "" (arms <> [V.MkConsiderArm elseId Nothing Nothing (OtherwiseGuard keyword) [] [] f']) []

-- | Is every arm BOOLEAN? An arm of a BOOLEAN expression is.
-- | A group of clauses whose lanes would be more boxes than it may draw is
-- drawn with each CONSIDER as one box. Mirrors 'L4.Viz.Ladder.withinClauseBudget'.
withinClauseBudget :: Bool -> Viz V.IRExpr -> Viz V.IRExpr
withinClauseBudget readsThrough draw = do
  before <- get
  drawn <- draw
  if readsThrough && V.irExceeds Transform.clauseGroupLadderBudget drawn
    then put before >> local (\ env -> env {drawLanes = False}) draw
    else pure drawn

armsAreBoolean :: Expr Resolved -> [Expr Resolved] -> Viz Bool
armsAreBoolean whole arms = do
  lanes <- asks (.drawLanes)
  wholeIsBoolean <- hasBooleanType (getAnno whole)
  if not lanes then pure False
  else if wholeIsBoolean then pure True
  else and <$> traverse (hasBooleanType . getAnno) arms

-- | The constructors of the scrutinee's type, when its values are listed.
scrutineeConstructors :: Expr Resolved -> Viz (Maybe [Lanes.Constructor])
scrutineeConstructors s = case getAnno s of
  Anno {extra = Extension {resolvedInfo = Just (TypeInfo ty _)}} -> do
    ty' <- getExpandedType ty
    cfg <- getVizCfg
    pure (Lanes.constructorsOfType cfg.module' ty')
  _ -> pure Nothing

scanAnd :: Expr Resolved -> [Expr Resolved]
scanAnd (And _ e1 e2) =
  scanAnd e1 <> scanAnd e2
scanAnd e = [e]

scanOr :: Expr Resolved -> [Expr Resolved]
scanOr (Or _ e1 e2) =
  scanOr e1 <> scanOr e2
scanOr e = [e]

------------------------------------------------------
-- Leaf makers
------------------------------------------------------

defaultUBoolVarValue :: V.UBoolValue
defaultUBoolVarValue = V.UnknownV

defaultUBoolVarCanInline :: Bool
defaultUBoolVarCanInline = False

varLeaf :: V.ID -> V.Name -> Resolved -> Viz IRExpr
varLeaf vid vname resolved = do
  canInline <- case resolved of
    Ref _ uniq _ -> hasDefForInlining uniq
    Def uniq _ -> hasDefForInlining uniq
    _ -> pure False
  -- TODO: Prob need to do this `canInline` thing for things that aren't App of no args too?
  let target = (getUnique resolved).unique
  refs <-
    lookupLocalDecideBody target >>= \case
      Nothing -> rebound (Set.singleton (MkInputRef vname.unique []))
      Just body -> freeInputRefsExpanded (Set.singleton vname.unique) body
  recordAtomInputRefs vname.unique refs
  functionName <- use #functionName
  let atomId = generateAtomId functionName vname.label refs
  pure $ V.UBoolVar vid vname defaultUBoolVarValue canInline atomId Nothing Nothing

leafFromExpr :: Expr Resolved -> Viz IRExpr
leafFromExpr expr = leafWithLabel (pure (prettyLayout expr)) expr

-- | A leaf for the expression, shown with this label; its atomId is the
-- printed expression's either way. Mirrors 'L4.Viz.Ladder.leafWithLabel'.
leafWithLabel :: Viz Text -> Expr Resolved -> Viz IRExpr
leafWithLabel shown expr = do
  vid <- getFresh
  recordLeafExpr vid expr
  uniq <- Lanes.syntheticUnique . (.id) <$> getFresh
  refs <- freeInputRefsExpanded Set.empty expr
  recordAtomInputRefs uniq refs
  functionName <- use #functionName
  label <- shown
  phrase <- callPhrase expr
  let atomId = generateAtomId functionName (prettyLayout expr) refs
  pure $
    V.UBoolVar
      vid
      (V.MkName uniq label)
      defaultUBoolVarValue
      defaultUBoolVarCanInline
      atomId
      Nothing
      phrase

-- | A call's label: as written in the editor's drawing ('callAsWritten'),
-- printed otherwise.
callLabel :: Expr Resolved -> Viz Text
callLabel e = do
  cfg <- getVizCfg
  callees <- use #callees
  pure (if cfg.openCalls then callAsWritten callees e else prettyLayout e)

-- | What a call of the prelude's @elem@ says, in the editor's drawing only.
-- Mirrors 'L4.Viz.Ladder.callPhrase'.
callPhrase :: Expr Resolved -> Viz (Maybe V.MemberPhrase)
callPhrase e = do
  cfg <- getVizCfg
  callees <- use #callees
  pure (if cfg.openCalls then memberPhrase callees e else Nothing)

------------------------------------------------------
-- Name helpers
------------------------------------------------------

mkPrettyVizName :: Resolved -> V.Name
mkPrettyVizName = mkVizNameWith prettyLayout

-- It's not obvious to me that we want to be using
-- getOriginal (as getUniqueName does), instead of getActual,
-- but I'm going with this for now since it's what was used to translate the function name.
mkVizNameWith :: (Name -> Text) -> Resolved -> V.Name
mkVizNameWith printer (getUniqueName -> (MkUnique {unique}, name)) =
  V.MkName unique (printer name)

------------------------------------------------------
-- AtomId generation
------------------------------------------------------

------------------------------------------------------
-- Crude dependency tracking
------------------------------------------------------

freeInputRefs :: Expr Resolved -> Set InputRef
freeInputRefs expr =
  refsFromVars expr <> refsFromProjections expr
 where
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
-- Helpers for checking if an Expr has Boolean type
------------------------------------------------------

hasBooleanType :: Anno_ t Extension -> Viz Bool
hasBooleanType (Anno {extra = Extension {resolvedInfo = Just (TypeInfo ty _)}}) =
  isBooleanType ty
hasBooleanType _ = pure False

-- | Returns True iff the (expanded) Type Resolved is that of a L4 BOOLEAN
isBooleanType :: Type' Resolved -> Viz Bool
isBooleanType ty = do
  type' <- getExpandedType ty
  pure $ case type' of
    TyApp _ (Ref _ uniq _) [] ->
      uniq == TC.booleanUnique
    _ -> False

------------------------------------------------------
-- UBoolValue x L4 True/False conversion helpers
------------------------------------------------------

toBoolExpr :: V.UBoolValue -> Expr Resolved
toBoolExpr = \ case
  V.FalseV   -> App emptyAnno TC.falseRef []
  V.TrueV    -> App emptyAnno TC.trueRef []
  V.UnknownV -> error "impossible for now"

------------------------------------------------------
-- Inline Exprs
------------------------------------------------------

{- | We only really need a *uni*directional pattern synonym,
but the other direction might be useful for testing. -}
pattern DefForInlining :: Unique -> Expr Resolved -> Decide Resolved
pattern DefForInlining unique definiens <-
  MkDecide _ _ (MkAppForm _ (Def unique _) _ _) definiens
  where
    DefForInlining unique definiens =
      MkDecide emptyAnno
      (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing)
      (MkAppForm emptyAnno (Def unique TC.emptyName) [] Nothing)
      definiens

{- | Given a @VizState@, a top-level @Decide Resolved@, and a bunch of Uniques,
inline refs to those Uniques in the Decide.

Note:
- Currently only inlines 'App of no args' exprs
- Currently requires that the definiens be in the same module as the ref.
Lifting this restriction is not hard, but it's also not totally obvious that that'd be good UX.
-}
inlineExprs :: VizState -> Decide Resolved -> [Int] -> Decide Resolved
inlineExprs vs = foldr (inlineExpr vs)

inlineExpr :: VizState -> Int -> Decide Resolved -> Decide Resolved
inlineExpr vs target = over decideBody $ transformOf (Optics.gplate @(Expr Resolved)) replace
  where
    replace :: Expr Resolved -> Expr Resolved
    replace expr =
      if isRefOfTarget expr
      then
      case Map.lookup target vs.defsForInlining of
        Just definiens -> definiens
        Nothing -> error "Programmer error: either isRefOfTarget has false positives or we aren't recording all the definienda"
      else expr

    isRefOfTarget :: Expr Resolved -> Bool
    isRefOfTarget = \ case
      App _ resolved _args ->
        case resolved of
          Ref _ uniq _ -> uniq.unique == target
          _            -> False
      -- TODO: Look into whether we should handle other cases too
      _                    -> False
