{-# LANGUAGE DataKinds, MultiWayIf, PatternSynonyms, TupleSections #-}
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
--
-- A contract that has a form the tree does not show is not drawn: the answer is
-- a sentence that says which ("LSP.L4.DutyTree.Unshown").
module LSP.L4.DutyTree
  ( -- * The request
    DutyTreeMethodName
  , DutyTreeParams (..)
  , dutyTree
    -- * What it answers
  , DutyTree (..)
  , NotDrawn (..)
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
  , Way (..)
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
import Data.Either (partitionEithers)
import Data.Functor ((<&>))
import Data.IntMap.Lazy (IntMap)
import qualified Data.IntMap.Lazy as IntMap
import qualified Data.List as List
import Language.LSP.Protocol.Types (TextDocumentIdentifier, VersionedTextDocumentIdentifier)
import qualified Optics

import L4.Annotation (emptyAnno, rangeOf)
import L4.Evaluate.ValueLazy hiding (Blame (before, anchor, after, alsoDecisive))
import L4.EvaluateLazy (EvalConfig, EvalDirectiveResult (..), EvalDirectiveValue (..), ReductionOutcome (..), evalExprInEnvironment, moduleEnvironment, prettyReductionOutcome)
import L4.EvaluateLazy.DeonticStep (DeonticStep (..), NormKey (..), StepOutcome (..))
import qualified L4.EvaluateLazy.DeonticStep as Step
import L4.EvaluateLazy.Machine (eventsInRunOrder, pattern ValFulfilled)
import L4.Instant (isDatedStart)
import L4.Lts.Marking (RawObligation (..), liveObligations)
import L4.Lts.WhatIf hiding (Open)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Print (LayoutPrinter, prettyLayout)
import L4.Syntax
import qualified L4.TypeCheck.Environment as TC
import L4.TypeCheck.Types (CheckEntity (..))
import L4.Viz.Ladder (decideHead)

import LSP.L4.Actions (vizConfigOf)
import LSP.L4.Analysis.Load (LeftOut (..), Loaded (..))
import LSP.L4.DutyTree.Unshown (Reach, oneSpace, reachOf, unshownInRule, unshownInTrace)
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
  , file   :: Maybe Text
    -- ^ where the rule is, when that is a file this one imports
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
    -- unless the tree has grown too large to write it out; or a contract that
    -- a rule is given, by the rule's name for it
  | Again Int Int Text [Text]
    -- ^ a call of a rule this is already inside
  | Other Int Text
    -- ^ anything else, as written: a contract that is worked out
  deriving stock (Generic)
  deriving anyclass (NFData)

data Lane = Lane
  { keyword   :: Text
  , condition :: Maybe Text
  , ladder    :: Maybe Aeson.Value
    -- ^ an IF's condition as a decision graph, when it can be drawn as one
  , body      :: Node
  }
  deriving stock (Generic)
  deriving anyclass (NFData)

data DutyNode = DutyNode
  { site     :: Int
    -- ^ which obligation of the file it is: the same number in every place of
    -- the tree that draws it, and in a 'Move' and an 'Owed' of it
  , line     :: Maybe Int
  , file     :: Maybe Text
    -- ^ where it is, when that is a file this one imports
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
    -- ^ why the last stage is the last, when it need not be: what the evaluator
    -- says of the event, or the passed deadline, after it
  , more   :: Bool
    -- ^ there is more to come than the stages say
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
  , way      :: Way
    -- ^ how the contract starts, at its start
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
  , way   :: Way
    -- ^ how what follows starts
  , tests :: IntMap Bool
    -- ^ for an event of its party and act, what each box of its decision graph
    -- came to, by the box's id
  }
  deriving stock (Generic)
  deriving anyclass (NFData)

-- | Which case holds of each IF, BRANCH and CONSIDER that a contract comes to
-- before the first duties on each way: worked out where the evaluator was, so
-- that two cases that start with the same duty can be told apart.
data Way
  = Ways [Way]
    -- ^ through each part of a RAND or a ROR
  | Took Int [IntMap Bool] Way
    -- ^ by this case, counted from 0, and on; with what each box of the
    -- decision graphs of an IF's conditions came to, as far as this case, when
    -- which case holds does not say
  | Unsaid
    -- ^ nothing to say: no case on it, or one that could not be worked out
  deriving stock (Generic)
  deriving anyclass (NFData)

data Standing
  = Open
  | IsFulfilled
  | IsBreached Bool [Fault]
    -- ^ each failure that the breach names, in the order the run lists them;
    -- and whether another at the same moment may still join them, of which the
    -- run says @PROVISIONALLY@
  deriving stock (Generic)
  deriving anyclass (NFData)

-- | A failure: whose it is, if it names anybody, and its own reason.
data Fault = Fault
  { by      :: Maybe Text
  , because :: Maybe Text
  }
  deriving stock (Eq, Ord, Generic)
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
  toJSON t = Aeson.object ["rule" .= t.rule, "title" .= t.title, "line" .= t.line, "file" .= t.file, "clock" .= t.clock, "root" .= t.root, "traces" .= t.traces, "run" .= t.run]
instance Aeson.ToJSON Clock where
  toJSON c = Aeson.object ["kind" .= c.kind, "zone" .= c.zone]
instance Aeson.ToJSON TraceRef where
  toJSON r = Aeson.object ["index" .= r.index, "line" .= r.line]
instance Aeson.ToJSON Lane where
  toJSON l = Aeson.object ["keyword" .= l.keyword, "condition" .= l.condition, "ladder" .= l.ladder, "body" .= l.body]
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
      [ "site" .= d.site, "line" .= d.line, "file" .= d.file, "party" .= d.party, "modal" .= d.modal, "action" .= d.action, "inputs" .= d.inputs
      , "provided" .= d.provided, "ladder" .= d.ladder, "within" .= d.within, "hence" .= d.hence, "lest" .= d.lest ]
   where
    node :: Text -> Int -> [(Aeson.Key, Aeson.Value)] -> Aeson.Value
    node k i more = Aeson.object ("kind" .= k : "id" .= i : more)
instance Aeson.ToJSON Run where
  toJSON r = Aeson.object ["index" .= r.index, "line" .= r.line, "stages" .= r.stages, "left" .= r.left, "failed" .= r.failed, "more" .= r.more]
instance Aeson.ToJSON Stage where
  toJSON s = Aeson.object (["at" .= s.at, "since" .= s.since, "moves" .= s.moves, "owing" .= s.owing] <> said s.way <> cause <> standing)
   where
    cause = case s.cause of
      Start -> ["cause" .= ("start" :: Text)]
      Passed -> ["cause" .= ("passed" :: Text)]
      Did e -> ["cause" .= ("event" :: Text), "event" .= e]
    standing = case s.standing of
      Open -> ["standing" .= ("open" :: Text)]
      IsFulfilled -> ["standing" .= ("fulfilled" :: Text)]
      IsBreached provisional fs -> ["standing" .= ("breached" :: Text), "failures" .= fs] <> [ "provisional" .= True | provisional ]
instance Aeson.ToJSON Fault where
  toJSON f = Aeson.object ["by" .= f.by, "because" .= f.because]
instance Aeson.ToJSON Happened where
  toJSON e = Aeson.object ["party" .= e.party, "action" .= e.action, "inputs" .= e.inputs]
instance Aeson.ToJSON Input where
  toJSON i = Aeson.object ["name" .= i.name, "value" .= i.value]
instance Aeson.ToJSON Move where
  toJSON m = Aeson.object (["site" .= m.site, "did" .= m.did, "to" .= m.to, "at" .= m.at] <> said m.way <> [ "tests" .= byBox m.tests | not (IntMap.null m.tests) ])
instance Aeson.ToJSON Way where
  toJSON = \ case
    Ways ws -> Aeson.toJSON ws
    Took i tests w -> Aeson.object (["lane" .= i, "then" .= w] <> [ "tests" .= map byBox tests | not (all IntMap.null tests) ])
    Unsaid -> Aeson.Null

-- | What the boxes of a decision graph came to, by their ids.
byBox :: IntMap Bool -> Map Text Bool
byBox tests = Map.fromList [ (Text.pack (show i), v) | (i, v) <- IntMap.toList tests ]

-- | A way, when it says something.
said :: Way -> [(Aeson.Key, Aeson.Value)]
said w = [ "way" .= w | speaks w ]
 where
  speaks = \ case
    Ways ws -> any speaks ws
    Took {} -> True
    Unsaid -> False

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
  , inner   :: Map Unique (Decide Resolved)
    -- ^ what the rules define for themselves, in a WHERE or a LET
  , sites   :: Map SrcRange Site
    -- ^ every obligation written in them, or in a @#TRACE@, by where its modal
    -- and action are, which is how the evaluator names one
  , reach   :: Reach
    -- ^ what their names come to, to look for what the tree does not show
  , guards  :: Map SrcRange Guard
    -- ^ the condition of every IF and BRANCH in them, by where it is
  }

-- | A condition as a decision graph, with what each box stands for: drawn only
-- when it is looked at, as a file has far more of them than its contracts do.
data Guard = Guard { graph :: Maybe (V.FunDecl, IntMap (Expr Resolved)) }

data Site = Site
  { number  :: Int
  , written :: Deonton Resolved
  , drawn   :: Maybe (V.FunDecl, IntMap (Expr Resolved))
    -- ^ its PROVIDED as a decision graph, with what each box stands for
  }

rulesRead :: VersionedTextDocumentIdentifier -> TypeCheckResult -> Rules
rulesRead version main = Rules {version, main, rules, inner, sites, reach, guards}
 where
  reach = reachOf main.module' (map (.module') (transitiveDependencies main))
  rules = Map.fromList
    [ (getUnique n, (tc, d))
    | tc <- main : transitiveDependencies main, d@(MkDecide _ _ (MkAppForm _ n _ _) _) <- foldTopLevelDecides (: []) tc.module' ]
  sites = Map.fromList
    [ (r, Site {number = i, written = o, drawn = draw tc =<< o.action.provided})
    | (i, (r, tc, o)) <- zip [0 ..] (sortOn (\ (r, _, _) -> r) (concatMap obligations written)) ]
  written = [ (tc, b) | (tc, MkDecide _ _ _ b) <- Map.elems rules ] <> [ (main, t.trContract) | t <- tracesOf main.module' ]
  obligations (tc, b) = [ (r, tc, o) | Regulative _ o <- within b, Just r <- [rangeOf o.action] ]
  guards = Map.fromList
    [ (r, Guard {graph = draw tc c})
    | (tc, b) <- written, e <- within b
    , c <- case e of IfThenElse _ c _ _ -> [c]; MultiWayIf _ rows _ -> [ c | MkGuardedExpr _ c _ <- rows ]; _ -> []
    , Just r <- [rangeOf c] ]
  inner = Map.fromList
    [ (getUnique n, d)
    | (_, b) <- written, ds <- mapMaybe (\ case Where _ _ ds -> Just ds; LetIn _ ds _ -> Just ds; _ -> Nothing) (within b)
    , LocalDecide _ d@(MkDecide _ _ (MkAppForm _ n _ _) _) <- ds ]
  within = Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved)))
  -- the condition as a rule of its own, which has the decision graph it would
  draw tc e = case Ladder.doVisualize (conditionRule e) (vizConfigOf version tc False) of
    Right (info, st) -> Just (info.funDecl, IntMap.fromList
      [ (box.id, leaf) | (box, name) <- asked info.funDecl.body, Just leaf <- [Ladder.getLeafExpr st name.unique] ])
    Left _ -> Nothing
  -- the boxes of a decision graph that are asked as a whole, with their names
  asked :: V.IRExpr -> [(V.ID, V.Name)]
  asked = \ case
    V.And _ es -> concatMap asked es
    V.Or _ es -> concatMap asked es
    V.Not _ e -> asked e
    V.Implies _ a b _ -> asked a <> asked b
    V.UBoolVar i n _ _ _ _ _ _ -> [(i, n)]
    V.App i n es _ _ -> (i, n) : concatMap asked es
    V.TrueE _ _ -> []
    V.FalseE _ _ -> []
    V.InertE _ _ _ -> []
  conditionRule = MkDecide emptyAnno (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing) (MkAppForm emptyAnno (Def TC.trueUnique TC.trueName) [] Nothing)

