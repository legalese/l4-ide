{-# LANGUAGE MultiWayIf #-}
-- | Write what an @#ASSERT@ or a condition says as SMT-LIB2, for @l4 prove@
-- and @l4 coverage@.
--
-- == Every rule can be written
--
-- @BOOLEAN@ is @Bool@ and @NUMBER@ is @Real@, which is faithful rather than
-- approximate because an L4 number is an exact rational. A record, an
-- enumeration, a @LIST@ and a @MAYBE@ is an SMT datatype, a @DATE@ the whole
-- number @DATE_SERIAL@ gives it, and a @STRING@ its place in the order of
-- strings ("L4.Prove.Types"). @MODULO@ is floor-modulo and @ROUND@ is banker's
-- rounding, because those are the evaluator's conventions.
--
-- The day, the month and the year of a date are three more whole numbers, held
-- to it by the calendar ("L4.Prove.Calendar"), and dates are compared, and
-- counted from one another, by those where that is what is known of them. A
-- @TIME@ is its seconds since midnight, and a @DATETIME@ a number of days. The
-- time that it is, where none is given, is an input like the others: @NOW@, with
-- @TODAY@ and @CURRENTTIME@ read off it as the clocks of the file's time zone
-- show them.
--
-- What has no such counterpart (a square root, joining text, an obligation) does
-- not stop the lowering. It is an /unknown/ ('gap'): a
-- constant that may have any value, and may raise unless it is known not to
-- ('textFunction'), kept with the reason. That can only give the solver more
-- ways to break an assertion, never fewer. So
-- an assertion that holds whatever the unknowns are is proved, and one that
-- may not is reported with every unknown it depends on, all at once.
--
-- == One line for each value
--
-- A rule is written out where it is called, over the values it is called
-- with, and each value it works out is a named constant of the script. The
-- script has no functions of its own but the calendar's, and no bound names,
-- so a rule passed as an argument, a local function and a @GIVEN … YIELD@ need
-- nothing special: they are the text of a rule and the names around it
-- ('Closure'). A call with values it was called with before is not written
-- again, and a value that nothing in the question reads is left out.
--
-- What is known is worked out here ("L4.Prove.Fold"): a condition over known
-- values picks its branch, and a value built by a constructor is kept as one
-- ('Con'), so that reading a field of it is that field, and walking along a
-- list the file writes out ends where the list does.
--
-- == Recursion
--
-- A rule that calls itself is written out again at each step, as often as the
-- depth the caller gives. A step counts only when a condition the solver has
-- to decide led to it, so a count over known numbers is never cut short.
-- Past the depth the call is an unknown that evaluation may not get past
-- ('withinSymbol'), and the question is asked twice: is there a value of the
-- inputs that never goes so deep and breaks the assertion, and is there one
-- that goes deeper at all ('Within', 'Anywhere')? A script too large to
-- write is written again at half the depth.
--
-- What is asked for every list has a better answer where there is one: it
-- holds for the empty list, and adding an item never breaks it
-- ('lowerInductions').
--
-- == Definedness
--
-- L4 raises where SMT-LIB is total (@x / 0@ is just some real to a solver), so
-- every term carries what evaluating it comes to ('Ends'): whether it gives a
-- value. @AND@, @OR@ and @IMPLIES@ short-circuit left to right, and
-- the definedness of each follows that order. L4 is lazy, so what is passed to
-- a rule matters only where the rule reads it. The goal is that the assertion
-- is defined and holds, so a point at which it RAISES is a counterexample
-- too. A @REFUSE@ gives no value either, but it is an answer the rules mean to
-- give, so it is told apart from a raise ('answersSymbol'), and nothing that
-- comes after it can raise.
--
-- A value built where it is read needs only the part that is read to be
-- defined, as in L4. Once two values are joined into one the solver chooses
-- between (a @LIST@ from one of two branches), the whole is read as raising
-- when any part would ('obCautious'), so the solver may then report a
-- counterexample that is none. It cannot miss one.
module L4.Prove.Lower
  ( -- * The program and its types
    module L4.Prove.Types
    -- * Questions
  , FreeVar (..)
  , CtorDef (..)
  , Gap (..)
  , Obligation (..)
  , Input (..)
  , typesOfInputs
  , Goal (..)
  , defaultDepth
  , maxDepth
  , lowerObligation
  , Search (..)
  , obligationScript
  , obBounded
  , withoutOrder
  , lowerLoosely
  , neverHolds
  , lowerWithoutRules
  , callsRules
  , lowerRefusal
  , Induction (..)
  , lowerInductions
  , AtomSpace (..)
  , Meeting (..)
  , lowerAtoms
  , lowerAtomsLoosely
  , MissingDay (..)
  , Counted (..)
  , lowerMissingDay
  , inPlainValues
  , inOtherValues
  , clockParts
  , goalSymbol
  , definedSymbol
  , withinSymbol
  , endsSymbol
  , answersSymbol
  ) where

import Base
import Control.Applicative ((<|>))
import Data.Functor ((<&>))
import Data.Ord (Down (..))
import Data.IntMap.Strict (IntMap)
import qualified Data.IntMap.Strict as IntMap
import qualified Data.Map.Lazy as MapLazy
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import Data.Ratio (numerator, denominator)
import qualified Data.Time as Time
import qualified Data.Time.Zones as TZ

import L4.Annotation (emptyAnno, rangeOf)
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Prove.Calendar
import L4.Prove.Fold
import L4.Prove.Smt
import L4.Print (tryLoadTZPure)
import L4.Utils.Calendar (formatDateIso)
import L4.Prove.Total (Answers (..), Functions (..), answersOf, textFunctions)
import L4.Prove.Types
import L4.Syntax
import L4.TypeCheck.Types (CheckEntity (..))
import qualified L4.TypeCheck.Environment as TC

----------------------------------------------------------------------------
-- What an obligation is
----------------------------------------------------------------------------

-- | An input of the question: an @ASSUME@ the assertion reads, or a rule's
-- parameter.
data FreeVar = FreeVar
  { fvUnique :: !Unique
  , fvName   :: !Text
  , fvSort   :: !Sort
  , fvSymbol :: !Text
  , fvWhere  :: !Text
    -- ^ what is said after the name to tell this input from another of the
    -- same name: empty where no other has it ('toldApart')
  }
  deriving stock (Eq, Show)

data CtorDef = CtorDef
  { cdResolved  :: !Resolved
  , cdSymbol    :: !Text
  , cdFields    :: ![Sort]
  , cdSelectors :: ![Text]
  , cdNames     :: ![Maybe Resolved]
    -- ^ the fields' names, where they have one
  }
  deriving stock (Eq, Show)

-- | Something the solver is told nothing about.
data Gap = Gap
  { gapWhat :: !Text
    -- ^ what it is, as the subject of a sentence
  , gapAt   :: !(Maybe SrcRange)
  , gapRule :: !Text
    -- ^ the rule that has it; none where they are too large to write out
  , gapDeep :: !Bool
    -- ^ a call past the depth, which a greater depth would write out
  , gapEnds :: !Bool
    -- ^ ... of a rule that gives a value whatever it is given, such as one that
    -- walks to the end of a list: only which value is not known
  }
  deriving stock (Eq, Ord, Show)

data Obligation = Obligation
  { obPreamble  :: ![SExpr]
    -- ^ everything the script declares, the goal and its definedness included
  , obOrder     :: ![SExpr]
    -- ^ ... among it what follows from the rest: the order of the dates
  , obFree      :: ![FreeVar]
  , obDatatypes :: !(Map Sort [CtorDef])
  , obZone      :: !(Maybe Text)
    -- ^ the time zone of a moment that names none ('clocksOf')
  , obUnread    :: !(Set Unique)
    -- ^ the fields of the inputs that nothing in the question reads
  , obIgnored   :: ![(Text, Text)]
    -- ^ those of them of a type nothing is known of, with that type
  , obGaps      :: ![Gap]
    -- ^ every unknown the question depends on
  , obDepth     :: !Int
    -- ^ the depth recursion was written out to
  , obDeep      :: !Bool
    -- ^ some value of the inputs may go past the depth
  , obPast      :: !(Set Text)
    -- ^ ... as which of 'withinSymbol' and 'endsSymbol'
  , obRefuses   :: !Bool
    -- ^ the question reaches a @REFUSE@, which is no answer to it
  , obCautious  :: !Bool
    -- ^ some definedness is read cautiously (a value built with a part that
    -- may raise, read as raising whole)
  , obNonLinear :: !(Maybe Text)
    -- ^ the first product of two non-constant terms, if any, so that a
    -- solver's @unknown@ can be reported with its likely reason
  , obLiterals  :: ![Rational]
    -- ^ every number the rules write, for the sample points
  , obDates     :: ![Integer]
    -- ^ every date they write, by its serial number
  , obTexts     :: ![Text]
    -- ^ every string they write, in order: the first is at 1, the second at 2
  , obTextOrder :: !Bool
    -- ^ strings are put in order, and not only told apart
  , obReached   :: !(Set Unique)
    -- ^ every DECIDE the obligation writes out
  }

-- | Is the question one a solver can answer only within limits: where
-- recursion stops at the depth, and where the rules answer?
obBounded :: Obligation -> Bool
obBounded ob = ob.obDeep || ob.obRefuses

-- | The same question without what follows from the rest of it. That mostly
-- helps to show that there is no solution, and can be in the way of finding one.
withoutOrder :: Obligation -> Obligation
withoutOrder ob = ob { obPreamble = filter (`Set.notMember` Set.fromList ob.obOrder) ob.obPreamble }

-- | The symbols the script defines for the goal and its definedness, so the
-- caller can read them back from @get-value@. They start @l4.@, which no
-- user symbol does ('userSymbol' always puts @l4_@ or a longer prefix first).
goalSymbol, definedSymbol :: Text
goalSymbol    = "|l4.goal|"
definedSymbol = "|l4.defined|"

-- | May evaluation go past the depth, may it where it is known to come to an
-- end there ('gapEnds'), and may it go past a @REFUSE@? Each is
-- what stands for the definedness of the terms it is about: false, the
-- assertion is defined only where none of them is reached.
withinSymbol, endsSymbol, answersSymbol :: Text
withinSymbol  = "|l4.deeper|"
endsSymbol    = "|l4.longer|"
answersSymbol = "|l4.refused|"

-- | What a question asks of the values of its inputs.
data Search
  = Anywhere
    -- ^ a value at which the assertion does not hold, or is not known to
  | Within
    -- ^ a value at which it does not hold, though evaluation stays within the
    -- depth and the rules answer
  | FalseWithin
    -- ^ ... at which it is FALSE there
  deriving stock (Eq, Show)

obligationScript :: Search -> Obligation -> [SExpr]
obligationScript search ob =
  ob.obPreamble
    <> [ SList [Atom "assert", Atom endsSymbol] | search == Anywhere, reads' endsSymbol ]
    <> [ SList [Atom "assert", broken]
       , SList [Atom "check-sat"]
       , modelOf ob
       ]
 where
  goal = Atom goalSymbol
  def = Atom definedSymbol
  broken = case search of
    Anywhere -> SList [Atom "not", SList [Atom "and", def, goal]]
    Within -> SList [ Atom "or", isFalse, sAnd (limitsOf ob <> [SList [Atom "not", def]]) ]
    FalseWithin -> isFalse
  isFalse = sAnd (map sNot (limitsOf ob) <> [def, SList [Atom "not", goal]])
  reads' symbol = Set.member symbol ob.obPast

-- | The symbols that are all false where evaluation stays within the depth and
-- the rules answer.
limitsOf :: Obligation -> [SExpr]
limitsOf ob = [ Atom symbol | symbol <- [withinSymbol, endsSymbol], Set.member symbol ob.obPast ] <> [ Atom answersSymbol | ob.obRefuses ]

----------------------------------------------------------------------------
-- The lowering monad
----------------------------------------------------------------------------

-- | A lowered value.
data Term
  = Val !SExpr !Ends !Sort
    -- ^ a value the solver has to work out: what it is, and whether
    -- evaluating it, all the way down, gives one
  | Con !Int !Ends !Resolved ![Term]
    -- ^ a value built by this constructor: which building of it (0 for one
    -- with no fields), whether evaluation gets as far as the constructor, and
    -- its fields
  | Clo !Ends !Closure
  | Unk !Int !Ends
    -- ^ nothing is known of it, not even its sort: which unknown, and whether
    -- it gives a value
  | Stop !Ends
    -- ^ evaluation ends here: a raise, or a REFUSE

-- | What evaluating something comes to.
data Ends = Ends
  { gives  :: !SExpr
    -- ^ whether it gives a value: 'answersSymbol' at a REFUSE, and
    -- 'withinSymbol' past the depth
  , goesOn :: !SExpr
    -- ^ whether evaluation may go on after it: not where it is sure to have
    -- come to a REFUSE
  }
  deriving stock (Eq, Ord)

-- | One after the other: what comes after a REFUSE is never evaluated.
instance Semigroup Ends where
  a <> b = mconcat [a, b]

instance Monoid Ends where
  mempty = Ends tru tru
  mconcat es = Ends (sAnd (zipWith sImplies reachedBy (map (.gives) es))) (sAnd (map (.goesOn) es))
   where reachedBy = scanl (\on e -> sAnd [on, e.goesOn]) tru es

-- | It gives a value where this holds, and raises elsewhere.
raisesUnless :: SExpr -> Ends
raisesUnless c = Ends c tru

-- | It gives a value for sure, or raises for sure.
always, never :: Ends
always = mempty
never = raisesUnless fls

-- | Evaluation comes to a REFUSE.
refuses :: Ends
refuses = Ends (Atom answersSymbol) fls

-- | What something comes to that is evaluated only where this holds.
onlyIf :: SExpr -> Ends -> Ends
onlyIf c e = Ends (sImplies c e.gives) (sImplies c e.goesOn)

-- | What one of two comes to, by a condition.
eitherEnd :: SExpr -> Ends -> Ends -> Ends
eitherEnd c a b = Ends (sIte c a.gives b.gives) (sIte c a.goesOn b.goesOn)

-- | A rule as a value: its text, and what the names in it stand for.
data Closure = Closure
  { clId     :: !(Int, Unique)
    -- ^ which one: the group of definitions it is in, and its name there
  , clName   :: !Text
  , clOwner  :: !(Set Unique)
    -- ^ the rules passed to the call it is defined in, so that two uses of one
    -- library loop are two recursions
  , clParams :: ![Unique]
  , clBody   :: Expr Resolved
  , clEnv    :: Map Unique Bound
    -- ^ lazy, as 'Later' is: a group of local definitions refers to itself
  }

-- | What a name means inside the term being lowered.
data Bound
  = Now !Term
  | Later (Int, Unique) (Set Unique) Text (Map Unique Bound) (Expr Resolved)
    -- ^ a WHERE or LET definition, lowered where it is first read. The map is
    -- LAZY on purpose: it is the group itself, tied in a knot.

data Ctx = Ctx
  { cxLocals :: !(Map Unique Bound)
  , cxActive :: !(Map (Unique, Set Unique) (Int, Int))
    -- ^ the rules being written out around this term: how deep each is, and at
    -- which 'cxLevel' it was entered
  , cxLevel  :: !Int
    -- ^ how many conditions the solver has to decide lead here
  , cxFrames :: !Int
  , cxOwner  :: !(Set Unique)
  , cxRule   :: !Text
  }

-- | One or more names of the script, and the commands that give them meaning.
data Entry = Entry ![Text] ![SExpr]

data LState = LState
  { lsNext      :: !Int
  , lsSteps     :: !Int
  , lsSpent     :: !Bool                      -- the work allowance ran out
  , lsRecursed  :: !Bool                      -- some rule was entered again
  , lsSymbols   :: !(Map (Unique, [Sort]) Text)
  , lsSpellings :: !(Map Text Int)
  , lsTypes     :: !(Map Sort [CtorDef])
  , lsTypeOrder :: ![(Sort, Text)]            -- newest first
  , lsDefs      :: ![Entry]                     -- newest first
  , lsShared    :: !(Map SExpr SExpr)         -- what a name was given to → the name
  , lsForced    :: !(Map (Int, Unique) (Maybe (Loosened, Term)))
    -- ^ the local definitions already lowered; 'Nothing' while it is being done
  , lsCalls     :: !(Map ((Int, Unique), [TermKey]) (Loosened, (Int, Term)))
    -- ^ the calls already written out, with the depth each was made at
  , lsGroups    :: !(Map (Unique, [TermKey]) Int)
    -- ^ the local definitions met before, by what they read from around them
    -- ('StepByStep' only)
  , lsFree      :: ![FreeVar]                 -- newest first
  , lsGaps      :: !(IntMap Gap)
  , lsGapOf     :: !(Map Text Int)            -- a constant that stands for an unknown → which
  , lsGiven     :: !(IntMap (Set Text, Set Sort))
    -- ^ what each unknown was worked out from: the names it reads, and the
    -- types of the values it was given whole. None of it is in the script.
  , lsRanges    :: !(Map Text Range)
    -- ^ between what the whole numbers with a name lie, where that is known
  , lsCounted   :: !(Map SExpr (SExpr, Integer))
    -- ^ a name given to a whole number that is so many more than another
  , lsApart     :: !(Map SExpr [(SExpr, SExpr)])
    -- ^ ... that is another and this
  , lsParts     :: !(Map SExpr Dated)
    -- ^ the dates whose day, month and year are already known
  , lsAnchors   :: ![(SExpr, Integer, Dated)]
    -- ^ ... those of them that are not known from another a fixed number of days
    -- away, newest first: each is so many days after this
  , lsLocal     :: !(Map SExpr (SExpr, SExpr))
    -- ^ the date and the time of day of a moment, where they are known
  , lsZones     :: !(Map Text (SExpr -> SExpr, SExpr -> SExpr))
    -- ^ how far a time zone is ahead of UTC, of a moment and of what its clocks show
  , lsDated     :: ![(SExpr, SExpr)]
    -- ^ the dates that were turned into text, and the text of each
  , lsDays      :: !(Set SExpr)
    -- ^ the days of the month of the dates that were read
  , lsEither    :: !(Map SExpr [SExpr])
    -- ^ the values between which a whole number with a name is chosen
  , lsMissing   :: !(Set Counted)
    -- ^ how the rules count a day that a month does not have, where they may
    -- come to one
  , lsWhole     :: !(Set Sort)                -- the datatypes compared as a whole
  , lsTexts     :: !(Map Text SExpr)
  , lsTextOrder :: !Bool
  , lsNumbers   :: !(Set Rational)
  , lsDates     :: !(Set Integer)
  , lsReached   :: !(Set Unique)
  , lsNonLinear :: !(Maybe Text)
  , lsCautious  :: !Bool
  , lsAnswers   :: !Bool                      -- see 'answersOf'
  , lsLoosely   :: !Bool                      -- see 'loosely'
  , lsLoosened  :: !Loosened
  }

-- | Whether something was read more loosely than L4 has it ('loosely').
type Loosened = Bool

emptyState :: LState
emptyState = LState
  { lsNext = 0, lsSteps = 0, lsSpent = False, lsRecursed = False
  , lsSymbols = Map.empty, lsSpellings = Map.empty, lsTypes = Map.empty, lsTypeOrder = []
  , lsDefs = [], lsShared = Map.empty, lsForced = Map.empty, lsCalls = Map.empty, lsGroups = Map.empty
  , lsFree = [], lsGaps = IntMap.empty, lsGapOf = Map.empty, lsGiven = IntMap.empty
  , lsRanges = Map.empty, lsCounted = Map.empty, lsApart = Map.empty, lsParts = Map.empty, lsAnchors = [], lsLocal = Map.empty, lsZones = Map.empty, lsDated = [], lsDays = Set.empty, lsEither = Map.empty, lsMissing = Set.empty
  , lsWhole = Set.empty, lsTexts = Map.empty, lsTextOrder = False, lsNumbers = Set.empty, lsDates = Set.empty
  , lsReached = Set.empty, lsNonLinear = Nothing, lsCautious = False, lsAnswers = False, lsLoosely = False, lsLoosened = False }

type L = State LState

-- | The program, and how deep to write out recursion.
data Env = MkEnv
  { enProve :: !ProveEnv
  , enDepth :: !Int
  , enCalls :: !Calls
  , enAnswers :: Bool -> Unique -> Bool
    -- ^ whether a rule gives a value whatever values it is given, and whether a
    -- rule may be among them; worked out for those it is asked of
  }

newEnv :: ProveEnv -> Int -> Calls -> Env
newEnv penv depth calls = MkEnv penv depth calls \rules u ->
  Map.findWithDefault False u (if rules then withRules else withNone)
 where
  withNone = known NoFunction
  withRules = known Answering
  known functions = MapLazy.map (\(MkDecide _ _ (MkAppForm _ _ ps _) b) -> answersOf penv functions (map getUnique ps) b == Always) penv.peDecides

-- | What a call of a rule is written as.
data Calls
  = WrittenOut
    -- ^ the rule's text, and past the depth an unknown that evaluation may not
    -- get past
  | StepByStep
    -- ^ ... and past the depth an unknown of its own, the same for each call
    -- with the same values, as 'lowerInductions' needs
  | AnyAnswer
    -- ^ an unknown: whatever the rule may answer
  deriving stock (Eq)

-- | A term as far as a call needs it to know that it had it before.
data TermKey = KVal !SExpr !Ends | KCon !Int !Unique !Ends | KFun !(Int, Unique) !Ends | KUnk !Int !Ends | KStop !Ends
  deriving stock (Eq, Ord)

termKey :: Term -> TermKey
termKey = \case
  Val v d _ -> KVal v d
  Con i h c _ -> KCon i (getUnique c) h
  Clo d c -> KFun c.clId d
  Unk i d -> KUnk i d
  Stop d -> KStop d

-- | How deep recursion is written out unless the caller says otherwise: 20
-- entries of a list, or 20 steps of a count. A list rule is answered in about
-- a tenth of a second at 20, and at 40 (z3 4.16.0, measured 2026-12-28); what
-- grows is a rule that calls itself twice, and that is halved ('lowerWithin').
defaultDepth :: Int
defaultDepth = 20

-- | The most a caller may ask for.
maxDepth :: Int
maxDepth = 1000

-- | The most work one obligation may take to write down, in expressions
-- lowered; the most atoms its script may hold; and how many calls may be
-- inside one another, whether or not a condition led to them. They keep a
-- question from filling the memory or outlasting its timeout, which bounds
-- the solver and not the writing.
maxSteps, maxAtoms, maxFrames :: Int
maxSteps = 400000
maxAtoms = 4000000
maxFrames = 2000

fresh :: L Int
fresh = do
  n <- gets ((+ 1) . (.lsNext))
  modify' \st -> st { lsNext = n }
  pure n

define :: Entry -> L ()
define d = modify' \st -> st { lsDefs = d : st.lsDefs }

-- | A constant with no meaning given.
declare :: Text -> Text -> L SExpr
declare name ty = do
  define (Entry [name] [SList [Atom "declare-const", Atom name, Atom ty]])
  pure (Atom name)

-- | Read what an expression comes to so that it gives a value wherever it does
-- in L4, and perhaps elsewhere. Otherwise a value built with a part that may
-- raise is taken to raise whole ('lsCautious'), and gives a value only where it
-- does in L4: what is shown of it holds. What is taken to hold already is to be
-- read this way, or more would be taken than was shown.
--
-- What was worked out under it is not used again after it.
loosely :: L a -> L a
loosely act = do
  modify' \st -> st { lsLoosely = True }
  x <- act
  modify' \st -> st { lsLoosely = False, lsLoosened = False
                    , lsForced = Map.filter (maybe True (not . fst)) st.lsForced, lsCalls = Map.filter (not . fst) st.lsCalls }
  pure x

-- | Work something out, and say whether any of it was read loosely.
noting :: L a -> L (Loosened, a)
noting act = do
  before <- gets (.lsLoosened)
  modify' \st -> st { lsLoosened = False }
  x <- act
  here <- gets (.lsLoosened)
  wasLoose (before || here)
  pure (here, x)

wasLoose :: Loosened -> L ()
wasLoose l = modify' \st -> st { lsLoosened = l || st.lsLoosened }

-- | Give a term a name, so that it can be used more than once and is written
-- once. A name, a constant and one step away from a name stay as they are.
share :: Text -> Text -> SExpr -> L SExpr
share hint ty e0 = gets (`shorter` e0) >>= \e -> if
  | small e -> pure e
  | ty == "Real", Just i <- intView e -> toReal <$> share hint "Int" i
  -- 'floorInt' is to see what is divided, and what is added to: a quotient
  -- keeps its shape where the divisor is a positive whole constant, or what is
  -- divided is whole and the divisor a constant
  | ty == "Real", SList [Atom "/", a, k] <- e, isJust (positive k) || isConstant k && isJust (intView a) -> (\a' -> SList [Atom "/", a', k]) <$> share hint "Real" a
  | ty == "Real", SList [Atom op, a, b] <- e, op == "+" || op == "-", isJust (intView a) /= isJust (intView b) ->
      (\a' b' -> SList [Atom op, a', b']) <$> share hint "Real" a <*> share hint "Real" b
  | otherwise -> gets (Map.lookup e . (.lsShared)) >>= \case
      Just name -> pure name
      Nothing -> do
        n <- fresh
        let sym = "|l4." <> escapeName hint <> "." <> Text.pack (show n) <> "|"
        define (Entry [sym] [SList [Atom "define-fun", Atom sym, SList [], Atom ty, e]])
        modify' \st -> st { lsShared = Map.insert e (Atom sym) st.lsShared }
        when (ty == "Int") $ learn sym e
        pure (Atom sym)
 where
  small = \case
    Atom _ -> True
    SList [Atom _, Atom _] -> True
    x -> isConstant x

