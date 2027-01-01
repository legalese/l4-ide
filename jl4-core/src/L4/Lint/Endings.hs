-- | What the checker says about the lines that end a running part of a contract,
-- @UNTIL@ and @EXPIRES@ (specs/todo/UNTIL-SPEC.md, the conditions of cards UNTIL
-- and OWED). A whole-module pass over the resolved tree, because it follows the
-- names a part uses.
--
-- An ending says little about what it leaves behind, so most of this is about
-- what a reader would not guess:
--
-- * 'PerformanceUnpaid': a duty that follows from somebody else's performance, a
--   price for a delivery, is dropped when the part is ended before it is due. A
--   duty after a failure is kept, and one that follows from the same party's own
--   act (next month's service) is what an ending is for. The clause to write beside
--   the part waits for the act with a @MAY@: the duty stays in the part, and a @MUST@
--   beside it would be owed after the part had ended. Said where the duty is a side
--   of an @ROR@, the clause is not, and the other side does not free the price.
-- * 'InstalmentDropped': a remedy is kept until the party in breach has done what it
--   asks, so a second payment written after the first, in its @HENCE@, is dropped.
--   Not said of a remedy that leads back into the contract, which an ending is to
--   stop.
-- * 'FollowsDropped': what follows an ending goes the same way when a part round
--   it is ended.
-- * 'RoundKeptByLest': a @LEST@ that leads back to the rule it stands in, other
--   than through the @HENCE@ of a duty of the party who failed. What a @LEST@
--   led to is kept, so the round it leads back to can outlast the ending. Not
--   said where the ending is inside that rule.
-- * 'WindowOnPower': a time on an ending line limits when the act may be used, and
--   is easy to read as the time when the part ends.
-- * 'BanForbidsEnding': the act that ends the part is one that the part forbids,
--   and is then no breach (card CLOSING). Only where the two are plainly one act:
--   with a @PROVIDED@ on either, nothing is said.
-- * 'EndsAtAnything': the ending line names no act, but a new name, which any act
--   matches.
-- * 'ExitByRor': a contract that somebody may leave, written with @ROR@: leaving
--   then counts as performing, and an earlier breach is forgotten. Where the permission
--   has a date, it lapses when the date is over, and a permission that lapses is
--   fulfilled, so the whole @ROR@ is, and the duty beside it goes with it.
-- * 'BanEndsWithTerm': a ban in a part that an @EXPIRES@ or an @UNTIL@ ends goes with
--   it. A ban on subletting should end with the lease and a duty of secrecy should
--   not, and the checker cannot tell which this is. Not said of the shorthand
--   @SHANT … UNTIL@, which is there to end a ban, nor of a ban that stands again after
--   the part, in its @HENCE@ or beside it.
-- * 'DutyAfterLastDay': a duty that is dated after the last day of its term: it is
--   dropped when the term ends. Said only where the day and the time (@WITHIN b@, or
--   @AFTER a WITHIN b@, which is @a + b@) are plain numbers, or names of rules that
--   have no inputs and are plain numbers, and the duty starts with the term. Those
--   are a duty alone, a side of an @ROR@, a member of a @RAND@, a branch of an @IF@,
--   an arm of a @CONSIDER@, a rule with a @WHERE@ or a @LET@, a rule called with its
--   inputs named and what follows a @RECORD … HENCE@, in any depth, also inside an
--   ending that is inside the term, and a duty of @EVERY@ that has no @ONCE@ line.
--   'startsWith' says, for each form of expression, whether it is read.
module L4.Lint.Endings
  ( EndingNotice (..)
  , LeadsOn (..)
  , ActRole (..), Mind (..), LestAdvice (..)
  , Render (..)
  , endingNotices
  , dueOnALastDay
  , holdsEnding
  ) where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Base.Text as Text
import qualified Data.Ord as Ord
import qualified Optics

import L4.Annotation (HasSrcRange (..), emptyAnno)
import L4.Parser.SrcSpan (SrcRange (..))
import L4.Syntax

-- | A permission beside a duty that has something in its @HENCE@.
data LeadsOn = MkLeadsOn
  { dutyAt    :: Maybe SrcRange
    -- ^ the side of the @ROR@ that starts with a duty
  , following :: Maybe Text
    -- ^ what follows the permission, on one line. Nothing where it is more than one duty or
    -- one name, or where one line would change it
  , owed      :: Maybe Text
    -- ^ the other side, likewise. Nothing also where there is more than one other side
  , several   :: Bool
    -- ^ there is more than one other side
  }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

data EndingNotice
  = PerformanceUnpaid
    { site    :: Maybe SrcRange
      -- ^ the duty that is dropped
    , duty    :: Text
    , after   :: Text
      -- ^ the act it follows from, as @PARTY Seller DOES deliver@
    , beside  :: Text
      -- ^ the clause to write beside the part
    , mind    :: [Mind]
      -- ^ what that clause does not do by itself
    , ofAnOr  :: Bool
      -- ^ the duty that is waited for is a side of an @ROR@ in the part, and the clause is not
    , endedAt :: Maybe SrcRange
    }
  | InstalmentDropped
    { site    :: Maybe SrcRange
      -- ^ the second duty
    , duty    :: Text
    , after   :: Text
    , beside  :: Text
      -- ^ the two side by side
    , endedAt :: Maybe SrcRange
    }
  | FollowsDropped
    { site    :: Maybe SrcRange
      -- ^ what follows the inner ending
    , follows :: Text
    , again   :: Maybe Text
      -- ^ the clause to write beside the outer part, where one can be written that
      -- does the same
    , mind    :: [Mind]
    , endedAt :: Maybe SrcRange
      -- ^ the outer ending
    }
  | RoundKeptByLest
    { site    :: Maybe SrcRange
      -- ^ what follows the @LEST@
    , rule    :: Text
      -- ^ the rule it stands in, and leads back to
    , endedAt :: Maybe SrcRange
    }
  | WindowOnPower
    { site    :: Maybe SrcRange
    , window  :: Text
    , opens   :: Bool
      -- ^ it says from when, and not until when
    }
  | BanForbidsEnding
    { site    :: Maybe SrcRange
      -- ^ the ban
    , ban     :: Text
    , endedAt :: Maybe SrcRange
    }
  | EndsAtAnything
    { site    :: Maybe SrcRange
    , newName :: Text
    , doer    :: Text
    , role    :: ActRole
    }
  | ExitByRor
    { site    :: Maybe SrcRange
      -- ^ the permission to leave
    , exit    :: Text
    , heading :: Maybe Text
      -- ^ the ending line to write in its place, with the permission's time on it, on one
      -- line. Nothing where putting it on one line would change it
    , dated   :: Bool
      -- ^ the permission has a time, and lapses when it is over
    , byADay, byAnAct :: Bool
      -- ^ an ending stands over the @ROR@, and can end it before the permission lapses: a last
      -- day, or an act. A missed duty whose @LEST@ is still owed is then a breach
    , lestAdvice :: LestAdvice
      -- ^ what the notice says of the duty written as the @LEST@ of the permission
    , leadsOn :: Maybe LeadsOn
      -- ^ said where the permission leads on to something in its @HENCE@. 'exit' and
      -- 'heading' are then without that @HENCE@
    , ror     :: Maybe SrcRange
      -- ^ the whole @ROR@ that the permission is a side of
    , others  :: [Maybe SrcRange]
      -- ^ the other sides of that @ROR@
    }
  | BanEndsWithTerm
    { site    :: Maybe SrcRange
      -- ^ the ban
    , ban     :: Text
    , term    :: Bool
      -- ^ the part has a last day, and is a term; otherwise only an act ends it
    , endedAt :: Maybe SrcRange
    }
  | DutyAfterLastDay
    { site    :: Maybe SrcRange
      -- ^ the duty
    , duty    :: Text
    , due     :: Text
      -- ^ its time, as @WITHIN 15@
    , lastDay :: Text
      -- ^ the last day, as @EXPIRES ON 10@
    , lastNumber :: Rational
      -- ^ that day as a number, for choosing the earliest when more than one ending reaches the duty
    , ofAnOr  :: Bool
      -- ^ the duty is the whole of a side of an @ROR@; otherwise it is one duty among
      -- others in a side, or a member of a @RAND@, or alone
    , endedAt :: Maybe SrcRange
      -- ^ the line with the last day
    }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | What a notice of a permission with a time says of the duty beside it written as the
-- @LEST@ of the permission, with its time counted from the start. It is said only of one
-- duty with a plain @WITHIN n@ and nothing else (no @AFTER@, @BEFORE@, @HENCE@ or @LEST@
-- of its own, and a time), because a @LEST@ begins when the permission has lapsed.
data LestAdvice
  = NoLest
    -- ^ the duty is not of that kind: the notice says nothing of a @LEST@
  | LestPrinted [Text]
    -- ^ both times are plain numbers and the permission's is smaller: the lines to write
  | LestInWords
    -- ^ the permission's time is not a plain number, or printing the lines would change
    -- them: said in words, with the condition that the permission lapse before the duty's last day
  | LestTooLate
    -- ^ both times are plain numbers and the permission's is not smaller: as a @LEST@ the duty
    -- would begin after its own last day, and nobody could ever perform it
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | What an act in an ending line does.
data ActRole = EndsThePart | SetsTheLastDay | TakesItBack
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | What a clause taken out of a part has lost by it.
data Mind
  = InputsOutside [Text]
    -- ^ names that mean something only where the duty stood
  | OnlyOnce
    -- ^ the act can be done again, and the clause waits for one
  | NoTimeLimit
    -- ^ it still waits when the part has ended
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | How this module's texts are printed: 'L4.Print' cannot be imported here.
data Render = MkRender {expr :: Expr Resolved -> Text, pat :: Pattern Resolved -> Text, fulfilled :: Resolved, constructor :: Resolved -> Bool}

-- | Every notice of a module, each once however many endings reach it.
endingNotices :: Render -> Module Resolved -> [EndingNotice]
endingNotices render m = nubOrdOn key (map earliest raw)
  where
    raw = concatMap ofExpr everyExpr
    -- a duty that endings inside one another all reach is told of by the one whose last day is
    -- first, and once, as a duty and not as a side of an ROR where both are said of it
    earliest = \ case
      n@DutyAfterLastDay {} -> fromMaybe n (Map.lookup n.site firstOf)
      n                     -> n
    firstOf = Map.fromListWith (\ a b -> if (b.lastNumber, b.ofAnOr) < (a.lastNumber, a.ofAnOr) then b else a) [ (n.site, n) | n@DutyAfterLastDay {} <- raw ]
    key n = (constructorOf n, n.site)
    constructorOf = \ case
      PerformanceUnpaid {} -> 0 :: Int
      InstalmentDropped {} -> 6
      FollowsDropped {}    -> 1
      WindowOnPower {}     -> 2
      BanForbidsEnding {}  -> 3
      EndsAtAnything {}    -> 4
      ExitByRor {}         -> 5
      RoundKeptByLest {}   -> 7
      DutyAfterLastDay {}  -> 8
      BanEndsWithTerm {}   -> 9

    everyExpr = Optics.toListOf (Optics.gplate @(Expr Resolved) Optics.% Optics.cosmosOf (Optics.gplate @(Expr Resolved))) m
    defs = definitionsOf m
    -- every ROR that an EXPIRES can end, in its part or in a rule that the part names
    underALastDay = rorsUnder \ case { EndsOnDay {} -> True; EndsUpon {} -> False }
    -- and every ROR that an act can end
    underAnAct = rorsUnder \ case { EndsUpon {} -> True; EndsOnDay {} -> False }
    rorsUnder kind = Set.fromList
      [ rangeOf x | Ended _ ends part _ <- everyExpr, any kind ends, x@ROr {} <- reached defs part ]

    ofExpr e = case endedPart e of
      Ended ann ends part next ->
        concatMap ofLine ends
          <> concat [ ofPart (rangeOf ann) ends (rangeOf x `elem` atTheStart) (isJust (rangeOf x) && rangeOf x `elem` sidesOfAnOr) x | let atTheStart = map rangeOf (standing part), let sidesOfAnOr = map rangeOf (inAnOr part), x <- reached defs part ]
          <> instalments (rangeOf ann) part
          <> restarts (rangeOf ann) part
          <> lateDuties ends part
          <> (if isRegulative e then [] else bansEnded ann ends part next)
      ROr {} -> exits (rangeOf e) (sidesOf e)
      _ -> []

    ofLine line = (case line of { EndsUpon _ acts _ -> concatMap window acts; EndsOnDay {} -> [] })
      <> case line of
           EndsUpon _ acts _           -> concatMap (anything EndsThePart) acts
           EndsOnDay _ _ notice back _ -> concatMap (anything SetsTheLastDay) notice <> concatMap (anything TakesItBack) back

    window act = take 1 $
      [ WindowOnPower {site = rangeOf act, window = edge d, opens = False} | d <- toList act.due ]
        <> [ WindowOnPower {site = rangeOf act, window = "AFTER " <> render.expr d, opens = True} | MkOpening _ d _ <- toList act.opens ]
      where
        edge = \ case
          MkDeadline _ d _ -> "WITHIN " <> render.expr d
          MkBefore _ d     -> "BEFORE " <> render.expr d

    anything role act = case (act.action.action, act.action.provided) of
      (PatVar {}, Nothing) -> [ EndsAtAnything {site = rangeOf act, newName = render.pat act.action.action, doer = actorText act.actor, role} ]
      _                     -> []

    ofPart endedAt ends atStart ofAnOr x = case x of
      -- a kept ban leads to its HENCE by the clock, and nobody performed
      Regulative ann d
        | d.action.modal /= DMustNot
        , d.action.modal /= DMay
        , Party _ p <- d.subject
        , Just next <- d.hence ->
            [ PerformanceUnpaid
                { site = rangeOf owed, duty = oneLine (Regulative emptyAnno (alone o)), after = doesText p d
                , beside = oneLine clause, mind = mindOf (Just d) clause <> [ OnlyOnce | repeats ann next ] <> [ NoTimeLimit | not atStart || isNothing d.due ]
                , ofAnOr, endedAt }
            | owed@(Regulative _ o) <- starting next
            , o.action.modal `elem` [DMust, DDo]
            , Party _ q <- [o.subject]
            , render.expr q /= render.expr p
            , let clause = permission atStart d owed ]
      Regulative ann d
        | d.action.modal == DMustNot, isNothing d.action.provided
        , Party _ p <- d.subject
        , or [ sameAct p d a | a <- concatMap actsOf ends, isNothing a.action.provided ] ->
            [ BanForbidsEnding {site = rangeOf ann, ban = "PARTY " <> render.expr p <> " SHANT " <> render.pat d.action.action, endedAt} ]
      Ended _ inner _ next ->
        [ FollowsDropped {site = rangeOf f, follows = oneLine f, again = printed <$> clause, mind = foldMap (mindOf Nothing) clause <> [ NoTimeLimit | isJust clause, waitsOn ], endedAt}
        | line <- inner, f <- toList (endingHence line) <> toList next, not (isFulfilledName f)
        , let (clause, waitsOn) = onceMore atStart line f ]
      _ -> []

    -- a duty that is due after a fixed last day, when it starts with the term (see
    -- 'startingAlone' for which do). Only where both are plain numbers, or names of rules
    -- with no inputs that are: a day that a notice, a calendar date or a sum names is
    -- not read, nor is a time that waits for an input, and nor is a duty whose
    -- time counts from an anchor. An AFTER with a WITHIN is due at their sum, and an
    -- AFTER alone is not read. A duty of EVERY is read when it has no ONCE line,
    -- whose duties do not all start with the term. A permission and a ban are not
    -- read. With more than one last day the earliest is the one that ends the part
    lateDuties ends part = case fixedLastDays ends of
      [] -> []
      (lastN, (endedAt, lastDay)) : _ ->
        [ DutyAfterLastDay
            { site = rangeOf ann, duty = oneLine (Regulative emptyAnno (alone d)), due
            , lastDay, lastNumber = lastN, ofAnOr, endedAt }
        | (ofAnOr, ann, d) <- startingAlone part
        , d.action.modal `elem` [DMust, DDo]
        , startsWithTheTerm d
        , Just (n, due) <- [dueDay d]
        , n > lastN ]

    startsWithTheTerm d = case d.subject of
      Party {} -> True
      Every {} -> isNothing d.join

    -- the day a duty is due, from the start of the part, and as it is written
    dueDay d = case (d.opens, d.due) of
      (Nothing, Just (MkDeadline _ w Nothing))
        | Just n <- plainNumber w -> Just (n, "WITHIN " <> render.expr w)
      (Just (MkOpening _ a Nothing), Just (MkDeadline _ w Nothing))
        | Just k <- plainNumber a, Just n <- plainNumber w -> Just (k + n, "AFTER " <> render.expr a <> " WITHIN " <> render.expr w)
      _ -> Nothing

    -- the last days of these ending lines that are plain numbers, the earliest first,
    -- each with the line it is on and as it is written. Not one that a notice sets
    fixedLastDays ends = sortOn fst
      [ (n, (endedAt, kw <> " " <> render.expr x))
      | EndsOnDay ann day Nothing Nothing _ <- ends
      , let endedAt = rangeOf ann
      , (kw, x) <- [case day of { OnDay _ x -> ("EXPIRES ON", x); AfterLength _ x -> ("EXPIRES AFTER", x) }]
      , Just n <- [plainNumber x] ]

    -- a number written out, or the name of a rule that has no inputs and is one, as in
    -- @rent days MEANS 15@, through a chain of such names, each gone into once. A number that
    -- is worked out, as in @MEANS 10 + 5@, or that waits for an input, is not read
    plainNumber = go Set.empty
      where
        go seen = \ case
          Lit _ (NumericLit _ n) -> Just n
          App _ f [] | Set.notMember (getUnique f) seen, Just b <- Map.lookup (getUnique f) defs -> go (Set.insert (getUnique f) seen) b
          _ -> Nothing

    isRegulative = \ case { Regulative {} -> True; _ -> False }

    -- a ban in the part, which goes with it. Not the ban that has its own UNTIL
    -- (the ending is the line that ends it), nor one whose time is over by the last
    -- day, nor one that stands again after the part: the same party and the same
    -- act in the HENCE of the ending, or beside it joined with RAND
    bansEnded ann ends part next =
      [ BanEndsWithTerm {site = rangeOf bann, ban = oneLine (Regulative emptyAnno (alone d)), term = or [ True | EndsOnDay {} <- ends ], endedAt}
      | Regulative bann d <- reached defs part
      , d.action.modal == DMustNot
      , isNothing d.until
      , Party {} <- [d.subject]
      , not (overByTheLastDay d)
      , not (or [ sameBan d x | Regulative _ x <- standsAfter ]) ]
      where
        overByTheLastDay d = case (fixedLastDays ends, d.due) of
          ((lastN, _) : _, Just (MkDeadline _ w Nothing)) | Just n <- plainNumber w -> n <= lastN
          _ -> False
        endedAt = rangeOf ann
        standsAfter = concatMap (reached defs) (mapMaybe endingHence ends <> toList next) <> fromMaybe [] (endedAt >>= (`Map.lookup` besides))

    -- what stands beside each ending, joined with RAND, by the place of the ending.
    -- A neighbour that has an ending of its own ends what is in it: only what follows
    -- that ending stands beside this one
    besides = Map.fromListWith (<>)
      [ (r, [ x | (j, o) <- indexed, j /= i, x <- apart o ])
      | RAnd _ a b <- everyExpr
      , let indexed = zip [0 :: Int ..] (rands a <> rands b)
      , (i, c) <- indexed
      , Ended eann _ _ _ <- standing c
      , Just r <- [rangeOf eann] ]
    rands = \ case { RAnd _ a b -> rands a <> rands b; e -> [e] }

    -- an expression and all in it, through the names it uses, apart from the parts of
    -- its endings, which end with them; what follows an ending does stand
    apart e0 = go Set.empty [e0]
      where
        go _ [] = []
        go seen (e : rest) = case e of
          Ended _ ends _ next -> e : go seen (mapMaybe endingHence ends <> toList next <> rest)
          _ | Just f <- calledName e, Set.notMember (getUnique f) seen, Just b <- Map.lookup (getUnique f) defs -> e : go (Set.insert (getUnique f) seen) (b : rest)
          Regulative ann d | isJust d.lest -> e : go seen (children (Regulative ann (d {lest = Nothing})) <> rest)
          _ -> e : go seen (children e <> rest)
        children = Optics.toListOf (Optics.gplate @(Expr Resolved))

    sameBan d x = x.action.modal == DMustNot && case (d.subject, x.subject) of
      (Party _ p, Party _ q) -> render.expr p == render.expr q && (alike d.action.action x.action.action || render.pat d.action.action == render.pat x.action.action)
      _                      -> False

    -- the duties that a part starts with: the part itself, each member of a RAND,
    -- each side of an ROR, each branch of an IF and each arm of a CONSIDER, the body of
    -- a WHERE or a LET, with the names they use followed to what they stand for. The
    -- forms of expression that are read, and the ones that are not and why, are in the
    -- table above 'startsWith', which has a case for each of them. Whether each is the whole of a
    -- side of an ROR is said: a side that is several duties gives each of them as a
    -- duty of its own. A part inside the part is read: its duties start with the term
    -- as well, and the term's last day cuts them off. Not read: what follows a HENCE
    -- or a LEST, which starts later, and what is beside the term, not inside it
    --
    -- The walk keeps one set of the names it has been into, for the whole walk, as 'reached'
    -- does: a rule that many others use is read once, and not once for each way to it. A name
    -- is told apart by whether it is reached as a whole side of an ROR, which is how its duty
    -- is worded, so a rule reached both ways is read both ways and said once, as a duty
    startingAlone e0 = go Set.empty [(False, e0)]
      where
        go _ [] = []
        go seen ((asSide, e) : rest) = case startsWith e of
          IsADuty ann d -> (asSide, ann, d) : go seen rest
          AllStart es -> go seen ([ (False, x) | x <- es ] <> rest)
          StartsAsThisDoes b -> go seen ((asSide, b) : rest)
          SidesOfAnOr es -> go seen ([ (True, x) | x <- es ] <> rest)
          StartsInside part -> go seen ((False, part) : rest)
          CalledBy f
            | Set.notMember (getUnique f, asSide) seen, Just b <- Map.lookup (getUnique f) defs ->
                go (Set.insert (getUnique f, asSide) seen) ((asSide, b) : rest)
          _ -> go seen rest

    -- the act that a duty asks for, as a permission that leads to what it led to.
    -- Its times mean the same outside only if they count from the start of the part
    permission :: Bool -> Deonton Resolved -> Expr Resolved -> Expr Resolved
    permission atStart d leadsTo = Regulative emptyAnno d
      { action = MkAction {anno = emptyAnno, modal = DMay, action = d.action.action, provided = d.action.provided}
      , opens = if atStart then d.opens else Nothing, due = if atStart then d.due else Nothing
      , until = Nothing, join = Nothing, hence = Just leadsTo, lest = Nothing }

    -- the names in a clause that were bound where it stood
    mindOf :: Maybe (Deonton Resolved) -> Expr Resolved -> [Mind]
    mindOf mine clause = [ InputsOutside names | names@(_ : _) <- [nubOrd [ render.expr (App emptyAnno n []) | n <- used, getUnique n `Set.member` bound, getUnique n `Set.notMember` own ]] ]
      where
        used = Optics.toListOf (Optics.gplate @Resolved) clause
        own = Set.fromList (foldMap (\ d -> map getUnique (bindersOf d.action.action)) mine <> concat [ map getUnique (bindersOf d.action.action) | Regulative _ d <- under clause ])
    bound = Set.fromList
      ( [ getUnique n | MkOptionallyTypedName _ n _ _ <- Optics.toListOf (Optics.gplate @(OptionallyTypedName Resolved)) m ]
          <> [ getUnique n | p <- Optics.toListOf (Optics.gplate @(Pattern Resolved)) m, n <- bindersOf p ] )
    bindersOf :: Pattern Resolved -> [Resolved]
    bindersOf p = [ n | PatVar _ n <- Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Pattern Resolved))) p ]
    under = Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved)))

    -- does what follows this duty lead to it again?
    repeats ann next = isJust (rangeOf ann) && or [ rangeOf ann' == rangeOf ann | Regulative ann' _ <- reached defs next ]

    oneLine = Text.unwords . Text.words . render.expr
    doesText p d = "PARTY " <> render.expr p <> " DOES " <> render.pat d.action.action
    actorText = \ case
      OneParty _ e -> "PARTY " <> render.expr e
      AnyParty _   -> "ANY PARTY"

    -- in the remedies of a part, what comes after the party in breach has done what
    -- was asked, unless it is a duty that the part has without any failure. Each
    -- LEST is read once, whatever leads to it
    instalments endedAt part = go Set.empty (lests (reached defs part))
      where
        ordinary = Set.fromList (map rangeOf (reached defs part))
        lests xs = [ (render.expr p, l) | Regulative _ d <- xs, Party _ p <- [d.subject], Just l <- [d.lest] ]
        go _ [] = []
        go seen ((inBreach, l) : rest)
          | rangeOf l `Set.member` seen = go seen rest
          | otherwise = found <> go (Set.insert (rangeOf l) seen) (lests xs <> rest)
          where
            xs = reached defs l
            found =
              [ InstalmentDropped
                  { site = rangeOf owed, duty = oneLine (Regulative emptyAnno (alone o)), after = doesText p d
                  , beside = "(" <> oneLine (RAnd emptyAnno (Regulative emptyAnno d {hence = Nothing}) owed) <> ")"
                  , endedAt }
              | Regulative _ d <- xs
              , d.action.modal `elem` [DMust, DDo]
              , Party _ p <- [d.subject], render.expr p == inBreach
              , Just next <- [d.hence]
              , owed@(Regulative _ o) <- starting next
              , o.action.modal `elem` [DMust, DDo]
              , rangeOf owed `Set.notMember` ordinary ]

    -- a LEST in the part that arms its own rule again. Not of a permission, whose
    -- LEST is no failure, nor where the ending is inside the rule, so that each
    -- round has its own
    restarts endedAt part =
      [ RoundKeptByLest {site = rangeOf l, rule = render.expr (App emptyAnno name []), endedAt}
      | Regulative ann d <- reached defs part
      , d.action.modal /= DMay
      , Just l <- [d.lest]
      , Just at <- [rangeOf ann]
      , (name, body) : _ <- [ sortOn (Ord.Down . fmap (.start) . rangeOf . snd) [ r | r@(_, b) <- rules, maybe False (at `isIn`) (rangeOf b) ] ]
      , not (or [ e `isIn` b | Just e <- [endedAt], Just b <- [rangeOf body] ])
      , leadsBack (getUnique name) (whoOf d) l ]
    rules = [ (n, body) | MkDecide _ _ (MkAppForm _ n _ _) body <- foldTopLevelDecides (foldDecides pure) m ]

    whoOf d = case d.subject of
      Party _ p       -> render.expr p
      Every _ _ v _ _ -> render.expr (App emptyAnno v [])

    -- is this duty's HENCE a way out of the failure by this party? Parties are
    -- compared as written, so a name that stands for one, as an input does, is
    -- taken to be the party in breach: a miss rather than a false alarm
    cures d p = whoOf d == p || case d.subject of
      Party _ (App _ n []) -> not (render.constructor n)
      _                    -> False

    -- does what follows a failure by this party reach the rule, while it is
    -- still kept? It is kept up to the HENCE of a duty of the party who failed,
    -- and a later failure makes its party the one
    leadsBack target who start = go Set.empty [(start, who)]
      where
        go _ [] = False
        go seen ((e, p) : rest) = case e of
          App _ f _ -> named f
          AppNamed _ f _ _ -> named f
          Regulative ann d ->
            go seen ( [ (c, p) | c <- children (Regulative ann d {hence = Nothing, lest = Nothing}) ]
                        <> [ (h, p) | Just h <- [d.hence], not (cures d p) ]
                        <> [ (l, if d.action.modal == DMay then p else whoOf d) | Just l <- [d.lest] ]
                        <> rest )
          _ -> go seen (inner <> rest)
          where
            children = Optics.toListOf (Optics.gplate @(Expr Resolved))
            inner = [ (c, p) | c <- children e ]
            named f
              | getUnique f == target = True
              | Set.member (getUnique f, p) seen = go seen (inner <> rest)
              | otherwise = go (Set.insert (getUnique f, p) seen) (inner <> [ (b, p) | Just b <- [Map.lookup (getUnique f) defs] ] <> rest)

    -- the inner ending once more, beside the outer part, with nothing of its own to
    -- end; and whether it then waits for an act without end. Not where it would take
    -- more than one clause, or a day that a notice names
    onceMore atStart line f = case line of
      EndsUpon _ [a@MkEndingAct {actor = OneParty pann p}] _ ->
        ( Just (permission atStart MkDeonton {anno = emptyAnno, subject = Party pann p, action = a.action, opens = a.opens, due = a.due, until = Nothing, join = Nothing, hence = Nothing, lest = Nothing} f)
        , not atStart || isNothing a.due )
      EndsOnDay _ day Nothing Nothing _ | atStart || fixed day ->
        (Just (Ended emptyAnno [EndsOnDay emptyAnno day Nothing Nothing Nothing] (App emptyAnno fulfilled []) (Just f)), False)
      _ -> (Nothing, False)
    -- an ending takes brackets round all of it to stand beside something
    printed e = case e of
      Ended {} | l : ls <- Text.lines (render.expr e) -> Text.intercalate "\n" (("(" <> l) : map (" " <>) ls) <> ")"
      _ -> render.expr e
    fixed = \ case { OnDay {} -> True; AfterLength {} -> False }

    alone o = o {hence = Nothing, lest = Nothing}

    -- the duties that start a side of an ROR in the part, which are sides of it, and not
    -- what a clause beside the part would be
    inAnOr part = [ x | ROr _ a b <- reached defs part, side <- sidesOf a <> sidesOf b, x <- starting side ]

    -- the same party and the same act. A name that the ban or the line binds matches
    -- any value there, and one whose act is left open is not one act with the other
    sameAct p d a = sameParty && alike d.action.action a.action.action
      where sameParty = case a.actor of
              AnyParty _   -> True
              OneParty _ q -> render.expr p == render.expr q
    alike a b = case (a, b) of
      (PatApp _ f xs, PatApp _ g ys) -> getUnique f == getUnique g && length xs == length ys && and (zipWith argument xs ys)
      _ -> False
    argument a b = case (a, b) of
      (PatVar {}, _) -> True
      (_, PatVar {}) -> True
      (PatApp _ _ (_ : _), PatApp _ _ (_ : _)) -> alike a b
      _ -> render.pat a == render.pat b

    -- the duties an expression starts with, through what joins or chooses them
    starting e = [ x | x@Regulative {} <- standing e ]
    -- the duties and the endings that stand there from the start, each once: one set of
    -- the names gone into is kept for the whole walk, as 'reached' keeps it, so that rules
    -- that share a rule many times over are read in time that grows with their number and
    -- not with the number of ways through them
    standing e0 = go Set.empty [e0]
      where
        go _ [] = []
        go seen (e : rest) = case startsWith e of
          IsADuty {} -> e : go seen rest
          AllStart es -> go seen (es <> rest)
          StartsAsThisDoes b -> go seen (b : rest)
          SidesOfAnOr es -> go seen (es <> rest)
          StartsInside part -> e : go seen (part : rest)
          CalledBy f
            | Set.notMember (getUnique f) seen, Just b <- Map.lookup (getUnique f) defs -> go (Set.insert (getUnique f) seen) (b : rest)
          _ -> go seen rest

    -- @c ROR (PARTY p MAY leave)@, with nothing after the permission, beside a
    -- side with a duty in it. A permission with a time is told of as well: it is
    -- fulfilled when the time is over, and that fulfils the @ROR@ whatever the
    -- other side has done or is yet to do.
    -- A permission that leads on to something in its @HENCE@ lapses in the same way, and is
    -- told of beside a side that starts with a duty. A duty that another side only leads to is
    -- not enough there: a choice of permissions, each with what follows it, has nothing in it
    -- that is owed when nobody acts. Nor is it told of under an @EXPIRES@: the last day can
    -- come before the lapse, and a duty missed by then whose @LEST@ is still owed is kept as a
    -- breach. (Decided by Claude 2027-01-02, pending Meng's review; legalese/l4-ide#1673.)
    exits whole sides =
      [ ExitByRor
          { site = rangeOf s, exit = permissionText s, heading = headingOf (asHeading pann p d), dated = isJust d.due
          , byADay = whole `Set.member` underALastDay, byAnAct = whole `Set.member` underAnAct
          , lestAdvice = if isJust d.due && isNothing next then lestAdviceOf i d else NoLest
          , leadsOn = (\ h -> MkLeadsOn
              { dutyAt = join (listToMaybe duties), following = onOneLine h
              , owed = case otherSides of { [o] -> onOneLine o; _ -> Nothing }
              , several = length otherSides > 1 }) <$> next
          , ror = whole, others = [ rangeOf o | (j, o) <- indexed, j /= i ] }
      | (i, Regulative sann d) <- indexed
      , d.action.modal == DMay, isNothing d.lest
      , Party pann p <- [d.subject]
      , let next = if maybe True isFulfilledName d.hence then Nothing else d.hence
            s = Regulative sann (if isJust next then d {hence = Nothing} else d)
            otherSides = [ o | (j, o) <- indexed, j /= i ]
            duties = [ rangeOf o | o <- otherSides, any isDuty (starting o) ]
      , if isJust next then not (null duties) && whole `Set.notMember` underALastDay else any (any isDuty . reached defs) otherSides ]
      where
        -- one duty with nothing after it, or one name. A duty with a HENCE and a LEST is not
        -- put on one line: a LEST there can be read as that of the duty inside the HENCE
        onOneLine e
          | simple e, joinable e, Text.length line <= 100 = Just line
          | otherwise = Nothing
          where line = oneLine e
        simple = \ case
          Regulative _ o | Party {} <- o.subject -> isNothing o.hence && isNothing o.lest && isNothing o.until && isNothing o.join
          App {} -> True
          _ -> False
        indexed = zip [0 :: Int ..] sides
        asHeading pann p d = Ended emptyAnno
          [EndsUpon emptyAnno [MkEndingAct {anno = emptyAnno, actor = OneParty pann p, action = d.action, opens = d.opens, due = d.due}] Nothing] (App emptyAnno fulfilled []) Nothing
        -- the ending line on one line, without the part under it: a time that is written over
        -- several lines is joined, so that what is printed is the whole line. Not where joining
        -- would change the text, as with a string that has two spaces in it or a LET with two
        -- bindings: the notice then says it in words
        headingOf e
          | not (joinable e) = Nothing
          | otherwise =
              let ls = Text.lines (render.expr e)
                  stripped = Text.strip (render.expr (App emptyAnno fulfilled []))
                  body = case reverse ls of
                    l : rest | Text.strip l == stripped -> reverse rest
                    _ -> ls
              in Just (Text.unwords (Text.words (Text.unlines body)))
        -- the permission as the notice quotes it: on one line, unless that changes it, and
        -- then as the printer set it, with each later line moved in to stand under the first
        permissionText s
          | joinable s = oneLine s
          | otherwise = Text.intercalate "\n  " (Text.lines (render.expr s))
        -- the printed text of this joins into one line without a change: the printer puts
        -- a LET with two bindings over several lines, which do not parse on one, and a
        -- string with a run of spaces in it would be joined into another string
        joinable e =
          and [ Text.unwords (Text.words t) == t | StringLit _ t <- Optics.toListOf (Optics.gplate @Lit) e ]
            && null [ () | LetIn _ ds _ <- under e, length ds > 1 ]
        -- the duty beside the permission, as its LEST, counting its time from the start. Only
        -- where the ROR is the two of them, the duty is one duty with a plain number of days
        -- and nothing else (no AFTER, no BEFORE, no HENCE, no LEST of its own, and a time), and
        -- the permission has nothing but its time
        lestShape i d = case [ o | (j, o) <- indexed, j /= i ] of
          [Regulative _ o]
            | o.action.modal `elem` [DMust, DDo]
            , Party {} <- o.subject
            , isNothing o.opens, isNothing o.hence, isNothing o.lest, isNothing o.until, isNothing o.join
            , Just (MkDeadline dann w Nothing) <- o.due
            , Just n <- plainNumber w
            , isNothing d.until, isNothing d.join -> Just (o, dann, w, n)
          _ -> Nothing
        -- ... and offered only where the permission lapses before the duty's last day, both
        -- being plain numbers: a LEST begins when the permission has lapsed, so a duty whose
        -- last day is not later than that is begun after its own last day, and nobody can
        -- perform it. Where the permission's time is not a plain number (a date, a name that
        -- needs an input, a sum), it is not compared, and the notice says it in words
        lestAdviceOf i d = case lestShape i d of
          Nothing -> NoLest
          Just (o, dann, w, n) -> case dueDay d of
            Just (p, _) | p >= n -> LestTooLate
            Just _ -> case lestLines d o dann w of
              Just ls -> LestPrinted ls
              Nothing -> LestInWords
            Nothing -> LestInWords
        lestLines d o dann w =
          let lapsing = Regulative emptyAnno d {hence = Just (App emptyAnno fulfilled [])}
              later = Regulative emptyAnno o {due = Just (MkDeadline dann w (Just (AnchorArming emptyAnno))), hence = Nothing}
          in if joinable lapsing && joinable later then Just [ oneLine lapsing, "  LEST " <> oneLine later ] else Nothing
    fulfilled = render.fulfilled
    isDuty = \ case
      Regulative _ d -> d.action.modal `elem` [DMust, DDo, DMustNot]
      _              -> False
    sidesOf = \ case
      ROr _ a b -> sidesOf a <> sidesOf b
      e         -> [e]

