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
  , editorLadderByName
  , valueLadderByName
  , findDecideByName
  , findAllVisualizableDecides
  , returnsValue
  , VisualizableDecide(..)
  , VizError(..)
  , prettyPrintVizError
    -- * Viz state (for query planning)
  , VizState(..)
  , InputRef(..)
  , inputReads
  , getAtomDeps
  , getAtomInputRefs
  , getAtomExprs
  , getAtomAskRefs
  , getValueOutcomes
  , getGivenAtoms
    -- * Utilities (shared with LSP)
  , generateAtomId
  , rebindInputRefs
  , decideHead
  , decideLine
    -- * Calls drawn open (shared with LSP)
  , Callee(..)
  , calleesOf
  , readComputedFields
  , importedCallees
  , calleeBody
  , readThroughRecords
  , unfoldConsider
  , callAsWritten
  , memberPhrase
  , callExpansionBudget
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
import qualified Data.List as List
import Optics.State.Operators ((<%=), (%=))
import Optics
import Control.Monad.Extra (unlessM)
import Control.Applicative ((<|>))
import qualified Data.Text.Encoding as TextEncoding

import qualified L4.Crypto.UUID5 as UUID5
import L4.API.EmbeddedLibraries (embeddedLibraryNames)

import qualified L4.TypeCheck as TC
import L4.Annotation
import L4.Parser.SrcSpan (SrcRange(..), SrcPos(..))
import L4.Syntax
import L4.Print (prettyLayout)
import L4.ExactPrint (exactprint)
import L4.Lexer (PosToken (..), TokenType (TIdentifiers))
import qualified L4.Transform as Transform (simplify, simplifiedSize, simplifiedLadderBudget, inlineLetsForViz, letInliningNodeBudget, clauseGroupLadderBudget, holdsGeneratedNodes, writtenAsClauses)
import L4.Desugar
import L4.Viz.VizExpr (RenderAsLadderInfo(..), VersionedDocId(..), FunDecl(..), IRExpr, InertContext(..), ID(..), UBoolValue(..), ArmGuard(..))
import qualified L4.Viz.VizExpr as VizExpr
import L4.Viz.Lanes (MissingCases, noMissingCases)
import qualified L4.Viz.Lanes as Lanes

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
  | CallsTooLarge Int
    -- ^ the calls drawn open would add more boxes than this
    -- ('callExpansionBudget'); the call being drawn open stays one box, so
    -- this never leaves the drawing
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
  CallsTooLarge budget ->
    "The calls of other rules would add more than " <> Text.pack (show budget) <> " boxes to this drawing."

------------------------------------------------------
-- Monad
------------------------------------------------------

newtype Viz a = MkViz { getViz :: VizEnv -> VizState -> (Either VizError a, VizState) }
  deriving
    (Functor, Applicative, Monad, MonadState VizState, MonadError VizError, MonadReader VizEnv)
    via ReaderT VizEnv (ExceptT VizError (State VizState))

data VizEnv = MkVizEnv
  { localDecls :: [LocalDecl Resolved]
  , boundTo    :: IntMap (Set InputRef)
    -- ^ a name a CONSIDER's pattern binds, and the inputs of the scrutinee it
    -- stands for
  , askBoundTo :: IntMap (Set InputRef)
    -- ^ the same, to the field, as Ask reads them ('deepInputRefs')
  , drawLanes  :: Bool
    -- ^ whether a BOOLEAN CONSIDER, IF or BRANCH is drawn as lanes, or as one
    -- box
  , expanding  :: Set L4.Syntax.Unique
    -- ^ the rules whose calls are being drawn open here: a call of one of
    -- them is drawn as one box
  , opening    :: Bool
    -- ^ whether a call may be drawn open here: not in a call's arguments,
    -- which are evaluated, not drawn
  , counted    :: Bool
    -- ^ inside a call drawn open, where each box counts against
    -- 'expansionRoom'
  , context    :: Expr Resolved -> Expr Resolved
    -- ^ what a box drawn here is read inside: the WHEREs around it and the
    -- arms of the CONSIDERs it is in, whose patterns bind names it may read
    -- ('atomExprs')
  , valueMode  :: Bool
    -- ^ drawing a rule that works out a value as whether it is worked out
    -- ('valueLadderByName'), not a yes or no
  }

-- | The env a rule's drawing starts in.
initialEnv :: VizEnv
initialEnv = MkVizEnv { localDecls = [], boundTo = Map.empty, askBoundTo = Map.empty, drawLanes = True, expanding = Set.empty, opening = True, counted = False, context = id, valueMode = False }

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
  , atomExprs      :: IntMap (Expr Resolved)
    -- ^ each box, as an expression of the rule's inputs: what it asks, inside
    -- what it is read in ('context'). A lane's is whether its arm is the one
    -- taken. Ask works a box out from the inputs given with it.
  , atomAskRefs    :: IntMap (Set InputRef)
    -- ^ each box's inputs, to the field, as Ask asks for them: every input
    -- the box reads ('deepInputRefs'), and of a call drawn open, the inputs
    -- of the boxes it is drawn as. 'atomInputRefs' (which the atomIds are
    -- made of) reads only the box's own operands.
  , missingCases   :: MissingCases
  , openCalls      :: !Bool
    -- ^ the editor's drawing: a call of a boolean rule of the module is drawn
    -- open ('openCall'), a call is labelled as written, and a call of @elem@
    -- says its phrase ('callPhrase')
  , callees        :: StrictMap.Map L4.Syntax.Unique Callee
  , imported       :: StrictMap.Map L4.Syntax.Unique Callee
    -- ^ the rules of the modules this one imports ('importedCallees'), drawn
    -- open as the module's own are
  , expansionRoom  :: !Int
    -- ^ how many more boxes the calls drawn open may add
  , valueInputs    :: IntMap Text
    -- ^ the rule's inputs, by unique, as written
  , valueOutcomes  :: IntSet
    -- ^ in the drawing of a rule that works out a value ('valueLadderByName'),
    -- the atom of each way the value can come out: never asked, never worked
    -- out
  , outcomeByText  :: StrictMap.Map Text Int
    -- ^ the outcome of each constant drawn, by how it prints: the same
    -- constant in two places is one outcome
  , givenAtoms     :: StrictMap.Map InputRef Int
    -- ^ in the same drawing, the atom that says an input, or a field of one,
    -- is given, by the input: worked out as soon as it is ('givenAtom')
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
  , atomExprs = Map.empty
  , atomAskRefs = Map.empty
  , missingCases = cases
  , openCalls = False
  , callees = StrictMap.empty
  , imported = StrictMap.empty
  , expansionRoom = callExpansionBudget
  , valueInputs = Map.empty
  , valueOutcomes = IntSet.empty
  , outcomeByText = StrictMap.empty
  , givenAtoms = StrictMap.empty
  }

------------------------------------------------------
-- Monad operations
------------------------------------------------------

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
getShouldSimplify = use #shouldSimplify

getSubstitution :: Viz TC.Substitution
getSubstitution = use #substitution

getModuleUri :: Viz NormalizedUri
getModuleUri = use #moduleUri

getLocalDecls :: Viz [LocalDecl Resolved]
getLocalDecls = asks (.localDecls)

withLocalDecls :: [LocalDecl Resolved] -> Viz a -> Viz a
withLocalDecls newDecls = local (\env -> env { localDecls = newDecls <> env.localDecls })

-- | Read these names, bound by a CONSIDER's pattern, as the scrutinee's inputs.
withBound :: [L4.Syntax.Unique] -> Set InputRef -> Set InputRef -> Viz a -> Viz a
withBound us refs askRefs = local \ env -> env
  { boundTo = foldr (\u -> Map.insert u.unique refs) env.boundTo us
  , askBoundTo = foldr (\u -> Map.insert u.unique askRefs) env.askBoundTo us
  }