-- | Keep what is known of a whole number that was given a name.
learn :: Text -> SExpr -> L ()
learn sym e = do
  st <- get
  let counted = countedFrom st e
      by (a, b) = second (intOffset b) (countedFrom st a)
      apart = case e of
        SList [Atom "ite", c, a, b] | (from, k) <- countedFrom st a, (from', k') <- countedFrom st b, from == from' -> [(from, sIte c (intLit k) (intLit k'))]
        SList [Atom "+", a, b] -> [by (a, b), by (b, a)]
        SList [Atom "-", a, b] -> [by (a, SList [Atom "-", intLit 0, b])]
        _ -> []
  put st { lsRanges = maybe id (Map.insert sym) (rangeIn st e) st.lsRanges
         , lsEither = case eitherOf st e of { [_] -> st.lsEither; es -> Map.insert name es st.lsEither }
         , lsCounted = if snd counted /= 0 then Map.insert name counted st.lsCounted else st.lsCounted
         , lsApart = if snd counted == 0 && not (null apart) then Map.insert name apart st.lsApart else st.lsApart }
 where
  name = Atom sym

-- | The values between which conditions choose.
eitherOf :: LState -> SExpr -> [SExpr]
eitherOf st e = case e of
  SList [Atom "ite", _, a, b] -> nubOrd (eitherOf st a <> eitherOf st b)
  _ -> Map.findWithDefault [e] e st.lsEither

rangeIn :: LState -> SExpr -> Maybe Range
rangeIn st e = lengthRange e <|> rangeOfInt (`Map.lookup` st.lsRanges) e

-- | A term written shorter by what is known of the names it reads.
shorter :: LState -> SExpr -> SExpr
shorter st e = case e of
  SList [Atom op, a, _] | op == "+" || op == "-", (from, k) <- countedFrom st e, from /= a -> intOffset from k
  _ -> byRange difference e
 where
  difference = \case
    SList [Atom "-", a, b] | (from, k) <- countedFrom st a, (from', k') <- countedFrom st b, from == from' -> Just (k - k', k - k')
    x -> rangeIn st x

-- | What a whole number is so many more than, through the names given.
countedFrom :: LState -> SExpr -> (SExpr, Integer)
countedFrom st e = maybe (a, k) (second (+ k)) (Map.lookup a st.lsCounted)
 where (a, k) = intOffsetOf e

-- | Name what a term holds, before it is used in more than one place. The
-- fields of a value built here were named when it was built.
settle :: Env -> Text -> Term -> L Term
settle env hint = \case
  Val v d s -> do
    ty <- sortText env s
    v' <- share hint ty v
    d' <- ends d
    pure (Val v' d' s)
  Con i h c fs -> (\h' -> Con i h' c fs) <$> ends h
  Clo d c -> (`Clo` c) <$> ends d
  Unk i d -> Unk i <$> ends d
  Stop d -> Stop <$> ends d
 where
  ends (Ends d on) = Ends <$> share (hint <> "?") "Bool" d <*> share (hint <> " goes on?") "Bool" on

----------------------------------------------------------------------------
-- Unknowns
----------------------------------------------------------------------------

-- | Something the solver is told nothing about: any value, or none.
gap :: Ctx -> Maybe SrcRange -> Text -> L Term
gap = gapOver []

-- | ... worked out from these.
gapOver :: [Term] -> Ctx -> Maybe SrcRange -> Text -> L Term
gapOver ts cx at what = newGap ts (Gap what at cx.cxRule False False) >>= anything

newGap :: [Term] -> Gap -> L Int
newGap ts g = do
  i <- fresh
  modify' \st -> st { lsGaps = IntMap.insert i g st.lsGaps, lsGiven = IntMap.insert i (foldMap (readBy st) ts) st.lsGiven }
  pure i
 where
  readBy st = \case
    Val v d t -> (symbolsIn v, Set.fromList [ t | SData _ _ <- [t] ]) <> ends d
    Con _ h _ fs -> ends h <> foldMap (readBy st) fs
    Clo d _ -> ends d
    Unk i d -> ends d <> IntMap.findWithDefault mempty i st.lsGiven
    Stop d -> ends d
  ends d = (symbolsIn d.gives <> symbolsIn d.goesOn, mempty)

anything :: Int -> L Term
anything i = Unk i <$> mayGive i

-- | An unknown may give a value, or raise. What is worked out from a call past
-- the depth is past it too, and is not said to raise. In what is known to give a
-- value, it gives one.
mayGive :: Int -> L Ends
mayGive i = gets (.lsAnswers) >>= \case
  True -> pure always
  False -> gets (IntMap.lookup i . (.lsGaps)) >>= \case
    Just g | g.gapDeep -> pure (raisesUnless (Atom (if g.gapEnds then endsSymbol else withinSymbol)))
           | g.gapEnds -> pure always
    _ -> raisesUnless <$> unknownConst i "Bool" "gives"

-- | A constant that stands for the unknown.
unknownConst :: Int -> Text -> Text -> L SExpr
unknownConst i ty what = do
  let name = "|l4.unknown." <> Text.pack (show i) <> "." <> what <> "|"
  known <- gets (Map.member name . (.lsGapOf))
  if known then pure (Atom name) else do
    modify' \st -> st { lsGapOf = Map.insert name i st.lsGapOf }
    declare name ty

-- | The unknown as a value of this sort.
unknownAt :: Env -> Int -> Sort -> L SExpr
unknownAt env i srt = do
  ty <- sortText env srt
  unknownConst i ty (escapeName (sortName env.enProve srt))

-- | Another unknown, for the same reason: a part of it, or what a rule makes
-- of it.
partOf :: Int -> Ends -> L Term
partOf i d = (`Unk` d) <$> child i []

child :: Int -> [Term] -> L Int
child i ts = gets (IntMap.lookup i . (.lsGaps)) >>= maybe (pure i) (newGap (Unk i always : ts))

-- | What reading an unknown gives, together with these: anything, or nothing.
fromUnknown :: Int -> [Term] -> L Term
fromUnknown i ts = child i ts >>= anything

-- | ... where the reading may raise though the unknown has a value.
fromUnknownAtRisk :: Int -> [Term] -> L Term
fromUnknownAtRisk i ts = do
  j <- child i ts
  modify' \st -> st { lsGaps = IntMap.adjust (\g -> g { gapEnds = False }) j st.lsGaps }
  anything j

