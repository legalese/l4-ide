{-# LANGUAGE ViewPatterns, DataKinds #-}
module LSP.L4.Actions where

import Base
import qualified Base.Map as Map
import qualified Base.Text as Text

import Control.Applicative
import Control.Monad.Trans.Maybe
import qualified Data.Aeson as Aeson
import Data.Char (isAlphaNum, toLower)
import qualified Data.List as List
import qualified Data.Set as Set
import Data.Ord (Down (..))
import GHC.Generics (Generically (..))
import Data.Text.Mixed.Rope (Rope)
import qualified Data.Text.Mixed.Rope as Rope

import L4.Annotation
import L4.FindDefinition
import L4.Lexer (annotations, directives, keywords)
import L4.Parser.SrcSpan
import L4.Print
import L4.Refusal (PlanDecline, planDecline)
import L4.Syntax
import L4.TypeCheck
import qualified L4.Evaluate.ValueLazy   as EL
import qualified L4.EvaluateLazy         as EL
import qualified L4.EvaluateLazy.Machine as EL
import qualified L4.Utils.IntervalMap as IV
import LSP.Core.PositionMapping
import LSP.Core.Shake
import LSP.L4.Analysis.Load (contractRules)
import LSP.L4.Rules
import LSP.L4.SemanticTokens (srcPosToPosition)

import qualified LSP.L4.Viz.Ladder as Ladder
import qualified LSP.L4.Viz.VizExpr as Ladder
import qualified LSP.L4.Viz.CustomProtocol as Ladder
import           LSP.L4.Viz.CustomProtocol (EvalAppRequestParams (..),
                                            EvalAppResult (..))
import qualified LSP.L4.Viz.QueryPlan as VizQueryPlan
import qualified L4.Export as Export
import qualified L4.Export.Shape as Shape
import L4.Viz.Lanes (missingCasesFrom)
import qualified L4.Viz.Ladder as CoreLadder
import qualified L4.Decision.Ask as Ask
import L4.Export.ModuleInfo (moduleDeclaresOnly)
import L4.TracePolicy (cliDefaultPolicy)
import qualified L4.EvaluateLazy as Config (EvalConfig (..))
import System.Timeout (timeout)

import Language.LSP.Protocol.Message
import Language.LSP.Protocol.Types
import Language.LSP.Protocol.Types as CompletionItem (CompletionItem (..))
import L4.Nlg (simpleLinearizer)

-- ----------------------------------------------------------------------------
-- LSP Autocompletions
-- ----------------------------------------------------------------------------

-- | The completion items of one entity of the environment, which is a built-in
-- when the flag is set.
buildCompletionItem :: RawName -> Bool -> CheckEntity -> [CompletionItem]
buildCompletionItem raw isBuiltin = \ case
  KnownTerm ty term ->
    pure (defaultTopDeclCompletionItem ty)
      { CompletionItem._kind = Just $ case (term, ty) of
         (Constructor, _) -> CompletionItemKind_Constructor
         (Selector, _) -> CompletionItemKind_Field
         (ComputedSelector, _) -> CompletionItemKind_Field
         (_, unrollForall -> Fun {}) -> CompletionItemKind_Function
         _ -> CompletionItemKind_Constant
      , CompletionItem._detail = case term of
         ComputedSelector -> Just "(computed)"
         _ -> Nothing
      }
  KnownType kind _args _tydec ->
    pure (defaultTopDeclCompletionItem (typeFunction kind))
      { CompletionItem._kind = Just CompletionItemKind_Class
      }
  KnownSection (MkSection _ (Just n) _ _) ->
    pure (defaultCompletionItem $  nameToText $ getOriginal n)
      { CompletionItem._kind = Just CompletionItemKind_Module
      }
  KnownSection (MkSection _ Nothing _ _) ->
    -- NOTE: a section without name is just the toplevel section - we don't need to
    -- autocomplete anything there
    []
  KnownTypeVariable ->
    pure (defaultCompletionItem prepared)
     { CompletionItem._kind = Just CompletionItemKind_TypeParameter
     }
  where
    -- a function (but also a constant, in theory) can be polymorphic, so we have to strip
    -- all the foralls to get to the "actual" type.
    unrollForall :: Type' Resolved -> Type' Resolved
    unrollForall (Forall _ _ ty) = unrollForall ty
    unrollForall ty = ty

    defaultTopDeclCompletionItem :: Type' Resolved -> CompletionItem
    defaultTopDeclCompletionItem ty = (defaultCompletionItem label)
      { CompletionItem._filterText = Just prepared
      , CompletionItem._labelDetails
        = Just CompletionItemLabelDetails
          { _description = Nothing
          , _detail = Just $ " IS A " <> prettyLayout ty
          }
      }

    prepared :: Text
    prepared = rawNameToText raw

    -- A built-in is offered as the keyword it is (@LIST@, @FETCH@), because
    -- that is its syntax; a name a user wrote that spells a keyword (a function
    -- called @`LESS`@) keeps its backticks, or it would not parse.
    label :: Text
    label
      | isBuiltin = quoteUnlessIdentifier prepared
      | otherwise = quoteIfNeeded prepared

defaultCompletionItem :: Text -> CompletionItem
defaultCompletionItem label = CompletionItem label
  Nothing Nothing Nothing Nothing Nothing Nothing Nothing Nothing Nothing
  Nothing Nothing Nothing Nothing Nothing Nothing Nothing Nothing Nothing

-- ----------------------------------------------------------------------------
-- LSP Go to Definition
-- ----------------------------------------------------------------------------

gotoDefinition :: Position -> TypeCheckResult -> PositionMapping -> Maybe Location
gotoDefinition pos m positionMapping = do
  oldPos <- fromCurrentPosition positionMapping pos
  range <- findDefinition (lspPositionToSrcPos oldPos) m.module'
  let lspRange = srcRangeToLspRange (Just range)
  newRange <- toCurrentRange positionMapping lspRange
  pure (Location (fromNormalizedUri range.moduleUri) newRange)


-- ----------------------------------------------------------------------------
-- Ladder evalApp
-- ----------------------------------------------------------------------------

evalApp
  :: forall m.
  (MonadIO m)
  => EL.EvalConfig
  -> EL.EntityInfo
  -> (EL.Environment, Module Resolved)
  -> Ladder.EvalAppRequestParams
  -> RecentlyVisualised
  -> ExceptT (TResponseError ('Method_CustomMethod Ladder.EvalAppMethodName)) m Aeson.Value
evalApp evalConfig entityInfo contextModule evalParams recentViz =
  case Ladder.lookupAppExprMaker recentViz.vizState evalParams.appExpr of
    Nothing -> defaultResponseError "No expr maker found" -- TODO: Improve error codehere
    Just evalAppMaker -> do
      let appExpr = evalAppMaker evalParams
      res <- liftIO $ EL.execEvalExprInContextOfModule evalConfig entityInfo appExpr contextModule
      case res of
        Just (EL.MkEvalDirectiveResult _ v _mtrace) ->
          either throwError (pure . Aeson.toJSON) (ladderEvalAppResult v)
        Nothing -> defaultResponseError "No eval result found"

-- | The ladder's answer to the evaluation of an application: a value, or the
-- error response 'evalApp' answers with. A refusal is answered with an error
-- response, as an evaluation that raises is, and the response's data is the
-- refusal ('EL.refusalMarker'), so a client can tell the two apart. Every
-- other error response carries no data.
ladderEvalAppResult
  :: EL.EvalDirectiveValue
  -> Either (TResponseError ('Method_CustomMethod Ladder.EvalAppMethodName)) EvalAppResult
ladderEvalAppResult = \case
  -- evalApp evaluates its application as an #EVAL
  -- ('EL.execEvalExprInContextOfModule'), whose value is a 'EL.Reduction', so
  -- it does not reach the 'EL.Assertion' arms; they answer as the
  -- 'EL.Reduction' arms do, for any other caller.
  EL.Assertion EL.Holds   -> Right $ EvalAppResult (toUBoolValue True)
  EL.Assertion EL.Fails   -> Right $ EvalAppResult (toUBoolValue False)
  EL.Assertion a@(EL.FailsBecause _) -> noAnswer $ EL.prettyAssertionOutcome a
  EL.Assertion a@(EL.Refused r)      -> refusedWith (EL.prettyAssertionOutcome a) r
  EL.Assertion a@(EL.Errored _)      -> noAnswer $ EL.prettyAssertionOutcome a
  EL.Reduction v ->
    case v of
      EL.Reduced (EL.MkNF val) ->
        case EL.boolView val of
          Just b  -> Right $ EvalAppResult (toUBoolValue b)
          Nothing -> noAnswer "Ladder visualizer is expecting a boolean result (and it should be impossible to have got a fn with a non-bool return type in the first place)"
      EL.Reduced EL.Omitted -> noAnswer "Evaluation exceeded maximum depth limit"
      EL.ReducedRefused r   -> refusedWith (Text.unlines (EL.prettyRefusal r)) r
      EL.ReducedErrored err -> noAnswer $ Text.unlines $ EL.prettyEvalException err
  where
    noAnswer _message =
      Left TResponseError { _code = InL LSPErrorCodes_RequestFailed, _xdata = Nothing, _message }
    refusedWith _message r =
      Left TResponseError { _code = InL LSPErrorCodes_RequestFailed, _xdata = Just (EL.refusalMarker r), _message }

    toUBoolValue :: Bool -> Ladder.UBoolValue
    toUBoolValue b = if b then Ladder.TrueV else Ladder.FalseV

-- ----------------------------------------------------------------------------
-- Ladder visualisation
-- ----------------------------------------------------------------------------

visualise
  :: Monad m
  => Maybe TypeCheckResult
  -> (m (Maybe RecentlyVisualised), RecentlyVisualised -> m ())
  -> VersionedTextDocumentIdentifier
  -- ^ The VersionedTextDocumentIdentifier of the document whose Decides should be visualised
  -> Maybe (SrcPos, Bool)
  -- ^ The location of the `Decide` to visualize and whether or not to simplify it
  -> ExceptT (TResponseError method) m (Aeson.Value |? Null)
visualise mtcRes (getRecVis, setRecVis) verTextDocId msrcPos = do
  let uri = verTextDocId._uri

  -- Try to pinpoint a Decide (and VizConfig) based on how the command was issued (autorefresh vs code action/code lens)
  mdecide :: Maybe (Decide Resolved, Ladder.VizConfig, Maybe PlanDecline) <- case msrcPos of
    -- a. the command was issued by autorefresh
    -- NOTE: when we get the typecheck results via autorefresh, we can be lenient about it, i.e. we return 'Nothing
    -- exits by returning Nothing instead of throwing an error
    Nothing -> runMaybeT do
      tcRes <- hoistMaybe mtcRes
      recentlyVisualised <- MaybeT $ lift getRecVis
      -- Since this is from autorefresh, we want to get the most up-to-date version of the Decide
      decide <- hoistMaybe $ (.getOne) $  foldTopLevelDecides (matchOnAvailableDecides recentlyVisualised) tcRes.module'
      let updatedVizConfig = updateVizConfig verTextDocId tcRes recentlyVisualised
      pure (decide, updatedVizConfig, drawnDecline tcRes decide)

    -- b. the command was issued by a code action or codelens
    Just (srcPos, simp) -> do
      tcRes <- do
        case mtcRes of
          Nothing -> defaultResponseError $ "Failed to typecheck " <> Text.pack (show uri.getUri) <> "."
          Just tcRes -> pure tcRes
      case foldTopLevelDecides (\d -> [d | decideNodeStartsAtPos srcPos d]) tcRes.module' of
        [decide] ->
          let vizConfig = vizConfigOf verTextDocId tcRes simp
          in pure $ Just (decide, vizConfig, drawnDecline tcRes decide)
        -- NOTE: if this becomes a problem, we should use
        -- https://hackage.haskell.org/package/lsp-types-2.3.0.1/docs/Language-LSP-Protocol-Types.html#t:VersionedTextDocumentIdentifier
        _ -> defaultResponseError "The program was changed in the time between pressing the code lens and rendering the program"

  case mdecide of
    Nothing -> pure (InR Null)
    Just (decide, vizConfig, decline) ->
      case Ladder.doVisualizeTellingSimplifies decide vizConfig of
        Right (vizProgramInfo, vizState) -> do
          traverse_ (lift . setRecVis) $ recentlyVisualisedOf decide vizState decline
          pure $ InL $ Aeson.toJSON (VizQueryPlan.annotateLadderWithAtomIds vizProgramInfo vizState)
        Left vizError ->
          defaultResponseError $ Text.unlines
            [ "Could not visualize:"
            , getUri uri
            , Ladder.prettyPrintVizError vizError
            ]
  where
    {- | Make a new VizConfig by combining (i) old config (e.g. whether to simplify) from the RecentlyVisualized (which itself contains a VizConfig)
    with (ii) up-to-date versions of potentially stale info (verTxtDocId, tcRes) -}
    updateVizConfig :: VersionedTextDocumentIdentifier -> TypeCheckResult -> RecentlyVisualised -> Ladder.VizConfig
    updateVizConfig verTxtDocId tcRes recentlyVisualised =
      Ladder.getVizConfig recentlyVisualised.vizState
        & set #verDocId (Ladder.fromLspVerDocId verTxtDocId)
        & set #moduleUri (toNormalizedUri verTxtDocId._uri)
        & set #substitution tcRes.substitution
        & set #missingCases (missingCasesFrom tcRes.infos)

    -- TODO: in the future we want to be a bit more clever wrt. which
    -- DECIDE/MEANS we snap to. We can use the type of the 'Decide' here
    -- (by requiring extra = Just ty) or the name of the 'Decide' by the means
    -- of checking its 'Resolved'
    matchOnAvailableDecides :: RecentlyVisualised -> Decide Resolved -> One (Decide Resolved)
    matchOnAvailableDecides v decide = One do
      guard (decideNodeStartsAtPos v.pos decide)
        <|> guard case decide of
               (MkDecide _ _ appform _) -> rawName (getName appform) == v.name
        -- NOTE: this heuristic is wrong if there are ambiguous names in scope. that's why it will
        -- only succeed if there's exactly one match

      pure decide

-- | What a decision graph's requests are answered from: the rule drawn, how,
-- and what the query planner answers in place of a plan, if anything. Nothing
-- for a rule with no range or no resolved type. Assumes the configuration in
-- the 'Ladder.VizState' is up to date.
recentlyVisualisedOf :: Decide Resolved -> Ladder.VizState -> Maybe PlanDecline -> Maybe RecentlyVisualised
recentlyVisualisedOf decide@(MkDecide Anno {range = Just range, extra = Extension {resolvedInfo = Just (TypeInfo ty _)}} _tydec appform _expr) vizState decline
  = Just RecentlyVisualised
    { pos = range.start
    , name = rawName $ getName appform
    , type' = applyFinalSubstitution (Ladder.getVizConfig vizState).substitution (Ladder.getVizConfig vizState).moduleUri ty
    , vizState = vizState
    , decide
    , decline
    }
recentlyVisualisedOf _ _ _ = Nothing

-- | The rule a tab of its own draws: the top-level DECIDE this unique names
-- (the rule a call drawn open calls, 'Ladder.calledRule'), of the module or of
-- a module it imports, with the type check of the module it is in; or, after
-- an edit, the module's only DECIDE of this name (as drawn, with or without
-- backticks).
ruleOfTab :: Either Unique Text -> TypeCheckResult -> Maybe (TypeCheckResult, Decide Resolved)
ruleOfTab which tc = case which of
  Left u -> listToMaybe
    [ (m, d) | m <- tc : tc.dependencies, d <- foldTopLevelDecides (\ d -> [d | uniqueOf d == u]) m.module' ]
  Right name -> case foldTopLevelDecides (\ d -> [d | named name d]) tc.module' of
    [d] -> Just (tc, d)
    _ -> Nothing
 where
  uniqueOf (MkDecide _ _ (MkAppForm _ n _ _) _) = getUnique n
  named name (MkDecide _ _ (MkAppForm _ n _ _) _) =
    stripTicks name == rawNameToText (rawName (getActual n))
  stripTicks t = fromMaybe t (Text.stripPrefix "`" t >>= Text.stripSuffix "`")

-- | A rule's decision graph for a tab of its own ('ruleOfTab'), drawn as
-- 'visualise' draws it, from its own module's type check: the graph, the
-- rule's name as drawn, and what the tab's requests are answered from.
drawRuleTab :: VersionedTextDocumentIdentifier -> TypeCheckResult -> Decide Resolved -> Bool -> Either Text (Aeson.Value, Text, RecentlyVisualised)
drawRuleTab verDocId tc decide simp =
  case Ladder.doVisualizeTellingSimplifies decide (vizConfigOf verDocId tc simp) of
    Left err -> Left (Ladder.prettyPrintVizError err)
    Right (info, vizState) -> case recentlyVisualisedOf decide vizState (drawnDecline tc decide) of
      Nothing -> Left "The rule has no place in its file to draw it from."
      Just drawn -> Right (Aeson.toJSON (VizQueryPlan.annotateLadderWithAtomIds info vizState), info.funDecl.fnName.label, drawn)

-- | The editor's configuration for a rule of this module: with the cases the
-- checker found missing from its CONSIDERs, and calls of the module's rules
-- drawn open ('Ladder.withOpenCalls'), for the decision graph and for "Ask
-- me", whose questions then read as the graph's boxes do.
vizConfigOf :: VersionedTextDocumentIdentifier -> TypeCheckResult -> Bool -> Ladder.VizConfig
vizConfigOf verTextDocId tcRes simp =
  Ladder.withImports (importsOf tcRes) $ Ladder.withOpenCalls $ Ladder.withMissingCases (missingCasesFrom tcRes.infos)
    (Ladder.mkVizConfig verTextDocId tcRes.module' tcRes.substitution simp)

-- | The modules a module imports, transitively, by name (its file's, without
-- @.l4@), for the editor's drawing ('Ladder.withImports').
importsOf :: TypeCheckResult -> [(Text, NormalizedUri, Substitution, Module Resolved)]
importsOf tcRes =
  [ (moduleName uri, uri, d.substitution, d.module')
  | d <- tcRes.dependencies
  , let MkModule _ uri _ = d.module'
  ]
  where
    moduleName uri =
      let file = Text.takeWhileEnd (/= '/') (getUri (fromNormalizedUri uri))
      in fromMaybe file (Text.stripSuffix ".l4" file)

-- | the 'Monoid' 'Maybe' that returns the only occurrence of 'Just'
newtype One a = One {getOne :: Maybe a}
  deriving stock (Eq, Ord, Show)

instance Semigroup (One a) where
  One (Just a) <> One Nothing = One (Just a)
  One Nothing <> One (Just a) = One (Just a)
  _ <> _ = One Nothing

instance Monoid (One a) where
  mempty = One Nothing

defaultResponseError :: Monad m => Text -> ExceptT (TResponseError method) m a
defaultResponseError _message
  = throwError TResponseError { _code = InL LSPErrorCodes_RequestFailed , _xdata = Nothing, _message }

decideNodeStartsAtPos :: SrcPos -> Decide Resolved -> Bool
decideNodeStartsAtPos pos d = Just pos == do
  node <- rangeOfNode d
  pure node.start

-- | The rule the Interview asks about, in this type check: the top-level DECIDE
-- that starts at the position, or, when an edit has moved it, the only one of
-- that name (as the lens gives it, with or without backticks).
askedDecide :: SrcPos -> Text -> TypeCheckResult -> Maybe (Decide Resolved)
askedDecide srcPos fnName tc =
  case foldTopLevelDecides (\ d -> [d | decideNodeStartsAtPos srcPos d]) tc.module' of
    [d] -> Just d
    _ -> case foldTopLevelDecides (\ d -> [d | named d]) tc.module' of
      [d] -> Just d
      _ -> Nothing
 where
  named (MkDecide _ _ (MkAppForm _ n _ _) _) =
    stripTicks fnName == rawNameToText (rawName (getActual n))
  stripTicks t = fromMaybe t (Text.stripPrefix "`" t >>= Text.stripSuffix "`")

-- | The Interview, by the rule's inputs ('Ask.askRule'), of the rule 'askedDecide'
-- finds. The boxes are worked out with the inputs given in the module's own
-- evaluation environment.
askedInputs
  :: EL.EvalConfig
  -> EL.Environment
  -> SrcPos
  -> Text
  -> Aeson.Object
  -> Map Text Bool
  -> TypeCheckResult
  -> IO (Either Text Aeson.Value)
askedInputs evalConfig evalEnv srcPos fnName values answers tc =
  case askedDecide srcPos fnName tc of
    Nothing -> pure (Left ("No DECIDE starts at line " <> Text.textShow srcPos.line <> ", and none is called " <> fnName))
    Just (MkDecide _ _ (MkAppForm _ n _ _) _) ->
      fmap Aeson.toJSON <$> Ask.askRule (askSourceOf evalConfig evalEnv tc) (prettyLayout (getActual n)) values answers

-- | The Interview's reply to @l4/ask@: 'askedInputs', for a module that is
-- evaluated. The Interview works the rule's boxes out in the module's evaluation
-- environment, so a module that is not evaluated ('evaluable') gets no question
-- and no answer. One with errors of its own has no environment, and the
-- handler refuses it before this; one whose import has errors still has one,
-- built without that import ('GetLazyEvaluationDependenciesFile'), and is
-- refused here, with the sentence the ladder's @l4/evalApp@ gives.
askReply
  :: EL.EvalConfig
  -> EL.Environment
  -> SrcPos
  -> Text
  -> Aeson.Object
  -> Map Text Bool
  -> TypeCheckResult
  -> IO (Either Text Aeson.Value)
askReply evalConfig evalEnv srcPos fnName values answers tc
  | not (evaluable tc) = pure (Left importsHaveErrors)
  | otherwise = first ("Could not ask: " <>) <$> askedInputs evalConfig evalEnv srcPos fnName values answers tc

-- | Why a request that evaluates in a module (the ladder's @l4/evalApp@, the
-- Interview's @l4/ask@) is refused for a module that type-checks but imports a
-- module with errors: such a module is not evaluated ('evaluable').
importsHaveErrors :: Text
importsHaveErrors = "A module this file imports has errors, so nothing is evaluated; the error on its IMPORT names it."

-- | How long Ask works out the boxes of one question for: past it, none is
-- worked out, and each is asked as it is drawn.
askEvaluationMicroseconds :: Int
askEvaluationMicroseconds = 3000000

-- | What the Interview reads a rule of this type check with ('Ask.AskSource').
askSourceOf :: EL.EvalConfig -> EL.Environment -> TypeCheckResult -> Ask.AskSource
askSourceOf evalConfig evalEnv tc = Ask.MkAskSource
  { module' = tc.module'
  , uri = let MkModule _ u _ = tc.module' in u
  , substitution = tc.substitution
  , missingCases = missingCasesFrom tc.infos
  , imports = CoreLadder.importedCallees (importsOf tc)
  , declares = concatMap moduleDeclaresOnly (tc.module' : map (.module') (transitiveDependencies tc))
  , evaluate = \ exprs -> fromMaybe (map (const Nothing) exprs) <$>
      timeout askEvaluationMicroseconds (Ask.evaluateExprs quiet tc.entityInfo evalEnv tc.module' exprs)
  , mayRefuse = isJust . drawnDecline tc
    -- as 'visualise' names them in the decision graph it sends
  , atomIds = Ask.PlannedAtomIds
  }
  where
    -- Ask works the boxes out unasked, on every question: never over the
    -- network (FETCH, POST), with no trace, and not for long.
    quiet = evalConfig {Config.safeMode = True, Config.tracePolicy = cliDefaultPolicy}

-- | The query planner's answer for a rule whose decision graph is drawn, in
-- place of a plan, if the rule may refuse to answer ('planDecline'): read
-- from the rule as the type check the graph is drawn from has it, through
-- that type check's module and every module it imports.
drawnDecline :: TypeCheckResult -> Decide Resolved -> Maybe PlanDecline
drawnDecline tcRes = planDecline (tcRes.module' : map (.module') (transitiveDependencies tcRes))

-- ----------------------------------------------------------------------------
-- LSP Code Actions
-- ----------------------------------------------------------------------------

-- | The inputs of a definition that the outline lists: the ones the drafter
-- wrote. The desugarer of a multi-clause definition names the inputs a GIVEN
-- does not ('L4.Parser.generatedName'), and the outline leaves those out.
-- Here rather than in the document-symbol handler, which the tests cannot
-- reach (@jl4-lsp\/app@).
outlineGivenParams :: [OptionallyTypedName Resolved] -> [OptionallyTypedName Resolved]
outlineGivenParams = filter \ (MkOptionallyTypedName _ pn _) ->
  not (isGeneratedName (rawName (getOriginal pn)))

-- | The local definitions of a body that the outline lists. The bindings a
-- multi-clause definition is compiled to ('PmSynthetic') are not things the
-- drafter wrote, so they are left out.
outlineLocals :: Expr Resolved -> [LocalDecl Resolved]
outlineLocals = \ case
  Where _ _ locals -> filter (not . isClausesBinding) locals
  LetIn _ locals _ -> filter (not . isClausesBinding) locals
  _                -> []

-- | The items whose text has the pattern's characters in order, whatever stands
-- between them and in either case. Runs of matching characters score higher, and
-- the highest score comes first.
fuzzyFilter :: Text -> (a -> Text) -> [a] -> [a]
fuzzyFilter pat text items =
  map snd $ List.sortOn (Down . fst) [(s, x) | x <- items, Just s <- [score (text x)]]
  where
    score t = case Text.foldl' advance (0 :: Int, 0, Text.unpack pat) t of
      (total, _, []) -> Just total
      _              -> Nothing
    advance (total, run, p : ps) c
      | toLower p == toLower c = let run' = run * 2 + 1 in (total + run', run', ps)
    advance (total, _, ps) _ = (total, 0, ps)

completions :: Rope -> NormalizedUri -> TypeCheckResult -> Position -> [CompletionItem]
completions rope nuri typeCheck pos@(Position ln col) = do
  let textBeforeCursor =
        Rope.toText
        $ fst -- we don't care for the rest of the line
        $ Rope.charSplitAt (fromIntegral col)
        $ Rope.getLine (fromIntegral ln) rope

      completionPrefix = Text.takeWhileEnd isAlphaNum textBeforeCursor

      -- Check if the user already typed a leading backtick before the alphanumeric prefix.
      -- If so, we need textEdits that include it in the replacement range to avoid doubling it.
      hasLeadingBacktick =
        let beforePrefix = Text.dropEnd (Text.length completionPrefix) textBeforeCursor
        in maybe False ((== '`') . snd) (Text.unsnoc beforePrefix)

      prefixLen = fromIntegral (Text.length completionPrefix)
      editStart = Position ln (col - prefixLen - if hasLeadingBacktick then 1 else 0)
      editRange = Range editStart (Position ln col)

      -- For backtick-quoted completion items, set a textEdit so VS Code replaces
      -- the user's leading backtick + prefix together, avoiding a doubled backtick.
      -- Also update filterText to include the backtick, since VS Code filters against
      -- the text covered by the textEdit range.
      addBacktickTextEdit item
        | hasLeadingBacktick
        , Text.isPrefixOf "`" item._label
        = item { CompletionItem._textEdit = Just (InL (TextEdit editRange item._label))
               , CompletionItem._filterText = Just item._label
               }
        | otherwise = item

      filterMatchesOn f is =
        fuzzyFilter completionPrefix f is

      mkKeyWordCompletionItem kw = (defaultCompletionItem kw)
        { CompletionItem._kind =  Just CompletionItemKind_Keyword
        }
      keyWordMatches = filterMatchesOn id
        $ Map.keys keywords
        <> Map.keys directives
        <> annotations

      keywordItems = map mkKeyWordCompletionItem keyWordMatches

      -- NOTE: combine toplevel check info and info brought in scope. A name
      -- the compiler made up (the inputs and clause bindings of a multi-clause
      -- definition, and the second spelling of a GIVEN input it reads them
      -- by) cannot be written in source, so it is never offered.
      finalCheckInfos
        = Map.filterWithKey (\name _ -> not (isGeneratedName name))
        $ Map.unionsWith (\a b -> nub $ a <> b)
        $ map (uncurry combineEnvironmentEntityInfoWithOrigin)
        $ (typeCheck.environment, typeCheck.entityInfo)
            -- what the IMPORTs of the sections around the cursor bring in
            : [ (names, typeCheck.entityInfo)
              | names <- importedEnvironments typeCheck (importsInScopeAt (lspPositionToSrcPos pos) typeCheck.module')
              ]
            <> map snd (IV.search (lspPositionToSrcPos pos) typeCheck.scopeMap)

      scopedItems
        = filterMatchesOn CompletionItem._label
        $ foldMap
            (\(name, ces) ->
              foldMap
                (\ (isBuiltin, ce) -> buildCompletionItem name isBuiltin (applyFinalSubstitution typeCheck.substitution nuri ce))
                ces
            )
        $ Map.toList finalCheckInfos

  map addBacktickTextEdit (keywordItems <> scopedItems)

-- | 'combineEnvironmentEntityInfo', with each entity's origin: whether it is a
-- built-in, which the completion list spells as the keyword it is.
combineEnvironmentEntityInfoWithOrigin :: Environment -> EntityInfo -> Map RawName [(Bool, CheckEntity)]
combineEnvironmentEntityInfoWithOrigin env ei =
  Map.unionsWith (\ a b -> nub (a <> b)) $ foldMap (uncurry lookupUniques) $ Map.toList env
  where
    lookupUniques rn = mapMaybe \ unique -> do
      (_, ce) <- ei Map.!? unique
      pure $ Map.singleton rn [(uniqueIsBuiltin unique, ce)]

-- ----------------------------------------------------------------------------
-- LSP Hovers
-- ----------------------------------------------------------------------------

referenceHover :: Position -> IV.IntervalMap SrcPos (NormalizedUri, Int, Maybe Text) -> Maybe Hover
referenceHover pos refs = do
  -- NOTE: it's fine to cut of the tail here because we shouldn't ever get overlapping intervals
  let ivToRange (iv, (uri, len, reference)) = (IV.intervalToSrcRange uri len iv, reference)
  -- NOTE: this is subtle: if there are multiple results for a location, then we want to
  -- prefer Just's, so we reverse sort the references we get.
  -- Squashing on snd also wouldn't make sense because if we'd had all 'Nothing' that would
  -- mean that we'd get no result, when actually we want to have a list with a single element
  -- that is Nothing, on that range.
  (range, mreference) <- listToMaybe
    $ List.sortOn (Down . snd)
    $ ivToRange
    <$> IV.search (lspPositionToSrcPos pos) refs
  let lspRange = srcRangeToLspRange (Just range)
  pure $ Hover
    (InL
      (MarkupContent
        -- TODO: should be more descriptive
        { _value = fromMaybe "Reference not found" mreference
        , _kind = MarkupKind_Markdown}
      )
    )
    (Just lspRange)

typeHover :: Position -> NormalizedUri -> TypeCheckResult -> PositionMapping -> Maybe Hover
typeHover pos nuri tcRes positionMapping = do
  oldPos <- fromCurrentPosition positionMapping pos
  let oldLspPos = lspPositionToSrcPos oldPos
  (range, i) <- IV.smallestContaining nuri oldLspPos tcRes.infoMap
  let mNlg = IV.smallestContaining nuri oldLspPos tcRes.nlgMap
  let mDesc = IV.smallestContaining nuri oldLspPos tcRes.descMap
  let lspRange = srcRangeToLspRange (Just range)
  newLspRange <- toCurrentRange positionMapping lspRange
  pure (infoToHover nuri tcRes.substitution newLspRange i (fmap snd mNlg) (fmap snd mDesc))

infoToHover :: NormalizedUri -> Substitution -> Range -> Info -> Maybe Nlg -> Maybe Text -> Hover
infoToHover nuri subst r i mNlg mDesc =
  Hover (InL (mkMarkdown x)) (Just r)
  where
    x =
      case i of
        TypeInfo t _ ->
          -- Render the type via 'prettyTypeForDisplay' (not raw 'prettyLayout') so
          -- residual inference variables — e.g. an un-annotated lambda parameter,
          -- whose 'InfVar' prints @rawName <> uniq@ like @x10@ — are normalised to
          -- stable names (@a@, @b@, …). This also makes hover consistent with the
          -- deployed schema's @returnType@, which already uses this renderer. See smucclaw/l4-ide#313.
          mdCodeBlock (prettyTypeForDisplay (applyFinalSubstitution subst nuri t)) <>
            case mNlg of
              Nothing -> mempty
              Just nlg -> mdSeparator <> mdCodeBlock (simpleLinearizer nlg)
            <>
            case mDesc of
              Nothing -> mempty
              Just desc -> mdSeparator <> desc
        KindInfo k -> mdCodeBlock $ prettyLayout $ typeFunction k
        TypeVariable -> "TYPE VAR"

mdCodeBlock :: Text -> Text
mdCodeBlock c =
  Text.unlines
    [ "```"
    , c
    , "```"
    ]

mdSeparator :: Text
mdSeparator = "\n---\n\n"

-- ----------------------------------------------------------------------------
-- Common utility functions
-- ----------------------------------------------------------------------------

-- a list : Type -> Type should be pretty printed as FUNCTION FROM TYPE TO TYPE
typeFunction :: Kind -> Type' Resolved
typeFunction 0 = Type emptyAnno
typeFunction n | n > 0 = Fun emptyAnno (replicate n (MkOptionallyNamedType emptyAnno Nothing (Type emptyAnno))) (Type emptyAnno)
typeFunction _ = error "Internal error: negative arity of type constructor"

-- ----------------------------------------------------------------------------
-- Code lenses above DECIDEs
-- ----------------------------------------------------------------------------

-- | The ladder's lens: "Decision graph" above every top-level @DECIDE@
-- the visualiser can draw. The gate is speculative (each candidate is
-- actually visualised and kept only if that succeeds) because there are many
-- @DECIDE@/@MEANS@ shapes the visualiser does not handle yet, and a lens that
-- fails when clicked is worse than none. If this is ever too slow the fix is
-- to cache, or better, to make the visualiser accept more.
--
-- One refusal keeps its lens: a rule written as DECIDE clauses that is too
-- large to draw. Its drafter has done nothing wrong, and a lens that silently
-- went missing would not say why, so the lens's title says it, and clicking it
-- answers with the whole message.
decisionGraphCodeLenses :: VersionedTextDocumentIdentifier -> TypeCheckResult -> [CodeLens]
decisionGraphCodeLenses verTextDocId typeCheck =
  foldTopLevelDecides (decisionGraphCodeLensesOf verTextDocId typeCheck) typeCheck.module'

-- | 'decisionGraphCodeLenses' of one rule.
decisionGraphCodeLensesOf :: VersionedTextDocumentIdentifier -> TypeCheckResult -> Decide Resolved -> [CodeLens]
decisionGraphCodeLensesOf verTextDocId typeCheck decide =
  graphLensOf verTextDocId decide (lensDraw verTextDocId typeCheck decide)

-- | A rule's decision graph as its lenses draw it: without simplification,
-- which is a toggle inside the panel.
lensDraw :: VersionedTextDocumentIdentifier -> TypeCheckResult -> Decide Resolved -> Either Ladder.VizError (Ladder.RenderAsLadderInfo, Ladder.VizState)
lensDraw verTextDocId typeCheck decide =
  Ladder.doVisualize decide (Ladder.mkVizConfig verTextDocId typeCheck.module' typeCheck.substitution False)

-- | The decision-graph lens of a rule, from how it is drawn.
graphLensOf :: VersionedTextDocumentIdentifier -> Decide Resolved -> Either Ladder.VizError a -> [CodeLens]
graphLensOf verTextDocId decide drawn =
  case (rangeOfNode decide, lensTitle) of
    (Just node, Just title) -> [mkDecisionGraphCodeLens title node.start]
    _ -> []
  where
    mkDecisionGraphCodeLens title srcPos = CodeLens
      { _command = Just Command
        { _title = title
        , _command = "l4.visualize"
        , _arguments = Just [Aeson.toJSON verTextDocId, Aeson.toJSON (Generically srcPos), Aeson.toJSON False]
        }
      , _range = pointRange $ srcPosToPosition srcPos
      , _data_ = Nothing
      }

    lensTitle = case drawn of
      Right _ -> Just "Decision graph"
      Left (Ladder.ClauseGroupTooLarge budget) ->
        Just ("No decision graph: these clauses would draw more than " <> Text.pack (show budget) <> " boxes")
      Left (Ladder.ClauseGroupTooLong _) ->
        Just "No decision graph: these clauses are too long to draw"
      Left _ -> Nothing

-- | The rules of a module that its Deploy would publish, by the unique of
-- their name, with the name the deploy lists them under
-- (@l4/getExportedFunctions@). None when the file has a blocking error
-- ("LSP.L4.BlockingErrors"), which the caller says.
deployableExports :: Bool -> TypeCheckResult -> Map Unique Text
deployableExports blocked tc
  | blocked = Map.empty
  | otherwise =
      Map.fromList
        [ (getUnique name, ef.exportName)
        | ef <- Export.withoutRefused (Export.checkExports env (map (.module') (transitiveDependencies tc)) tc.module') (Export.getExportedFunctions tc.module')
        , let MkDecide _ _ (MkAppForm _ name _ _) _ = ef.exportDecide
        ]
 where
  env = Shape.shapeEnvFromDeclares (foldMap (Shape.moduleDeclares . (.module')) (tc : transitiveDependencies tc)) tc.entityInfo

-- | The lenses above each top-level @DECIDE@, in this order:
--
-- 1. "Show deploy preview", on a rule its Deploy would publish
--    ('deployableExports'): command @l4.showDeployPreview@, arguments the
--    document and the name the deploy lists it under.
-- 2. The decision-graph lens ('decisionGraphCodeLenses').
-- 3. "Duty tree", on a rule that returns a contract, which has no decision
--    graph ("LSP.L4.DutyTree"): command @l4.dutyTree@ ('dutyTreeLens').
-- 4. "Interview", on a rule its Deploy would publish whose decision graph is
--    drawn, or that works out a value and so has none ("L4.Decision.Ask"):
--    command @l4.askMe@, arguments the document, the rule's position (as
--    @l4.visualize@ has it) and the rule's name as L4 prints it (as its
--    ladder names it).
decideCodeLenses :: VersionedTextDocumentIdentifier -> Map Unique Text -> TypeCheckResult -> [CodeLens]
decideCodeLenses verTextDocId deployable typeCheck =
  foldTopLevelDecides lensesOf typeCheck.module'
  where
    lensesOf decide@(MkDecide _ _ (MkAppForm _ name _ _) _) = case rangeOfNode decide of
      Nothing -> []
      Just node ->
        let exported = Map.lookup (getUnique name) deployable
            srcPos = node.start
            -- drawn once, for the graph lens and for the Interview
            drawn = lensDraw verTextDocId typeCheck decide
        in [ mkLens srcPos "Show deploy preview" "l4.showDeployPreview" [Aeson.toJSON verTextDocId, Aeson.toJSON n] | Just n <- [exported] ]
           <> graphLensOf verTextDocId decide drawn
           <> [ dutyTreeLens verTextDocId srcPos (Just (prettyLayout (getActual name))) Nothing | Set.member (getUnique name) contracts ]
           <> [ mkLens srcPos "Interview" "l4.askMe" [Aeson.toJSON verTextDocId, Aeson.toJSON (Generically srcPos), Aeson.toJSON (prettyLayout (getActual name))]
              | Just _ <- [exported], askable drawn ]

    contracts = contractRules typeCheck

    askable = \case
      Right _ -> True
      Left Ladder.InvalidDecideMustHaveBoolRetType -> True
      Left _ -> False

mkLens :: SrcPos -> Text -> Text -> [Aeson.Value] -> CodeLens
mkLens srcPos title command args = CodeLens
  { _command = Just Command { _title = title, _command = command, _arguments = Just args }
  , _range = pointRange $ srcPosToPosition srcPos
  , _data_ = Nothing
  }

-- | "Duty tree", above a rule or a @#TRACE@: command @l4.dutyTree@, arguments
-- the document and what @l4/dutyTree@ is asked for, the rule's name and line,
-- or the place of the @#TRACE@ among the file's.
dutyTreeLens :: VersionedTextDocumentIdentifier -> SrcPos -> Maybe Text -> Maybe Int -> CodeLens
dutyTreeLens verTextDocId srcPos rule place =
  mkLens srcPos "Duty tree" "l4.dutyTree"
    [ Aeson.toJSON verTextDocId
    , Aeson.object (catMaybes [("rule" Aeson..=) <$> rule, ("line" Aeson..= srcPos.line) <$ rule, ("trace" Aeson..=) <$> place]) ]