-- | An atom that reads a name a pattern bound reads the scrutinee's inputs
-- instead: @c's x@ under @WHEN JUST c@ of @CONSIDER worker's certificate@ is
-- @worker@'s @certificate.x@.
rebindInputRefs :: IntMap (Set InputRef) -> Set InputRef -> Set InputRef
rebindInputRefs bound
  | Map.null bound = id
  | otherwise = foldMap \r -> case Map.lookup r.rootUnique bound of
      Nothing -> Set.singleton r
      Just srefs -> case Set.toList srefs of
        [s] -> Set.singleton (MkInputRef s.rootUnique (s.path <> r.path))
        _   -> srefs

rebound :: Set InputRef -> Viz (Set InputRef)
rebound refs = asks (\env -> rebindInputRefs env.boundTo refs)

getExpandedType :: Type' Resolved -> Viz (Type' Resolved)
getExpandedType ty = do
  subst <- getSubstitution
  uri <- getModuleUri
  pure $ TC.applyFinalSubstitution subst uri ty

recordAtomInputRefs :: Int -> Set InputRef -> Viz ()
recordAtomInputRefs uniq refs = do
  #atomDeps %= Map.insertWith (<>) uniq (IntSet.fromList (map (.rootUnique) (Set.toList refs)))
  #atomInputRefs %= Map.insertWith (<>) uniq refs

-- | What the box asks, read where it is drawn ('context'). An atom drawn more
-- than once keeps its first.
recordAtomExpr :: Int -> Expr Resolved -> Viz ()
recordAtomExpr uniq e = do
  ctx <- asks (.context)
  #atomExprs %= Map.insertWith (\ _new old -> old) uniq (ctx e)
  refs <- deepInputRefs Set.empty e
  #atomAskRefs %= Map.insertWith (\ _new old -> old) uniq refs

-- | A call drawn open is asked as the boxes it is drawn as: its inputs are
-- theirs ('atomAskRefs').
askThroughCall :: Int -> Maybe IRExpr -> Viz ()
askThroughCall uniq = \case
  Nothing -> pure ()
  Just drawn -> do
    asked <- use #atomAskRefs
    let inner = Set.unions [ Map.findWithDefault Set.empty u asked | u <- VizExpr.boxUniques drawn ]
    #atomAskRefs %= Map.insert uniq inner

-- | Read what is drawn inside as inside this.
within :: (Expr Resolved -> Expr Resolved) -> Viz a -> Viz a
within wrap = local (\ env -> env {context = env.context . wrap})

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
    Just decide -> fmap fst $ visualizeDecideWithState Nothing noMissingCases uri uriText version mod' subst simplify decide

-- | Visualize a specific DECIDE by function name.
-- Returns Nothing if the function is not found or not visualizable.
visualizeByName :: NormalizedUri -> Text -> Int -> Module Resolved -> TC.Substitution -> Bool -> Text -> Either VizError RenderAsLadderInfo
visualizeByName uri uriText version mod' subst simplify targetName =
  fmap fst $ visualizeByNameWithState uri uriText version mod' subst simplify targetName

-- | Like 'visualizeByName' but also returns the 'VizState'
-- (needed for query plan computation).
visualizeByNameWithState :: NormalizedUri -> Text -> Int -> Module Resolved -> TC.Substitution -> Bool -> Text -> Either VizError (RenderAsLadderInfo, VizState)
visualizeByNameWithState = visualizeByNameWithStateAndCases noMissingCases

-- | 'visualizeByName', with the cases the checker found missing from the
-- module's CONSIDERs ('Lanes.missingCasesFrom' of its warnings). Without them
-- every CONSIDER is drawn as if it covered every case.
visualizeByNameWithCases :: MissingCases -> NormalizedUri -> Text -> Int -> Module Resolved -> TC.Substitution -> Bool -> Text -> Either VizError RenderAsLadderInfo
visualizeByNameWithCases cases uri uriText version mod' subst simplify targetName =
  fmap fst $ visualizeByNameWithStateAndCases cases uri uriText version mod' subst simplify targetName

-- | 'visualizeByNameWithState', with the missing cases.
visualizeByNameWithStateAndCases :: MissingCases -> NormalizedUri -> Text -> Int -> Module Resolved -> TC.Substitution -> Bool -> Text -> Either VizError (RenderAsLadderInfo, VizState)
visualizeByNameWithStateAndCases = visualizeByNameWith Nothing

-- | The editor's drawing of a rule ('visualizeByNameWithStateAndCases'): a
-- call of a boolean rule of the module is drawn open, and a call is labelled
-- as written. The query plan the editor asks with is drawn the same way, so
-- its questions read as the drawing does.
--
-- The rules of the modules it imports ('importedCallees') are drawn open too.
editorLadderByName :: StrictMap.Map L4.Syntax.Unique Callee -> MissingCases -> NormalizedUri -> Text -> Int -> Module Resolved -> TC.Substitution -> Bool -> Text -> Either VizError (RenderAsLadderInfo, VizState)
editorLadderByName imports = visualizeByNameWith (Just imports)

-- | 'Just' the imported rules: the editor's drawing ('editorLadderByName').
visualizeByNameWith :: Maybe (StrictMap.Map L4.Syntax.Unique Callee) -> MissingCases -> NormalizedUri -> Text -> Int -> Module Resolved -> TC.Substitution -> Bool -> Text -> Either VizError (RenderAsLadderInfo, VizState)
visualizeByNameWith open cases uri uriText version mod' subst simplify targetName =
  case findDecideByName mod' targetName of
    Nothing -> Left InvalidProgramNoDecidesFound
    Just decide -> visualizeDecideWithState open cases uri uriText version mod' subst simplify decide

