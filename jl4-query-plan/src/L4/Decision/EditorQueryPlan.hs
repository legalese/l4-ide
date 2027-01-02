-- | The web editor's query planner: a pure function from L4 source to the
-- JSON answer the browser shows, which jl4-wasm exports to JavaScript.
--
-- It bridges jl4-core's visualization pipeline with this package's query
-- planning. It sits here, and not in jl4-wasm, so that a native test suite runs
-- it from a library.
module L4.Decision.EditorQueryPlan (l4QueryPlan, l4QueryPlanOf) where

import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Aeson.Key
import qualified Data.Aeson.KeyMap as Aeson.KeyMap
import qualified Data.IntMap.Lazy as IntMap
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Data.Text.Lazy as LazyText
import qualified Data.Text.Lazy.Encoding as LazyText
import Data.Text.Encoding (encodeUtf8)

import L4.API.CheckedSource (CheckedSource(..), checkedSource)
import L4.API.VirtualFS (ResolvedImport(..), TypeCheckWithDepsResult(..))
import L4.Refusal (planDecline)
import L4.TypeCheck (severity)
import L4.TypeCheck.Types (CheckResult (..), Severity (..))
import qualified L4.Viz.Ladder as Ladder
import L4.Viz.MissingCases (missingCasesFrom)
import qualified L4.Viz.VizExpr as VizExpr
import qualified L4.Decision.BooleanDecisionQuery as BDQ
import qualified L4.Decision.QueryPlan as QP

-- | Compute a query plan given L4 source, function name, and boolean bindings (as JSON).
--
-- Returns JSON-encoded QueryPlanResponse; for a rule that may refuse to
-- answer, the decline ('L4.Refusal.PlanDecline'), whose @error@ says why; or a
-- JSON error object.
l4QueryPlan :: Text.Text -> Text.Text -> Text.Text -> Text.Text -> Text.Text
l4QueryPlan = l4QueryPlanOf . checkedSource

-- | 'l4QueryPlan' of a source that has been checked already, for the export,
-- which keeps the check of the last source ("L4.API.CheckedSource").
l4QueryPlanOf :: CheckedSource -> Text.Text -> Text.Text -> Text.Text -> Text.Text
l4QueryPlanOf source uriText functionName bindingsJson =
  case source.check of
    Left (_, errors) ->
      encodeJson $ Aeson.object ["error" Aeson..= Text.intercalate "; " errors]
    Right result ->
      -- Only an SError-severity diagnostic is a type check error; a #CHECK
      -- info or a warning (exhaustiveness, the ASSUME deprecation) is not.
      if any ((== SError) . severity) result.tcdErrors
        then encodeJson $ Aeson.object ["error" Aeson..= ("Type check error" :: Text.Text)]
        else
          -- A rule that may refuse to answer gets no plan. The decline, read
          -- from what the rule and the definitions it calls are written to
          -- do, through every module it imports, is the answer, before any
          -- ladder is drawn. So the only leaf below that evaluation can only
          -- refuse at ('Ladder.getRefusingAtoms') is a case that a CONSIDER
          -- misses: a REFUSE would be one of the rule's reasons.
          case Ladder.findDecideByName result.tcdModule functionName
                 >>= planDecline (result.tcdModule : map (\ri -> ri.riTypeChecked.program) result.tcdResolvedImports) of
           Just declined -> encodeJson declined
           Nothing ->
            -- The rule as it is written, as the service plans it: multiplied out
            -- ('L4.Transform.simplify') a condition is drawn several times over, and
            -- each copy of a comparison or a call is then a question of its own.
            case Ladder.visualizeByNameWithStateAndCases (missingCasesFrom result.tcdErrors) result.tcdUri uriText 1 result.tcdModule result.tcdSubstitution False functionName of
            Left _ ->
              encodeJson $ Aeson.object ["error" Aeson..= ("Function not found or not visualizable" :: Text.Text)]
            Right (ladderInfo, vizState) ->
              let -- Build CachedDecisionQuery from viz results
                  (boolExpr, labels, order) = vizExprToBoolExpr ladderInfo.funDecl.body
                  refusals = Ladder.getRefusingAtoms vizState
                  compiled = BDQ.compileDecisionQueryWithin BDQ.planLimits order (BDQ.refusing (Set.fromList (IntMap.keys refusals)) boolExpr)
                  deps = Ladder.getAtomDeps vizState
                  inputRefs = Ladder.getAtomInputRefs vizState
                  cache = QP.CachedDecisionQuery
                    { varLabelByUnique = labels
                    , varDepsByUnique = deps
                    , varInputRefsByUnique =
                        fmap (Set.map (\ref -> QP.MkInputRef ref.rootUnique ref.path)) inputRefs
                    , compiled = compiled
                    , priorsByUnique = VizExpr.boolPriorsFromBody ladderInfo.funDecl.body
                    , refusalsByUnique = refusals
                    , leafKeyByUnique = Ladder.getLeafKeys vizState
                    }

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

              in if compiled.overBudget
                   then encodeJson $ Aeson.object ["error" Aeson..= QP.tooLargeMessage functionName]
                   else encodeJson (QP.queryPlan functionName paramsByUnique cache flatBindings)

-- | Convert a jl4-core VizExpr.IRExpr to a BoolExpr for BDD compilation.
vizExprToBoolExpr ::
  VizExpr.IRExpr ->
  (BDQ.BoolExpr Int, Map.Map Int Text.Text, [Int])
vizExprToBoolExpr expr =
  let (e, labels, order0) = go expr
   in (e, labels, List.nub order0)
 where
  go :: VizExpr.IRExpr -> (BDQ.BoolExpr Int, Map.Map Int Text.Text, [Int])
  go = \case
    VizExpr.TrueE _ _ -> (BDQ.BTrue, mempty, [])
    VizExpr.FalseE _ _ -> (BDQ.BFalse, mempty, [])
    VizExpr.UBoolVar _ nm _ _ _ _ _ _ ->
      let u = nm.unique
       in (BDQ.BVar u, Map.singleton u nm.label, [u])
    VizExpr.App _ nm _args _ _ ->
      let u = nm.unique
       in (BDQ.BVar u, Map.singleton u nm.label, [u])
    VizExpr.Not _ x ->
      let (ex, m, o) = go x
       in (BDQ.BNot ex, m, o)
    -- As 'LSP.L4.Viz.QueryPlan.vizExprToBoolExpr': a seam is handed over intact,
    -- so the verdict can tell a vacuous TRUE from compliance (DESIGN §25.3).
    VizExpr.Implies _ scope requirement _seam ->
      let (ep, mp, op) = go scope
          (eq, mq, oq) = go requirement
       in (BDQ.BImplies ep eq, mp <> mq, op <> oq)
    VizExpr.And _ xs ->
      let (es, ms, os) = unzip3 (map go xs)
       in (BDQ.BAnd es, mconcat ms, mconcat os)
    VizExpr.Or _ xs ->
      let (es, ms, os) = unzip3 (map go xs)
       in (BDQ.BOr es, mconcat ms, mconcat os)
    VizExpr.InertE _ _ VizExpr.InertAnd -> (BDQ.BTrue, mempty, [])
    VizExpr.InertE _ _ VizExpr.InertOr -> (BDQ.BFalse, mempty, [])

-- | Encode a value to JSON text.
encodeJson :: Aeson.ToJSON a => a -> Text.Text
encodeJson = LazyText.toStrict . LazyText.decodeUtf8 . Aeson.encode
