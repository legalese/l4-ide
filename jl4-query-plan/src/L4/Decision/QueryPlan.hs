{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

module L4.Decision.QueryPlan (
  InputRef (..),
  CachedDecisionQuery (..),
  QueryAtom (..),
  QueryOutcome (..),
  QueryImpact (..),
  QueryInput (..),
  QueryAsk (..),
  QueryChoice (..),
  QueryLane (..),
  QueryStop (..),
  QueryRoute (..),
  RouteNext (..),
  QueryPlanResponse (..),
  ChoiceGroup (..),
  ChoiceLane (..),
  QueryPlanOptions (..),
  defaultQueryPlanOptions,
  atomIdByUnique,
  stripBackticks,
  queryPlan,
  queryPlanWith,
) where

import Base
import qualified L4.Decision.BooleanDecisionQuery as BDQ
import Control.Applicative ((<|>))
import Data.Aeson (FromJSON, ToJSON, (.=), object)
import qualified Data.Aeson as Aeson
import qualified Data.IntMap.Lazy as IntMap
import Data.IntMap.Lazy (IntMap)
import qualified Data.IntSet as IntSet
import Data.IntSet (IntSet)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import Data.Ord (Down (..))
import qualified Data.Text as Text
import qualified Data.Text.Encoding as Text
import Text.Read (readMaybe)

import qualified L4.Crypto.UUID5 as UUID5

inputRefsClosureByUnique :: CachedDecisionQuery -> IntMap (Set InputRef)
inputRefsClosureByUnique cached =
  let
    depMap :: IntMap IntSet
    depMap = cached.varDepsByUnique

    directRefs :: IntMap (Set InputRef)
    directRefs = cached.varInputRefsByUnique

    allUniques :: [Int]
    allUniques =
      Set.toList $
        Set.fromList (Map.keys cached.varLabelByUnique)
          <> Set.fromList (IntMap.keys depMap)
          <> Set.fromList (IntMap.keys directRefs)
          <> Set.fromList (concatMap IntSet.toList (IntMap.elems depMap))

    go :: IntMap (Set InputRef) -> IntSet -> Int -> (Set InputRef, IntMap (Set InputRef))
    go memo visiting u =
      case IntMap.lookup u memo of
        Just s -> (s, memo)
        Nothing ->
          let
            base = IntMap.findWithDefault Set.empty u directRefs
           in
            if IntSet.member u visiting
              then (base, IntMap.insert u base memo)
              else
                let
                  visiting' = IntSet.insert u visiting
                  deps = IntSet.toList (IntMap.findWithDefault IntSet.empty u depMap)
                  (depSets, memo') =
                    List.foldl'
                      ( \(acc, memo0) d ->
                          let (childRefs, memo1) = go memo0 visiting' d
                           in (childRefs : acc, memo1)
                      )
                      ([], memo)
                      deps
                  refs = Set.unions (base : depSets)
                 in
                  (refs, IntMap.insert u refs memo')
   in
    List.foldl'
      (\memo u -> snd (go memo IntSet.empty u))
      IntMap.empty
      allUniques

data InputRef = MkInputRef
  { rootUnique :: !Int
  , path :: ![Text]
  }
  deriving stock (Show, Read, Ord, Eq, Generic)
  deriving anyclass (FromJSON, ToJSON)

data CachedDecisionQuery = CachedDecisionQuery
  { varLabelByUnique :: !(Map Int Text)
  , varDepsByUnique :: !(IntMap IntSet)
  , varInputRefsByUnique :: !(IntMap (Set InputRef))
  , compiled :: !(BDQ.CompiledDecisionQuery Int)
  , choiceGroups :: ![ChoiceGroup]
  -- ^ the CONSIDERs of the ladder, each one question whose answers are its
  -- lanes ('L4.Decision.LadderQuery.ladderChoiceGroups')
  , drawnAtomIds :: !(Map Int Text)
  -- ^ the atomIds the ladder was drawn with, used in place of the plan's
  -- own; empty when the client takes the plan's
  , stops :: !(Map Int QueryStop)
  -- ^ the CONSIDERs evaluation can reach with no WHEN for the case, where
  -- it stops, each by the variable that stands for the result there
  -- ('L4.Decision.LadderQuery.ladderStops'): no question asks it, so a
  -- result that depends on it alone is that stop
  , outcomes :: !(Set Int)
  -- ^ for a rule that works out a value, the variables that stand for the
  -- ways it can come out ('L4.Decision.LadderQuery.cachedDecisionQueryForValue'):
  -- no question asks them, and the value is settled once the result depends
  -- on nothing else. Empty for a ladder.
  , givenOnly :: !(Set Int)
  -- ^ the variables that say an input is given: answered yes, never no
  , implies :: !(IntMap [Int])
  -- ^ for a variable, the 'givenOnly' variables that asking it answers too:
  -- a condition is asked by asking its inputs
  }

-- | A CONSIDER of the ladder, asked as one question.
data ChoiceGroup = ChoiceGroup
  { choiceId :: !Int
  -- ^ the id of its node in the ladder
  , label :: !Text
  -- ^ the scrutinee, as written
  , lanes :: ![ChoiceLane]
  , binds :: ![Text]
  -- ^ the names its patterns bind, as written
  , missing :: ![Text]
  -- ^ the cases the checker found it does not cover, as written
  }
  deriving stock (Show, Eq, Generic)

-- | A lane of a CONSIDER: a WHEN or the OTHERWISE.
data ChoiceLane = ChoiceLane
  { unique :: !Int
  -- ^ its atom
  , atomId :: !Text
  , label :: !Text
  -- ^ the pattern as written; for the OTHERWISE, what it covers, or "none
  -- of the above"
  , index :: !Int
  -- ^ the arm's place in the CONSIDER
  , binding :: !(Map Int Bool)
  -- ^ what choosing it binds: the BDD variables of every lane of the
  -- CONSIDER, this one's true and the others false
  }
  deriving stock (Show, Eq, Generic)

data QueryAtom = QueryAtom
  { unique :: !Int
  , atomId :: !Text
  , label :: !Text
  , inputRefs :: ![InputRef]
  }
  deriving stock (Show, Read, Ord, Eq, Generic)
  deriving anyclass (FromJSON)

-- | Strip backticks from L4 quoted identifiers when serializing to JSON.
-- Backticks are L4's syntax for allowing spaces in identifiers, but in JSON
-- we already have double quotes for string keys, so backticks shouldn't leak through.
--
-- Only a label that is one quoted name loses them. A label of several, such as
-- a case of a CONSIDER (@`employment type` is `part-time employee`@), is kept
-- as written: stripping its ends would leave the backticks inside unpaired.
-- Sent back as a binding, either form finds its atom.
stripBackticks :: Text -> Text
stripBackticks t = case Text.stripPrefix "`" t >>= Text.stripSuffix "`" of
  Just name | not (Text.any (== '`') name) -> name
  _ -> t

-- | A lane's label is a scrutinee and a pattern, each of which may be quoted:
-- every backtick goes.
withoutBackticks :: Text -> Text
withoutBackticks = Text.filter (/= '`')

instance ToJSON QueryAtom where
  toJSON qa = object
    [ "unique" .= qa.unique
    , "atomId" .= qa.atomId
    , "label" .= stripBackticks qa.label
    , "inputRefs" .= qa.inputRefs
    ]

data QueryOutcome = QueryOutcome
  { determined :: !(Maybe Bool)
  , support :: ![QueryAtom]
  }
  deriving stock (Show, Read, Ord, Eq, Generic)
  deriving anyclass (FromJSON, ToJSON)

data QueryImpact = QueryImpact
  { ifTrue :: !QueryOutcome
  , ifFalse :: !QueryOutcome
  }
  deriving stock (Show, Read, Ord, Eq, Generic)
  deriving anyclass (FromJSON, ToJSON)

data QueryInput = QueryInput
  { inputUnique :: !Int
  , inputLabel :: !Text
  , score :: !Double
  , atoms :: ![QueryAtom]
  }
  deriving stock (Show, Read, Ord, Eq, Generic)
  deriving anyclass (FromJSON)

instance ToJSON QueryInput where
  toJSON qi = object
    [ "inputUnique" .= qi.inputUnique
    , "inputLabel" .= stripBackticks qi.inputLabel
    , "score" .= qi.score
    , "atoms" .= qi.atoms
    ]

data QueryAsk = QueryAsk
  { container :: !Text
  , key :: !(Maybe Text)
  , path :: ![Text]
  , label :: !Text
  , score :: !Double
  , atoms :: ![QueryAtom]
  }
  deriving stock (Show, Read, Ord, Eq, Generic)
  deriving anyclass (FromJSON)

instance ToJSON QueryAsk where
  toJSON qa = object
    [ "container" .= stripBackticks qa.container
    , "key" .= qa.key
    , "path" .= qa.path
    , "label" .= stripBackticks qa.label
    , "score" .= qa.score
    , "atoms" .= qa.atoms
    ]

-- | A CONSIDER still to be answered, as one question whose answers are its
-- lanes. Answering it binds every lane's atom: the chosen one's true, the
-- others false.
data QueryChoice = QueryChoice
  { choiceId :: !Int
  , label :: !Text
  , lanes :: ![QueryLane]
  , missing :: ![Text]
  -- ^ the cases no lane covers; choosing one binds every lane false
  }
  deriving stock (Show, Read, Eq, Generic)
  deriving anyclass (FromJSON)

instance ToJSON QueryChoice where
  toJSON qc = object
    [ "choiceId" .= qc.choiceId
    , "label" .= withoutBackticks qc.label
    , "lanes" .= qc.lanes
    , "missing" .= map withoutBackticks qc.missing
    ]

-- | A CONSIDER where evaluation stops: it has no WHEN for the case given.
data QueryStop = QueryStop
  { choiceId :: !Int
  -- ^ the id of its node in the ladder
  , label :: !Text
  -- ^ the scrutinee, as written
  , missing :: ![Text]
  -- ^ the cases it leaves out, as written: the case given is one of them
  }
  deriving stock (Show, Read, Eq, Generic)
  deriving anyclass (FromJSON)

instance ToJSON QueryStop where
  toJSON qs = object
    [ "choiceId" .= qs.choiceId
    , "label" .= withoutBackticks qs.label
    , "missing" .= map withoutBackticks qs.missing
    ]

data QueryLane = QueryLane
  { unique :: !Int
  , atomId :: !Text
  , label :: !Text
  , index :: !Int
  }
  deriving stock (Show, Read, Eq, Generic)
  deriving anyclass (FromJSON)

instance ToJSON QueryLane where
  toJSON ql = object
    [ "unique" .= ql.unique
    , "atomId" .= ql.atomId
    , "label" .= withoutBackticks ql.label
    , "index" .= ql.index
    ]

-- | The question to ask next, and how many questions are left.
data QueryRoute = QueryRoute
  { next :: !RouteNext
  , atMost :: !Int
  -- ^ the fewest questions, this one included, that settle the result
  -- whatever the answers
  , atLeast :: !Int
  -- ^ the questions, this one included, on the answers that settle it soonest
  , exact :: !Bool
  -- ^ False when the search gave up and these are estimates: the first
  -- ranked question, at most every open question, at least one
  }
  deriving stock (Show, Eq, Generic)
  deriving anyclass (FromJSON, ToJSON)

data RouteNext
  = NextAtom !QueryAtom
  | NextChoice !Int
  deriving stock (Show, Eq, Generic)

instance ToJSON RouteNext where
  toJSON = \case
    NextAtom a -> object ["kind" .= ("atom" :: Text), "atom" .= a]
    NextChoice c -> object ["kind" .= ("choice" :: Text), "choiceId" .= c]

instance FromJSON RouteNext where
  parseJSON = Aeson.withObject "RouteNext" \o -> do
    kind <- o Aeson..: "kind"
    case kind :: Text of
      "atom" -> NextAtom <$> o Aeson..: "atom"
      "choice" -> NextChoice <$> o Aeson..: "choiceId"
      _ -> fail ("Unknown route step kind: " <> Text.unpack kind)

data QueryPlanResponse = QueryPlanResponse
  { determined :: !(Maybe Bool)
  , stillNeeded :: ![QueryAtom]
  , ranked :: ![QueryAtom]
  , inputs :: ![QueryInput]
  , asks :: ![QueryAsk]
  , impact :: !(Map Int QueryImpact)
  , impactByAtomId :: !(Map Text QueryImpact)
  , note :: !Text
  , choices :: ![QueryChoice]
  -- ^ the CONSIDERs whose answer still matters
  , route :: !(Maybe QueryRoute)
  -- ^ only when asked for, and not once the result is determined
  , stopsAt :: !(Maybe QueryStop)
  -- ^ the CONSIDER where evaluation stops, when the answers given reach one
  -- with no WHEN for the case: the rule then has no answer, and nothing
  -- else is asked
  }
  deriving stock (Show, Generic)
  deriving anyclass (FromJSON, ToJSON)

-- | What 'queryPlanWith' computes beyond the plan.
newtype QueryPlanOptions = QueryPlanOptions
  { wantRoute :: Bool
  }
  deriving stock (Show, Eq)

defaultQueryPlanOptions :: QueryPlanOptions
defaultQueryPlanOptions = QueryPlanOptions {wantRoute = False}

-- | Each atom's atomId: the one the ladder was drawn with, when the cache has
-- them, otherwise a UUIDv5 of the function name, the atom's label and its
-- inputs.
atomIdByUnique ::
  Text ->
  -- | Parameter labels keyed by unique.
  Map Int Text ->
  CachedDecisionQuery ->
  Map Int Text
atomIdByUnique name paramsByUnique cached =
  let
    refsByUnique :: IntMap (Set InputRef)
    refsByUnique = inputRefsClosureByUnique cached

    renderInputRef :: InputRef -> Text
    renderInputRef ref =
      let
        rootLbl =
          Maybe.fromMaybe
            (Text.pack (show ref.rootUnique))
            ( Map.lookup ref.rootUnique paramsByUnique
                <|> Map.lookup ref.rootUnique cached.varLabelByUnique
            )
        pathTxt =
          case ref.path of
            [] -> ""
            xs -> "." <> Text.intercalate "." xs
       in rootLbl <> pathTxt

    stableAtomId :: Int -> Text -> Text
    stableAtomId u lbl =
      let
        refs =
          List.sort
            [ renderInputRef ref
            | ref <- Set.toList (IntMap.findWithDefault Set.empty u refsByUnique)
            ]
        canonical =
          Text.intercalate
            "|"
            ( [name, lbl]
                <> ["refs=" <> Text.intercalate ";" refs | not (null refs)]
            )
       in UUID5.toText (UUID5.generateNamed UUID5.namespaceURL (Text.encodeUtf8 canonical))
   in
    Map.fromList
      [ (u, Map.findWithDefault (stableAtomId u lbl) u cached.drawnAtomIds)
      | (u, lbl) <- Map.toList cached.varLabelByUnique
      ]

queryPlan ::
  Text ->
  -- | Parameter labels keyed by unique.
  Map Int Text ->
  CachedDecisionQuery ->
  -- | Flattened boolean bindings keyed by label (including dotted keys), plus optionally `unique` (decimal) or `atomId`.
  [(Text, Bool)] ->
  QueryPlanResponse
queryPlan = queryPlanWith defaultQueryPlanOptions

-- | 'queryPlan', with the route when asked for.
queryPlanWith ::
  QueryPlanOptions ->
  Text ->
  -- | Parameter labels keyed by unique.
  Map Int Text ->
  CachedDecisionQuery ->
  [(Text, Bool)] ->
  QueryPlanResponse
queryPlanWith options name paramsByUnique cached flattenedLabelBindings =
  let
    refsByUnique :: IntMap (Set InputRef)
    refsByUnique = inputRefsClosureByUnique cached

    paramUniqueByLabel :: Map Text Int
    paramUniqueByLabel =
      Map.fromList
        [ (lbl, u)
        | (u, lbl) <- Map.toList paramsByUnique
        ]

    -- A lane's atomId is the ladder's own, so that the client answers a
    -- CONSIDER with the ids it drew.
    laneAtomIds :: Map Int Text
    laneAtomIds =
      Map.fromList
        [ (l.unique, l.atomId)
        | g <- cached.choiceGroups
        , l <- g.lanes
        ]

    laneUniques :: Set Int
    laneUniques = Map.keysSet laneAtomIds

    -- A lane is asked about as its scrutinee is, and so is what a name its
    -- pattern binds reads.
    laneScrutinee :: Map Int Text
    laneScrutinee = Map.fromList [(l.unique, g.label) | g <- cached.choiceGroups, l <- g.lanes]

    boundScrutinee :: Map Text Text
    boundScrutinee = Map.fromList [(b, g.label) | g <- cached.choiceGroups, b <- g.binds]

    atomIdByUniqueMap :: Map Int Text
    atomIdByUniqueMap = Map.union laneAtomIds (atomIdByUnique name paramsByUnique cached)

    -- An atom drawn more than once (the same call in two lanes, say) is one
    -- atomId: binding it binds every occurrence.
    uniquesByAtomId :: Map Text [Int]
    uniquesByAtomId =
      Map.fromListWith (<>)
        [ (aid, [u])
        | (u, aid) <- Map.toList atomIdByUniqueMap
        ]

    parseUniqueKey t = readMaybe (Text.unpack t) :: Maybe Int

    parseProjectionLabel :: Text -> Maybe (Text, Text)
    parseProjectionLabel lbl = do
      (container0, rest0) <- Text.breakOn "'s " lbl & \case
        (c, r) | not (Text.null r) -> Just (c, Text.drop 3 r)
        _ -> Nothing
      let field = stripBackticks (Text.strip rest0)
      guard (not (Text.null (Text.strip container0)))
      guard (not (Text.null field))
      pure (Text.strip container0, field)

    answeredAskKeys :: Set (Text, [Text])
    answeredAskKeys =
      Set.fromList $
        concat
          [ case Text.breakOn "." k of
              (containerLabel, rest)
                | Text.null rest -> [(containerLabel, [])]
                | otherwise ->
                    let
                      raw = Text.drop 1 rest
                      singletonPath = [raw]
                      segmentedPath = filter (not . Text.null) (Text.splitOn "." raw)
                     in if singletonPath == segmentedPath
                          then [(containerLabel, singletonPath)]
                          else [(containerLabel, singletonPath), (containerLabel, segmentedPath)]
          | (k, _b) <- flattenedLabelBindings
          ]

    leafUniquesByInputRef :: Map InputRef [Int]
    leafUniquesByInputRef =
      Map.fromListWith (<>)
        [ (ref, [u])
        | (u, refs) <- IntMap.toList refsByUnique
        , [ref] <- [Set.toList refs]
        ]

    candidateInputRefsForKey :: Text -> [InputRef]
    candidateInputRefsForKey k =
      case Text.breakOn "." k of
        (containerLabel, rest) ->
          case Map.lookup containerLabel paramUniqueByLabel of
            Nothing -> []
            Just rootUnique ->
              if Text.null rest
                then [MkInputRef rootUnique []]
                else
                  let
                    raw = Text.drop 1 rest
                    singletonRef = MkInputRef rootUnique [raw]
                    segmented =
                      let segs = filter (not . Text.null) (Text.splitOn "." raw)
                       in MkInputRef rootUnique segs
                   in if singletonRef == segmented then [singletonRef] else [singletonRef, segmented]

    labelToUniques0 :: Map Text [Int]
    labelToUniques0 =
      Map.fromListWith (<>)
        [ (lbl, [u])
        | (u, lbl) <- Map.toList cached.varLabelByUnique
        ]

    projectionLabelToUniques :: Map Text [Int]
    projectionLabelToUniques =
      Map.fromListWith (<>)
        [ (container <> "." <> field, [u])
        | (u, lbl) <- Map.toList cached.varLabelByUnique
        , Just (container, field) <- [parseProjectionLabel lbl]
        ]

    labelToUniques :: Map Text [Int]
    labelToUniques =
      labelToUniques0 <> projectionLabelToUniques

    keyToLeafUniques :: Text -> [Int]
    keyToLeafUniques k =
      List.nub $
        concat
          [ Map.findWithDefault [] ref leafUniquesByInputRef
          | ref <- candidateInputRefsForKey k
          ]

    -- | Try matching a binding key with and without backticks (for spaces in identifiers).
    -- Internal labels may have backticks for L4 pretty-printing, but JSON bindings shouldn't.
    tryMatchKey :: Text -> Maybe [Int]
    tryMatchKey k =
      Map.lookup k labelToUniques
        <|> Map.lookup ("`" <> k <> "`") labelToUniques  -- Try with backticks if key has spaces
        <|> (pure <$> parseUniqueKey k)
        <|> Map.lookup k uniquesByAtomId

    -- Apply boolean bindings to atoms by:
    -- - exact label match (including dotted keys)
    -- - label with backticks added (for identifiers containing spaces)
    -- - `unique` as decimal string
    -- - atomId (stable UUIDv5)
    -- - for record parameters, treat `i.someField = true/false` as binding any leaf atom that depends solely on that input ref.
    explicitBindings :: Map Int Bool
    explicitBindings =
      Map.fromList $
        concat
          [ [ (u, b)
            | u <- Maybe.fromMaybe [] (tryMatchKey k)
            ]
              <> [ (u, b) | u <- keyToLeafUniques k ]
          | (k, b) <- flattenedLabelBindings
          ]

    -- A lane bound true chooses it: the lanes of its CONSIDER that are not
    -- bound are bound as choosing it binds them. A binding given is kept.
    knownBindings :: Map Int Bool
    knownBindings =
      List.foldl'
        ( \kb g -> case [l | l <- g.lanes, Map.lookup l.unique kb == Just True] of
            l : _ -> Map.union kb l.binding
            [] -> kb
        )
        explicitBindings
        cached.choiceGroups

    resWithStops = BDQ.queryDecision cached.compiled knownBindings

    stopVars :: Set Int
    stopVars = Map.keysSet cached.stops

    -- The variables no question asks: the stops', and a value's outcomes.
    sinkVars :: Set Int
    sinkVars = stopVars <> cached.outcomes

    -- Evaluation stops at a CONSIDER when the result depends on nothing but
    -- the variable that stands for it (and, for a value, its outcomes).
    stopsAt :: Maybe QueryStop
    stopsAt = case Set.toList resWithStops.support of
      vs@(_ : _) | all (`Set.member` sinkVars) vs, v : _ <- filter (`Set.member` stopVars) vs -> Map.lookup v cached.stops
      _ -> Nothing

    -- The plan without the stops' variables and the outcomes, which are no
    -- question.
    res :: BDQ.DecisionQueryResult Int
    res =
      let asked = Set.filter (`Set.notMember` sinkVars)
          outcome o = BDQ.QueryOutcome {determined = o.determined, support = asked o.support}
       in BDQ.DecisionQueryResult
            { determined = resWithStops.determined
            , support = asked resWithStops.support
            , ranked = filter (`Set.notMember` sinkVars) resWithStops.ranked
            , impact =
                Map.map
                  (\ vi -> BDQ.VarImpact {ifTrue = outcome vi.ifTrue, ifFalse = outcome vi.ifFalse})
                  (Map.withoutKeys resWithStops.impact sinkVars)
            }

    -- The variables in the order they are asked about. For a value, one
    -- settles it when what is left depends on its outcomes only, and an
    -- input is only ever given, never not: ties go to the order the rule is
    -- drawn in, which is the order it reads.
    rankedVars :: [Int]
    rankedVars
      | Set.null cached.outcomes = res.ranked
      | otherwise = List.sortOn (\v -> (Down (settles v), level v)) res.ranked
     where
      settles v = case Map.lookup v res.impact of
        Nothing -> 0 :: Int
        Just vi ->
          fromEnum (done vi.ifTrue)
            + (if v `Set.member` cached.givenOnly then 0 else fromEnum (done vi.ifFalse))
      done o = Maybe.isJust o.determined || Set.null o.support
      level v = Map.findWithDefault maxBound v cached.compiled.vToIdx

    atomOf :: Int -> QueryAtom
    atomOf u =
      QueryAtom
        { unique = u
        , atomId = Map.findWithDefault (Text.pack (show u)) u atomIdByUniqueMap
        , label = Map.findWithDefault (Text.pack (show u)) u cached.varLabelByUnique
        , inputRefs = Set.toList (IntMap.findWithDefault Set.empty u refsByUnique)
        }

    atomsOfSet :: Set Int -> [QueryAtom]
    atomsOfSet s = map atomOf (Set.toList s)

    impactScoreFor :: Int -> Double
    impactScoreFor atomUniq =
      let
        byUnique =
          Maybe.fromMaybe
            (0, False)
            ( do
                vi <- Map.lookup atomUniq res.impact
                let
                  impacts =
                    [ (vi.ifTrue.determined, vi.ifTrue.support)
                    , (vi.ifFalse.determined, vi.ifFalse.support)
                    ]
                  canDetermine = any (\(d, _s) -> d /= Nothing) impacts
                  shrink =
                    sum
                      [ fromIntegral (Set.size res.support - Set.size s)
                      | (_d, s) <- impacts
                      ]
                pure (shrink, canDetermine)
            )
       in (if snd byUnique then 2 else 0) + fst byUnique / max 1 (fromIntegral (Set.size res.support))

    impactJson :: Map Int QueryImpact
    impactJson =
      Map.map
        ( \vi ->
            QueryImpact
              { ifTrue = QueryOutcome vi.ifTrue.determined (atomsOfSet vi.ifTrue.support)
              , ifFalse = QueryOutcome vi.ifFalse.determined (atomsOfSet vi.ifFalse.support)
              }
        )
        res.impact

    impactByAtomIdJson :: Map Text QueryImpact
    impactByAtomIdJson =
      Map.fromList
        [ (atomIdByUniqueMap Map.! u, imp)
        | (u, imp) <- Map.toList impactJson
        , Map.member u atomIdByUniqueMap
        ]

    atomParamDeps :: Int -> [Int]
    atomParamDeps atomUniq =
      List.nub $
        [ ref.rootUnique
        | ref <- Set.toList (IntMap.findWithDefault Set.empty atomUniq refsByUnique)
        , Map.member ref.rootUnique paramsByUnique
        ]

    stillNeededAtoms :: [QueryAtom]
    stillNeededAtoms = atomsOfSet res.support

    inputAtoms :: [(Int, [QueryAtom])]
    inputAtoms =
      [ (pUniq, [a | a <- stillNeededAtoms, pUniq `elem` atomParamDeps a.unique])
      | (pUniq, _lbl) <- Map.toList paramsByUnique
      ]

    inputScores :: [(Int, Double)]
    inputScores =
      [ ( pUniq
        , sum
            [ let deps = atomParamDeps a.unique
                  w = 1 / max 1 (fromIntegral (length deps))
               in w * (1 + impactScoreFor a.unique)
            | a <- as
            ]
        )
      | (pUniq, as) <- inputAtoms
      ]

    inputsRanked =
      [ QueryInput
          { inputUnique = pUniq
          , inputLabel = Map.findWithDefault (Text.pack (show pUniq)) pUniq paramsByUnique
          , score = sc
          , atoms = Map.findWithDefault [] pUniq (Map.fromList inputAtoms)
          }
      | (pUniq, sc) <-
          List.sortOn
            (\(u, sc0) -> (Down sc0, Map.findWithDefault "" u paramsByUnique))
            inputScores
      , sc > 0
      ]

    askKeyDepsForAtom :: Int -> Set (Text, [Text])
    askKeyDepsForAtom atomUniq =
      let
        refs =
          IntMap.findWithDefault Set.empty atomUniq refsByUnique
        fallback :: Maybe (Set (Text, [Text]))
        fallback = do
          -- A lane's label reads "the scrutinee is the pattern": the
          -- scrutinee names the field.
          lbl <-
            Map.lookup atomUniq laneScrutinee
              <|> (guard (atomUniq `Set.notMember` laneUniques) *> Map.lookup atomUniq cached.varLabelByUnique)
          (c0, f0) <- parseProjectionLabel lbl
          (c, f) <- case Map.lookup c0 boundScrutinee of
            Just scrutinee -> parseProjectionLabel scrutinee
            Nothing -> pure (c0, f0)
          -- A name a CONSIDER's pattern binds is no input: the atom's inputs
          -- already say what it reads.
          guard (Set.null refs || Map.member c paramUniqueByLabel)
          let singletonPath = [f]
          let segmentedPath = filter (not . Text.null) (Text.splitOn "." f)
          pure $
            Set.fromList $
              if singletonPath == segmentedPath
                then [(c, singletonPath)]
                else [(c, singletonPath), (c, segmentedPath)]
       in
        Set.fromList
          [ (containerLabel, ref.path)
          | ref <- Set.toList refs
          , containerLabel <-
              Maybe.maybeToList
                ( Map.lookup ref.rootUnique paramsByUnique
                    <|> Map.lookup ref.rootUnique cached.varLabelByUnique
                )
          ]
          <> Maybe.fromMaybe Set.empty fallback

    askAtomsMap0 :: Map (Text, [Text]) [QueryAtom]
    askAtomsMap0 =
      Map.fromListWith (<>)
        [ (askKey, [a])
        | a <- stillNeededAtoms
        , askKey <- Set.toList (askKeyDepsForAtom a.unique)
        ]

    askAtomsMap :: Map (Text, [Text]) [QueryAtom]
    askAtomsMap =
      let
        containers = Set.fromList [c | ((c, _), _) <- Map.toList askAtomsMap0]
        atomsByUniques = fmap (Set.fromList . map (.unique)) askAtomsMap0
       in
        List.foldl'
          ( \m containerLabel ->
              let
                emptyKey = (containerLabel, [])
                otherKeys = [k | k@(_, (_ : _)) <- Map.keys m, fst k == containerLabel]
               in
                case Map.lookup emptyKey atomsByUniques of
                  Nothing -> m
                  Just emptyAtoms ->
                    if null otherKeys
                      then m
                      else
                        let otherAtoms =
                              Set.unions
                                [ Map.findWithDefault Set.empty k atomsByUniques
                                | k <- otherKeys
                                ]
                         in if emptyAtoms `Set.isSubsetOf` otherAtoms then Map.delete emptyKey m else m
          )
          askAtomsMap0
          (Set.toList containers)

    askDepsSize :: QueryAtom -> Double
    askDepsSize a =
      max 1 (fromIntegral (Set.size (askKeyDepsForAtom a.unique)))

    askScores :: Map (Text, [Text]) Double
    askScores =
      Map.mapWithKey
        (\_ atoms -> sum [(1 / askDepsSize a) * (1 + impactScoreFor a.unique) | a <- atoms])
        askAtomsMap

    asksRanked =
      [ QueryAsk
          { container = containerLabel
          , key =
              case pathSegments of
                [] -> Nothing
                xs -> Just (Text.intercalate "." xs)
          , path = pathSegments
          , label =
              case pathSegments of
                [] -> containerLabel
                xs -> containerLabel <> "." <> Text.intercalate "." xs
          , score = sc
          , atoms = Map.findWithDefault [] (containerLabel, pathSegments) askAtomsMap
          }
      | ((containerLabel, pathSegments), sc) <-
          List.sortOn
            (\((c, k), sc0) -> (Down sc0, c, k))
            (Map.toList askScores)
      , sc > 0
      , (containerLabel, pathSegments) `Set.notMember` answeredAskKeys
      ]

    noteTxt =
      "StillNeeded/ranked are boolean atoms from ladder visualization; these may be derived predicates rather than original user inputs. Bindings are matched by atom label (including dotted labels for nested fields), atom unique (as a decimal string), or atomId (a stable UUIDv5 derived from function name, atom label, and input refs). `inputs` ranks function parameters using a simple dependency-based heuristic."
        <> " `asks` ranks askable keys; for record parameters this includes projected field paths discovered via `Proj`."
        <> " `stopsAt` names the CONSIDER where evaluation stops when the answers given reach one with no WHEN for the case; `determined` is then null."
    -- The CONSIDERs whose answer still matters, each once: a CONSIDER drawn
    -- twice has the same lanes, with the same atomIds, and one answer binds
    -- both.
    groupKey :: ChoiceGroup -> [Text]
    groupKey g = map (.atomId) g.lanes

    mergedGroups :: [(ChoiceGroup, Map Int (Map Int Bool))]
    mergedGroups =
      [ (g, Map.fromListWith Map.union [(l.index, l.binding) | g' <- gs, l <- g'.lanes])
      | gs@(g : _) <- List.groupBy (\a b -> groupKey a == groupKey b) (List.sortOn groupKey cached.choiceGroups)
      ]

    groupVars :: Map Int (Map Int Bool) -> Set Int
    groupVars bindingsByLane = Set.unions (map Map.keysSet (Map.elems bindingsByLane))

    openGroups :: [(ChoiceGroup, Map Int (Map Int Bool))]
    openGroups =
      [ gb
      | gb@(_, bindingsByLane) <- mergedGroups
      , not (Set.disjoint (groupVars bindingsByLane) res.support)
      ]

    choicesJson :: [QueryChoice]
    choicesJson =
      [ QueryChoice
          { choiceId = g.choiceId
          , label = g.label
          , lanes = [QueryLane l.unique l.atomId l.label l.index | l <- g.lanes]
          , missing = g.missing
          }
      | (g, _) <- List.sortOn (\(g, _) -> g.choiceId) openGroups
      ]

    -- The questions the route is planned over: each CONSIDER, and each
    -- other atom (atoms that share an atomId are one question).
    rankOf :: Map Int Int
    rankOf = Map.fromList (zip rankedVars [0 ..])

    rankOfVars :: Set Int -> Int
    rankOfVars vs = minimum (maxBound : [r | v <- Set.toList vs, Just r <- [Map.lookup v rankOf]])

    groupedVars :: Set Int
    groupedVars = Set.unions [groupVars bl | (_, bl) <- mergedGroups]

    atomQuestions :: [[Int]]
    atomQuestions =
      Map.elems $
        Map.fromListWith
          (flip (<>))
          [ (Map.findWithDefault (Text.pack (show u)) u atomIdByUniqueMap, [u])
          | u <- Set.toList res.support
          , u `Set.notMember` groupedVars
          ]

    routeQuestions :: [(RouteNext, [Map Int Bool], Int)]
    routeQuestions =
      List.sortOn
        (\(_, _, r) -> r)
        ( [ ( NextChoice g.choiceId
            , map (<> answeredBy (Set.toList (groupVars bl))) (Map.elems bl <> noneOf g bl)
            , rankOfVars (groupVars bl)
            )
          | (g, bl) <- openGroups
          ]
            <> [ ( NextAtom (atomOf (headOr u0 [u | u <- us, u `Set.member` res.support]))
                 , answersOf us
                 , rankOfVars (Set.fromList us)
                 )
               | us@(u0 : _) <- atomQuestions
               ]
        )

    -- An input is only ever given; anything else is yes or no, and asking it
    -- gives the inputs it reads.
    answersOf :: [Int] -> [Map Int Bool]
    answersOf us
      | all (`Set.member` cached.givenOnly) us = [Map.fromList [(u, True) | u <- us]]
      | otherwise = [Map.fromList [(u, b) | u <- us] <> answeredBy us | b <- [True, False]]

    answeredBy :: [Int] -> Map Int Bool
    answeredBy us = Map.fromList [(g, True) | u <- us, g <- IntMap.findWithDefault [] u cached.implies]

    -- A missing case is an answer too: no lane is taken.
    noneOf :: ChoiceGroup -> Map Int (Map Int Bool) -> [Map Int Bool]
    noneOf g bl = [Map.fromSet (const False) (groupVars bl) | not (null g.missing)]

    headOr d = \case
      x : _ -> x
      [] -> d

    routeJson :: Maybe QueryRoute
    routeJson
      | not options.wantRoute = Nothing
      | Maybe.isJust res.determined = Nothing
      | Maybe.isJust stopsAt = Nothing
      | otherwise =
          case BDQ.planRouteWith sinkVars BDQ.defaultRouteBudget cached.compiled knownBindings [answers | (_, answers, _) <- routeQuestions] of
            BDQ.RoutePlanned qi most least
              | (step, _, _) : _ <- drop qi routeQuestions ->
                  Just QueryRoute {next = step, atMost = most, atLeast = least, exact = True}
            BDQ.RouteDecided -> Nothing
            _ -> case routeQuestions of
              (step, _, _) : _ ->
                Just QueryRoute {next = step, atMost = length routeQuestions, atLeast = 1, exact = False}
              [] -> Nothing
   in
    QueryPlanResponse
      { determined = res.determined
      , stillNeeded = atomsOfSet res.support
      , ranked = map atomOf rankedVars
      , inputs = inputsRanked
      , asks = asksRanked
      , impact = impactJson
      , impactByAtomId = impactByAtomIdJson
      , note = noteTxt
      , choices = choicesJson
      , route = routeJson
      , stopsAt
      }