guardOf :: Rules -> Expr Resolved -> Maybe (V.FunDecl, IntMap (Expr Resolved))
guardOf program c = rangeOf c >>= \ at -> Map.lookup at program.guards >>= (.graph)

siteOf :: Rules -> Maybe SrcRange -> Maybe Site
siteOf program r = r >>= \ at -> Map.lookup at program.sites

-- | As L4 prints it, on one line.
shown :: LayoutPrinter a => a -> Text
shown = oneSpace . prettyLayout

-- | The file a place is in, when it is not this one.
elsewhere :: Rules -> SrcRange -> Maybe Text
elsewhere program r
  | r.moduleUri == here = Nothing
  | otherwise = Just (getUri (fromNormalizedUri r.moduleUri))
 where
  MkModule _ here _ = program.main.module'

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

-- | Whose duty it is. An EVERY has no one party, and is not drawn.
partyOf :: Deonton Resolved -> Expr Resolved
partyOf o = case o.subject of
  Party _ e -> e
  Every _ _ n _ _ -> Var emptyAnno n

-- | How long it has, as written after the WITHIN.
withinOf :: Deonton Resolved -> Maybe (Expr Resolved)
withinOf o = o.due <&> \ case
  MkDeadline _ e _ -> e
  MkBefore _ e -> e

