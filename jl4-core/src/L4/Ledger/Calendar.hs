-- | Which contracts cannot be kept, because a part of them counts by the
-- calendar (legalese/l4-ide#1639).
--
-- The clock of a kept contract is a number: the service counts whole seconds
-- from 1970, and an instance's opening is @#TRACE c AT \<number\>@. A period in
-- days, weeks, months or years is counted from a day, so the evaluator refuses
-- one on a clock that did not start at a date, and it does so only when it
-- comes to it. A contract with @WITHIN 2 months@ was therefore made into an
-- instance, and then no event could ever be kept; and where the period stands
-- in a later part, the first events were kept and the instance then stuck for
-- good.
--
-- So the ledger asks here before it makes an instance. The answer is read from
-- what is written: from the contract that the instance names, through every
-- rule that it names, and so on, in the contract's own file and the files it
-- imports. Nothing is run. A contract that reaches a period only on a branch
-- that is never taken is refused too. A rule that the contract does not reach
-- is not looked at, so a file with such a contract still gives instances of
-- its others.
--
-- A limit that names a day is refused too: @BEFORE@ and @AFTER@ a date, a
-- @WITHIN@ or an @AFTER@ counted @OF@ a date, and @EXPIRES ON@ a date. Here the
-- evaluator refuses only the last. It reads any other date as its day number,
-- and a clock of seconds passed every day number long ago. So a duty due
-- @BEFORE@ a day sixty years ahead was in breach at its first event, a ban
-- until that day was over at once, and an act that breaks it was no breach; a
-- permission that opens @AFTER@ that day was open at once. Nothing said so.
--
-- What is asked of a limit is its type, a period or a date, so no name, field,
-- input or import hides one. A day that was turned into a number first, with
-- @DATE_SERIAL@ or the @Day@ of the date library, is a number like any other
-- here and is not found: whether such a number counts days or seconds cannot be
-- read off it, and a sum that works out the right second is right.
--
-- A contract that reads the day is refused as well: @TODAY@, @NOW@,
-- @CURRENTTIME@ or @RULES EFFECTIVE DATE@, which is today where no date is set
-- for it, anywhere in it and not only in a limit (legalese/l4-ide#1707). A
-- date set around the whole contract does not reach its limits, so it is no
-- exception. An act that reads the day is refused when it is proposed
-- ('dayReadBy').
-- A kept contract is worked out from all its events again at every request, and
-- these are then the day and the hour of the request and not of the act. So a
-- payment that was in time was owed again a month later, and a ban that had been
-- broken was in force again.
module L4.Ledger.Calendar
  ( CalendarEdge (..)
  , Counts (..)
  , calendarEdges
  , calendarRefusal
  , dayReadBy
  ) where

import Base
import Control.Applicative ((<|>))
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Base.Text as Text
import Optics (cosmosOf, gplate, toListOf, (^.))

import L4.Annotation (HasSrcRange (..), getAnno)
import L4.Import.Resolution (ResolvedImport (..), TypeCheckWithDepsResult (..))
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Syntax
import L4.TypeCheck (CheckResult (..), applyFinalSubstitution)
import qualified L4.TypeCheck.Environment as TCEnv

-- | A limit of time that is counted by the calendar, and where it is written.
data CalendarEdge = MkCalendarEdge
  { rule     :: !(Maybe Text)
    -- ^ the rule it is written in; 'Nothing' when it is written in the contract
    -- expression that the instance was asked for with
  , imported :: !(Maybe Text)
    -- ^ the imported module the rule is in; 'Nothing' for the contract's file
  , line     :: !(Maybe Int)
  , written  :: !Text
    -- ^ as its author wrote it, @WITHIN 2 months@
  , counts   :: !Counts
  }
  deriving stock (Eq, Show)

-- | How a limit of time is counted by the calendar.
data Counts
  = ByPeriod  -- ^ in days, weeks, months or years, from a day
  | ByDay     -- ^ it names a day
  | ByReading -- ^ it reads the day or the hour on which the contract is worked out
  deriving stock (Eq, Show)

-- | A module as it is searched: its name when it is imported, its source, and
-- what its type checker found each type to be.
data Searched = MkSearched
  { name   :: !(Maybe Text)
  , source :: !Text
  , zonk   :: !(Type' Resolved -> Type' Resolved)
  }

-- | Every limit of time that the contract may come to and that is counted by
-- the calendar, in the order in which the rules are reached. The source is that
-- of the checked module.
calendarEdges :: Text -> TypeCheckWithDepsResult -> Expr Resolved -> [CalendarEdge]
calendarEdges src r contract = go Set.empty [(Nothing, own, contract)]
  where
    own = MkSearched {name = Nothing, source = src, zonk = applyFinalSubstitution r.tcdSubstitution r.tcdUri}
    searched =
      (own, r.tcdModule)
        : [ ( MkSearched
                { name = Just i.riModuleName
                , source = i.riSource
                , zonk = applyFinalSubstitution i.riTypeChecked.substitution i.riUri
                }
            , i.riTypeChecked.program )
          | i <- r.tcdResolvedImports ]
    -- every top-level rule, under the unique that all its names share; a
    -- computed field of a record is one of them by now
    rules = Map.fromList
      [ (getUnique n, (nameToText (getActual n), s, body))
      | (s, m) <- searched
      , MkDecide _ _ (MkAppForm _ n _ _) body <- foldTopLevelDecides (: []) m ]

    go _ [] = []
    go seen ((who, s, e) : rest) =
      let new = nubOrd [ u | n <- toList e, let u = getUnique n, Set.notMember u seen, Map.member u rules ]
          next = [ (Just n, s', body) | u <- new, Just (n, s', body) <- [Map.lookup u rules] ]
      in map (edgeOf who s) (edgesIn s e <> readingsIn e) <> go (Set.union seen (Set.fromList new)) (rest <> next)

    edgeOf who s (keyword, range, counts) = MkCalendarEdge
      { rule = who
      , imported = s.name
      , line = (.start.line) <$> range
      , written = keyword <> maybe "" (between s.source) range
      , counts
      }

-- | The limits of time written in an expression itself that are counted by the
-- calendar: the keyword that the range leaves out, the range, and how it is
-- counted.
edgesIn :: Searched -> Expr Resolved -> [(Text, Maybe SrcRange, Counts)]
edgesIn s = concatMap here . toListOf (cosmosOf (gplate @(Expr Resolved)))
  where
    here = \ case
      Regulative _ d   -> foldMap opening d.opens <> foldMap deadline d.due <> foldMap ending d.until <> foldMap joinLine d.join
      Ended _ ends _ _ -> concatMap ending ends
      _                -> []
    opening o = edge "" o (byType o.offset <|> (o.anchor >>= ofDay))
    deadline = \ case
      l@(MkDeadline _ d anchor) -> edge "" l (byType d <|> (anchor >>= ofDay))
      l@(MkBefore _ _)          -> edge "" l (Just ByDay) -- it takes a date only
    ofDay = \ case
      AnchorAt _ e -> byType e
      _            -> Nothing -- an instant of the contract's own clock
    joinLine = \ case
      JoinOnce _ _ due -> foldMap deadline due
      JoinUpon _ _ due -> foldMap deadline due
    ending = \ case
      EndsUpon _ acts _             -> concatMap act acts
      EndsOnDay _ day notice back _ -> lastDay day <> foldMap act notice <> foldMap act back
    act a = foldMap opening a.opens <> foldMap deadline a.due
    lastDay = \ case
      l@(OnDay _ e)       -> edge "EXPIRES " l (byType e)
      l@(AfterLength _ e) -> edge "EXPIRES " l (byType e)
    edge keyword l = maybe [] \ counts -> [(keyword, rangeOf l, counts)]
    byType e = case s.zonk <$> typeOf e of
      Just (TyApp _ n [])
        | getUnique n == TCEnv.periodUnique -> Just ByPeriod
        | getUnique n == TCEnv.dateUnique   -> Just ByDay
      _ -> Nothing
    typeOf e = case getAnno e ^. annInfo of
      Just (TypeInfo t _) -> Just t
      _                   -> Nothing

-- | Where an expression itself reads the day or the hour.
readingsIn :: Expr Resolved -> [(Text, Maybe SrcRange, Counts)]
readingsIn e =
  [ ("", rangeOf (getActual n), ByReading)
  | n <- readsTheDay e ]

-- | The names in an expression that are another thing on another day.
readsTheDay :: Expr Resolved -> [Resolved]
readsTheDay e =
  [ n | n <- toList e
  , getUnique n `elem` [TCEnv.todaySerialUnique, TCEnv.nowSerialUnique, TCEnv.currentTimeUnique, TCEnv.rulesEffectiveDateUnique] ]

-- | Why an act is not kept, when its own words read the day: it is replayed
-- with every later request, and would then say another day.
dayReadBy :: Expr Resolved -> Maybe Text
dayReadBy event = case readsTheDay event of
  [] -> Nothing
  n : _ -> Just ("The act says " <> nameToText (getActual n) <> ", which would be another day whenever the contract is worked out again. Write the day itself, such as YMD 2027 6 1.")

-- | The text a range covers, on one line. The end column of a range is the one
-- after its last character.
between :: Text -> SrcRange -> Text
between src range = Text.unwords (Text.words (Text.unlines (cut (zip [1 ..] (Text.lines src)))))
  where
    begins = range.start
    ends = range.end
    cut ls =
      [ (if n == begins.line then Text.drop (begins.column - 1) else id) ((if n == ends.line then Text.take (ends.column - 1) else id) l)
      | (n, l) <- ls, n >= begins.line, n <= ends.line ]

-- | Why no instance is made of this contract, when a limit of time in it is
-- counted by the calendar. It names the first one, in the order in which the
-- rules are reached, and says how many more there are.
calendarRefusal :: Text -> TypeCheckWithDepsResult -> Expr Resolved -> Maybe Text
calendarRefusal src r contract = case calendarEdges src r contract of
  [] -> Nothing
  e : more -> Just (Text.unwords
    [ place e <> " says " <> e.written <> case e.counts of
        ByPeriod  -> ", a period that is counted from a day."
        ByDay     -> ", which names a day."
        ByReading -> ", which is the day or the hour on which the contract is worked out, and not that of an act."
    , case e.counts of
        ByPeriod  -> "The clock of a contract that is kept counts seconds from a number, and not days from a date, so the contract would stop there and take no more events."
        ByDay     -> "The clock of a contract that is kept counts seconds from a number, and L4 does not say yet which day a second is on, so the day cannot be compared with it."
        ByReading -> "A contract that is kept is worked out from all its events again at every request, so what has already happened would change with the day."
    , also more <> case e.counts of
        ByPeriod  -> "Write the time in seconds, such as WITHIN 86400 for one day,"
        ByDay     -> "Write the day as its seconds since the start of 1970, such as WITHIN 0 OF 3799958400 for a limit at the start of 1 June 2090 (UTC),"
        ByReading -> "Let the act say its day, such as pay HAS `paid on` IS A DATE, or give the day as an input when the contract is made,"
    , case e.counts of
        ByReading -> "or run the contract with l4 run."
        _         -> "or run the contract with l4 run, and a #TRACE that starts AT a date."
    ])
  where
    place e = case e.rule of
      Nothing -> "The contract that was asked for"
      Just n  -> "`" <> n <> "` (" <> maybe "" (\ m -> "in the imported file " <> m <> ", ") e.imported
        <> maybe "line not known" (\ l -> "line " <> Text.pack (show l)) e.line <> ")"
    also more = case length more of
      0 -> ""
      1 -> "One more place in the contract counts by the calendar or reads the day. "
      n -> Text.pack (show n) <> " more places in the contract count by the calendar or read the day. "
