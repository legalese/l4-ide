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
--   act (next month's service) is what an ending is for.
-- * 'InstalmentDropped': a remedy is kept until the party in breach has done what it
--   asks, so a second payment written after the first, in its @HENCE@, is dropped.
--   Not said of a remedy that leads back into the contract, which an ending is to
--   stop.
-- * 'FollowsDropped': what follows an ending goes the same way when a part round
--   it is ended.
-- * 'WindowOnPower': a time on an ending line limits when the act may be used, and
--   is easy to read as the time when the part ends.
-- * 'BanForbidsEnding': the act that ends the part is one that the part forbids,
--   and is then no breach (card CLOSING). Only where the two are plainly one act:
--   with a @PROVIDED@ on either, nothing is said.
-- * 'EndsAtAnything': the ending line names no act, but a new name, which any act
--   matches.
-- * 'ExitByRor': a contract that somebody may leave, written with @ROR@: leaving
--   then counts as performing, and an earlier breach is forgotten.
module L4.Lint.Endings
  ( EndingNotice (..)
  , Render (..)
  , endingNotices
  , dueOnALastDay
  ) where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Base.Text as Text
import qualified Optics

import L4.Annotation (HasSrcRange (..), emptyAnno)
import L4.Parser.SrcSpan (SrcRange)
import L4.Syntax

data EndingNotice
  = PerformanceUnpaid
    { site    :: Maybe SrcRange
      -- ^ the duty that is dropped
    , duty    :: Text
    , after   :: Text
      -- ^ the act it follows from, as @PARTY Seller DOES deliver@
    , beside  :: Text
      -- ^ the clause to write beside the part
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
    , beside  :: Text
      -- ^ the clause to write beside the outer part
    , endedAt :: Maybe SrcRange
      -- ^ the outer ending
    }
  | WindowOnPower
    { site    :: Maybe SrcRange
    , window  :: Text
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
    }
  | ExitByRor
    { site    :: Maybe SrcRange
      -- ^ the permission to leave
    , exit    :: Text
    , heading :: Text
      -- ^ the ending line to write in its place
    }
  deriving stock (Eq, Generic, Show)
  deriving anyclass NFData

-- | How this module's texts are printed: 'L4.Print' cannot be imported here.
data Render = MkRender {expr :: Expr Resolved -> Text, pat :: Pattern Resolved -> Text}

-- | Every notice of a module, each once however many endings reach it.
endingNotices :: Render -> Module Resolved -> [EndingNotice]
endingNotices render m = nubOrdOn key (concatMap ofExpr everyExpr)
  where
    key n = (constructorOf n, n.site)
    constructorOf = \ case
      PerformanceUnpaid {} -> 0 :: Int
      InstalmentDropped {} -> 6
      FollowsDropped {}    -> 1
      WindowOnPower {}     -> 2
      BanForbidsEnding {}  -> 3
      EndsAtAnything {}    -> 4
      ExitByRor {}         -> 5

    everyExpr = Optics.toListOf (Optics.gplate @(Expr Resolved) Optics.% Optics.cosmosOf (Optics.gplate @(Expr Resolved))) m
    defs = definitionsOf m

    ofExpr e = case endedPart e of
      Ended ann ends part _ ->
        concatMap ofLine ends
          <> concat [ ofPart (rangeOf ann) ends x | x <- reached defs part ]
          <> instalments (rangeOf ann) part
      ROr {} -> exits (sidesOf e)
      _ -> []

    ofLine line = (case line of { EndsUpon _ acts _ -> concatMap (window line) acts; EndsOnDay {} -> [] }) <> concatMap (anything line) (actsOf line)

    window _ act =
      [ WindowOnPower {site = rangeOf act, window = w}
      | w <- take 1 (map edge (toList act.due) <> map opens (toList act.opens)) ]
      where
        edge = \ case
          MkDeadline _ d _ -> "WITHIN " <> render.expr d
          MkBefore _ d     -> "BEFORE " <> render.expr d
        opens (MkOpening _ d _) = "AFTER " <> render.expr d

    anything _ act = case (act.action.action, act.action.provided) of
      (PatVar _ n, Nothing) -> [ EndsAtAnything {site = rangeOf act, newName = render.pat act.action.action, doer = actorText act.actor} ]
      _                     -> []

    ofPart endedAt ends x = case x of
      -- a kept ban leads to its HENCE by the clock, and nobody performed
      Regulative _ d
        | d.action.modal /= DMustNot
        , d.action.modal /= DMay
        , Party _ p <- d.subject
        , Just next <- d.hence ->
            [ PerformanceUnpaid
                { site = rangeOf owed, duty = oneLine (Regulative emptyAnno (alone o)), after = "PARTY " <> render.expr p <> " DOES " <> render.pat d.action.action
                , beside = "PARTY " <> render.expr p <> " MAY " <> render.pat d.action.action <> " HENCE " <> oneLine owed
                , endedAt }
            | owed@(Regulative _ o) <- starting next
            , o.action.modal `elem` [DMust, DDo]
            , Party _ q <- [o.subject]
            , render.expr q /= render.expr p ]
      Regulative ann d
        | d.action.modal == DMustNot, isNothing d.action.provided
        , Party _ p <- d.subject
        , act : _ <- [ a | a <- concatMap actsOf ends, isNothing a.action.provided, sameAct p d a ] ->
            [ BanForbidsEnding {site = rangeOf ann, ban = "PARTY " <> render.expr p <> " SHANT " <> render.pat act.action.action, endedAt} ]
      Ended _ inner _ next ->
        [ FollowsDropped {site = rangeOf f, follows = oneLine f, beside = again line f, endedAt}
        | line <- inner, f <- toList (endingHence line) <> toList next, not (isFulfilledName f) ]
      _ -> []

    oneLine = Text.unwords . Text.words . render.expr
    actorText = \ case
      OneParty _ e -> "PARTY " <> render.expr e
      AnyParty _   -> "ANY PARTY"

    -- in the remedies of a part, what comes after the party in breach has done what
    -- was asked, unless it is a duty that the part has without any failure
    instalments endedAt part = concat [ remedy Set.empty (render.expr p) l | (p, l) <- lests (reached defs part) ]
      where
        ordinary = Set.fromList (map rangeOf (reached defs part))
        lests xs = [ (p, l) | Regulative _ d <- xs, Party _ p <- [d.subject], Just l <- [d.lest] ]
        remedy seen inBreach l
          | rangeOf l `Set.member` seen = []
          | otherwise =
              [ InstalmentDropped
                  { site = rangeOf owed, duty = oneLine (Regulative emptyAnno (alone o)), after = "PARTY " <> inBreach <> " DOES " <> render.pat d.action.action
                  , beside = oneLine (Regulative emptyAnno d {hence = Nothing}) <> " RAND " <> oneLine owed
                  , endedAt }
              | Regulative _ d <- xs
              , d.action.modal `elem` [DMust, DDo]
              , Party _ p <- [d.subject], render.expr p == inBreach
              , Just next <- [d.hence]
              , owed@(Regulative _ o) <- starting next
              , o.action.modal `elem` [DMust, DDo]
              , rangeOf owed `Set.notMember` ordinary ]
              <> concat [ remedy (Set.insert (rangeOf l) seen) (render.expr p) l' | (p, l') <- lests xs ]
          where xs = reached defs l

    -- the inner ending once more, with nothing of its own to end
    again line f = case line of
      EndsUpon _ acts _ -> Text.intercalate " RAND "
        [ actorText a.actor <> " MAY " <> render.pat a.action.action <> foldMap (\ g -> " PROVIDED " <> oneLine g) a.action.provided <> " HENCE " <> oneLine f
        | a <- acts ]
      EndsOnDay _ day notice _ _ -> heading day <> " FULFILLED HENCE " <> oneLine f
        <> foldMap (const ", inside what the notice leads to") notice
    heading = \ case
      OnDay _ e       -> "EXPIRES ON " <> oneLine e
      AfterLength _ e -> "EXPIRES AFTER " <> oneLine e

    alone o = o {hence = Nothing, lest = Nothing}

    -- the same party and the same constructor. A name that the ban binds matches
    -- any act, and one whose act is left open is not one act with the other
    sameAct p d a = sameParty && headOf d.action.action == headOf a.action.action && isJust (headOf d.action.action)
      where sameParty = case a.actor of
              AnyParty _   -> True
              OneParty _ q -> render.expr p == render.expr q
    headOf = \ case
      PatApp _ n _ -> Just (getUnique n)
      _            -> Nothing

    -- the duties an expression starts with, through what joins or chooses them
    starting = go (Set.empty)
      where
        go seen e = case e of
          RAnd _ a b -> go seen a <> go seen b
          ROr _ a b  -> go seen a <> go seen b
          IfThenElse _ _ t f -> go seen t <> go seen f
          MultiWayIf _ gs o -> concat [ go seen b | MkGuardedExpr _ _ b <- gs ] <> go seen o
          Consider _ _ bs -> concat [ go seen b | MkBranch _ _ b <- bs ]
          Where _ b _ -> go seen b
          LetIn _ _ b -> go seen b
          App _ f _ | Set.notMember (getUnique f) seen, Just b <- Map.lookup (getUnique f) defs -> go (Set.insert (getUnique f) seen) b
          Regulative {} -> [e]
          _ -> []

    -- @c ROR (PARTY p MAY leave)@, with nothing after the permission, beside a
    -- side with a duty in it
    exits sides =
      [ ExitByRor {site = rangeOf s, exit = oneLine s, heading = "UNTIL PARTY " <> render.expr p <> " DOES " <> render.pat d.action.action}
      | (i, s@(Regulative _ d)) <- indexed
      , d.action.modal == DMay, isNothing d.lest, isNothing d.due, maybe True isFulfilledName d.hence
      , Party _ p <- [d.subject]
      , or [ any isDuty (reached defs o) | (j, o) <- indexed, j /= i ] ]
      where indexed = zip [0 :: Int ..] sides
    isDuty = \ case
      Regulative _ d -> d.action.modal `elem` [DMust, DDo, DMustNot]
      _              -> False
    sidesOf = \ case
      ROr _ a b -> sidesOf a <> sidesOf b
      e         -> [e]

-- | Where the rules stand that a last day can reach: the parts of every @EXPIRES@
-- and what they name. A rule there with no @WITHIN@ is due on the last day, so its
-- @LEST@ is not out of reach.
dueOnALastDay :: Module Resolved -> [SrcRange]
dueOnALastDay m =
  [ r
  | Ended _ ends part _ <- Optics.toListOf (Optics.gplate @(Expr Resolved) Optics.% Optics.cosmosOf (Optics.gplate @(Expr Resolved))) m
  , or [ True | EndsOnDay {} <- ends ]
  , Regulative ann _ <- reached (definitionsOf m) part
  , Just r <- [rangeOf ann] ]

actsOf :: Ending Resolved -> [EndingAct Resolved]
actsOf = \ case
  EndsUpon _ acts _              -> acts
  EndsOnDay _ _ notice back _    -> toList notice <> toList back

isFulfilledName :: Expr Resolved -> Bool
isFulfilledName = \ case
  App _ n [] -> rawName (getActual n) == NormalName "FULFILLED"
  _          -> False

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