-- | Where the rules stand that a last day can reach: the parts of every @EXPIRES@
-- and what they name. A rule there with no @WITHIN@ is due on the last day, so its
-- @LEST@ is not out of reach. A remedy is kept without a date, and what it leads
-- back to is in reach again. The question is asked of a place in a rule, which is
-- that of the innermost rule round it.
dueOnALastDay :: Module Resolved -> SrcRange -> Bool
dueOnALastDay m
  | null parts = const False
  | otherwise = \ at -> case sortOn (Ord.Down . (.start)) [ r | Regulative ann _ <- everyExpr, Just r <- [rangeOf ann], at `isIn` r ] of
      r : _ -> r `Set.member` due
      []    -> False
  where
    due = go Set.empty parts
    parts = [ part | Ended _ ends part _ <- everyExpr, or [ True | EndsOnDay {} <- ends ] ]
    everyExpr = Optics.toListOf (Optics.gplate @(Expr Resolved) Optics.% Optics.cosmosOf (Optics.gplate @(Expr Resolved))) m
    defs = definitionsOf m
    go seen [] = seen
    go seen (e : rest) = go (Set.union seen (Set.fromList (map fst new))) (concatMap (back . snd) new <> rest)
      where
        new = [ (at, d) | Regulative ann d <- reached defs e, Just at <- [rangeOf ann], Set.notMember at seen ]
        back d = [ next | l <- toList d.lest, Regulative _ remedy <- reached defs l, next <- toList remedy.hence ]