-- | Internal: visualize a specific Decide, returning both the info and state.
visualizeDecideWithState :: Maybe (StrictMap.Map L4.Syntax.Unique Callee) -> MissingCases -> NormalizedUri -> Text -> Int -> Module Resolved -> TC.Substitution -> Bool -> Decide Resolved -> Either VizError (RenderAsLadderInfo, VizState)
visualizeDecideWithState open cases uri uriText version mod' subst simplify decide =
  let initialState = (mkInitialState cases uri mod' subst simplify) { openCalls = isJust open, imported = fromMaybe StrictMap.empty open }
      verDocId = MkVersionedDocId uriText version
      (result, finalState) = (vizProgram verDocId decide).getViz initialEnv initialState
  in fmap (, finalState) result

-- | A rule that works out a value, not yes or no, drawn as whether it is
-- worked out, for the Interview's query plan ("L4.Decision.Ask"). Its IFs,
-- CONSIDERs and BRANCHes are drawn as a ladder's lanes, their conditions as
-- the ladder draws them; each part of the value that has no such choice in it
-- is drawn as its outcome ('getValueOutcomes'), and of each input or field of
-- one it reads, an atom that says it is given ('getGivenAtoms'): the value is
-- worked out once nothing is left open but which outcome it is. A call of a
-- rule of the module, or of one it imports, is drawn open, so that a call
-- that reads one field of an input asks for that field.
valueLadderByName :: StrictMap.Map L4.Syntax.Unique Callee -> MissingCases -> NormalizedUri -> Module Resolved -> TC.Substitution -> Text -> Either VizError (RenderAsLadderInfo, VizState)
valueLadderByName imports cases uri mod' subst targetName =
  case findDecideByName mod' targetName of
    Nothing -> Left InvalidProgramNoDecidesFound
    Just decide ->
      let st0 = (mkInitialState cases uri mod' subst False) {openCalls = True, imported = imports}
          (result, st) = (vizProgram (MkVersionedDocId "" 0) decide).getViz initialEnv {valueMode = True} st0
      in fmap (, st) result

-- | The outcomes of a rule that works out a value ('valueLadderByName').
getValueOutcomes :: VizState -> IntSet
getValueOutcomes = (.valueOutcomes)

-- | The atoms that say an input is given, each with its input
-- ('valueLadderByName').
getGivenAtoms :: VizState -> IntMap InputRef
getGivenAtoms st = Map.fromList [ (u, r) | (r, u) <- StrictMap.toList st.givenAtoms ]

-- | Get atom dependency map from VizState.
getAtomDeps :: VizState -> IntMap IntSet
getAtomDeps = (.atomDeps)

-- | Get atom input references from VizState.
getAtomInputRefs :: VizState -> IntMap (Set InputRef)
getAtomInputRefs = (.atomInputRefs)

-- | Each box as an expression of the rule's inputs ('atomExprs').
getAtomExprs :: VizState -> IntMap (Expr Resolved)
getAtomExprs = (.atomExprs)

-- | Each box's inputs as Ask asks for them ('atomAskRefs').
getAtomAskRefs :: VizState -> IntMap (Set InputRef)
getAtomAskRefs = (.atomAskRefs)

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
      let initialState = mkInitialState noMissingCases nuri mod' sub False  -- simplify=False for checking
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

-- | Does the rule work out something other than yes or no? Such a rule is no
-- ladder ('InvalidDecideMustHaveBoolRetType'), and the Interview asks it by
-- working it out ("L4.Decision.Ask").
returnsValue :: NormalizedUri -> Module Resolved -> TC.Substitution -> Decide Resolved -> Bool
returnsValue uri mod' subst (MkDecide _ _ _ body) =
  case fst ((hasBooleanType (getAnno body)).getViz initialEnv (mkInitialState noMissingCases uri mod' subst False)) of
    Right boolean -> not boolean
    Left _ -> False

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
vizProgram verDocId decide = (\fd -> MkRenderAsLadderInfo verDocId fd Nothing) <$> translateDecide decide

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

-- | The line a DECIDE starts on (its GIVEN, when it has one), from 1.
decideLine :: Decide Resolved -> Maybe Int
decideLine d = (.start.line) <$> rangeOf d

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
-- cannot be read back, or has a comment in it.
writtenAt :: (HasSrcRange a, ToConcreteNodes PosToken a) => a -> Maybe (SrcPos, Text)
writtenAt x = do
  range <- rangeOf x
  t <- either (const Nothing) Just (exactprint x)
  guard (not ("--" `Text.isInfixOf` t))
  let ws = Text.words t
  guard (not (null ws))
  pure (range.start, Text.unwords ws)

------------------------------------------------------
-- Calls drawn open
------------------------------------------------------

-- | A rule of the module, or of a module it imports, as a call of it is drawn
-- open: its head, its parameters in the order a call gives them, and its body.
data Callee = MkCallee
  { form   :: AppForm Resolved
  , params :: [L4.Syntax.Unique]
  , body   :: Expr Resolved
    -- ^ its types read with its own module's substitution, so that they read
    -- the same in a drawing of another module's rule
  , written :: Expr Resolved
    -- ^ the body, its types not read, for what it says ('memberPhrase'): no
    -- text shows them, and reading those of a long list takes a hundred times
    -- as long as its text
  , returnsBoolean :: Bool
  }

-- | A module's rules, by their names' uniques, read with the module's own
-- substitution. A rule written with LETs has them read through, as the rule's
-- own drawing has.
calleesOf :: NormalizedUri -> TC.Substitution -> Module Resolved -> StrictMap.Map L4.Syntax.Unique Callee
calleesOf uri subst = StrictMap.fromList . foldTopLevelDecides \ (MkDecide _ _ form@(MkAppForm _ n args _) body0) ->
  let readThrough = either (const body0) id (Transform.inlineLetsForViz body0)
      body = carameliseExpr (TC.applyFinalSubstitution subst uri readThrough)
  in [ ( getUnique n
       , MkCallee
           { form
           , params = map getUnique args
           , body
           , written = carameliseExpr readThrough
           , returnsBoolean = booleanTyped (getAnno body)
           }
       ) ]

-- | The rules of the modules a file imports ('calleesOf' each), by module
-- name: a call of one is drawn open as a call of a rule of the file is. The
-- libraries L4 comes with are not: their rules are drawn as they are called.
importedCallees :: [(Text, NormalizedUri, TC.Substitution, Module Resolved)] -> StrictMap.Map L4.Syntax.Unique Callee
importedCallees mods = foldMap (\ (_, uri, subst, m) -> calleesOf uri subst m)
  [ x | x@(name, _, _, _) <- mods, name `notElem` embeddedLibraryNames ]

-- | Is this, as typed, a BOOLEAN? Read off a type no substitution is left to
-- apply to ('calleesOf').
booleanTyped :: Anno -> Bool
booleanTyped = \case
  Anno {extra = Extension {resolvedInfo = Just (TypeInfo (TyApp _ (Ref _ u _) []) _)}} -> u == TC.booleanUnique
  _ -> False

-- | The rule's body with the call's arguments in place of its parameters, or
-- 'Nothing' when the call does not give every parameter, or the body applies a
-- parameter (one that is a function). Where the body reads a field of a
-- record the call gives written out, it reads what the record says there
-- (@(Member WITH years IS y)'s years@ is @y@), and a call in it of a rule that
-- works out a value, given such a record, is read through
-- ('readThroughRecords'). One pass over the rule's body: the arguments are
-- not gone through again, so calls nested in calls cost no more than they add.
calleeBody :: StrictMap.Map L4.Syntax.Unique Callee -> Callee -> [Expr Resolved] -> Maybe (Expr Resolved)
calleeBody = calleeBodyWithin recordFuel

calleeBodyWithin :: Int -> StrictMap.Map L4.Syntax.Unique Callee -> Callee -> [Expr Resolved] -> Maybe (Expr Resolved)
calleeBodyWithin fuel callees callee args
  | length callee.params /= length args = Nothing
  | anyOf (cosmosOf (gplate @(Expr Resolved))) applies callee.body = Nothing
  | otherwise = Just (substituteReading fuel callees (zip callee.params args) callee.body)
  where
    given = StrictMap.fromList (zip callee.params args)
    applies = \case
      App _ (Ref _ u _) (_ : _) -> StrictMap.member u given
      _ -> False

-- | The names given in place, in one pass: a field of a record written out
-- read where it is read, and a call of a rule that works out a value, given
-- a record written out, read through ('calleeBody').
substituteReading :: Int -> StrictMap.Map L4.Syntax.Unique Callee -> [(L4.Syntax.Unique, Expr Resolved)] -> Expr Resolved -> Expr Resolved
substituteReading fuel callees binds = transformOf (gplate @(Expr Resolved)) (readCall fuel callees . readField . inPlace)
  where
    given = StrictMap.fromList binds
    inPlace = \case
      App _ (Ref _ u _) [] | Just a <- StrictMap.lookup u given -> a
      x -> x

-- | How deep calls given records are read through, each inside the last.
recordFuel :: Int
recordFuel = 8

-- | A field of a record written out where it is read: @(Model WITH x IS a)'s
-- x@ is @a@. A call given a record has its rule's inputs read this way, so
-- its boxes name what the caller gave.
readField :: Expr Resolved -> Expr Resolved
readField = \case
  Proj _ (AppNamed _ _ fields _) f
    | a : _ <- [ a | MkNamedExpr _ n a <- fields, getUnique n == getUnique f ] -> a
  x -> x

-- | A call of a rule that works out a value (not a BOOLEAN), given a record
-- written out, read through: @`cumulative compute of` (Model WITH …)@ is what
-- the rule works out, in the record's fields. A call given names is left as
-- written.
readThroughRecords :: StrictMap.Map L4.Syntax.Unique Callee -> Expr Resolved -> Expr Resolved
readThroughRecords callees = transformOf (gplate @(Expr Resolved)) (readCall recordFuel callees . readField)

readCall :: Int -> StrictMap.Map L4.Syntax.Unique Callee -> Expr Resolved -> Expr Resolved
readCall fuel callees = \case
  App _ (Ref _ u _) args
    | fuel > 0
    , any isRecord args
    , Just callee <- StrictMap.lookup u callees
    , not callee.returnsBoolean
    , Just body <- calleeBodyWithin (fuel - 1) callees callee args -> body
  x -> x
  where
    isRecord = \case
      AppNamed {} -> True
      _ -> False

-- | A CONSIDER of a value that a WHERE, or a rule the drawing can read
-- ('Callee'), works out, read through it: the CONSIDERs and IFs that value
-- is made of are drawn in its place, and where one of them gives a value
-- whose constructor is known (@JUST x@, @NOTHING@, a case of an enumeration),
-- the arm of this CONSIDER that the value matches is drawn there, its names
-- given what the value holds. 'Nothing' when there is nothing to read
-- through. Also the definitions read, which a drawing of the result must not
-- read again.
unfoldConsider
  :: StrictMap.Map L4.Syntax.Unique Callee
  -> [LocalDecl Resolved]
  -> Set L4.Syntax.Unique   -- ^ definitions not to read (being drawn already)
  -> Module Resolved
  -> Anno -> Expr Resolved -> [Branch Resolved]
  -> Maybe (Expr Resolved, Set L4.Syntax.Unique)
unfoldConsider callees locals0 skip m ann0 scrutinee0 branches0 =
  case runState (caseOf (8 :: Int) locals0 ann0 branches0 scrutinee0) (Set.empty, False) of
    (Just e, (used, False)) -> Just (e, used)
    _ -> Nothing
  where
    -- A CONSIDER (its annotation and its arms) of this value: 'Nothing' when
    -- there is nothing to read through.
    -- The state: the definitions read, and whether some part of the value is
    -- known (a literal, a constructor) but no arm can be told to match it:
    -- then the drawing would hold a CONSIDER of a value written out, and
    -- reading through is given up.
    caseOf :: Int -> [LocalDecl Resolved] -> Anno -> [Branch Resolved] -> Expr Resolved -> State (Set L4.Syntax.Unique, Bool) (Maybe (Expr Resolved))
    caseOf 0 _ _ _ _ = pure Nothing
    caseOf n locals ann branches s = case s of
      -- The value is a CONSIDER's: each of its arms gives this CONSIDER's
      -- arms the value it gives. Itself a CONSIDER of a value read through,
      -- it is read through in turn.
      Consider a s' bs -> do
        bs' <- for bs \ (MkBranch ba lhs e) -> MkBranch ba lhs <$> into e
        inner <- caseOf (n - 1) locals (retype a) bs' s'
        pure (Just (fromMaybe (Consider (retype a) s' bs') inner))
      IfThenElse a c t f -> (\t' f' -> Just (IfThenElse (retype a) c t' f')) <$> into t <*> into f
      MultiWayIf a gs f -> (\gs' f' -> Just (MultiWayIf (retype a) gs' f'))
        <$> for gs (\ (MkGuardedExpr ga c e) -> MkGuardedExpr ga c <$> into e)
        <*> into f
      Where a e ds -> fmap (\e' -> Where (retype a) e' ds) <$> caseOf n (ds <> locals) ann branches e
      _ | Just r <- select branches s -> pure (Just r)
      App _ (Ref _ u _) args
        | not (Set.member u skip)
        , Just body <- definition locals u args -> do
            modify (first (Set.insert u))
            caseOf (n - 1) locals ann branches body
      _ -> pure Nothing
      where
        -- A part of the value that gives this CONSIDER's arms is a BOOLEAN,
        -- as the CONSIDER is.
        retype :: Anno -> Anno
        retype a = a {extra = a.extra {resolvedInfo = ann.extra.resolvedInfo}}
        into e = caseOf (n - 1) locals ann branches e >>= \case
          Just e' -> pure e'
          Nothing -> do
            when (known e) (modify (second (const True)))
            pure (Consider ann e branches)
        known = \case
          Lit {} -> True
          App _ c _ -> Set.member (getUnique c) (constructorsOf branches)
          _ -> False

    -- What a name and the arguments of a call of it stand for: a WHERE's
    -- definition, or a rule's body.
    definition locals u args =
      listToMaybe
        [ substituteReading recordFuel callees (zip (map getUnique ps) args) body
        | LocalDecide _ (MkDecide _ _ (MkAppForm _ n ps _) body) <- locals
        , getUnique n == u
        , length ps == length args
        ]
      <|> (StrictMap.lookup u callees >>= \c -> calleeBody callees c args)

    -- A value whose constructor is known: the first arm it matches, with what
    -- it holds in place of the names the arm's pattern binds.
    select :: [Branch Resolved] -> Expr Resolved -> Maybe (Expr Resolved)
    select branches = \case
      v@(App _ c _) | Set.member (getUnique c) (constructorsOf branches) -> firstArm (constructorsOf branches) v branches
      v@(Lit {}) -> firstArm (constructorsOf branches) v branches
      _ -> Nothing

    constructorsOf :: [Branch Resolved] -> Set L4.Syntax.Unique
    constructorsOf branches = Set.fromList $
      [TC.trueUnique, TC.falseUnique, TC.justUnique, TC.nothingUnique]
      <> maybe [] (map (.unique)) (Lanes.constructorsOfPatterns m pats)
      <> concatMap patternHeads pats
      where pats = [ p | MkBranch _ (When _ p) _ <- branches ]
    patternHeads = \case
      PatApp _ c ps -> getUnique c : concatMap patternHeads ps
      PatExpr _ (App _ c []) -> [getUnique c]
      PatCons _ a b -> patternHeads a <> patternHeads b
      _ -> []

    firstArm _ _ [] = Nothing
    firstArm ctors v (MkBranch _ lhs body : rest) = case lhs of
      Otherwise _ -> Just body
      When _ p -> case matchPattern ctors p v of
        Matches binds -> Just (substituteNames binds body)
        Fails -> firstArm ctors v rest
        Unknown -> Nothing

    matchPattern :: Set L4.Syntax.Unique -> Pattern Resolved -> Expr Resolved -> Match
    matchPattern ctors p v = case p of
      PatVar _ n -> Matches [(getUnique n, v)]
      PatLit _ l -> literal l
      PatExpr _ (Lit _ l) -> literal l
      PatExpr _ (App a c []) -> matchPattern ctors (PatApp a c []) v
      PatApp _ c ps -> case v of
        App _ c' vs
          | Set.member (getUnique c') ctors ->
              if getUnique c /= getUnique c' then Fails
              else if length ps /= length vs then Unknown
              else foldr (alsoMatches . uncurry (matchPattern ctors)) (Matches []) (zip ps vs)
        _ -> Unknown
      _ -> Unknown
      where
        literal l = case v of
          Lit _ l' | sameLiteral l l' -> Matches []
                   | otherwise -> Fails
          _ -> Unknown
        sameLiteral (NumericLit _ a) (NumericLit _ b) = a == b
        sameLiteral (StringLit _ a) (StringLit _ b) = a == b
        sameLiteral _ _ = False

    alsoMatches Fails _ = Fails
    alsoMatches _ Fails = Fails
    alsoMatches Unknown _ = Unknown
    alsoMatches _ Unknown = Unknown
    alsoMatches (Matches a) (Matches b) = Matches (a <> b)

data Match = Matches [(L4.Syntax.Unique, Expr Resolved)] | Fails | Unknown

-- | These names, each read as the expression given for it.
substituteNames :: [(L4.Syntax.Unique, Expr Resolved)] -> Expr Resolved -> Expr Resolved
substituteNames [] = id
substituteNames binds = transformOf (gplate @(Expr Resolved)) \case
  App _ (Ref _ u _) [] | Just a <- lookup u binds -> a
  x -> x

-- | A call of a rule of the module as its rule's head reads
-- ('decideHead'), with the call's arguments in place of its parameters:
-- @applicant `is independent`@, where the printer gives
-- @`_ is independent` OF applicant@. Any other call is printed.
callAsWritten :: StrictMap.Map L4.Syntax.Unique Callee -> Expr Resolved -> Text
callAsWritten callees e = fromMaybe (prettyLayout e) case e of
  App _ (Ref _ u _) args@(_ : _) -> do
    callee <- StrictMap.lookup u callees
    let MkAppForm _ _ ps _ = callee.form
    headWith callee.form (zipWith argumentText ps args)
  _ -> Nothing

-- | A call of the prelude's @elem@ as the phrase it reads, for the box that
-- stands for the call ('VizExpr.MemberPhrase'): its first argument as
-- written, the prelude's words for it, and its second argument as written: a
-- list written out in the call, or in the definition of the name it is given,
-- as its items; anything else (an input, a field, a list worked out) as it is
-- written. 'Nothing' for any other call. The prelude's @elem@ is the rule
-- named @elem@ whose unique is in a module whose file is called @prelude.l4@
-- (as 'L4.Nlg.daydateLiteral' knows daydate's): a rule called @elem@ in
-- another file is not it. A file of the user's own called @prelude.l4@ passes
-- the same test, so an @elem@ in one is read as the prelude's (the same
-- limit as daydate's and as @fromPrelude@ in "L4.Export.Document").
memberPhrase :: StrictMap.Map L4.Syntax.Unique Callee -> Expr Resolved -> Maybe VizExpr.MemberPhrase
memberPhrase callees = \case
  App _ f [x, l] | preludeElem f ->
    let (list, items) = case l of
          List _ es@(_ : _) -> (Nothing, Just (map asWritten es))
          App _ (Ref _ u _) []
            | Just callee <- StrictMap.lookup u callees
            , null callee.params
            , List _ es@(_ : _) <- callee.written -> (Just (asWritten l), Just (map asWritten es))
          _ -> (Just (asWritten l), Nothing)
    in Just (VizExpr.MkMemberPhrase {member = asWritten x, words = elemWords, list, items})
  _ -> Nothing
  where
    preludeElem f =
      "/prelude.l4" `Text.isSuffixOf` (fromNormalizedUri (getUnique f).moduleUri).getUri
        && unqualifiedRawNameToText (rawName (getActual f)) == "elem"
    -- On one line: as the source has it, or, where it cannot be read back (a
    -- comment in it), as it prints. Without the brackets that enclose all of
    -- it, and without the comma that follows an item of a list.
    asWritten a = unbracketed (Text.dropWhileEnd (== ' ') (dropComma (fromMaybe (Text.unwords (Text.words (prettyLayout a))) (source a))))
    -- The source's text, unless part of it stands in another place (an
    -- argument put for a parameter: its rule's operators and brackets hang on
    -- the name that is gone), or it has a comment, an annotation or a ditto.
    source a = do
      (_, t) <- writtenAt a
      whole <- rangeOf a
      let inside r = r.moduleUri == whole.moduleUri && r.start >= whole.start && r.end <= whole.end
      guard (all (maybe False inside . rangeOf) (toListOf (cosmosOf (gplate @(Expr Resolved))) a))
      guard (not (any (`Text.isInfixOf` t) ["{-", "@", "^"]))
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
-- among the callees ('importedCallees').
elemWords :: Text
elemWords = "is one of"

-- | An argument of a call, in a head: a name, a literal or a field of one as
-- written, anything else printed, in brackets (@`is even` (n MINUS 1)@). The
-- source's text of a larger expression need not read back whole. A record
-- written out, or anything longer than a short phrase, is the parameter's own
-- name (@member `may borrow rare books under` policy@): the boxes in the frame
-- say what it holds.
argumentText :: Resolved -> Expr Resolved -> Text
argumentText param a
  | plain a, Just (_, t) <- writtenAt a = t
  | AppNamed {} <- a = paramText
  | Text.length printed > 40 || Text.any (== '\n') printed = paramText
  | Text.any (== ' ') printed = "(" <> printed <> ")"
  | otherwise = printed
  where
    printed = prettyLayout a
    paramText = maybe (mkPrettyVizName param).label snd (writtenAt param)
    plain = \case
      App _ _ [] -> True
      Lit _ _ -> True
      Proj _ x _ -> plain x
      _ -> False

-- | The most boxes the calls drawn open in one drawing may add, in all.
callExpansionBudget :: Int
callExpansionBudget = 400

translateDecide :: Decide Resolved -> Viz FunDecl
translateDecide asWritten@(MkDecide _ (MkTypeSig _ givenSig _) appForm@(MkAppForm _ funResolved appArgs _) body0) = do
  -- Asked before anything is read through: a rule that returns a number is not
  -- too large to draw, it is not a ladder at all.
  valueMode <- asks (.valueMode)
  unless valueMode $ unlessM (hasBooleanType (getAnno body0)) $
    throwError InvalidDecideMustHaveBoolRetType
  -- A rule written as DECIDE clauses is drawn as the CONSIDER it stands for.
  -- Whether it was is read off the rule as written (the parser records its
  -- clauses on it), not off its body.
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
    -- Too big to read through. Clauses are refused: drawn as they stand they
    -- would be one leaf that asks nothing. Anything else is drawn as written:
    -- a LET the drafter wrote is never read through.
    Left _ | readsThrough -> throwError (ClauseGroupTooLong Transform.letInliningNodeBudget)
           | otherwise    -> pure body0

  let funName = mkPrettyVizName funResolved
  assign #functionName funName.label
  assign #valueInputs (Map.fromList [ (p.unique, p.label) | p <- paramNamesFromGivens givenSig appArgs ])
  assign #defsForInlining =<< collectDefsForInlining
  imported <- use #imported
  assign #callees =<< (\ uri subst m -> calleesOf uri subst m <> imported) <$> use #moduleUri <*> use #substitution <*> use #module'
  shouldSimplify <- getShouldSimplify
  vid <- getFresh
  -- A call of the rule itself, in its own body, is a box: the rule is already
  -- drawn.
  open <- use #openCalls
  callees <- use #callees
  let readThrough = if open then readThroughRecords callees else id
  vizBody <- local (\env -> env {expanding = Set.insert (getUnique funResolved) env.expanding}) $
    withinClauseBudget readsThrough (translateExpr shouldSimplify (readThrough (carameliseExpr body)))
  -- The same limit on what is drawn as where a CONSIDER is drawn as rows (see
  -- 'Transform.clauseGroupLadderBudget'). A rule that was not written as
  -- clauses, or whose first clause names each input as the GIVEN does (or is
  -- @_@), is drawn as it always was.
  when (readsThrough && VizExpr.irExceeds Transform.clauseGroupLadderBudget vizBody) $
    throwError (ClauseGroupTooLarge Transform.clauseGroupLadderBudget)
  pure $ MkFunDecl vid funName (paramNamesFromGivens givenSig appArgs) vizBody (decideHead appForm) (decideLine asWritten)
  where
    paramNamesFromGivens :: GivenSig Resolved -> [Resolved] -> [VizExpr.Name]
    paramNamesFromGivens (MkGivenSig _ optionallyTypedNames) args =
      let fromGivens = mkPrettyVizName . getResolved <$> optionallyTypedNames
          fromAppArgs = mkPrettyVizName <$> args
      in Map.elems $ Map.fromList [(p.unique, p) | p <- fromGivens <> fromAppArgs]

    getResolved :: OptionallyTypedName Resolved -> Resolved
    getResolved (MkOptionallyTypedName _ paramName _) = paramName

-- | Simplified, the expression is simplified first, and so is each arm of a
-- CONSIDER, IF or BRANCH in it, which the simplifier does not look into.
translateExpr :: Bool -> Expr Resolved -> Viz IRExpr
translateExpr simp = go . prep
  where
    prep :: Expr Resolved -> Expr Resolved
    prep = if simp then Transform.simplify else id

    go :: Expr Resolved -> Viz IRExpr
    go e = asks (.valueMode) >>= \ valueMode -> if valueMode then goValue e else goYesNo e

    goYesNo :: Expr Resolved -> Viz IRExpr
    goYesNo e = case e of
      Not _ negand -> do
        vid <- getFresh
        VizExpr.Not vid <$> go negand

      And {} -> do
        vid <- getFresh
        VizExpr.And vid <$> traverse go (scanAnd e)

      Or {} -> do
        vid <- getFresh
        VizExpr.Or vid <$> traverse go (scanOr e)

      Where a e' ds ->
        withLocalDecls ds $ within (\ x -> Where a x ds) $ go e'

      Inert _ txt coreCtx -> do
        vid <- getFresh
        let inertCtx = case coreCtx of
              InertCtxAnd  -> InertAnd
              InertCtxOr   -> InertOr
              InertCtxNone -> InertAnd
        pure $ VizExpr.InertE vid txt inertCtx

      App _ resolved [] -> do
        vid <- getFresh
        let vname = mkPrettyVizName resolved
        case getUnique resolved of
          u | u == TC.trueUnique  -> pure $ VizExpr.TrueE vid vname
            | u == TC.falseUnique -> pure $ VizExpr.FalseE vid vname
          _ -> do
            recordAtomExpr vname.unique e
            leaf <- openCall e =<< varLeaf vid vname resolved
            askThroughCall vname.unique (VizExpr.expansionOfLeaf leaf)
            pure leaf

      App appAnno _fnResolved args -> do
        fnOfAppIsFnFromBooleansToBoolean <- and <$> traverse hasBooleanType (appAnno : map getAnno args)
        if fnOfAppIsFnFromBooleansToBoolean
          then do
            vid <- getFresh
            label <- callLabel e
            let uniq = Lanes.syntheticUnique vid.id
                vname = VizExpr.MkName uniq label
            refs <- freeInputRefsExpanded Set.empty e
            recordAtomInputRefs uniq refs
            recordAtomExpr uniq e
            functionName <- use #functionName
            let atomId = generateAtomId functionName (prettyLayout e) refs
            -- A call drawn open shows its rule's body, its arguments in
            -- place. One that is not is one box: its arguments are
            -- evaluated, not drawn, so no call in them is drawn open.
            expansion <- expansionOf e
            askThroughCall uniq expansion
            args' <- case expansion of
              Just _ -> pure []
              Nothing -> local (\env -> env {opening = False}) (traverse go args)
            pure (VizExpr.App vid vname args' atomId expansion)
          else do
            leaf <- openCall e =<< leafWithLabel (callLabel e) e
            for_ (VizExpr.leafUnique leaf) \ u -> askThroughCall u (VizExpr.expansionOfLeaf leaf)
            pure leaf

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

      _ -> leafFromExpr e

    -- | 'unfoldConsider', drawn, where calls are drawn open. Its boxes count
    -- as a call's do: past 'callExpansionBudget', the CONSIDER is drawn as
    -- written.
    unfoldedConsider :: Anno -> Expr Resolved -> [Branch Resolved] -> Viz (Maybe IRExpr)
    unfoldedConsider ann scrutinee branches = do
      open <- use #openCalls
      env <- ask
      boolean <- hasBooleanType ann
      if not (open && env.opening && env.drawLanes && boolean) then pure Nothing else do
        callees <- use #callees
        mod' <- use #module'
        case unfoldConsider callees env.localDecls env.expanding mod' ann scrutinee branches of
          Nothing -> pure Nothing
          Just (e', read') -> do
            before <- get
            let inside env' = env' {expanding = read' <> env'.expanding, counted = True}
            (Just <$> local inside (go e'))
              `catchError` \_ -> Nothing <$ put before

    -- | A call drawn open: 'expansionOf' on a leaf.
    openCall :: Expr Resolved -> IRExpr -> Viz IRExpr
    openCall e leaf = (`VizExpr.withExpansion` leaf) <$> expansionOf e

    -- | In the editor's drawing ('openCalls'), a call of a boolean rule of the
    -- module carries the rule's body with the call's arguments in place,
    -- drawn here, in the caller's drawing: the editor draws the call open.
    -- A call of a rule it is already inside (a recursive rule) is not, nor
    -- one in a call's arguments, nor one that, simplified, would grow past
    -- 'Transform.simplifiedLadderBudget': such a call is one box, as it
    -- always was. Every box drawn inside a call counts, and once the calls
    -- of one drawing come to 'callExpansionBudget' boxes, the call being
    -- drawn is dropped and the rest are one box each.
    expansionOf :: Expr Resolved -> Viz (Maybe IRExpr)
    expansionOf e = do
      open <- use #openCalls
      callees <- use #callees
      room <- use #expansionRoom
      env <- ask
      case e of
        App _ (Ref _ u _) args
          | open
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
                (Just <$> local inside (go (prep body)))
                  `catchError` \_ -> Nothing <$ put before
        _ -> pure Nothing

    -- | A part of a rule that works out a value ('valueLadderByName'), drawn
    -- as whether it is worked out. A CONSIDER, IF or BRANCH is drawn as
    -- lanes, each arm's value inside its lane; a yes or no as the lanes of
    -- its two outcomes; a call of a rule drawn open; arithmetic, a record and
    -- the like that have such a choice somewhere inside as each of their
    -- parts worked out; anything else as its outcome and the inputs it reads
    -- ('valueLeaf').
    goValue :: Expr Resolved -> Viz IRExpr
    goValue e = do
      boolean <- hasBooleanType (getAnno e)
      lanes <- asks (.drawLanes)
      case e of
        _ | boolean -> yesOrNoValue e
        Where a e' ds -> withLocalDecls ds $ within (\ x -> Where a x ds) $ goValue e'
        Consider ann scrutinee branches | lanes -> translateConsider ann scrutinee branches
        IfThenElse _ c t f | lanes -> translateConditions "ELSE" [(c, t)] f
        MultiWayIf _ guardeds f | lanes ->
          translateConditions "OTHERWISE" [ (c, b) | MkGuardedExpr _ c b <- guardeds ] f
        _ -> openValueCall e >>= \case
          Just drawn -> pure drawn
          Nothing -> do
            callees <- use #callees
            expanding <- asks (.expanding)
            case valueParts callees expanding e of
              Just parts | lanes -> do
                vid <- getFresh
                VizExpr.And vid <$> traverse goValue parts
              _ -> valueLeaf e

    -- | A yes or no inside a value: the lanes of its two outcomes, the yes
    -- taken when it holds.
    yesOrNoValue :: Expr Resolved -> Viz IRExpr
    yesOrNoValue e = do
      vid <- getFresh
      holds <- yesOrNo (go (prep e))
      yesArm <- getFresh
      noArm <- getFresh
      yes <- outcomeAtom Nothing ("yes: " <> prettyLayout e)
      no <- outcomeAtom Nothing ("no: " <> prettyLayout e)
      pure $ VizExpr.Consider vid ""
        [ VizExpr.MkConsiderArm yesArm Nothing Nothing (ConditionGuard holds) [] [] yes
        , VizExpr.MkConsiderArm noArm Nothing Nothing (OtherwiseGuard "ELSE") [] [] no
        ] []

    -- | A call of a rule of the module, or of one it imports, in a value:
    -- drawn open, its arguments in place ('calleeBody'), as 'expansionOf'
    -- draws a call of a boolean rule. Not a call of a rule being drawn open
    -- already, nor past 'callExpansionBudget'.
    openValueCall :: Expr Resolved -> Viz (Maybe IRExpr)
    openValueCall e = do
      callees <- use #callees
      room <- use #expansionRoom
      env <- ask
      case e of
        App _ (Ref _ u _) args
          | room > 0
          , not (Set.member u env.expanding)
          , Just callee <- StrictMap.lookup u callees
          , Just body <- calleeBody callees callee args -> do
              before <- get
              let inside env' = env' {expanding = Set.insert u env'.expanding, counted = True}
              (Just <$> local inside (goValue body))
                `catchError` \_ -> Nothing <$ put before
        _ -> pure Nothing

    -- | A part of a value that has no choice in it: its outcome, and the
    -- inputs it reads, each given.
    valueLeaf :: Expr Resolved -> Viz IRExpr
    valueLeaf e = do
      inputs <- use #valueInputs
      reads' <- deepInputRefs Set.empty e
      givens <- traverse givenAtom [ r | r <- Set.toList reads', Map.member r.rootUnique inputs ]
      closed <- isClosed e
      outcome <- outcomeAtom (if null givens && closed then Just (prettyLayout e) else Nothing) (prettyLayout e)
      case givens of
        [] -> pure outcome
        _ -> do
          vid <- getFresh
          pure (VizExpr.And vid (outcome : givens))

    -- | Does the expression read nothing but constants? Not an input, nor a
    -- name a pattern or a WHERE binds.
    isClosed :: Expr Resolved -> Viz Bool
    isClosed e = do
      env <- ask
      inputs <- use #valueInputs
      let local' = Set.fromList (concatMap localNames env.localDecls)
          free u = Map.member u inputs || Map.member u env.boundTo || Map.member u env.askBoundTo || Set.member u local'
      pure (not (anyOf (cosmosOf (gplate @(Expr Resolved))) (\case
        App _ (Ref _ u _) _ -> free u.unique
        _ -> False) e))

    localNames :: LocalDecl Resolved -> [Int]
    localNames = \case
      LocalDecide _ (MkDecide _ _ (MkAppForm _ n _ _) _) -> [(getUnique n).unique]
      _ -> []

    -- | An outcome's atom: one of its own, or, for a constant, the one every
    -- constant that prints the same shares.
    outcomeAtom :: Maybe Text -> Text -> Viz IRExpr
    outcomeAtom shared label = do
      vid <- getFresh
      byText <- use #outcomeByText
      u <- case shared >>= (`StrictMap.lookup` byText) of
        Just u -> pure u
        Nothing -> do
          u <- Lanes.syntheticUnique . (.id) <$> getFresh
          #valueOutcomes %= IntSet.insert u
          for_ shared \ t -> #outcomeByText %= StrictMap.insert t u
          pure u
      functionName <- use #functionName
      let name = "outcome: " <> label
      pure $ VizExpr.UBoolVar vid (VizExpr.MkName u name) UnknownV False (generateAtomId functionName (name <> " " <> Text.pack (show u)) Set.empty) Nothing Nothing

    -- | The atom that says this input, or this field of one, is given: one
    -- for each, worked out as soon as the input is (it is TRUE).
    givenAtom :: InputRef -> Viz IRExpr
    givenAtom r = do
      known <- use #givenAtoms
      u <- case StrictMap.lookup r known of
        Just u -> pure u
        Nothing -> do
          u <- Lanes.syntheticUnique . (.id) <$> getFresh
          #givenAtoms %= StrictMap.insert r u
          recordAtomInputRefs u (Set.singleton r)
          #atomExprs %= Map.insert u (App emptyAnno TC.trueRef [])
          #atomAskRefs %= Map.insert u (Set.singleton r)
          pure u
      vid <- getFresh
      inputs <- use #valueInputs
      functionName <- use #functionName
      let label = "given: " <> Text.intercalate "'s " (Map.findWithDefault "" r.rootUnique inputs : r.path)
      pure $ VizExpr.UBoolVar vid (VizExpr.MkName u label) UnknownV False (generateAtomId functionName label (Set.singleton r)) Nothing Nothing

    -- Each WHEN and the OTHERWISE is a lane with an atom of its own, "the
    -- scrutinee is the pattern", whose inputs are the scrutinee's, so that
    -- the lanes of one CONSIDER are asked about together.
    translateConsider :: Anno -> Expr Resolved -> [Branch Resolved] -> Viz IRExpr
    translateConsider ann scrutinee branches = do
      vid <- getFresh
      let scr = prettyLayout scrutinee
      refs <- scrutineeInputRefs scrutinee
      functionName <- use #functionName
      mod' <- use #module'
      ctors <- maybe (Lanes.constructorsOfPatterns mod' [ p | MkBranch _ (When _ p) _ <- branches ]) Just
        <$> scrutineeConstructors scrutinee
      cases <- use #missingCases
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
        recordAtomExpr lane (Consider ann scrutinee (laneTaken i))
        scrutineeReads <- deepInputRefs Set.empty scrutinee
        body' <- withBound binders refs scrutineeReads $
          within (\ x -> Consider (getAnno x) scrutinee [MkBranch emptyAnno lhs x]) $
            go (prep body)
        pure $ VizExpr.MkConsiderArm armId (Just (VizExpr.MkName lane label))
          (Just (generateAtomId functionName label refs)) armGuard binds covers body'
      pure $ VizExpr.Consider vid scr arms (Lanes.considerMissing cases ctors ann branches)
      where
        -- The CONSIDER with each arm saying whether it is the one taken, and
        -- none taken for a case it leaves out (where the rule stops).
        laneTaken i =
          [ MkBranch ba lhs (if j == i then trueExpr else falseExpr)
          | (j, MkBranch ba lhs _) <- zip [0 :: Int ..] branches ]
            <> [ MkBranch emptyAnno (Otherwise emptyAnno) falseExpr
               | null [ () | MkBranch _ (Otherwise _) _ <- branches ] ]
        trueExpr = App ann TC.trueRef []
        falseExpr = App ann TC.falseRef []

    -- IF and BRANCH: each condition decides its lane; the ELSE or OTHERWISE
    -- is taken when none holds.
    translateConditions :: Text -> [(Expr Resolved, Expr Resolved)] -> Expr Resolved -> Viz IRExpr
    translateConditions keyword rows fallback = do
      vid <- getFresh
      arms <- for rows \ (c, b) -> do
        armId <- getFresh
        c' <- yesOrNo (go (prep c))
        b' <- go (prep b)
        pure (VizExpr.MkConsiderArm armId Nothing Nothing (ConditionGuard c') [] [] b')
      elseId <- getFresh
      f' <- go (prep fallback)
      pure $ VizExpr.Consider vid "" (arms <> [VizExpr.MkConsiderArm elseId Nothing Nothing (OtherwiseGuard keyword) [] [] f']) []

-- | A group of clauses whose lanes would be more boxes than it may draw is
-- drawn with each CONSIDER as one box, as it was before CONSIDERs had lanes.
withinClauseBudget :: Bool -> Viz IRExpr -> Viz IRExpr
withinClauseBudget readsThrough draw = do
  before <- get
  drawn <- draw
  if readsThrough && VizExpr.irExceeds Transform.clauseGroupLadderBudget drawn
    then put before >> local (\ env -> env {drawLanes = False}) draw
    else pure drawn

-- | Drawn as a yes or no, whatever is being drawn: a condition, in the
-- drawing of a rule that works out a value too.
yesOrNo :: Viz a -> Viz a
yesOrNo = local (\ env -> env {valueMode = False})

-- | The parts of a value worked out each in turn, when there is a choice
-- somewhere inside it: an IF, a CONSIDER, a BRANCH, or a call of a rule that
-- can be drawn open ('Callee'). Arithmetic, a comparison, a record or case
-- written out, a list, a string put together: everything whose parts are all
-- read. A function written in place is not taken apart, nor what a WHERE
-- binds.
valueParts :: StrictMap.Map L4.Syntax.Unique Callee -> Set L4.Syntax.Unique -> Expr Resolved -> Maybe [Expr Resolved]
valueParts callees expanding e
  | anyOf (cosmosOf (gplate @(Expr Resolved))) choice e = case e of
      Plus _ a b -> Just [a, b]
      Minus _ a b -> Just [a, b]
      Times _ a b -> Just [a, b]
      DividedBy _ a b -> Just [a, b]
      Modulo _ a b -> Just [a, b]
      Equals _ a b -> Just [a, b]
      Leq _ a b -> Just [a, b]
      Geq _ a b -> Just [a, b]
      Lt _ a b -> Just [a, b]
      Gt _ a b -> Just [a, b]
      Cons _ a b -> Just [a, b]
      Proj _ a _ -> Just [a]
      App _ _ args@(_ : _) -> Just args
      AppNamed _ _ fields _ -> Just [ x | MkNamedExpr _ _ x <- fields ]
      List _ xs@(_ : _) -> Just xs
      Concat _ xs@(_ : _) -> Just xs
      AsString _ a -> Just [a]
      Percent _ a -> Just [a]
      _ -> Nothing
  | otherwise = Nothing
  where
    choice = \case
      IfThenElse {} -> True
      MultiWayIf {} -> True
      Consider {} -> True
      App _ (Ref _ u _) _ -> StrictMap.member u callees && not (Set.member u expanding)
      _ -> False

-- | Is every arm BOOLEAN? An arm of a BOOLEAN expression is.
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
    mod' <- use #module'
    pure (Lanes.constructorsOfType mod' ty')
  _ -> pure Nothing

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
    Nothing -> rebound (Set.singleton (MkInputRef vname.unique []))
    Just body -> freeInputRefsExpanded (Set.singleton vname.unique) body
  recordAtomInputRefs vname.unique refs
  functionName <- use #functionName
  let atomId = generateAtomId functionName vname.label refs
  pure $ VizExpr.UBoolVar vid vname UnknownV canInline atomId Nothing Nothing

leafFromExpr :: Expr Resolved -> Viz IRExpr
leafFromExpr expr = leafWithLabel (pure (prettyLayout expr)) expr

-- | A leaf for the expression, shown with this label. Its atomId is the
-- printed expression's either way, so a label does not change what an answer
-- is an answer to.
leafWithLabel :: Viz Text -> Expr Resolved -> Viz IRExpr
leafWithLabel shown expr = do
  vid <- getFresh
  uniq <- Lanes.syntheticUnique . (.id) <$> getFresh
  refs <- freeInputRefsExpanded Set.empty expr
  recordAtomInputRefs uniq refs
  recordAtomExpr uniq expr
  functionName <- use #functionName
  label <- shown
  let atomId = generateAtomId functionName (prettyLayout expr) refs
  phrase <- callPhrase expr
  pure $ VizExpr.UBoolVar vid (VizExpr.MkName uniq label) UnknownV False atomId Nothing phrase

-- | A call's label: as written in the editor's drawing ('callAsWritten'),
-- printed otherwise.
callLabel :: Expr Resolved -> Viz Text
callLabel e = do
  open <- use #openCalls
  callees <- use #callees
  pure (if open then callAsWritten callees e else prettyLayout e)

-- | What a call of the prelude's @elem@ says ('memberPhrase'), in the editor's
-- drawing only. The service sends its ladder to callers who may ask a rule but
-- not read its file, and the items of a list that has a name are in the body
-- of another rule, which that ladder leaves out.
callPhrase :: Expr Resolved -> Viz (Maybe VizExpr.MemberPhrase)
callPhrase e = do
  open <- use #openCalls
  callees <- use #callees
  pure (if open then memberPhrase callees e else Nothing)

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

-- | What an expression reads, in the order it is written: each name, and
-- each chain of projections of one to the field it ends at, once. A name
-- read only as the start of a chain is not read whole. The Interview reads a
-- rule that has no ladder with it ("L4.Decision.Ask").
inputReads :: Expr Resolved -> [InputRef]
inputReads = nubOrd . go
  where
    go e = case projChain [] e of
      Just r -> [r]
      Nothing -> foldMapOf (gplate @(Expr Resolved)) go e

-- | The input a name or a chain of projections of one reads.
projChain :: [Text] -> Expr Resolved -> Maybe InputRef
projChain acc = \case
  Proj _ base fieldResolved ->
    projChain (projectionSegments fieldResolved <> acc) base
  App _ (Ref _ uniq _) [] ->
    Just (MkInputRef uniq.unique acc)
  _ -> Nothing
  where
    projectionSegments :: Resolved -> [Text]
    projectionSegments resolved =
      case rawName (getActual resolved) of
        QualifiedName qs n -> NE.toList qs <> [n]
        NormalName n -> [n]
        PreDef n -> [n]

-- | Every input the expression reads, to the field, wherever in it: the
-- names and chains of projections in it, a local value or function it reads
-- through to what that reads, a name a pattern binds through to what the
-- pattern matches. 'freeInputRefs' reads the expression's operands only.
deepInputRefs :: Set Int -> Expr Resolved -> Viz (Set InputRef)
deepInputRefs visited expr0 = do
  expr <- (`readComputedFields` expr0) <$> use #callees
  expanded <- traverse expandOne (Set.toList (readsOf expr))
  asks (\ env -> rebindInputRefs env.askBoundTo (Set.unions expanded))
  where
    readsOf e = case projChain [] e of
      Just r -> Set.singleton r
      Nothing -> callee e <> foldMapOf (Optics.gplate @(Expr Resolved)) readsOf e
    -- a function called is read through when it is local
    callee = \case
      App _ (Ref _ u _) (_ : _) -> Set.singleton (MkInputRef u.unique [])
      _ -> Set.empty
    expandOne r
      | Set.member r.rootUnique visited = pure (Set.singleton r)
      | otherwise = lookupLocalDecideBody r.rootUnique >>= \case
          Nothing -> pure (Set.singleton r)
          Just body -> do
            inner <- deepInputRefs (Set.insert r.rootUnique visited) body
            pure case Set.toList inner of
              [s] -> Set.singleton (MkInputRef s.rootUnique (s.path <> r.path))
              _ -> inner

-- | A field a record works out (a computed field: its MEANS) read as what it
-- works it out from: @deposit's balance@, where @balance MEANS amount PLUS
-- interest@, reads @deposit's amount@ and @deposit's interest@, and so on
-- through @interest@. Such a field is a rule of its record ('calleeBody').
readComputedFields :: StrictMap.Map L4.Syntax.Unique Callee -> Expr Resolved -> Expr Resolved
readComputedFields callees = go recordFuel
  where
    go :: Int -> Expr Resolved -> Expr Resolved
    go fuel = transformOf (gplate @(Expr Resolved)) \case
      Proj _ base f
        | fuel > 0
        , Just callee <- StrictMap.lookup (getUnique f) callees
        , [_] <- callee.params
        , Just body <- calleeBody callees callee [base] -> go (fuel - 1) body
      x -> x

------------------------------------------------------
-- AtomId generation
------------------------------------------------------

generateAtomId :: Text -> Text -> Set InputRef -> Text
generateAtomId functionName label refs =
  let renderInputRef :: InputRef -> Text
      renderInputRef ref =
        let rootTxt = Text.pack (show ref.rootUnique)
            pathTxt = case ref.path of
              [] -> ""
              xs -> "." <> Text.intercalate "." xs
        in rootTxt <> pathTxt

      sortedRefs = List.sort
        [ renderInputRef ref
        | ref <- Set.toList refs
        ]

      canonical = Text.intercalate "|"
        ( [functionName, label]
          <> ["refs=" <> Text.intercalate ";" sortedRefs | not (null sortedRefs)]
        )
  in UUID5.toText (UUID5.generateNamed UUID5.namespaceURL (TextEncoding.encodeUtf8 canonical))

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
