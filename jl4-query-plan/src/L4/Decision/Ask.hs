{-# LANGUAGE ViewPatterns #-}
-- | The Wizard: a rule's inputs, asked one at a time, in the order the query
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
module L4.Decision.Ask
  ( AskSource (..)
  , AtomIds (..)
  , AskType (..)
  , AskQuestion (..)
  , AskReply (..)
  , askRule
  , evaluateBooleans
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
import L4.Evaluate.ValueLazy (Environment, NF (..))
import L4.EvaluateLazy.Machine (jsonDateText, jsonDatetimeText, jsonTimeText)
import L4.Export.ModuleInfo
import L4.Print (prettyLayout)
import L4.Syntax
import qualified L4.TypeCheck as TC
import qualified L4.Viz.Ladder as Ladder
import L4.Viz.Lanes (MissingCases)
import L4.Viz.VizExpr (FunDecl (..), RenderAsLadderInfo (..))
import qualified L4.Viz.VizExpr as V
import L4.Decision.LadderQuery (cachedDecisionQueryFromLadder, cachedDecisionQueryWithLadderAtomIds, ladderAtomIds, plannedAtomIds)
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
  , evaluate :: [Expr Resolved] -> IO [Maybe Bool]
    -- ^ each expression worked out in the module: 'Nothing' when it cannot be
    -- (it reads an input not given)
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
  | AskBox Text Text
    -- ^ a box asked as it is drawn, by its atomId and label: yes or no
  | AskChoice QP.QueryChoice
    -- ^ a CONSIDER asked by its cases (its lanes' atomIds)
  deriving stock (Show)

instance Aeson.ToJSON AskQuestion where
  toJSON = \case
    AskInput path label ty -> Aeson.object ["kind" .= ("input" :: Text), "path" .= path, "label" .= label, "type" .= ty]
    AskBox atomId label -> Aeson.object ["kind" .= ("box" :: Text), "atomId" .= atomId, "label" .= label]
    AskChoice c -> Aeson.object ["kind" .= ("choice" :: Text), "choice" .= c]

questionKey :: AskQuestion -> Text
questionKey = \case
  AskInput path _ _ -> "input:" <> Text.intercalate "\US" path
  AskBox atomId _ -> "box:" <> atomId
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
    ]

-- | The rule's next question, given the values of some of its inputs (an
-- object by input name, fields by name, a record's fields given one at a
-- time) and the answers to the boxes asked as they are drawn (by atomId).
askRule :: AskSource -> Text -> Aeson.Object -> Map Text Bool -> IO (Either Text AskReply)
askRule src fnName values answers =
  case (Ladder.findDecideByName src.module' fnName, Ladder.editorLadderByName src.imports src.missingCases src.uri "" 1 src.module' src.substitution False fnName) of
    (Nothing, _) -> pure (Left ("no rule " <> fnName))
    (_, Left err) -> pure (Left (Ladder.prettyPrintVizError err))
    (Just decide@(MkDecide _ _ _ ruleBody), Right (info, st)) -> case bindingsFor mi src.uri decide values of
      Left err -> pure (Left err)
      Right (params, bindings) -> do
        let body = info.funDecl.body
            refsOf u = IntMap.findWithDefault Set.empty u (Ladder.getAtomAskRefs st)
            given r = case IntMap.lookup r.rootUnique params of
              Nothing -> True    -- not an input: nothing to give
              Just (key, _, ty) -> maybe False (\ v -> givenAt mi ty v r.path) (KeyMap.lookup (Key.fromText key) values)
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
        results <- src.evaluate [ Where emptyAnno e bindings | e <- ruleBody : map snd toWorkOut ]
        let (value, boxResults) = case results of
              r : rs -> (r, rs)
              [] -> (Nothing, [])
            worked = Map.fromList [ (aid, b) | ((aid, _), Just b) <- zip toWorkOut boxResults ]
            settled = answers <> worked
            plan = QP.queryPlanWith (QP.QueryPlanOptions True) name paramsByUnique cache (Map.toList settled)
            choiceOf u = listToMaybe [ c | c <- plan.choices, any (\ l -> l.unique == u) c.lanes ]
            -- What asking about this box means: its inputs not yet given, or
            -- the box itself when they all are.
            questionsFor (a :: QP.QueryAtom) =
              case [ r | r <- Set.toList (refsOf a.unique), not (given r) ] of
                [] -> [maybe (AskBox a.atomId a.label) AskChoice (choiceOf a.unique)]
                missing -> [ inputQuestion mi params r | r <- missing ]
            routeFirst = case plan.route of
              Just QP.QueryRoute {next = QP.NextAtom a} -> questionsFor a
              Just QP.QueryRoute {next = QP.NextChoice cid}
                | c : _ <- [ c | c <- plan.choices, c.choiceId == cid ]
                , l : _ <- c.lanes ->
                    questionsFor (QP.QueryAtom l.unique l.atomId l.label [])
              _ -> []
            questions = nubOrdOn questionKey (routeFirst <> concatMap questionsFor (plan.ranked <> plan.stillNeeded))
            determined = plan.determined <|> value
            -- a value worked out means evaluation did not stop
            stops = if isJust determined then Nothing else plan.stopsAt
            done = isJust determined || isJust stops
        pure $ Right MkAskReply
          { determined
          , value
          , next = if done then Nothing else listToMaybe questions
          , open = if done then [] else questions
          , settled
          , stops
          }
  where
    mi = buildModuleInfo src.declares

-- | Each expression worked out in the module, on the environment of the
-- modules it imports ('evaluate'): yes or no, or 'Nothing' when it is not
-- worked out to one (it reads an input not given).
evaluateBooleans :: EL.EvalConfig -> EL.EntityInfo -> Environment -> Module Resolved -> [Expr Resolved] -> IO [Maybe Bool]
evaluateBooleans cfg entities env m exprs =
  map (>>= boolOf) <$> EL.execEvalExprsInContextOfModule cfg entities exprs (env, m)
  where
    boolOf = \case
      EL.MkEvalDirectiveResult _ (EL.Reduction (EL.Reduced (MkNF v))) _ -> Machine.boolView v
      _ -> Nothing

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

-- | The rule's inputs by unique (name, the name's 'Resolved', type), and
-- what the boxes are worked out with: each input given bound to its value,
-- each not given to an assumption, so that a box that reads it is not worked
-- out. A record given in part has an assumption in place of each field not
-- given.
bindingsFor :: ModuleInfo -> NormalizedUri -> Decide Resolved -> Aeson.Object -> Either Text (IntMap (Text, Resolved, Type' Resolved), [LocalDecl Resolved])
bindingsFor mi uri (MkDecide _ (MkTypeSig _ (MkGivenSig _ names) _) _ _) values = do
  let params = [ (n, ty) | MkOptionallyTypedName _ n (Just ty) <- names ]
      key n = rawNameToText (rawName (getActual n))
  bound <- for params \ (n, ty) -> case KeyMap.lookup (Key.fromText (key n)) values of
    Nothing -> Right (assume n)
    Just v -> first (\ err -> key n <> ": " <> err) (localDecide n <$> valueExpr mi notGivenRef ty v)
  pure
    ( IntMap.fromList [ ((getUnique n).unique, (key n, n, ty)) | (n, ty) <- params ]
    , assume notGiven : bound
    )
  where
    notGivenName = L4.Syntax.MkName emptyAnno (PreDef "an input not given yet")
    notGivenUnique = MkUnique 'a' 2000000000 uri
    notGiven = Def notGivenUnique notGivenName
    notGivenRef = App emptyAnno (Ref notGivenName notGivenUnique notGivenName) []
    localDecide n e = LocalDecide emptyAnno $
      MkDecide emptyAnno (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing) (MkAppForm emptyAnno n [] Nothing) e
    assume n = LocalAssume emptyAnno $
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
      Aeson.Number n | is TC.numberUnique -> Right (number (toRational n))
      Aeson.String s
        | is TC.stringUnique -> Right (Lit emptyAnno (StringLit emptyAnno s))
        | is TC.dateUnique, Just day <- jsonDateText s -> Right (date day)
        | is TC.timeUnique, Just tod <- jsonTimeText s -> Right (time tod)
        | is TC.datetimeUnique, Just (utc, named) <- jsonDatetimeText s ->
            let (zone, written) = fromMaybe ("UTC", Time.utcToLocalTime Time.utc utc) named
            in Right (App emptyAnno TC.datetimeFromDTZRef [date (Time.localDay written), time (Time.localTimeOfDay written), Lit emptyAnno (StringLit emptyAnno zone)])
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
