{-# LANGUAGE DataKinds #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeFamilies #-}
{-# LANGUAGE TypeOperators #-}
{-# LANGUAGE ViewPatterns #-}

module Backend.DecisionQueryPlan (
  CachedDecisionQuery (..),
  decisionQueryCacheKey,
  buildDecisionQueryCacheFromCompiled,
  planTooLarge,
  orderAsksForElicitation,
  QueryAtom (..),
  QueryOutcome (..),
  QueryImpact (..),
  QueryInput (..),
  QueryAsk (..),
  QueryRefusal (..),
  QueryPlanResponse (..),
  queryPlan,
) where

import Base
import qualified L4.Decision.BooleanDecisionQuery as BDQ
import L4.FunctionSchema (Parameter (..), Parameters (..), parametersFromDecideWithErrors)
import Backend.Jl4 (CompiledModule (..))
import Data.Aeson (FromJSON, ToJSON, (.=), object)
import qualified Data.Aeson as Aeson
import qualified Data.ByteString as BS
import qualified Data.Char as Char
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Ord (Down (..))
import qualified Data.IntMap.Lazy as IntMap
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text
import Text.Read (readMaybe)
import Servant (ServerError (..), err400)

import qualified Data.UUID as UUID
import qualified Data.UUID.V5 as UUIDV5

import qualified LSP.L4.Viz.Ladder as LadderViz
import qualified LSP.L4.Viz.VizExpr as VizExpr
import LSP.L4.Viz.QueryPlan (annotateLadderWithAtomIdsUsing, ladderAtomIds, vizExprToBoolExpr)
import qualified Language.LSP.Protocol.Types as LSP

import Backend.Api (FnArguments (..), FnLiteral (..))
import qualified L4.Decision.QueryPlan as QP
import L4.Decision.QueryPlan (QueryAtom (..), QueryImpact (..), QueryInput (..), QueryOutcome (..), QueryRefusal (..))

data CachedDecisionQuery = CachedDecisionQuery
  { cacheKey :: !Text
  , ladderInfo :: !VizExpr.RenderAsLadderInfo
  , core :: !QP.CachedDecisionQuery
  , paramSchema :: !Parameters
  }

data QueryAsk = QueryAsk
  { container :: !Text
  , key :: !(Maybe Text)
  , path :: ![Text]
  , label :: !Text
  , score :: !Double
  , atoms :: ![QueryAtom]
  }
  deriving stock (Show, Generic)
  deriving anyclass (FromJSON)

-- | Strip backticks from L4 quoted identifiers when serializing to JSON.
-- Backticks are L4's syntax for allowing spaces in identifiers, but in JSON
-- we already have double quotes for string keys, so backticks shouldn't leak through.
stripBackticks :: Text -> Text
stripBackticks t = fromMaybe t $ Text.stripPrefix "`" t >>= Text.stripSuffix "`"

instance ToJSON QueryAsk where
  toJSON qa = object
    [ "container" .= stripBackticks qa.container
    , "key" .= qa.key
    , "path" .= qa.path
    , "label" .= stripBackticks qa.label
    , "score" .= qa.score
    , "atoms" .= qa.atoms
    ]

data PathSortKey
  = KSField !Int !Text
  | KSIndex !Int
  | KSWildcard
  | KSUnknown !Text
  deriving stock (Show, Eq, Ord)

orderAsksForElicitation :: Parameters -> [QueryAsk] -> [QueryAsk]
orderAsksForElicitation params =
  let
    rootSchemaFor :: QueryAsk -> Maybe Parameter
    rootSchemaFor a = Map.lookup a.container params.parameterMap

    fieldOrderIndex :: Parameter -> Map Text Int
    fieldOrderIndex p =
      let
        props = Map.keys (fromMaybe Map.empty p.parameterProperties)
        ord = fromMaybe (List.sort props) p.parameterPropertyOrder
       in Map.fromList (zip ord [0 ..])

    consumePropertyWithKey :: Map Text Parameter -> [Text] -> Maybe (Text, Parameter, [Text])
    consumePropertyWithKey props segs =
      let
        n = length segs
        tryLen k =
          let key0 = Text.intercalate "." (take k segs)
           in (\p1 -> (key0, p1, drop k segs)) <$> Map.lookup key0 props
       in
        listToMaybe (mapMaybe tryLen [n, n - 1 .. 1])

    pathSortKeyFromSchema :: Parameter -> [Text] -> [PathSortKey]
    pathSortKeyFromSchema p0 = go p0
     where
      go p segs =
        case segs of
          [] -> []
          (seg : rest) ->
            case p.parameterItems of
              Just items ->
                case seg of
                  "*" -> KSWildcard : go items rest
                  "[]" -> KSWildcard : go items rest
                  _ | Text.all Char.isDigit seg ->
                        case readMaybe (Text.unpack seg) of
                          Just idx -> KSIndex idx : go items rest
                          Nothing -> KSUnknown seg : go items rest
                  _ -> KSUnknown seg : go items rest
              Nothing ->
                case p.parameterProperties of
                  Just props ->
                    case consumePropertyWithKey props segs of
                      Nothing -> KSUnknown seg : go p rest
                      Just (fieldKey, p1, rest') ->
                        let
                          idx =
                            Map.findWithDefault maxBound fieldKey (fieldOrderIndex p)
                         in KSField idx fieldKey : go p1 rest'
                  Nothing -> KSUnknown seg : go p rest

    pathSortKey :: QueryAsk -> [PathSortKey]
    pathSortKey a =
      case rootSchemaFor a of
        Nothing -> map KSUnknown a.path
        Just root -> pathSortKeyFromSchema root a.path

    sortKey a = (Down a.score, a.container, pathSortKey a, a.label)
   in
    List.sortOn sortKey

decisionQueryCacheKey :: Text -> Text -> Text
decisionQueryCacheKey funName sourceText =
  let
    canonical =
      Text.intercalate
        "\n\n"
        [ "function=" <> funName
        , "source=" <> sourceText
        ]
  in UUID.toText (UUIDV5.generateNamed UUIDV5.namespaceURL (BS.unpack (Text.encodeUtf8 canonical)))

-- | Build the decision query cache from an already-compiled module.
-- Uses the pre-compiled AST and resolved module directly, avoiding re-typechecking.
--
-- The ladder is the rule as it is written, and the plan is built from that same
-- drawing, so the two name their leaves alike. The plan does not need the rule
-- multiplied out ('L4.Transform.simplify'): what it asks, settles and ranks is
-- read off a decision diagram, which depends on what the rule says and not on how
-- it is written, but for the order of questions that are worth the same. And
-- multiplied out, @(a AND b) OR (c AND d)@ is eight boxes for four conditions, and
-- a reader does not find the shape of the rule in them (legalese/l4-ide#1640).
--
-- The first argument is the ladder node budget (see 'Options.Options.maxLadderNodes').
-- A drawing is as large as the rule is long, except where it repeats: a row of an
-- IF, a BRANCH or a CONSIDER is drawn with the conditions of the rows before it,
-- and a condition that is itself an IF is drawn twice. So a deep or a long enough
-- one is past any size a reader could take in, and the JSON body that both
-- @query-plan@ and @ladder@ hand back is as large. This is the place to refuse
-- it: after the visualization (which is what knows the real shape) and before
-- anything that has to traverse it.
--
-- What this does NOT do is bound the visualization itself. 'LadderViz.doVisualize'
-- materialises the whole drawing before returning. Bounding that is the caller's
-- job, with the @evalTimeout@ in 'DataPlane.requireDecisionQueryCache'. The two
-- limits are separate because they bound separate things: the timeout bounds a
-- one-time build, the budget bounds a response that is re-serialized on every
-- request.
--
-- Nor does either bound the decision diagram, whose size depends on the order in
-- which the rule names its conditions as well as on their number. It is built when a
-- plan first reads it, and has limits of its own ('BDQ.planLimits').
buildDecisionQueryCacheFromCompiled ::
  (MonadError ServerError m) =>
  Int ->
  Text ->
  CompiledModule ->
  Text ->
  m CachedDecisionQuery
buildDecisionQueryCacheFromCompiled nodeBudget funName compiled sourceText = do
  let resolvedModule = compiled.compiledModule
      decide = compiled.compiledDecide
      fileName = Text.unpack funName <> ".l4"
      verDocId = mkVerDocId fileName
      -- The names of the module are resolved, its types are not: where the checker
      -- left one open and settled it later, the module says so by number, and only
      -- the substitution says which type it is.
      vizConfig =
        LadderViz.withMissingCases compiled.compiledMissingCases $
          LadderViz.withRefusingImports compiled.compiledRefusingImports $
            LadderViz.mkVizConfig verDocId resolvedModule compiled.compiledSubstitution False
      drawn =
        case LadderViz.doVisualize decide vizConfig of
          Left e -> throwError err400 {errBody = Aeson.encode $ object ["error" .= LadderViz.prettyPrintVizError e]}
          Right x -> pure x

  -- A rule that may refuse to answer is drawn all the same. It is not declined
  -- here: the decline ('compiledDecline') is the query-plan route's answer,
  -- given by 'DataPlane.queryPlanHandler'' before this cache is asked for, and
  -- the ladder route serves the picture of such a rule from this cache.
  -- Decided by Claude 2026-12-26, pending Meng's review: Meng's ruling is about
  -- the question list, not the picture.
  --
  -- The cache of such a rule holds the ordinary drawing, with its BDD and
  -- 'LadderViz.getRefusingAtoms' filled as for any rule. The drawing names those
  -- leaves with their reasons ('VizExpr.refusals'), so that a viewer asks none. A leaf that
  -- evaluation can only refuse at is marked in the BDD ('BDQ.refusing'), as for
  -- any rule.
  --
  -- A rule that misses a case is not one that may refuse: the decline reads what the
  -- drafter wrote, and it gets its plan. The missing case is a leaf of that kind, so
  -- the plan asks nothing behind it, and says that there is no answer there.
  (ladderInfo, vizState) <- drawn

  when (exceedsNodeBudget nodeBudget ladderInfo.funDecl.body) $
    throwError err400
      { errBody = Aeson.encode $ object
          [ "error" .=
              ( "The ladder diagram for `" <> funName <> "` has more than "
                  <> Text.pack (show nodeBudget)
                  <> " nodes, which is past the limit this service will build or serve. \
                     \A rule is drawn as it is written, but each row of an IF, a BRANCH or a \
                     \CONSIDER is drawn with the conditions of the rows before it, so a long \
                     \or deeply nested one grows past any size a reader could take in. Split \
                     \the decision into named sub-decisions, or raise JL4_MAX_LADDER_NODES."
                :: Text )
          ]
      }

  let (boolExpr, labels, order) = vizExprToBoolExpr ladderInfo.funDecl.body
      -- A leaf evaluation can only refuse at is not a question (R7). In a rule that
      -- is planned it is a case that a CONSIDER misses: one with a REFUSE is
      -- declined by the query-plan route before a plan is built from this.
      refusals = LadderViz.getRefusingAtoms vizState
      bddCompiled = BDQ.compileDecisionQueryWithin BDQ.planLimits order (BDQ.refusing (Set.fromList (IntMap.keys refusals)) boolExpr)
      deps = LadderViz.getAtomDeps vizState
      inputRefs = LadderViz.getAtomInputRefs vizState

      core =
        QP.CachedDecisionQuery
          { varLabelByUnique = labels
          , varDepsByUnique = deps
          , varInputRefsByUnique =
              fmap
                (Set.map (\ref -> QP.MkInputRef ref.rootUnique ref.path))
                inputRefs
          , compiled = bddCompiled
          , priorsByUnique = VizExpr.boolPriorsFromBody ladderInfo.funDecl.body
          , refusalsByUnique = refusals
          , leafKeyByUnique = LadderViz.getLeafKeys vizState
          }

      -- Put the ladder's leaves into the SAME atomId namespace the query plan
      -- will answer in (upstream smucclaw/l4-ide#935).
      --
      -- Before this, the two surfaces minted different ids for the same atom, so
      -- a client that fetched the diagram and then posted answers keyed by its
      -- atomIds — the natural thing for a ladder-embedded wizard, and what the
      -- Reg CF wizard does — got a 200 and a silent no-op: no 4xx, no warning,
      -- verdict unchanged. jl4-lsp had reconciled them since the beginning by
      -- calling annotateLadderWithAtomIds before serving the ladder; the service
      -- never had, so the IDE and the deployed service disagreed about what a
      -- question was called.
      --
      -- Both now hash the same thing, each leaf's C1 term key as the ladder
      -- recorded it (R3, WHERE-INLINING-SPEC §10.1), so what is left to do here is
      -- name them under @funName@ — the name this deployment serves the function
      -- under, and the same one 'queryPlan' will be handed — rather than the
      -- diagram's own @fnName@ label, so the two cannot drift apart if a function
      -- is ever registered under something other than its DECIDE name.
      joinableLadder =
        annotateLadderWithAtomIdsUsing (ladderAtomIds funName core) ladderInfo

  pure
    CachedDecisionQuery
      { cacheKey = decisionQueryCacheKey funName sourceText
      , ladderInfo = joinableLadder
      , core
      , paramSchema = parametersFromDecideWithErrors resolvedModule decide []
      }

-- | Is the rule's decision diagram past the limits of a plan ('BDQ.planLimits'), so
-- that no plan can be made? Asking builds the diagram the first time, so ask under a
-- time limit. The ladder of such a rule is drawn all the same.
planTooLarge :: CachedDecisionQuery -> Bool
planTooLarge cached = cached.core.compiled.overBudget

-- | Does this ladder body have more than @budget@ nodes?
--
-- Fuel-limited: it stops the moment the budget is blown, so the answer costs
-- @O(budget)@ and never @O(size)@. That does not make the oversized ladder
-- cheap — 'LadderViz.doVisualize' has already built it, which is the expensive
-- part, and is why @evalTimeout@ exists alongside this — but it does keep the
-- guard itself from becoming a second traversal of the very thing it is
-- refusing, and it keeps the guard honest if the visualizer is ever made lazier.
--
-- An explicit worklist rather than a fold, so nothing forces the (potentially
-- enormous) argument list of a wide @Or@ beyond the element being counted.
exceedsNodeBudget :: Int -> VizExpr.IRExpr -> Bool
exceedsNodeBudget budget root = go budget [root]
 where
  go :: Int -> [VizExpr.IRExpr] -> Bool
  go fuel _ | fuel <= 0 = True
  go _    []            = False
  go fuel (e : rest)    = go (fuel - 1) (children e <> rest)

  children :: VizExpr.IRExpr -> [VizExpr.IRExpr]
  children = \case
    VizExpr.And _ args            -> args
    VizExpr.Or _ args             -> args
    VizExpr.Not _ negand          -> [negand]
    VizExpr.Implies _ scope req _ -> [scope, req]
    VizExpr.App _ _ args _ _      -> args
    VizExpr.UBoolVar{}            -> []
    VizExpr.TrueE{}               -> []
    VizExpr.FalseE{}              -> []
    VizExpr.InertE{}              -> []

mkVerDocId :: FilePath -> LSP.VersionedTextDocumentIdentifier
mkVerDocId fileName =
  LSP.VersionedTextDocumentIdentifier
    { _uri = LSP.filePathToUri fileName
    , _version = 1
    }


data QueryPlanResponse = QueryPlanResponse
  { determined :: !(Maybe Bool)
  -- ^ The FUNCTION's truth value. Correct, and NOT a verdict — see 'verdict'.
  , verdict :: !QP.Verdict
  -- ^ What may be shown to a user. Clients should switch on THIS: for a rule stated as
  -- a seam, @Complies@ and @NotApplicable@ are both @determined = true@ (DESIGN §25.3).
  , stillNeeded :: ![QueryAtom]
  , ranked :: ![QueryAtom]
  , inputs :: ![QueryInput]
  , asks :: ![QueryAsk]
  , impact :: !(Map Int QueryImpact)
  , impactByAtomId :: !(Map Text QueryImpact)
  , note :: !Text
  , refusal :: !(Maybe QueryRefusal)
  -- ^ Where evaluation of this case is sure to refuse (R7): why, with the reason
  -- @/evaluation@ gives. @null@ everywhere else.
  , ladder :: !(Maybe VizExpr.RenderAsLadderInfo)
  }
  deriving stock (Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

queryPlan :: Text -> CachedDecisionQuery -> FnArguments -> QueryPlanResponse
queryPlan name cached args =
  let
    paramsByUnique :: Map Int Text
    paramsByUnique =
      Map.fromList [(p.unique, p.label) | p <- cached.ladderInfo.funDecl.params]

    flattenBoolBindings :: Text -> FnLiteral -> [(Text, Bool)]
    flattenBoolBindings prefix = \case
      FnLitBool b -> [(prefix, b)]
      FnArray xs ->
        concat
          [ flattenBoolBindings (prefix <> "." <> Text.pack (show (idx :: Int))) v
          | (idx, v) <- zip [0 ..] xs
          ]
      FnObject kvs ->
        concat
          [ flattenBoolBindings (prefix <> "." <> k) v
          | (k, v) <- kvs
          ]
      _ -> []

    flattenedLabelBindings :: [(Text, Bool)]
    flattenedLabelBindings =
      concat
        [ case mv of
            Nothing -> []
            Just v -> flattenBoolBindings k v
        | (k, mv) <- Map.toList args.fnArguments
        ]
    QP.QueryPlanResponse{determined, verdict, stillNeeded, ranked, inputs, asks = asksRanked, impact, impactByAtomId, note, refusal} =
      QP.queryPlan name paramsByUnique cached.core flattenedLabelBindings

    asksEnriched =
      [ QueryAsk
          { container = a.container
          , key = a.key
          , path = a.path
          , label = a.label
          , score = a.score
          , atoms = a.atoms
          }
      | a <- asksRanked
      ]
    asksOrdered = orderAsksForElicitation cached.paramSchema asksEnriched
   in
    QueryPlanResponse
      { determined
      , verdict
      , stillNeeded
      , ranked
      , inputs
      , asks = asksOrdered
      , impact
      , impactByAtomId
      , note
      , refusal
      , ladder = Just cached.ladderInfo
      }