isIn :: SrcRange -> SrcRange -> Bool
a `isIn` b = a.moduleUri == b.moduleUri && b.start <= a.start && a.end <= b.end

-- | Is there a line that ends a part anywhere in this text?
holdsEnding :: Expr Resolved -> Bool
holdsEnding e = or [ True | x <- Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved))) e, Ended {} <- [endedPart x] ]

actsOf :: Ending Resolved -> [EndingAct Resolved]
actsOf = \ case
  EndsUpon _ acts _              -> acts
  EndsOnDay _ _ notice back _    -> toList notice <> toList back

isFulfilledName :: Expr Resolved -> Bool
isFulfilledName = \ case
  App _ n [] -> rawName (getActual n) == NormalName "FULFILLED"
  _          -> False

-- | The name a rule is called by, whether its inputs are given in order or by name.
calledName :: Expr Resolved -> Maybe Resolved
calledName = \ case
  App _ f _        -> Just f
  AppNamed _ f _ _ -> Just f
  _                -> Nothing

-- | What the walks that read what starts with a term ('standing' and 'startingAlone') do with an
-- expression. There is one case for each form of expression, and no wildcard, so that a form added
-- to 'Expr' stops this module from compiling until somebody has said whether a contract can start
-- in it. The forms, as they stand in "L4.Syntax":
--
-- Read, because what is inside starts with the term:
--
--   * 'Regulative': a duty, which is what is looked for. Its HENCE and LEST are not read: the first
--     starts later and the second is owed for a failure.
--   * 'RAnd', 'ROr': each operand. The operands of an 'ROR' are told apart as sides.
--   * 'IfThenElse', 'MultiWayIf', 'Consider': each branch or arm, any one of which may be chosen.
--     The condition and what is considered are values.
--   * 'Where', 'LetIn': the body, which is the whole of a side of an ROR when the 'Where' or the
--     'LetIn' is. The bindings are values, or rules that the body calls by name.
--   * 'Ended': the part. The ending lines and what follows the ending start later.
--   * 'App', 'AppNamed': the rule that is called, once, by its name. Its inputs are values, so a
--     duty handed to a rule as an input is not read: it starts where the rule uses it.
--   * 'Record' with a HENCE: what follows, which an event-free step hands on at once.
--
-- Not read, because no contract starts in it:
--
--   * 'And', 'Or', 'Implies', 'Equals', 'Not', 'Plus', 'Minus', 'Times', 'DividedBy', 'Modulo',
--     'Cons', 'Leq', 'Geq', 'Lt', 'Gt', 'Percent': they work out a truth value, a number or a list.
--   * 'Lit', 'List', 'Concat', 'AsString', 'Inert', 'Lifecycle': a value, a text or an instant; a
--     list literal holds values, and a contract that is one of them is not started by the list.
--   * 'Proj', 'Update': read a field of a record, or change one. A contract held in a field is a
--     value that is known only when the file runs.
--   * 'Lam': a function, whose body starts when the function is applied, which is not followed.
--   * 'Event', 'Fetch', 'Env', 'Post', 'ReadNorm', 'ReadCell': an event, data from outside, and a
--     read of the norm log: values.
--   * 'Breach', 'Refuse': declare a failure, and decline to answer. Neither holds a duty.
--   * 'Record' with no HENCE: writes a value and nothing follows it.
--   * 'Phrase': there is none in a checked tree.
--
-- 'reached' and 'apart', which look for bans, do not use this: they take every expression under a
-- part, whatever its form, apart from the LEST of a duty, so a form added to 'Expr' is read by
-- them as it is.
data Starts
  = IsADuty Anno (Deonton Resolved)
  | AllStart [Expr Resolved]
  | StartsAsThisDoes (Expr Resolved)
  | SidesOfAnOr [Expr Resolved]
  | StartsInside (Expr Resolved)
  | CalledBy Resolved
  | NoContractStarts