actOf :: RAction Resolved -> (Text, [Text])
actOf a = case a.action of
  PatApp _ c ps -> partsOf c ps
  p -> (shown p, [])

-- | A call: of what, its arguments in the order of the rule's own inputs, and
-- what it gives to an input of a section, which the rule reads without taking
-- it: that has no place among the rule's own, and goes by its name.
data Call = Call
  { of'       :: Resolved
  , args      :: [Expr Resolved]
  , toSection :: [(Resolved, Expr Resolved)]
  }

callOf :: Expr Resolved -> Maybe Call
callOf = \ case
  App _ f as -> Just (Call f as [])
  AppNamed _ f nes order ->
    let (ofSection, own) = List.partition ((== implicitSupplyIndex) . fst) (zip (fromMaybe [0 ..] order) nes)
     in Just Call
          { of' = f
          , args = [ e | (_, MkNamedExpr _ _ e) <- sortOn fst own ]
          , toSection = [ (n, e) | (_, MkNamedExpr _ n e) <- ofSection ] }
  _ -> Nothing

-- | What a call gives, to each name in the rule that it is given to.
givenTo :: Decide Resolved -> Call -> Map Unique (Expr Resolved)
givenTo (MkDecide _ _ (MkAppForm _ _ ps _) _) c =
  Map.fromList (zip (map getUnique ps) c.args <> [ (getUnique n, e) | (n, e) <- c.toSection ])

-- | The arguments of a call as written, those for a section's inputs last and
-- with their names.
argsShown :: Call -> [Text]
argsShown c = map shown c.args
  <> [ "WITH " <> Text.intercalate ", " [ nameOf n <> " IS " <> shown e | (n, e) <- c.toSection ] | not (null c.toSection) ]

-- | The cases of an IF, a BRANCH or a CONSIDER.
data Cased = Cased
  { considers :: Maybe Text
  , numbered  :: Expr Resolved
    -- ^ the same with the number of each case for what it goes on with, which
    -- the evaluator works out to the case that holds
  , lanes     :: [Case]
  }

data Case = Case
  { word   :: Text
  , test   :: Maybe Text
    -- ^ its condition, or its pattern
  , guard' :: Maybe (Expr Resolved)
    -- ^ an IF's condition
  , inCase :: Expr Resolved -> Expr Resolved
    -- ^ puts an expression where the names of the case are known
  , goesOn :: Expr Resolved
  }

