{-# LANGUAGE DataKinds, MultiWayIf, PatternSynonyms #-}
-- | The duty tree of a contract rule, for the editor's view of that name: who
-- must, may or must not do what, and what follows (HENCE) or happens instead
-- (LEST), as the rule is written; and, for a @#TRACE@ of it, what is owed from
-- when.
--
-- Nothing here decides what a contract does. The tree is the rule read as it is
-- written. Every state is the evaluator run on the @#TRACE@ up to one of its
-- events, or a moment past a deadline that no event met, and says what came
-- back: what is owed, and what the run logged on the way ("L4.Lts.WhatIf").
--
-- Every text is the file's own, as L4 prints it; the words of the view are
-- L4's keywords.
module LSP.L4.DutyTree
  ( -- * The request
    DutyTreeMethodName
  , DutyTreeParams (..)
  , dutyTree
    -- * What it answers
  , DutyTree (..)
  , Clock (..)
  , Node (..)
  , Lane (..)
  , DutyNode (..)
  , TraceRef (..)
  , Run (..)
  , Stage (..)
  , Cause (..)
  , Happened (..)
  , Input (..)
  , Move (..)
  , Owing (..)
  , Owed (..)
  , Standing (..)
  ) where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Base.Text as Text
import Control.Applicative ((<|>))
import Data.Aeson ((.:), (.:?), (.=))
import qualified Data.Aeson as Aeson
import Data.Either (rights)
import Data.Functor ((<&>))
import Data.IntMap.Lazy (IntMap)
import qualified Data.IntMap.Lazy as IntMap
import Language.LSP.Protocol.Types (TextDocumentIdentifier, VersionedTextDocumentIdentifier)
import qualified Optics

import L4.Annotation (emptyAnno, rangeOf)
import L4.Evaluate.ValueLazy
import L4.EvaluateLazy (EvalConfig, EvalDirectiveResult (..), EvalDirectiveValue (..), ReductionOutcome (..), evalExprInEnvironment, prettyEvalException, prettyRefusal)
import L4.EvaluateLazy.DeonticStep (DeonticStep (..), NormKey (..), StepOutcome (..))
import qualified L4.EvaluateLazy.DeonticStep as Step
import L4.EvaluateLazy.Machine (pattern ValFulfilled)
import L4.Lts.Marking (Blame (..), RawObligation (..), blameOf, liveObligations)
import L4.Lts.WhatIf
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Print (LayoutPrinter, prettyLayout)
import L4.Syntax
import qualified L4.TypeCheck.Environment as TC
import L4.TypeCheck.Types (CheckEntity (..))
import L4.Viz.Ladder (decideHead)

import LSP.L4.Actions (vizConfigOf)
import LSP.L4.Analysis.Load (Loaded (..))
import LSP.L4.Rules (TypeCheckResult (..), transitiveDependencies)
import qualified LSP.L4.Viz.Ladder as Ladder
import qualified LSP.L4.Viz.VizExpr as V

----------------------------------------------------------------------------
-- The request
----------------------------------------------------------------------------

type DutyTreeMethodName = "l4/dutyTree"

-- | A rule by its name, or a @#TRACE@ by its place among the file's. A name
-- that several rules have means the one nearest to @line@. A rule by itself is
-- its tree alone, whatever @#TRACE@s the file has of it; with both, it is the
-- rule's tree, and that @#TRACE@ if it is still one of the rule.
data DutyTreeParams = DutyTreeParams
  { textDocument :: TextDocumentIdentifier
  , rule         :: Maybe Text
  , line         :: Maybe Int
  , trace        :: Maybe Int
  }

instance Aeson.FromJSON DutyTreeParams where
  parseJSON = Aeson.withObject "DutyTreeParams" \ o ->
    DutyTreeParams <$> o .: "textDocument" <*> o .:? "rule" <*> o .:? "line" <*> o .:? "trace"

----------------------------------------------------------------------------
-- What it answers
----------------------------------------------------------------------------

data DutyTree = DutyTree
  { rule   :: Maybe Text
    -- ^ the rule's name; 'Nothing' for a @#TRACE@ of a contract that is no
    -- single rule
  , title  :: Text
    -- ^ the rule's head as written, else the contract as written
  , line   :: Maybe Int
  , clock  :: Clock
  , root   :: Node
  , traces :: [TraceRef]
    -- ^ the @#TRACE@s of this contract
  , run    :: Maybe Run
    -- ^ the one asked for; 'Nothing' for a rule by itself
  }
  deriving stock (Generic)
  deriving anyclass (NFData)

-- | What the clock's numbers are, read from the functions of L4 they are made
-- with: @number@, @date@, @time@ or @datetime@; and the file's TIMEZONE.
data Clock = Clock { kind :: Text, zone :: Maybe Text }
  deriving stock (Generic)
  deriving anyclass (NFData)

data TraceRef = TraceRef { index :: Int, line :: Maybe Int }
  deriving stock (Generic)
  deriving anyclass (NFData)

-- | A part of the contract. Each has a number of its own in the tree.
data Node
  = AllOf Int [Node]
    -- ^ @RAND@
  | AnyOf Int [Node]
    -- ^ @ROR@
  | Cases Int (Maybe Text) [Lane]
    -- ^ IF, BRANCH or CONSIDER, the last with what it considers
  | Duty Int DutyNode
  | Fulfilled Int
  | Breaches Int (Maybe Text) (Maybe Text)
    -- ^ whom it is BY, and BECAUSE of what
  | Called Int Int Text [Text] (Maybe Node)
    -- ^ a call of another rule: which, its name and arguments, and its body,
    -- unless the tree has grown too large to write it out
  | Again Int Int Text [Text]
    -- ^ a call of a rule this is already inside
  | Other Int Text
    -- ^ anything else, as written: a contract that is worked out
  deriving stock (Generic)
  deriving anyclass (NFData)

data Lane = Lane { keyword :: Text, condition :: Maybe Text, body :: Node }
  deriving stock (Generic)
  deriving anyclass (NFData)

data DutyNode = DutyNode
  { site     :: Int
    -- ^ which obligation of the file it is: the same number in every place of
    -- the tree that draws it, and in a 'Move' and an 'Owed' of it
  , line     :: Maybe Int
  , party    :: Text
  , modal    :: Text
  , action   :: Text
  , inputs   :: [Text]
  , provided :: Maybe Text
  , ladder   :: Maybe Aeson.Value
    -- ^ its PROVIDED as a decision graph ('V.FunDecl'), when it can be drawn
    -- as one
  , within   :: Maybe Text
  , hence    :: Maybe Node
  , lest     :: Maybe Node
  }
  deriving stock (Generic)
  deriving anyclass (NFData)

data Run = Run
  { index  :: Int
  , line   :: Maybe Int
  , stages :: [Stage]
    -- ^ in the order they come about, the start first
  , left   :: Int
    -- ^ how many of its events come after the last stage
  , failed :: Maybe Text
    -- ^ why there are any: what the evaluator says of the event after it
  }
  deriving stock (Generic)
  deriving anyclass (NFData)

-- | What holds from a moment on.
data Stage = Stage
  { at       :: Double
  , cause    :: Cause
  , since    :: Int
    -- ^ the stage that 'moves' leads on from
  , moves    :: [Move]
  , standing :: Standing
  , owing    :: Maybe Owing
  }
  deriving stock (Generic)
  deriving anyclass (NFData)

data Cause
  = Start
  | Did Happened
  | Passed
    -- ^ a deadline that nothing met: the stage holds past it, not at it
  deriving stock (Generic)
  deriving anyclass (NFData)

data Happened = Happened
  { party  :: Maybe Text
    -- ^ 'Nothing' for a @WAITUNTIL@, which is all in 'action'
  , action :: Text
  , inputs :: [Input]
  }
  deriving stock (Generic)
  deriving anyclass (NFData)

-- | What an act was done with, and the name the file declares it by, if any.
data Input = Input
  { name  :: Maybe Text
  , value :: Text
  }
  deriving stock (Generic)
  deriving anyclass (NFData)

-- | What an obligation made of an event, in the order the evaluator went
-- through them.
data Move = Move
  { site  :: Int
  , did   :: Text
    -- ^ @passed@ (not its party or its act), @refused@ (its PROVIDED does not
    -- hold), @taken@, or @expired@ (its deadline had passed)
  , to    :: Maybe Text
    -- ^ @hence@, @lest@ or @breach@, for an obligation that is over
  , at    :: Double
  , tests :: IntMap Bool
    -- ^ for an event of its party and act, what each box of its decision graph
    -- came to, by the box's id
  }
  deriving stock (Generic)
  deriving anyclass (NFData)

data Standing = Open | IsFulfilled | IsBreached (Maybe Text) (Maybe Text)
  deriving stock (Generic)
  deriving anyclass (NFData)

data Owing = Owes Owed | EachOf [Owing] | OneOf [Owing]
  deriving stock (Generic)
  deriving anyclass (NFData)

data Owed = Owed
  { site     :: Int
  , party    :: Text
  , modal    :: Text
  , action   :: Text
  , inputs   :: [Text]
  , provided :: Maybe Text
  , within   :: Maybe Text
  , due      :: Maybe Double
  }
  deriving stock (Generic)
  deriving anyclass (NFData)

instance Aeson.ToJSON DutyTree where
  toJSON t = Aeson.object ["rule" .= t.rule, "title" .= t.title, "line" .= t.line, "clock" .= t.clock, "root" .= t.root, "traces" .= t.traces, "run" .= t.run]
instance Aeson.ToJSON Clock where
  toJSON c = Aeson.object ["kind" .= c.kind, "zone" .= c.zone]
instance Aeson.ToJSON TraceRef where
  toJSON r = Aeson.object ["index" .= r.index, "line" .= r.line]
instance Aeson.ToJSON Lane where
  toJSON l = Aeson.object ["keyword" .= l.keyword, "condition" .= l.condition, "body" .= l.body]
instance Aeson.ToJSON Node where
  toJSON = \ case
    AllOf i ns -> node "all" i ["parts" .= ns]
    AnyOf i ns -> node "any" i ["parts" .= ns]
    Cases i of' ls -> node "cases" i ["of" .= of', "lanes" .= ls]
    Fulfilled i -> node "fulfilled" i []
    Breaches i by why -> node "breach" i ["by" .= by, "because" .= why]
    Called i r n as b -> node "call" i ["rule" .= r, "name" .= n, "args" .= as, "body" .= b]
    Again i r n as -> node "again" i ["rule" .= r, "name" .= n, "args" .= as]
    Other i t -> node "other" i ["text" .= t]
    Duty i d -> node "duty" i
      [ "site" .= d.site, "line" .= d.line, "party" .= d.party, "modal" .= d.modal, "action" .= d.action, "inputs" .= d.inputs
      , "provided" .= d.provided, "ladder" .= d.ladder, "within" .= d.within, "hence" .= d.hence, "lest" .= d.lest ]
   where
    node :: Text -> Int -> [(Aeson.Key, Aeson.Value)] -> Aeson.Value
    node k i more = Aeson.object ("kind" .= k : "id" .= i : more)