startsWith :: Expr Resolved -> Starts
startsWith = \ case
  Regulative ann d -> IsADuty ann d
  RAnd _ a b -> AllStart [a, b]
  ROr _ a b -> SidesOfAnOr [a, b]
  IfThenElse _ _ t f -> AllStart [t, f]
  MultiWayIf _ gs o -> AllStart ([ b | MkGuardedExpr _ _ b <- gs ] <> [o])
  Consider _ _ bs -> AllStart [ b | MkBranch _ _ b <- bs ]
  Where _ b _ -> StartsAsThisDoes b
  LetIn _ _ b -> StartsAsThisDoes b
  Ended _ _ part _ -> StartsInside part
  App _ f _ -> CalledBy f
  AppNamed _ f _ _ -> CalledBy f
  Record _ _ _ _ _ (Just k) -> AllStart [k]
  Record _ _ _ _ _ Nothing -> NoContractStarts
  And {} -> NoContractStarts
  Or {} -> NoContractStarts
  Implies {} -> NoContractStarts
  Equals {} -> NoContractStarts
  Not {} -> NoContractStarts
  Plus {} -> NoContractStarts
  Minus {} -> NoContractStarts
  Times {} -> NoContractStarts
  DividedBy {} -> NoContractStarts
  Modulo {} -> NoContractStarts
  Cons {} -> NoContractStarts
  Leq {} -> NoContractStarts
  Geq {} -> NoContractStarts
  Lt {} -> NoContractStarts
  Gt {} -> NoContractStarts
  Percent {} -> NoContractStarts
  Lit {} -> NoContractStarts
  List {} -> NoContractStarts
  Concat {} -> NoContractStarts
  AsString {} -> NoContractStarts
  Inert {} -> NoContractStarts
  Lifecycle {} -> NoContractStarts
  Proj {} -> NoContractStarts
  Update {} -> NoContractStarts
  Lam {} -> NoContractStarts
  Event {} -> NoContractStarts
  Fetch {} -> NoContractStarts
  Env {} -> NoContractStarts
  Post {} -> NoContractStarts
  ReadNorm {} -> NoContractStarts
  ReadCell {} -> NoContractStarts
  Breach {} -> NoContractStarts
  Refuse {} -> NoContractStarts
  Phrase {} -> NoContractStarts

