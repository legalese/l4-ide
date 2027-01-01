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
module L4.Ledger.Calendar
  ( CalendarEdge (..)
  , calendarEdges
  , calendarRefusal
  ) where

import Base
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
  }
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
      in map (edgeOf who s) (edgesIn s e) <> go (Set.union seen (Set.fromList new)) (rest <> next)

    edgeOf who s (keyword, range) = MkCalendarEdge
      { rule = who
      , imported = s.name
      , line = (.start.line) <$> range
      , written = keyword <> maybe "" (between s.source) range
      }

-- | The limits of time written in an expression itself that are counted by the
-- calendar: the keyword that the range leaves out, and the range.
edgesIn :: Searched -> Expr Resolved -> [(Text, Maybe SrcRange)]
edgesIn s = concatMap here . toListOf (cosmosOf (gplate @(Expr Resolved)))
  where
    here = \ case
      Regulative _ d   -> foldMap opening d.opens <> foldMap deadline d.due <> foldMap ending d.until
      Ended _ ends _ _ -> concatMap ending ends
      _                -> []
    opening o = [ ("", rangeOf o) | isPeriod o.offset ]
    -- BEFORE takes a date, and never a period
    deadline = \ case
      l@(MkDeadline _ d _) -> [ ("", rangeOf l) | isPeriod d ]
      MkBefore _ _         -> []
    ending = \ case
      EndsUpon _ acts _             -> concatMap act acts
      EndsOnDay _ day notice back _ -> lastDay day <> foldMap act notice <> foldMap act back
    act a = foldMap opening a.opens <> foldMap deadline a.due
    lastDay = \ case
      OnDay _ _           -> []
      l@(AfterLength _ e) -> [ ("EXPIRES ", rangeOf l) | isPeriod e ]
    isPeriod e = case s.zonk <$> typeOf e of
      Just (TyApp _ n []) -> getUnique n == TCEnv.periodUnique
      _                   -> False
    typeOf e = case getAnno e ^. annInfo of
      Just (TypeInfo t _) -> Just t
      _                   -> Nothing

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
    [ place e <> " says " <> e.written <> ", a period that is counted from a day."
    , "The clock of a contract that is kept counts seconds from a number, and not days from a date,"
    , "so the contract would stop there and take no more events."
    , also more <> "Write the time in seconds, such as WITHIN 86400 for one day,"
    , "or run the contract with l4 run, and a #TRACE that starts AT a date."
    ])
  where
    place e = case e.rule of
      Nothing -> "The contract that was asked for"
      Just n  -> "`" <> n <> "` (" <> maybe "" (\ m -> "in the imported file " <> m <> ", ") e.imported
        <> maybe "line not known" (\ l -> "line " <> Text.pack (show l)) e.line <> ")"
    also more = case length more of
      0 -> ""
      1 -> "One more place in the contract counts by the calendar. "
      n -> Text.pack (show n) <> " more places in the contract count by the calendar. "
