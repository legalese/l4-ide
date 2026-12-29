-- | @l4 explore --by NAME [--goal P]@: what one party can bring about, read
-- off the graph the explorer drew. The game itself is "L4.Lts.Explore.Cure";
-- this module turns a 'Graph' into it and the answer into words.
--
-- The party's acts are the act edges whose actor is NAME, matched as @--fair@
-- matches (a party, an act's constructor, or the first words of a
-- constructor's name); the output says which labels it took, because a name
-- that matches too much would be wrong without a sign. Every other act edge is
-- another's. The clock's move is the single earliest deadline at a state (the
-- tick edge marked @first@), one at a time.
--
-- The goal is @unblamed@ (NAME is never named by a breach's verdict), @fulfilled@
-- (nobody ever is in breach), or a boolean decision of the module, which the
-- party reaches or the verdict does not name it (ruling C on NL6): the goal
-- holds, or there is a breach and the verdict, the earliest breach deciding
-- and a tie blaming all, does not name NAME. A play that ends with no breach
-- and without the goal is not a win. The verdict is the evaluator's own, kept in
-- the state ('snVerdict').
--
-- What is not settled is not guessed. A state whose verdict is provisional is
-- counted both ways, so is a decisive failure that names nobody, so is a state
-- that is cut short or names a norm the explorer cannot draw ('snUnread'); the
-- answer there is @unknown@.
module L4.Lts.Explore.By
  ( ByGoal (..)
  , ByResult (..)
  , byGraph
  , byLines
  , byJson
  , byUnsettled
  , byNamesNoAct
  , className
  ) where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Base.Text as Text
import Base.Text (textShow)
import Data.Char (isSpace)
import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))

import L4.Lts.Explore
import L4.Lts.Explore.Cure
import L4.Lts.Explore.Emit.Model (actorIs)
import L4.Lts.Marking (BlameEntry (..))
import L4.Print (prettyLayout)
import L4.Syntax (Event (..), Expr (..))

-- | What the party is after.
data ByGoal
  = GoalUnblamed
    -- ^ never named by a breach's verdict
  | GoalFulfilled
    -- ^ nobody ever in breach
  | GoalProp !Text !(Map Int (Either Text Bool))
    -- ^ a boolean decision of the module, with what the checker labelled each state

-- | How an answer reads: for what is said about what it turns on.
data GoalKind = KindUnblamed | KindFulfilled | KindProp
  deriving stock (Eq)

data ByResult = MkByResult
  { brName      :: !Text
  , brLabels    :: ![Text]
    -- ^ the act labels taken to be the party's
  , brGoal      :: !Text
  , brAssumed   :: !Bool
    -- ^ the goal was not asked for (@unblamed@ by default; the spec calls the choice assumed, not ruled)
  , brClass     :: !Class
    -- ^ at the outset
  , brRests     :: !Bool
    -- ^ the answer rests on another's breach: without the breach it would be less
  , brClasses   :: !(Map Int Class)
  , brOpen      :: !Int
    -- ^ states the answer could not read
  , brWhy       :: ![Text]
    -- ^ what the graph holds that an unsettled answer can turn on
  , brHasActs   :: !Bool
    -- ^ the graph has some act edge, whoever's: a name that takes none of them is then a typo
  , brNamedBlamed :: !Bool
    -- ^ some breach in the graph names the party: a party that has no act of its own is still one
  , brGoalKind  :: !GoalKind
    -- ^ how the answer reads, for what is said about it
  , brComplete  :: !Bool
    -- ^ the graph is complete: nothing refused, nothing untried, the frontier exhausted
  }

