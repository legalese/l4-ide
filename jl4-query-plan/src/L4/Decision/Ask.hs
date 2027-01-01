{-# LANGUAGE ViewPatterns #-}
-- | The Interview: a rule's inputs, asked one at a time, in the order the query
-- planner says settles the rule soonest.
--
-- The questions are the rule's inputs, and the fields of a record input the
-- rule reads, each with its type: a yes or no, a number, a date, a case of an
-- enumeration, a value or none for a MAYBE. Given values, every box of the
-- editor's drawing whose inputs are all given is worked out with them
-- ('Ladder.getAtomExprs'), the planner reads what that settles, and the next
-- question is an input of the box its route asks about next. A box whose
-- inputs are all given but which cannot be worked out (it reads something no
-- input gives) is asked as it is drawn, yes or no, and a CONSIDER of such a
-- value by its cases.
--
-- A rule that works out a value, not yes or no, has no drawing. Its plan
-- reads it as whether it is worked out ('askValue'): its conditions are asked
-- as a ladder's are, and the inputs each part of the value reads once the
-- conditions lead to it. It is worked out with the values given, each one
-- not given standing for itself, until the value is the answer.
--
-- A rule that may REFUSE is asked as any other, until it is settled or a REFUSE
-- is reached, which is then its outcome.
module L4.Decision.Ask
  ( AskSource (..)
  , AtomIds (..)
  , AskType (..)
  , AskQuestion (..)
  , AskReply (..)
  , askRule
  , evaluateExprs
  , inputType
  ) where

import Base
import Control.Applicative ((<|>))
import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.IntMap.Strict as IntMap
import Data.IntMap.Strict (IntMap)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Data.Time as Time

import L4.Annotation (emptyAnno)
import qualified L4.EvaluateLazy as EL
import qualified L4.EvaluateLazy.Machine as Machine
import L4.Evaluate.ValueLazy (Environment, NF (..), Value (..), resolvedNameText)
import L4.EvaluateLazy.Machine (givenDatetime, jsonDateText, jsonForMessage, jsonTimeText, parseDatetimeText)
import L4.Export.ModuleInfo
import L4.Print (prettyLayout)
import L4.Syntax
import L4.Utils.Ratio (fromScientific, numberExpected)
import qualified L4.TypeCheck as TC
import qualified L4.Viz.Ladder as Ladder
import L4.Viz.Lanes (MissingCases)
import L4.Viz.VizExpr (FunDecl (..), RenderAsLadderInfo (..))
import qualified L4.Viz.VizExpr as V
import L4.Decision.LadderQuery (cachedDecisionQueryForValue, cachedDecisionQueryFromLadder, cachedDecisionQueryWithLadderAtomIds, ladderAtomIds, ladderPhrases, plannedAtomIds)
import qualified L4.Decision.QueryPlan as QP

-- | A checked file, as Ask reads a rule of it.
data AskSource = MkAskSource
  { module' :: Module Resolved
  , uri :: NormalizedUri
  , substitution :: TC.Substitution
  , missingCases :: MissingCases
  , imports :: Map Unique Ladder.Callee
    -- ^ the rules of the files it imports, drawn open as its own are
  , declares :: [Declare Resolved]
    -- ^ its own and its imports', for the records and enumerations an input's
    -- value is read against
  , evaluate :: [Expr Resolved] -> IO [Maybe EL.ReductionOutcome]
    -- ^ each expression worked out in the module ('evaluateExprs'):
    -- 'Nothing' when it is not worked out at all (it took too long)
  , mayRefuse :: Decide Resolved -> Bool
    -- ^ whether a rule may reach a REFUSE ('L4.Refusal.refusalReasons')
  , atomIds :: AtomIds
    -- ^ the atomIds of the decision graph the client draws beside it, which
    -- the boxes asked and the answers settled are named by
  }

-- | How the decision graph beside Ask names its atoms.
data AtomIds
  = DrawnAtomIds
    -- ^ as they are drawn ('ladderAtomIds'): the web editor's
  | PlannedAtomIds
    -- ^ as the query plan names them ('plannedAtomIds'): the language
    -- server's, which stay the same across edits of the file
  deriving stock (Eq, Show)

-- | What an input's value is, as the question asks it and the answer is
-- written in JSON.
data AskType
  = AskBoolean            -- ^ @true@ or @false@
  | AskNumber             -- ^ a number
  | AskText               -- ^ a string
  | AskDate               -- ^ @"2026-12-16"@
  | AskTime               -- ^ @"10:30:00"@
  | AskDatetime           -- ^ @"2026-12-16T10:30:00Z"@
  | AskEnum [Text]        -- ^ the case's name
  | AskVariant [(Text, [(Text, AskType)])]
    -- ^ a case and its fields: the case's name for a case without fields, or
    -- @{"Case": {its fields}}@
  | AskMaybe AskType      -- ^ @null@ for none, or the value
  | AskList AskType       -- ^ an array
  | AskRecord Text [(Text, AskType)]
    -- ^ an object of the fields, by name
  | AskOther Text         -- ^ any other type, as L4 prints it: JSON as JSONDECODE reads it
  deriving stock (Eq, Show)

instance Aeson.ToJSON AskType where
  toJSON = \case
    AskBoolean -> kind "boolean" []
    AskNumber -> kind "number" []
    AskText -> kind "text" []
    AskDate -> kind "date" []
    AskTime -> kind "time" []
    AskDatetime -> kind "datetime" []
    AskEnum cs -> kind "enum" ["cases" .= cs]
    AskVariant cs -> kind "variant" ["cases" .= [ Aeson.object ["name" .= c, "fields" .= fieldsJSON fs] | (c, fs) <- cs ]]
    AskMaybe t -> kind "maybe" ["of" .= t]
    AskList t -> kind "list" ["of" .= t]
    AskRecord n fs -> kind "record" ["name" .= n, "fields" .= fieldsJSON fs]
    AskOther t -> kind "other" ["type" .= t]
    where
      fieldsJSON fs = [ Aeson.object ["name" .= f, "type" .= t] | (f, t) <- fs ]
      kind :: Text -> [(Aeson.Key, Aeson.Value)] -> Aeson.Value
      kind k rest = Aeson.object (("kind" .= k) : rest)

-- | A question.
data AskQuestion
  = AskInput [Text] Text AskType
    -- ^ an input: its path (the input's name, then the fields read), how it
    -- reads (@member's `years of membership`@), its type
  | AskBox Text Text (Maybe V.MemberPhrase)
    -- ^ a box asked as it is drawn, by its atomId and label, and what it says
    -- when it is a call of the prelude's @elem@: yes or no
  | AskChoice QP.QueryChoice
    -- ^ a CONSIDER asked by its cases (its lanes' atomIds)
  deriving stock (Show)

instance Aeson.ToJSON AskQuestion where
  toJSON = \case
    AskInput path label ty -> Aeson.object ["kind" .= ("input" :: Text), "path" .= path, "label" .= label, "type" .= ty]
    AskBox atomId label phrase -> Aeson.object $
      ["kind" .= ("box" :: Text), "atomId" .= atomId, "label" .= label] <> [ "phrase" .= p | Just p <- [phrase] ]
    AskChoice c -> Aeson.object ["kind" .= ("choice" :: Text), "choice" .= c]

questionKey :: AskQuestion -> Text
questionKey = \case
  AskInput path _ _ -> "input:" <> Text.intercalate "\US" path
  AskBox atomId _ _ -> "box:" <> atomId
  AskChoice c -> "choice:" <> Text.unwords [ l.atomId | l <- c.lanes ]

data AskReply = MkAskReply
  { determined :: Maybe Bool
    -- ^ the rule's answer, once what is given settles it: as the planner
    -- reads the boxes worked out, or else as 'value' has it
  , value :: Maybe Bool
    -- ^ the rule worked out from what is given, when that needs nothing that
    -- is not: an answer that holds whatever the rest are
  , next :: Maybe AskQuestion
    -- ^ the question the planner's route asks next
  , open :: [AskQuestion]
    -- ^ every question whose answer still matters, the next first: no more
    -- are left to ask than these
  , settled :: Map Text Bool
    -- ^ the boxes what is given settles, by atomId, for the drawing
  , stops :: Maybe QP.QueryStop
    -- ^ the CONSIDER where evaluation stops, when what is given reaches one
    -- with no WHEN for the case: the rule has no answer, and nothing is asked
  , graph :: Bool
    -- ^ whether the rule answers yes or no, and has a decision graph the
    -- answers can be shown on: not so for a rule that works out a value
  , result :: Maybe Aeson.Value
    -- ^ for a rule that works out a value, the value, once what is given is
    -- enough to work it out ('answerJSON')
  , fails :: Maybe Text
    -- ^ for a rule that works out a value, why it cannot be worked out with
    -- what is given (it divides by zero, or has no WHEN for the case)
  , refuses :: Maybe Text
    -- ^ the reason of the REFUSE that what is given leads to: the rule's outcome
  , estimate :: Bool
    -- ^ whether 'open' may hold questions that do not matter: for a rule too
    -- large to plan, the inputs it reads, whatever the case
  }
  deriving stock (Show)

instance Aeson.ToJSON AskReply where
  toJSON r = Aeson.object
    [ "determined" .= r.determined
    , "value" .= r.value
    , "next" .= r.next
    , "open" .= r.open
    , "settled" .= r.settled
    , "stops" .= r.stops
    , "graph" .= r.graph
      -- an object, so that a value of none (@null@) is an answer too
    , "result" .= fmap (\ v -> Aeson.object ["value" .= v]) r.result
    , "fails" .= r.fails
    , "refuses" .= r.refuses
    , "estimate" .= r.estimate
    ]

-- | The rule's next question, given the values of some of its inputs (an
-- object by input name, fields by name, a record's fields given one at a
-- time) and the answers to the boxes asked as they are drawn (by atomId).
askRule :: AskSource -> Text -> Aeson.Object -> Map Text Bool -> IO (Either Text AskReply)
askRule src fnName values answers =
  case (Ladder.findDecideByName src.module' fnName, Ladder.editorLadderByName src.imports src.missingCases src.uri "" 1 src.module' src.substitution False fnName) of
    (Nothing, _) -> pure (Left ("no rule " <> fnName))
    (Just decide, Left Ladder.InvalidDecideMustHaveBoolRetType) -> askValue src fnName decide values
    (_, Left err) -> pure (Left (Ladder.prettyPrintVizError err))
    (Just decide@(MkDecide _ _ _ ruleBody), Right (info, st)) -> case standIns mi src.uri (paramsOf decide) values of
      Left err -> pure (Left err)
      Right standing -> do
        let params = paramsOf decide
            bindings = withStandIns src.uri standing (const Nothing)
            body = info.funDecl.body
            refsOf u = IntMap.findWithDefault Set.empty u (Ladder.getAtomAskRefs st)
            given = givenRef mi params values
            name = info.funDecl.fnName.label
            deps = Ladder.getAtomDeps st
            inputRefs = Ladder.getAtomInputRefs st
            paramsByUnique = Map.fromList [ (u, l) | V.MkName u l <- info.funDecl.params ]
            (cache, idOf) = case src.atomIds of
              DrawnAtomIds -> (cachedDecisionQueryWithLadderAtomIds body deps inputRefs, ladderAtomIds body)
              PlannedAtomIds -> (cachedDecisionQueryFromLadder body deps inputRefs, plannedAtomIds name paramsByUnique body deps inputRefs)
            toWorkOut =
              [ (aid, e)
              | (u, e) <- IntMap.toList (Ladder.getAtomExprs st)
              , Just aid <- [Map.lookup u idOf]
              , not (Map.member aid answers)
              , all given (Set.toList (refsOf u))
              ]
        outcomes <- src.evaluate [ Where emptyAnno e bindings | e <- ruleBody : map snd toWorkOut ]
        let ruleOutcome = join (listToMaybe outcomes)
            boxes = [ (aid, o) | ((aid, _), Just o) <- zip toWorkOut (drop 1 outcomes) ]
            value = boolOf =<< ruleOutcome
            refuses = refusalOf =<< ruleOutcome
            waitsFor = inputStoppedAt standing =<< ruleOutcome
            worked = Map.mapMaybe boolOf (Map.fromList boxes)
            -- a box that is or reaches a REFUSE has no yes or no to give
            refusing = Set.fromList [ aid | (aid, o) <- boxes, isJust (refusalOf o) ]
            settled = answers <> worked
            plan = QP.queryPlanWith (QP.QueryPlanOptions True) name paramsByUnique cache (Map.toList settled)
            phrases = ladderPhrases body
            choiceOf u = listToMaybe [ c | c <- plan.choices, any (\ l -> l.unique == u) c.lanes ]
            -- What asking about this box means: its inputs not yet given, or
            -- the box itself when they all are.
            questionsFor (a :: QP.QueryAtom) =
              case [ r | r <- Set.toList (refsOf a.unique), not (given r) ] of
                [] | Set.member a.atomId refusing -> []
                   | otherwise -> [maybe (AskBox a.atomId a.label (Map.lookup a.unique phrases)) AskChoice (choiceOf a.unique)]
                missing -> [ inputQuestion mi params r | r <- missing ]
            routeFirst = case plan.route of
              Just QP.QueryRoute {next = QP.NextAtom a} -> questionsFor a
              Just QP.QueryRoute {next = QP.NextChoice cid}
                | c : _ <- [ c | c <- plan.choices, c.choiceId == cid ]
                , l : _ <- c.lanes ->
                    questionsFor (QP.QueryAtom l.unique l.atomId l.label [])
              _ -> []
            planned = nubOrdOn questionKey (routeFirst <> concatMap questionsFor (plan.ranked <> plan.stillNeeded))
            -- where the plan has nothing more to ask, evaluation may still
            -- wait for an input
            questions = if null planned then map (inputQuestion mi params) (maybeToList waitsFor) else planned
            -- The plan reads an OR as settled by one part that is TRUE, while
            -- evaluation goes from left to right and may reach a REFUSE first.
            planSettles = isNothing waitsFor || not (src.mayRefuse decide)
            determined
              | isJust refuses = Nothing
              | otherwise = (guard planSettles *> plan.determined) <|> value
            -- a value worked out means evaluation did not stop
            stops = if isJust determined || isJust refuses then Nothing else plan.stopsAt
            done = isJust determined || isJust stops || isJust refuses
        pure $ Right MkAskReply
          { determined
          , value
          , next = if done then Nothing else listToMaybe questions
          , open = if done then [] else questions
          , settled
          , stops
          , graph = True
          , result = Nothing
          , fails = Nothing
          , refuses
          , estimate = False
          }
  where
    mi = buildModuleInfo src.declares

-- | Yes or no, or 'Nothing' when it is not worked out to one (it reads an
-- input not given).
boolOf :: EL.ReductionOutcome -> Maybe Bool
boolOf = \case
  EL.Reduced (MkNF v) -> Machine.boolView v
  _ -> Nothing

-- | The reason, of an outcome that is a refusal.
refusalOf :: EL.ReductionOutcome -> Maybe Text
refusalOf = \case
  EL.ReducedRefused ref -> Just ref.message
  _ -> Nothing

-- | The input not given that evaluation stopped at, or that its value holds.
inputStoppedAt :: StandIns -> EL.ReductionOutcome -> Maybe Ladder.InputRef
inputStoppedAt (_, holes) o = assumedAt o >>= \ r -> listToMaybe [ ref | (d, ref) <- holes, getUnique d == getUnique r ]

-- | The assumed term that evaluation stopped at, or that its value holds.
assumedAt :: EL.ReductionOutcome -> Maybe Resolved
assumedAt = \case
  EL.Reduced v -> assumedIn v
  EL.ReducedErrored (Machine.UserEvalException (Machine.Stuck r)) -> Just r
  _ -> Nothing

-- | The Interview of a rule that works out a value, not yes or no. Such a rule
-- has no decision graph: its plan reads it as whether it is worked out
-- ('Ladder.valueLadderByName'). It is worked out with the values given, each
-- input not given, and each field of a record not given, standing for itself
-- ('standIns'): a value, or why it cannot be worked out, is the answer. While
-- it stops at an input not given, every condition whose inputs are all given
-- is worked out, and the plan says which inputs still matter and which to ask
-- next, as for a rule that answers yes or no; of a condition's inputs, the
-- one evaluation stopped at first. A rule too large to plan is asked in the
-- order it reads its inputs: the one evaluation stops at, then the others it
-- reads, whatever the case ('estimate').
askValue :: AskSource -> Text -> Decide Resolved -> Aeson.Object -> IO (Either Text AskReply)
askValue src fnName decide@(MkDecide _ _ _ ruleBody) values =
  case standIns mi src.uri params values of
    Left err -> pure (Left err)
    Right standing -> do
      let bindings = withStandIns src.uri standing (const Nothing)
          planned = either (const Nothing) Just
            (Ladder.valueLadderByName src.imports src.missingCases src.uri src.module' src.substitution fnName)
          toWorkOut = case planned of
            Nothing -> []
            Just (_, st) ->
              [ (u, e)
              | (u, e) <- IntMap.toList (Ladder.getAtomExprs st)
              , all given (Set.toList (IntMap.findWithDefault Set.empty u (Ladder.getAtomAskRefs st)))
              ]
      outcomes <- src.evaluate (Where emptyAnno ruleBody bindings : [ Where emptyAnno e bindings | (_, e) <- toWorkOut ])
      let worked = [ (u, b) | ((u, _), Just b) <- zip toWorkOut (map (>>= boolOf) (drop 1 outcomes)) ]
          -- The plan's questions. When it has none, or says nothing left
          -- matters, evaluation still stopped at an input: it reads the left
          -- of an AND whose right is FALSE first, say. The value is then the
          -- one it has whatever that input holds ('whatever'), or else only
          -- the input itself gives it for certain.
          stoppedAt o = case inputStoppedAt standing o of
            Nothing -> pure noAnswer
            Just hole
              | Just (info, st) <- planned
              , Just (q : qs) <- plannedQuestions info st worked hole ->
                  pure noAnswer { next = Just q, open = q : qs }
              | otherwise -> fromMaybe (inOrder hole) . fst <$> whatever (16 :: Int) Map.empty hole
          -- The value, when it is the same for each value an input of a type
          -- with a few can hold ('fewValues'), and so for the next such input
          -- evaluation then stops at, up to so many evaluations: these being
          -- all the values the inputs can hold, it is the rule's value.
          -- 'Nothing' when one differs, or cannot be worked out.
          whatever budget fill hole = case valuesAt hole of
            Just vs | length vs <= budget -> do
              let fills = [ Map.insert hole v fill | v <- vs ]
              outs <- src.evaluate [ Where emptyAnno ruleBody (withStandIns src.uri standing (`Map.lookup` f)) | f <- fills ]
              each (budget - length vs) Nothing (zip fills outs)
            _ -> pure (Nothing, budget)
            where
              each b acc = \case
                [] -> pure (acc, b)
                (fill', out) : rest -> do
                  (r, b') <- case out of
                    Just o
                      | Just a <- answered o -> pure (Just a, b)
                      | Just next <- inputStoppedAt standing o, Map.notMember next fill' -> whatever b fill' next
                    _ -> pure (Nothing, b)
                  let answer a = (a.result, a.fails, a.refuses)
                  case (r, acc) of
                    (Just x, Just y) | answer x == answer y -> each b' acc rest
                    (Just x, Nothing) -> each b' (Just x) rest
                    _ -> pure (Nothing, b')
          -- a rule too large to plan, or an input the plan does not ask: the
          -- input evaluation stopped at, and the others the rule reads
          inOrder hole =
            let q = inputQuestion mi params hole
            in noAnswer { next = Just q, open = nubOrdOn questionKey (q : others), estimate = True }
          -- what an outcome answers, when it is not stuck
          answered o
            | isJust (assumedAt o) = Nothing
            | otherwise = Just case o of
                EL.Reduced v -> noAnswer { result = Just (answerJSON mi v) }
                EL.ReducedErrored exc -> noAnswer { fails = Just (Text.unwords (map Text.strip (EL.prettyEvalException exc))) }
                EL.ReducedRefused ref -> noAnswer { refuses = Just ref.message }
      case join (listToMaybe outcomes) of
        Just o -> Right <$> maybe (stoppedAt o) pure (answered o)
        Nothing -> pure (Left "the rule could not be worked out in time")
  where
    mi = buildModuleInfo src.declares
    params = paramsOf decide
    given = givenRef mi params values
    callees = Ladder.calleesOf src.uri src.substitution src.module' <> src.imports
    -- each value the input at this path can hold, when it has a few
    valuesAt ref = do
      (_, _, pty) <- IntMap.lookup ref.rootUnique params
      ty <- typeAt mi pty ref.path
      vs <- fewValues (inputType mi ty)
      traverse (either (const Nothing) Just . valueExpr mi (snd (notGivenAt src.uri 0)) ty) vs
    -- The plan, given the conditions worked out (by unique): the questions
    -- that still matter, the one its route asks first. An atom is asked by
    -- its inputs not given, each field of a record one at a time; one whose
    -- inputs are all given but which is not worked out reads an ASSUME, and
    -- so does the rule, which evaluation has said already.
    plannedQuestions info st worked hole =
      let askRefs = Ladder.getAtomAskRefs st
          cache = cachedDecisionQueryForValue info.funDecl.body (Ladder.getAtomDeps st) (Ladder.getAtomInputRefs st)
            (Ladder.getValueOutcomes st) (Ladder.getGivenAtoms st) askRefs
          paramsByUnique = Map.fromList [ (u, l) | V.MkName u l <- info.funDecl.params ]
          plan = QP.queryPlanWith (QP.QueryPlanOptions True) info.funDecl.fnName.label paramsByUnique cache
            [ (Text.pack (show u), b) | (u, b) <- worked ]
          holeFirst qs = let (h, rest) = partition (\ q -> questionKey q == questionKey (inputQuestion mi params hole)) qs in h <> rest
          questionsFor (u :: Int) = holeFirst
            [ inputQuestion mi params leaf
            | r <- Set.toList (IntMap.findWithDefault Set.empty u askRefs)
            , leaf <- leavesOf r
            , not (given leaf)
            ]
          routeFirst = case plan.route of
            Just QP.QueryRoute {next = QP.NextAtom a} -> questionsFor a.unique
            Just QP.QueryRoute {next = QP.NextChoice cid} ->
              concat [ questionsFor l.unique | c <- plan.choices, c.choiceId == cid, l <- take 1 c.lanes ]
            _ -> []
          questions = nubOrdOn questionKey (routeFirst <> concatMap (questionsFor . (.unique)) (plan.ranked <> plan.stillNeeded))
      in if null questions then Nothing else Just questions
    -- an input, or a field of one, as it is asked: each field of a record in
    -- it one at a time
    leavesOf r = case IntMap.lookup r.rootUnique params of
      Just (_, _, ty) | Just fty <- typeAt mi ty r.path -> [ Ladder.MkInputRef r.rootUnique (r.path <> p) | p <- leafPaths mi fty ]
      _ -> [r]
    others =
      [ q
      | r <- Ladder.inputReads (Ladder.readComputedFields callees ruleBody)
      , leaf <- leavesOf r
      , IntMap.member leaf.rootUnique params
      , not (given leaf)
      , let q = inputQuestion mi params leaf
      ]
    noAnswer = MkAskReply
      { determined = Nothing
      , value = Nothing
      , next = Nothing
      , open = []
      , settled = Map.empty
      , stops = Nothing
      , graph = False
      , result = Nothing
      , fails = Nothing
      , refuses = Nothing
      , estimate = False
      }

-- | The first assumed term in a value: an input not given that the value
-- holds, where evaluation did not need it to go on.
assumedIn :: NF -> Maybe Resolved
assumedIn = \case
  Omitted -> Nothing
  MkNF (ValAssumed r) -> Just r
  MkNF v -> asum (map assumedIn (toList v))

-- | The rule's value in JSON, written as an input of its type is given
-- ('valueExpr'): a record as an object of its fields, a case that has fields
-- as @{"Case": {its fields}}@, a case that has none as its name, a MAYBE as
-- @null@ or what it holds, a list as an array, a DATE as @"2026-12-16"@.
answerJSON :: ModuleInfo -> NF -> Aeson.Value
answerJSON mi = go
  where
    records = Map.fromList [ (getUnique ctor, map fst fields) | (ctor, fields) <- Map.elems mi.miRecords ]
    tagged = Map.fromList [ (getUnique c, map fst fields) | (_, ctors) <- Map.elems mi.miTagged, (_, c, fields) <- ctors ]
    go = \case
      Omitted -> Aeson.Null
      MkNF (ValCons x xs) -> Aeson.toJSON (go x : rest xs)
      MkNF (ValConstructor c [x]) | getUnique c == TC.justUnique -> go x
      MkNF (ValConstructor c xs@(_ : _))
        | Just names <- Map.lookup (getUnique c) records, length names == length xs -> fieldsOf names xs
        | Just names <- Map.lookup (getUnique c) tagged, length names == length xs ->
            Aeson.object [Key.fromText (resolvedNameText c) .= fieldsOf names xs]
        | otherwise -> Aeson.object [Key.fromText (resolvedNameText c) .= map go xs]
      MkNF v -> Aeson.toJSON v
    fieldsOf names xs = Aeson.object [ Key.fromText n .= go x | (n, x) <- zip names xs ]
    -- the rest of a list; an improper tail is written as an element
    rest = \case
      MkNF ValNil -> []
      MkNF (ValCons x xs) -> go x : rest xs
      other -> [go other]

-- | Each expression worked out in the module, on the environment of the
-- modules it imports ('evaluate'), to its normal form: 'Nothing' when the
-- module's evaluation does not give it.
evaluateExprs :: EL.EvalConfig -> EL.EntityInfo -> Environment -> Module Resolved -> [Expr Resolved] -> IO [Maybe EL.ReductionOutcome]
evaluateExprs cfg entities env m exprs =
  map (>>= outcomeOf) <$> EL.execEvalExprsInContextOfModule cfg entities exprs (env, m)
  where
    outcomeOf = \case
      EL.MkEvalDirectiveResult _ (EL.Reduction o) _ -> Just o
      _ -> Nothing

-- | Is this input, or this field of one, given? One that is not an input of
-- the rule has nothing to give.
givenRef :: ModuleInfo -> IntMap (Text, Resolved, Type' Resolved) -> Aeson.Object -> Ladder.InputRef -> Bool
givenRef mi params values r = case IntMap.lookup r.rootUnique params of
  Nothing -> True
  Just (key, _, ty) -> maybe False (\ v -> givenAt mi ty v r.path) (KeyMap.lookup (Key.fromText key) values)

-- | The type at a path of fields of a value of this type: through a MAYBE,
-- the field of what it holds ('fieldType').
typeAt :: ModuleInfo -> Type' Resolved -> [Text] -> Maybe (Type' Resolved)
typeAt mi ty0 = \case
  [] -> Just ty0
  f : rest
    | Just inner <- stripMaybe ty -> typeAt mi inner (f : rest)
    | Just (_, fields) <- lookupRecord mi ty, Just fty <- lookup f fields -> typeAt mi fty rest
    | otherwise -> Nothing
  where
    ty = expandSyn mi ty0

-- | The parts of a value of this type that are asked one at a time, by their
-- paths: each field of a record, and of a record in it; anything else, a
-- MAYBE among them, whole.
leafPaths :: ModuleInfo -> Type' Resolved -> [[Text]]
leafPaths mi = go (8 :: Int)
  where
    go depth ty0
      | depth > 0, Just (_, fields) <- lookupRecord mi (expandSyn mi ty0) =
          [ f : p | (f, fty) <- fields, p <- go (depth - 1) fty ]
      | otherwise = [[]]

-- | Is a value of this type given at this path? A value is given whole, or
-- a record's fields one at a time: a record is given when each of its fields
-- is. Past a MAYBE given as none (@null@, its NOTHING), every field is given.
givenAt :: ModuleInfo -> Type' Resolved -> Aeson.Value -> [Text] -> Bool
givenAt mi = go (8 :: Int)
  where
    go depth ty0 v path
      | depth <= 0 = True
      | Aeson.Null <- v = True
      | Just inner <- stripMaybe ty = go depth inner v path
      | otherwise = case (path, v) of
          (f : rest, Aeson.Object o)
            | Just (_, fields) <- lookupRecord mi ty, Just fty <- lookup f fields ->
                maybe False (\ x -> go (depth - 1) fty x rest) (KeyMap.lookup (Key.fromText f) o)
          ([], Aeson.Object o)
            | Just (_, fields) <- lookupRecord mi ty ->
                and [ maybe False (\ x -> go (depth - 1) fty x []) (KeyMap.lookup (Key.fromText f) o) | (f, fty) <- fields ]
          _ -> True
      where
        ty = expandSyn mi ty0

-- | The question for an input not yet given.
inputQuestion :: ModuleInfo -> IntMap (Text, Resolved, Type' Resolved) -> Ladder.InputRef -> AskQuestion
inputQuestion mi params r = case IntMap.lookup r.rootUnique params of
  Nothing -> AskInput r.path (Text.intercalate "'s " r.path) (AskOther "")
  Just (key, n, ty) ->
    AskInput (key : r.path) (Text.concat (quoted (nameText n) : [ "'s " <> quoted f | f <- r.path ])) (fieldType mi ty r.path)
  where
    nameText = rawNameToText . rawName . getActual
    quoted t = if Text.any (== ' ') t then "`" <> t <> "`" else t

-- | The type at a path of fields of a value of this type: through a MAYBE,
-- the field of what it holds.
fieldType :: ModuleInfo -> Type' Resolved -> [Text] -> AskType
fieldType mi ty0 = \case
  [] -> inputType mi ty0
  f : rest
    | Just inner <- stripMaybe ty -> fieldType mi inner (f : rest)
    | Just (_, fields) <- lookupRecord mi ty, Just fty <- lookup f fields -> fieldType mi fty rest
    | otherwise -> AskOther (prettyLayout ty)
  where
    ty = expandSyn mi ty0

-- | How an input of this type is asked.
inputType :: ModuleInfo -> Type' Resolved -> AskType
inputType mi = go (4 :: Int)
  where
    go depth ty0
      | Just inner <- stripMaybe ty = AskMaybe (go depth inner)
      | Just inner <- stripList ty = AskList (go depth inner)
      | is TC.booleanUnique = AskBoolean
      | is TC.numberUnique = AskNumber
      | is TC.stringUnique = AskText
      | is TC.dateUnique = AskDate
      | is TC.timeUnique = AskTime
      | is TC.datetimeUnique = AskDatetime
      | Just cases <- lookupEnum mi ty, isNothing (lookupTagged mi ty) = AskEnum (map fst cases)
      | depth > 0, Just (_, ctors) <- lookupTagged mi ty =
          AskVariant [ (c, [ (f, go (depth - 1) fty) | (f, fty) <- fields ]) | (c, _, fields) <- ctors ]
      | depth > 0, Just (_, fields) <- lookupRecord mi ty =
          AskRecord (prettyLayout ty) [ (f, go (depth - 1) fty) | (f, fty) <- fields ]
      | otherwise = AskOther (prettyLayout ty)
      where
        ty = expandSyn mi ty0
        is u = case ty of
          TyApp _ n [] -> getUnique n == u
          _ -> False

-- | The rule's inputs by unique: name, the name's 'Resolved', type.
paramsOf :: Decide Resolved -> IntMap (Text, Resolved, Type' Resolved)
paramsOf (MkDecide _ (MkTypeSig _ (MkGivenSig _ names) _) _ _) = IntMap.fromList
  [ ((getUnique n).unique, (rawNameToText (rawName (getActual n)), n, ty))
  | MkOptionallyTypedName _ n (Just ty) <- names
  ]

-- | The inputs' bindings, and each assumption with the input or field it stands
-- for ('withStandIns').
type StandIns = ([LocalDecl Resolved], [(Resolved, Ladder.InputRef)])

-- | What a rule is worked out with: each input given bound to its value, and each input not given, and each field of
-- a record not given, to an assumption of its own, which evaluation stops at
-- when it needs it. A record not given, or given in part, is built of its
-- fields, so that what is asked is a field the rule reads, never the record
-- whole.
standIns :: ModuleInfo -> NormalizedUri -> IntMap (Text, Resolved, Type' Resolved) -> Aeson.Object -> Either Text StandIns
standIns mi uri params values = runStateT (traverse bind (IntMap.toList params)) []
  where
    -- in a list, or a case's fields, where no question reaches
    notGivenRef = snd (notGivenAt uri 0)
    bind (root, (key, n, ty)) = localDecide n <$>
      within key (standIn (8 :: Int) root [] ty (KeyMap.lookup (Key.fromText key) values))
    within f = mapStateT (first (\ err -> f <> ": " <> err))
    standIn depth root path ty0 given
      | depth > 0, Just inner <- stripMaybe ty, Just v@(Aeson.Object _) <- given =
          (\ e -> App emptyAnno TC.justRef [e]) <$> standIn depth root path inner (Just v)
      | depth > 0, Just (ctor, fields) <- lookupRecord mi ty, maybe True isObject given =
          App emptyAnno ctor <$> for fields \ (f, fty) ->
            within f (standIn (depth - 1) root (path <> [f]) fty (fieldOf f =<< given))
      | Just v <- given = lift (valueExpr mi notGivenRef ty v)
      | otherwise = do
          holes <- get
          let (d, ref) = notGivenAt uri (1 + length holes)
          put ((d, Ladder.MkInputRef root path) : holes)
          pure ref
      where
        ty = expandSyn mi ty0
    isObject = \case
      Aeson.Object _ -> True
      _ -> False
    fieldOf f = \case
      Aeson.Object o -> KeyMap.lookup (Key.fromText f) o
      _ -> Nothing

-- | The bindings a rule is worked out with: the inputs', and each stand-in
-- bound to what this gives for its input, or else to an assumption.
withStandIns :: NormalizedUri -> StandIns -> (Ladder.InputRef -> Maybe (Expr Resolved)) -> [LocalDecl Resolved]
withStandIns uri (bound, holes) fill =
  localAssume (fst (notGivenAt uri 0)) : [ maybe (localAssume d) (localDecide d) (fill ref) | (d, ref) <- holes ] <> bound

-- | Every value of a type that has only a few: a BOOLEAN, an enumeration, a
-- type each of whose cases has no fields, a MAYBE of one ('askValue').
fewValues :: AskType -> Maybe [Aeson.Value]
fewValues = \case
  AskBoolean -> Just [Aeson.Bool False, Aeson.Bool True]
  AskEnum cs | length cs <= 8 -> Just (map Aeson.String cs)
  AskVariant cs | length cs <= 8, all (null . snd) cs -> Just (map (Aeson.String . fst) cs)
  AskMaybe t -> (Aeson.Null :) <$> fewValues t
  _ -> Nothing

-- | An assumption that stands for a value not given, by its number: its
-- 'Resolved', and a reference to it.
notGivenAt :: NormalizedUri -> Int -> (Resolved, Expr Resolved)
notGivenAt uri i = (Def u name, App emptyAnno (Ref name u name) [])
  where
    name = L4.Syntax.MkName emptyAnno (PreDef "an input not given yet")
    u = MkUnique 'a' (2000000000 + i) uri

localDecide :: Resolved -> Expr Resolved -> LocalDecl Resolved
localDecide n e = LocalDecide emptyAnno $
  MkDecide emptyAnno (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing) (MkAppForm emptyAnno n [] Nothing) e

localAssume :: Resolved -> LocalDecl Resolved
localAssume n = LocalAssume emptyAnno $
  MkAssume emptyAnno (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing) (MkAppForm emptyAnno n [] Nothing) Nothing

-- | A value given in JSON, as an L4 value of its input's type: @null@ is a
-- MAYBE's NOTHING, a string a case of an enumeration, a DATE, a TIME or a
-- DATETIME where the type is one, an object a record (a field it leaves out
-- is @notGiven@) or @{"Case": {its fields}}@, @{"LEFT": [v]}@ / @{"RIGHT":
-- [v]}@ an EITHER.
valueExpr :: ModuleInfo -> Expr Resolved -> Type' Resolved -> Aeson.Value -> Either Text (Expr Resolved)
valueExpr mi notGiven ty0 v
  | Just inner <- stripMaybe ty = case v of
      Aeson.Null -> Right (App emptyAnno TC.nothingRef [])
      _ -> (\ e -> App emptyAnno TC.justRef [e]) <$> valueExpr mi notGiven inner v
  | Just (l, r) <- stripEither ty = case v of
      Aeson.Object o
        | [(k, Aeson.Array (toList -> [x]))] <- KeyMap.toList o, k == "LEFT" -> (\ e -> App emptyAnno TC.leftRef [e]) <$> valueExpr mi notGiven l x
        | [(k, Aeson.Array (toList -> [x]))] <- KeyMap.toList o, k == "RIGHT" -> (\ e -> App emptyAnno TC.rightRef [e]) <$> valueExpr mi notGiven r x
      _ -> Left "an EITHER is written {\"LEFT\": [value]} or {\"RIGHT\": [value]}"
  | Just inner <- stripList ty = case v of
      Aeson.Array xs -> List emptyAnno <$> traverse (valueExpr mi notGiven inner) (toList xs)
      _ -> Left "expected a list"
  | otherwise = case v of
      Aeson.Bool b | is TC.booleanUnique -> Right (App emptyAnno (if b then TC.trueRef else TC.falseRef) [])
      Aeson.Number n | is TC.numberUnique ->
        maybe (Left (numberExpected <> ", but got: " <> jsonForMessage v)) (Right . number) (fromScientific n)
      Aeson.String s
        | is TC.stringUnique -> Right (Lit emptyAnno (StringLit emptyAnno s))
        | is TC.dateUnique, Just day <- jsonDateText s -> Right (date day)
        | is TC.timeUnique, Just tod <- jsonTimeText s -> Right (time tod)
        | is TC.datetimeUnique, isJust (parseDatetimeText s) -> Right (givenDatetime s)
        | Just cases <- lookupEnum mi ty, Just c <- lookup s cases -> Right (App emptyAnno c [])
        | Just (_, ctors) <- lookupTagged mi ty, Just c <- listToMaybe [ c | (name, c, []) <- ctors, name == s ] -> Right (App emptyAnno c [])
      Aeson.Object o
        | Just (ctor, fields) <- lookupRecord mi ty ->
            App emptyAnno ctor <$> for fields \ (f, fty) -> case KeyMap.lookup (Key.fromText f) o of
              Nothing -> Right notGiven
              Just x -> first (\ err -> f <> ": " <> err) (valueExpr mi notGiven fty x)
        | Just (_, ctors) <- lookupTagged mi ty
        , [(k, Aeson.Object inner)] <- KeyMap.toList o
        , Just (c, fields) <- listToMaybe [ (c, fs) | (name, c, fs) <- ctors, Key.fromText name == k ] ->
            App emptyAnno c <$> for fields \ (f, fty) -> case KeyMap.lookup (Key.fromText f) inner of
              Nothing -> Right notGiven
              Just x -> valueExpr mi notGiven fty x
      _ -> Left ("cannot read " <> textOf v <> " as " <> prettyLayout ty)
  where
    ty = expandSyn mi ty0
    is u = case ty of
      TyApp _ n [] -> getUnique n == u
      _ -> False
    number q = Lit emptyAnno (NumericLit emptyAnno q)
    date day = let (y, m, d) = Time.toGregorian day in
      App emptyAnno TC.dateFromDMYRef [number (fromIntegral d), number (fromIntegral m), number (fromInteger y)]
    time tod = App emptyAnno TC.timeFromHMSRef
      [number (fromIntegral (Time.todHour tod)), number (fromIntegral (Time.todMin tod)), number (toRational (Time.todSec tod))]
    textOf = \case
      Aeson.String s -> "\"" <> s <> "\""
      Aeson.Number n -> Text.pack (show n)
      Aeson.Bool b -> if b then "true" else "false"
      Aeson.Null -> "null"
      Aeson.Array _ -> "a list"
      Aeson.Object _ -> "an object"