-- | A call past the depth.
deeper :: Env -> Ctx -> Closure -> [Term] -> Maybe SrcRange -> L Term
deeper env cx clo args at =
  newGap [] (Gap ("`" <> clo.clName <> "`") at cx.cxRule (env.enCalls /= StepByStep) ends) >>= anything
 where
  ends = all (given (2 :: Int)) args && env.enAnswers (not (all plain args)) (snd clo.clId)
  -- a value that is there, or a rule that gives one, whatever it is given: this
  -- far, a rule that is given rules
  given fuel = \case
    Clo d c -> d == always && fuel > 0
      && answersOf env.enProve (if null others && all (plain . snd) around then NoFunction else Answering) (c.clParams <> map fst around) c.clBody == Always
     where
      around = [ (u, t) | u <- nubOrd (map getUnique (toList c.clBody)), Just (Now t) <- [Map.lookup u c.clEnv], given (fuel - 1) t ]
      others = drop 1 (filter (not . plain) args)
    t -> defined t == always
  -- no rule is in it
  plain = \case
    Clo {} -> False
    Con _ _ _ fs -> all plain fs
    _ -> True

----------------------------------------------------------------------------
-- Symbols and sorts
----------------------------------------------------------------------------

-- | The one symbol a definition has in this script, at these parameters. Two
-- different ones with one spelling (a shadowed name, the same name in two
-- modules) get @#2@, @#3@ … after the second, so the script never conflates
-- them.
symbolFor :: Text -> (Unique, [Sort]) -> Text -> L Text
symbolFor = symbolWith escapeName "#"

-- | A constructor's symbol, which is always a simple symbol inside its bars,
-- so that its tester can name it bare ('constructorTester'): the name is
-- spelled by 'simpleName', and a second constructor of one spelling (the same
-- choice name in two types) gets @_2@, @_3@ … instead of @#2@. Where a
-- character's spelling begins in 'simpleName''s output, @_@ is followed by
-- @_@ or @u@, never by a digit, so the suffix cannot be read as part of a
-- name and cannot collide with one.
constructorSymbolFor :: (Unique, [Sort]) -> Text -> L Text
constructorSymbolFor = symbolWith simpleName "_" "l4C_"

symbolWith :: (Text -> Text) -> Text -> Text -> (Unique, [Sort]) -> Text -> L Text
symbolWith spell sep prefix key name = gets (Map.lookup key . (.lsSymbols)) >>= \case
  Just s -> pure s
  Nothing -> do
    let spelling = prefix <> name
    n <- gets ((+ 1) . Map.findWithDefault 0 spelling . (.lsSpellings))
    let s = "|" <> prefix <> spell name <> (if n == 1 then "" else sep <> Text.pack (show n)) <> "|"
    modify' \st -> st { lsSymbols = Map.insert key s st.lsSymbols
                      , lsSpellings = Map.insert spelling n st.lsSpellings }
    pure s

-- | A sort as the script names it.
sortText :: Env -> Sort -> L Text
sortText env srt = case srt of
  SBool    -> pure "Bool"
  SReal    -> pure "Real"
  SDate    -> pure "Int"
  SText    -> pure "Real"
  SOther _ -> pure "Real"
  SData u ss -> do
    _ <- ctorsOf env srt
    symbolFor "l4T_" (u, ss) (sortName env.enProve srt)

-- | The constructors of a datatype, which its first use declares.
ctorsOf :: Env -> Sort -> L [CtorDef]
ctorsOf env srt = case srt of
  SData u ss -> gets (Map.lookup srt . (.lsTypes)) >>= \case
    Just cds -> pure cds
    Nothing -> do
      ty <- symbolFor "l4T_" (u, ss) (sortName env.enProve srt)
      cds <- for (ctorsOfSort env.enProve srt) \(c, fs) -> do
        csym <- constructorSymbolFor (getUnique c, ss) (nameOf c)
        -- one symbol for each field of each constructor: two constructors of
        -- one type may share a field's name, and so may two types of one name
        -- that come from two modules
        fsyms <- for (zip [1 :: Int ..] fs) \(i, (mf, _)) -> case mf of
          Just f -> symbolWith escapeName "#" ("l4F_" <> escapeName (sortName env.enProve srt) <> "#") (getUnique f, ss) (nameOf f)
          -- a field with no name of its own, as an item of a list, is told
          -- apart by the symbol of its type
          Nothing -> pure ("|l4F_" <> Text.dropEnd 1 (Text.drop 5 ty) <> "#" <> escapeName (nameOf c) <> "#" <> Text.pack (show i) <> "|")
        pure (CtorDef c csym (map snd fs) fsyms (map fst fs))
      modify' \st -> st { lsTypes = Map.insert srt cds st.lsTypes, lsTypeOrder = (srt, ty) : st.lsTypeOrder }
      pure cds
  _ -> pure []

----------------------------------------------------------------------------
-- Terms
----------------------------------------------------------------------------

-- | Whether evaluating a term, all the way down, gives a value.
defined :: Term -> Ends
defined = \case
  Val _ d _ -> d
  Con _ h _ fs -> mconcat (h : map defined fs)
  Clo d _ -> d
  Unk _ d -> d
  Stop d -> d

-- | Change whether evaluation gets as far as the term's own constructor.
reached :: (Ends -> Ends) -> Term -> Term
reached f = \case
  Val v d s -> Val v (f d) s
  Con i h c fs -> Con i (f h) c fs
  Clo d c -> Clo (f d) c
  Unk i d -> Unk i (f d)
  Stop d -> Stop (f d)

-- | A term that is read only after this gave a value.
after :: Ends -> Term -> Term
after d = reached (d <>)

number :: SExpr -> Ends -> Term
number v d = Val v d SReal

truth :: SExpr -> Ends -> Term
truth v d = Val v d SBool

