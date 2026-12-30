-- | What the names in a position stand for, as text for the explorer's state
-- key and for nothing else (legalese/l4-ide#1165).
--
-- The key is mostly the residual as printed, with what the replay has worked
-- out read back into it. A name the replay has not worked out, a function it
-- cannot spell, and a section @GIVEN@ that a @WITH@ has given another value
-- all print as the name alone, so two positions that differ only in what such
-- a name stands for print the same. Taken for one state, only the first one's
-- future is drawn, and @always@ is then said to hold of a contract that can
-- break it.
--
-- So the key also holds, for each such name, what the evaluator holds for it:
-- the value, or the expression still to be worked out, with the names in that
-- read the same way. Nothing is forced: forcing early would change what a
-- later @RECALL@ answers.
--
-- The line after a @ONCE ALL HAVE@ join is not in a member's residual at all
-- (it says @HENCE `the join`@), and can read any name the @EVERY@ could. So
-- for a member the key holds the place in the source its @EVERY@ is written
-- at, which says which line follows the join, and everything its environment
-- has that can differ between positions, which says what the line reads.
--
-- What differs between positions for no reason is left out: the numbers it
-- gives the markers it makes during a run. So is a top-level name that no
-- other definition is spelled like, so that whether the replay happened to
-- work out a party written as one makes no difference. A top-level name that
-- another is spelled like (two sections each with a rule of one name) is
-- listed by what it stands for, because the printed residual cannot tell the
-- two apart.
--
-- The instants the evaluator binds (@THE ARMING@ and the like) differ between
-- positions that print alike. Under @--grid@, whose key holds the clock, the
-- text says the instant of each one that something in it reads as a value: a
-- guard (@PROVIDED (THE JOIN MINUS THE ARMING) AT MOST 3@), or an argument or a
-- @WHERE@ name that a guard goes on to read ('scInstants', legalese/l4-ide#1489).
-- One written in the @HENCE@ or @LEST@ of a duty is not said there, because it
-- is that duty's own and not the one its environment holds: the key holds the
-- instant the duty was armed at beside this text ('L4.Lts.Explore.armedAt').
-- One in a duty that a name stands for is said as its environment holds it,
-- though handing the duty on binds it anew: that merges nothing and costs states.
-- An instant that is the anchor of a deadline is not said either: the key holds
-- the deadline it fixes. By regions none of them is said, and two positions
-- whose live deadlines come in the same order are one state
-- ('L4.Lts.Explore.ClockDropped').
--
-- Two positions with the same text stand for the same things, up to the depth
-- 'depthLimit'. Deeper than that the text stops, and the names it stopped at
-- are returned: a value handed on from round to round of a contract that
-- calls itself (@loop (n PLUS 1)@) would otherwise be a new state every round,
-- and never finish. The caller says that those positions were compared by
-- name only. The converse does not hold: the same value reached by two
-- different expressions gives two texts, and so two states where one would
-- have done. That direction costs states.
module L4.Lts.Explore.Meaning
  ( Scope (..)
  , Root (..)
  , depthLimit
  , meanings
  ) where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Base.Text as Text
import Base.Text (textShow)
import qualified Optics

import L4.Evaluate.ValueLazy
import qualified L4.EvaluateLazy.Machine as Machine
import L4.Print (LayoutPrinter, prettyLayout)
import L4.Syntax

-- | Which names mean the same thing in every position.
data Scope = MkScope
  { scTopLevel :: !(Set Unique)
    -- ^ the names the replay resolves at the top level
  , scAmbiguous :: !(Set Unique)
    -- ^ the definitions of the modules in play that another is spelled like
    -- ('L4.Lts.Explore.readSitesOf')
  , scRebound  :: !(Set Unique)
    -- ^ the section @GIVEN@s. They are top-level names, but "L4.Discharge"
    -- passes each to its readers as a parameter under the same unique, so a
    -- @WITH@ gives it another value in the environment
  , scInstants :: !Bool
    -- ^ say the instant of each @THE ARMING@, @THE JOIN@ and @THE DEADLINE@
    -- that the text reads as a value
  }

-- | One part of a position.
data Root
  = RootExpr !Environment !(Expr Resolved)
    -- ^ an expression of the residual, as written (what the replay worked out
    -- is in its environment and is not read back into it), and the
    -- environment it closed over
  | RootNext !Environment !(Expr Resolved)
    -- ^ the same, for the @HENCE@ or the @LEST@ of an obligation that waits: a
    -- lifecycle noun written in it is that obligation's, and is not in the
    -- environment yet
  | RootEnv !Environment !Text
    -- ^ everything that can vary in the environment of a member waiting on a
    -- join, and where in the source the @EVERY@ it belongs to is written
  | RootValue !WHNF
    -- ^ a ledger value or a kept answer, held by what it is made of (a number
    -- as the fraction it is, a constructor by its unique), which its printed
    -- form may not say
  | RootText !Text
    -- ^ text the key holds as it is: what a breached position's pending
    -- obligation goes on to do, which the waiting line does not print

-- | How many links deep a name is followed. A link is something still to be
-- worked out, or a closure or contract that holds an environment; the cells of
-- a list or a record are data and are not links, so a long finite roll is no
-- deeper than a short one. A chain of links this long is a value handed on
-- from round to round, not one written in the source: what a @WHERE@ defines
-- in terms of another @WHERE@ is a few deep.
--
-- Measured on nye, 2026-12-22. The 300 tracked files with a @#TRACE@ need at
-- most 3: at 3 to 8 none of their graphs changes. The number of positions that
-- differ at this depth is a power of it, in the number of ways a value is built
-- up each round: two ways give 95 states at 5 (1.2 s) and 191 at 6, three give
-- 608 at 5 (9.9 s, 0.8 GB) and 1823 at 6 (30 s, 1.8 GB). Contracts that build a
-- value up that way and never read it are the cost; the old explorer took them
-- for 2 states by comparing the name alone.
depthLimit :: Int
depthLimit = 5

-- | What a walk has seen: the references already written, so that a shared
-- or cyclic structure is written once.
data Walk = MkWalk
  { wkScope :: !Scope
  , wkSeen  :: !(IORef (Map Address [(IORef Thunk, Int)]))
  , wkCount :: !(IORef Int)
  , wkDepth :: !(IORef Int)
  , wkLabel :: !(IORef Text)
    -- ^ what is being written, for the report of what was cut off
  , wkCut   :: !(IORef [Text])
  }

-- | The texts of the things in the roots that can differ between positions,
-- in order, and what was too deep to write.
meanings :: Scope -> [Root] -> IO ([Text], [Text])
meanings scope roots = do
  seen <- newIORef Map.empty
  count <- newIORef 0
  depth <- newIORef 0
  label <- newIORef ""
  cut <- newIORef []
  let walk = MkWalk {wkScope = scope, wkSeen = seen, wkCount = count, wkDepth = depth, wkLabel = label, wkCut = cut}
      named what act = writeIORef walk.wkLabel what *> act
  texts <- for roots \ case
    RootExpr env e -> (<>) <$> rootNames walk named env e <*> instants walk env (pointsIn [e])
    RootNext env e -> rootNames walk named env e
    RootEnv env site -> do
      entries <- for [ (u, rf) | (u, rf) <- Map.toList env, varies walk u ] \ (u, rf) ->
        labelled (if u.sort == 'e' then "e" else textShow u) <$> named "a value a join reads" (reference walk rf)
      pure (labelled "site" site : entries)
    RootValue v -> pure <$> named "a ledger value or answer" (value walk v)
    RootText t -> pure [t]
  stopped <- readIORef cut
  pure (concat texts, nubOrd (reverse stopped))
  where
    labelled name text = name <> "=" <> text
    rootNames walk named env e = do
      bound <- for [ (r, rf) | r <- namesIn e, Just rf <- [runBound walk env r] ] \ (r, rf) -> do
        let name = unqualifiedNameToText (getOriginal r)
        labelled name <$> named name (reference walk rf)
      -- a name the replay resolves at the top level means the same in every
      -- position, but two definitions can be spelled alike (two sections
      -- each with a rule of one name), and the printed residual says only the
      -- spelling: for those the key holds which definition it is
      let which = [ labelled (unqualifiedNameToText (getOriginal r)) ("c " <> nameKey r)
                  | r <- namesIn e, isNothing (runBound walk env r), isAmbiguous walk (getUnique r) ]
      pure (bound <> which)

namesIn :: Expr Resolved -> [Resolved]
namesIn = Optics.toListOf (Optics.gplate @Resolved)

-- | The lifecycle nouns that an expression, or a part of a rule, reads as values
-- in the environment it is written in. The @HENCE@ and the @LEST@ of a duty
-- written inside it are left out: a noun there is that duty's own.
pointsIn :: Optics.GPlate (Expr Resolved) x => x -> [LifecyclePoint]
pointsIn = nubOrd . concatMap point . Optics.toListOf (Optics.gplate @(Expr Resolved))
  where
    point = \ case
      Lifecycle _ p  -> [p]
      Regulative _ d -> pointsIn d {hence = Nothing, lest = Nothing}
      e              -> pointsIn e

-- | What an environment holds for these nouns, when the text is to say it. A
-- noun that it does not hold is bound when the thing is handed on.
instants :: Walk -> Environment -> [LifecyclePoint] -> IO [Text]
instants walk env ps
  | walk.wkScope.scInstants, Just held <- Machine.lifecycleOf env =
      sequence
        [ ((lifecyclePointWords p <> "=") <>) <$> reference walk rf
        | p <- ps
        , Just rf <- [case p of
            LifecycleJoin     -> held.join
            LifecycleDeadline -> held.deadline
            LifecycleArming   -> Just held.armed
            LifecycleInstant  -> Nothing] ]
  | otherwise = pure []

-- | Whether what an environment holds under this unique can differ between
-- positions: not a builtin (@b@), an instant the evaluator binds (@l@) or a
-- marker it makes for a join (@s@), and either local or a section @GIVEN@.
varies :: Walk -> Unique -> Bool
varies walk u =
  -- 'r' is the mark an environment carries when a module it holds reads the norm log
  -- ('normLogImportedUnique'): no definition, and no value a join reads
  u.sort `notElem` ['b', 'l', 's', 'r']
    && (not (Set.member u walk.wkScope.scTopLevel) || Set.member u walk.wkScope.scRebound)

-- | Whether a name is a top-level term of the modules that another is spelled
-- like: the same in every position, but only the unique says which of the two
-- it is. A name that no other is spelled like is not listed, so that whether a
-- party is still an expression or has been worked out to a value, which prints
-- alike, does not make two states.
isAmbiguous :: Walk -> Unique -> Bool
isAmbiguous walk u = Set.member u walk.wkScope.scAmbiguous && Set.member u walk.wkScope.scTopLevel

-- | The reference a name stands for in an environment, when that can differ
-- between positions.
runBound :: Walk -> Environment -> Resolved -> Maybe Reference
runBound walk env r
  | varies walk u = Map.lookup u env
  | otherwise     = Nothing
  where
    u = getUnique r

-- | The names of an expression still to be worked out, each as what it stands
-- for, in order.
namesOf :: Walk -> Environment -> [Resolved] -> IO Text
namesOf walk env rs = do
  texts <- for rs \ r -> case runBound walk env r of
    Just rf -> reference walk rf
    Nothing
      | Set.member (getUnique r) walk.wkScope.scTopLevel -> pure (nameKey r)
      -- bound inside the expression itself
      | otherwise -> pure "-"
  pure ("{" <> Text.intercalate ";" texts <> "}")

-- | A name as the key writes it. A number the evaluator gave during the run
-- (@e@, @s@) depends on the path taken, so such a name is its spelling.
nameKey :: Resolved -> Text
nameKey r
  | u.sort `elem` ['e', 's'] = unqualifiedNameToText (getOriginal r)
  | otherwise                = textShow u
  where
    u = getUnique r

-- | What a reference holds, to the depth 'depthLimit'.
reference :: Walk -> Reference -> IO Text
reference walk = follow walk []

-- | One link deeper, or the text stops here. Only what is still to be worked
-- out, and what holds an environment, counts as a link: the cells of a list or
-- a record are data, and a finite one is no deeper for being long.
deeper :: Walk -> IO Text -> IO Text
deeper walk act = do
  d <- readIORef walk.wkDepth
  if d >= depthLimit
    then cutOff walk *> pure "…"
    else do
      writeIORef walk.wkDepth (d + 1)
      t <- act
      writeIORef walk.wkDepth d
      pure t

-- | Say that what is being written was cut off.
cutOff :: Walk -> IO ()
cutOff walk = do
  what <- readIORef walk.wkLabel
  modifyIORef' walk.wkCut (what :)

follow :: Walk -> [IORef Thunk] -> Reference -> IO Text
follow walk passed rf
  | rf.pointer `elem` passed = pure "loop"
  | otherwise = do
      seen <- readIORef walk.wkSeen
      case lookup rf.pointer (Map.findWithDefault [] rf.address seen) of
        Just k  -> pure ("@" <> textShow k)
        Nothing -> readIORef rf.pointer >>= \ case
          -- an argument that is only another name stands for what that
          -- name does; written out, a recursive contract that hands a
          -- value on would grow by one link a round
          Unevaluated _ (Var _ r) env
            | Just next <- runBound walk env r -> follow walk (rf.pointer : passed) next
          -- a recorded part that is worked out when it is needed holds a placeholder
          -- for a reader that evaluates nothing, which is no text anyone wrote and
          -- reads the same whatever the part is: it has no text that two runs would
          -- agree on, so it is compared by name only and the caller says so, as for an
          -- environment ('L4.EvaluateLazy.Machine.laterPart', legalese/l4-ide#1358)
          Unevaluated _ e _
            | isLaterPlaceholder e -> register *> cutOff walk *> pure "later part"
          Unevaluated _ e env
            | written walk env e -> suspended walk env e
            | otherwise          -> register *> deeper walk (suspended walk env e)
          WHNF v -> composite v
          WHNFWhen _ v e env -> do
            register
            deeper walk do
              now <- value walk v
              again <- suspended walk env e
              pure (now <> " when " <> again)
  where
    -- a number, a string or a constructor of nothing is written each time:
    -- whether two of them are one object says nothing
    composite v = case v of
      ValNumber{}               -> value walk v
      ValString{}               -> value walk v
      ValDate{}                 -> value walk v
      ValNil                    -> value walk v
      ValConstructor _ []       -> value walk v
      ValUnappliedConstructor{} -> value walk v
      -- the cells of data hold what they hold, and are shared or not
      ValCons{}                 -> register *> value walk v
      ValConstructor{}          -> register *> value walk v
      _                         -> register *> deeper walk (value walk v)
    register = do
      k <- readIORef walk.wkCount
      writeIORef walk.wkCount (k + 1)
      modifyIORef' walk.wkSeen (Map.insertWith (<>) rf.address [(rf.pointer, k)])

-- | Whether an expression is written as its value would be: a literal, or a
-- top-level name with no arguments.
written :: Walk -> Environment -> Expr Resolved -> Bool
written walk env = \ case
  Lit{}      -> True
  App _ r [] -> isNothing (runBound walk env r) && Set.member (getUnique r) walk.wkScope.scTopLevel
  _          -> False

-- | An expression still to be worked out. A literal, and a top-level name
-- with no arguments, are written as their values are, so that whether the
-- replay happened to work one out makes no difference.
suspended :: Walk -> Environment -> Expr Resolved -> IO Text
suspended walk env e = suspendedReading (pointsIn [e]) walk env e

-- | The same, with the lifecycle nouns whose instants its own text is said to read.
suspendedReading :: [LifecyclePoint] -> Walk -> Environment -> Expr Resolved -> IO Text
suspendedReading ps walk env = \ case
  Lit _ (NumericLit _ r) -> pure ("n " <> textShow r)
  Lit _ (StringLit _ s)  -> pure ("s " <> textShow s)
  App _ r []
    | Nothing <- runBound walk env r
    , Set.member (getUnique r) walk.wkScope.scTopLevel -> pure ("c " <> nameKey r)
  e -> syntax walk env (prettyLayout e) (namesIn e) ps

-- | An expression as it prints, what its names stand for, and the instants it reads.
syntax :: Walk -> Environment -> Text -> [Resolved] -> [LifecyclePoint] -> IO Text
syntax walk env printed rs ps = do
  names <- namesOf walk env rs
  at' <- instants walk env ps
  pure ("`" <> printed <> "`" <> names <> Text.concat [ "[" <> t <> "]" | t <- at' ])

value :: Walk -> WHNF -> IO Text
value walk = \ case
  ValNumber r -> pure ("n " <> textShow r)
  ValString s -> pure ("s " <> textShow s)
  ValDate d -> pure ("date " <> textShow d)
  ValTime t -> pure ("time " <> textShow t)
  ValDateTime t zone -> pure ("datetime " <> textShow t <> " " <> zone)
  ValNil -> pure "[]"
  ValCons x xs -> applied ":" [x, xs]
  ValConstructor r [] -> pure ("c " <> nameKey r)
  ValConstructor r args -> applied ("c " <> nameKey r) args
  ValUnappliedConstructor r -> pure ("c " <> nameKey r)
  ValClosure sig body env -> do
    body' <- suspended walk env body
    pure ("fn " <> Text.unwords (map nameKey (Optics.toListOf (Optics.gplate @Resolved) sig)) <> " " <> body')
  ValObligation env party act opens due hence lest -> do
    party' <- either (suspended walk env) (value walk) party
    act' <- whole env act
    opens' <- either (maybe (pure "-") (whole env)) (maybe (pure "-") (value walk)) opens
    due' <- either (maybe (pure "-") (whole env)) (value walk) due
    hence' <- next env hence
    lest' <- maybe (pure "-") (next env) lest
    pure (Text.unwords ["obligation", party', act', opens', due', hence', lest'])
  ValROp env op l r -> do
    l' <- either (suspended walk env) (value walk) l
    r' <- either (suspended walk env) (value walk) r
    pure (Text.unwords [textShow op, "(" <> l' <> ")", "(" <> r' <> ")"])
  -- what it goes on with tells two such values apart, not only the answer
  ValHeld _ compound -> value walk compound
  ValGroup _ grp -> do
    rule' <- whole grp.env grp.rule
    left' <- traverse (value walk) grp.left
    pure (Text.unwords (["group", rule', textShow grp.doneBy, textShow grp.latestDue, textShow grp.onceWithin] <> left'))
  ValQuantified env d -> whole env d
  ValNullaryBuiltinFun f -> pure (textShow f)
  ValUnaryBuiltinFun f -> pure (textShow f)
  ValBinaryBuiltinFun f -> pure (textShow f)
  ValConnective c -> pure (textShow c)
  ValTernaryBuiltinFun f -> pure (textShow f)
  ValPartialTernary f a -> applied (textShow f) [a]
  ValPartialTernary2 f a b -> applied (textShow f) [a, b]
  ValTerm t -> pure ("term " <> textShow t)
  ValAssumed r _ -> pure ("assumed " <> nameKey r)
  -- these have no text that two runs would agree on: they are compared by
  -- name only, and the caller says so
  ValEnvironment{} -> cutOff walk *> pure "opaque"
  ValBreached{} -> cutOff walk *> pure "opaque"
  where
    applied tag args = do
      args' <- traverse (reference walk) args
      pure ("(" <> Text.unwords (tag : args') <> ")")
    -- a part of a contract as it prints, with the names in it
    whole :: (LayoutPrinter x, Optics.GPlate Resolved x, Optics.GPlate (Expr Resolved) x) => Environment -> x -> IO Text
    whole env x = syntax walk env (prettyLayout x) (Optics.toListOf (Optics.gplate @Resolved) x) (pointsIn x)
    -- what an obligation hands on: a noun written in it is the obligation's own. What a name in it stands for is
    -- written as anywhere else, since the walk writes a shared reference once and a guard can read the same name
    next = suspendedReading [] walk
