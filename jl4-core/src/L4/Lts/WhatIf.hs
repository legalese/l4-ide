{-# LANGUAGE PatternSynonyms #-}
-- | The enabled set and its discharging \/ breaching partition, in the
-- REPLAY form.
--
-- Anything counterfactual — what an event WOULD do — is obtained by running
-- the evaluator on the hypothetical, never by walking the residual and
-- re-deriving the machine's modal routing. So this module contains no rule of
-- the form "a @SHANT@ inverts polarity" or "a @MAY@ expiry routes to
-- @LEST@"; it contains a way to append an event to a @#TRACE@ and read what
-- came back.
--
-- == What a candidate is
--
-- A candidate is read from the position's residual, which is data the
-- evaluator already computed:
--
-- * for every obligation in force, the act that is its own @(party, action)@
--   shape, stamped at the position's clock — the party as the machine forced
--   it, or else evaluated in the obligation's own environment ('partyOf'),
--   and the action pattern instantiated ('patternExpr'); and
-- * for every distinct live deadline, a clock tick to just past it — a
--   @WAITUNTIL@, the machine's own no-party event, stamped by 'tickPast' so
--   that no other live deadline lies between.
--
-- An action pattern that BINDS a variable (@pay amount@) names a SET of acts
-- rather than one act, and the what-if answers for the set by replaying one
-- act drawn from it ('BoundAct'). What the replay establishes and what the
-- rule's own text establishes are kept apart there; nothing about the
-- machine's routing is re-derived.
--
-- A shape the what-if cannot instantiate — one that NAMES a local the residual
-- holds unforced and the replay cannot resolve (a @GIVEN@ nothing has read
-- yet), a party that cannot be worked out or has no written form ('partyOf'),
-- a binder of a type this module can build no value of — is
-- still listed, as 'Left' with the reason. It is not silently dropped: an
-- enabled set that omitted it would say "nothing else can happen". The
-- unforced-local one is told from a module-level name STATICALLY
-- ('openLocals'), before any replay: the replay evaluates the hypothetical in
-- the module's top-level environment, whose keys 'position' records
-- ('posReplayScope'), so a name the obligation closed over that is not among
-- them can only fail there.
--
-- == Deadlines
--
-- A deadline is known when the residual holds it as a number (the machine
-- works a @WITHIN@ out at the first event an obligation looks at) or as a
-- literal. A @WITHIN@ written as a name or an expression that no event has
-- yet made the machine work out is not known here: its obligation gets a
-- 'NoTick' candidate, listed with the reason, and no tick is offered for it.
-- An obligation with no @WITHIN@ at all has no deadline to tick past, and time
-- alone never moves it, so it gets no tick candidate and is not listed as
-- untried.
--
-- == Cost
--
-- One full replay per candidate: the module's top-level heap is rebuilt and
-- every prior event re-scrutinised before the hypothetical is. For a trace of
-- /n/ events and /k/ live obligations with /d/ distinct deadlines that is
-- /k + d/ evaluations of /n + 1/ events each. Nothing is cached across
-- candidates. This is what having no second semantics costs.
module L4.Lts.WhatIf
  ( -- * The rig: a checked module and a @#TRACE@ in it
    Rig (..)
  , Trace (..)
  , tracesOf
  , decidesOf
  , ruleNamed
    -- * The position: the trace as written, replayed
  , Position (..)
  , position
    -- * Hypotheticals
  , Hypothetical (..)
  , hypotheticalExpr
  , Candidate (..)
  , CandidateKind (..)
  , NormRef (..)
  , liveRefs
  , BoundAct (..)
  , BoundScope (..)
  , candidatesOf
  , tickPast
  , deadlineOf
    -- * The replay
  , whatIf
  , tryCandidate
  , confirmTick
  , confirmAct
  , confirmBound
  , eventTaken
  , classify
  , newSteps
  , Verdict (..)
  , PassOver (..)
  , Outcome (..)
  , EnabledSet (..)
  , enabledSet
  , discharging
  , breaching
  , advancing
  , passedOver
  , untried
    -- * Instantiating a shape
  , patternExpr
  , patternBinders
  , binderTypes
  , fillBinders
  , closedAction
  , openLocals
  , unqualifiedName
  , reifyExpr
  , reifyNF
  , reifyRef
  , reifyValue
  ) where

import Base
import qualified Base.Map as Map
import qualified Base.Set as Set
import qualified Base.Text as Text
import qualified Optics

import Data.Time.Calendar (toGregorian)
import Data.Time.LocalTime (TimeOfDay (..), timeOfDayToTime)

import L4.Annotation (emptyAnno, rangeOf)
import L4.Evaluate.ValueLazy
import L4.EvaluateLazy
  ( EvalConfig
  , EvalDirectiveResult (..)
  , EvalDirectiveValue (..)
  , EntityInfo
  , ReductionOutcome (..)
  , execEvalModuleWithDeonticLog
  , evalExprInEnvironment
  , execEvalModuleWithEnv
  , prettyEvalException
  , prettyRefusal
  )
import L4.EvaluateLazy.DeonticStep
  ( BreachSummary (..), DeonticStep (..), EventKey (..), FailureSummary (..), JoinNote (..), JoinResult (..)
  , NamedParty (..), NormKey (..), StepOutcome (..) )
import L4.EvaluateLazy.Exceptions (maximumStackSize)
import L4.EvaluateLazy.Machine (pattern ValFulfilled)
import L4.Lts.Marking
import L4.Parser.SrcSpan (SrcPos (..), SrcRange (..))
import L4.Print (prettyLayout)
import L4.Syntax
import qualified L4.TypeCheck as TypeCheck
import L4.Utils.Ratio (prettyRatio)

-- | Everything one replay needs.
data Rig = MkRig
  { rigConfig     :: !EvalConfig
  , rigEntityInfo :: !EntityInfo
  , rigEnv        :: !Environment
    -- ^ the base environment, as 'execEvalModuleWithDeonticLog' takes it
  , rigModule     :: !(Module Resolved)
  }

-- | A @#TRACE c AT t WITH evs@ directive, as the module carries it.
data Trace = MkTrace
  { trDirective :: !(Directive Resolved)
    -- ^ the directive itself, which is how the replay finds it again
  , trContract  :: !(Expr Resolved)
  , trStart     :: !(Expr Resolved)
  , trEvents    :: ![Expr Resolved]
  }
  deriving stock (Eq, Show)

-- | Every @#TRACE@ in the module, in source order.
tracesOf :: Module Resolved -> [Trace]
tracesOf (MkModule _ _ section) = sectionTraces section
  where
    sectionTraces (MkSection _ _ _ decls) = concatMap declTraces decls
    declTraces = \ case
      Directive _ d@(Contract _ c t evs) ->
        [MkTrace {trDirective = d, trContract = c, trStart = t, trEvents = evs}]
      Section _ s -> sectionTraces s
      _ -> []

-- | Every @DECIDE@ in a section and the sections under it, in source order.
decidesOf :: Section Resolved -> [Decide Resolved]
decidesOf (MkSection _ _ _ decls) = concatMap go decls
  where
    go = \ case
      Decide _ d  -> [d]
      Section _ s -> decidesOf s
      _           -> []

-- | The rule a @--contract NAME@ names, as a reference to it: a rule that takes
-- no inputs, at the top level or under a @§@ heading at any depth. The name is
-- matched as written, without backticks: @the tenancy@ finds @`the tenancy`
-- MEANS …@.
--
-- A name that no such rule has is refused, and so is a name that more than
-- one such rule has, each listed with the line it is defined on: two sections
-- may each define a rule of the name, and the lookup does not guess which is
-- meant. A rule whose type is positively not a contract (a number, a text, a
-- record, a function) is refused with its type and line. A type the checker
-- left open is not evidence, and the rule is taken.
ruleNamed :: EntityInfo -> Module Resolved -> Text -> Either Text (Expr Resolved)
ruleNamed info (MkModule _ _ section) wanted =
  case candidates of
    [] -> Left ("no rule named `" <> wanted <> "` that takes no inputs")
    [c] | kindOf c == NotContract -> Left (notAContract [c])
        | otherwise -> Right (reference c)
    cs | all ((== NotContract) . kindOf) cs -> Left (notAContract cs)
       | otherwise -> Left (ambiguousRules wanted cs)
  where
    reference c = Var emptyAnno (Ref c.name c.unique c.name)
    candidates =
      [ MkNamedRule {unique = u, name = n, ty = resultTypeOf info u}
      | MkDecide _ _ (MkAppForm _ (Def u n) [] _) _ <- decidesOf section
      , nameToText n == wanted ]
    kindOf c = maybe Unclear (kindOfType info) c.ty
    notAContract cs = case cs of
      [c] -> "`" <> wanted <> "` is not a contract: its type is " <> typeAt c <> "."
      _   -> "`" <> wanted <> "` is not a contract: its rules have the types " <> Text.intercalate ", " (map typeAt cs) <> "."
    typeAt c = maybe "unknown" prettyLayout c.ty <> " (line " <> lineOfRule c <> ")"

-- | A rule that a @--contract@ name may mean.
data NamedRule = MkNamedRule
  { unique :: Unique
  , name   :: Name
  , ty     :: Maybe (Type' Resolved)
    -- ^ its type as the checker settled it
  }

-- | The type of a rule that takes no inputs, as the checker recorded it.
resultTypeOf :: EntityInfo -> Unique -> Maybe (Type' Resolved)
resultTypeOf info u = case Map.lookup u info of
  Just (_, TypeCheck.KnownTerm t _) -> Just (strip t)
  _ -> Nothing
  where
    strip = \ case
      Forall _ _ t -> strip t
      Fun _ [] t   -> strip t
      t            -> t

-- | What a rule's type says about whether the rule is a contract.
data Kindness
  = IsContract
  | NotContract
    -- ^ positive evidence: a type constructor the checker knows, other than
    -- @DEONTIC@, or a function
  | Unclear
    -- ^ an inference variable, a type variable, anything else
  deriving stock (Eq)

-- | The type with the checker's own expansion of a type synonym (the
-- synonym's body, its parameters replaced by the arguments), a bounded number
-- of times.
expandSynonyms :: EntityInfo -> Type' Resolved -> Type' Resolved
expandSynonyms info = go (16 :: Int)
  where
    go 0 t = t
    go k t = case t of
      TyApp _ r ts
        | Just (_, TypeCheck.KnownType _ params (Just body)) <- Map.lookup (getUnique r) info
        -> go (k - 1) (TypeCheck.substituteType (Map.fromList (zipWith (\ p x -> (getUnique p, x)) params ts)) body)
      _ -> t

-- | Whether a type is a contract type, @DEONTIC party action@ however spelt
-- (@PROVISION@ is the same constructor, and a synonym is looked through), a
-- type that is none, or neither known.
kindOfType :: EntityInfo -> Type' Resolved -> Kindness
kindOfType info t = case expandSynonyms info t of
  TyApp _ r _
    | getUnique r == TypeCheck.contractUnique -> IsContract
    | Just (_, TypeCheck.KnownType {}) <- Map.lookup (getUnique r) info -> NotContract
  Fun {} -> NotContract
  _ -> Unclear

-- | The line a rule is defined on.
lineOfRule :: NamedRule -> Text
lineOfRule c = maybe "?" (\ r -> Text.pack (show r.start.line)) (rangeOf c.name)

-- | The refusal of a bare name that more than one rule has: each candidate,
-- and the way to pick one.
ambiguousRules :: Text -> [NamedRule] -> Text
ambiguousRules wanted cs = Text.intercalate "\n"
  [ "`" <> wanted <> "` names more than one rule that takes no inputs, so I cannot tell which you mean:"
  , Text.intercalate "\n" [ "  line " <> lineOfRule c | c <- cs ]
  , "To be sure of picking one, give one of the rules another name."
  ]

-- | The trace as written, replayed: the residual and its marking, the steps
-- the run logged, and the contract clock the residual is relative to.
data Position = MkPosition
  { posResult   :: !EvalDirectiveResult
  , posSteps    :: ![DeonticStep]
  , posResidual :: !(Maybe (Value NF))
    -- ^ 'Nothing' when the directive errored or refused
  , posMarking  :: ![NormPlacement]
  , posClock    :: !(Maybe Rational)
    -- ^ where the machine's clock stands: the stamp of the last event AS
    -- WRITTEN (else the @AT@), which is what every 'Remaining' countdown in the
    -- marking counts from. The machine does not sort events, so this is not the
    -- largest stamp: after events at 5 and then 3 the clock is 3. 'Nothing'
    -- when no one can say: it is never guessed.
  , posReplayScope :: !(Set Unique)
    -- ^ the names the replay resolves when it evaluates a hypothetical: the
    -- module's own top-level bindings, as the replay's own pass built them
    -- ('replay' returns that heap; only its keys are kept here, and the heap
    -- itself is 'posDocEnv'), and the imports' ('rigEnv'). Builtins are known
    -- by their sort and are not listed. A local an obligation closed over — a
    -- pattern-bound or @GIVEN@-bound name — is not among them, which is how
    -- 'openLocals' tells the two apart without a second resolver.
  , posDocEnv :: !Environment
    -- ^ the environment the module's own declarations are evaluated in: its
    -- top-level bindings, as the replay's own pass built them, over the
    -- imports' ('rigEnv'), which is what the module run gives a declaration
    -- such as @TIMEZONE IS PST@ to look its name up in. It is not the
    -- environment of an obligation, which can come from an imported file and
    -- then holds neither the zone's name nor the main file's names.
  }

-- | Replay the trace as written.
position :: Rig -> Trace -> IO (Maybe Position)
position rig tr = replay rig tr [] >>= positionFrom rig tr []

-- | The position a replay of the trace, with these events appended, stands
-- at. 'position' is this with nothing appended.
positionFrom :: Rig -> Trace -> [Expr Resolved] -> (Environment, Maybe (EvalDirectiveResult, [DeonticStep])) -> IO (Maybe Position)
positionFrom rig tr extra (topLevel, mres) = for mres \ (res, steps) -> do
  let residual = case res.result of
        Reduction (Reduced (MkNF v)) -> Just v
        _                            -> Nothing
      -- the clock the machine ended at: where the last obligation to wait
      -- stood when its events ran out. Every obligation that scrutinised the
      -- stream counts from the same event, the last one written, so which
      -- 'Waiting' step is read makes no difference
      waitingClock = listToMaybe [ c | s <- reverse steps, Waiting <- [s.dsOutcome], Just c <- [s.dsClock] ]
      -- otherwise (a contract that is closed, or a clock no obligation had
      -- forced yet): the stamp of the last event as written, or the @AT@ when
      -- there is none. Read from the source when it is a literal, and else
      -- worked out by the evaluator: never taken from an earlier event, and
      -- never guessed
      lastStamp = case reverse (tr.trEvents <> extra) of
        (e : _) -> literalStamp e
        []      -> literalStamp tr.trStart
      lastStampExpr = case reverse (tr.trEvents <> extra) of
        (e : _) -> stampExpr e
        []      -> Just tr.trStart
  clock <- case waitingClock `mplus` lastStamp of
    Just c  -> pure (Just c)
    Nothing -> maybe (pure Nothing) (evalNumber rig) lastStampExpr
  pure MkPosition
    { posResult   = res
    , posSteps    = steps
    , posResidual = residual
    , posMarking  = maybe [] markingOf residual
    -- no floor: a trace that starts below 0 has its clock below 0
    , posClock    = clock
    , posReplayScope = Map.keysSet topLevel <> Map.keysSet rig.rigEnv
    , posDocEnv = topLevel <> rig.rigEnv
    }

-- | What the evaluator says a number is, for a stamp the source does not write
-- as a literal (an @AT@ or a @WAITUNTIL@ that names a value, or computes a
-- date): the expression run as an @#EVAL@ in the module, beside no other
-- directive. 'Nothing' when it does not come to a number.
evalNumber :: Rig -> Expr Resolved -> IO (Maybe Rational)
evalNumber rig e = do
  let MkModule a uri (MkSection sa sn saka decls) = rig.rigModule
      m' = MkModule a uri (MkSection sa sn saka (mapMaybe strip decls <> [Directive emptyAnno (LazyEval emptyAnno e)]))
  (_, results) <- execEvalModuleWithEnv rig.rigConfig rig.rigEntityInfo rig.rigEnv m'
  pure case results of
    [res] | Reduction (Reduced (MkNF (ValNumber r))) <- res.result -> Just r
    _ -> Nothing
  where
    strip = \ case
      Directive _ _ -> Nothing
      Section a (MkSection sa sn saka ds) -> Just (Section a (MkSection sa sn saka (mapMaybe strip ds)))
      other -> Just other

-- | The stamp an authored event carries, when it is a literal: the @AT@ of a
-- @PARTY … DOES … AT n@, the argument of a @WAITUNTIL n@, or a bare number
-- (the @AT@ itself).
literalStamp :: Expr Resolved -> Maybe Rational
literalStamp = \ case
  Lit _ (NumericLit _ r) -> Just r
  Event _ (MkEvent _ _ _ at _) -> literalStamp at
  App _ f [at] | getUnique f == TypeCheck.waitUntilUnique -> literalStamp at
  _ -> Nothing

-- | The expression that gives an authored event its stamp: the @AT@ of a
-- @PARTY … DOES … AT t@, the argument of a @WAITUNTIL t@, or a bare number.
stampExpr :: Expr Resolved -> Maybe (Expr Resolved)
stampExpr = \ case
  e@(Lit _ (NumericLit _ _)) -> Just e
  Event _ (MkEvent _ _ _ at _) -> Just at
  App _ f [at] | getUnique f == TypeCheck.waitUntilUnique -> Just at
  _ -> Nothing

-- | An event that has not happened.
data Hypothetical
  = Act
      { hyParty  :: !(Expr Resolved)
      , hyAction :: !(Expr Resolved)
      , hyAt     :: !Rational
      }
    -- ^ @PARTY p DOES a AT t@
  | Tick { hyAt :: !Rational }
    -- ^ nothing happens until @t@ — a @WAITUNTIL t@
  deriving stock (Eq, Show)

-- | The hypothetical as an authored event would be, ready to append.
hypotheticalExpr :: Hypothetical -> Expr Resolved
hypotheticalExpr = \ case
  Act p a t -> Event emptyAnno (MkEvent emptyAnno p a (stamp t) False)
  Tick t    -> App emptyAnno TypeCheck.waitUntilRef [stamp t]
  where
    stamp t = Lit emptyAnno (NumericLit emptyAnno t)

-- | Where a candidate came from.
data CandidateKind
  = ActBy !LiveNorm
    -- ^ the act that is this obligation's own @(party, action)@ shape
  | TickPast !Rational ![LiveNorm]
    -- ^ a tick past this deadline (absolute, on the contract clock), and the
    -- obligations whose countdown ends there
  | NoTick !LiveNorm
    -- ^ this obligation's deadline could not be read ('deadlineOf' says why:
    -- its @WITHIN@ is an expression no event has made the machine work out),
    -- so no tick is offered for it; listed rather than dropped
  deriving stock (Eq, Show)

data Candidate = MkCandidate
  { cdKind         :: !CandidateKind
  , cdHypothetical :: !(Either Text Hypothetical)
    -- ^ 'Left' names why the shape could not be instantiated
  , cdShape        :: !(Maybe (Expr Resolved))
    -- ^ for an act, the action as far as the residual could instantiate it
    -- ('patternExpr' then 'reifyExpr'), kept for NAMING the candidate even
    -- when 'cdHypothetical' is 'Left' because a local in it is still open
    -- ('closedAction'). A pattern that BINDS keeps its binder standing by its
    -- own name here, so the shape is the SET's: @Pay (Tenant OF "Alice")
    -- (Landlord OF "Ms Ng") amount@. 'Nothing' when the pattern has no
    -- expression form at all (a list pattern), and for a tick.
  , cdBound        :: !(Maybe BoundAct)
    -- ^ when the action pattern binds: what the set is, and the witness the
    -- hypothetical carries. 'Nothing' for every other candidate.
  , cdParty        :: !(Maybe Text)
    -- ^ for an act, the party of its obligation as 'partyOf' worked it out,
    -- printed as the machine prints a party (which is how a breach names it),
    -- kept apart from 'cdHypothetical' so that the act is named by it even
    -- when the act cannot be built for a reason in the action. 'Nothing' when
    -- the party could not be worked out, and for a tick.
  , cdNorm         :: !(Maybe NormRef)
    -- ^ for an act, which obligation of the position it was built for, as the
    -- position's own steps name it ('liveRefs'). 'Nothing' for a tick, and for
    -- an act whose obligation the steps do not single out.
  }
  deriving stock (Eq, Show)

-- | An obligation of the position, as the machine's steps name it: the place
-- its action is written, and which entry into that place it is
-- ('NormKey.nkSite', 'NormKey.nkActivation'). It is not its party's name:
-- one rule used for two obligations writes both at one place, and two parties
-- can print alike and differ.
data NormRef = MkNormRef
  { nrSite       :: !(Maybe SrcRange)
  , nrActivation :: !Int
  }
  deriving stock (Eq, Ord, Show)

-- | The 'NormRef' of each obligation in force, given in the order the residual
-- holds them, read off the position's steps.
--
-- Every obligation in force at the end of a trace logged one 'Waiting' step,
-- when the events ran out, and it carries the obligation's key. The step does
-- not say which obligation it belongs to beyond its place, so the pairing is
-- made by order: the machine runs the left operand of an @RAND@ or @ROR@
-- through every event before it starts the right one, so the 'Waiting' steps
-- of the obligations at one place come in the order the residual holds those
-- obligations in, and the /i/-th obligation at a place is paired with the
-- /i/-th 'Waiting' step there.
--
-- The pairing is made only when the two have the same length. An obligation can have
-- logged a 'Waiting' step and not be in force at the end: the alternative of
-- an @ROR@ whose other alternative was fulfilled, or the part of an @RAND@
-- whose other part was breached, goes with its compound. Then a place has more
-- 'Waiting' steps than obligations in force, which of them belongs to which
-- cannot be told from the steps, and none of the obligations at that place is
-- paired: they get 'Nothing'.
liveRefs :: [DeonticStep] -> [LiveNorm] -> [Maybe NormRef]
liveRefs steps lives = go Map.empty lives
  where
    waiting :: Map.Map (Maybe SrcRange) [Int]
    waiting = Map.fromListWith (flip (<>))
      [ (k.nkSite, [k.nkActivation]) | s <- steps, Waiting <- [s.dsOutcome], Just k <- [s.dsNorm] ]
    inForce :: Map.Map (Maybe SrcRange) Int
    inForce = Map.fromListWith (+) [ (n.lnSite, 1) | n <- lives ]
    go _ [] = []
    go seen (n : ns) =
      let rank = Map.findWithDefault 0 n.lnSite seen
          acts = Map.findWithDefault [] n.lnSite waiting
          ref
            | length acts == Map.findWithDefault 0 n.lnSite inForce
            , Just a <- listToMaybe (drop rank acts) = Just (MkNormRef n.lnSite a)
            | otherwise = Nothing
      in ref : go (Map.insertWith (+) n.lnSite (1 :: Int) seen) ns

-- | An action pattern that BINDS a variable describes a SET of acts rather
-- than one act. The what-if answers for the set by replaying ONE act drawn
-- from it, and this is what it knows about the set.
--
-- __What is checked and what is asserted are different things__, and that
-- split is the reason this is a type rather than a sentence in the renderer.
-- CHECKED, by the replay, exactly as any other candidate is: that the act
-- carrying 'baWitness' in the binder's place is TAKEN by an obligation in
-- force, and what the machine then does with the whole contract. ASSERTED,
-- from the rule's own text: that the binder matches whatever the event
-- carries. That second one is the language's pattern semantics — a 'PatVar'
-- binds, it does not test — and not a second reading of the deontic machine.
-- A @PROVIDED@ guard that NAMES the binder does test it; then 'baGuard'
-- carries the guard, as the rule wrote it with whatever the residual has
-- already computed read back into it, and the assertion narrows to "any value
-- for which this holds".
--
-- A witness the contract passes over confirms nothing about the set, and
-- 'confirmBound' turns that outcome into an 'Untried' rather than let it read
-- as the contract's answer for every value.
data BoundAct = MkBoundAct
  { baScope   :: !BoundScope
  , baBinders :: ![Resolved]
    -- ^ the variables the pattern binds, in source order
  , baGuard   :: !(Maybe Text)
    -- ^ the @PROVIDED@ guard, when it names a binder: read through the
    -- residual's heap ('reifyExpr') and printed, so a threshold arrives as the
    -- number the machine computed rather than as the name of the expression
    -- that computes it
  , baWitness :: !(Either Text [(Resolved, Expr Resolved)])
    -- ^ the value each binder takes in the act that was replayed, or why no
    -- act could be built
  }
  deriving stock (Eq, Show)

-- | Where in the action a binder sits, which is what the set is: the whole
-- act, or this act with one operand free.
data BoundScope
  = BoundWholeAction
    -- ^ the binder IS the action (@PARTY B MUST return@): any act by the
    -- bearer matches
  | BoundArgument
    -- ^ the binder is an operand (@Pay t theLandlord amount@): this act, with
    -- any value in that place
  deriving stock (Eq, Show)

-- | Read the candidates off the position. In 'IO' because instantiating an
-- act reads the residual's heap, through 'reifyExpr' for the action, and works
-- out the party, which is evaluated ('partyOf').
--
-- The action is checked before any replay for a name the replay cannot
-- resolve ('closedAction'), and the party is a value with no names in it but
-- constructors, so a candidate that cannot be built is listed with the list's
-- own sentence and never with the evaluator's internal error.
--
-- Each candidate's 'LiveNorm' is rendered ('renderLive') from the very
-- 'RawObligation' its act is built from, so the label and the act cannot come
-- apart; the position's 'posMarking' is not consulted here.
candidatesOf :: Rig -> Trace -> Position -> IO [Candidate]
candidatesOf rig tr pos = case (pos.posResidual, pos.posClock) of
  -- a compound that can no longer be met, which the evaluator left unreduced,
  -- has nothing that would change it: no act or tick is a candidate. With no
  -- clock there is no stamp to try anything at; a position has a clock
  -- whenever an obligation is live, so nothing is lost
  (Just residual, Just clock) | isNothing (unreducedBreaches residual) -> do
    let paired = [ (raw, renderLive raw) | raw <- liveObligations residual ]
        refs = liveRefs pos.posSteps (map snd paired)
    acts <- for (zip paired refs) \ ((raw, live), ref) -> do
      partyRead <- partyOf rig pos.posDocEnv raw
      let party = fst <$> partyRead
      shape <- patternExpr raw.roEnv raw.roAction.action
      bound <- boundActOf rig tr raw.roEnv raw.roAction
      let hyp = do
            p <- party
            s <- shape
            filled <- case bound of
              Nothing -> Right s
              Just b  -> case b.baWitness of
                Left why -> Left (noWitness b why)
                Right vs -> Right (fillBinders vs s)
            a <- closedAction pos.posReplayScope raw.roEnv filled
            pure Act {hyParty = p, hyAction = a, hyAt = clock}
      pure MkCandidate
        { cdKind = ActBy live
        , cdHypothetical = hyp
        , cdShape = either (const Nothing) Just shape
        , cdBound = bound
        , cdParty = either (const Nothing) (Just . snd) partyRead
        , cdNorm = ref }
    -- an obligation with no @WITHIN@ has no deadline to tick past: time alone
    -- never moves it, so it is not a candidate to try, and not one to list
    let hasWithin raw = case raw.roDue of
          Left Nothing -> False
          _            -> True
    dues <- for (filter (hasWithin . fst) paired) \ (raw, live) -> (\ d -> (live, d)) <$> deadlineOf pos raw
    let deadlines =
          Map.fromListWith (<>) [ (d, [live]) | (live, Right d) <- dues ]
        ticks =
          [ MkCandidate
              { cdKind = TickPast d (reverse ns)
              , cdHypothetical = Right (Tick (tickPast (Map.keys deadlines) d))
              , cdShape = Nothing
              , cdBound = Nothing
              , cdParty = Nothing
              , cdNorm = Nothing }
          | (d, ns) <- Map.toList deadlines ]
        noTicks =
          [ MkCandidate {cdKind = NoTick live, cdHypothetical = Left why, cdShape = Nothing, cdBound = Nothing, cdParty = Nothing, cdNorm = Nothing}
          | (live, Left why) <- dues ]
    pure (acts <> ticks <> noTicks)
  _ -> pure []

-- | The party of an obligation in force, as an expression the replay can
-- evaluate, or the reason it cannot be built.
--
-- A party the machine has forced is read from its normal form
-- ('reifyValue'). One it has not is still the expression the rule wrote
-- (@borrower@, or @`agent of` borrower@), and it is worked out the way the
-- machine works it out when an event arrives: evaluated to normal form in the
-- obligation's own environment ('evalExprInEnvironment'), whatever the
-- @#TRACE@ handed the rule and however the rule goes on to compute from it.
-- The document's @TIMEZONE IS@ is applied in the module's own environment
-- ('posDocEnv'), the one the module run applies it in, and not in the
-- obligation's, which can belong to an imported file.
-- The act is then built with that value, spelled by 'reifyNF', and listed
-- under it, printed as the machine prints it, which is how the breach beside
-- it names it (a date is @DATE OF 1, 1, 2000@ there, though the act is built
-- with @DATE_FROM_DMY@). The party is therefore never an
-- expression with a name of the rule in it, and nothing is read back from the
-- heap by shape.
--
-- Evaluating it forces thunks that the obligation shares with other lines
-- (a @WITHIN@ named by an input, say); that is what the machine does too, and
-- the lines that read such a thunk say what they read, whichever way it came
-- to be known.
--
-- Two things leave the act untried, each with a sentence that says which: the
-- evaluation failed, which is the evaluator's own message and is given as
-- such, or the value cannot be spelled ('unwritable' names the part that
-- cannot: a function, an assumed term, a date with a time and a zone, or a
-- value nested beyond the depth at which the evaluator reads one).
partyOf :: Rig -> Environment -> RawObligation NF -> IO (Either Text (Expr Resolved, Text))
partyOf rig docEnv raw = case raw.roParty of
  Right v -> spelled (MkNF v)
  Left e -> do
    r <- evalExprInEnvironment rig.rigConfig rig.rigEntityInfo rig.rigModule docEnv raw.roEnv e
    case r of
      Left msg -> pure (Left ("the party could not be worked out; the evaluator says: " <> msg))
      Right nf' -> spelled nf'
  where
    spelled nf' = maybe (Left (noWrittenForm nf')) (\ e -> Right (e, prettyLayout nf')) <$> reifyNF nf'

-- | The sentence for a party that has no written form, naming the part of it
-- that has none.
noWrittenForm :: NF -> Text
noWrittenForm nf' = "the party " <> fromMaybe "has no written form" (unwritable nf') <> ", so the list cannot build an act by it"

-- | The first part of a normal form that 'reifyValue' cannot spell and that
-- this names, said as a predicate of the party: that the party /is/ it, when
-- the party as a whole is, and that it /holds/ it when only a part of it is (a
-- record with a function in a field). 'Nothing' when every part can be
-- spelled, and when a part cannot be but is of a kind that this does not name
-- (a breach, say); 'noWrittenForm' then says no more than that the party has
-- no written form.
unwritable :: NF -> Maybe Text
unwritable = go True
  where
    go whole = \ case
      -- the value as a whole is cut off, wherever the cut falls
      Omitted -> Just ("is nested more than " <> Text.pack (show maximumStackSize) <> " levels deep, which the list does not write out")
      MkNF v -> case v of
        ValNumber _ -> Nothing
        ValString _ -> Nothing
        ValNil -> Nothing
        ValDate _ -> Nothing
        ValTime _ -> Nothing
        ValUnappliedConstructor _ -> Nothing
        ValCons x xs -> firstOf [x, xs]
        ValConstructor _ args -> firstOf args
        ValDateTime {} -> Just (be "a date with a time and a time zone, which the list does not write out")
        ValAssumed _ -> Just (be "an assumed term, which stands for no value")
        ValClosure {} -> Just (be "a function")
        ValNullaryBuiltinFun _ -> Just (be "a function")
        ValUnaryBuiltinFun _ -> Just (be "a function")
        ValBinaryBuiltinFun _ -> Just (be "a function")
        ValTernaryBuiltinFun _ -> Just (be "a function")
        ValPartialTernary {} -> Just (be "a function")
        ValPartialTernary2 {} -> Just (be "a function")
        _ -> Nothing
      where
        be what = (if whole then "is " else "holds ") <> what
    firstOf = listToMaybe . mapMaybe (go False)

-- | The absolute deadline of an obligation in force, on the contract clock.
--
-- A residual @WITHIN@ is a number once the obligation has scrutinised an event
-- (@Contract5@ rewrites it as @deadline - stamp@, relative to that event,
-- which is then the position's clock). One that has seen NO event still holds
-- its expression, counted from its arming time — which is the position's
-- clock too: an obligation is armed either at the trace's @AT@ (and then there
-- were no events, so the clock is the @AT@) or by the match of an event (and
-- an obligation armed by any event but the last would have scrutinised the
-- later ones). So both cases add to 'posClock'. That is reasoning from the
-- machine, checked on the fixtures (an unforced @WITHIN@ appears only in a
-- fresh position and in a continuation armed by the last event), not a proof.
-- If it is wrong the tick lands short of the real deadline by the gap and
-- reveals nothing — which 'confirmTick' turns into an 'Untried' naming this
-- function, so the failure is loud. The expression is read after
-- 'reifyExpr'; if it is still not a literal — a name (@WITHIN `ten days`@) or
-- arithmetic (@WITHIN 5 PLUS 5@) — it is not known here, and the reason says
-- so.
deadlineOf :: Position -> RawObligation NF -> IO (Either Text Rational)
deadlineOf pos raw = case pos.posClock of
  Nothing -> pure (Left "the clock is not known here, so a deadline cannot be dated")
  Just clock -> case raw.roDue of
    Right (ValNumber r) -> pure (Right (clock + r))
    Right other         -> pure (Left ("the residual deadline is not a number: " <> Text.pack (show other)))
    Left Nothing        -> pure (Left "no WITHIN: the obligation has no deadline to tick past")
    Left (Just e) -> reifyExpr raw.roEnv e >>= pure . \ case
      Lit _ (NumericLit _ r) -> Right (clock + r)
      _ -> Left "the WITHIN was never evaluated and is not a literal, so its deadline is not known here"

-- | The stamp that reveals the expiry of deadline @d@ and of no later one:
-- the machine expires on @stamp > deadline@, so a tick AT @d@ shows nothing,
-- and a tick one unit past @d@ shows @d@'s expiry and not that of a deadline a
-- unit later (deadlines 3 and 4: a tick at 4 breaches the first alone, a tick
-- at 5 both). Contract time is discrete, so one unit past @d@ is the answer;
-- it is only when the next live deadline is LESS than a unit away, which a
-- whole-numbered contract does not have, that the tick goes half-way to it.
tickPast :: [Rational] -> Rational -> Rational
tickPast deadlines d = d + minimum (1 : [ gap / 2 | d' <- deadlines, let gap = d' - d, gap > 0, gap < 1 ])

-- | What the evaluator said the hypothetical does. Only the machine's own
-- terminals are read: @FULFILLED@ discharges, @BREACHED@ breaches, and
-- anything else is the next position, with its marking — unless the machine's
-- own steps say no obligation took the act ('PassedOver').
data Verdict
  = Discharging
  | Breaching !Blame
  | BreachingUnreduced ![Blame]
    -- ^ the replay returned an @ROR@ every alternative of which is breached, in
    -- a shape the evaluator did not reduce to one breach (it reduces two missed
    -- deadlines, and leaves a pair with an explicit @BREACH@ in it). Each
    -- alternative is the evaluator's own breach; that they add up to a breach
    -- of the compound is the evaluator's to say, and it did not
  | Advancing ![NormPlacement]
  | PassedOver !PassOver
    -- ^ the replay reduced to a position, but the steps it caused are all
    -- pass-overs: nothing matched or expired. The position is the one we
    -- started from. See 'confirmAct'.
  | Untried !Text
    -- ^ the candidate could not be instantiated, or the replay errored or
    -- refused; the text says which
  deriving stock (Eq, Show)

-- | Why an act was passed over, as the machine's step for the candidate's own
-- obligation recorded it ('StepOutcome').
data PassOver
  = GuardFalse     -- ^ the act matched but its @PROVIDED@ came out false
  | WrongAct       -- ^ not the act awaited
  | WrongParty
    -- ^ not this party's to do. An act is built with its own obligation's
    -- party, so 'confirmAct' gives no 'PassedOver' this reason: a step that says
    -- so makes the act 'Untried'
  | NoTaker
    -- ^ no step carried a pass-over reason at all: the log records no
    -- obligation matching, expiring or passing over this act. Listed, so that
    -- an act nobody took never reads as moving things along.
  deriving stock (Eq, Show)

data Outcome = MkOutcome
  { ocCandidate :: !Candidate
  , ocVerdict   :: !Verdict
  , ocSteps     :: ![DeonticStep]
    -- ^ the steps the hypothetical caused: the replay's, less the ones the
    -- position's log already had ('newSteps')
  }

-- | Append the hypothetical and run.
whatIf :: Rig -> Trace -> Position -> Hypothetical -> IO (Verdict, [DeonticStep])
whatIf rig tr pos hyp = verdictOf pos . snd <$> replay rig tr [hypotheticalExpr hyp]

-- | What a replay with the hypothetical appended says, before the candidate's
-- self-checks ('tryCandidate').
verdictOf :: Position -> Maybe (EvalDirectiveResult, [DeonticStep]) -> (Verdict, [DeonticStep])
verdictOf pos = \ case
  Nothing -> (Untried "the replay produced no result", [])
  Just (res, steps) -> (classify res, newSteps pos.posSteps steps)

-- | One candidate, tried: 'whatIf' on its hypothetical, with the tick's stamp
-- checked against what the machine did with it.
--
-- A 'TickPast' candidate's stamp is derived HERE ('deadlineOf', 'tickPast')
-- from the machine's timing rule — anchor plus @WITHIN@, expiry on a stamp
-- strictly past it — and a derivation the evaluator has not confirmed is not
-- to be trusted. So a tick is held to reveal an expiry: the steps it caused
-- must contain an 'Expired'. If they do not, the arithmetic disagreed with the
-- machine and the outcome is 'Untried' saying so, rather than an 'Advancing'
-- that looks like a genuine advance and lets 'breaching' return @[]@ for a
-- deadline that does breach.
tryCandidate :: Rig -> Trace -> Position -> Candidate -> IO Outcome
tryCandidate rig tr pos cand = case cand.cdHypothetical of
  Left why -> pure MkOutcome {ocCandidate = cand, ocVerdict = Untried why, ocSteps = []}
  Right hyp -> do
    replayed <- replay rig tr [hypotheticalExpr hyp]
    let (verdict, steps) = verdictOf pos (snd replayed)
        verdict' = confirmBound cand.cdBound
                     (confirmAct cand.cdKind cand.cdNorm steps (confirmTick cand.cdKind hyp steps verdict))
    pure MkOutcome {ocCandidate = cand, ocVerdict = verdict', ocSteps = steps}

-- | The act's self-check; see 'tryCandidate'. The candidate set is read off
-- the residual before the guard is asked, so an act whose @PROVIDED@ comes out
-- false is a candidate, and the replay reports it as 'Advancing' to a marking
-- that is the position's own. That would read as moving things along. So an
-- 'ActBy' outcome is held to the steps it caused: if none of them is a match,
-- an expiry or a breach — if every one is a pass-over — the verdict is
-- 'PassedOver' with the reason, read from the machine's steps rather than
-- decided here.
--
-- Which step's reason: the one the candidate's own obligation logged. Under an
-- @RAND@\/@ROR@ every obligation scrutinises the same event and logs its own
-- pass-over, in the machine's order, so the first reason in the log is not
-- always the candidate's. The step is found by its key: the place the action
-- is written and the entry into it ('NormRef'), which the candidate carries
-- ('liveRefs'). The party's name does not tell obligations apart: one rule used
-- for two obligations writes both at one place, a party the residual holds
-- unforced has no name to compare, and two parties can print alike and differ.
--
-- The act is built with its own obligation's party, so that obligation's step
-- says the party matched. If it says it did not, the run did not take the act
-- as that party's though the act was built by it, and the list has no reason
-- to give for it: the act is 'Untried', with a sentence that says what is
-- known.
--
-- A candidate with no key, or whose key no pass-over step has, was not told
-- from the others by the steps. The reasons it chooses among are those of the
-- steps at its place that name its party (all of the steps at the place, when
-- the party is unforced and has no name to compare), else those of the steps at
-- the place, else those of the steps in the log. The candidate's own step is
-- among the first two whenever there is one, so when those steps agree, the
-- reason they agree on is the candidate's own. When they give more than one
-- reason, the act is 'Untried', with a sentence that says the list cannot tell
-- its obligation from another of the same rule. No reason anywhere is
-- 'NoTaker'.
--
-- A 'Joined' step does not count as the act being taken: it is the compound
-- reporting where it stands after both sides looked, and under an @ROR@ with
-- nothing matched it says "still open" — which is exactly the pass-over case.
confirmAct :: CandidateKind -> Maybe NormRef -> [DeonticStep] -> Verdict -> Verdict
confirmAct kind norm steps verdict = case (kind, verdict) of
  (ActBy n, Advancing _) | not (eventTaken steps) -> notTaken n
  -- a position that is already breached stays breached whatever it is told, so
  -- "breached" says nothing about whether the act was taken
  (ActBy n, Breaching _) | not (eventTaken steps) -> notTaken n
  _ -> verdict
  where
    notTaken n = case ownReason of
      Just WrongParty -> Untried partyNotTaken
      Just why        -> PassedOver why
      Nothing         -> chosenReason n
    ownReason = do
      ref <- norm
      listToMaybe
        [ why
        | s <- steps
        , Just k <- [s.dsNorm]
        , k.nkSite == ref.nrSite
        , k.nkActivation == ref.nrActivation
        , Just why <- [passOverReason s] ]
    -- the name is recorded on a step where the party comparison forced the
    -- party's fields: all of them on a match, which the candidate's own
    -- comparison is (the act is by its bearer), and up to the first difference
    -- on a mismatch
    chosenReason n =
      let atSite = [ (k, s) | s <- steps, Just k <- [s.dsNorm], k.nkSite == n.lnSite ]
          own = case n.lnBearer of
            KnownParty name -> [ s | (k, s) <- atSite, k.nkBearerName == Just name ]
            UnforcedParty _ -> map snd atSite
          reasonsOf = nub . mapMaybe passOverReason
      in case filter (not . null) [reasonsOf own, reasonsOf (map snd atSite), reasonsOf steps] of
           []          -> PassedOver NoTaker
           ([WrongParty] : _) -> Untried partyNotTaken
           ([why] : _)        -> PassedOver why
           _                  -> Untried cannotTell

-- | What is known of an act that was not taken, when the steps at its rule give
-- more than one reason and do not say which is its own obligation's.
cannotTell :: Text
cannotTell = "no obligation took it, but the list cannot tell this act's obligation from another of the same rule, and they give different reasons"

-- | What is known of an act that its own obligation's step passed over as not
-- by its party, when the act was built with that party.
partyNotTaken :: Text
partyNotTaken = "the act was built with this obligation's own party, and the run did not take it as that party's, so the list has no reason to give"

-- | Did any of these steps take the event: match it, expire on it or breach on
-- it? 'confirmAct' reads pass-over as "none did". A 'Joined' step does not
-- count; see 'confirmAct'.
eventTaken :: [DeonticStep] -> Bool
eventTaken = any \ s -> case s.dsOutcome of
  Matched _       -> True
  Expired _ _     -> True
  Breached _      -> True
  Joined _ _      -> False
  Waiting         -> False
  PartyMismatch   -> False
  ActionMismatch  -> False
  GuardFailed     -> False

-- | Why a step passed its event over, when it says.
passOverReason :: DeonticStep -> Maybe PassOver
passOverReason s = case s.dsOutcome of
  GuardFailed    -> Just GuardFalse
  ActionMismatch -> Just WrongAct
  PartyMismatch  -> Just WrongParty
  _              -> Nothing

-- | The bound act's self-check; see 'tryCandidate' and 'BoundAct'. An act
-- completed with a witness is being asked about a SET, and everything the
-- outcome says about the set rests on the witness having been TAKEN. A witness
-- the contract passed over — the @PROVIDED@ the set is narrowed by came out
-- false for that value, say — establishes nothing about the other values, so
-- the outcome is 'Untried', naming the witness and what became of it, rather
-- than a 'PassedOver' that would read as the contract's answer for every
-- value.
--
-- The other verdicts stand as the machine gave them: an act that was taken was
-- taken, whatever the value in the binder.
confirmBound :: Maybe BoundAct -> Verdict -> Verdict
confirmBound mb verdict = case (mb, verdict) of
  (Just b, PassedOver _) | Right vs <- b.baWitness -> Untried (witnessPassedOver b vs)
  _ -> verdict

-- | Why a bound act with a passed-over witness is reported as untried.
--
-- The sentence says only what was not confirmed. It does not say what an act
-- of this kind would do to the obligation: that is the machine's to say, and
-- it did not (what a modal routes an accepted act to is not decided here).
witnessPassedOver :: BoundAct -> [(Resolved, Expr Resolved)] -> Text
witnessPassedOver b vs = Text.concat
  [ bindsClause b
  , maybe "" (\ g -> ", which the condition " <> g <> " tests") b.baGuard
  , "; the one value tried, " <> valuesText vs
  , ", was passed over, so what an act drawn from the set would do is not confirmed here"
  ]

-- | The refusal for a bound variable whose set the what-if can name but cannot
-- check, because no value of the binder's own type could be built from what
-- the module declares. The set is still described — that is a fact of the
-- rule's text — and the sentence says plainly that nothing was replayed, so it
-- is never read as the machine's word.
--
-- This is deliberately NOT 'cannotChoose'. That sentence belongs to the other
-- refusal, a name the residual holds unforced ('openLocals'): there the
-- what-if cannot even say what the set is.
noWitness :: BoundAct -> Text -> Text
noWitness b why = Text.concat
  [ bindsClause b
  , ", so "
  , reach
  , "; no witness could be built to check that ("
  , why
  , "), so nothing was replayed"
  ]
  where
    -- "match THIS OBLIGATION", never bare "match": the set is read off one
    -- norm's own pattern and says nothing about the others in force at the
    -- position, one of which may forbid a member of it
    reach = case (b.baScope, b.baGuard, b.baBinders) of
      (_, Just _, _)              -> "any values the condition accepts would match this obligation"
      (BoundWholeAction, _, _)    -> "any act by this party would match this obligation"
      (BoundArgument, _, [_])     -> "any value in that place would match this obligation"
      (BoundArgument, _, _)       -> "any values in those places would match this obligation"

-- | @the rule binds `amount`@, the opening both sentences above share.
bindsClause :: BoundAct -> Text
bindsClause b = "the rule binds " <> Text.intercalate " and " (map binderText b.baBinders)

-- | A binder, spelled as the rule wrote it and without its section — the same
-- spelling 'cannotChoose' uses, and the one the action printed beside it uses.
binderText :: Resolved -> Text
binderText r = "`" <> unqualifiedName (getOriginal r) <> "`"

-- | @`amount` = 0@, for as many binders as the pattern has.
valuesText :: [(Resolved, Expr Resolved)] -> Text
valuesText vs = Text.intercalate ", " [ binderText r <> " = " <> prettyLayout e | (r, e) <- vs ]

-- | The tick's self-check; see 'tryCandidate'. Only a 'TickPast' is held to
-- it; an act is the machine's to route however it likes.
confirmTick :: CandidateKind -> Hypothetical -> [DeonticStep] -> Verdict -> Verdict
confirmTick kind hyp steps verdict = case (kind, hyp) of
  (TickPast _ _, Tick _) | Untried _ <- verdict -> verdict   -- the replay already said why
  (TickPast d ns, Tick t)
    | not (any (ownExpiry ns) steps) -> Untried $
        "the tick to " <> prettyRatio t <> " past the deadline computed as " <> prettyRatio d
        <> " revealed no expiry of the obligation it was computed for: deadlineOf's arithmetic did not agree with the machine"
  _ -> verdict
  where
    -- an expiry of one of the obligations whose deadline this tick was
    -- computed from (its site, and its party when the step names one): another
    -- obligation's expiry says nothing about this deadline
    ownExpiry ns s = case (s.dsOutcome, s.dsNorm) of
      (Expired _ _, Just k) -> any (ownedBy k) ns
      _                     -> False
    ownedBy k n = k.nkSite == n.lnSite && case n.lnBearer of
      KnownParty name -> maybe True (== name) k.nkBearerName
      UnforcedParty _ -> True

-- | The steps a hypothetical caused: the replay's log, less one occurrence of
-- each step the position's log already had.
--
-- This is a multiset difference and not a comparison of prefixes, because the
-- two logs do not stay in step. The machine runs the left operand of an @RAND@
-- or @ROR@ over every event, and only then the right one, so a hypothetical
-- that changes what the left operand does changes the middle of the log, and
-- everything the right operand did before is still there, further on. A
-- prefix comparison would count that history as the hypothetical's. A step
-- carries its norm, its activation and its clock, so two steps that agree in
-- those are the same thing happening, and a hypothetical that repeats an
-- earlier event still leaves its own step standing, because only one
-- occurrence is removed. The replay's order is kept.
--
-- What the log peeked at does not say which step it is ('sameStep'): the
-- printed action and party, which say what had been forced by then. An action
-- that holds a value prints a reference into the heap, and the number of the
-- reference depends on what was evaluated before it, which is not the same in
-- the replay when the left operand has one more event to read before the
-- right one starts.
newSteps :: [DeonticStep] -> [DeonticStep] -> [DeonticStep]
newSteps before = go (Map.fromListWith (+) [ (sameStep s, 1 :: Int) | s <- before ])
  where
    go _ [] = []
    go had (s : ss) = case Map.lookup (sameStep s) had of
      Just n | n > 0 -> go (Map.insert (sameStep s) (n - 1) had) ss
      _              -> s : go had ss

-- | A step without the texts the log peeks at: the event's action and party,
-- the norm's bearer, and the party that a breach in the outcome names (blamed,
-- missed by, or declared) and the reason it gives. The log never forces what
-- it prints, so each says how much had been evaluated when the step was
-- logged, which differs between a run and a longer run of the same trace; a
-- party that is a record prints its fields as references into the heap even
-- when they are forced, and a reason is there only if it had been evaluated.
-- The place of the obligation, its activation, its modal, the stamp, the clock
-- and the rest of the outcome stay: that a declared breach named a party stays
-- too, as 'PartyNamed' against 'NobodyNamed'.
sameStep :: DeonticStep -> DeonticStep
sameStep s = s
  { dsEvent = (\ e -> e {ekParty = Nothing, ekPartyName = Nothing, ekAction = Nothing}) <$> s.dsEvent
  , dsNorm = (\ k -> k {nkBearer = Nothing, nkBearerName = Nothing}) <$> s.dsNorm
  , dsOutcome = case s.dsOutcome of
      Breached b -> Breached (unnamed b)
      Joined c n -> Joined c (n {jnResult = case n.jnResult of { JoinBreached b -> JoinBreached (unnamed b); r -> r }})
      o          -> o
  }
  where
    unnamed b = b {bsBlame = Nothing, bsBlameName = Nothing, bsFailures = map failure b.bsFailures}
    failure = \ case
      MissedSummary _ what deadline -> MissedSummary Nothing what deadline
      DeclaredSummary (PartyNamed _) _ -> DeclaredSummary (PartyNamed Nothing) Nothing
      DeclaredSummary NobodyNamed _ -> DeclaredSummary NobodyNamed Nothing

classify :: EvalDirectiveResult -> Verdict
classify res = case res.result of
  Reduction (Reduced (MkNF v))
    | ValFulfilled <- v                -> Discharging
    | ValBreached r <- v               -> Breaching (blameOf r)
    | Just bs <- unreducedBreaches v   -> BreachingUnreduced bs
    | otherwise                        -> Advancing (markingOf v)
  Reduction (Reduced Omitted)      -> Untried "the residual was omitted"
  Reduction (ReducedRefused ref)   -> Untried (Text.unlines (prettyRefusal ref))
  Reduction (ReducedErrored exc)   -> Untried (Text.unlines (prettyEvalException exc))
  Assertion _                      -> Untried "not a #TRACE"

-- | The enabled set: every candidate, tried.
data EnabledSet = MkEnabledSet
  { esPosition :: !Position
  , esOutcomes :: ![Outcome]
  }

enabledSet :: Rig -> Trace -> IO (Maybe EnabledSet)
enabledSet rig tr = position rig tr >>= \ case
  Nothing -> pure Nothing
  Just pos -> do
    cands <- candidatesOf rig tr pos
    outcomes <- for cands (tryCandidate rig tr pos)
    pure (Just MkEnabledSet {esPosition = pos, esOutcomes = outcomes})

-- | The candidates that lead to @FULFILLED@.
discharging :: EnabledSet -> [Outcome]
discharging es = [ o | o <- es.esOutcomes, Discharging <- [o.ocVerdict] ]

-- | The candidates that lead to @BREACHED@.
breaching :: EnabledSet -> [Outcome]
breaching es = [ o | o <- es.esOutcomes, Breaching _ <- [o.ocVerdict] ]

-- | The candidates that lead to another position. An act the steps say nobody
-- took is not among them ('confirmAct'); it is 'passedOver'.
advancing :: EnabledSet -> [Outcome]
advancing es = [ o | o <- es.esOutcomes, Advancing _ <- [o.ocVerdict] ]

-- | The acts the contract would not take: listed, tried, and passed over by
-- every obligation in force. The position does not change.
passedOver :: EnabledSet -> [Outcome]
passedOver es = [ o | o <- es.esOutcomes, PassedOver _ <- [o.ocVerdict] ]

-- | The shapes that were listed but could not be run.
untried :: EnabledSet -> [Outcome]
untried es = [ o | o <- es.esOutcomes, Untried _ <- [o.ocVerdict] ]

-- | Run the module with every directive dropped except this trace, which gets
-- the extra events appended. The directive is found by equality with the one
-- the module carries. Beside the result, the module's own top-level heap as
-- this run built it — the environment the hypothetical was evaluated in, over
-- 'rigEnv' and the builtins ('posReplayScope').
replay :: Rig -> Trace -> [Expr Resolved] -> IO (Environment, Maybe (EvalDirectiveResult, [DeonticStep]))
replay rig tr extra = do
  let MkModule a uri section = rig.rigModule
      m' = MkModule a uri (rewrite section)
  (topLevel, results) <- execEvalModuleWithDeonticLog rig.rigConfig rig.rigEntityInfo rig.rigEnv m'
  pure (topLevel, listToMaybe results)
  where
    rewrite (MkSection a n aka decls) = MkSection a n aka (mapMaybe keep decls)
    keep = \ case
      Directive a d
        | d == tr.trDirective, Contract ca c t evs <- d ->
            Just (Directive a (Contract ca c t (evs <> extra)))
        | otherwise -> Nothing
      Section a s -> Just (Section a (rewrite s))
      other -> Just other

-- | An action pattern as an event's action would be written: every expression
-- operand read through the residual's heap ('reifyExpr'), and every BINDER
-- left standing as its own name. A pattern that binds therefore yields the
-- SET's shape — @Pay (Tenant OF "Alice") (Landlord OF "Ms Ng") amount@ — and
-- it is 'patternBinders' that says which names are open and 'candidatesOf'
-- that fills them with a witness ('BoundAct') or refuses. Whether what is left
-- still names a local the replay cannot resolve is 'closedAction''s question,
-- asked by 'candidatesOf' on the whole instantiated action, since a
-- constructor pattern's operands are each read here on their own.
patternExpr :: Environment -> Pattern Resolved -> IO (Either Text (Expr Resolved))
patternExpr env = \ case
  PatVar _ v -> pure (Right (Var emptyAnno v))
  PatLit _ l -> pure (Right (Lit emptyAnno l))
  PatExpr _ e -> Right <$> reifyExpr env e
  PatApp _ con ps -> do
    args <- traverse (patternExpr env) ps
    pure (App emptyAnno con <$> sequence args)
  PatCons _ _ _ -> pure (Left "the action is a list pattern, which this list does not instantiate")

-- | The variables an action pattern binds, in source order, each with where it
-- sits: a 'PatVar' at the top IS the action, one under a constructor is an
-- operand. This reads the pattern's shape and nothing else.
patternBinders :: Pattern Resolved -> [(BoundScope, Resolved)]
patternBinders = go BoundWholeAction
  where
    go scope = \ case
      PatVar _ v    -> [(scope, v)]
      PatApp _ _ ps -> concatMap (go BoundArgument) ps
      PatCons _ a b -> go BoundArgument a <> go BoundArgument b
      PatLit _ _    -> []
      PatExpr _ _   -> []

-- | What the what-if knows about a binding action pattern: the set, and one
-- act drawn from it to try. 'Nothing' when the pattern binds nothing, which is
-- every other candidate.
boundActOf :: Rig -> Trace -> Environment -> RAction Resolved -> IO (Maybe BoundAct)
boundActOf rig tr env act = case patternBinders act.action of
  [] -> pure Nothing
  bs -> do
    let types = binderTypes rig.rigEntityInfo act.action
    guardText <- for (guardOn (map (getUnique . snd) bs) act.provided) \ g ->
      prettyLayout <$> reifyExpr env g
    values <- for bs \ (scope, v) ->
      fmap (v,) <$> witnessFor rig tr env act.provided (Map.lookup (getUnique v) types) scope v
    pure $ Just MkBoundAct
      { baScope   = if any ((== BoundWholeAction) . fst) bs then BoundWholeAction else BoundArgument
      , baBinders = map snd bs
      , baGuard   = guardText
      , baWitness = sequence values
      }

-- | The witness in the binders' places.
fillBinders :: [(Resolved, Expr Resolved)] -> Expr Resolved -> Expr Resolved
fillBinders vs = Optics.transformOf (Optics.gplate @(Expr Resolved)) subst
  where
    table = [ (getUnique r, e) | (r, e) <- vs ]
    subst e = case e of
      Var _ r -> fromMaybe e (lookup (getUnique r) table)
      _       -> e

-- | A value for the binder to take in the ONE act the what-if replays. Three
-- sources, in this order, and no others — a value the module never mentions
-- would be a guess, and the what-if guesses nothing:
--
--   1. the other side of a comparison in the @PROVIDED@ guard that has the
--      binder as a whole operand ('guardOther'), read through the residual's
--      heap: for @price >= 20@ that is @20@, and for a threshold the machine
--      has already computed it is the value the machine computed. Nothing here
--      decides whether the guard then HOLDS — a @price > 20@ whose threshold is
--      20 is passed over on the replay and 'confirmBound' says so;
--   2. else the simplest value of the binder's declared type
--      ('binderTypes'): @0@ for a @NUMBER@, @\"\"@ for a @STRING@, and the
--      first constructor that takes no fields for a declared type;
--   3. else, for a binder that IS the whole action and so has no declared type
--      to read, an act the module itself writes in this @#TRACE@
--      ('authoredAct').
--
-- Nothing is inferred about the type; the type checker's own record of it is
-- read, and where it kept none the what-if says so rather than invent a
-- value.
--
-- Route 1's value is held to the binder's declared type ('fitsType') before it
-- is taken. 'guardOther' reads the guard's SHAPE, and in an application the
-- two argument places need not be the same type, so the operand beside the
-- binder can be a value the binder could never hold. The replay does not
-- type-check a hypothetical, so an unchecked witness reaches the reader either
-- as the evaluator's internal error, or, silently and therefore worse, as the
-- contract's answer for a value the contract was never given. A value that
-- does not fit falls to route 2 rather than being shipped.
witnessFor :: Rig -> Trace -> Environment -> Maybe (Expr Resolved) -> Maybe (Type' Resolved) -> BoundScope -> Resolved -> IO (Either Text (Expr Resolved))
witnessFor rig tr env mprovided mty scope v = do
  fromGuard <- case mprovided >>= guardOther (getUnique v) of
    Nothing -> pure Nothing
    Just e  -> do
      e' <- reifyExpr env e
      let usable = closedValue rig.rigEntityInfo e'
            && all (\ ty -> fitsType rig.rigEntityInfo ty e') mty
      pure (if usable then Just e' else Nothing)
  pure case fromGuard of
    Just e  -> Right e
    Nothing -> case mty of
      Just ty -> simplestOfType rig.rigEntityInfo ty
      Nothing -> case scope of
        BoundArgument -> Left ("no declared type was recorded for " <> binderText v)
        BoundWholeAction -> case authoredAct tr of
          Just a  -> Right a
          Nothing -> Left "this #TRACE writes no act of its own to try"

-- | The guard, when it names one of these binders: only then does it narrow
-- the set, and only then is it worth printing beside it.
guardOn :: [Unique] -> Maybe (Expr Resolved) -> Maybe (Expr Resolved)
guardOn us mg = do
  g <- mg
  let named = [ getUnique r | Var _ r <- subExprs g ]
  guard (any (`elem` us) named)
  pure g

-- | The other side of a comparison in which the binder appears as a whole
-- operand. This reads the guard's SHAPE — syntax, not semantics: it does not
-- evaluate the guard, decide whether it holds, or solve it. The value it finds
-- is a candidate for the replay to judge.
guardOther :: Unique -> Expr Resolved -> Maybe (Expr Resolved)
guardOther u g = listToMaybe (mapMaybe beside (subExprs g))
  where
    beside = \ case
      Equals _ a b      -> pick a b
      Leq    _ a b      -> pick a b
      Geq    _ a b      -> pick a b
      Lt     _ a b      -> pick a b
      Gt     _ a b      -> pick a b
      App    _ _ [a, b] -> pick a b
      _                 -> Nothing
    pick a b
      | isBinder a = Just b
      | isBinder b = Just a
      | otherwise  = Nothing
    isBinder = \ case
      Var _ r -> getUnique r == u
      _       -> False

-- | An expression and every expression inside it.
subExprs :: Expr Resolved -> [Expr Resolved]
subExprs = Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved)))

-- | Is this a value the replay can carry with no environment of its own —
-- built only from literals, lists and constructor applications? 'reifyExpr'
-- substitutes what the heap has FORCED and leaves everything else as written,
-- so this is how a threshold the machine has computed is told from the name of
-- one it has not.
closedValue :: EntityInfo -> Expr Resolved -> Bool
closedValue info = \ case
  Lit  _ _    -> True
  List _ es   -> all (closedValue info) es
  App  _ r es -> isConstructor info r && all (closedValue info) es
  _           -> False

isConstructor :: EntityInfo -> Resolved -> Bool
isConstructor info r = case Map.lookup (getUnique r) info of
  Just (_, TypeCheck.KnownTerm _ Constructor) -> True
  _                                                     -> False

-- | An act the module itself writes for this contract: the action of the first
-- authored @PARTY … DOES a AT t@ in this very @#TRACE@. A @#TRACE@ is
-- type-checked against its contract, so such an action IS an act of the
-- contract's own action type — which is what makes it a witness the what-if
-- did not invent. Read only for a binder that is the whole action, where there
-- is no constructor to read a declared type from.
authoredAct :: Trace -> Maybe (Expr Resolved)
authoredAct tr = listToMaybe [ a | Event _ (MkEvent _ _ a _ _) <- tr.trEvents ]

-- | The declared type of each variable an action pattern binds, where the
-- pattern says what it is: a binder in an argument position fills one of its
-- constructor's declared fields, and that field's type is the type checker's
-- own (the constructor's @'TypeCheck.KnownTerm' _ 'Constructor'@ entry in the
-- 'EntityInfo').
--
-- A binder that IS the whole action has no such wrapper and is not in here.
-- This reads the constructor rather than the binder because a pattern binder
-- reaches neither the module-level 'EntityInfo' the rig carries (the checker
-- returns the top-level environment, not the reader-local scope a pattern
-- variable opens) nor its own annotation.
binderTypes :: EntityInfo -> Pattern Resolved -> Map Unique (Type' Resolved)
binderTypes info = Map.fromList . go
  where
    go = \ case
      PatApp _ con ps ->
        [ (getUnique v, ty) | (PatVar _ v, ty) <- zip ps (argTypes con) ] <> concatMap go ps
      PatCons _ a b -> go a <> go b
      PatVar _ _    -> []
      PatLit _ _    -> []
      PatExpr _ _   -> []
    argTypes con = case Map.lookup (getUnique con) info of
      Just (_, TypeCheck.KnownTerm t Constructor) -> [ ty | MkOptionallyNamedType _ _ ty <- funArgs t ]
      _                                                     -> []
    funArgs = \ case
      Forall _ _ t -> funArgs t
      Fun _ args _ -> args
      _            -> []

-- | Does this value sit in that declared type, as far as its SHAPE can say?
-- Used to hold 'witnessFor''s guard route to the binder's own type.
--
-- It is a head check and nothing more: @NUMBER@ wants a numeric literal,
-- @STRING@ a string literal, and a declared type wants an application of one
-- of its own constructors — the same three cases 'simplestOfType' builds, read
-- in the other direction. Where either side is one this cannot read it
-- ABSTAINS and returns 'True', because refusing on a type it cannot read would
-- close the guard route for values it has no reason to doubt. So a 'False'
-- here is a mismatch the shape actually showed, never a guess.
fitsType :: EntityInfo -> Type' Resolved -> Expr Resolved -> Bool
fitsType info ty e = case ty of
  TyApp _ r []
    | getUnique r == TypeCheck.numberUnique -> case e of
        Lit _ (NumericLit _ _) -> True
        _                      -> False
    | getUnique r == TypeCheck.stringUnique -> case e of
        Lit _ (StringLit _ _) -> True
        _                     -> False
    | otherwise -> case headSymbol e of
        Nothing -> True
        Just c  -> maybe True ((getUnique r ==) . getUnique) (constructorResult info c)
  _ -> True
  where
    headSymbol = \ case
      App _ c _ -> Just c
      Var _ c   -> Just c
      _         -> Nothing

-- | The type a name builds, when the name is a constructor at all. 'Nothing'
-- for everything else, which is 'fitsType''s abstain.
constructorResult :: EntityInfo -> Resolved -> Maybe Resolved
constructorResult info c = case Map.lookup (getUnique c) info of
  Just (_, TypeCheck.KnownTerm cty Constructor) -> resultHead cty
  _                                                       -> Nothing
  where
    resultHead = \ case
      Forall _ _ t -> resultHead t
      Fun _ _ res  -> resultHead res
      TyApp _ r [] -> Just r
      _            -> Nothing

-- | The simplest value of a type, from what the module declares. 'Left' says
-- which part could not be answered, and that sentence reaches the reader
-- inside 'noWitness'.
simplestOfType :: EntityInfo -> Type' Resolved -> Either Text (Expr Resolved)
simplestOfType info = \ case
  TyApp _ r []
    | getUnique r == TypeCheck.numberUnique -> Right (Lit emptyAnno (NumericLit emptyAnno 0))
    | getUnique r == TypeCheck.stringUnique -> Right (Lit emptyAnno (StringLit emptyAnno ""))
    | otherwise -> case nullaryConstructors info r of
        (c : _) -> Right (App emptyAnno c [])
        []      -> Left ("`" <> unqualifiedName (getOriginal r) <> "` declares nothing that takes no fields")
  _ -> Left "its type is not one a value can be built of here"

-- | Every constructor of this type that takes no fields, in the order the type
-- checker allocated them, which within a @DECLARE@ is the order they are
-- written.
nullaryConstructors :: EntityInfo -> Resolved -> [Resolved]
nullaryConstructors info ty =
  [ Def u n
  | (u, (n, TypeCheck.KnownTerm (TyApp _ r []) Constructor)) <- Map.toList info
  , getUnique r == getUnique ty
  ]

-- | A name as the rule wrote it, without its section.
unqualifiedName :: Name -> Text
unqualifiedName = unqualifiedRawNameToText . rawName

-- | The refusal wording for a name the what-if would have to supply and
-- cannot: a local the residual holds unforced ('openLocals'). A bound variable
-- is a different case, with its own sentences ('noWitness',
-- 'witnessPassedOver'): there the what-if can say what the SET of acts is,
-- where an unforced local leaves it unable to say even that.
--
-- The name is spelled as the rule wrote it, without its section, so the two
-- halves of one line spell one name one way.
cannotChoose :: Name -> Text
cannotChoose v = "the action binds `" <> unqualifiedName v <> "`, which the list cannot choose"

-- | The refusal wording for a function local to the rule that the action
-- applies (@pay (f 3)@, with @f@ an input of the rule or a @WHERE@ local),
-- which the replay cannot resolve and the residual cannot read back: a
-- function is not a value 'reifyRef' can spell.
appliesLocal :: Name -> Text
appliesLocal f = "the action applies `" <> unqualifiedName f <> "`, a function local to the rule, which the list cannot supply"

-- | An instantiated action the replay can evaluate, or the reason it cannot:
-- the first local it still names that the residual holds unforced and the
-- replay's scope does not resolve. Asked BEFORE the replay, so the refusal is
-- the list's own sentence and never the evaluator's "Internal error:
-- amount is not in scope".
--
-- The action is read by 'reifyExpr', which leaves an unforced local standing
-- as its own name. The party needs no such check: 'partyOf' evaluates it.
closedAction :: Set Unique -> Environment -> Expr Resolved -> Either Text (Expr Resolved)
closedAction scope env e = case openLocals scope env e of
  (v : _) -> Left (cannotChoose v)
  []
    -- a local named where 'openLocals' does not look, the head of an
    -- application (@f 3@, @`twice` WITH y IS 3@): 'cannotChoose' would say the
    -- act binds it, which it does not
    | (f : _) <- openRefs scope env e -> Left (appliesLocal (getOriginal f))
    | otherwise -> Right e

-- | Every name an expression mentions, at every node: a variable, the head of
-- an application whether its arguments are positional or named, the rule a
-- genitive applies, and any other place a constructor of 'Expr' or of what it
-- holds keeps a name, in the order a generic traversal meets them. It is
-- generic on purpose: a constructor added to 'Expr' later cannot hide a name
-- from it.
namesIn :: Expr Resolved -> [Resolved]
namesIn = Optics.toListOf (Optics.gplate @Resolved)

-- | 'openLocals' over every name in the expression ('namesIn'), not only its
-- variables: a local applied as a function (@`f` 3@, @`f` WITH x IS 3@) is one
-- too. 'closedAction' asks 'openLocals' first, whose refusal the list's
-- consumers key on, and this only for a local it applies.
openRefs :: Set Unique -> Environment -> Expr Resolved -> [Resolved]
openRefs scope env e =
  [ r
  | r <- namesIn e
  , let u = getUnique r
  , Map.member u env
  , u.sort /= 'b'
  , not (Set.member u scope)
  ]

-- | The names in an expression that the replay cannot resolve and the residual
-- cannot supply: each @Var@ whose unique the obligation's environment holds —
-- a local it closed over, still there after 'reifyExpr' because it is unforced
-- or unspellable — and that is neither a module top-level name nor an import
-- (the replay's scope, 'posReplayScope') nor a builtin (sort @\'b\'@, minted by
-- "L4.TypeCheck.Environment.TH"). In source order, once per occurrence.
--
-- A @Var@ the environment does NOT hold is left alone: it is bound inside the
-- expression itself (a @WHERE@ local, a lambda's input), or it is genuinely
-- broken — and a genuinely broken one must reach the replay and fail there,
-- loudly, as 'Untried' with the evaluator's own message. This function narrows
-- only the case it can name with confidence.
openLocals :: Set Unique -> Environment -> Expr Resolved -> [Name]
openLocals scope env e =
  [ getOriginal r
  | Var _ r <- Optics.toListOf (Optics.cosmosOf (Optics.gplate @(Expr Resolved))) e
  , let u = getUnique r
  , Map.member u env
  , u.sort /= 'b'
  , not (Set.member u scope)
  ]

-- | Substitute what the residual's heap has already forced. A @Var@ bound in
-- the obligation's environment to a forced value becomes that value's literal
-- form ('reifyRef'); anything unforced, or not a value this can spell, is left
-- as written and resolves — or fails, loudly, as 'Untried' — when the replay
-- evaluates it in the module's environment ('closedAction' catches the
-- unforced-local case first). Every @Var@ in the expression is visited, under
-- any operator.
--
-- This is how the action, the guard and the deadline are read. It does not
-- look inside a reference that has not been evaluated, so an input of the rule
-- that the machine never forced stands as its own name. The party is not read
-- this way: 'partyOf' evaluates it.
reifyExpr :: Environment -> Expr Resolved -> IO (Expr Resolved)
reifyExpr env = Optics.transformMOf (Optics.gplate @(Expr Resolved)) \ case
  Var a r -> case Map.lookup (getUnique r) env of
    Just rf -> fromMaybe (Var a r) <$> reifyRef rf
    Nothing -> pure (Var a r)
  other -> pure other

-- | A forced reference, spelled as an expression; 'Nothing' if it is not
-- forced, or not spellable. A reference that has not been evaluated is not
-- read, and neither is a field of a forced value that has not been.
reifyRef :: Reference -> IO (Maybe (Expr Resolved))
reifyRef rf = readIORef rf.pointer >>= \ case
  WHNF v         -> reifyValue reifyRef v
  Unevaluated {} -> pure Nothing

-- | A normal form, spelled as an expression.
reifyNF :: NF -> IO (Maybe (Expr Resolved))
reifyNF = \ case
  Omitted -> pure Nothing
  MkNF v  -> reifyValue reifyNF v

-- | The value shapes an event can carry: numbers, strings, constructors
-- (nullary ones as @App c []@, the machine's own spelling for a sentinel
-- party), lists, and dates and times of day, which are spelled as the call of
-- the function that makes them (@DATE_FROM_DMY 1 1 2000@), so that the replay
-- evaluates it to the same value. A closure, a builtin or a date with a time
-- and a zone has no literal form here ('unwritable' says which).
reifyValue :: (a -> IO (Maybe (Expr Resolved))) -> Value a -> IO (Maybe (Expr Resolved))
reifyValue sub = \ case
  ValNumber r -> pure (Just (Lit emptyAnno (NumericLit emptyAnno r)))
  ValDate day ->
    let (y, m, d) = toGregorian day
    in pure (Just (App emptyAnno TypeCheck.dateFromDMYRef [whole d, whole m, whole y]))
  -- 23:59:60, which the clock gives for a whole day (@TIME_FROM_SERIAL 1@), is
  -- refused by @TIME_FROM_HMS@, so a time with 60 seconds or more is spelled as
  -- the part of the day it is, which @TIME_FROM_SERIAL@ reads back exactly
  ValTime tod@(TimeOfDay h m s)
    | s >= 60 -> pure (Just (App emptyAnno TypeCheck.timeFromSerialRef [number (toRational (timeOfDayToTime tod) / 86400)]))
    | otherwise -> pure (Just (App emptyAnno TypeCheck.timeFromHMSRef [whole h, whole m, number (toRational s)]))
  ValString s -> pure (Just (Lit emptyAnno (StringLit emptyAnno s)))
  ValNil -> pure (Just (List emptyAnno []))
  ValCons x xs -> do
    mx  <- sub x
    mxs <- sub xs
    pure do
      x'  <- mx
      xs' <- mxs
      case xs' of
        List a es -> Just (List a (x' : es))
        _         -> Nothing
  ValConstructor r args -> fmap (App emptyAnno r) . sequence <$> traverse sub args
  ValUnappliedConstructor r -> pure (Just (App emptyAnno r []))
  _ -> pure Nothing
  where
    number = Lit emptyAnno . NumericLit emptyAnno
    whole :: Integral n => n -> Expr Resolved
    whole = number . toRational