definitionsOf :: Module Resolved -> Map Unique (Expr Resolved)
definitionsOf m =
  Map.fromList
    [ (getUnique n, body)
    | MkDecide _ _ (MkAppForm _ n _ _) body <- foldTopLevelDecides (foldDecides pure) m
    ]

-- | An expression and all in it, through the names it uses, each definition once.
-- What stands in a @LEST@ is left out: it is owed for a failure, and an ending
-- keeps it.
reached :: Map Unique (Expr Resolved) -> Expr Resolved -> [Expr Resolved]
reached defs = go Set.empty . pure
  where
    go _ [] = []
    go seen (e : rest) = e : go seen' (named <> under <> rest)
      where
        used = case e of
          App _ f _      | Set.notMember (getUnique f) seen -> Just (getUnique f)
          AppNamed _ f _ _ | Set.notMember (getUnique f) seen -> Just (getUnique f)
          _ -> Nothing
        seen' = maybe seen (`Set.insert` seen) used
        named = toList (used >>= (`Map.lookup` defs))
        under = case e of
          Regulative ann d | isJust d.lest -> Optics.toListOf (Optics.gplate @(Expr Resolved)) (Regulative ann (d {lest = Nothing}))
          _ -> Optics.toListOf (Optics.gplate @(Expr Resolved)) e