instance Aeson.ToJSON Run where
  toJSON r = Aeson.object ["index" .= r.index, "line" .= r.line, "stages" .= r.stages, "left" .= r.left, "failed" .= r.failed]
instance Aeson.ToJSON Stage where
  toJSON s = Aeson.object (["at" .= s.at, "since" .= s.since, "moves" .= s.moves, "owing" .= s.owing] <> cause <> standing)
   where
    cause = case s.cause of
      Start -> ["cause" .= ("start" :: Text)]
      Passed -> ["cause" .= ("passed" :: Text)]
      Did e -> ["cause" .= ("event" :: Text), "event" .= e]
    standing = case s.standing of
      Open -> ["standing" .= ("open" :: Text)]
      IsFulfilled -> ["standing" .= ("fulfilled" :: Text)]
      IsBreached by why -> ["standing" .= ("breached" :: Text), "by" .= by, "because" .= why]
instance Aeson.ToJSON Happened where
  toJSON e = Aeson.object ["party" .= e.party, "action" .= e.action, "inputs" .= e.inputs]
instance Aeson.ToJSON Input where
  toJSON i = Aeson.object ["name" .= i.name, "value" .= i.value]
instance Aeson.ToJSON Move where
  toJSON m = Aeson.object (["site" .= m.site, "did" .= m.did, "to" .= m.to, "at" .= m.at] <> [ "tests" .= Map.fromList [ (Text.pack (show i), v) | (i, v) <- IntMap.toList m.tests ] | not (IntMap.null m.tests) ])
