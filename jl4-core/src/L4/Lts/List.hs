{-# LANGUAGE PatternSynonyms #-}
-- | The list: the position of a @#TRACE@, as a plain-text list a reader who
-- does not program can follow.
--
-- It says nothing the back end has not already said — the marking is
-- "L4.Lts.Marking"'s, every prediction is "L4.Lts.WhatIf"'s replay — it only
-- puts words to them. The words are chosen for a reader who is not a
-- programmer, so nothing here prints a Haskell constructor: an outcome is
-- "done; on to what follows", not @Matched ToHence@.
--
-- The four things the list answers:
--
-- * what is owed, by whom, due when;
-- * what would discharge it;
-- * what would put you in breach;
-- * the next deadline.
--
-- And the two it does not: where in the contract you are, and what happens
-- after what you are about to do. The @--steps@ log is the history, not the
-- future.
--
-- == Loud and silent
--
-- * A candidate the what-if cannot run is LISTED under "could not be tried",
--   with the reason. It is never dropped, because a list that omitted it would
--   say "nothing else can happen".
-- * An act whose pattern BINDS a variable is a SET of acts, and the list
--   answers for the set: the line names the set, the verdict beside it is the
--   machine's for ONE act drawn from it, and the two lines under the bullet
--   ('boundLines') say which is which. That the binder matches whatever the
--   event carries is the rule's own text; that the act discharges is the
--   replay's word. The set goes under the heading its witness's verdict puts
--   it under, and only a witness the contract passed over, or none at all,
--   leaves it under "could not be tried".
-- * The enabled set is an over-approximation of what the contract allows: a
--   tick or an act that the replay reports as advancing may be one the
--   contract's own guards would refuse in a fuller run. The replay is the
--   machine's word for THIS position only.
-- * An @RAND@ or @ROR@ of two breaches is one breach: the evaluator reduces a
--   pair of breaches of any kind ('RBinOp2' in "L4.EvaluateLazy.Machine"), and
--   the list shows the one it returned.
-- * A fresh position ('freshTrace') is the contract at its @AT 0@ with no
--   events, exactly as @#TRACE c AT 0 WITH@ would give. It is not "the
--   contract in general".
-- * "Next deadline" is the soonest deadline the machine CONFIRMED. A tick the
--   replay refused ('confirmTick') is a number the machine did not bear out,
--   and it is never printed as a date; the obligation is named on the line as
--   one whose deadline is not known here, so the soonest confirmed date is
--   never read as the soonest date.
module L4.Lts.List
  ( -- * The report
    TraceReport (..)
  , Standing (..)
  , reportOf
  , reportFrom
    -- * A trace that is not in the file
  , freshTrace
  , notTried
  , outsetOf
    -- * Rendering
  , renderReport
  , renderStep
  , renderReports
  , reportJson
    -- * Spelling a party as a step names it
  , partyText
  ) where

import Base
import qualified Base.Text as Text
import Base.Text (textShow)
import qualified Data.Aeson as Aeson
import Data.Aeson ((.=))
import Data.Aeson.Types (Pair)

import L4.Annotation (HasSrcRange (..), emptyAnno)
import L4.Evaluate.ValueLazy (NF (..), Value (..))
import L4.EvaluateLazy
  ( EntityInfo
  , EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , ReductionOutcome (..)
  , prettyEvalException
  , prettyRefusal
  )
import L4.EvaluateLazy.DeonticStep
import L4.EvaluateLazy.Machine (pattern ValFulfilled)
import L4.Lts.Ahead (Ahead (..), lookAhead)
import L4.Lts.Marking
import L4.Lts.WhatIf
-- the fields are what @rangeOf …@'s @.start.line@ resolves through
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Print (prettyLayout)
import L4.Syntax
import L4.Utils.Ratio (prettyRatio)

-- | Everything the list says about one @#TRACE@.
data TraceReport = MkTraceReport
  { rpContract :: !Text
    -- ^ the contract as the directive names it, on one line
  , rpLine     :: !(Maybe Int)
    -- ^ the directive's line in its file; 'Nothing' for a 'freshTrace'
  , rpEvents   :: ![Text]
    -- ^ the events as written, in order
  , rpClock    :: !(Maybe Rational)
    -- ^ where the contract clock stands after them; 'Nothing' when no one can
    -- say, and then nothing is dated
  , rpStanding :: !Standing
  , rpOwed     :: ![NormPlacement]
    -- ^ the marking: empty when the contract has ended
  , rpEnabled  :: ![Outcome]
    -- ^ every candidate, tried, in the what-if's order
  , rpNext     :: !(Maybe (Rational, [LiveNorm]))
    -- ^ the soonest live deadline the machine CONFIRMED (a 'TickPast' whose
    -- verdict is not 'Untried'), and whose it is. A deadline 'deadlineOf'
    -- computed and the machine refused is not a deadline this reports; it is
    -- in 'rpUnknown' instead
  , rpUnknown  :: ![LiveNorm]
    -- ^ the live obligations that have a deadline the list could not confirm:
    -- a 'NoTick' with a @WITHIN@, or a 'TickPast' the replay refused. Named on
    -- the "Next deadline" line, so that the soonest confirmed date is never
    -- read as the soonest date
  , rpDeadlines :: ![(LiveNorm, Rational)]
    -- ^ every live obligation whose absolute deadline the what-if computed AND
    -- the machine confirmed (the tick past it revealed an expiry, see
    -- 'confirmTick'); an obligation whose @WITHIN@ the residual still holds
    -- unevaluated is dated through this, not guessed
  , rpActions  :: ![(LiveNorm, Text)]
    -- ^ every live obligation whose act the what-if could instantiate, with
    -- that act as it would be written (@payment OF 2@); the "Owed now" line
    -- names this rather than the pattern when it is known
  , rpSteps    :: ![DeonticStep]
    -- ^ the step log of the trace as written
  , rpAhead    :: !(Maybe Ahead)
    -- ^ what it can still come to, for a contract in progress, if that was
    -- looked at
  }

-- | Where the contract stands after the events.
data Standing
  = InProgress
  | Fulfilled
  | InBreach !Blame
  | NotEvaluated !Text   -- ^ the directive errored or refused; the text says why
  deriving stock (Eq, Show)

-- | Replay the trace, try every candidate, and gather the answers. A contract
-- in progress is followed further, over so many situations at most.
reportOf :: Int -> Rig -> Trace -> IO (Maybe TraceReport)
reportOf ahead rig tr = enabledSet rig tr >>= traverse \es -> do
  let rp = reportFrom tr es
  case rp.rpStanding of
    InProgress | ahead > 0 -> (\a -> rp { rpAhead = Just a }) <$> lookAhead ahead rig tr es
    _ -> pure rp

-- | The answers, read off an enabled set already tried. Pure, so that a test
-- can hand it an outcome the replay would not produce on its own.
reportFrom :: Trace -> EnabledSet -> TraceReport
reportFrom tr es =
  MkTraceReport
    { rpContract = Text.unwords (Text.words (prettyLayout tr.trContract))
    , rpLine     = (.start.line) <$> rangeOf tr.trDirective
    , rpEvents   = map (Text.unwords . Text.words . prettyLayout) tr.trEvents
    , rpClock    = pos.posClock
    , rpStanding = standing
    , rpOwed     = case standing of
        InProgress -> pos.posMarking
        _          -> []   -- a breach is the standing, not a place owed
    , rpEnabled  = es.esOutcomes
    , rpNext     = listToMaybe (sortOn fst confirmedTicks)
    , rpUnknown  = unknown
    , rpDeadlines = [ (n, d) | (d, ns) <- confirmedTicks, n <- ns ]
    , rpActions  = [ (n, prettyLayout a) | o <- es.esOutcomes, ActBy n <- [o.ocCandidate.cdKind], Just a <- [o.ocCandidate.cdShape] ]
    , rpSteps    = pos.posSteps
    , rpAhead    = Nothing
    }
  where
    pos = es.esPosition
    standing = standingOf pos.posResult
    -- only a tick the machine confirmed dates anything: 'confirmTick' turns a
    -- tick whose arithmetic the machine did not bear out into an 'Untried',
    -- and that number is exactly the one not to print
    confirmedTicks = [ (d, ns) | o <- es.esOutcomes, TickPast d ns <- [o.ocCandidate.cdKind], notUntried o.ocVerdict ]
    unknown =
      [ n | o <- es.esOutcomes, TickPast _ ns <- [o.ocCandidate.cdKind], not (notUntried o.ocVerdict), n <- ns ]
      <> [ n | o <- es.esOutcomes, NoTick n <- [o.ocCandidate.cdKind], hasDeadline n ]
    notUntried = \ case
      Untried _ -> False
      _         -> True
    hasDeadline n = case n.lnDue of
      NoDeadline -> False
      _          -> True

-- | The report on a contract that could not be tried at its outset, and why.
notTried :: Expr Resolved -> Text -> TraceReport
notTried contract why = MkTraceReport
  { rpContract = Text.unwords (Text.words (prettyLayout contract)), rpLine = Nothing, rpEvents = [], rpClock = Just 0
  , rpStanding = NotEvaluated why, rpOwed = [], rpEnabled = [], rpNext = Nothing, rpUnknown = [], rpDeadlines = []
  , rpActions = [], rpSteps = [], rpAhead = Nothing }

standingOf :: EvalDirectiveResult -> Standing
standingOf res = case res.result of
  Reduction (Reduced (MkNF v)) -> case v of
    ValFulfilled  -> Fulfilled
    ValBreached r -> InBreach (blameOf r)
    _             -> InProgress
  Reduction (Reduced Omitted)    -> NotEvaluated "the result was omitted"
  Reduction (ReducedRefused ref) -> NotEvaluated (Text.unlines (prettyRefusal ref))
  Reduction (ReducedErrored exc) -> NotEvaluated (Text.unlines (prettyEvalException exc))
  Assertion _                    -> NotEvaluated "not a #TRACE"

-- | A @#TRACE name AT 0 WITH@ — no events — for a rule the file does not
-- trace, so that a contract can be listed at its outset without editing the
-- file. The rule is found as 'ruleNamed' finds it: one that takes no inputs,
-- at the top level or under a @§@ heading, its name written without
-- backticks. The directive is appended to the module's top level so the
-- replay can find it ('replay' matches directives by equality with the ones
-- the module carries); it names the rule by its unique, so a rule under a
-- heading resolves from there.
freshTrace :: EntityInfo -> Module Resolved -> Text -> Either Text (Module Resolved, Trace)
freshTrace info m wanted = outsetOf m <$> ruleNamed info m wanted

-- | The @#TRACE@ of a contract at its @AT 0@ with no events, and the module
-- with it.
outsetOf :: Module Resolved -> Expr Resolved -> (Module Resolved, Trace)
outsetOf (MkModule a uri (MkSection sa sn saka decls)) contract =
  (m', MkTrace {trDirective = directive, trContract = contract, trStart = start, trEvents = []})
 where
  start     = Lit emptyAnno (NumericLit emptyAnno 0)
  directive = Contract emptyAnno contract start []
  m' = MkModule a uri (MkSection sa sn saka (decls <> [Directive emptyAnno directive]))

----------------------------------------------------------------------------
-- Text
----------------------------------------------------------------------------

-- | The lists of a file's traces, one after another.
renderReports :: Bool -> [TraceReport] -> Text
renderReports withSteps = Text.intercalate "\n" . map (renderReport withSteps)

-- | The list, as text. The step log is appended when asked for.
renderReport :: Bool -> TraceReport -> Text
renderReport withSteps rp = Text.unlines $
  [ heading ]
  <> map ("    " <>) rp.rpEvents
  <> [ "  " <> standingLine ]
  <> owedBlock
  <> block "What would discharge it (the contract ends fulfilled):" discharges
  <> block "What would put someone in breach:" breaches
  <> block "What would move things along (neither ends nor breaches it):" advances
  <> block "What the contract would pass over (nothing changes):" ignored
  <> block "What could not be tried:" untriable
  <> nextLine
  <> maybe [] (block "Looking further ahead:" . map pure . aheadLines) rp.rpAhead
  <> stepsBlock
  where
    heading =
      rp.rpContract <> " — "
      <> (case rp.rpEvents of
            [] -> "before anything has happened"
            es -> "after " <> count (length es) "event")
      <> maybe ", the clock is not known here" (\ c -> ", the clock stands at " <> prettyRatio c) rp.rpClock
      <> maybe "" (\ l -> " (the #TRACE on line " <> textShow l <> ")") rp.rpLine

    standingLine = case rp.rpStanding of
      InProgress     -> "Standing: in progress."
      Fulfilled      -> "Standing: FULFILLED — nothing more is owed."
      InBreach b     -> "Standing: BREACHED — " <> blameLine b <> "."
      NotEvaluated t -> "Standing: could not be worked out — " <> Text.replace "\n" "\n    " (Text.strip t)

    owedBlock = case rp.rpStanding of
      InProgress | null rp.rpOwed -> ["", "  Owed now: nothing."]
      InProgress -> "" : "  Owed now:" : map (("    - " <>) . placementLine rp.rpDeadlines rp.rpActions rp.rpClock) rp.rpOwed
      _ -> []

    -- an item is one or more lines; only its first gets the bullet
    discharges = [ [candidateLine o <> " → fulfilled"] <> boundLines o | o <- rp.rpEnabled, Discharging <- [o.ocVerdict] ]
    breaches   =
      [ [candidateLine o <> " → " <> w] <> boundLines o
      | o <- rp.rpEnabled
      , Breaching b <- [o.ocVerdict]
      , let w = blameLine b ]
    advances   =
      [ (candidateLine o <> " → then:") : map (("    · " <>) . placementLine [] [] (stampOf o)) m <> boundLines o
      | o <- rp.rpEnabled, Advancing m <- [o.ocVerdict] ]
    ignored    = [ [candidateLine o <> " — " <> passOverWords why] | o <- rp.rpEnabled, PassedOver why <- [o.ocVerdict] ]
    untriable  = [ [candidateLine o <> " — " <> Text.strip why] | o <- rp.rpEnabled, Untried why <- [o.ocVerdict] ]

    block _ [] = []
    block title items = "" : ("  " <> title) : concatMap bullet items
    bullet = \ case
      []       -> []
      (l : ls) -> ("    - " <> l) : map ("      " <>) ls

    -- the next deadline, from confirmed ticks only; an obligation whose
    -- deadline the list could not confirm is named, never silently left out
    nextLine = case (rp.rpNext, rp.rpUnknown) of
      (Nothing, []) -> []
      (Just (d, ns), []) -> [ "", "  Next deadline: " <> soonest d ns ]
      (Just (d, ns), us) -> [ "", "  Next deadline: " <> soonest d ns <> " — not counting " <> whose us <> ", whose deadline is not known here" ]
      (Nothing, us) -> [ "", "  Next deadline: not known here — " <> whose us <> " " <> hasHave us <> " a deadline this list could not work out" ]
    soonest d ns = prettyRatio d <> " (" <> whose ns <> ")"
    whose = Text.intercalate "; " . map (whoseNorm rp.rpActions)
    hasHave = \ case
      [_] -> "has"
      _   -> "have"

    stepsBlock
      | not withSteps = []
      | null rp.rpSteps = ["", "  Steps: none were logged."]
      | otherwise = "" : "  Steps, in order:" : map (("    " <>) . renderStep) rp.rpSteps

    -- the clock a candidate's outcome is relative to: the hypothetical's stamp
    stampOf o = either (const rp.rpClock) (Just . (.hyAt)) o.ocCandidate.cdHypothetical

-- | What a contract can still come to, in words. One step to fulfilment is
-- not said again.
aheadLines :: Ahead -> [Text]
aheadLines a = case (a.ahDoomed, a.ahFulfilled) of
  (Just who, _) -> [ "whatever anyone does or leaves undone, it ends in breach" <> byWhom who ]
  (_, Just path@(_ : _ : _)) -> ("it can end fulfilled: " <> pathText path) : deadEnds
  (_, Nothing) -> [ notFound | not a.ahFinished || a.ahLooked > 1 ] <> deadEnds
  _ -> deadEnds
 where
  byWhom who = if null who then "" else " (by " <> Text.intercalate " or " (toList who) <> ")"
  deadEnds = [ "once " <> pathText path <> ", it can only end in breach" | path <- take 3 (nubOrdOn (fmap stepText . listToMaybe . reverse) a.ahDeadEnds) ]
  notFound = "no way to end fulfilled was found in " <> count a.ahLooked "situation" <> ", each act tried once, as early as it can be done"
  pathText = Text.intercalate ", then " . map stepText
  stepText = candidateLine

-- | Why the contract passed an act over, in words. The classification is the
-- what-if's ('confirmAct', read from the machine's steps); this only puts
-- words to it.
passOverWords :: PassOver -> Text
passOverWords = \ case
  GuardFalse    -> "its condition (PROVIDED) does not hold"
  WrongAct      -> "it is not the act awaited"
  WrongParty    -> "it is not this party's to do"
  NoTaker       -> "no obligation in force took it"

-- | One place on the norm plane, in words. The clock is what a residual
-- countdown counts from, so the due date can be given absolutely; an
-- obligation whose countdown has not started is dated from the confirmed
-- deadlines when it is among them. The act is named as it would be written
-- when the what-if could instantiate it ('TraceReport.rpActions'), else as the
-- pattern.
placementLine :: [(LiveNorm, Rational)] -> [(LiveNorm, Text)] -> Maybe Rational -> NormPlacement -> Text
placementLine confirmed actions clock = \ case
  InEffect n -> Text.unwords $ [ normLine actions n ] <> dueWords n (lookup n confirmed)
  Created {crSource} -> "not yet started: " <> crSource
  Violated b -> "in breach: " <> blameLine b
  Lapsed b -> "no longer available (this alternative was lost; the contract stands): " <> blameLine b
  where
    dueWords n known = case (n.lnDue, known) of
      (NoDeadline, _)                 -> ["— no deadline"]
      -- a WITHIN that is still the expression the rule wrote, but whose value
      -- is known, is said as a number of units from now, as a countdown is:
      -- whether the machine worked it out or the list did, and not as the
      -- expression, which would put a name beside a number
      (UnforcedDeadline _, Just d)    -> ["— " <> untilWord n.lnModal <> " " <> prettyRatio d <> maybe "" (\ c -> " (" <> prettyRatio (d - c) <> " from now)") clock]
      (UnforcedDeadline t, Nothing)   -> ["— " <> forWord n.lnModal <> " " <> t <> " from now"]
      (Remaining r, _)
        | Just c <- clock             -> ["— " <> untilWord n.lnModal <> " " <> prettyRatio (c + r) <> " (" <> prettyRatio r <> " from now)"]
        | otherwise                   -> ["— " <> forWord n.lnModal <> " " <> prettyRatio r <> " from now"]

-- | What a deadline means for each modal, in words. An obligation is due; a
-- permission is open until its deadline passes and a prohibition is in force
-- until it does. Only the words differ: what the deadline does is the
-- machine's.
untilWord, forWord :: DeonticModal -> Text
untilWord = \ case
  DMay     -> "open until"
  DMustNot -> "in force until"
  _        -> "due by"
forWord = \ case
  DMay     -> "open for"
  DMustNot -> "in force for"
  _        -> "due within"

-- | @who MUST what@, as the contract says it.
normLine :: [(LiveNorm, Text)] -> LiveNorm -> Text
normLine actions n = Text.unwords [ bearerText n.lnBearer, modalWord n.lnModal, actionText actions n ]

whoseNorm :: [(LiveNorm, Text)] -> LiveNorm -> Text
whoseNorm actions n = bearerText n.lnBearer <> ": " <> actionText actions n

-- | The act as it would be written, when known; else the pattern.
actionText :: [(LiveNorm, Text)] -> LiveNorm -> Text
actionText actions n = fromMaybe n.lnAction (lookup n actions)

bearerText :: Bearer -> Text
bearerText = \ case
  KnownParty t    -> t
  UnforcedParty t -> t

-- | Who does an act the list tried. The obligation is listed by its bearer as
-- the rule wrote it (@borrower MUST repay@), which is the input's name when the
-- machine has not forced the party. The act is by the VALUE that party is,
-- which the list worked out to build the act ('partyOf'): @alice does repay@,
-- as the breach beside it says @alice@. That holds whether or not the act could
-- then be built, for the party is kept on the candidate ('cdParty'). When the
-- party could not be worked out there is no value to name, and the line keeps
-- the rule's wording.
actorText :: Outcome -> LiveNorm -> Text
actorText o n = case (n.lnBearer, o.ocCandidate.cdParty) of
  (UnforcedParty _, Just p) -> p
  _                         -> bearerText n.lnBearer

-- | The hypothetical, in words: who does what, or time passing. An act the
-- what-if refused is still named as far as the residual could instantiate it
-- ('Candidate.cdShape'), and as the pattern only when it could not at all.
candidateLine :: Outcome -> Text
candidateLine o = case (o.ocCandidate.cdKind, o.ocCandidate.cdHypothetical) of
  -- a binding pattern names a SET of acts; the line is the set, and the
  -- witness that was actually replayed is printed under it ('boundLines')
  (ActBy n, hyp) | Just b <- o.ocCandidate.cdBound ->
    actorText o n <> " does " <> boundSetText b (shapeOr n)
      <> either (const "") (\ h -> " now (at " <> prettyRatio h.hyAt <> ")") hyp
  (ActBy n, Right h)       -> actorText o n <> " does " <> prettyLayout h.hyAction <> " now (at " <> prettyRatio h.hyAt <> ")"
  (ActBy n, Left _)        -> actorText o n <> " does " <> shapeOr n
  (TickPast d _, Right h)  -> "nothing happens by " <> prettyRatio d <> " (the clock reaches " <> prettyRatio h.hyAt <> ")"
  (TickPast d _, Left _)   -> "nothing happens by " <> prettyRatio d
  (NoTick n, _)            -> "time runs out on " <> normLine [] n
  where
    shapeOr n = maybe n.lnAction prettyLayout o.ocCandidate.cdShape

-- | The SET of acts a binding action pattern describes, in words. A binder
-- that IS the whole action leaves nothing else to name, so it is "anything"; a
-- binder in an operand keeps the act and frees that place. The @PROVIDED@
-- guard is the set's only narrowing, and it is printed as the rule wrote it
-- with whatever the residual has already computed read back into it
-- ('L4.Lts.WhatIf.BoundAct').
boundSetText :: BoundAct -> Text -> Text
boundSetText b shape = case b.baScope of
  BoundWholeAction -> "anything" <> constraint
  BoundArgument    -> shape <> ", with any " <> binderNames b <> constraint
  where
    constraint = maybe "" (\ g -> " for which " <> g <> " holds") b.baGuard

-- | What the reader is owed beside a bound act's verdict: how far the set
-- reaches, and that the verdict above came from replaying ONE act drawn from
-- it. The two are different kinds of claim — the reach is the rule's own text,
-- the verdict is the machine's — and keeping them apart is the whole job of
-- these two lines.
--
-- Neither line may let the verdict be read as the SET's:
--
--   * the reach is about MATCHING, and about THIS obligation's pattern — it
--     says what the rule lets in, never where a member ends, and never
--     anything about the other norms in force at the position;
--   * the second line carries the verdict's scope explicitly: it is one act's,
--     and another member may end elsewhere. A rule whose @HENCE@ reads the
--     binder is discharged only by some values of it.
boundLines :: Outcome -> [Text]
boundLines o = case (o.ocCandidate.cdKind, o.ocCandidate.cdBound) of
  (ActBy n, Just b) | Right vs <- b.baWitness ->
    [ reach n b
    , "the verdict above is one act's, not the set's: " <> valuesText vs
      <> " was replayed, and another member may end elsewhere"
    ]
  -- no witness: the set is named under "could not be tried", with the
  -- what-if's own reason, and nothing was replayed to add to it
  _ -> []
  where
    reach n b = case (b.baScope, b.baGuard) of
      (BoundWholeAction, Nothing) ->
        "this obligation's pattern matches any act by " <> actorText o n
        <> ": the rule binds " <> binderNames b <> " rather than naming an act"
      (BoundArgument, Nothing) ->
        "this obligation's pattern matches any " <> binderNames b
        <> ": the rule binds it and does not test it"
      (_, Just _) ->
        "this obligation's pattern matches any " <> binderNames b
        <> " the condition accepts: the rule binds it and tests it only through that condition"

binderNames :: BoundAct -> Text
binderNames b = Text.intercalate " and " (map binderName b.baBinders)

-- | A binder, spelled as the rule wrote it and without its section — the
-- spelling the action printed beside it uses.
binderName :: Resolved -> Text
binderName r = "`" <> unqualifiedName (getOriginal r) <> "`"

-- | @`amount` = 0@, for as many binders as the pattern has.
valuesText :: [(Resolved, Expr Resolved)] -> Text
valuesText vs = Text.intercalate ", " [ binderName r <> " = " <> prettyLayout e | (r, e) <- vs ]

-- | A breach, in words. The machine's own no-party clock event is the
-- "revealing" act when a deadline is missed on a tick; it has no name a reader
-- should see, so it is rendered as the clock.
blameLine :: Blame -> Text
blameLine b
  -- the machine records a violated prohibition as a missed deadline whose
  -- deadline is the stamp of the act; nothing was missed, something was done
  | b.blModal == Just DMustNot = Text.concat $ catMaybes
      [ Just (maybe "the contract is in breach (no party is named)" (<> " is in breach") b.blParty)
      , Just ": did what MUST NOT be done"
      , (" — " <>) <$> b.blAction
      , (\ t -> ", at " <> prettyRatio t) <$> b.blStamp
      ]
  | otherwise = Text.concat $ catMaybes
  [ Just (maybe "the contract is in breach (no party is named)" (<> " is in breach") b.blParty)
  , (\ o -> ": " <> o <> maybe "" (\ d -> " was due by " <> prettyRatio d) b.blDeadline) <$> b.blObliged
  , revealed
  , case (b.blObliged, b.blReason) of
      (Nothing, Just r) -> Just (" — " <> reasonText r)
      _ -> Nothing
  ]
  where
    revealed = case (b.blAction, b.blStamp) of
      (Just a, Just t)
        | isClockSentinel a -> Just ("; the clock reached " <> prettyRatio t <> " without it")
        | otherwise -> Just ("; seen at " <> prettyRatio t <> ", when " <> a <> " happened instead")
      (Nothing, Just t) -> Just ("; at " <> prettyRatio t)
      _ -> Nothing

-- | Is this the machine's own no-party clock event (a @WAITUNTIL@)? Its party
-- and action are the builtins @neverMatchesParty@ \/ @neverMatchesAct@, whose
-- surface names are @NEVERMATCHESPARTY@ \/ @NEVERMATCHESACT@ because the
-- builtin environment upper-cases every builtin that is not given a @rename@.
isClockSentinel :: Text -> Bool
isClockSentinel a = "nevermatches" `Text.isPrefixOf` Text.toLower a

-- | A breach reason with the clock sentinels put into words.
reasonText :: Text -> Text
reasonText r
  | any isClockSentinel (Text.words r) = "revealed when the clock ran on with nothing happening"
  | otherwise = r

-- | One step of the log, clock first, in words. The step's own vocabulary
-- ('StepOutcome') names machine frames; this names what happened.
--
-- A party is written as the rest of the list writes it — @Tenant OF "Alice"@
-- — when the log had its name ('NormKey.nkBearerName', 'EventKey.ekPartyName':
-- recorded once the machine had forced the party's fields, which the party
-- comparison does). A party or an action the machine had not fully looked at
-- when the step was logged is keyed by its partly-evaluated layout
-- ('NormKey.nkBearer': "unforced fields and all"), which prints a heap
-- reference such as @Tenant OF &229\@file.l4@. That is the log's limit, not the
-- reader's business: the reference is elided to @…@ here.
--
-- A party the machine has not looked at AT ALL — no key, no name — is written
-- as the rule wrote it, marked so ('NormKey.nkBearerSource': @theLandlord (as
-- written; not yet resolved) MUST@). That is the case of the no-@LEST@ breach
-- of a computed party: the machine allocates the party as a thunk it never has
-- to force, and the log peeks and never forces, so the written form is all it
-- has. It is source, not a resolved party: @theLandlord@ here and @Landlord OF
-- "Ms Ng"@ on the Standing line beside it are the same party under two
-- spellings, and the marker is what stops a reader from reading the name as a
-- third person.
renderStep :: DeonticStep -> Text
renderStep s = Text.unwords $ catMaybes
  [ Just (maybe "at —:" (\ c -> "at " <> prettyRatio c <> ":") s.dsClock)
  , eventWords <$> s.dsEvent
  , normWords <$> s.dsNorm
  , Just (outcomeWords s.dsOutcome)
  ]
  where
    eventWords e = (<> ";") case (e.ekParty, e.ekAction) of
      (Nothing, Nothing) -> "the event at " <> prettyRatio e.ekStamp
      (_, Just a) | isClockSentinel a -> "the clock runs to " <> prettyRatio e.ekStamp <> " with nothing happening"
      (p, a) -> fromMaybe "someone" (partyText e.ekPartyName p) <> " does " <> maybe "something" elide a <> " at " <> prettyRatio e.ekStamp
    normWords k = Text.unwords
      [ fromMaybe "(party not yet known)" (stepBearerText k)
      , modalWord k.nkModal
      , "—" ]
    outcomeWords = \ case
      Waiting          -> "no more events; still waiting"
      PartyMismatch    -> "not this party's event; passed over"
      ActionMismatch   -> "not the act awaited; passed over"
      GuardFailed      -> "the act matched but its condition did not hold; passed over"
      Matched br       -> "done; " <> branchWords br
      Expired br d     -> "deadline " <> prettyRatio d <> " passed without the act; " <> branchWords br
      Breached b       -> "BREACH declared" <> maybe "" (" by " <>) (partyText b.bsBlameName b.bsBlame)
      Joined op note   -> opWords op <> ": " <> joinResultWords note
    branchWords = \ case
      ToHence  -> "on to what follows"
      ToLest   -> "on to the fallback"
      ToBreach -> "that is a breach"
    opWords = \ case
      ConnAnd -> "both parts together"
      ConnOr  -> "either part"
    joinResultWords note = case note.jnResult of
      JoinFulfilled  -> "fulfilled" <> sideWords note
      JoinBreached b -> "breached" <> maybe "" (" by " <>) (partyText b.bsBlameName b.bsBlame) <> sideWords note
      JoinPending    -> "kept as two parts, not combined into one"
    sideWords note = case note.jnWinner of
      Nothing -> ""
      Just LeftSide  -> " (decided by the first part" <> tie note <> ")"
      Just RightSide -> " (decided by the second part" <> tie note <> ")"
      Just BothSides -> ""
    tie note = if note.jnTieBreak then ", by the tie-break rule" else ""

-- | A party as a step names it: its rendered name when the log had it, else
-- its key with the heap references elided, else nothing.
partyText :: Maybe Text -> Maybe Text -> Maybe Text
partyText name key = name `mplus` fmap elide key

-- | A norm's bearer as a step names it: 'partyText' over the key's two
-- renderings of the value, else the party as written, marked as such so it
-- cannot be mistaken for a resolved party. 'Nothing' only for a key with no
-- written form either.
stepBearerText :: NormKey -> Maybe Text
stepBearerText k =
  partyText k.nkBearerName k.nkBearer `mplus` fmap (<> " (as written; not yet resolved)") k.nkBearerSource

-- | The bearer as the JSON writes it: the resolved party under @party@ (null
-- when the machine had not looked at it), and, only then, the party as written
-- under @partyAsWritten@ when the key has it.
bearerJson :: NormKey -> [Pair]
bearerJson k = case partyText k.nkBearerName k.nkBearer of
  Just p  -> ["party" .= p]
  Nothing -> ["party" .= Aeson.Null] <> maybe [] (\ w -> ["partyAsWritten" .= w]) k.nkBearerSource

-- | Elide heap references (@&229\@file.l4@) in a machine-keyed text, keeping
-- the punctuation around them.
elide :: Text -> Text
elide = Text.unwords . map ref . Text.words
  where
    ref w =
      let (open, rest) = Text.span (== '(') w
          (body, close) = (Text.dropWhileEnd isClose rest, Text.takeWhileEnd isClose rest)
          isClose = (`elem` (",)" :: String))
      in if "&" `Text.isPrefixOf` body && "@" `Text.isInfixOf` body
           then open <> "…" <> close
           else w

count :: Int -> Text -> Text
count 1 noun = "1 " <> noun
count n noun = textShow n <> " " <> noun <> "s"

----------------------------------------------------------------------------
-- JSON
----------------------------------------------------------------------------

-- | The same list, as JSON, for a program to read. Every discriminator is a
-- stable camelCase token, never prose: prose is for 'renderReport', and a
-- consumer that switches on @"kind"@ must not break when the wording does.
-- Numbers on the contract clock are rendered as JSON numbers (a 'Rational'
-- that is not a terminating decimal, such as @1/3@, is rounded to a
-- 'Double'); source ranges are dropped. @format@ is the shape's version,
-- bumped whenever a key or token changes meaning.
jsonFormat :: Int
jsonFormat = 1

reportJson :: Bool -> TraceReport -> Aeson.Value
reportJson withSteps rp = Aeson.object $
  [ "format"     .= jsonFormat
  , "contract"   .= rp.rpContract
  , "line"       .= rp.rpLine
  , "events"     .= rp.rpEvents
  , "clock"      .= fmap ratio rp.rpClock
  , "standing"   .= standingJson rp.rpStanding
  , "owed"       .= map (placementJson rp.rpDeadlines rp.rpActions rp.rpClock) rp.rpOwed
  , "discharging" .= [ candidateJson o | o <- rp.rpEnabled, Discharging <- [o.ocVerdict] ]
  , "breaching"  .= [ Aeson.object ["event" .= candidateJson o, "breach" .= blameJson b] | o <- rp.rpEnabled, Breaching b <- [o.ocVerdict] ]
  , "advancing"  .= [ Aeson.object ["event" .= candidateJson o, "then" .= map (placementJson [] [] (stampOf o)) m] | o <- rp.rpEnabled, Advancing m <- [o.ocVerdict] ]
  , "passedOver" .= [ Aeson.object ["event" .= candidateJson o, "reason" .= passOverToken why, "why" .= passOverWords why] | o <- rp.rpEnabled, PassedOver why <- [o.ocVerdict] ]
  , "untried"    .= [ Aeson.object ["event" .= candidateJson o, "why" .= Text.strip why] | o <- rp.rpEnabled, Untried why <- [o.ocVerdict] ]
  , "nextDeadline" .= fmap (\ (d, ns) -> Aeson.object ["at" .= ratio d, "whose" .= map (normJson rp.rpActions) ns]) rp.rpNext
  , "deadlineNotKnown" .= map (normJson rp.rpActions) rp.rpUnknown
  ]
  <> [ "ahead" .= aheadJson a | Just a <- [rp.rpAhead] ]
  <> [ "steps" .= map stepJson rp.rpSteps | withSteps ]
  where
    stampOf o = either (const rp.rpClock) (Just . (.hyAt)) o.ocCandidate.cdHypothetical

aheadJson :: Ahead -> Aeson.Value
aheadJson a = Aeson.object
  [ "situations"      .= a.ahLooked
  , "allSituations"   .= a.ahFinished
  , "fulfilledBy"     .= fmap (map candidateJson) a.ahFulfilled
  , "alwaysBreached"  .= isJust a.ahDoomed
  , "breachedBy"      .= maybe [] toList a.ahDoomed
  , "breachedOnce"    .= map (map candidateJson) a.ahDeadEnds
  ]

ratio :: Rational -> Aeson.Value
ratio r = Aeson.toJSON (fromRational r :: Double)

-- | The token a pass-over is filed under; 'passOverWords' is the sentence.
passOverToken :: PassOver -> Text
passOverToken = \ case
  GuardFalse -> "guardFalse"
  WrongAct   -> "wrongAct"
  WrongParty -> "wrongParty"
  NoTaker    -> "noTaker"

standingJson :: Standing -> Aeson.Value
standingJson = \ case
  InProgress     -> Aeson.object ["status" .= ("inProgress" :: Text)]
  Fulfilled      -> Aeson.object ["status" .= ("fulfilled" :: Text)]
  InBreach b     -> Aeson.object ["status" .= ("breached" :: Text), "breach" .= blameJson b]
  NotEvaluated t -> Aeson.object ["status" .= ("notEvaluated" :: Text), "why" .= Text.strip t]

placementJson :: [(LiveNorm, Rational)] -> [(LiveNorm, Text)] -> Maybe Rational -> NormPlacement -> Aeson.Value
placementJson confirmed actions clock = \ case
  InEffect n -> Aeson.object $ ["kind" .= ("owed" :: Text)] <> normFields n
  Created {crSource} -> Aeson.object ["kind" .= ("notStarted" :: Text), "source" .= crSource]
  Violated b -> Aeson.object ["kind" .= ("inBreach" :: Text), "breach" .= blameJson b]
  Lapsed b -> Aeson.object ["kind" .= ("lapsed" :: Text), "breach" .= blameJson b]
  where
    normFields n =
      [ "party"  .= bearerText n.lnBearer
      , "modal"  .= modalWord n.lnModal
      , "action" .= actionText actions n
      ] <> dueFields n
    dueFields n = case (n.lnDue, lookup n confirmed) of
      (NoDeadline, _)               -> []
      (UnforcedDeadline t, Just d)  -> ["dueBy" .= ratio d, "dueWithin" .= t]
      (UnforcedDeadline t, Nothing) -> ["dueWithin" .= t]
      (Remaining r, _)
        | Just c <- clock           -> ["dueBy" .= ratio (c + r), "remaining" .= ratio r]
        | otherwise                 -> ["remaining" .= ratio r]

normJson :: [(LiveNorm, Text)] -> LiveNorm -> Aeson.Value
normJson actions n = Aeson.object ["party" .= bearerText n.lnBearer, "modal" .= modalWord n.lnModal, "action" .= actionText actions n]

blameJson :: Blame -> Aeson.Value
blameJson b = Aeson.object $ catMaybes
  [ ("party" .=) <$> b.blParty
  , ("missed" .=) <$> b.blObliged
  , ("due" .=) . ratio <$> b.blDeadline
  , ("seenAt" .=) . ratio <$> b.blStamp
  , ("reason" .=) . reasonText <$> b.blReason
  -- every failure the breach names, and which is the anchor: on this
  -- evaluator exactly one, so the first, which the scalars above describe
  , Just ("names" .= map entryJson b.blNamed)
  , Just ("anchor" .= b.blAnchor)
  ]
  where
    entryJson e = Aeson.object $ catMaybes
      [ ("party" .=) <$> e.beParty
      , ("missed" .=) <$> e.beObliged
      , ("due" .=) . ratio <$> e.beDeadline
      , ("reason" .=) . reasonText <$> e.beReason
      ]

-- | An act whose pattern binds keeps @action@ meaning what it has always
-- meant — the shape, with the binder standing by its own name — and says what
-- was actually replayed under the @bound@ key.
candidateJson :: Outcome -> Aeson.Value
candidateJson o = case (o.ocCandidate.cdKind, o.ocCandidate.cdHypothetical) of
  (ActBy n, hyp) | Just b <- o.ocCandidate.cdBound -> Aeson.object $
    [ "kind" .= ("act" :: Text), "party" .= actorText o n
    , "action" .= maybe n.lnAction prettyLayout o.ocCandidate.cdShape
    , "bound" .= boundJson b ]
    <> either (const []) (\ h -> ["at" .= ratio h.hyAt]) hyp
  (ActBy n, Right h) -> Aeson.object ["kind" .= ("act" :: Text), "party" .= actorText o n, "action" .= prettyLayout h.hyAction, "at" .= ratio h.hyAt]
  (ActBy n, Left _) -> Aeson.object ["kind" .= ("act" :: Text), "party" .= actorText o n, "action" .= maybe n.lnAction prettyLayout o.ocCandidate.cdShape]
  (TickPast d ns, Right h) -> Aeson.object ["kind" .= ("tick" :: Text), "deadline" .= ratio d, "at" .= ratio h.hyAt, "whose" .= map (normJson []) ns]
  (TickPast d ns, Left _) -> Aeson.object ["kind" .= ("tick" :: Text), "deadline" .= ratio d, "whose" .= map (normJson []) ns]
  (NoTick n, _) -> Aeson.object ["kind" .= ("noTick" :: Text), "whose" .= [normJson [] n]]

-- | The set a binding pattern describes, and the one act drawn from it.
-- @binds@ and @scope@ are the rule's own text; @witness@ is what the replay
-- carried, and is null when none could be built (the reason is then on the
-- @untried@ entry's @why@).
boundJson :: BoundAct -> Aeson.Value
boundJson b = Aeson.object $
  [ "binds" .= map (unqualifiedName . getOriginal) b.baBinders
  , "scope" .= (case b.baScope of
                  BoundWholeAction -> "wholeAction" :: Text
                  BoundArgument    -> "argument")
  , "witness" .= case b.baWitness of
      Left _   -> Aeson.Null
      Right vs -> Aeson.toJSON
        [ Aeson.object ["name" .= unqualifiedName (getOriginal r), "value" .= prettyLayout e] | (r, e) <- vs ]
  ]
  <> maybe [] (\ g -> ["constraint" .= g]) b.baGuard

stepJson :: DeonticStep -> Aeson.Value
stepJson s = Aeson.object $ catMaybes
  [ Just ("clock" .= fmap ratio s.dsClock)
  , ("event" .=) . eventJson <$> s.dsEvent
  , ("norm" .=) . normKeyJson <$> s.dsNorm
  , Just ("outcome" .= outcomeJson s.dsOutcome)
  , Just ("scrutiny" .= scrutinyText s.dsScrutiny)
  ]
  where
    eventJson e
      | Just a <- e.ekAction, isClockSentinel a = Aeson.object ["at" .= ratio e.ekStamp, "kind" .= ("clock" :: Text)]
      | otherwise = Aeson.object ["at" .= ratio e.ekStamp, "kind" .= ("act" :: Text), "party" .= partyText e.ekPartyName e.ekParty, "action" .= fmap elide e.ekAction]
    normKeyJson k = Aeson.object $
      bearerJson k <> [ "modal" .= modalWord k.nkModal, "activation" .= k.nkActivation ]
    -- one token per 'StepOutcome' constructor; the sentence is 'renderStep'
    outcomeJson = \ case
      Waiting          -> Aeson.object ["what" .= ("waiting" :: Text)]
      PartyMismatch    -> Aeson.object ["what" .= ("partyMismatch" :: Text)]
      ActionMismatch   -> Aeson.object ["what" .= ("actionMismatch" :: Text)]
      GuardFailed      -> Aeson.object ["what" .= ("guardFailed" :: Text)]
      Matched br       -> Aeson.object ["what" .= ("matched" :: Text), "then" .= branchToken br]
      Expired br d     -> Aeson.object ["what" .= ("expired" :: Text), "deadline" .= ratio d, "then" .= branchToken br]
      Breached b       -> Aeson.object ["what" .= ("breached" :: Text), "by" .= partyText b.bsBlameName b.bsBlame, "names" .= map failureJson b.bsFailures, "anchor" .= b.bsAnchor]
      Joined op note   -> Aeson.object $
        [ "what" .= ("joined" :: Text), "operator" .= (case op of ConnAnd -> "and"; ConnOr -> "or" :: Text), "result" .= joinResultToken note
        , "winner" .= fmap sideToken note.jnWinner, "tieBreak" .= note.jnTieBreak ]
        <> case note.jnResult of
             JoinBreached b -> ["by" .= partyText b.bsBlameName b.bsBlame, "names" .= map failureJson b.bsFailures, "anchor" .= b.bsAnchor]
             _              -> []
    -- one object per failure a breach names
    failureJson = \ case
      MissedSummary p a d -> Aeson.object ["party" .= fmap elide p, "missed" .= elide a, "due" .= ratio d]
      DeclaredSummary p r -> Aeson.object ["named" .= namedAnyone p, "party" .= namedPartyJson p, "reason" .= fmap reasonText r]
    -- @named@ is whether BY named anyone (a fact of the source); @party@ is
    -- who, if forced (a fact of the run): null with @named: true@ means named
    -- but not yet known, as it does for a missed deadline's @party@
    namedAnyone = \ case
      NobodyNamed  -> False
      PartyNamed _ -> True
    namedPartyJson = \ case
      NobodyNamed  -> Nothing
      PartyNamed p -> fmap elide p
    branchToken = \ case
      ToHence  -> "hence" :: Text
      ToLest   -> "lest"
      ToBreach -> "breach"
    sideToken = \ case
      LeftSide  -> "left" :: Text
      RightSide -> "right"
      BothSides -> "both"
    joinResultToken note = case note.jnResult of
      JoinFulfilled  -> "fulfilled" :: Text
      JoinBreached _ -> "breached"
      JoinPending    -> "pending"
    scrutinyText = \ case
      Consumed      -> "consumed" :: Text
      WitnessedOnly -> "witnessedOnly"
      NoEvent       -> "noEvent"