casesOf :: Expr Resolved -> Maybe Cased
casesOf = \ case
  e@IfThenElse {} -> let (n, ls) = ifs 0 e in Just (Cased Nothing n ls)
  MultiWayIf a rows e -> Just Cased
    { considers = Nothing
    , numbered = MultiWayIf a [ MkGuardedExpr b c (number i) | (i, MkGuardedExpr b c _) <- zip [0 ..] rows ] (number (length rows))
    , lanes = [ if' c b | MkGuardedExpr _ c b <- rows ] <> [otherwise' "OTHERWISE" e] }
  Consider a s branches -> Just Cased
    { considers = Just (shown s)
    , numbered = Consider a s [ MkBranch b lhs (number i) | (i, MkBranch b lhs _) <- zip [0 ..] branches ]
    , lanes =
        [ Case {word, test, guard' = Nothing, inCase = \ x -> Consider a s [MkBranch b lhs x], goesOn = e}
        | MkBranch b lhs e <- branches, let (word, test) = case lhs of When _ p -> ("WHEN", Just (shown p)); Otherwise _ -> ("OTHERWISE", Nothing) ] }
  _ -> Nothing
 where
  number = Lit emptyAnno . NumericLit emptyAnno . fromIntegral @Int
  if' c e = Case {word = "IF", test = Just (shown c), guard' = Just c, inCase = id, goesOn = e}
  otherwise' word e = Case {word, test = Nothing, guard' = Nothing, inCase = id, goesOn = e}
  -- an ELSE that is an IF again is one more case
  ifs i = \ case
    IfThenElse a c t e -> let (n, ls) = ifs (i + 1) e in (IfThenElse a c (number i) n, if' c t : ls)
    e -> (number i, [otherwise' "ELSE" e])

-- | A chain of one connective, however it is bracketed, is one group.
flat :: Expr Resolved -> [Expr Resolved]
flat = \ case
  RAnd _ a b -> parts isAnd a <> parts isAnd b
  ROr _ a b -> parts isOr a <> parts isOr b
  e -> [e]
 where
  parts same e = if same e then flat e else [e]
  isAnd = \ case RAnd {} -> True; _ -> False
  isOr = \ case ROr {} -> True; _ -> False

localsOf :: [LocalDecl Resolved] -> Map Unique (Decide Resolved)
localsOf ds = Map.fromList [ (getUnique n, d) | LocalDecide _ d@(MkDecide _ _ (MkAppForm _ n _ _) _) <- ds ]

----------------------------------------------------------------------------
-- The tree
----------------------------------------------------------------------------

data Building = Building { next :: Int, room :: Int, known :: Map Unique Int }

-- | Where an expression stands in a tree.
data Scope = Scope
  { inside :: [Unique]
    -- ^ the rules it is written out in
  , own    :: Map Unique (Decide Resolved)
    -- ^ what those define for themselves
  , given  :: Map Unique (Scope, Expr Resolved)
    -- ^ what those were given, and where that stands
  }

-- | What the names in a rule stand for in a call of it, and where that stands.
givenIn :: Scope -> Decide Resolved -> Call -> Map Unique (Scope, Expr Resolved)
givenIn scope r c = (scope,) <$> givenTo r c

-- | How many duties the calls of a tree may write out. A rule called from many
-- places is written out in each, so a file can name far more than it writes.
dutiesDrawn :: Int
dutiesDrawn = 400

-- | A contract as written, with the rules it calls in place: a rule's own, in
-- this call if one is known, or one that is no rule's.
treeOf :: Rules -> Maybe (Decide Resolved) -> Maybe Call -> Expr Resolved -> Node
treeOf program mrule mcall e0 = evalState (go start e0) (Building 0 dutiesDrawn Map.empty)
 where
  start = case mrule of
    Just r@(MkDecide _ _ (MkAppForm _ n _ _) _) -> Scope [getUnique n] Map.empty (foldMap (givenIn outside r) mcall)
    Nothing -> outside
  outside = Scope [] Map.empty Map.empty

  fresh = state \ b -> (b.next, b {next = b.next + 1})
  -- a rule's number in this tree: its 'Unique' has one only within its file
  numberOf u = state \ b -> case Map.lookup u b.known of
    Just i -> (i, b)
    Nothing -> let i = Map.size b.known in (i, b {known = Map.insert u i b.known})

  go :: Scope -> Expr Resolved -> State Building Node
  go scope = \ case
    Where _ e ds -> go scope {own = localsOf ds <> scope.own} e
    LetIn _ ds e -> go scope {own = localsOf ds <> scope.own} e
    e@RAnd {} -> AllOf <$> fresh <*> traverse (go scope) (flat e)
    e@ROr {} -> AnyOf <$> fresh <*> traverse (go scope) (flat e)
    Regulative _ o -> do
      i <- fresh
      modify' \ b -> b {room = b.room - 1}
      let place = rangeOf o.action
          site = siteOf program place
          (action, inputs) = actOf o.action
      hence <- traverse (go scope) o.hence
      lest <- traverse (go scope) o.lest
      pure (Duty i DutyNode
        { site = maybe (-1) (.number) site, line = (.start.line) <$> place, file = elsewhere program =<< place
        , party = shown (partyOf o), modal = modalText o.action.modal, action, inputs
        , provided = shown <$> o.action.provided, ladder = Aeson.toJSON . fst <$> (site >>= (.drawn)), within = shown <$> withinOf o, hence, lest })
    Breach _ by why -> Breaches <$> fresh <*> pure (shown <$> by) <*> pure (reasonOf <$> why)
    e | Just c <- casesOf e -> do
          i <- fresh
          Cases i c.considers <$> for c.lanes \ l ->
            Lane l.word l.test (Aeson.toJSON . fst <$> (guardOf program =<< l.guard')) <$> go scope l.goesOn
      | Just c <- callOf e -> called scope e c
      | otherwise -> other e

  other e = (\ i -> Other i (shown e)) <$> fresh

  called scope e c
    | u == TC.fulfilUnique = Fulfilled <$> fresh
    | null c.args, Just (where', what) <- Map.lookup u scope.given = writtenOut (go where' what)
    | Just r@(MkDecide _ _ _ b) <- rule =
        if u `elem` scope.inside
          then Again <$> fresh <*> numberOf u <*> pure (nameOf c.of') <*> pure (argsShown c)
          else writtenOut (go Scope
            { inside = u : scope.inside
            , own = if Map.member u scope.own then scope.own else Map.empty
              -- what the caller was given stays: a section's input is read as
              -- many calls down as there are, and no other name is met there
            , given = givenIn scope r c <> scope.given } b)
    | otherwise = other e
   where
    u = getUnique c.of'
    rule = Map.lookup u scope.own <|> (snd <$> Map.lookup u program.rules)
    writtenOut body = do
      i <- fresh
      n <- numberOf u
      left <- gets (.room)
      Called i n (nameOf c.of') (argsShown c) <$> if left <= 0 then pure Nothing else Just <$> body

-- | A BECAUSE: the text itself, when it is written out.
reasonOf :: Expr Resolved -> Text
reasonOf = \ case
  Lit _ (StringLit _ t) -> t
  e -> shown e

----------------------------------------------------------------------------
-- The clock
----------------------------------------------------------------------------

-- | What the numbers of the clock are: which of L4's functions that make a
-- number of a date, a time or both the trace's times come from, else the
-- rules' deadlines.
clockKind :: Rules -> Maybe Trace -> Text
clockKind program mtrace
  | maybe False (isDatedStart . (.trStart)) mtrace = "date"
  | otherwise = fromMaybe "number" (kindOf inTrace <|> kindOf inRules)
 where
  kindOf ks
    | Set.null ks = Nothing
    | Set.size ks > 1 = Just "datetime"
    | otherwise = Set.lookupMin ks
  inTrace = foldMap (from Set.empty Map.empty) (maybe [] (\ t -> t.trStart : mapMaybe stamp t.trEvents) mtrace)
  -- a trace that counts from a small number counts, whatever its rules read
  inRules = case mtrace of
    Just t | Lit _ (NumericLit _ n) <- t.trStart, n < 100000 -> Set.empty
    _ -> foldMap (from Set.empty Map.empty) [ e | s <- Map.elems program.sites, Just e <- [withinOf s.written] ]
  stamp = \ case
    Event _ ev -> Just ev.timestamp
    App _ _ [e] -> Just e
    _ -> Nothing

  makers = Map.fromList
    [ (TC.dateSerialUnique, "date"), (TC.todaySerialUnique, "date"), (TC.timeToSerialUnique, "time")
    , (TC.datetimeSerialUnique, "datetime"), (TC.nowSerialUnique, "datetime") ]

  from :: Set Unique -> Map Unique (Expr Resolved) -> Expr Resolved -> Set Text
  from seen given = \ case
    e | Just c <- callOf e, let {u = getUnique c.of'; as = c.args} ->
        if | Just k <- Map.lookup u makers -> Set.singleton k
           | Just g <- Map.lookup u given -> from seen (Map.delete u given) g
           | Just (_, r@(MkDecide _ _ _ b)) <- Map.lookup u program.rules, not (Set.member u seen) ->
               from (Set.insert u seen) (givenTo r c <> given) b
           -- between two dates there is a number of days
           | u == TC.minusUnique, [a, b] <- as, let k = from seen given a -> if Set.null (from seen given b) then k else Set.empty
           | numeric u -> foldMap (from seen given) as
           | otherwise -> Set.empty
    -- a field of a record that is written out is what it was given there
    Proj _ e f | Just made <- fieldOf seen given f e -> made
    Where _ e _ -> from seen given e
    LetIn _ _ e -> from seen given e
    IfThenElse _ _ a b -> from seen given a <> from seen given b
    e -> foldMap (from seen given) (Optics.toListOf (Optics.gplate @(Expr Resolved)) e)

  fieldOf seen given f e = case callOf e of
    Just c
      | Just g <- Map.lookup u given -> fieldOf seen (Map.delete u given) f g
      | Just (_, r@(MkDecide _ _ _ b)) <- Map.lookup u program.rules, not (Set.member u seen) ->
          fieldOf (Set.insert u seen) (givenTo r c <> given) f b
      | Just i <- List.elemIndex (Just (getUnique f)) (fieldsOf u), a : _ <- drop i c.args -> Just (from seen given a)
     where
      u = getUnique c.of'
    _ -> Nothing

  -- what is worked out from numbers alone: of what, that can be a date too
  numeric u = case typeOf u of
    Just (Fun _ ts r) -> all isNumber (r : [ t | MkOptionallyNamedType _ _ t <- ts ])
    _ -> False
  isNumber = \ case
    TyApp _ n [] -> getUnique n == TC.numberUnique
    _ -> False
  -- the fields of a record, in the order its constructor takes them
  fieldsOf u = case typeOf u of
    Just (Fun _ ts _) -> [ getUnique <$> n | MkOptionallyNamedType _ n _ <- ts ]
    _ -> []
  typeOf u = case Map.lookup u entities of
    Just (_, KnownTerm t _) -> Just t
    _ -> Nothing
  entities = foldMap (.entityInfo) (program.main : transitiveDependencies program.main)

----------------------------------------------------------------------------
-- Which case holds
----------------------------------------------------------------------------

-- | The most calls that are followed to the first duties of a contract.
callsFollowed :: Int
callsFollowed = 200

-- | How a contract starts, by the number that the evaluator, asked with
-- @number@, works each of its IFs, BRANCHes and CONSIDERs out to.
--
-- A rule it calls is read with what it is given: its text inside a LET of its
-- arguments. Every name it defines gets a new number there, so that a rule that
-- calls itself does not take one round's names for another's.
--
-- Of a condition with more than one box, @holds@ says what each came to: with
-- one, whether the condition held says it.
wayOf :: Rules -> (Expr Resolved -> IO (Maybe Int)) -> (Expr Resolved -> IO (Maybe Bool)) -> Expr Resolved -> IO Way
wayOf program number holds e0 = evalStateT (go id outside e0) 0
 where
  outside = Scope [] Map.empty Map.empty

  -- 'inside' stays empty here: a rule that starts again is followed
  go :: (Expr Resolved -> Expr Resolved) -> Scope -> Expr Resolved -> StateT Int IO Way
  go around scope = \ case
    Where a e ds -> go (around . \ x -> Where a x ds) scope {own = localsOf ds <> scope.own} e
    LetIn a ds e -> go (around . LetIn a ds) scope {own = localsOf ds <> scope.own} e
    e@RAnd {} -> Ways <$> traverse (go around scope) (flat e)
    e@ROr {} -> Ways <$> traverse (go around scope) (flat e)
    e | Just c <- casesOf e -> lift (number (around c.numbered)) >>= \ case
          Just i | l : _ <- drop i c.lanes ->
            Took i <$> lift (traverse (maybe (pure mempty) (boxes around) . (.guard')) (take (i + 1) c.lanes)) <*> go (around . l.inCase) scope l.goesOn
          _ -> pure Unsaid
      | Just c <- callOf e, let u = getUnique c.of' ->
          if | null c.args, Just (where', what) <- Map.lookup u scope.given -> go around where' what
             | Just r <- Map.lookup u scope.own <|> Map.lookup u program.inner <|> (snd <$> Map.lookup u program.rules) -> do
                 n <- get
                 modify' (+ 1)
                 let r'@(MkDecide _ _ (MkAppForm _ _ ps _) b) = renewed n r
                 -- a section's input keeps its name in every rule that reads it,
                 -- so a LET of it would be read by the arguments beside it too
                 if n >= callsFollowed || length ps /= length c.args || not (null c.toSection)
                   then pure Unsaid
                   else go (around . LetIn emptyAnno (zipWith standsFor ps c.args)) scope {given = givenIn scope r' c <> scope.given} b
             | otherwise -> pure Unsaid
    _ -> pure Unsaid

  -- a box stands for a part of the condition as the file has it, whose names
  -- are other ones here: it is the part in the same place that says the same (a
  -- NOT can have the place of what it is of)
  boxes around c = case guardOf program c of
    Just (_, leaves) | IntMap.size leaves > 1 -> IntMap.mapMaybe id <$> traverse (maybe (pure Nothing) (holds . around) . here) leaves
    _ -> pure mempty
   where
    here leaf = rangeOf leaf >>= \ r ->
      find (\ e -> rangeOf e == Just r && shown e == shown leaf) (Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved))) c)

  renewed n r@(MkDecide _ _ (MkAppForm _ self _ _) _) = fmap new r
   where
    mine = Set.delete (getUnique self) (Set.fromList [ getUnique d | d@(Def _ _) <- toList r ])
    new d | Set.member (getUnique d) mine = case d of
              Def u x -> Def (again u) x
              Ref x u y -> Ref x (again u) y
              OutOfScope u x -> OutOfScope u x
          | otherwise = d
    -- no file has a sort of name like this, and the number of the call is new
    again u = u {sort = '\'', unique = u.unique * callsFollowed + n}

-- | A name for an expression.
standsFor :: Resolved -> Expr Resolved -> LocalDecl Resolved
standsFor n = LocalDecide emptyAnno . MkDecide emptyAnno (MkTypeSig emptyAnno (MkGivenSig emptyAnno []) Nothing) (MkAppForm emptyAnno n [] Nothing)

----------------------------------------------------------------------------
-- What is owed from when
----------------------------------------------------------------------------

-- | The most stages of a run, events and passed deadlines together, and the
-- most deadlines that pass one after another once there are no more events: a
-- contract may start again for ever. Each stage is the @#TRACE@ run again.
stagesShown, passedInARow :: Int
stagesShown = 600
passedInARow = 24

-- | How the deadlines that pass one after another end: with none left before
-- the moment asked for, with more than are shown, or where the evaluator stops.
data Passing = Settled | Endless | Stopped Text
  deriving stock (Eq)

-- | What came between two states: an event, with the state just before it and
-- what the deadlines passed until then came to; or a deadline that passed.
data Between = AnEvent Position (Expr Resolved) [Move] | Passing

-- | How often each place in the file has looked at what came, so far; and what
-- of the passed deadlines is not said again yet.
data Looks = Looks { seen :: Map Int Int, between :: [Move] }

-- | Every state of a @#TRACE@: at its start, after each event, and past each
-- deadline that no event met, those after its last event included. The events
-- are taken in the order the evaluator takes them, which is that of their times
-- and not the order they are written in ('eventsInRunOrder').
runOf :: Rules -> Rig -> Int -> Trace -> IO Run
runOf program rig index tr = do
  docEnv <- moduleEnvironment rig.rigConfig rig.rigEntityInfo rig.rigEnv rig.rigModule
  places <- placementsOf (closedIn rig) tr.trStart tr.trEvents
  stagesOf program rig docEnv index tr {trEvents = eventsInRunOrder (zip places tr.trEvents)}

-- | The same, in the environment that the file's declarations make.
stagesOf :: Rules -> Rig -> Environment -> Int -> Trace -> IO Run
stagesOf program rig0 docEnv index tr = do
  first' <- standAt 0
  case first' of
    Left why -> pure (made [] (Just why) True)
    Right p -> do
      way <- wayFrom p docEnv id tr.trContract
      s <- stageOf p Start 0 (stampOf p) way (pure [])
      go 0 p [s]
 where
  made stages failed more = Run
    { index, line = (.start.line) <$> rangeOf tr.trDirective, stages = reverse stages
    , left = length tr.trEvents - length [ () | Stage {cause = Did _} <- stages ], failed, more }

  -- the state after the k-th event, whose stages so far are given, last first
  go k p stages
    | length stages >= stagesShown = pure (made stages Nothing True)
    | k == length tr.trEvents = do
        (_, more, end) <- passed k Nothing p stages
        pure (made more (failure end) (end /= Settled))
    | otherwise = standAt (k + 1) >>= \ case
        Left why -> do
          (_, more, _) <- passed k Nothing p stages
          pure (made more (Just why) True)
        Right p' -> do
          (before, more, end) <- passed k (Just (stampOf p')) p stages
          case end of
            -- the event stands on a state that could not be shown
            Endless -> pure (made more Nothing True)
            _ -> do
              let between = concat [ s.moves | s <- reverse (take (length more - length stages) more) ]
              s <- stageOf p' (Did (happened (tr.trEvents !! k))) (sinceOf stages) (stampOf p') Unsaid (movesFrom (AnEvent before (tr.trEvents !! k) between) p p')
              go (k + 1) p' (s : more)
  sinceOf stages = length stages - 1
  failure = \ case Stopped why -> Just why; _ -> Nothing

  -- the deadlines that pass, one after another, before a moment
  passed k until' p stages = again (if isJust until' then stagesShown else passedInARow) [] p stages
   where
    again :: Int -> [Expr Resolved] -> Position -> [Stage] -> IO (Position, [Stage], Passing)
    again room ticks q sts = do
      (unknown, dues) <- partitionEithers <$> traverse (dueOf q) (filter hasDeadline (owedIn q))
      case [ d | d <- dues, maybe True (d <) until' ] of
        -- a deadline that cannot be worked out is not seen to pass
        [] -> pure (q, sts, case unknown of
          why : _ | isNothing until' -> Stopped ("the WITHIN of a duty that is owed could not be worked out, so this does not say when it passes: " <> why)
          _ -> Settled)
        ds | room <= 0 || length sts >= stagesShown -> pure (q, sts, Endless)
           | otherwise -> do
              let d = minimum ds
                  ticks' = ticks <> [if dated then onDay (floor d + 1) else hypotheticalExpr (Tick (justPast dues d))]
              standWith k ticks' >>= \ case
                Left why -> pure (q, sts, Stopped why)
                Right q' -> do
                  s <- stageOf q' Passed (sinceOf sts) d Unsaid (movesFrom Passing q q')
                  -- a deadline that passing does nothing to would be tried for ever
                  if null s.moves then pure (q, sts, Settled) else again (room - 1) ticks' q' (s : sts)

  -- later than a deadline and earlier than any other: what follows the
  -- deadline counts from it, and may itself be due soon after
  justPast dues d = d + minimum (1 / 86400 : [ (d' - d) / 2 | d' <- dues, d' > d ])

  -- on a #TRACE that starts at a date every time is a date, so what passes a
  -- deadline is the day after it
  dated = isDatedStart tr.trStart
  onDay n = App emptyAnno TC.waitUntilRef [App emptyAnno TC.dateFromSerialRef [Lit emptyAnno (NumericLit emptyAnno (fromInteger n))]]

  standAt k = standWith k []
  -- the state after its first k events and these
  standWith k more = position rig0 {rigModule = inPlace directive rig0.rigModule} tr {trEvents = events, trDirective = directive} <&> \ case
    Nothing -> Left "?"
    Just p -> case p.posResult.result of
      Reduction (Reduced (MkNF v)) | contract v, p.posClockKnown -> Right p
      Reduction (Reduced (MkNF v)) | contract v -> Left "the time it starts at could not be worked out"
      Reduction o -> Left (oneSpace (prettyReductionOutcome o))
      _ -> Left "?"
   where
    events = take k tr.trEvents <> more
    directive = case tr.trDirective of
      Contract a c t _ -> Contract a c t events
      d -> d
  contract = \ case
    ValFulfilled -> True
    ValBreached _ -> True
    ValObligation {} -> True
    ValROp {} -> True
    _ -> False

  -- the module with this in the #TRACE's place, and no other directive
  inPlace d (MkModule a u top) = MkModule a u (inSection top)
   where
    inSection (MkSection a' n aka given ds) = MkSection a' n aka given (mapMaybe keep ds)
    keep = \ case
      Directive a' d' | d' == tr.trDirective -> Just (Directive a' d)
                      | otherwise -> Nothing
      Section a' s -> Just (Section a' (inSection s))
      x -> Just x

  stampOf p = p.posClock
  hasDeadline raw = case raw.roDue of Left Nothing -> False; _ -> True
  -- when its WITHIN is over. Before the first event that looks at it a duty has
  -- its WITHIN as written, which is worked out where the duty stands: it can
  -- name what the rule was given, or what an act was done with
  dueOf p raw = case raw.roDue of
    Left (Just (MkDeadline _ e Nothing)) -> within' raw.roEnv e <&> \ case
      Right (MkNF (ValNumber n)) -> Right (stampOf p + n)
      Right other -> Left ("it is " <> shown other)
      Left why -> Left why
    _ -> deadlineOf (closedIn rig0) p raw
  owedIn p = maybe [] liveObligations p.posResidual

  stageOf p cause since at way moves' = do
    moves <- moves'
    owing <- maybe (pure Nothing) (owingOf p) p.posResidual
    pure Stage {at = fromRational at, cause, since, moves, way, owing, standing = maybe Open standingOf p.posResidual}

  standingOf = \ case
    ValFulfilled -> IsFulfilled
    ValBreached r -> let blame = breachBlame r in
      IsBreached blame.provisional (nubOrd (map failureOf (toList (blameList blame))))
    _ -> Open
  failureOf = \ case
    MissedDeadline party act _ _
      | plainNF party -> Fault (Just (shown party)) Nothing
      | otherwise -> Fault (Just (maybe (shown party) (shown . partyOf . (.written)) (siteOf program (rangeOf act)))) Nothing
    DeclaredBreach party why _ -> Fault (shown <$> party) (textOf <$> why)
  textOf = \ case
    MkNF (ValString t) -> t
    nf -> shown nf

  owingOf :: Position -> Value NF -> IO (Maybe Owing)
  owingOf p = \ case
    ValROp _ op l r -> do
      parts <- catMaybes <$> traverse (either (const (pure Nothing)) (owingOf p)) [l, r]
      pure case (parts, op) of
        ([], _) -> Nothing
        ([one], _) -> Just one
        (_, ValRAnd) -> Just (EachOf (concatMap (\ case EachOf os -> os; o -> [o]) parts))
        (_, ValRUntil) -> Just (EachOf parts)
        (_, ValROr) -> Just (OneOf (concatMap (\ case OneOf os -> os; o -> [o]) parts))
    v | [raw] <- liveObligations v -> do
          due <- either (const Nothing) (Just . fromRational) <$> dueOf p raw
          party <- partyText raw
          (action, inputs) <- actNow raw
          let site = siteOf program (rangeOf raw.roAction)
          pure (Just (Owes Owed
            { site = maybe (-1) (.number) site, party, modal = modalText raw.roAction.modal, action, inputs
            , provided = shown <$> raw.roAction.provided
            , within = shown <$> (site >>= withinOf . (.written)), due }))
      | otherwise -> pure Nothing

  -- the act it asks for: an EXACTLY that names one is that act by now
  actNow raw = case raw.roAction.action of
    PatExpr _ e -> within' raw.roEnv e <&> \ case
      Right (MkNF (ValConstructor c as)) -> partsOf c as
      Right (MkNF (ValUnappliedConstructor c)) -> (nameOf c, [])
      _ -> actOf raw.roAction
    _ -> pure (actOf raw.roAction)

  -- the party it comes to, when that is a name or a text; else as written
  partyText raw = do
    let asWritten = maybe (either shown shown raw.roParty) (shown . partyOf . (.written)) (siteOf program (rangeOf raw.roAction))
    value <- case raw.roParty of
      Right v -> pure (Just (shown v, plain v))
      Left e -> either (const Nothing) (\ nf -> Just (shown nf, plainNF nf)) <$> within' raw.roEnv e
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
  within' env e = evalExprInEnvironment rig0.rigConfig rig0.rigEntityInfo rig0.rigModule docEnv env e

  happened = \ case
    Event _ ev -> case callOf ev.action of
      Just c ->
        let (action, values) = partsOf c.of' c.args
         in Happened
              { party = Just (shown ev.party), action
              , inputs = zipWith Input (inputNames c.of' <> repeat Nothing) values <> [ Input (Just (nameOf n)) (shown e) | (n, e) <- c.toSection ] }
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

  -- What each obligation made of what came between two states: of an event, or
  -- of a deadline that passed.
  movesFrom :: Between -> Position -> Position -> IO [Move]
  movesFrom between p p' = do
    act <- case between of
      AnEvent q e _ -> actDone q e
      Passing -> pure Nothing
    evalStateT (catMaybes <$> traverse (move act) (newSteps (map uncounted p.posSteps) (map uncounted p'.posSteps))) (Looks Map.empty (case between of AnEvent _ _ ms -> ms; Passing -> []))
   where
    before = case between of AnEvent q _ _ -> q; Passing -> p
    -- A step counts as one that was there before without the number of its
    -- obligation: that is the n-th entry into its place in the whole run, and
    -- where the run goes through one side of an ROR before the other, one more
    -- entry on the first side gives those of the second another number
    uncounted s = s {dsNorm = (\ k -> k {nkActivation = 0}) <$> s.dsNorm}

    move act s = case s.dsNorm >>= \ n -> siteOf program n.nkSite of
      Nothing -> pure Nothing
      Just site -> case s.dsOutcome of
        PartyMismatch -> looked site >> done site "passed" Nothing Unsaid mempty
        ActionMismatch -> looked site >> done site "passed" Nothing Unsaid mempty
        GuardFailed -> looked site >>= lift . theOne act site False >>= lift . testsOf act site >>= done site "refused" Nothing Unsaid
        Matched b -> do
          one <- looked site >>= lift . theOne act site True
          way <- lift (follows (binding act <$> one) b)
          lift (testsOf act site one) >>= done site "taken" (Just b) way
        Expired b d -> do
          way <- expired site d b
          pure (Just Move {site = site.number, did = "expired", to = Just (branch b), at = fromRational d, way, tests = mempty})
        _ -> pure Nothing
    done site did way' way tests = pure (Just Move {site = site.number, did, to = branch <$> way', at = fromRational (stampOf p'), way, tests})

    -- the obligations of one place in the file look at an event in the order
    -- they are owed in
    looked site = state \ l ->
      let i = Map.findWithDefault (0 :: Int) site.number l.seen in (i, l {seen = Map.insert site.number (i + 1) l.seen})
    owedAt site = [ r | r <- owedIn before, fmap (.number) (siteOf program (rangeOf r.roAction)) == Just site.number ]

    -- Of several obligations of one place the log does not say which this was,
    -- so it is the i-th, or another whose PROVIDED comes to what the log says.
    theOne act site passed' i = try (later <> earlier) <&> (<|> listToMaybe later)
     where
      (earlier, later) = splitAt i (owedAt site)
      try = \ case
        [] -> pure Nothing
        raw : more -> do
          whole <- maybe (pure (Just True)) (came raw (binding act raw)) raw.roAction.provided
          if whole == Just passed' then pure (Just raw) else try more

    -- what each box of its decision graph came to
    testsOf act site one = case (act, site.drawn, one) of
      (Just _, Just (_, leaves), Just raw) | isJust raw.roAction.provided -> IntMap.mapMaybe id <$> traverse (came raw (binding act raw)) leaves
      _ -> pure mempty

    came raw (_, bound) = holds raw.roEnv . knowing bound
    knowing bound = if null bound then id else LetIn emptyAnno bound

    -- an obligation, with what its act's names stand for
    binding act raw = (raw, case (act, raw.roAction.action) of
      (Just (c, as), PatApp _ c' ps) | getUnique c == getUnique c' -> concat (zipWith binds ps as)
      _ -> [])
    binds pat a = case (pat, a) of
      (PatVar _ n, e) -> [standsFor n e]
      (PatApp _ c ps, App _ c' as) | getUnique c == getUnique c' -> concat (zipWith binds ps as)
      _ -> []

    -- how what follows an obligation starts
    follows one b = case one of
      Just (raw, bound) | Just e <- next raw b -> wayFrom before raw.roEnv (knowing bound) e
      _ -> pure Unsaid
    next raw = \ case
      Step.ToHence -> Just raw.roHence
      Step.ToLest -> raw.roLest
      Step.ToBreach -> Nothing

    -- an event says again which deadlines had passed: that was worked out when
    -- they did
    expired site d b = case between of
      Passing -> do
        i <- looked site
        due <- lift (filterM (fmap (== Right d) . dueOf before) (owedAt site))
        lift (follows ((, []) <$> listToMaybe (drop i due)) b)
      AnEvent {} -> state \ l ->
        case break (\ m -> m.site == site.number && m.did == "expired" && m.at == fromRational d) l.between of
          (ms, m : more) -> (m.way, l {between = ms <> more})
          _ -> (Unsaid, l)

  -- how a contract starts that stands in this environment
  wayFrom p env around = wayOf program number (holds there . around)
   where
    there = env <> foldMap (.roEnv) (take 1 (owedIn p)) <> docEnv
    number e = within' there (around e) <&> \ case
      Right (MkNF (ValNumber n)) -> Just (round n)
      _ -> Nothing

  holds env e = within' env e <&> \ case
    Right (MkNF (ValUnappliedConstructor r)) -> truth r
    Right (MkNF (ValConstructor r [])) -> truth r
    _ -> Nothing
  truth r | getUnique r == TC.trueUnique = Just True
          | getUnique r == TC.falseUnique = Just False
          | otherwise = Nothing

  -- The act of an event, its inputs worked out: in the file's own environment,
  -- with what is built in (TRUE, say), which an obligation's has.
  actDone before = \ case
    Event _ ev -> within' (foldr ((<>) . (.roEnv)) docEnv (take 1 (owedIn before))) ev.action >>= either (const (pure Nothing)) reifyNF <&> \ case
      Just (App _ c as) -> Just (c, as)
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

-- | Why there is no tree, in a sentence.
data NotDrawn
  = Unread Text
    -- ^ the file no longer has the rule, or the @#TRACE@, or it has an error
    -- there: it may be half typed, and nothing is said of the contract
  | Refused Text
    -- ^ the contract has a form that the tree does not show, and which

-- | The duty tree a request asks for.
dutyTree :: EvalConfig -> VersionedTextDocumentIdentifier -> Loaded -> DutyTreeParams -> IO (Either NotDrawn DutyTree)
dutyTree evalConfig version loaded params = case (named, asked) of
  (Just r, _) -> answer (Just r) (tracesOfRule r)
  (Nothing, Just t) | isNothing params.rule -> case ruleOf (snd t) of
    Just r -> answer (Just r) (tracesOfRule r)
    Nothing -> answer Nothing [t]
  _ -> pure (Left (Unread (fromMaybe "the file no longer has this rule" broken)))
 where
  tc = loaded.checked
  program = rulesRead version tc
  -- by their place among all the file has, those left out for an error included,
  -- which is how the code lens counts them
  places = Map.fromList [ (r, i) | (i, t) <- zip [0 ..] (tracesOf loaded.written.module'), Just r <- [rangeOf t.trDirective] ]
  numbered = [ (i, t) | t <- tracesOf tc.module', Just i <- [rangeOf t.trDirective >>= \ r -> Map.lookup r places] ]
  asked = params.trace >>= \ i -> find ((== i) . fst) numbered

  -- a rule of this file, else of one it imports, which a @#TRACE@ here runs
  named = params.rule >>= \ n ->
    let called' = filter ((== oneSpace n) . nameOf . nameIn)
        nearest = listToMaybe . sortOn distance . called'
     in nearest (foldTopLevelDecides (: []) tc.module') <|> listToMaybe (called' (mapMaybe (ruleOf . snd) (toList asked))) <|> nearest (map snd (Map.elems program.rules))
  distance d = case (params.line, lineOf d) of
    (Just a, Just b) -> abs (a - b)
    _ -> 0
  lineOf d = (.start.line) <$> rangeOf d
  nameIn (MkDecide _ _ (MkAppForm _ n _ _) _) = n

  -- what the file says of one that is left out
  broken = listToMaybe
    [ o.why
    | o <- loaded.leftOut
    , case params.rule of
        Just n -> oneSpace o.name == bare (oneSpace n)
        Nothing -> isJust o.range && (o.range >>= \ r -> Map.lookup r places) == params.trace ]
  bare n = if "`" `Text.isPrefixOf` n then n else "`" <> n <> "`"

  ruleOf tr = callOf tr.trContract >>= \ c -> snd <$> Map.lookup (getUnique c.of') program.rules
  uniqueOf = getUnique . nameIn
  tracesOfRule r = [ t | t@(_, tr) <- numbered, fmap uniqueOf (ruleOf tr) == Just (uniqueOf r) ]

  answer mrule own = case unshownInRule program.reach mrule (snd <$> chosen) <|> (unshownInTrace program.reach . snd =<< chosen) of
    Just sentence -> pure (Left (Refused sentence))
    Nothing -> Right <$> drawn mrule own chosen
   where
    chosen = find ((== params.trace) . Just . fst) own

  drawn mrule own chosen = do
    let rig = MkRig {rigConfig = evalConfig, rigEntityInfo = tc.entityInfo, rigEnv = loaded.importEnv, rigModule = tc.module'}
        contract = maybe (Lit emptyAnno (StringLit emptyAnno "")) (.trContract) (snd <$> chosen)
    run <- traverse (uncurry (runOf program rig)) chosen
    zone <- zoneOf rig tc.module'
    pure DutyTree
      { rule = nameOf . nameIn <$> mrule
      , title = case mrule of
          Just r@(MkDecide _ _ form _) -> fromMaybe (nameOf (nameIn r)) (decideHead form)
          Nothing -> shown contract
      , line = maybe (chosen >>= lineOfTrace . snd) lineOf mrule
      , file = mrule >>= rangeOf >>= elsewhere program
      , clock = Clock {kind = clockKind program (snd <$> chosen), zone}
      , root = case mrule of
          Just r@(MkDecide _ _ _ b) -> treeOf program (Just r) (chosen >>= callOf . (.trContract) . snd) b
          Nothing -> treeOf program Nothing Nothing contract
      , traces = [ TraceRef {index = i, line = lineOfTrace t} | (i, t) <- own ]
      , run
      }
  lineOfTrace t = (.start.line) <$> rangeOf t.trDirective

  -- a zone's name is a text, or a name for one: of a library's, or the file's
  zoneOf rig (MkModule _ _ top) = case zones top of
    [] -> pure Nothing
    Lit _ (StringLit _ z) : _ -> pure (Just z)
    e : _ -> do
      env <- moduleEnvironment rig.rigConfig rig.rigEntityInfo rig.rigEnv rig.rigModule
      evalExprInEnvironment rig.rigConfig rig.rigEntityInfo rig.rigModule env env e <&> \ case
        Right (MkNF (ValString z)) -> Just z
        _ -> Nothing
  zones (MkSection _ _ _ _ ds) = concatMap (\ case Timezone _ z -> [z]; Section _ s -> zones s; _ -> []) ds