instance Aeson.ToJSON Owing where
  toJSON = \ case
    Owes o -> Aeson.toJSON o
    EachOf os -> Aeson.object ["all" .= os]
    OneOf os -> Aeson.object ["any" .= os]
instance Aeson.ToJSON Owed where
  toJSON o = Aeson.object
    [ "site" .= o.site, "party" .= o.party, "modal" .= o.modal, "action" .= o.action, "inputs" .= o.inputs
    , "provided" .= o.provided, "within" .= o.within, "due" .= o.due ]

----------------------------------------------------------------------------
-- What the file says
----------------------------------------------------------------------------

-- | The rules of a file, and of those it imports, that a tree reads: each with
-- the file it is in, whose types its conditions are drawn with.
data Rules = Rules
  { version :: VersionedTextDocumentIdentifier
  , main    :: TypeCheckResult
  , rules   :: Map Unique (TypeCheckResult, Decide Resolved)
  , sites   :: Map SrcRange Site
    -- ^ every obligation written in them, by where its modal and action are,
    -- which is how the evaluator names one
  }

data Site = Site
  { number  :: Int
  , written :: Deonton Resolved
  , drawn   :: Maybe (V.FunDecl, IntMap (Expr Resolved))
    -- ^ its PROVIDED as a decision graph, with what each box stands for
  }

rulesRead :: VersionedTextDocumentIdentifier -> TypeCheckResult -> Rules
rulesRead version main = Rules {version, main, rules, sites}
 where
  rules = Map.fromList
    [ (getUnique n, (tc, d))
    | tc <- main : transitiveDependencies main, d@(MkDecide _ _ (MkAppForm _ n _ _) _) <- foldTopLevelDecides (: []) tc.module' ]
  sites = Map.fromList
    [ (r, Site {number = i, written = o, drawn = draw tc =<< o.action.provided})
    | (i, (r, tc, o)) <- zip [0 ..] (sortOn (\ (r, _, _) -> r) (concatMap obligations (Map.elems rules))) ]
  obligations (tc, MkDecide _ _ _ b) =
    [ (r, tc, o) | Regulative _ o <- Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved))) b, Just r <- [rangeOf o.action] ]
  -- the condition as a rule of its own, which has the decision graph it would
  draw tc e = case Ladder.doVisualize (conditionRule e) (vizConfigOf version tc False) of
    Right (info, st) -> Just (info.funDecl, Ladder.getLeafExprs st)
    Left _ -> Nothing
  conditionRule = MkDecide emptyAnno (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing) (MkAppForm emptyAnno (Def TC.trueUnique TC.trueName) [] Nothing)