-- | The party's answer on a graph.
byGraph :: Text -> Maybe ByGoal -> Graph -> ByResult
byGraph name mGoal g = MkByResult
  { brName = name
  , brLabels = labels
  , brGoal = goalText
  , brAssumed = isNothing mGoal
  , brClass = Map.findWithDefault Unknown 0 classes
  , brRests = rests
  , brClasses = classes
  , brOpen = Set.size game.gmOpen
  , brWhy = [ "a breach that names nobody, so no party is blamed for it" | usesVerdict, any namesNobody (Map.elems breached) ]
           <> [ "a verdict that may still grow while something is open" | usesVerdict, any (.bvProvisional) (Map.elems breached) ]
           <> [ textShow (Set.size unlabelled) <> " state(s) where the goal could not be worked out" | not (Set.null unlabelled) ]
           <> [ textShow (Set.size game.gmOpen) <> " state(s) with moves the explorer did not draw" <> (if null untriedWhat then "" else " (" <> Text.intercalate "; " (take 4 untriedWhat) <> (if length untriedWhat > 4 then "; …" else "") <> ")") | not (Set.null game.gmOpen) ]
           <> [ "an act of the party's that can be repeated with no deadline passing in between" | usesCycles, not (Set.null game.gmMineSelf) || hasMineCycle ]
  , brHasActs = not (null acts)
  , brNamedBlamed = any (\ v -> any matchesName (catMaybes [ e.beParty | e <- v.bvFailures ])) (Map.elems breached)
  , brGoalKind = case goal of { GoalUnblamed -> KindUnblamed; GoalFulfilled -> KindFulfilled; GoalProp _ _ -> KindProp }
  , brComplete = coverageComplete g.gCoverage
  }
  where
    goal = fromMaybe GoalUnblamed mGoal
    -- what the reading of the answer depends on
    usesVerdict = case goal of { GoalFulfilled -> False; _ -> True }
    usesCycles = case goal of { GoalProp _ _ -> False; _ -> True }
    -- the states where the goal decision gave no answer: read neither way, so open
    unlabelled = case goal of
      GoalProp _ ls -> Set.fromList [ i | (i, Left _) <- Map.toList ls ]
      _ -> Set.empty
    bare = unquoteName name
    goalText = case goal of
      GoalUnblamed -> "unblamed"
      GoalFulfilled -> "fulfilled"
      GoalProp p _ -> p
    -- an act edge is the party's when its actor is the name
    mine t = case Map.lookup (key t) g.gEdgeEvents of
      Just (Event _ ev) -> actorIs bare ev || Text.strip (prettyLayout ev.party) `elem` [name, bare]
      _ -> False
    key t = (t.tnFrom, t.tnLabel, t.tnTo)
    firstTick t = case Map.lookup (key t) g.gEdgeInfo of
      Just ti@TickInfo {} -> ti.eiFirst
      _ -> False
    acts = [ t | t <- g.gTransitions, t.tnKind == EdgeAct ]
    myActs = [ t | t <- acts, mine t ]
    labels = Set.toList (Set.fromList [ t.tnLabel | t <- myActs ])
    ticks = [ t | t <- g.gTransitions, t.tnKind == EdgeTick, firstTick t ]
    edgesOf ts = Map.fromListWith Set.union [ (t.tnFrom, Set.singleton t.tnTo) | t <- ts, t.tnFrom /= t.tnTo ]
    selfOf ts = Set.fromList [ t.tnFrom | t <- ts, t.tnFrom == t.tnTo ]
    othersActs = [ t | t <- acts, not (mine t) ]
    -- a state has a move when it has an act or a deadline's tick. The tick that settles a provisional breach
    -- (legalese/l4-ide#1503) is neither: the game's clock moves are deadlines, so that edge is not one of them,
    -- and a state is open as it was before the edge was drawn
    moves = Set.fromList [ t.tnFrom | t <- acts <> [ t | t <- g.gTransitions, t.tnKind == EdgeTick, isDeadlineTick t ] ]
    isDeadlineTick t = case Map.lookup (key t) g.gEdgeInfo of
      Just TickInfo {} -> True
      _ -> False
    game = MkGame
      { gmStates = [ s.snId | s <- g.gStates ]
      , gmMine = edgesOf myActs
      , gmOthers = edgesOf othersActs
      , gmTick = edgesOf ticks
      , gmMineSelf = selfOf myActs
      , gmTickSelf = selfOf ticks
      , gmOpen = if not (null openAll) then Set.fromList (map (.snId) g.gStates) else Set.fromList
          [ s.snId | s <- g.gStates
          , not (null s.snUnread) || Map.member s.snId openAt || Set.member s.snId unlabelled
            || (not s.snTerminal && not (Set.member s.snId moves)) ]
      }
    (openAt, openAll) = openStates g
    untriedWhat = nubOrd (openAll <> concat (Map.elems openAt))
    hasMineCycle = any (\ c -> Set.size c > 1) (components game.gmStates (\ i -> Map.findWithDefault Set.empty i game.gmMine))
    -- the failures that decide a breach, by party; a decisive failure that names nobody is a Nothing
    decisive v = [ e.beParty | (i, e) <- zip [0 :: Int ..] v.bvFailures, i `elem` v.bvDecisive ]
    -- a breach names the party by the party's layout (backticks and all); it is the party when it is the head name
    -- (or the whole layout, which names one party of a constructor that builds several: Person OF Ann)
    matchesName txt = layoutHead txt == bare || Text.strip txt `elem` [name, bare]
    namesParty v = any matchesName (catMaybes (decisive v))
    namesNobody v = any isNothing (decisive v)
    breached = Map.fromList [ (s.snId, v) | s <- g.gStates, Just v <- [s.snVerdict] ]
    -- a breach is counted against the party where it names it; a decisive failure
    -- that names nobody and a provisional verdict are each counted both ways
    named nobodyNames provisionalNames v =
      namesParty v || (nobodyNames && namesNobody v) || (provisionalNames && v.bvProvisional)
    variants = [ (a, b) | a <- [False, True], b <- [False, True] ]
    badSet f = Set.fromList [ i | (i, v) <- Map.toList breached, f v ]
    unblamed = combine
      [ classify game (Safe (badSet (named a b))) | (a, b) <- variants ]
    fulfilled = classify game (Safe (Set.fromList (Map.keys breached)))
    -- the goal reached, or a breach whose verdict does not name the party
    reaching holds useBreach = combine
      [ classify game (Reach (holds <> (if useBreach then won a b else Set.empty))) | (a, b) <- variants ]
    won a b = Set.fromList
      [ i | (i, v) <- Map.toList breached, not (namesParty v), not (a && namesNobody v), not (b && v.bvProvisional) ]
    classes = case goal of
      GoalUnblamed -> unblamed
      GoalFulfilled -> fulfilled
      GoalProp _ ls -> reaching (Set.fromList [ i | (i, Right True) <- Map.toList ls ]) True
    -- a win that the clause for a breach gives and the goal alone does not
    rests = case goal of
      GoalUnblamed -> stronger unblamed fulfilled
      GoalFulfilled -> False
      GoalProp _ ls -> stronger classes (reaching (Set.fromList [ i | (i, Right True) <- Map.toList ls ]) False)
    stronger full alone = Map.findWithDefault Unknown 0 full == Unilateral
                          && Map.findWithDefault Unknown 0 alone /= Unilateral

-- | The name is a typo: it takes no act of any graph although some graph has acts,
-- the graphs are complete (a graph cut short may leave out every act of a real
-- party), and no breach names it (a party with no act of its own, a guarantor,
-- is still a party). A graph with no act at all (nothing can happen there, as
-- after the last deadline) says nothing about the name.
byNamesNoAct :: [ByResult] -> Bool
byNamesNoAct rs = any (.brHasActs) rs && all (null . (.brLabels)) rs && all (.brComplete) rs && not (any (.brNamedBlamed) rs)

-- | A name as @--fair@ takes it: the backticks that a party is written in are no part of it.
unquoteName :: Text -> Text
unquoteName t = fromMaybe t (Text.stripPrefix "`" t >>= Text.stripSuffix "`")

-- | The head name of a party as the evaluator lays it out: what is in its backticks,
-- or the first word.
layoutHead :: Text -> Text
layoutHead t = case Text.stripPrefix "`" t of
  Just r -> Text.takeWhile (/= '`') r
  Nothing -> Text.takeWhile (\ c -> not (isSpace c) && c /= '(') t

-- | The party's answer at the outset is not settled.
byUnsettled :: ByResult -> Bool
byUnsettled r = r.brClass == Unknown

-- | The class as the output says it, and what it means in the model.
className :: Class -> (Text, Text)
className = \ case
  Unilateral -> ("UNILATERAL", "can make sure of it, whatever the others do, in the model")
  NeedsCooperation -> ("NEEDS COOPERATION", "can reach it only if the others let it happen, in the model")
  OutOfReach -> ("OUT OF REACH", "cannot reach it, whoever moves, in the model")
  Unknown -> ("unknown", "is not settled on the graph drawn")

-- | The text printed under a graph.
byLines :: ByResult -> [Text]
byLines r =
  [ "By " <> r.brName <> ", goal: " <> r.brGoal <> (if r.brAssumed then ", the default; use --goal to ask about another" else "") <> ":"
  , "  " <> word <> ": " <> r.brName <> " " <> meaning
  ]
  <> [ "  The win rests on another's breach in some of the others' plays: they can end this in a breach that is not " <> r.brName <> "'s" <> (if r.brGoalKind == KindProp then ", and the goal then does not hold." else ", and " <> r.brName <> " is unblamed all the same.") | r.brRests ]
  <> [ "  The acts taken as " <> r.brName <> "'s: " <> Text.intercalate "; " r.brLabels | not (null r.brLabels) ]
  <> [ "  No act was taken as " <> r.brName <> "'s: nothing in the graph is done by that name" <> (if r.brComplete then "." else ", and the graph is not complete.") | null r.brLabels, r.brHasActs ]
  <> [ "  The graph has no act left in it, so none of " <> r.brName <> "'s is." | not r.brHasActs ]
  <> [ "  The graph is not complete (see the coverage line), but no route this answer rests on passes through a state that is open." | not r.brComplete, r.brClass /= Unknown ]
  <> [ "  Not settled: the graph has " <> Text.intercalate "; " r.brWhy <> ", and the answer turns on it." | r.brClass == Unknown, not (null r.brWhy) ]
  where (word, meaning) = className r.brClass

-- | The answer as a JSON value, for the graph's object.
byJson :: ByResult -> Aeson.Value
byJson r = Aeson.object
  [ "party" .= r.brName
  , "goal" .= r.brGoal
  , "goalAssumed" .= r.brAssumed
  , "class" .= fst (className r.brClass)
  , "restsOnAnothersBreach" .= r.brRests
  , "actsTakenAsTheirs" .= r.brLabels
  , "openStates" .= r.brOpen
  , "notSettledBecause" .= (if r.brClass == Unknown then r.brWhy else [])
  , "graphComplete" .= r.brComplete
  ]
