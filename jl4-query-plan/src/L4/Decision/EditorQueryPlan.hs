-- | The web editor's query planner: a pure function from L4 source to the
-- JSON answer the browser shows, which jl4-wasm exports to JavaScript.
--
-- It bridges jl4-core's visualization pipeline with this package's query
-- planning.
module L4.Decision.EditorQueryPlan (l4QueryPlan, l4QueryPlanOf, l4Ask, l4AskOf) where

import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Aeson.Key
import qualified Data.Aeson.KeyMap as Aeson.KeyMap
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text
import qualified Data.Text.Lazy as LazyText
import qualified Data.Text.Lazy.Encoding as LazyText
import Data.Text.Encoding (encodeUtf8)

import L4.API.CheckedSource (CheckedSource(..), checkedSource)
import L4.API.VirtualFS (ResolvedImport(..), TypeCheckWithDepsResult(..))
import L4.API (editorImports, evaluateImports)
import qualified L4.Decision.Ask as Ask
import qualified L4.EvaluateLazy as EL
import L4.Export.ModuleInfo (moduleDeclaresOnly)
import L4.TracePolicy (cliDefaultPolicy)
import L4.Refusal (planDecline)
import L4.TypeCheck (severity)
import L4.TypeCheck.Types (CheckResult (..), Severity (..))
import qualified L4.Viz.Ladder as Ladder
import L4.Viz.Lanes (missingCasesFrom)
import L4.Viz.VizExpr (FunDecl (..), Name (..), RenderAsLadderInfo (..))
import L4.Decision.LadderQuery (cachedDecisionQueryWithLadderAtomIds)
import qualified L4.Decision.QueryPlan as QP

-- | Compute a query plan given L4 source, function name, and boolean bindings (as JSON).
--
-- Returns JSON-encoded QueryPlanResponse; for a rule that may refuse to
-- answer, the decline ('L4.Refusal.PlanDecline'), whose @error@ says why;
-- or a JSON error object.
l4QueryPlan :: Text.Text -> Text.Text -> Text.Text -> Text.Text -> Text.Text
l4QueryPlan = l4QueryPlanOf . checkedSource

l4QueryPlanOf :: CheckedSource -> Text.Text -> Text.Text -> Text.Text -> Text.Text
l4QueryPlanOf source uriText functionName bindingsJson =
  case source.check of
    Left (_, errors) ->
      encodeJson $ Aeson.object ["error" Aeson..= Text.intercalate "; " errors]
    Right result ->
      -- Only an SError-severity diagnostic is a type check error; a #CHECK
      -- info or a warning (exhaustiveness, for example) is not.
      if any ((== SError) . severity) result.tcdErrors
        then encodeJson $ Aeson.object ["error" Aeson..= ("Type check error" :: Text.Text)]
        else
          -- A rule that may refuse to answer gets no plan. The decline, read
          -- from what the rule and the definitions it calls are written to
          -- do, through every module it imports, is the answer, before any
          -- ladder is drawn.
          case Ladder.findDecideByName result.tcdModule functionName
                 >>= planDecline (result.tcdModule : map (\ri -> ri.riTypeChecked.program) result.tcdResolvedImports) of
           Just declined -> encodeJson declined
           Nothing ->
            -- Drawn as the editor draws it, so the questions read as its boxes do.
            case Ladder.editorLadderByName (editorImports result) (missingCasesFrom result.tcdErrors) result.tcdUri uriText 1 result.tcdModule result.tcdSubstitution True functionName of
            Left _ ->
              encodeJson $ Aeson.object ["error" Aeson..= ("Function not found or not visualizable" :: Text.Text)]
            Right (ladderInfo, vizState) ->
              -- The editor draws the ladder in a call of its own
              -- (l4_visualize_by_name) and answers it by its atomIds, so the
              -- plan's atoms keep the ladder's.
              let cache =
                    cachedDecisionQueryWithLadderAtomIds
                      ladderInfo.funDecl.body
                      (Ladder.getAtomDeps vizState)
                      (Ladder.getAtomInputRefs vizState)

                  -- Parse bindings from JSON
                  paramsByUnique = Map.fromList
                    [ (p.unique, p.label)
                    | p <- ladderInfo.funDecl.params
                    ]

                  flatBindings :: [(Text.Text, Bool)]
                  flatBindings = case Aeson.decodeStrict' (encodeUtf8 bindingsJson) of
                    Just (Aeson.Object obj) ->
                      [ (Aeson.Key.toText k, v)
                      | (k, Aeson.Bool v) <- Aeson.KeyMap.toList obj
                      ]
                    _ -> []

                  result' = QP.queryPlan functionName paramsByUnique cache flatBindings
              in encodeJson result'


-- | The Interview in the browser: the next question for a rule, given the values
-- of its inputs (a JSON object by name) and the answers to the boxes asked as
-- they are drawn (a JSON object by atomId), as the language server's @l4/ask@
-- gives it ('Ask.askRule'). For a rule that may refuse to answer, the
-- decline; or a JSON error object.
l4Ask :: Text.Text -> Text.Text -> Text.Text -> Text.Text -> Text.Text -> IO Text.Text
l4Ask = l4AskOf . checkedSource

l4AskOf :: CheckedSource -> Text.Text -> Text.Text -> Text.Text -> Text.Text -> IO Text.Text
l4AskOf source _uriText functionName valuesJson answersJson =
  case source.check of
    Left (_, errors) ->
      pure $ encodeJson $ Aeson.object ["error" Aeson..= Text.intercalate "; " errors]
    Right result
      | any ((== SError) . severity) result.tcdErrors ->
          pure $ encodeJson $ Aeson.object ["error" Aeson..= ("Type check error" :: Text.Text)]
      | Just declined <- Ladder.findDecideByName result.tcdModule functionName
          >>= planDecline (result.tcdModule : modulesOf result) ->
          pure (encodeJson declined)
      | otherwise -> do
          -- Ask works the boxes out unasked: never over the network, with
          -- no trace.
          evalConfig <- EL.resolveEvalConfigWithSafeMode Nothing cliDefaultPolicy True
          importEnv <- evaluateImports evalConfig result.tcdResolvedImports
          let src = Ask.MkAskSource
                { module' = result.tcdModule
                , uri = result.tcdUri
                , substitution = result.tcdSubstitution
                , missingCases = missingCasesFrom result.tcdErrors
                , imports = editorImports result
                , declares = concatMap moduleDeclaresOnly (result.tcdModule : modulesOf result)
                , evaluate = Ask.evaluateExprs evalConfig result.tcdEntityInfo importEnv result.tcdModule
                  -- the web editor's decision graph ('L4.API.l4VisualizeByName')
                , atomIds = Ask.DrawnAtomIds
                }
              values = case Aeson.decodeStrict' (encodeUtf8 valuesJson) of
                Just (Aeson.Object o) -> o
                _ -> mempty
              answers = case Aeson.decodeStrict' (encodeUtf8 answersJson) of
                Just (Aeson.Object o) -> Map.fromList [ (Aeson.Key.toText k, b) | (k, Aeson.Bool b) <- Aeson.KeyMap.toList o ]
                _ -> Map.empty
          either (\ err -> encodeJson (Aeson.object ["error" Aeson..= err])) encodeJson
            <$> Ask.askRule src functionName values answers
  where
    modulesOf result = map (\ ri -> ri.riTypeChecked.program) result.tcdResolvedImports

-- | Encode a value to JSON text.
encodeJson :: Aeson.ToJSON a => a -> Text.Text
encodeJson = LazyText.toStrict . LazyText.decodeUtf8 . Aeson.encode
