{-# LANGUAGE LambdaCase #-}

module LSP.L4.Viz.QueryPlan (
  buildQueryPlanCache,
  buildParamsByUnique,
  annotateLadderWithAtomIds,
  queryPlanFromLadder,
  queryPlanFromLadderWith,
  QP.QueryPlanOptions (..),
  vizExprToBoolExpr,
) where

import Base
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text

import qualified L4.Decision.BooleanDecisionQuery as BDQ
import L4.Decision.LadderQuery (cachedDecisionQueryFromLadder, ladderBoolExpr)
import qualified L4.Decision.QueryPlan as QP

import qualified LSP.L4.Viz.Ladder as LadderViz
import qualified LSP.L4.Viz.VizExpr as VizExpr

-- | Extract parameter labels keyed by unique from a RenderAsLadderInfo.
buildParamsByUnique :: VizExpr.RenderAsLadderInfo -> Map Int Text
buildParamsByUnique ladderInfo =
  Map.fromList
    [ (p.unique, p.label)
    | p <- ladderInfo.funDecl.params
    ]

annotateLadderWithAtomIds ::
  VizExpr.RenderAsLadderInfo ->
  LadderViz.VizState ->
  VizExpr.RenderAsLadderInfo
annotateLadderWithAtomIds ladderInfo vizState =
  let
    funName :: Text
    funName = ladderInfo.funDecl.fnName.label

    paramsByUnique :: Map Int Text
    paramsByUnique =
      Map.fromList
        [ (p.unique, p.label)
        | p <- ladderInfo.funDecl.params
        ]

    cache = buildQueryPlanCache ladderInfo vizState
    atomIds = QP.atomIdByUnique funName paramsByUnique cache

    annotateExpr :: VizExpr.IRExpr -> VizExpr.IRExpr
    annotateExpr = \case
      VizExpr.And uid xs ->
        VizExpr.And uid (map annotateExpr xs)
      VizExpr.Or uid xs ->
        VizExpr.Or uid (map annotateExpr xs)
      VizExpr.Not uid x ->
        VizExpr.Not uid (annotateExpr x)
      VizExpr.TrueE uid nm ->
        VizExpr.TrueE uid nm
      VizExpr.FalseE uid nm ->
        VizExpr.FalseE uid nm
      VizExpr.UBoolVar uid nm val canInline _oldAtomId ->
        VizExpr.UBoolVar uid nm val canInline (Map.findWithDefault (Text.pack (show nm.unique)) nm.unique atomIds)
      VizExpr.App uid nm args _oldAtomId ->
        VizExpr.App uid nm (map annotateExpr args) (Map.findWithDefault (Text.pack (show nm.unique)) nm.unique atomIds)
      VizExpr.InertE uid txt ctx ->
        VizExpr.InertE uid txt ctx  -- Inert elements pass through unchanged
      -- A lane keeps the atomId it was drawn with, which the plan's choices
      -- carry too.
      VizExpr.Consider uid scrutinee arms missing ->
        VizExpr.Consider uid scrutinee (map annotateArm arms) missing

    annotateArm :: VizExpr.ConsiderArm -> VizExpr.ConsiderArm
    annotateArm arm =
      VizExpr.MkConsiderArm arm.id arm.name arm.atomId
        ( case arm.guard of
            VizExpr.ConditionGuard c -> VizExpr.ConditionGuard (annotateExpr c)
            g -> g
        )
        arm.binds
        arm.covers
        (annotateExpr arm.body)

    fd = ladderInfo.funDecl
   in
    ladderInfo
      { VizExpr.funDecl = VizExpr.MkFunDecl fd.id fd.fnName fd.params (annotateExpr fd.body) fd.fnHead
      }

buildQueryPlanCache :: VizExpr.RenderAsLadderInfo -> LadderViz.VizState -> QP.CachedDecisionQuery
buildQueryPlanCache ladderInfo vizState =
  cachedDecisionQueryFromLadder
    ladderInfo.funDecl.body
    (LadderViz.getAtomDeps vizState)
    (LadderViz.getAtomInputRefs vizState)

queryPlanFromLadder ::
  Text ->
  -- | Parameter labels keyed by unique.
  Map Int Text ->
  VizExpr.RenderAsLadderInfo ->
  LadderViz.VizState ->
  [(Text, Bool)] ->
  QP.QueryPlanResponse
queryPlanFromLadder = queryPlanFromLadderWith QP.defaultQueryPlanOptions

-- | 'queryPlanFromLadder', with the route when asked for.
queryPlanFromLadderWith ::
  QP.QueryPlanOptions ->
  Text ->
  -- | Parameter labels keyed by unique.
  Map Int Text ->
  VizExpr.RenderAsLadderInfo ->
  LadderViz.VizState ->
  [(Text, Bool)] ->
  QP.QueryPlanResponse
queryPlanFromLadderWith options funName paramsByUnique ladderInfo vizState flattenedLabelBindings =
  QP.queryPlanWith options funName paramsByUnique (buildQueryPlanCache ladderInfo vizState) flattenedLabelBindings

-- | The ladder as a boolean formula ('ladderBoolExpr').
vizExprToBoolExpr ::
  VizExpr.IRExpr ->
  (BDQ.BoolExpr Int, Map Int Text, [Int])
vizExprToBoolExpr = ladderBoolExpr
