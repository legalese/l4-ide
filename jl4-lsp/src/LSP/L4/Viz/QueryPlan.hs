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

    -- The leaves of a call drawn open are not the plan's atoms (it asks the
    -- call as a whole), but they are named as its atoms are, so that one
    -- proposition drawn in the rule and in a call, or in two calls, is one.
    cache0 = buildQueryPlanCache ladderInfo vizState
    cache = cache0 {QP.varLabelByUnique = cache0.varLabelByUnique <> opened ladderInfo.funDecl.body}
    atomIds = QP.atomIdByUnique funName paramsByUnique cache

    -- The leaves inside the calls drawn open, by unique.
    opened :: VizExpr.IRExpr -> Map Int Text
    opened = \case
      VizExpr.UBoolVar _ _ _ _ _ x -> foldMap leaves x
      VizExpr.App _ _ args _ x -> foldMap opened args <> foldMap leaves x
      e -> foldMap opened (children e)
      where
        leaves e = case e of
          VizExpr.UBoolVar _ nm _ _ _ x -> Map.singleton nm.unique nm.label <> foldMap leaves x
          VizExpr.App _ nm args _ x -> Map.singleton nm.unique nm.label <> foldMap leaves args <> foldMap leaves x
          _ -> foldMap leaves (children e)

    children :: VizExpr.IRExpr -> [VizExpr.IRExpr]
    children = \case
      VizExpr.And _ xs -> xs
      VizExpr.Or _ xs -> xs
      VizExpr.Not _ x -> [x]
      VizExpr.App _ _ xs _ _ -> xs
      VizExpr.Consider _ _ arms _ ->
        concat [[c | VizExpr.ConditionGuard c <- [arm.guard]] <> [arm.body] | arm <- arms]
      _ -> []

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
      VizExpr.UBoolVar uid nm val canInline _oldAtomId x ->
        VizExpr.UBoolVar uid nm val canInline (Map.findWithDefault (Text.pack (show nm.unique)) nm.unique atomIds) (annotateExpr <$> x)
      VizExpr.App uid nm args _oldAtomId x ->
        VizExpr.App uid nm (map annotateExpr args) (Map.findWithDefault (Text.pack (show nm.unique)) nm.unique atomIds) (annotateExpr <$> x)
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
      { VizExpr.funDecl = VizExpr.MkFunDecl fd.id fd.fnName fd.params (annotateExpr fd.body) fd.fnHead fd.fnLine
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