siteOf :: Rules -> Maybe SrcRange -> Maybe Site
siteOf program r = r >>= \ at -> Map.lookup at program.sites

-- | As L4 prints it, on one line.
shown :: LayoutPrinter a => a -> Text
shown = Text.unwords . Text.words . prettyLayout

nameOf :: Resolved -> Text
nameOf = shown . getActual

-- | An act, or an event's: its name, and what it holds.
partsOf :: LayoutPrinter a => Resolved -> [a] -> (Text, [Text])
partsOf c as = (nameOf c, map shown as)

modalText :: DeonticModal -> Text
modalText = \ case
  DMust -> "MUST"
  DMay -> "MAY"
  DMustNot -> "MUST NOT"
  DDo -> "DO"

actOf :: RAction Resolved -> (Text, [Text])
actOf a = case a.action of
  PatApp _ c ps -> partsOf c ps
  p -> (shown p, [])

-- | A call as the name and its arguments in the rule's order.
callOf :: Expr Resolved -> Maybe (Resolved, [Expr Resolved])
callOf = \ case
  App _ f as -> Just (f, as)
  AppNamed _ f nes order -> Just (f, [ e | (_, MkNamedExpr _ _ e) <- sortOn fst (zip (fromMaybe [0 ..] order) nes) ])
  _ -> Nothing

----------------------------------------------------------------------------
-- The tree
----------------------------------------------------------------------------

data Building = Building { next :: Int, room :: Int }

-- | How many duties the calls of a tree may write out. A rule called from many
-- places is written out in each, so a file can name far more than it writes.
dutiesDrawn :: Int
dutiesDrawn = 400