-- | What is known of a term's sort: a hole stands for what it holds no value
-- of.
sortOfTerm :: Env -> Term -> Sort
sortOfTerm env = \case
  Val _ _ s -> s
  Con _ _ c fs | Just (tyU, _) <- Map.lookup (getUnique c) env.enProve.peCtors
               , Just (Choices _ ps cs) <- Map.lookup tyU env.enProve.peTypes ->
    let params = Set.fromList ps
        tys = concat [ map snd fields | (c', fields) <- cs, getUnique c' == getUnique c ]
        bound | null ps = Map.empty
              | otherwise = Map.unionsWith joinSort (zipWith (bindParams params) tys (map (sortOfTerm env) fs))
     in SData tyU [ Map.findWithDefault hole p bound | p <- ps ]
  Con {} -> hole
  Clo {} -> SOther "FUNCTION"
  Unk {} -> hole
  Stop {} -> hole

-- | A term as the solver holds it, at a sort: its value, and whether it has
-- one. A value built with a part that may raise is read as raising whole. It
-- may be read without that part, so a REFUSE there does not end evaluation: what
-- comes after the value may still raise.
asSort :: Env -> Ctx -> Sort -> Term -> L (SExpr, Ends)
asSort env cx want t = case t of
  Val v d s
    | s == want -> pure (v, d)
    | otherwise -> mismatch
  Con _ h c fs -> do
    cds <- ctorsOf env want
    case [ cd | cd <- cds, getUnique cd.cdResolved == getUnique c, length cd.cdFields == length fs ] of
      cd : _ -> do
        parts <- zipWithM (asSort env cx) cd.cdFields fs
        let value = sApp cd.cdSymbol (map fst parts)
        gets (.lsLoosely) >>= \loose -> if
          | all ((== always) . snd) parts -> pure (value, h)
          | loose -> (value, h) <$ wasLoose True
          | otherwise -> do
              modify' \st -> st { lsCautious = True }
              pure (value, h <> raisesUnless (sAnd (map ((.gives) . snd) parts)))
      [] -> mismatch
  Clo d _ -> do
    i <- newGap [t] (Gap "a rule held as a value" Nothing cx.cxRule False False)
    (, d) <$> unknownAt env i want
  Unk i d -> (, d) <$> unknownAt env i want
  -- nothing reads the value where evaluation ended: 1, so that dividing by it
  -- does not raise on its own account
  Stop d -> (, d) <$> case want of
    SBool -> pure tru
    SReal -> pure (realLit 1)
    SDate -> pure (intLit 1)
    SText -> pure (realLit 1)
    SOther _ -> pure (realLit 1)
    SData _ _ -> do
      ty <- sortText env want
      let none = Atom ("|l4.none." <> Text.drop 1 ty)
      gets (Map.lookup none . (.lsShared)) >>= \case
        Just v -> pure v
        Nothing -> do
          modify' \st -> st { lsShared = Map.insert none none st.lsShared }
          declare (renderSExpr none) ty
 where
  mismatch = do
    i <- newGap [t] (Gap "a value whose type could not be worked out" Nothing cx.cxRule False False)
    (,) <$> unknownAt env i want <*> mayGive i

-- | One of two terms, by a condition the solver has to decide.
merge :: Env -> Ctx -> SExpr -> Term -> Term -> L Term
merge env cx c a b
  | c == tru = pure a
  | c == fls = pure b
  | termKey a == termKey b = pure a
  | otherwise = case (a, b) of
      (Stop d, Stop e) -> pure (Stop (eitherEnd c d e))
      (Stop d, _) -> pure (reached (eitherEnd c d) b)
      (_, Stop e) -> pure (reached (\d -> eitherEnd c d e) a)
      (Con _ h k fs, Con _ i l gs) | getUnique k == getUnique l, length fs == length gs -> do
        hs <- for (zip fs gs) \(x, y) -> merge env cx c x y >>= settle env (nameOf k)
        n <- fresh
        pure (Con n (eitherEnd c h i) k hs)
      (Clo d f, Clo e g) | f.clId == g.clId -> pure (Clo (eitherEnd c d e) f)
      (Clo {}, _) -> chosenFunction
      (_, Clo {}) -> chosenFunction
      (Unk i d, Unk j e) -> do
        -- of the two, the one that may more often raise
        gaps <- gets (.lsGaps)
        let sure k = maybe (False, False) (\g -> (g.gapEnds, g.gapDeep)) (IntMap.lookup k gaps)
        partOf (if sure i > sure j then j else i) (eitherEnd c d e)
      _ -> do
        let srt = joinSort (sortOfTerm env a) (sortOfTerm env b)
        (v, d) <- asSort env cx srt a
        (w, e) <- asSort env cx srt b
        pure (Val (sIte c v w) (eitherEnd c d e) srt)
 where
  chosenFunction = gap cx Nothing "a choice between two rules held as values"

----------------------------------------------------------------------------
-- Expressions
----------------------------------------------------------------------------

lowerExpr :: Env -> Ctx -> Expr Resolved -> L Term
lowerExpr env cx e = do
  steps <- gets (.lsSteps)
  if steps < maxSteps
    then modify' (\st -> st { lsSteps = steps + 1 }) >> lowerNode env cx e
    else do
      modify' \st -> st { lsSpent = True }
      -- another unknown each time: two places that are left out are not the same
      newGap [] (Gap "the rules it reads" Nothing "" False False) >>= anything

-- | A term lowered where one condition more, or none, has been decided.
under :: SExpr -> Ctx -> Ctx
under c cx | c == tru || c == fls = cx
           | otherwise = cx { cxLevel = cx.cxLevel + 1 }

lowerNode :: Env -> Ctx -> Expr Resolved -> L Term
lowerNode env cx expr = case expr of
  And _ a b -> do
    (va, da) <- bool cx a
    if va == fls then pure (truth fls da) else do
      (vb, db) <- bool (under va cx) b
      v <- twice db va
      pure (truth (sAnd [v, vb]) (da <> onlyIf v db))
  Or _ a b -> do
    (va, da) <- bool cx a
    if va == tru then pure (truth tru da) else do
      (vb, db) <- bool (under va cx) b
      v <- twice db va
      pure (truth (sOr [v, vb]) (da <> onlyIf (sNot v) db))
  Implies _ a b -> do
    (va, da) <- bool cx a
    if va == fls then pure (truth tru da) else do
      (vb, db) <- bool (under va cx) b
      v <- twice db va
      pure (truth (sImplies v vb) (da <> onlyIf v db))
  Not _ a -> do
    (v, d) <- bool cx a
    pure (truth (sNot v) d)
  Equals _ a b -> do
    ta <- operand a; tb <- operand b
    uncurry truth <$> equals env cx (rangeOf expr) ta tb
  Leq _ a b -> comparison "<=" a b
  Geq _ a b -> comparison ">=" a b
  Lt  _ a b -> comparison "<" a b
  Gt  _ a b -> comparison ">" a b
  Plus      _ a b -> arithmetic "+" a b
  Minus     _ a b -> arithmetic "-" a b
  Times     _ a b -> arithmetic "*" a b
  DividedBy _ a b -> arithmetic "/" a b
  Modulo    _ a b -> arithmetic "mod" a b
  Percent _ a -> do
    (v, d) <- real a
    pure (number (sDivide v (realLit 100)) d)
  Lit _ (NumericLit _ r) -> do
    modify' \st -> st { lsNumbers = Set.insert r st.lsNumbers }
    pure (number (realLit r) always)
  Lit _ (StringLit _ t) -> textLiteral t
  -- statute text kept beside the logic: the identity of the connective it sits
  -- in, as the evaluator reads it
  Inert _ _ ctx -> pure (truth (case ctx of InertCtxOr -> fls; _ -> tru) always)
  IfThenElse _ c t e -> choose c (\k -> lowerExpr env k t) (\k -> lowerExpr env k e)
  MultiWayIf _ guards dflt -> branches cx guards
   where
    branches k = \case
      [] -> lowerExpr env k dflt
      MkGuardedExpr _ c e : more -> chooseIn k c (\j -> lowerExpr env j e) (\j -> branches j more)
  Consider _ scrut arms -> do
    t <- lowerExpr env cx scrut >>= settle env "subject"
    considerArms env cx t arms
  Where _ body locals -> withLocals locals body
  LetIn _ locals body -> withLocals locals body
  Proj _ e f -> do
    t <- lowerExpr env cx e
    project env cx (rangeOf expr) t f
  Lam _ (MkGivenSig _ givens) body -> do
    let params = [ getUnique r | MkOptionallyTypedName _ r _ _ <- givens ]
    n <- groupId env cx params [body]
    pure $ case params of
      -- a GIVEN with no names of its own is told apart by where it is entered
      p : _ -> Clo always (Closure (n, p) "a GIVEN … YIELD" cx.cxOwner params body cx.cxLocals)
      [] -> Stop never
  App _ r args -> application r args
  AppNamed _ r nargs (Just order)
    | all (>= 0) order, sort order == [0 .. length nargs - 1] ->
        application r [ e | (_, MkNamedExpr _ _ e) <- sortOn fst (zip order nargs) ]
  AppNamed _ r _ _ -> unknown ("`" <> nameOf r <> "` with named inputs in no known order")
  List _ es -> do
    ts <- traverse operand es
    foldrM (\x xs -> built TC.consRef [x, xs]) (Con 0 always TC.emptyRef []) ts
  Cons _ x xs -> do
    t <- operand x; ts <- operand xs
    built TC.consRef [t, ts]
  Refuse {} -> pure (Stop refuses)
  Concat _ es -> do
    ts <- traverse operand es
    -- no function has the unique of a type, so this one stands for joining
    textFunction env cx (rangeOf expr) TC.stringUnique "joining text" SText ts
  AsString _ e -> operand e >>= asText env cx (rangeOf expr)
  RAnd {}       -> regulative
  ROr {}        -> regulative
  Regulative {} -> regulative
  Event {}      -> regulative
  Breach {}     -> regulative
  Fetch {}      -> unknown "what FETCH reads from the web"
  Post {}       -> unknown "what POST gets back from the web"
  Env {}        -> unknown "what ENV reads from the computer it runs on"
  -- The checker resolves every phrase into calls.
  Phrase {}     -> unknown "a phrase the checker did not resolve"
  -- this branch's own constructs (a ledger or norm-log read, a RECORD, an
  -- update), which the analysis reads as a value it cannot tell anything about
  _             -> unknown "a construct this analysis does not read"
 where
  unknown = gap cx (rangeOf expr)
  regulative = unknown "an obligation (PARTY, MUST, MAY, SHANT, BREACH), which is not a value to compare,"
  bool k e = lowerExpr env k e >>= asSort env cx SBool
  real e = lowerExpr env cx e >>= asSort env cx SReal
  operand e = lowerExpr env cx e >>= settle env "value"
  comparison op a b = do
    ta <- operand a; tb <- operand b
    compareTerms env cx (rangeOf expr) op ta tb
  arithmetic op a b = do
    ta <- lowerExpr env cx a; tb <- lowerExpr env cx b
    calculate env cx op ta tb
  -- a condition written into a value and again into whether there is one
  twice d v = if d == always then pure v else share "condition" "Bool" v
  choose = chooseIn cx
  chooseIn k c yes no = do
    (vc, dc) <- bool k c
    v <- share "condition" "Bool" vc
    t <- if v == fls then pure (Stop never) else yes (under v k)
    e <- if v == tru then pure (Stop never) else no (under v k)
    after dc <$> merge env cx v t e

  -- A local is lowered where it is first read, once, and has a name from then
  -- on: a chain of locals, each built from the one before and used twice, is
  -- as long as it is written.
  withLocals locals body = do
    gid <- groupId env cx [ getUnique r | LocalDecide _ (MkDecide _ _ (MkAppForm _ r _ _) _) <- locals ] [ e | LocalDecide _ (MkDecide _ _ _ e) <- locals ]
    assumed <- sequence
      [ (getUnique r,) . Now <$> gap cx (rangeOf a) ("the ASSUME `" <> nameOf r <> "` inside a rule")
      | LocalAssume a (MkAssume _ _ (MkAppForm _ r _ _) _ _) <- locals ]
    let scope = MapLazy.union (MapLazy.fromList (assumed <> decided)) cx.cxLocals
        decided =
          [ (u, case ps of
              [] -> Later (gid, u) cx.cxOwner (nameOf r) scope e
              _ -> Now (Clo always (Closure (gid, u) (nameOf r) cx.cxOwner (map getUnique ps) e scope)))
          | LocalDecide _ (MkDecide _ _ (MkAppForm _ r ps _) e) <- locals, let u = getUnique r ]
    lowerExpr env cx { cxLocals = scope } body

  application r args
    | Just b <- Map.lookup u cx.cxLocals = do
        t <- meaning env cx b
        if null args then pure t else traverse operand args >>= apply env cx (rangeOf expr) t
    | u == TC.trueUnique, null args = pure (truth tru always)
    | u == TC.falseUnique, null args = pure (truth fls always)
    | Just a <- Map.lookup u env.enProve.peAssumes = assumption a args
    | Just (_, c) <- Map.lookup u env.enProve.peCtors = constructor c args
    | Map.member u env.enProve.peSels, [e] <- args = do
        t <- lowerExpr env cx e
        project env cx (rangeOf expr) t r
    | Just d <- Map.lookup u env.enProve.peDecides = do
        let clo = topLevel d
        -- (a section GIVEN among the parameters need not be given: see 'call')
        if null args && not (all (`Map.member` env.enProve.peAssumes) clo.clParams)
          then pure (Clo always clo)
          else traverse operand args >>= call env cx (rangeOf expr) clo
    | Just op <- lookup u connectives, [a, b] <- args = lowerExpr env cx (op emptyAnno a b)
    | u == TC.notUnique, [a] <- args = lowerExpr env cx (Not emptyAnno a)
    | otherwise = traverse operand args >>= builtin env cx (rangeOf expr) r
   where
    u = getUnique r

  connectives = [(TC.andUnique, And), (TC.orUnique, Or), (TC.impliesUnique, Implies)]

  constructor c args = do
    let arity = case Map.lookup (getUnique c) env.enProve.peCtors >>= \(t, _) -> Map.lookup t env.enProve.peTypes of
          Just (Choices _ _ cs) -> listToMaybe [ length fs | (c', fs) <- cs, getUnique c' == getUnique c ]
          _ -> Nothing
    if | arity == Just (length args) -> traverse operand args >>= built c
       | otherwise -> unknown ("`" <> nameOf c <> "` without all its fields")

  -- building a value never raises; reading a field raises only if that
  -- field's own expression does
  built c ts
    | null ts = pure (Con 0 always c [])
    | otherwise = fresh <&> \n -> Con n always c ts

  assumption (MkAssume ann (MkTypeSig _ (MkGivenSig _ givens) mGiveth) (MkAppForm _ r ps _) mty _) args
    | not (null ps && null args && null givens) = do
        ts <- traverse operand args
        congruent env (getUnique r) ts (gapOver ts cx (rangeOf ann) ("the ASSUME `" <> nameOf r <> "`, which takes inputs of its own,"))
    | otherwise = case mty <|> (giveth <$> mGiveth) <|> inferredType env (getUnique r) of
        Nothing -> congruent env (getUnique r) [] (gap cx (rangeOf ann) ("the ASSUME `" <> nameOf r <> "`, which has no type,"))
        Just ty -> do
          let srt = sortOf env.enProve Map.empty ty
          sym <- symbolFor "l4_" (getUnique r, []) (nameOf r)
          known <- gets (any ((== getUnique r) . (.fvUnique)) . (.lsFree))
          unless known $ freeVar env (getUnique r) (nameOf r) srt sym
          pure (Val (Atom sym) always srt)
  giveth (MkGivethSig _ ty) = ty

-- | What tells the rules defined at one place of the text apart from the same
-- ones entered another time. An induction has to know a call that it had
-- before, so there they are told apart by what they read from around them only.
groupId :: Env -> Ctx -> [Unique] -> [Expr Resolved] -> L Int
groupId env cx names bodies = case names of
  first' : _ | env.enCalls == StepByStep -> do
    let key = (first', [ k | u <- nubOrd (map getUnique (concatMap toList bodies)), Just k <- [captured <$> Map.lookup u cx.cxLocals] ])
    gets (Map.lookup key . (.lsGroups)) >>= \case
      Just n -> pure n
      Nothing -> do
        n <- fresh
        modify' \st -> st { lsGroups = Map.insert key n st.lsGroups }
        pure n
  _ -> fresh
 where
  captured = \case
    Now t -> termKey t
    Later k _ _ _ _ -> KFun k always

inferredType :: Env -> Unique -> Maybe (Type' Resolved)
inferredType env u = case Map.lookup u env.enProve.peEntities of
  Just (_, KnownTerm ty _) -> Just ty
  _ -> Nothing

freeVar :: Env -> Unique -> Text -> Sort -> Text -> L ()
freeVar env u name srt sym = do
  ty <- sortText env srt
  v <- declare sym ty
  -- before the day there is no leap second
  when (srt == SOther "TIME") do
    (m, s) <- clockOf v
    define (Entry [sym] [SList [Atom "assert", sOr [sCompare ">=" m (realLit 0), sCompare "<" s (realLit 60)]]])
  modify' \st -> st { lsFree = FreeVar u name srt sym "" : st.lsFree }

topLevel :: Decide Resolved -> Closure
topLevel (MkDecide _ _ (MkAppForm _ r ps _) body) =
  Closure (-1, getUnique r) (nameOf r) Set.empty (map getUnique ps) body Map.empty

-- | An unknown that is the same whenever it is asked for with the same values.
congruent :: Env -> Unique -> [Term] -> L Term -> L Term
congruent _ u ts make = do
  let key = ((-2, u), map termKey ts)
  gets (Map.lookup key . (.lsCalls)) >>= \case
    Just (loose, (_, t)) -> t <$ wasLoose loose
    Nothing -> do
      (loose, t) <- noting make
      modify' \st -> st { lsCalls = Map.insert key (loose, (0, t)) st.lsCalls }
      pure t

-- | What a function that never fails gives, where no solver can work it out:
-- any value of its sort, whenever its inputs have one.
textFunction :: Env -> Ctx -> Maybe SrcRange -> Unique -> Text -> Sort -> [Term] -> L Term
textFunction env cx at u what srt ts =
  after (foldMap defined ts) <$> congruent env u ts do
    i <- newGap ts (Gap what at cx.cxRule False False)
    v <- unknownAt env i srt
    pure (Val v always srt)

-- | A value as text. A record, a list or a choice has no text, and raises.
asText :: Env -> Ctx -> Maybe SrcRange -> Term -> L Term
asText env cx at t
  | srt == SText = pure t
  | Val v d SDate <- t, Just k <- readRational v = after d <$> textLiteral (formatDateIso (dayOfSerial (numerator k)))
  | Val v _ SDate <- t = do
      written <- worked
      -- different dates are different texts
      others <- gets (.lsDated)
      case written of
        Val w@(Atom name) _ _ | w `notElem` map snd others -> do
          define (Entry [name] [ SList [Atom "assert", SList [Atom "=", sEq v v', sEq w w']] | (v', w') <- others ])
          modify' \st -> st { lsDated = (v, w) : st.lsDated }
        _ -> pure ()
      pure written
  | srt `elem` [SBool, SReal] = worked
  | otherwise = congruent env TC.toStringUnique [t] (gapOver [t] cx at what)
 where
  srt = sortOfTerm env t
  worked = textFunction env cx at TC.toStringUnique what SText [t]
  what = "turning a value into text"

-- | What a name stands for.
meaning :: Env -> Ctx -> Bound -> L Term
meaning env cx = \case
  Now t -> pure t
  Later key owner name scope e -> gets (Map.lookup key . (.lsForced)) >>= \case
    Just (Just (loose, t)) -> t <$ wasLoose loose
    Just Nothing -> gap cx (rangeOf e) ("`" <> name <> "`, which is defined by way of itself,")
    Nothing -> do
      modify' \st -> st { lsForced = Map.insert key Nothing st.lsForced }
      (loose, t) <- noting (lowerExpr env cx { cxLocals = scope, cxOwner = owner } e >>= settle env name)
      modify' \st -> st { lsForced = Map.insert key (Just (loose, t)) st.lsForced }
      pure t

apply :: Env -> Ctx -> Maybe SrcRange -> Term -> [Term] -> L Term
apply env cx at t args = case t of
  Clo d clo -> after d <$> call env cx at clo args
  Unk i d -> after d <$> fromUnknownAtRisk i args
  Stop d -> pure (Stop d)
  _ -> gapOver (t : args) cx at "a rule that is one of the inputs"

-- | Write a rule out over these values.
call :: Env -> Ctx -> Maybe SrcRange -> Closure -> [Term] -> L Term
call env cx at clo args = do
  let key = (clo.clId, map termKey args)
      owner = clo.clOwner <> Set.unions [ Set.insert (snd c.clId) c.clOwner | Clo _ c <- args ]
      code = (snd clo.clId, owner)
      depth = case Map.lookup code cx.cxActive of
        Nothing -> 0
        Just (n, level) | cx.cxLevel > level -> n + 1
                        | otherwise -> n
      again = Map.member code cx.cxActive
      rule = if fst clo.clId == -1 then clo.clName else cx.cxRule
  known <- gets (Map.lookup key . (.lsCalls))
  when again $ modify' \st -> st { lsRecursed = True }
  if | Just (loose, (n, t)) <- known, n <= depth -> t <$ wasLoose loose
     -- A parameter that is an ASSUME is a section GIVEN, which the pass the
     -- evaluator runs made an input of the rule, and a call from another file
     -- does not give it. It is then left unbound, and read at the root.
     | length args > length clo.clParams || any (`Map.notMember` env.enProve.peAssumes) (drop (length args) clo.clParams) ->
         gap cx at ("`" <> clo.clName <> "` without all its inputs")
     | env.enCalls == AnyAnswer && fst clo.clId == -1 -> remember key depth (gap cx at ("`" <> clo.clName <> "`"))
     | env.enCalls == StepByStep, Just i <- runningTotal clo, (before, total : rest) <- splitAt i args, termKey total /= termKey zero -> do
         fromZero <- call env cx at clo (before <> [zero] <> rest) >>= settle env clo.clName
         calculate env cx "+" total fromZero
     | depth > env.enDepth || cx.cxFrames > maxFrames ->
         if env.enCalls == StepByStep then remember key depth (deeper env cx clo args at) else deeper env cx clo args at
     | otherwise -> do
         when (fst clo.clId == -1) $ modify' \st -> st { lsReached = Set.insert (snd clo.clId) st.lsReached }
         t <- lowerExpr env Ctx
                { cxLocals = MapLazy.union (MapLazy.fromList (zip clo.clParams (map Now args))) clo.clEnv
                , cxActive = Map.insert code (depth, cx.cxLevel) cx.cxActive
                , cxLevel = cx.cxLevel
                , cxFrames = cx.cxFrames + 1
                , cxOwner = owner
                , cxRule = rule
                } clo.clBody
              >>= settle env clo.clName
         remember key depth (pure t)
 where
  zero = number (realLit 0) always
  remember key depth make = do
    (loose, t) <- noting make
    modify' \st -> st { lsCalls = Map.insert key (loose, (depth, t)) st.lsCalls }
    pure t

-- | A rule that walks along a list and only ever adds to a running total, as
-- @sum@ and @count@ of the prelude do: which of its inputs is the total. What
-- it gives is then the total it is given, plus what it gives from 0, for any
-- list: by induction, since numbers are exact and it does nothing else with
-- the total.
runningTotal :: Closure -> Maybe Int
runningTotal clo = case clo.clBody of
  Consider _ (App _ l [])
    [ MkBranch _ (When _ (PatApp _ e [])) (App _ end [])
    , MkBranch _ (When _ (PatCons _ (PatVar _ _) (PatVar _ xs))) (App _ self args) ]
    | getUnique e == TC.emptyUnique, getUnique self == snd clo.clId, length args == length clo.clParams
    , Just i <- elemIndex (getUnique end) clo.clParams
    , getUnique end /= getUnique l
    , and (zipWith (stays i (getUnique l) (getUnique xs)) [0 ..] (zip clo.clParams args)) -> Just i
  _ -> Nothing
 where
  stays i l xs k (param, arg)
    | k == i = case arg of
        Plus _ a b -> adds a b
        App _ plus [a, b] | getUnique plus == TC.plusUnique -> adds a b
        _ -> False
    | param == l = isName xs arg
    | otherwise = isName param arg
   where
    adds a b = (isName param a && not (mentions param b)) || (isName param b && not (mentions param a))
  isName u = \case App _ r [] -> getUnique r == u; _ -> False
  mentions u e = any ((== u) . getUnique) (toList e)

-- | Field @f@ of a term.
project :: Env -> Ctx -> Maybe SrcRange -> Term -> Resolved -> L Term
project env cx at t f = case Map.lookup u env.enProve.peSels of
  Just (tyU, ctorU, i) -> case t of
    Con _ h c fs | getUnique c == ctorU, x : _ <- drop i fs -> pure (after h x)
                 | otherwise -> pure (Stop never)
    Val v _ (SData tyU' _) | tyU == tyU' -> do
      cds <- ctorsOf env (sortOfTerm env t)
      case [ cd | cd <- cds, getUnique cd.cdResolved == ctorU ] of
        -- a field read on the wrong constructor of a type with several raises
        cd : _ -> pure (after (raisesUnless (testerOf cds cd v)) (fieldOf cd i t))
        [] -> unreadable
    -- a value of several constructors may not have the field
    Unk j d -> after d <$> (case Map.lookup tyU env.enProve.peTypes of Just (Choices _ _ [_]) -> fromUnknown; _ -> fromUnknownAtRisk) j []
    Stop d -> pure (Stop d)
    _ -> unreadable
  -- a field with a MEANS is a rule over the record
  Nothing | Just d <- Map.lookup u env.enProve.peDecides -> do
              x <- settle env "record" t
              call env cx at (topLevel d) [x]
          | otherwise -> unreadable
 where
  u = getUnique f
  unreadable = gap cx at ("the field `" <> nameOf f <> "`")

-- | Is a value the solver holds built by this constructor?
testerOf :: [CtorDef] -> CtorDef -> SExpr -> SExpr
testerOf cds cd v = case cds of
  [_] -> tru
  _ -> constructorTester cd.cdSymbol v

-- | Field @i@ of a value the solver holds, where it is built by this
-- constructor: the whole must be defined, which can only be more cautious.
fieldOf :: CtorDef -> Int -> Term -> Term
fieldOf cd i t = case (t, drop i (zip cd.cdSelectors cd.cdFields)) of
  (Val v d _, (sel, srt) : _) -> Val (SList [Atom sel, v]) d srt
  _ -> Stop never

----------------------------------------------------------------------------
-- CONSIDER
----------------------------------------------------------------------------

-- | An arm is tried only when the ones before it did not match, and trying it
-- raises if it needs a part of the subject that raises: the subject itself is
-- evaluated only by a pattern that looks at it (a plain variable, or
-- OTHERWISE, binds it unevaluated), and a body that uses the variable
-- evaluates it then. Where no arm matches, evaluation raises.
considerArms :: Env -> Ctx -> Term -> [Branch Resolved] -> L Term
considerArms env cx t = \case
  [] -> pure (Stop never)
  MkBranch _ (Otherwise _) body : _ -> lowerExpr env cx body
  MkBranch _ (When _ pat) body : more -> do
    m <- matchPattern env cx t pat
    test <- share "matches" "Bool" m.pmTest
    let inArm = under test cx
    yes <- if test == fls then pure (Stop never) else
      lowerExpr env inArm { cxLocals = MapLazy.union (MapLazy.fromList [ (u, Now x) | (u, x) <- m.pmBinds ]) cx.cxLocals } body
    no <- if test == tru then pure (Stop never) else considerArms env inArm t more
    after m.pmDef <$> merge env cx test yes no

-- | What a pattern says about a subject: whether it matches, whether trying
-- it raises (the evaluator looks only at what the pattern asks for), and what
-- it binds.
data PatternMatch = PatternMatch
  { pmTest  :: !SExpr
  , pmDef   :: !Ends
  , pmBinds :: ![(Unique, Term)]
  }

matchPattern :: Env -> Ctx -> Term -> Pattern Resolved -> L PatternMatch
matchPattern env cx t = \case
  PatVar _ r -> pure (PatternMatch tru always [(getUnique r, t)])
  PatApp a c []
    | getUnique c == TC.trueUnique -> asSort env cx SBool t <&> \(v, d) -> PatternMatch v d []
    | getUnique c == TC.falseUnique -> asSort env cx SBool t <&> \(v, d) -> PatternMatch (sNot v) d []
    | otherwise -> byConstructor (rangeOf a) c []
  PatApp a c subs -> byConstructor (rangeOf a) c subs
  PatCons a x xs -> byConstructor (rangeOf a) TC.consRef [x, xs]
  PatLit a l -> lowerExpr env cx (Lit a l) >>= equalTo (rangeOf a)
  PatExpr a e -> lowerExpr env cx e >>= settle env "value" >>= equalTo (rangeOf a)
 where
  equalTo at x = equals env cx at t x <&> \(v, d) -> PatternMatch v d []

  byConstructor at c subs = case t of
    Con _ h k fs
      | getUnique k == getUnique c, length fs == length subs -> inTurn tru h (zip fs subs)
      | otherwise -> pure (PatternMatch fls h [])
    Val v d srt@(SData tyU _) | Just tyU == (fst <$> Map.lookup (getUnique c) env.enProve.peCtors) -> do
      cds <- ctorsOf env srt
      case [ cd | cd <- cds, getUnique cd.cdResolved == getUnique c ] of
        cd : _ | length subs == length cd.cdFields ->
          inTurn (testerOf cds cd v) d [ (fieldOf cd i t, p) | (i, p) <- zip [0 ..] subs ]
        _ -> unreadable at c
    Unk i d -> do
      test <- fromUnknown i [] >>= asSort env cx SBool
      parts <- for subs \p -> (, p) <$> fromUnknown i []
      inTurn (fst test) d parts
    Stop d -> pure (PatternMatch fls d [])
    _ -> unreadable at c

  unreadable at c = do
    (v, d) <- gap cx at ("the pattern `" <> nameOf c <> "`") >>= asSort env cx SBool
    pure (PatternMatch v d [])

  -- the constructor is looked at first, then each sub-pattern in turn, and
  -- the first one that does not match ends the matching
  inTurn test d parts = do
    rest <- go parts
    pure (PatternMatch (sAnd [test, rest.pmTest]) (d <> onlyIf test rest.pmDef) rest.pmBinds)
   where
    go [] = pure (PatternMatch tru always [])
    go ((x, p) : more) = do
      m <- matchPattern env cx x p
      if m.pmTest == fls then pure (PatternMatch fls m.pmDef []) else do
        r <- go more
        pure (PatternMatch (sAnd [m.pmTest, r.pmTest]) (m.pmDef <> onlyIf m.pmTest r.pmDef) (m.pmBinds <> r.pmBinds))

----------------------------------------------------------------------------
-- Comparing
----------------------------------------------------------------------------

-- | Whether two values are equal, and whether comparing them gives an answer.
-- The evaluator looks at both sides to their first constructor, and when the
-- two are the same constructor compares the fields one pair at a time, left
-- to right, stopping at the first pair that differs, so a field after that is
-- never looked at.
equals :: Env -> Ctx -> Maybe SrcRange -> Term -> Term -> L (SExpr, Ends)
equals env cx at = go
 where
  go a b = case (a, b) of
    (Stop d, _) -> pure (fls, d)
    (_, Stop e) -> pure (fls, headOf a <> e)
    (Con _ h c fs, Con _ i k gs)
      | getUnique c == getUnique k, length fs == length gs -> do
          (v, d) <- fields (zip fs gs)
          pure (v, mconcat [h, i, d])
      | otherwise -> pure (fls, h <> i)
    (Con _ h c fs, Val v d srt) -> do
      (same, ok) <- against srt v b c fs id
      pure (same, mconcat [h, d, ok])
    (Val v d srt, Con _ h c fs) -> do
      (same, ok) <- against srt v a c fs (\(x, y) -> (y, x))
      pure (same, mconcat [d, h, ok])
    (Val v d s, Val w e s')
      | s == s', comparable Set.empty s -> do
          modify' \st -> st { lsWhole = Set.insert s st.lsWhole }
          gets (`shorter` oneValue v w) <&> (, d <> e)
      | otherwise -> gapOver [a, b] cx at "comparing two values of a type that has no equality, or none that is known here," >>= asSort env cx SBool
    (Clo {}, _) -> functions
    (_, Clo {}) -> functions
    (Unk i _, _) -> unknown i a b
    (_, Unk i _) -> unknown i a b
  -- two times that clocks show are one where their seconds are, which is simpler
  oneValue v w
    | Just s <- secondsShown v, Just s' <- secondsShown w = sEq s s'
    | otherwise = sEq v w

  -- two functions cannot be compared, and two unknowns may be functions
  unknown i a b = after (headOf a <> headOf b) <$> (case (a, b) of (Unk {}, Unk {}) -> fromUnknownAtRisk; _ -> fromUnknown) i [a, b] >>= asSort env cx SBool
  functions = gap cx at "comparing two rules" >>= asSort env cx SBool
  headOf = \case
    Con _ h _ _ -> h
    t -> defined t

  -- the fields of a value built here against those of one the solver holds
  against srt v held c fs order = do
    cds <- ctorsOf env srt
    case [ cd | cd <- cds, getUnique cd.cdResolved == getUnique c, length cd.cdFields == length fs ] of
      cd : _ -> do
        let test = testerOf cds cd v
        (same, ok) <- fields [ order (x, fieldOf cd i held) | (i, x) <- zip [0 ..] fs ]
        pure (sAnd [test, same], onlyIf test ok)
      [] -> gap cx at "comparing two values of different types" >>= asSort env cx SBool

  fields [] = pure (tru, always)
  fields ((x, y) : more) = do
    (v, d) <- go x y
    if v == fls then pure (fls, d) else do
      (vs, ds) <- fields more
      w <- if ds == always then pure v else share "same" "Bool" v
      pure (sAnd [w, vs], d <> onlyIf w ds)

  comparable seen = \case
    SOther t -> t `elem` ["", "TIME", "DATETIME"]
    s@(SData _ _)
      | Set.member s seen -> True
      | tooLargeSort s -> False
      | otherwise -> all (comparable (Set.insert s seen)) (concatMap (map snd . snd) (ctorsOfSort env.enProve s))
    _ -> True

compareTerms :: Env -> Ctx -> Maybe SrcRange -> Text -> Term -> Term -> L Term
compareTerms env cx at op a b = case (a, b, joinSort (sortOfTerm env a) (sortOfTerm env b)) of
  (Unk i d, Unk _ e, _) -> after (d <> e) <$> fromUnknownAtRisk i [b]
  (_, _, srt)
    | srt == SBool -> do
        ((v, d), (w, e)) <- both srt
        pure (truth (case op of
          "<" -> sAnd [sNot v, w]
          "<=" -> sImplies v w
          ">" -> sAnd [v, sNot w]
          _ -> sImplies w v) (d <> e))
    | srt == SDate -> do
        ((v, d), (w, e)) <- both srt
        holds <- gets (`shorter` sCompare op v w)
        pure (truth holds (d <> e))
    | srt `elem` [SReal, SText, SOther "TIME", SOther "DATETIME", hole] -> do
        when (srt == SText) $ modify' \st -> st { lsTextOrder = True }
        ((v, d), (w, e)) <- both srt
        holds <- gets (`shorter` sCompare op v w)
        pure (truth holds (d <> e))
    | otherwise -> gapOver [a, b] cx at "putting two values in order"
 where
  both srt = (,) <$> asSort env cx srt a <*> asSort env cx srt b

----------------------------------------------------------------------------
-- What the language provides
----------------------------------------------------------------------------

-- | @+@, @-@, @*@, @/@ or @mod@ of two numbers.
calculate :: Env -> Ctx -> Text -> Term -> Term -> L Term
calculate env cx op a b = do
  (v, d) <- asSort env cx SReal a
  (w, e) <- asSort env cx SReal b
  let both = d <> e
      nonZero x = sNot (sEq x (realLit 0))
      nonLinear why = unless (isConstant w || op == "*" && isConstant v) $
        modify' \st -> st { lsNonLinear = Just (fromMaybe why st.lsNonLinear) }
  case op of
    "+" -> pure (number (sPlus v w) both)
    "-" -> pure (number (sMinus v w) both)
    "*" -> do
      nonLinear "a product of two non-constant terms"
      pure (number (sTimes v w) both)
    "/" -> do
      nonLinear "a division by a non-constant term"
      x <- share "divisor" "Real" w
      pure (number (sDivide v x) (mconcat [d, e, raisesUnless (nonZero x)]))
    _ -> do
      nonLinear "a MODULO by a non-constant term"
      x <- share "dividend" "Real" v
      y <- share "divisor" "Real" w
      pure (number (sModulo x y) (mconcat (d : e : map raisesUnless [sIsInt x, sIsInt y, nonZero y])))

textLiteral :: Text -> L Term
textLiteral t = gets (Map.lookup t . (.lsTexts)) >>= \case
  Just v -> pure (Val v always SText)
  Nothing -> do
    n <- fresh
    let v = Atom ("|l4.text." <> Text.pack (show n) <> "|")
    modify' \st -> st { lsTexts = Map.insert t v st.lsTexts }
    pure (Val v always SText)

builtin :: Env -> Ctx -> Maybe SrcRange -> Resolved -> [Term] -> L Term
builtin env cx at r ts = case ts of
  [a, b]
    | u == TC.equalsUnique -> uncurry truth <$> equals env cx at a b
    | Just op <- lookup u orders -> compareTerms env cx at op a b
    | Just op <- lookup u operators -> calculate env cx op a b
    | u == TC.consUnique -> fresh <&> \n -> Con n always TC.consRef [a, b]
    | u == TC.truncUnique -> do
        (v, d) <- real a; (k, e) <- real b
        case readRational k of
          Just digits | abs digits < 100 -> do
            let scale = realLit (10 ^^ (round digits :: Integer))
            x <- share "scaled" "Real" (sTimes v scale)
            pure (number (sDivide (sTruncate x) scale) (d <> e))
          _ -> opaque
    | u == TC.exponentUnique -> do
        (v, d) <- real a; (k, e) <- real b
        case power <$> readRational v <*> readRational k of
          Just (Just p) -> pure (number (realLit p) (d <> e))
          _ -> opaque
  [x]
    | u == TC.floorUnique -> unary sFloor x
    | u == TC.ceilingUnique -> unary sCeiling x
    | u == TC.roundUnique -> do
        (v, d) <- real x
        w <- share "rounded" "Real" v
        pure (number (bankers w) d)
    | u == TC.isIntegerUnique -> real x <&> \(v, d) -> truth (sIsInt v) d
    | u == TC.dateSerialUnique -> day x <&> \(v, d) -> number (toReal v) d
    | u == TC.dateFromSerialUnique -> do
        (v, d) <- real x
        n <- share "day" "Int" (floorInt v)
        n' <- rolledOver n
        date n' d
    | u == TC.timeHourUnique -> ofTime x \(m, _) -> sFloor (sDivide m (realLit 60))
    | u == TC.timeMinuteUnique -> ofTime x \(m, _) -> sModulo m (realLit 60)
    | u == TC.timeSecondUnique -> ofTime x snd
    | u == TC.timeToSerialUnique -> ofTime x \parts -> sDivide (inSeconds parts) (realLit 86400)
    | u == TC.datetimeSerialUnique -> asSort env cx moment x <&> \(v, d) -> number v d
    | u == TC.datetimeDateUnique -> localOf x SDate fst
    | u == TC.datetimeTimeUnique -> localOf x timeOfDay (fromSeconds . snd)
    | u == TC.dateDayUnique -> part x \(d, _, _) -> d
    | u == TC.dateMonthUnique -> part x \(_, m, _) -> m
    | u == TC.dateYearUnique -> part x \(_, _, y) -> y
    | u == TC.toStringUnique -> asText env cx at x
  [a, b, c]
    | u == TC.dateFromDMYUnique -> do
        (d, dd) <- real a; (m, dm) <- real b; (y, dy) <- real c
        let whole = mconcat ([dd, dm, dy] <> map (raisesUnless . sIsInt) [d, m, y])
        dateOf (floorInt d) (floorInt m) (floorInt y) whole
    | u == TC.timeFromHMSUnique -> do
        (h, dh) <- real a; (m, dm) <- real b; (s, ds) <- real c
        let from0to k x = [sCompare ">=" x (realLit 0), sCompare "<" x (realLit k)]
            -- a second has twelve places
            s' = if isJust (intView s) then s else sDivide (sFloor (sTimes s (realLit (10 ^ (12 :: Int))))) (realLit (10 ^ (12 :: Int)))
        pure (Val (sPlus (sTimes h (realLit (60 * clockStep))) (sPlus (sTimes m (realLit clockStep)) s'))
          (mconcat (dh : dm : ds : map raisesUnless (sIsInt h : sIsInt m : from0to 24 h <> from0to 60 m <> from0to 60 s'))) timeOfDay)
    | u == TC.datetimeFromDTZUnique, Just zone <- known' c -> do
        (d, dd) <- day a; (t, dt) <- asSort env cx timeOfDay b
        remembered <- congruent env u ts case t of
          -- what the clocks show is within the day
          _ | Just s <- secondsShown t -> momentAt zone d s
          -- a time outside the day is one of a day before or after
          _ -> do
            s <- share "since" "Real" . inSeconds =<< clockOf t
            past <- share "past" "Int" (floorInt (sDivide s (realLit 86400)))
            momentAt zone (intPlus d past) (sMinus s (sTimes (realLit 86400) (toReal past)))
        pure (after (dd <> dt) remembered)
  [] | u == TC.nowSerialUnique -> clock env <&> \now -> Val now always moment
     | u `elem` [TC.todaySerialUnique, TC.currentTimeUnique, TC.timezoneUnique], NoZone <- env.enProve.peTimezone -> pure (Stop never)
     | u == TC.todaySerialUnique, Zone _ <- env.enProve.peTimezone, isNothing env.enProve.peNow -> do
        sym <- clockInput env u (nameOf r) SDate
        pure (Val sym always SDate)
     | u == TC.todaySerialUnique, Zone zone <- env.enProve.peTimezone -> clock env >>= shown zone >>= \(today, _) -> pure (Val today always SDate)
     | u == TC.currentTimeUnique, Zone zone <- env.enProve.peTimezone -> clock env >>= shown zone >>= \(_, time) -> pure (Val (fromSeconds time) always timeOfDay)
     | u == TC.timezoneUnique, Zone zone <- env.enProve.peTimezone -> textLiteral zone
  _ | Just srt <- lookup u textFunctions -> textFunction env cx at u (quoted r) srt ts
    | otherwise -> opaque
 where
  u = getUnique r
  real = asSort env cx SReal
  day = asSort env cx SDate
  unary f x = real x <&> \(v, d) -> number (f v) d

  -- What is not worked out is still the same for the same inputs.
  opaque = congruent env u ts (gapOver ts cx at (quoted r))
  quoted f = "`" <> nameOf f <> "`"

  operators =
    [ (TC.plusUnique, "+"), (TC.minusUnique, "-"), (TC.timesUnique, "*"), (TC.divideUnique, "/"), (TC.moduloUnique, "mod") ]
  orders =
    [ (o, "<") | o <- [TC.ltNumberUnique, TC.ltStringUnique, TC.ltBoolUnique] ]
    <> [ (o, "<=") | o <- [TC.leqNumberUnique, TC.leqStringUnique, TC.leqBoolUnique] ]
    <> [ (o, ">") | o <- [TC.gtNumberUnique, TC.gtStringUnique, TC.gtBoolUnique] ]
    <> [ (o, ">=") | o <- [TC.geqNumberUnique, TC.geqStringUnique, TC.geqBoolUnique] ]

  -- as the evaluator works it out, on doubles, where that gives an answer
  power :: Rational -> Rational -> Maybe Rational
  power b e
    | b == 0 && e < 0 = Nothing
    | b < 0 && denominator e /= 1 = Nothing
    | isNaN p || isInfinite p = Nothing
    | otherwise = Just (toRational p)
   where p = fromRational b ** fromRational e :: Double

  -- Haskell 'round': half to even. f = floor (x + 1/2) is right except at an
  -- exact half whose upper neighbour is odd, where the even one is f - 1.
  bankers v
    | Just x <- readRational v = realLit (fromInteger (round x))
    | isJust (intView v) = v
    | otherwise =
        let h  = SList [Atom "+", v, realLit (1 / 2)]
            f  = SList [Atom "to_int", h]
            isHalf = SList [Atom "=", SList [Atom "to_real", f], h]
            odd' = SList [Atom "not", SList [Atom "=", SList [Atom "mod", f, Atom "2"], Atom "0"]]
        in SList [Atom "to_real", SList [Atom "ite", SList [Atom "and", isHalf, odd'], SList [Atom "-", f, Atom "1"], f]]

  timeOfDay = SOther "TIME"      -- as 'clockStep' says
  moment = SOther "DATETIME"     -- as its serial number, in UTC
  ofTime x f = do
    (v, d) <- asSort env cx timeOfDay x
    parts <- clockOf v
    pure (number (f parts) d)
  inSeconds (m, s) = sPlus (sTimes (realLit 60) m) s

  known' = \case
    Val v _ SText -> Just v
    _ -> Nothing

  -- The date or the time of day of a moment, by the clocks of its own time zone.
  -- One that is given is in the file's, or in UTC if it sets none; of one that is
  -- not, or NOW, or was put together by the rules, the zone is not known here.
  localOf x srt which = do
    (v, d) <- asSort env cx moment x
    given <- gets (isGiven v)
    known <- gets (Map.member v . (.lsLocal))
    for_ (guard (given && not known) *> clocksOf env.enProve) \zone -> do
      parts <- shown zone v
      modify' \st -> st { lsLocal = Map.insert v parts st.lsLocal }
    gets (Map.lookup v . (.lsLocal)) >>= \case
      Just parts -> pure (Val (which parts) d srt)
      Nothing -> textFunction env cx at u (quoted r) srt ts >>= holding \n ->
        if srt == SDate then nearUTC (sMinus (toReal n) v) 1 else withinTheDay n

  -- whether this is an input, or a part of one
  isGiven v st = case v of
    Atom a -> any ((== a) . (.fvSymbol)) st.lsFree
    SList [Atom sel, inner] -> any (any ((sel `elem`) . (.cdSelectors))) st.lsTypes && isGiven inner st
    _ -> False

  -- Each moment the rules put together is a constant of its own, so that two of
  -- one instant in two time zones are not taken for one value.
  momentAt zone d t = do
    zones <- gets (\st -> [ name | (name, v) <- Map.toList st.lsTexts, v == zone ])
    known <- join <$> for (listToMaybe zones) zoneNamed
    case (listToMaybe zones, known) of
      (Just name, Just (_, ahead)) -> do
        n <- fresh
        m <- declare ("|l4.moment." <> Text.pack (show n) <> "|") "Real"
        clocks <- share "shown" "Real" (sPlus (toReal d) (sDivide t (realLit 86400)))
        _ <- holding (\_ -> [sEq m (sMinus clocks (ahead clocks))]) (Val m always moment)
        parts <- if ahead clocks == realLit 0 then pure (d, t) else shown name m
        modify' \st -> st { lsLocal = Map.insert m parts st.lsLocal }
        pure (Val m always moment)
      _ -> gapOver ts cx at (quoted r)

  -- No clock was ever 16 hours from UTC, and a date may be the part of a day less.
  nearUTC apart part' = [sCompare "<=" apart (realLit (2 / 3)), sCompare ">=" apart (realLit (negate (2 / 3) - part'))]

  -- A constant of which this holds.
  holding facts t = t <$ case t of
    Val v@(Atom name) _ _ -> define (Entry [name] [SList [Atom "assert", sAnd (facts v)]])
    _ -> pure ()

  part x f = do
    (v, d) <- day x
    p <- f <$> dateParts v
    when (u == TC.dateDayUnique) $ modify' \st -> st { lsDays = Set.insert p st.lsDays }
    pure (number (toReal p) d)

  date n d = do
    for_ (readRational n) \k -> modify' \st -> st { lsDates = Set.insert (numerator k) st.lsDates }
    pure (Val n d SDate)

  dateOf d m y whole
    | [Just d', Just m', Just y'] <- map (fmap numerator . readRational) [d, m, y] =
        case Time.fromGregorianValid y' (fromInteger m') (fromInteger d') of
          Just dt | m' > 0 && m' < 13 && d' > 0 && d' < 32 -> date (intLit (serialOfDay dt)) whole
          _ -> pure (Stop (whole <> never))
    | otherwise = do
        d' <- share "date" "Int" d; m' <- share "date" "Int" m; y' <- share "date" "Int" y
        n <- share "day" "Int" (SList [Atom calendarDay, d', m', y'])
        -- where there is no such day the date is not defined, so these are its
        -- parts wherever they are read
        st <- get
        there <- share "there is such a day" "Bool" (sAnd (map (shorter st) (isDay (d', m', y'))))
        haveParts n (d', m', y') (if there == tru then Nothing else Just there)
        n' <- cutShort n (d', m', y')
        pure (Val n' (whole <> raisesUnless there) SDate)

  -- A date built on the day of another date, or on the last day of the month if
  -- that comes first; or, counted the other way, the day after that one.
  cutShort n (d, m, y) = do
    others <- gets (\st -> [ x | x <- eitherOf st d, x /= d, Set.member x st.lsDays ])
    counted LastOfMonth (not (null others)) n $
      pure (intPlus n (sIte (sAnd [sEq d (monthLength m y), sOr [ sCompare "<" d x | x <- others ]]) (intLit 1) (intLit 0)))

  -- A date counted on from the first of a month by the day of another date, so
  -- that it runs on into the next month if this one is too short; or, counted the
  -- other way, stops at its last day.
  rolledOver n = do
    st <- get
    let days = [ x | x <- summands st n, Set.member x st.lsDays ]
    counted IntoNextMonth (not (null days)) n $ foldM stopping n days
  stopping n x = do
    first' <- share "day" "Int" (intOffset (SList [Atom "-", n, x]) 1)
    (d, m, y) <- dateParts first'
    len <- share "days in month" "Int" (monthLength m y)
    pure (sIte (sAnd [sEq d (intLit 1), sCompare ">" x len]) (intOffset (intPlus first' len) (-1)) n)
  summands st e = case fst (countedFrom st e) of
    SList [Atom "+", x, y] -> summands st x <> summands st y
    a | (x, y) : _ <- Map.findWithDefault [] a st.lsApart -> summands st x <> summands st y
      | otherwise -> [a]

  counted way applies n otherwise' = do
    when applies $ modify' \st -> st { lsMissing = Set.insert way st.lsMissing }
    if applies && env.enProve.peOtherwise then otherwise' >>= share "day" "Int" else pure n

-- | How a day is counted that a month does not have, such as 31 February: as the
-- last day of that month, or as so many days into the next.
data Counted = LastOfMonth | IntoNextMonth
  deriving stock (Eq, Ord, Show)

----------------------------------------------------------------------------
-- The clock
----------------------------------------------------------------------------

-- | The moment it is: the one that is given, or one more input.
clock :: Env -> L SExpr
clock env = case env.enProve.peNow of
  Just now -> pure (realLit (serialOfTime now))
  Nothing -> do
    now <- clockInput env TC.nowSerialUnique "NOW" (SOther "DATETIME")
    known <- gets (Map.member now . (.lsLocal))
    for_ (guard (not known) *> clocksOf env.enProve) \zone -> do
      parts <- shown zone now
      modify' \st -> st { lsLocal = Map.insert now parts st.lsLocal }
    pure now

-- | ... which the evaluator is given as the time.
clockInput :: Env -> Unique -> Text -> Sort -> L SExpr
clockInput env u name srt = do
  sym <- symbolFor "l4_" (u, []) name
  there <- gets (any ((== u) . (.fvUnique)) . (.lsFree))
  unless there $ freeVar env u name srt sym
  pure (Atom sym)

-- | TODAY is an input of its own where nothing else is read off the clock, as
-- most questions about it are simpler for that. Where something is, it follows.
oneClock :: L ()
oneClock = do
  st <- get
  let input u = listToMaybe [ fv.fvSymbol | fv <- st.lsFree, fv.fvUnique == u ]
  case (input TC.todaySerialUnique, input TC.nowSerialUnique) of
    (Just today, Just now) | Just (day, _) <- Map.lookup (Atom now) st.lsLocal -> do
      -- by the name of the input that is left, so that it is in every script
      define (Entry [now] [SList [Atom "assert", sEq (Atom today) day]])
      modify' \st' -> st' { lsFree = filter ((/= TC.todaySerialUnique) . (.fvUnique)) st'.lsFree }
    _ -> pure ()

-- | The date and the time of day that clocks show at a moment, in this time zone.
shown :: Text -> SExpr -> L (SExpr, SExpr)
shown zone m = do
  st <- get
  ahead <- maybe (const (realLit 0)) fst <$> zoneNamed zone
  case (Map.lookup m st.lsLocal, readRational m, tryLoadTZPure zone) of
    (Just parts, _, _) -> pure parts
    (_, Just n, Just tz) ->
      let Time.LocalTime day time = TZ.utcToLocalTimeTZ tz (timeOfSerial n)
       in pure (intLit (serialOfDay day), realLit (toRational (Time.timeOfDayToTime time)))
    _ -> do
      n <- fresh
      let name p = "|l4.shown." <> p <> "." <> Text.pack (show n) <> "|"
          (day, time) = (Atom (name "day"), Atom (name "time"))
      define (Entry [name "day", name "time"]
        [ SList [Atom "declare-const", day, Atom "Int"], SList [Atom "declare-const", time, Atom "Real"]
        , SList [Atom "assert", sAnd [ sCompare ">=" time (realLit 0), sCompare "<" time (realLit 86400)
                                     , sEq (sPlus (toReal day) (sDivide time (realLit 86400))) (sPlus m (ahead m)) ]] ])
      pure (day, time)

-- | A TIME is one number to the solver, in the order of times: this much for
-- each minute of the day before it, and the seconds since the minute began.
--
-- Not every TIME is a time of one day. TOTIME reads a leap second after any
-- minute, so that 12:30:60 comes between 12:30:59 and 12:31:00, and is neither.
-- TIME_FROM_SERIAL takes any number: what is before the day has hours below 0,
-- and what is after it is more seconds after 23:59.
clockStep :: Rational
clockStep = 61

-- | The minute of the day, from 0, that a TIME is in.
minuteOfClock :: SExpr -> SExpr
minuteOfClock c
  | Just n <- readRational c = realLit (fst (clockParts n))
  | otherwise = sIte (sCompare ">=" c (realLit (lastMinute * clockStep))) (realLit lastMinute) (sFloor (sDivide c (realLit clockStep)))

lastMinute :: Rational
lastMinute = 24 * 60 - 1

-- | The minute of the day that a TIME is in, and the seconds since it began.
clockOf :: SExpr -> L (SExpr, SExpr)
clockOf v = do
  c <- share "clock" "Real" v
  m <- share "minute" "Real" (minuteOfClock c)
  pure (m, sMinus c (sTimes (realLit clockStep) m))

-- | The same, of a number.
clockParts :: Rational -> (Rational, Rational)
clockParts c = (minute, c - minute * clockStep)
 where minute = min lastMinute (fromInteger (floor (c / clockStep)))

-- | The TIME that is so many seconds after the day began, if it is within the day.
fromSeconds :: SExpr -> SExpr
fromSeconds s = sPlus s (sFloor (sDivide s (realLit 60)))

-- | The seconds since the day began of a TIME that is what the clocks show at a
-- moment that the solver is to find ('shown').
secondsShown :: SExpr -> Maybe SExpr
secondsShown = \case
  SList [Atom "+", s@(Atom name), _] | "|l4.shown.time." `Text.isPrefixOf` name -> Just s
  _ -> Nothing

-- | That a TIME is one of a day without a leap second.
withinTheDay :: SExpr -> [SExpr]
withinTheDay c =
  [ sCompare ">=" c (realLit 0), sCompare "<" c (realLit ((lastMinute + 1) * clockStep)), noLeapSecond c ]

-- | That a TIME which is not past the day is not a leap second.
noLeapSecond :: SExpr -> SExpr
noLeapSecond c = sCompare "<" (sModulo c (realLit clockStep)) (realLit 60)

-- | How far a time zone is ahead of UTC, if there is one of that name: of a
-- moment, and of what its clocks show.
zoneNamed :: Text -> L (Maybe (SExpr -> SExpr, SExpr -> SExpr))
zoneNamed name = gets (Map.lookup name . (.lsZones)) >>= \case
  Just known -> pure (Just known)
  Nothing -> for (tryLoadTZPure name) \tz -> do
    let (ofMoment, ofUTC, ofClock, ofShown) = zoneFunctions name tz
        ahead f body x = case body of
          -- one that is always as far
          SList [_, _, _, _, k] | isConstant k -> k
          _ -> SList [Atom f, x]
        both = (ahead ofMoment ofUTC, ahead ofClock ofShown)
    define (Entry [ofMoment] [ofUTC])
    define (Entry [ofClock] [ofShown])
    both <$ modify' \st -> st { lsZones = Map.insert name both st.lsZones }

----------------------------------------------------------------------------
-- Dates
----------------------------------------------------------------------------

-- | The day, month and year of a date. Every whole number is the serial number
-- of exactly one date, so the three are constants held to being that one, unless
-- they are known from those of a date nearby.
dateParts :: SExpr -> L Parts
dateParts n
  | Just k <- readRational n =
      let (y, m, d) = Time.toGregorian (dayOfSerial (numerator k))
       in pure (intLit (toInteger d), intLit (toInteger m), intLit y)
  | otherwise = gets (Map.lookup n . (.lsParts)) >>= \case
      Just known -> pure known.daParts
      Nothing -> do
        st <- get
        let (from, k) = countedFrom st n
            near x from' = [ (abs far, known, act) | (from'', k', known) <- st.lsAnchors, from'' == from'
                           , let away = intOffset x (negate k')
                           , Just act <- [nearby share (rangeIn st) away known.daParts]
                           , let far = maybe 0 numerator (readRational away) ]
            -- through one condition after another, as a walk to the next day
            -- that is not a holiday
            apart x from' = case Map.findWithDefault [] from' st.lsApart of
              [(from'', by)] -> let y = intPlus x by in case near y from'' of
                [] | Just (l, h) <- rangeIn st y, h - l < 60 -> apart y from''
                found -> found
              others -> concat [ near (intPlus x by) from'' | (from'', by) <- others ]
        case (sortOn (\(far, _, _) -> far) (near (intLit k) from), apart (intLit k) from) of
          ((_, known, act) : _, _) -> do
            parts <- act
            parts <$ modify' \st' -> st' { lsParts = Map.insert n known { daParts = parts } st'.lsParts }
          (_, (_, known, act) : _) -> do
            parts <- act
            parts <$ haveParts n parts known.daIsDay
          _ -> do
            i <- fresh
            let name p = "|l4." <> p <> "." <> Text.pack (show i) <> "|"
                names = map name ["day", "month", "year"]
                parts = (Atom (name "day"), Atom (name "month"), Atom (name "year"))
            define (Entry names ([ SList [Atom "declare-const", Atom p, Atom "Int"] | p <- names ] <> [SList [Atom "assert", sameDay n parts]]))
            modify' \st' -> st' { lsRanges = Map.insert (name "day") (1, 31) (Map.insert (name "month") (1, 12) st'.lsRanges) }
            parts <$ haveParts n parts Nothing

-- | Keep the parts of a date, and whether there is such a day, where that is not
-- certain.
haveParts :: SExpr -> Parts -> Maybe SExpr -> L ()
haveParts n parts there = modify' \st ->
  let (from, k) = countedFrom st n
      it = Dated n parts there
   in st { lsParts = Map.insert n it st.lsParts, lsAnchors = (from, k, it) : st.lsAnchors }

----------------------------------------------------------------------------
-- A whole question
----------------------------------------------------------------------------

-- | A rule's parameter: its binding occurrences (a GIVEN name and an app-form
-- argument can be two 'Unique's for one parameter), and its type.
data Input = Input
  { inNames :: ![Resolved]
  , inType  :: !(Type' Resolved)
  }

typesOfInputs :: [Input] -> Map Unique (Type' Resolved)
typesOfInputs inputs = Map.fromList [ (getUnique n, i.inType) | i <- inputs, n <- i.inNames ]

-- | What is to be shown of an expression, for every value of the inputs.
data Goal
  = IsTrue
  | Answers
    -- ^ it gives a value, or a REFUSE, and does not raise
  deriving stock (Eq, Show)

startCtx :: Text -> Ctx
startCtx = Ctx Map.empty Map.empty 0 0 Set.empty

-- | The question whether an expression meets a goal, whatever the values of
-- the inputs and the ASSUMEs it reads. 'Left' for a question no solver can be
-- asked.
lowerObligation :: ProveEnv -> Int -> [Input] -> Goal -> Expr Resolved -> Either Text Obligation
lowerObligation = lowerObligationBy id

-- | The question read 'loosely'. A value it finds where the rules answer may be
-- one where they do not; that there is none is sure.
lowerLoosely :: ProveEnv -> Int -> [Input] -> Goal -> Expr Resolved -> Either Text Obligation
lowerLoosely = lowerObligationBy loosely

lowerObligationBy :: (forall a. L a -> L a) -> ProveEnv -> Int -> [Input] -> Goal -> Expr Resolved -> Either Text Obligation
lowerObligationBy reading penv depth inputs goal e = do
  let (d, (v, w), st) = lowerWithin penv depth \env -> do
        locals <- bindInputs env inputs
        reading (meets env goal locals e)
  finish penv d st (if goal == Answers then Just True else Nothing) (goalIs v w)

-- | Whether an expression meets the goal, and whether that is defined.
meets :: Env -> Goal -> Map Unique Bound -> Expr Resolved -> L (SExpr, SExpr)
meets env goal locals e = do
  let cx = (startCtx "the assertion") { cxLocals = locals }
  t <- lowerExpr env cx e
  case goal of
    IsTrue -> second (.gives) <$> asSort env cx SBool t
    Answers -> pure (tru, (defined t).gives)

goalIs :: SExpr -> SExpr -> [SExpr]
goalIs v w =
  [ SList [Atom "define-fun", Atom goalSymbol, SList [], Atom "Bool", v]
  , SList [Atom "define-fun", Atom definedSymbol, SList [], Atom "Bool", w] ]

-- | Whether an expression calls a rule.
callsRules :: ProveEnv -> Expr Resolved -> Bool
callsRules penv = any (\r -> Map.member (getUnique r) penv.peDecides) . toList

-- | The question with every rule it calls left open, so that nothing the rules
-- say is in it, and its script: for values of the inputs, and answers of the
-- rules, at which it does not hold. Where there are none, the assertion says
-- nothing about the rules but that they answer.
lowerWithoutRules :: ProveEnv -> [Input] -> Expr Resolved -> Maybe (Obligation, [SExpr])
lowerWithoutRules penv inputs e = case finish penv d st Nothing (goalIs v w) of
  Left _ -> Nothing
  Right ob -> Just (ob, ob.obPreamble
    <> [ SList [Atom "assert", Atom name] | name <- Set.toList (foldMap symbolsIn ob.obPreamble), "|l4.unknown." `Text.isPrefixOf` name, ".gives|" `Text.isSuffixOf` name ]
    <> [ SList [Atom "assert", SList [Atom "not", SList [Atom "and", Atom definedSymbol, Atom goalSymbol]]], SList [Atom "check-sat"] ])
 where
  (d, (v, w), st) = lowerCalls AnyAnswer penv 1 \env -> bindInputs env inputs >>= \locals -> meets env IsTrue locals e

-- | The question at which values of its inputs a rule ends in a REFUSE, and
-- its script, for a rule known not to raise. 'Nothing' where it reaches none.
lowerRefusal :: ProveEnv -> Int -> [Input] -> Expr Resolved -> Maybe (Obligation, [SExpr])
lowerRefusal penv depth inputs e = do
  let (d, (v, w), st) = lowerWithin penv depth \env -> bindInputs env inputs >>= \locals -> meets env Answers locals e
  ob <- either (const Nothing) Just (finish penv d st Nothing (goalIs v w))
  guard ob.obRefuses
  pure (ob, ob.obPreamble
    <> [ SList [Atom "assert", Atom symbol] | symbol <- Set.toList ob.obPast ]
    <> [ SList [Atom "assert", SList [Atom "not", Atom answersSymbol]]
       , SList [Atom "assert", SList [Atom "not", Atom definedSymbol]]
       , SList [Atom "check-sat"]
       , SList [Atom "get-value", SList (map (Atom . (.fvSymbol)) ob.obFree <> [Atom definedSymbol])] ])

-- | The script that asks for values at which the goal is FALSE, whether or not
-- it is defined there: @unsat@ is that it is never FALSE, and @sat@ comes with
-- such values, asked for as 'obligationScript' asks for them.
neverHolds :: Obligation -> [SExpr]
neverHolds ob = ob.obPreamble <> [ SList [Atom "assert", SList [Atom "not", Atom goalSymbol]], SList [Atom "check-sat"], modelOf ob ]

-- | What a script asks of a solver's model: what it reads, and the two parts of
-- the question.
modelOf :: Obligation -> SExpr
modelOf ob = SList [Atom "get-value", SList (map (Atom . (.fvSymbol)) ob.obFree <> [Atom definedSymbol, Atom goalSymbol])]

----------------------------------------------------------------------------
-- Every length
----------------------------------------------------------------------------

-- | A way to show an assertion for every value of a type that holds itself,
-- such as every length of a list: it holds for each way to build a value,
-- given that it holds for the values of the type that are its parts.
data Induction = Induction
  { inOver    :: !Text
    -- ^ what is built up, as a report names it
  , inIsList  :: !Bool
  , inScripts :: ![[SExpr]]
    -- ^ one question for each constructor: all @unsat@, and it is shown
  }

-- | The inductions there are for a question that recursion makes too deep to
-- write out: one for each list (or other type that holds itself) among its
-- inputs and the fields of its records. The input must be one that the question
-- itself reads and no rule does by name, so that two values of it are two
-- values of all that depends on it.
lowerInductions :: ProveEnv -> [Input] -> Goal -> Expr Resolved -> Obligation -> [Induction]
lowerInductions penv inputs goal e ob =
  [ Induction { inOver = place, inIsList = isList, inScripts = scripts }
  | fv <- ob.obFree
  , not (Set.member fv.fvUnique readByRules)
  , (place, isList, path, srt) <- take maxInductions (places 3 ("`" <> fv.fvName <> "`") fv.fvSort)
  , Just scripts <- [traverse (scriptFor fv path srt) (ctorsOfSort penv srt)] ]
 where
  readByRules = Set.fromList [ u | r <- Set.toList ob.obReached, Just (MkDecide _ _ _ b) <- [Map.lookup r penv.peDecides], u <- assumesReadBy penv b ]

  -- each place in a value of this sort that holds a type that holds itself:
  -- the fields that lead there
  places :: Int -> Text -> Sort -> [(Text, Bool, [Int], Sort)]
  places room name srt = case srt of
    SData u _
      | any (any ((== srt) . snd) . snd) cs -> [(name, u == TC.listUnique, [], srt)]
      | room > 0, [(_, fields)] <- cs ->
          [ (place, isList, i : path, s)
          | (i, (mf, f)) <- zip [0 ..] fields
          , maybe True (\r -> not (Set.member (getUnique r) ob.obUnread)) mf
          , (place, isList, path, s) <- places (room - 1) (maybe name (\r -> "`" <> nameOf r <> "` of " <> name) mf) f ]
     where cs = ctorsOfSort penv srt
    _ -> []

  scriptFor fv path srt (c, fields) =
    let (d, (hypotheses, (v, w)), st) = lowerCalls StepByStep penv 1 \env -> do
          others <- bindInputs env [ i | i <- inputs, not (any ((== fv.fvUnique) . getUnique) i.inNames) ]
          let names = maybe [fv.fvUnique] (map getUnique . (.inNames)) (find (any ((== fv.fvUnique) . getUnique) . (.inNames)) inputs)
              with whole = MapLazy.union (MapLazy.fromList (map (, Now whole) names)) others
          around <- surroundings env fv.fvSort path
          parts <- traverse (constant env . snd) fields
          hyps <- loosely $ for [ p | (p, (_, f)) <- zip parts fields, f == srt ] \p -> around p >>= \x -> meets env goal (with x) e
          whole <- build env c parts >>= around
          (hyps,) <$> meets env goal (with whole) e
        name i = "|l4.hypothesis." <> Text.pack (show (i :: Int)) <> "|"
        given = [ SList [Atom "define-fun", Atom (name i), SList [], Atom "Bool", sAnd [hw, hv]] | (i, (hv, hw)) <- zip [1 ..] hypotheses ]
     in case finish penv d st (Just (goal == Answers)) (given <> goalIs v w) of
          Right step | null (duplicateDeclarations step.obPreamble) -> Just $
            step.obPreamble
              <> [ SList [Atom "assert", Atom (name i)] | (i, _) <- zip [1 ..] hypotheses ]
              <> [ SList [Atom "assert", SList [Atom "not", SList [Atom "and", Atom definedSymbol, Atom goalSymbol]]], SList [Atom "check-sat"] ]
          _ -> Nothing

  -- the value around a place, for what is put there: its other fields are the
  -- same constants each time
  surroundings env srt = \case
    [] -> pure pure
    i : path -> case ctorsOfSort penv srt of
      [(c, fields)] | (before, (_, f) : later) <- splitAt i fields -> do
        xs <- traverse (constant env . snd) before
        ys <- traverse (constant env . snd) later
        inner <- surroundings env f path
        pure \x -> inner x >>= \y -> build env c (xs <> [y] <> ys)
      _ -> pure pure

  build _ c ts | null ts = pure (Con 0 always c [])
               | otherwise = fresh <&> \n -> Con n always c ts

  constant env srt = do
    n <- fresh
    ty <- sortText env srt
    v <- declare ("|l4.any." <> Text.pack (show n) <> "|") ty
    pure (Val v always srt)

-- | How many places of one input are tried.
maxInductions :: Int
maxInductions = 3

-- | Lower at a depth, or, where writing the question out takes more work than
-- is allowed and recursion is part of it, at half of it, and so on.
lowerWithin :: ProveEnv -> Int -> (Env -> L a) -> (Int, a, LState)
lowerWithin = lowerCalls WrittenOut

lowerCalls :: Calls -> ProveEnv -> Int -> (Env -> L a) -> (Int, a, LState)
lowerCalls calls penv depth act
  | st.lsSpent && st.lsRecursed && depth > 1 = lowerCalls calls penv (depth `div` 2) act
  | otherwise = (depth, a, st)
 where
  (a, st) = runState (for_ calendar (\(name, f) -> define (Entry [name] [f])) >> act (newEnv penv depth calls) <* oneClock) emptyState

bindInputs :: Env -> [Input] -> L (Map Unique Bound)
bindInputs env inputs = MapLazy.fromList . concat <$> for inputs \i -> case i.inNames of
  [] -> pure []
  r : _ -> do
    let srt = sortOf env.enProve Map.empty i.inType
    sym <- symbolFor "l4_" (getUnique r, []) (nameOf r)
    freeVar env (getUnique r) (nameOf r) srt sym
    pure [ (getUnique r', Now (Val (Atom sym) always srt)) | r' <- i.inNames ]

-- | Where one name is that of more than one input, say which each is by the
-- line that declares it, and by its file too where the lines are the same.
toldApart :: ProveEnv -> [FreeVar] -> [FreeVar]
toldApart penv free = [ fv { fvWhere = if length (namesakes fv) > 1 then said fv else "" } | fv <- free ]
 where
  namesakes fv = filter ((== fv.fvName) . (.fvName)) free
  lineOf :: FreeVar -> Maybe Int
  lineOf fv = (.start.line) <$> (Map.lookup fv.fvUnique penv.peEntities >>= rangeOf . fst)
  said fv = case lineOf fv of
    Nothing -> ""
    Just n ->
      let file = Text.takeWhileEnd (/= '/') (fromNormalizedUri fv.fvUnique.moduleUri).getUri
          alsoThere = length (filter ((== Just n) . lineOf) (namesakes fv)) > 1
      in " (line " <> Text.pack (show n) <> (if alsoThere then " of " <> file else "") <> ")"

-- | The script's declarations: what the last commands read, directly or
-- through another definition, and nothing else. A REFUSE counts as an answer,
-- as none, or, where that is not said, as either.
finish :: ProveEnv -> Int -> LState -> Maybe Bool -> [SExpr] -> Either Text Obligation
finish penv depth st0 refusalAnswers goals = do
  let free = toldApart penv (reverse st0.lsFree)
      roots = foldMap symbolsIn goals <> Set.fromList (map (.fvSymbol) free)
      (needed, wanted) = foldl' keep ([], roots) st0.lsDefs
      keep (acc, want) (Entry names cmds)
        | any (`Set.member` want) names = (cmds <> acc, want <> foldMap symbolsIn cmds)
        | otherwise = (acc, want)
      env = newEnv penv depth WrittenOut
      st = execState (closeTypes env) st0
  when (length st.lsTypeOrder > maxTypes || any tooLargeSort (Map.keys st.lsTypes)) $ Left "a type that holds itself at ever larger parameters, which has no end"
  case uninhabitedTypes st.lsTypes of
    [] -> pure ()
    s : _ -> Left ("the type `" <> sortName penv s <> "` contains itself and has no other form, which the solver cannot represent")
  let texts = Map.toAscList st.lsTexts
      past = Set.intersection (Set.fromList [withinSymbol, endsSymbol]) wanted
      deep = not (Set.null past)
      script =
        [ SList [Atom "set-option", Atom ":produce-models", Atom "true"]
        , SList [Atom "set-logic", Atom "ALL"] ]
        <> datatypes st
        <> [ SList [Atom "define-fun", v, SList [], Atom "Real", realLit (fromInteger k)]
           | (k, (_, v)) <- zip [1 ..] texts, Atom a <- [v], Set.member a wanted ]
        <> [ SList [Atom "declare-const", Atom symbol, Atom "Bool"] | symbol <- Set.toList past ]
        <> [ case refusalAnswers of
               Just answers -> SList [Atom "define-fun", Atom answersSymbol, SList [], Atom "Bool", if answers then tru else fls]
               Nothing -> SList [Atom "declare-const", Atom answersSymbol, Atom "Bool"]
           | Set.member answersSymbol wanted ]
        <> needed
        <> order
        <> goals
      order = orderOfDates (take maxOrdered [ x | (_, _, x) <- reverse st.lsAnchors, inScript x ])
      inScript x = (let (d, m, y) = x.daParts in symbolsIn (SList ([x.daSerial, d, m, y] <> toList x.daIsDay))) `Set.isSubsetOf` wanted
      preamble = script <> [ year | Set.member calendarLeap wanted, Just year <- [oneCycle script] ]
  when (exceedsAtoms script) $ Left tooLarge
  let -- what an unknown the question depends on was worked out from is read too
      read' = foldl' readFor wanted st.lsDefs
      readFor want (Entry names cmds)
        | any (`Set.member` want) names = want <> foldMap symbolsIn cmds <> foldMap (fst . givenTo) names
        | otherwise = want
      givenTo name = fromMaybe mempty (Map.lookup name st.lsGapOf >>= (`IntMap.lookup` st.lsGiven))
      whole = wholeTypes penv (st.lsWhole <> foldMap (snd . givenTo) (Set.intersection read' (Map.keysSet st.lsGapOf)))
      unread = [ (f, srt, cs)
               | (cs, cds) <- Map.toList st.lsTypes, not (Set.member cs whole)
               , cd <- cds, (Just f, srt, sel) <- zip3 cd.cdNames cd.cdFields cd.cdSelectors
               , not (Set.member sel read') ]
      inputTypes = wholeTypes penv (Set.fromList (map (.fvSort) free))
      gaps = nubOrd $
        [ g | (name, i) <- Map.toList st.lsGapOf, Set.member name wanted, Just g <- [IntMap.lookup i st.lsGaps] ]
        <> [ g | deep, g <- IntMap.elems st.lsGaps, g.gapDeep ]
  pure Obligation
    { obPreamble  = preamble
    , obOrder     = order
    , obFree      = free
    , obDatatypes = st.lsTypes
    , obZone      = clocksOf penv
    , obUnread    = Set.fromList [ getUnique f | (f, _, _) <- unread ]
    , obIgnored   = nubOrd [ (nameOf f, t) | (f, SOther t, cs) <- unread, Set.member cs inputTypes, t /= "" ]
    , obGaps      = gaps
    , obDepth     = depth
    , obDeep      = deep
    , obPast      = past
    , obRefuses   = isNothing refusalAnswers && Set.member answersSymbol wanted
    , obCautious  = st.lsCautious
    , obNonLinear = st.lsNonLinear
    , obLiterals  = Set.toList st.lsNumbers
    , obDates     = Set.toList st.lsDates
    , obTexts     = map fst texts
    , obTextOrder = st.lsTextOrder
    , obReached   = st.lsReached
    }

-- | How many dates the script says the order of: it says it of each two.
maxOrdered :: Int
maxOrdered = 8

-- | How many datatypes a script may declare.
maxTypes :: Int
maxTypes = 2000

-- | A type at parameters larger than anyone writes. One that holds itself at
-- twice its own parameters gets there in a few steps.
tooLargeSort :: Sort -> Bool
tooLargeSort s = not (null (drop 200 (go s)))
 where
  go = \case
    SData _ ss -> () : concatMap go ss
    _ -> [()]

-- | Declare the types of the fields of the types declared so far.
closeTypes :: Env -> L ()
closeTypes env = go Set.empty
 where
  go done = do
    known <- gets (.lsTypes)
    let new = [ s | s <- Map.keys known, not (Set.member s done) ]
        fields = nubOrd [ f | s <- new, cd <- Map.findWithDefault [] s known, f@(SData _ _) <- cd.cdFields ]
    for_ fields (ctorsOf env)
    unless (null new || Map.size known > maxTypes || any tooLargeSort new) $ go (done <> Set.fromList new)

datatypes :: LState -> [SExpr]
datatypes st = case reverse st.lsTypeOrder of
  [] -> []
  ts ->
    [ SList
        [ Atom "declare-datatypes"
        , SList [ SList [Atom t, Atom "0"] | (_, t) <- ts ]
        , SList [ SList (map ctorDecl (Map.findWithDefault [] s st.lsTypes)) | (s, _) <- ts ]
        ]
    ]
 where
  names = Map.fromList st.lsTypeOrder
  ctorDecl cd = case cd.cdFields of
    [] -> SList [Atom cd.cdSymbol]
    _  -> SList (Atom cd.cdSymbol : [ SList [Atom s, Atom (sortOfField f)] | (s, f) <- zip cd.cdSelectors cd.cdFields ])
  sortOfField = \case
    SBool -> "Bool"
    SDate -> "Int"
    s@(SData _ _) -> Map.findWithDefault "Real" s names
    _ -> "Real"

-- | Every type held by one of these, through its fields.
wholeTypes :: ProveEnv -> Set Sort -> Set Sort
wholeTypes penv = go Set.empty . Set.toList
 where
  go seen [] = seen
  go seen (s : more)
    | Set.member s seen || Set.size seen > maxTypes = go seen more
    | otherwise = go (Set.insert s seen) (concatMap (map snd . snd) (ctorsOfSort penv s) <> more)

-- | The types, among those the script declares, that have no finite value: one
-- has one when some constructor of it has fields that all have one. z3
-- rejects a script that declares one ("datatype is not well-founded"), even
-- when it is only a field of a type that does have values.
uninhabitedTypes :: Map Sort [CtorDef] -> [Sort]
uninhabitedTypes ts = [ s | s <- Map.keys ts, not (Set.member s (grow Set.empty)) ]
 where
  grow acc =
    let acc' = Set.fromList [ s | (s, cds) <- Map.toList ts, any (all (inhabited acc) . (.cdFields)) cds ]
    in if acc' == acc then acc else grow acc'
  inhabited acc = \case
    s@(SData _ _) -> Set.member s acc
    _ -> True

tooLarge :: Text
tooLarge = "too large to send to a solver: written out in full, the question would be far bigger than this command will handle"

-- | Is the script bigger than the limit? It stops counting at the limit, so a
-- script far past it is not walked to its end.
exceedsAtoms :: [SExpr] -> Bool
exceedsAtoms cmds = spendAll maxAtoms cmds < 0
 where
  spendAll b [] = b
  spendAll b (x : xs) | b < 0 = b
                      | otherwise = spendAll (spend b x) xs
  spend b _ | b < 0 = b
  spend b (Atom _) = b - 1
  spend b (SList ys) = spendAll (b - 1) ys

----------------------------------------------------------------------------
-- A decision's conditions
----------------------------------------------------------------------------

-- | A decision's conditions over its parameters, for @l4 coverage@'s search
-- for an input that reaches each combination of them.
data AtomSpace = AtomSpace
  { asSpace  :: !Obligation
    -- ^ 'obFree' holds the parameters, in order; the datatypes and literals
    -- are what the candidates are drawn from
  , asPoint  :: Int -> SExpr
    -- ^ after 'obPreamble', the condition with this position, from 0: TRUE or
    -- FALSE at every input. One that gives no value at an input, as it raises
    -- or REFUSEs there, has some value to the solver. So an @unsat@ means that
    -- no input does, and at every input there are values that no @unsat@ rules
    -- out.
  , asGives  :: Int -> SExpr
    -- ^ whether that condition gives a value, as 'asPoint' names it
  , asAlways :: Bool
    -- ^ every condition gives a value at every input
  , asScript :: Meeting -> [SExpr]
    -- ^ the commands, after 'obPreamble', that ask for an input of these
  }

-- | Inputs, by what the conditions are there: TRUE, FALSE, or, as 'Nothing',
-- without a value.
data Meeting
  = Exactly [Maybe Bool]
    -- ^ where each is this
  | WhereGiven [Bool] [[Maybe Bool]]
    -- ^ where each that has a value has this one, and one has, and they are
    -- none of these
  | NoneOf [[Maybe Bool]]
    -- ^ where one has no value, and they are none of these; and what they are

lowerAtoms, lowerAtomsLoosely :: ProveEnv -> Int -> [Input] -> Text -> [Expr Resolved] -> Either Text AtomSpace
lowerAtoms = lowerAtomsBy id
-- | ... read 'loosely': where it finds no input, there is none.
lowerAtomsLoosely = lowerAtomsBy loosely

lowerAtomsBy :: (forall a. L a -> L a) -> ProveEnv -> Int -> [Input] -> Text -> [Expr Resolved] -> Either Text AtomSpace
lowerAtomsBy reading penv depth inputs rule atoms = do
  let (d, terms, st) = lowerWithin penv depth \env -> do
        locals <- bindInputs env inputs
        reading (conditionsIn env locals inputs rule atoms)
      name k i = "|l4." <> k <> "." <> Text.pack (show (i :: Int)) <> "|"
      goals = concat
        [ [ SList [Atom "define-fun", Atom (name "point" i), SList [], Atom "Bool", v]
          , SList [Atom "define-fun", Atom (name "gives" i), SList [], Atom "Bool", w] ]
        | (i, (v, w)) <- zip [1 ..] terms ]
  ob <- finish penv d st Nothing goals
  case duplicateDeclarations ob.obPreamble of
    [] -> pure ()
    ds -> Left ("encoding defect: the script would declare " <> Text.intercalate ", " ds <> " twice")
  let point i = Atom (name "point" (i + 1))
      given i = Atom (name "gives" (i + 1))
      count = length terms
      is i b = if b then point i else sNot (point i)
      each vs = sAnd (concat [ maybe [sNot (given i)] (\b -> [given i, is i b]) v | (i, v) <- zip [0 ..] vs ])
  pure AtomSpace
    { asSpace = ob
    , asPoint = point
    , asGives = given
    , asAlways = all ((== tru) . snd) terms
    , asScript = \meeting ->
        -- a REFUSE gives no value to any condition
        [ SList [Atom "assert", SList [Atom "not", Atom answersSymbol]] | ob.obRefuses ]
        <> [ SList [Atom "assert", Atom endsSymbol] | Set.member endsSymbol ob.obPast ]
        <> map (\x -> SList [Atom "assert", x]) (case meeting of
             Exactly vs -> [each vs]
             WhereGiven bs known -> sOr [ given i | (i, _) <- zip [0 ..] bs ] : [ sImplies (given i) (is i b) | (i, b) <- zip [0 ..] bs ] <> map (sNot . each) known
             NoneOf known -> sNot (sAnd (map given [0 .. count - 1])) : map (sNot . each) known)
        <> [ SList [Atom "check-sat"]
           , SList [Atom "get-value", SList (map (Atom . (.fvSymbol)) ob.obFree <> case meeting of
               NoneOf _ -> concat [ [given i, point i] | i <- [0 .. count - 1] ]
               _ -> [])] ]
    }

-- | Each of these: its value, and whether it gives one.
conditionsIn :: Env -> Map Unique Bound -> [Input] -> Text -> [Expr Resolved] -> L [(SExpr, SExpr)]
conditionsIn env locals inputs rule atoms =
  -- what is known to give a value comes first: a call in it that is met again
  -- gives one there too
  map snd . sortOn fst <$> for (sortOn (Down . fst) [ (answersOf env.enProve (AnyFunction (typesOfInputs inputs)) (map getUnique (concatMap (.inNames) inputs)) a, (i, a)) | (i, a) <- zip [0 :: Int ..] atoms ]) \(answers, (i, a)) -> do
    modify' \known -> known { lsAnswers = answers > Perhaps }
    (v, w) <- lowerExpr env (startCtx rule) { cxLocals = locals } a >>= asSort env (startCtx rule) SBool
    pure (i, (v, if answers == Always then tru else w.gives))

-- | The question at which inputs it matters how a day is counted that a month
-- does not have, as 31 January and a month: as the rules count it ('Counted'), or
-- the other way, which is the first day of the next month where they take the
-- last of its own, and that last day where they run on into the next.
data MissingDay = MissingDay
  { mdSpace  :: Obligation
  , mdCounted :: Set Counted
    -- ^ how the rules count it
  , mdScript :: [SExpr]
    -- ^ asks for the inputs, and for each condition whether it matters there, and
    -- what it is as the rules count it
  }

-- | ... to one of these conditions. 'Nothing' where no date is built on the day
-- of another, or what comes of it is not known in full.
lowerMissingDay :: ProveEnv -> Int -> [Input] -> Text -> [Expr Resolved] -> Maybe MissingDay
lowerMissingDay penv depth inputs rule atoms = do
  let (d, both, st) = lowerWithin penv depth \env -> do
        locals <- bindInputs env inputs
        asItIs <- conditionsIn env locals inputs rule atoms
        gets (Set.null . (.lsMissing)) >>= \case
          True -> pure []
          False -> do
            modify' \known -> known { lsCalls = Map.empty, lsForced = Map.empty }
            zip asItIs <$> conditionsIn env { enProve = penv { peOtherwise = True } } locals inputs rule atoms
      name k i = "|l4." <> k <> "." <> Text.pack (show (i :: Int)) <> "|"
      turns = [ sAnd [w, w', sNot (sEq v v')] | ((v, w), (v', w')) <- both ]
      asked = [ Atom (name k i) | i <- [1 .. length both], k <- ["turns", "point"] ]
  guard (any (/= fls) turns)
  ob <- either (const Nothing) Just $ finish penv d st Nothing $ concat
    [ [ SList [Atom "define-fun", Atom (name "turns" i), SList [], Atom "Bool", t]
      , SList [Atom "define-fun", Atom (name "point" i), SList [], Atom "Bool", v] ]
    | (i, t, ((v, _), _)) <- zip3 [1 ..] turns both ]
  guard (null ob.obGaps)
  pure MissingDay
    { mdSpace = ob
    , mdCounted = st.lsMissing
    , mdScript = ob.obPreamble <> map (\x -> SList [Atom "assert", x])
        ( sOr [ Atom (name "turns" i) | i <- [1 .. length both] ] : map sNot (limitsOf ob) <> inPlainValues ob )
        <> [ SList [Atom "check-sat"], SList [Atom "get-value", SList (map (Atom . (.fvSymbol)) ob.obFree <> asked)] ]
    }

-- | That the inputs are easy to read, as those of an example should be where they
-- can: dates of 1900 to 2099, numbers that are whole and not below 0, and times
-- of one day without parts of a second.
inPlainValues :: Obligation -> [SExpr]
inPlainValues = ofInputs \v -> \case
  SDate -> [sCompare ">=" v (intLit (day 1900)), sCompare "<" v (intLit (day 2100))]
  SReal -> [sIsInt v, sCompare ">=" v (realLit 0)]
  SOther "TIME" -> sIsInt v : withinTheDay v
  SOther "DATETIME" -> [sCompare ">=" v (toReal (intLit (day 1900))), sCompare "<" v (toReal (intLit (day 2100))), sIsInt (sTimes v (realLit 86400))]
  _ -> []
 where
  day y = serialOfDay (Time.fromGregorian y 1 1)

-- | What to ask of the inputs besides, one after the other, where what the solver
-- took for them cannot be written in L4: others may do.
inOtherValues :: [Obligation -> [SExpr]]
inOtherValues = [inPlainValues, inWrittenValues]

-- | That each TIME in the inputs is one that L4 can write: not a leap second
-- within the day, which only TOTIME reads.
inWrittenValues :: Obligation -> [SExpr]
inWrittenValues = ofInputs \v -> \case
  SOther "TIME" -> [sOr [sCompare ">=" v (realLit (lastMinute * clockStep)), noLeapSecond v]]
  _ -> []

-- | This of every input, and of every part of one, to a depth of two.
ofInputs :: (SExpr -> Sort -> [SExpr]) -> Obligation -> [SExpr]
ofInputs of' ob = concat [ go (2 :: Int) (Val (Atom fv.fvSymbol) always fv.fvSort) | fv <- ob.obFree ]
 where
  go fuel = \case
    Val v _ srt -> case of' v srt of
      [] | fuel > 0, Just cds <- Map.lookup srt ob.obDatatypes ->
            [ sImplies (testerOf cds cd v) (sAnd inner)
            | cd <- cds, let inner = concat [ go (fuel - 1) (fieldOf cd i (Val v always srt)) | i <- [0 .. length cd.cdFields - 1] ], not (null inner) ]
      said -> said
    _ -> []