-- | A contract as written, with the rules it calls in place.
treeOf :: Rules -> Maybe Unique -> Expr Resolved -> Node
treeOf program start e0 = evalState (go (maybeToList start) Map.empty e0) (Building 0 dutiesDrawn)
 where
  fresh = state \ b -> (b.next, b {next = b.next + 1})

  go :: [Unique] -> Map Unique (Decide Resolved) -> Expr Resolved -> State Building Node
  go inside own = \ case
    Where _ e ds -> go inside (locals ds <> own) e
    LetIn _ ds e -> go inside (locals ds <> own) e
    e@RAnd {} -> AllOf <$> fresh <*> traverse (go inside own) (flat e)
    e@ROr {} -> AnyOf <$> fresh <*> traverse (go inside own) (flat e)
    IfThenElse _ c a b -> Cases <$> fresh <*> pure Nothing <*> ifs inside own c a b
    MultiWayIf _ rows e -> do
      i <- fresh
      ls <- for rows \ (MkGuardedExpr _ c b) -> Lane "IF" (Just (shown c)) <$> go inside own b
      l <- Lane "OTHERWISE" Nothing <$> go inside own e
      pure (Cases i Nothing (ls <> [l]))
    Consider _ s branches -> do
      i <- fresh
      Cases i (Just (shown s)) <$> for branches \ (MkBranch _ lhs b) -> case lhs of
        When _ p -> Lane "WHEN" (Just (shown p)) <$> go inside own b
        Otherwise _ -> Lane "OTHERWISE" Nothing <$> go inside own b
    Regulative _ o -> do
      i <- fresh
      modify' \ b -> b {room = b.room - 1}
      let site = siteOf program (rangeOf o.action)
          (action, inputs) = actOf o.action
      hence <- traverse (go inside own) o.hence
      lest <- traverse (go inside own) o.lest
      pure (Duty i DutyNode
        { site = maybe (-1) (.number) site, line = (.start.line) <$> rangeOf o.action
        , party = shown o.party, modal = modalText o.action.modal, action, inputs
        , provided = shown <$> o.action.provided, ladder = Aeson.toJSON . fst <$> (site >>= (.drawn)), within = shown <$> o.due, hence, lest })
    Breach _ by why -> Breaches <$> fresh <*> pure (shown <$> by) <*> pure (said <$> why)
    e | Just (f, as) <- callOf e -> called inside own e f as
      | otherwise -> other e

  other e = (\ i -> Other i (shown e)) <$> fresh

  called inside own e f as
    | u == TC.fulfilUnique = Fulfilled <$> fresh
    | Just (MkDecide _ _ _ b) <- rule = do
        i <- fresh
        left <- gets (.room)
        let as' = map shown as
        if | u `elem` inside -> pure (Again i u.unique (nameOf f) as')
           | left <= 0 -> pure (Called i u.unique (nameOf f) as' Nothing)
           | otherwise -> Called i u.unique (nameOf f) as' . Just <$> go (u : inside) (if Map.member u own then own else Map.empty) b
    | otherwise = other e
   where
    u = getUnique f
    rule = Map.lookup u own <|> (snd <$> Map.lookup u program.rules)

  ifs inside own c a b = do
    l <- Lane "IF" (Just (shown c)) <$> go inside own a
    (l :) <$> case b of
      IfThenElse _ c' a' b' -> ifs inside own c' a' b'
      _ -> (: []) . Lane "ELSE" Nothing <$> go inside own b

  locals ds = Map.fromList [ (getUnique n, d) | LocalDecide _ d@(MkDecide _ _ (MkAppForm _ n _ _) _) <- ds ]

  -- a chain of one connective, however it is bracketed, is one group
  flat = \ case
    RAnd _ a b -> parts isAnd a <> parts isAnd b
    ROr _ a b -> parts isOr a <> parts isOr b
    e -> [e]
  parts same e = if same e then flat e else [e]
  isAnd = \ case RAnd {} -> True; _ -> False
  isOr = \ case ROr {} -> True; _ -> False

-- | A BECAUSE: the text itself, when it is written out.
said :: Expr Resolved -> Text
said = \ case
  Lit _ (StringLit _ t) -> t
  e -> shown e

----------------------------------------------------------------------------
-- The clock
----------------------------------------------------------------------------

-- | What the numbers of the clock are: which of L4's functions that make a
-- number of a date, a time or both the trace's times come from, else the
-- rules' deadlines.
clockKind :: Rules -> Maybe Trace -> Text
clockKind program mtrace = fromMaybe "number" (kindOf inTrace <|> kindOf inRules)
 where
  kindOf ks
    | Set.null ks = Nothing
    | Set.size ks > 1 = Just "datetime"
    | otherwise = Set.lookupMin ks
  inTrace = foldMap (from Set.empty Map.empty) (maybe [] (\ t -> t.trStart : mapMaybe stamp t.trEvents) mtrace)
  -- a trace that counts from a small number counts, whatever its rules read
  inRules = case mtrace of
    Just t | Lit _ (NumericLit _ n) <- t.trStart, n < 100000 -> Set.empty
    _ -> foldMap (from Set.empty Map.empty) [ e | s <- Map.elems program.sites, Just e <- [s.written.due] ]
  stamp = \ case
    Event _ ev -> Just ev.timestamp
    App _ _ [e] -> Just e
    _ -> Nothing

  makers = Map.fromList
    [ (TC.dateSerialUnique, "date"), (TC.todaySerialUnique, "date"), (TC.timeToSerialUnique, "time")
    , (TC.datetimeSerialUnique, "datetime"), (TC.nowSerialUnique, "datetime") ]

  from :: Set Unique -> Map Unique (Expr Resolved) -> Expr Resolved -> Set Text
  from seen given = \ case
    e | Just (f, as) <- callOf e, let u = getUnique f ->
        if | Just k <- Map.lookup u makers -> Set.singleton k
           | Just g <- Map.lookup u given -> from seen (Map.delete u given) g
           | Just (_, MkDecide _ _ (MkAppForm _ _ ps _) b) <- Map.lookup u program.rules, not (Set.member u seen) ->
               from (Set.insert u seen) (Map.fromList (zip (map getUnique ps) as) <> given) b
           | otherwise -> Set.empty
    Where _ e _ -> from seen given e
    LetIn _ _ e -> from seen given e
    IfThenElse _ _ a b -> from seen given a <> from seen given b
    e -> foldMap (from seen given) (Optics.toListOf (Optics.gplate @(Expr Resolved)) e)

----------------------------------------------------------------------------
-- What is owed from when
----------------------------------------------------------------------------

-- | The most stages of a run, events and passed deadlines together, and the
-- most deadlines that pass one after another with nothing done. Each stage is
-- the @#TRACE@ run again.
stagesShown, passedInARow :: Int
stagesShown = 600
passedInARow = 24

-- | Every state of a @#TRACE@: at its start, after each event, and past each
-- deadline that no event met, those after its last event included.
runOf :: Rules -> Rig -> Int -> Trace -> IO Run
runOf program rig0 index tr = do
  first' <- standAt 0
  case first' of
    Left why -> pure (made [] (Just why))
    Right p -> stageOf p Start 0 (stampOf p) (pure []) >>= \ s -> go 0 p [s]
 where
  made stages failed = Run
    { index, line = (.start.line) <$> rangeOf tr.trDirective, stages = reverse stages
    , left = length tr.trEvents - length [ () | Stage {cause = Did _} <- stages ], failed }

  -- the state after the k-th event, whose stages so far are given, last first
  go k p stages
    | length stages >= stagesShown = pure (made stages Nothing)
    | k == length tr.trEvents = (\ (_, more) -> made more Nothing) <$> passed k Nothing p stages
    | otherwise = standAt (k + 1) >>= \ case
        Left why -> (\ (_, more) -> made more (Just why)) <$> passed k Nothing p stages
        Right p' -> do
          (before, more) <- passed k (Just (stampOf p')) p stages
          s <- stageOf p' (Did (happened (tr.trEvents !! k))) (sinceOf stages) (stampOf p') (movesFrom (Just (before, tr.trEvents !! k)) p p')
          go (k + 1) p' (s : more)
  sinceOf stages = length stages - 1

  -- the deadlines that pass, one after another, before a moment
  passed k until' p stages = again passedInARow [] p stages
   where
    again room ticks q sts
      | room <= 0 || length sts >= stagesShown = pure (q, sts)
      | otherwise = do
          dues <- rights <$> traverse (deadlineOf rig0 q) (owedIn q)
          case [ d | d <- dues, maybe True (d <) until' ] of
            [] -> pure (q, sts)
            ds -> do
              let d = minimum ds
                  ticks' = ticks <> [hypotheticalExpr (Tick (justPast dues d))]
              standWith k ticks' >>= \ case
                Left _ -> pure (q, sts)
                Right q' -> do
                  s <- stageOf q' Passed (sinceOf sts) d (movesFrom Nothing q q')
                  -- a deadline that passing does nothing to would be tried for ever
                  if null s.moves then pure (q, sts) else again (room - 1) ticks' q' (s : sts)

  -- later than a deadline and earlier than any other: what follows the
  -- deadline counts from it, and may itself be due soon after
  justPast dues d = d + minimum (1 / 86400 : [ (d' - d) / 2 | d' <- dues, d' > d ])

  standAt k = standWith k []
  -- the state after its first k events and these
  standWith k more = position rig0 {rigModule = inPlace directive rig0.rigModule} tr {trEvents = events, trDirective = directive} <&> \ case
    Nothing -> Left "?"
    Just p -> case p.posResult.result of
      Reduction (Reduced (MkNF v)) | contract v, Just _ <- p.posClock -> Right p
      Reduction (ReducedErrored e) -> Left (oneLine (prettyEvalException e))
      Reduction (ReducedRefused r) -> Left (oneLine (prettyRefusal r))
      _ -> Left "?"
   where
    events = take k tr.trEvents <> more
    directive = case tr.trDirective of
      Contract a c t _ -> Contract a c t events
      d -> d
  oneLine = Text.unwords . concatMap Text.words
  contract = \ case
    ValFulfilled -> True
    ValBreached _ -> True
    ValObligation {} -> True
    ValROp {} -> True
    _ -> False

  -- the module with this in the #TRACE's place, and no other directive
  inPlace d (MkModule a u top) = MkModule a u (inSection top)
   where
    inSection (MkSection a' n aka ds) = MkSection a' n aka (mapMaybe keep ds)
    keep = \ case
      Directive a' d' | d' == tr.trDirective -> Just (Directive a' d)
                      | otherwise -> Nothing
      Section a' s -> Just (Section a' (inSection s))
      x -> Just x

  stampOf p = fromMaybe 0 p.posClock
  owedIn p = maybe [] liveObligations p.posResidual

  stageOf p cause since at moves' = do
    moves <- moves'
    owing <- maybe (pure Nothing) (owingOf p) p.posResidual
    pure Stage {at = fromRational at, cause, since, moves, owing, standing = maybe Open standingOf p.posResidual}

  standingOf = \ case
    ValFulfilled -> IsFulfilled
    ValBreached r@(DeadlineMissed _ _ _ party act _)
      | plainNF party -> IsBreached ((.blParty) (blameOf r)) Nothing
      -- its reason is the evaluator's note, not a BECAUSE
      | otherwise -> IsBreached (Just (maybe (shown party) (shown . (.written.party)) (siteOf program (rangeOf act)))) Nothing
    ValBreached r@(ExplicitBreach _ _) -> let b = blameOf r in
      IsBreached (oneLine . (: []) <$> b.blParty) (unquoted <$> b.blReason)
    _ -> Open
  unquoted t = fromMaybe t (Text.stripPrefix "\"" t >>= Text.stripSuffix "\"")

  owingOf :: Position -> Value NF -> IO (Maybe Owing)
  owingOf p = \ case
    ValROp _ op l r -> do
      parts <- catMaybes <$> traverse (either (const (pure Nothing)) (owingOf p)) [l, r]
      pure case (parts, op) of
        ([], _) -> Nothing
        ([one], _) -> Just one
        (_, ValRAnd) -> Just (EachOf (concatMap (\ case EachOf os -> os; o -> [o]) parts))
        (_, ValROr) -> Just (OneOf (concatMap (\ case OneOf os -> os; o -> [o]) parts))
    v | [raw] <- liveObligations v -> do
          due <- either (const Nothing) (Just . fromRational) <$> deadlineOf rig0 p raw
          party <- partyText p raw
          (action, inputs) <- actNow p raw
          let site = siteOf program (rangeOf raw.roAction)
          pure (Just (Owes Owed
            { site = maybe (-1) (.number) site, party, modal = modalText raw.roAction.modal, action, inputs
            , provided = shown <$> raw.roAction.provided
            , within = shown <$> (site >>= (.written.due)), due }))
      | otherwise -> pure Nothing

  -- the act it asks for: an EXACTLY that names one is that act by now
  actNow p raw = case raw.roAction.action of
    PatExpr _ e -> within' p raw.roEnv e <&> \ case
      Right (MkNF (ValConstructor c as)) -> partsOf c as
      Right (MkNF (ValUnappliedConstructor c)) -> (nameOf c, [])
      _ -> actOf raw.roAction
    _ -> pure (actOf raw.roAction)

  -- the party it comes to, when that is a name or a text; else as written
  partyText p raw = do
    let asWritten = maybe (either shown shown raw.roParty) (shown . (.written.party)) (siteOf program (rangeOf raw.roAction))
    value <- case raw.roParty of
      Right v -> pure (Just (shown v, plain v))
      Left e -> either (const Nothing) (\ nf -> Just (shown nf, plainNF nf)) <$> within' p raw.roEnv e
    pure case value of
      Just (t, True) -> t
      _ -> asWritten
  plainNF = \ case MkNF v -> plain v; Omitted -> False
  plain = \ case
    ValString _ -> True
    ValNumber _ -> True
    ValUnappliedConstructor _ -> True
    ValConstructor _ [] -> True
    _ -> False
  within' p env e = evalExprInEnvironment rig0.rigConfig rig0.rigEntityInfo rig0.rigModule p.posDocEnv env e

  happened = \ case
    Event _ ev -> case callOf ev.action of
      Just (f, as) ->
        let (action, values) = partsOf f as
         in Happened {party = Just (shown ev.party), action, inputs = zipWith Input (inputNames f <> repeat Nothing) values}
      Nothing -> Happened {party = Just (shown ev.party), action = shown ev.action, inputs = []}
    e -> Happened {party = Nothing, action = shown e, inputs = []}

  -- the names an action's DECLARE, or a rule's GIVEN, has for what it takes
  inputNames f = maybe [] (named . snd) (Map.lookup (getUnique f) rig0.rigEntityInfo)
   where
    named = \ case
      KnownTerm t _ -> taken t
      _ -> []
    taken = \ case
      Forall _ _ t -> taken t
      Fun _ ts _ -> [ nameOf <$> n | MkOptionallyNamedType _ n _ <- ts ]
      _ -> []

  -- What each obligation made of what came between two states: of an event,
  -- with the state just before it, or of a deadline that passed.
  movesFrom :: Maybe (Position, Expr Resolved) -> Position -> Position -> IO [Move]
  movesFrom mevent p p' = do
    act <- maybe (pure Nothing) (uncurry actDone) mevent
    evalStateT (catMaybes <$> traverse (move act) (newSteps p.posSteps p'.posSteps)) Map.empty
   where
    move act s = case s.dsNorm >>= \ n -> siteOf program n.nkSite of
      Nothing -> pure Nothing
      Just site -> case s.dsOutcome of
        PartyMismatch -> looked site >> done site "passed" Nothing mempty
        ActionMismatch -> looked site >> done site "passed" Nothing mempty
        GuardFailed -> looked site >>= \ i -> lift (testsOf False act site i) >>= done site "refused" Nothing
        Matched b -> looked site >>= \ i -> lift (testsOf True act site i) >>= done site "taken" (Just b)
        Expired b d -> pure (Just Move {site = site.number, did = "expired", to = Just (branch b), at = fromRational d, tests = mempty})
        _ -> pure Nothing
    done site did way tests = pure (Just Move {site = site.number, did, to = branch <$> way, at = fromRational (stampOf p'), tests})
    -- the obligations of one place in the file look at an event in the order
    -- they are owed in
    looked site = state \ seen -> let i = Map.findWithDefault (0 :: Int) site.number seen in (i, Map.insert site.number (i + 1) seen)

    -- What each box of its decision graph came to. Of several obligations of
    -- one place the log does not say which this was, so it is the i-th, or
    -- another whose PROVIDED comes to what the log says.
    testsOf passed' act site i = case (act, site.drawn, mevent) of
      (Just (c, as), Just (_, leaves), Just (before, _)) ->
        let (earlier, later) = splitAt i [ r | r <- owedIn before, fmap (.number) (siteOf program (rangeOf r.roAction)) == Just site.number ]
            try = \ case
              [] -> pure mempty
              raw : more
                | PatApp _ c' ps <- raw.roAction.action, getUnique c == getUnique c' -> do
                    let given = Map.fromList (concat (zipWith binds ps as))
                        fill = Optics.transformOf (Optics.gplate @(Expr Resolved)) \ case
                          Var _ r | Just e <- Map.lookup (getUnique r) given -> e
                          e -> e
                        came = holds before raw.roEnv . fill
                    whole <- maybe (pure Nothing) came raw.roAction.provided
                    if whole == Just passed' then IntMap.mapMaybe id <$> traverse came leaves else try more
                | otherwise -> try more
         in try (later <> earlier)
      _ -> pure mempty
    holds before env e = within' before env e <&> \ case
      Right (MkNF (ValUnappliedConstructor r)) -> truth r
      Right (MkNF (ValConstructor r [])) -> truth r
      _ -> Nothing
    truth r | getUnique r == TC.trueUnique = Just True
            | getUnique r == TC.falseUnique = Just False
            | otherwise = Nothing
    binds pat a = case (pat, a) of
      (PatVar _ n, e) -> [(getUnique n, e)]
      (PatApp _ c ps, App _ c' as) | getUnique c == getUnique c' -> concat (zipWith binds ps as)
      _ -> []

  -- The act of an event, its inputs worked out: in the file's own environment,
  -- with what is built in (TRUE, say), which an obligation's has.
  actDone before = \ case
    Event _ ev -> valueIn rig0 before.posDocEnv (foldr ((<>) . (.roEnv)) before.posDocEnv (take 1 (owedIn before))) (MkSought "the act" "") ev.action <&> \ case
      Right (App _ c as, _) -> Just (c, as)
      _ -> Nothing
    _ -> pure Nothing

  branch :: Step.Branch -> Text
  branch = \ case
    Step.ToHence -> "hence"
    Step.ToLest -> "lest"
    Step.ToBreach -> "breach"

----------------------------------------------------------------------------
-- Together
----------------------------------------------------------------------------

-- | The duty tree a request asks for. 'Left' when the file no longer has the
-- rule, or the @#TRACE@.
dutyTree :: EvalConfig -> VersionedTextDocumentIdentifier -> Loaded -> DutyTreeParams -> IO (Either Text DutyTree)
dutyTree evalConfig version loaded params = case (named, asked) of
  (Just r, _) -> Right <$> answer (Just r) (tracesOfRule r)
  (Nothing, Just t) | isNothing params.rule -> Right <$> case ruleOf (snd t) of
    Just r -> answer (Just r) (tracesOfRule r)
    Nothing -> answer Nothing [t]
  _ -> pure (Left "the file no longer has this rule")
 where
  tc = loaded.checked
  program = rulesRead version tc
  numbered = zip [0 ..] (tracesOf tc.module')
  asked = params.trace >>= \ i -> find ((== i) . fst) numbered

  named = params.rule >>= \ n -> listToMaybe (sortOn distance [ d | d@(MkDecide _ _ (MkAppForm _ r _ _) _) <- foldTopLevelDecides (: []) tc.module', nameOf r == n ])
  distance d = case (params.line, lineOf d) of
    (Just a, Just b) -> abs (a - b)
    _ -> 0
  lineOf d = (.start.line) <$> rangeOf d

  ruleOf tr = callOf tr.trContract >>= \ (f, _) -> snd <$> Map.lookup (getUnique f) program.rules
  uniqueOf (MkDecide _ _ (MkAppForm _ n _ _) _) = getUnique n
  tracesOfRule r = [ t | t@(_, tr) <- numbered, fmap uniqueOf (ruleOf tr) == Just (uniqueOf r) ]

  answer mrule own = do
    let chosen = find ((== params.trace) . Just . fst) own
        rig = MkRig {rigConfig = evalConfig, rigEntityInfo = tc.entityInfo, rigEnv = loaded.importEnv, rigModule = tc.module'}
        contract = maybe (Lit emptyAnno (StringLit emptyAnno "")) (.trContract) (snd <$> chosen)
    run <- traverse (uncurry (runOf program rig)) chosen
    zone <- zoneOf rig tc.module'
    pure DutyTree
      { rule = (\ (MkDecide _ _ (MkAppForm _ n _ _) _) -> nameOf n) <$> mrule
      , title = case mrule of
          Just (MkDecide _ _ form@(MkAppForm _ n _ _) _) -> fromMaybe (nameOf n) (decideHead form)
          Nothing -> shown contract
      , line = maybe (chosen >>= lineOfTrace . snd) lineOf mrule
      , clock = Clock {kind = clockKind program (snd <$> chosen), zone}
      , root = case mrule of
          Just r@(MkDecide _ _ _ b) -> treeOf program (Just (uniqueOf r)) b
          Nothing -> treeOf program Nothing contract
      , traces = [ TraceRef {index = i, line = lineOfTrace t} | (i, t) <- own ]
      , run
      }
  lineOfTrace t = (.start.line) <$> rangeOf t.trDirective

  -- a zone's name is a text, or a name for one of a library's
  zoneOf rig (MkModule _ _ top) = case zones top of
    [] -> pure Nothing
    Lit _ (StringLit _ z) : _ -> pure (Just z)
    e : _ -> evalExprInEnvironment rig.rigConfig rig.rigEntityInfo rig.rigModule rig.rigEnv rig.rigEnv e <&> \ case
      Right (MkNF (ValString z)) -> Just z
      _ -> Nothing
  zones (MkSection _ _ _ ds) = concatMap (\ case Timezone _ z -> [z]; Section _ s -> zones s; _ -> []) ds
